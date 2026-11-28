#if os(tvOS)
import SwiftUI
import AVFoundation
import MediaPlayer
import Observation
import UIKit

extension Notification.Name {
    static let lineupAudiobookProgressDidSync = Notification.Name("Lineup.audiobookProgressDidSync")
}

/// Sleep timer selection for the Apple TV Audiobook Player.
enum TVAudiobookSleepMode: Equatable, Hashable, Sendable {
    case off
    case minutes(Int)
    case endOfChapter

    var label: String {
        switch self {
        case .off: "Off"
        case .minutes(let m): "\(m) min"
        case .endOfChapter: "End of Chapter"
        }
    }
}

/// App-wide Apple TV Audiobook Player engine powered by AVPlayer,
/// MPNowPlayingInfoCenter, MPRemoteCommandCenter, and Silo v2/v3 playback.
/// Supports single-file and multi-part stitched audiobooks, chapter navigation,
/// speed memory, sleep timer, bookmarks, and two-way Silo + local progress sync.
@MainActor
@Observable
final class TVAudiobookPlayer {
    static let shared = TVAudiobookPlayer()

    private(set) var book: SiloAudiobookDetail?
    private(set) var serverProfileID: UUID?
    private(set) var artworkImage: UIImage?
    var isExpanded = false

    var hasActiveBook: Bool { book != nil }

    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var currentTime: Double = 0
    private(set) var activePartIndex: Int = 0
    private(set) var rate: Double = 1.0
    private(set) var sleepMode: TVAudiobookSleepMode = .off
    private(set) var sleepRemainingSeconds: Double?
    private(set) var bookmarks: [SiloAudiobookBookmark] = []

    var totalDuration: Double { book?.totalDurationSeconds ?? 0 }
    var chapters: [SiloAudiobookChapter] { book?.chapters ?? [] }
    var currentChapter: SiloAudiobookChapter? {
        SiloAudiobookTimeline.chapter(in: chapters, at: currentTime)
    }
    var activePart: SiloAudiobookPart? {
        guard let book, activePartIndex >= 0, activePartIndex < book.parts.count else { return nil }
        return book.parts[activePartIndex]
    }
    var bookProgress: Double {
        guard totalDuration > 0 else { return 0 }
        return min(1, max(0, currentTime / totalDuration))
    }
    var chapterProgress: Double {
        guard let chapter = currentChapter, chapter.durationSeconds > 0 else { return bookProgress }
        return min(1, max(0, (currentTime - chapter.startSeconds) / chapter.durationSeconds))
    }
    var chapterElapsedSeconds: Double {
        guard let chapter = currentChapter else { return currentTime }
        return max(0, currentTime - chapter.startSeconds)
    }
    var chapterRemainingSeconds: Double {
        guard let chapter = currentChapter else { return max(0, totalDuration - currentTime) }
        return max(0, chapter.endSeconds - currentTime)
    }
    var bookRemainingSeconds: Double {
        max(0, totalDuration - currentTime)
    }

    static let speedPresets: [Double] = [0.75, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5]
    private static let ratePrefix = "Lineup.audiobook.rate."
    private static let bookmarksPrefix = "Lineup.audiobook.bookmarks."

    @ObservationIgnored private var _player: AVPlayer?
    @ObservationIgnored private var client: SiloClient?
    @ObservationIgnored private var siloSession: SiloPlaybackSession?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastSyncAt = Date.distantPast
    @ObservationIgnored private var lastSyncedPosition: Double = -1
    @ObservationIgnored private var remoteConfigured = false
    @ObservationIgnored private var sleepTargetChapterIndex: Int?
    @ObservationIgnored private let defaults = UserDefaults.standard

    private var player: AVPlayer {
        if let existing = _player { return existing }
        let created = AVPlayer()
        created.automaticallyWaitsToMinimizeStalling = true
        _player = created
        attachPeriodicObserver(to: created)
        return created
    }

    init() {}

    func play(book: SiloAudiobookDetail,
              client: SiloClient,
              profileID: UUID,
              startAt: Double? = nil,
              openPlayer: Bool = true) {
        guard !book.parts.isEmpty else {
            self.error = "This audiobook has no playable audio files on your Silo server."
            return
        }

        if openPlayer { isExpanded = true }

        if self.book?.contentID == book.contentID, self.serverProfileID == profileID, siloSession != nil {
            self.book = book
            self.client = client
            if let startAt {
                seek(to: startAt, autoplay: true)
            } else if !isPlaying {
                resume()
            }
            return
        }

        // Flush outgoing audiobook before switching so both remain in Continue Listening.
        let previousSession = siloSession
        let previousBook = self.book
        let previousClient = self.client
        let previousProfileID = self.serverProfileID
        let previousPosition = max(currentTime, previousBook != nil ? 1.0 : 0)
        siloSession = nil

        if let previousBook, let previousProfileID, previousPosition > 0 {
            SiloLocalAudiobookProgressStore.shared.save(
                profileID: previousProfileID,
                contentID: previousBook.contentID,
                title: previousBook.title,
                posterURL: previousBook.posterURL?.absoluteString,
                positionSeconds: previousPosition,
                durationSeconds: previousBook.totalDurationSeconds,
                completed: false
            )
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: previousBook.contentID)
        }

        let flushPrevious: (@Sendable () async -> Void)?
        if let previousBook, let previousClient, previousPosition > 0 {
            flushPrevious = {
                try? await previousClient.syncAudiobookProgress(
                    contentID: previousBook.contentID,
                    positionSeconds: previousPosition,
                    durationSeconds: previousBook.totalDurationSeconds
                )
            }
        } else {
            flushPrevious = nil
        }

        self.book = book
        self.client = client
        self.serverProfileID = profileID
        self.error = nil
        self.lastSyncAt = .distantPast
        self.lastSyncedPosition = -1
        self.rate = savedRate(for: book.contentID)
        self.bookmarks = loadBookmarks(for: book.contentID)
        cancelSleepTimer()

        let resolvedResume = SiloLocalAudiobookProgressStore.shared.resolvedResumePosition(
            profileID: profileID,
            contentID: book.contentID,
            serverPosition: book.resumePositionSeconds,
            serverCompleted: book.isPlayed
        )
        let initialTime: Double
        if let startAt {
            initialTime = SiloAudiobookTimeline.clampedBookTime(startAt, duration: book.totalDurationSeconds)
        } else if book.isPlayed && resolvedResume <= 0 {
            initialTime = 0
        } else {
            initialTime = SiloAudiobookTimeline.clampedBookTime(resolvedResume, duration: book.totalDurationSeconds)
        }

        self.currentTime = initialTime
        let partIndex = max(0, SiloAudiobookTimeline.partIndex(in: book.parts, at: initialTime))
        self.activePartIndex = partIndex

        SiloLocalAudiobookProgressStore.shared.save(
            profileID: profileID,
            contentID: book.contentID,
            title: book.title,
            posterURL: book.posterURL?.absoluteString,
            positionSeconds: max(initialTime, 1.0),
            durationSeconds: book.totalDurationSeconds,
            completed: false
        )
        NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: book.contentID)

        configureAudioSession()
        configureRemoteCommandsIfNeeded()
        loadArtwork(for: book)
        openPart(index: partIndex, absolutePosition: initialTime, autoplay: true,
                 previousSessionToStop: previousSession, beforeStart: flushPrevious)
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        guard book != nil else { return }
        player.pause()
        isPlaying = false
        syncProgress(force: true)
        updateNowPlayingInfo()
    }

    func resume() {
        guard book != nil else { return }
        configureAudioSession()
        if player.currentItem == nil {
            openPart(index: activePartIndex, absolutePosition: currentTime, autoplay: true)
            return
        }
        player.play()
        player.rate = Float(rate)
        isPlaying = true
        updateNowPlayingInfo()
    }

    func skip(by delta: Double) {
        guard let book else { return }
        let target = SiloAudiobookTimeline.clampedBookTime(currentTime + delta, duration: book.totalDurationSeconds)
        seek(to: target, autoplay: isPlaying)
    }

    func nextChapter() {
        guard let book, !book.chapters.isEmpty else { skip(by: 30); return }
        if let cur = currentChapter, let idx = book.chapters.firstIndex(of: cur), idx + 1 < book.chapters.count {
            seek(to: book.chapters[idx + 1].startSeconds, autoplay: isPlaying)
        }
    }

    func previousChapter() {
        guard let book, !book.chapters.isEmpty else { skip(by: -15); return }
        if let cur = currentChapter {
            if currentTime - cur.startSeconds > 5 {
                seek(to: cur.startSeconds, autoplay: isPlaying)
            } else if let idx = book.chapters.firstIndex(of: cur), idx > 0 {
                seek(to: book.chapters[idx - 1].startSeconds, autoplay: isPlaying)
            } else {
                seek(to: 0, autoplay: isPlaying)
            }
        }
    }

    func seek(to absoluteTime: Double, autoplay: Bool) {
        guard let book else { return }
        let target = SiloAudiobookTimeline.clampedBookTime(absoluteTime, duration: book.totalDurationSeconds)
        let targetPartIndex = max(0, SiloAudiobookTimeline.partIndex(in: book.parts, at: target))
        currentTime = target

        if targetPartIndex != activePartIndex || player.currentItem == nil {
            openPart(index: targetPartIndex, absolutePosition: target, autoplay: autoplay)
            return
        }
        let part = book.parts[targetPartIndex]
        let local = SiloAudiobookTimeline.localTime(in: part, for: target)
        let cm = CMTime(seconds: local, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if autoplay {
                    self.player.play()
                    self.player.rate = Float(self.rate)
                    self.isPlaying = true
                }
                self.syncProgress(force: true)
                self.updateNowPlayingInfo()
            }
        }
    }

    func setRate(_ newRate: Double) {
        let clamped = min(2.5, max(0.75, newRate))
        rate = clamped
        if let id = book?.contentID {
            defaults.set(clamped, forKey: Self.ratePrefix + id)
        }
        if isPlaying { player.rate = Float(clamped) }
        updateNowPlayingInfo()
    }

    func setSleepTimer(_ mode: TVAudiobookSleepMode) {
        cancelSleepTimer()
        sleepMode = mode
        switch mode {
        case .off:
            sleepRemainingSeconds = nil
        case .minutes(let mins):
            sleepRemainingSeconds = Double(mins * 60)
            sleepTask = Task { @MainActor [weak self] in
                while let self, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    guard self.isPlaying else { continue }
                    let next = (self.sleepRemainingSeconds ?? 0) - 1
                    if next <= 0 {
                        self.pause()
                        self.cancelSleepTimer()
                        return
                    }
                    self.sleepRemainingSeconds = next
                }
            }
        case .endOfChapter:
            sleepTargetChapterIndex = currentChapter?.index
            sleepRemainingSeconds = chapterRemainingSeconds
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepMode = .off
        sleepRemainingSeconds = nil
        sleepTargetChapterIndex = nil
    }

    func addBookmark(note: String = "") {
        guard let book else { return }
        let entry = SiloAudiobookBookmark(
            id: UUID(),
            contentID: book.contentID,
            positionSeconds: currentTime,
            chapterTitle: currentChapter?.title,
            note: note,
            createdAt: Date()
        )
        bookmarks.insert(entry, at: 0)
        saveBookmarks(bookmarks, for: book.contentID)
    }

    func removeBookmark(_ bookmark: SiloAudiobookBookmark) {
        guard let book else { return }
        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks(bookmarks, for: book.contentID)
    }

    func stop() {
        loadGeneration += 1
        loadTask?.cancel(); loadTask = nil
        artworkTask?.cancel(); artworkTask = nil
        cancelSleepTimer()

        let sessionToStop = siloSession
        let closingBook = book
        let closingClient = client
        let closingProfileID = serverProfileID
        let finalPos = currentTime

        siloSession = nil
        teardownItemObservers()
        _player?.pause()
        _player?.replaceCurrentItem(with: nil)

        if let closingBook, let closingProfileID, finalPos > 0 {
            SiloLocalAudiobookProgressStore.shared.save(
                profileID: closingProfileID,
                contentID: closingBook.contentID,
                title: closingBook.title,
                posterURL: closingBook.posterURL?.absoluteString,
                positionSeconds: finalPos,
                durationSeconds: closingBook.totalDurationSeconds,
                completed: false
            )
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: closingBook.contentID)
        }
        if let closingBook, let closingClient, finalPos > 0 {
            Task {
                try? await closingClient.syncAudiobookProgress(
                    contentID: closingBook.contentID,
                    positionSeconds: finalPos,
                    durationSeconds: closingBook.totalDurationSeconds
                )
            }
        }
        if let sessionToStop {
            Task { await sessionToStop.stop() }
        }

        isPlaying = false
        isLoading = false
        isExpanded = false
        error = nil
        book = nil
        client = nil
        serverProfileID = nil
        artworkImage = nil
        bookmarks = []
        currentTime = 0
        activePartIndex = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Part Opening & Observers

    private func openPart(index: Int,
                          absolutePosition: Double,
                          autoplay: Bool,
                          previousSessionToStop: SiloPlaybackSession? = nil,
                          beforeStart: (@Sendable () async -> Void)? = nil) {
        guard let book, let client, index >= 0, index < book.parts.count else { return }
        let part = book.parts[index]
        let localStart = SiloAudiobookTimeline.localTime(in: part, for: absolutePosition)

        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()

        isLoading = true
        error = nil
        activePartIndex = index

        let previousSession = previousSessionToStop ?? siloSession
        siloSession = nil
        teardownItemObservers()
        _player?.pause()

        loadTask = Task { [weak self] in
            guard let self else { return }
            if let beforeStart { await beforeStart() }
            if let previousSession { await previousSession.stop() }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }

            let session = SiloPlaybackSession()
            session.assetChanged = { [weak self] newAsset in
                guard let self, self.loadGeneration == generation else { return }
                self.installItem(url: newAsset.url, startAt: newAsset.lease.playerStart, autoplay: self.isPlaying || autoplay)
            }
            session.failed = { [weak self] message in
                guard let self, self.loadGeneration == generation else { return }
                self.isLoading = false
                self.error = message
            }

            do {
                let asset = try await session.open(
                    client: client,
                    fileID: part.fileID,
                    position: localStart,
                    mode: .audiobook,
                    progressPersistence: "client",
                    bestEffortProgress: true
                )
                guard !Task.isCancelled, self.loadGeneration == generation else {
                    await session.stop()
                    return
                }
                self.siloSession = session
                self.installItem(url: asset.url, startAt: asset.lease.playerStart, autoplay: autoplay)
            } catch {
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.isLoading = false
                self.isPlaying = false
                self.error = error.localizedDescription
            }
        }
    }

    private func installItem(url: URL, startAt: Double, autoplay: Bool) {
        teardownItemObservers()
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 30

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.error = nil
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    self.error = observed.error?.localizedDescription ?? "Could not play this audiobook."
                default: break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePartFinished()
            }
        }

        player.replaceCurrentItem(with: item)
        if startAt > 0.5 {
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoplay {
            player.play()
            player.rate = Float(rate)
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    private func handlePartFinished() {
        guard let book else { return }
        let nextIndex = activePartIndex + 1
        if nextIndex < book.parts.count {
            let nextPart = book.parts[nextIndex]
            openPart(index: nextIndex, absolutePosition: nextPart.startOffsetSeconds, autoplay: true)
        } else {
            isPlaying = false
            currentTime = book.totalDurationSeconds
            if let profileID = serverProfileID {
                SiloLocalAudiobookProgressStore.shared.markCompleted(
                    profileID: profileID, contentID: book.contentID, completed: true
                )
            }
            syncProgress(force: true)
            updateNowPlayingInfo()
        }
    }

    private func attachPeriodicObserver(to player: AVPlayer) {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, let part = self.activePart, time.isNumeric else { return }
                let local = max(0, time.seconds)
                let absolute = SiloAudiobookTimeline.clampedBookTime(
                    part.startOffsetSeconds + local,
                    duration: self.totalDuration
                )
                self.currentTime = absolute
                if self.sleepMode == .endOfChapter {
                    if let targetIdx = self.sleepTargetChapterIndex,
                       let curIdx = self.currentChapter?.index,
                       curIdx != targetIdx {
                        self.pause()
                        self.cancelSleepTimer()
                    } else {
                        self.sleepRemainingSeconds = self.chapterRemainingSeconds
                    }
                }
                self.syncProgress(force: false)
                self.updateNowPlayingInfo()
            }
        }
    }

    private func teardownItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func syncProgress(force: Bool) {
        guard let book, let profileID = serverProfileID, currentTime > 0 else { return }
        let now = Date()
        if !force {
            guard now.timeIntervalSince(lastSyncAt) >= 15, abs(currentTime - lastSyncedPosition) >= 5 else { return }
        }
        lastSyncAt = now
        lastSyncedPosition = currentTime
        let pos = currentTime
        let dur = book.totalDurationSeconds
        let contentID = book.contentID

        SiloLocalAudiobookProgressStore.shared.save(
            profileID: profileID,
            contentID: contentID,
            title: book.title,
            posterURL: book.posterURL?.absoluteString,
            positionSeconds: pos,
            durationSeconds: dur,
            completed: false
        )
        NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: contentID)

        if let client {
            Task {
                try? await client.syncAudiobookProgress(contentID: contentID, positionSeconds: pos, durationSeconds: dur)
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }

    private func configureRemoteCommandsIfNeeded() {
        guard !remoteConfigured else { return }
        remoteConfigured = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: -15) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: 30) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let book else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapter?.title ?? book.title,
            MPMediaItemPropertyAlbumTitle: book.title,
            MPMediaItemPropertyArtist: book.authorLine,
            MPMediaItemPropertyPlaybackDuration: totalDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0
        ]
        if let artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(for book: SiloAudiobookDetail) {
        artworkTask?.cancel()
        artworkImage = nil
        guard let url = book.posterURL else { return }
        artworkTask = Task { [weak self] in
            guard let img = await LineupArt.load(url, pixels: 900), !Task.isCancelled else { return }
            self?.artworkImage = img
            self?.updateNowPlayingInfo()
        }
    }

    private func savedRate(for contentID: String) -> Double {
        let stored = defaults.double(forKey: Self.ratePrefix + contentID)
        return stored >= 0.75 && stored <= 2.5 ? stored : 1.0
    }

    private func loadBookmarks(for contentID: String) -> [SiloAudiobookBookmark] {
        guard let data = defaults.data(forKey: Self.bookmarksPrefix + contentID),
              let items = try? JSONDecoder().decode([SiloAudiobookBookmark].self, from: data) else { return [] }
        return items
    }

    private func saveBookmarks(_ list: [SiloAudiobookBookmark], for contentID: String) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Self.bookmarksPrefix + contentID)
        }
    }
}

// MARK: - Full-Screen Living-Room Audiobook Player View (tvOS)

struct TVAudiobookPlayerView: View {
    private var player = TVAudiobookPlayer.shared
    @Environment(\.dismiss) private var dismiss

    @State private var choosingSpeed = false
    @State private var choosingSleep = false
    @State private var choosingChapter = false
    @State private var choosingBookmark = false
    @State private var bookmarkFlash = false

    private enum FocusID: Hashable {
        case prevChapter, back15, playPause, forward30, nextChapter
        case speed, sleep, chapters, bookmark, stop
    }
    @FocusState private var focus: FocusID?

    var body: some View {
        ZStack {
            backdrop

            if let book = player.book {
                HStack(alignment: .center, spacing: 84) {
                    // Left: Large square audiobook cover art
                    VStack(spacing: 24) {
                        ZStack {
                            if let image = player.artworkImage {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color.white.opacity(0.08)
                                Image(systemName: "headphones")
                                    .font(.system(size: 96, weight: .light))
                                    .foregroundStyle(Color.white.opacity(0.32))
                            }
                        }
                        .frame(width: 520, height: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 34, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.65), radius: 44, y: 24)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.96)
                        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: player.isPlaying)
                    }

                    // Right: Metadata, Chapter Progress, Transport, and Quick Tools
                    VStack(alignment: .leading, spacing: 30) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Text("AUDIOBOOK")
                                    .font(.inter(16, .heavy)).tracking(1.6)
                                    .foregroundStyle(LineupStyle.highlight)
                                if let remaining = player.sleepRemainingSeconds, player.sleepMode != .off {
                                    Label(SiloAudiobookTimeline.formatClock(remaining), systemImage: "moon.fill")
                                        .font(.interDigits(16, .bold))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .padding(.horizontal, 14).padding(.vertical, 5)
                                        .background(LineupStyle.highlight.opacity(0.22), in: Capsule())
                                }
                            }

                            Text(book.title)
                                .font(.inter(48, .black))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            Text(book.narratorLine.isEmpty ? book.authorLine : "\(book.authorLine) · Narrated by \(book.narratorLine)")
                                .font(.inter(24, .semibold))
                                .foregroundStyle(Color.white.opacity(0.72))
                                .lineLimit(2)

                            if let chapter = player.currentChapter {
                                Text(chapter.title)
                                    .font(.inter(22, .bold))
                                    .foregroundStyle(LineupStyle.highlight)
                                    .lineLimit(1)
                                    .padding(.top, 4)
                            }
                        }

                        if let error = player.error {
                            Text(error)
                                .font(.inter(20, .semibold))
                                .foregroundStyle(Color.orange)
                                .padding(16)
                                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }

                        progressSection

                        transportRow
                            .lineupFocusRegion()

                        toolsRow
                            .lineupFocusRegion()
                    }
                    .frame(maxWidth: 880, alignment: .leading)
                }
                .padding(.horizontal, 100)
            }
        }
        .ignoresSafeArea()
        .defaultFocus($focus, .playPause, priority: .userInitiated)
        .onPlayPauseCommand { player.togglePlayPause() }
        .onExitCommand { dismiss() }
        .tvChoices("Playback Speed", symbol: "gauge.with.dots.needle.67percent", isPresented: $choosingSpeed) {
            TVAudiobookPlayer.speedPresets.map { speed in
                let label = speed == 1.0 ? "1.0× (Normal)" : String(format: "%.2g×", speed)
                return TVChoice(label, id: "speed-\(speed)", isSelected: abs(player.rate - speed) < 0.01) {
                    player.setRate(speed)
                }
            }
        }
        .tvChoices("Sleep Timer", symbol: "moon.fill", isPresented: $choosingSleep) {
            let modes: [TVAudiobookSleepMode] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfChapter]
            return modes.map { mode in
                TVChoice(mode.label, id: "sleep-\(mode.label)", isSelected: player.sleepMode == mode) {
                    player.setSleepTimer(mode)
                }
            }
        }
        .tvChoices("Chapters", symbol: "list.bullet", isPresented: $choosingChapter) {
            player.chapters.map { chapter in
                let isCurrent = player.currentChapter?.id == chapter.id
                let label = "\(chapter.title) · \(SiloAudiobookTimeline.formatClock(chapter.durationSeconds))"
                return TVChoice(label, id: "ch-\(chapter.id)", isSelected: isCurrent) {
                    player.seek(to: chapter.startSeconds, autoplay: true)
                }
            }
        }
        .tvChoices("Bookmarks", symbol: "bookmark.fill", isPresented: $choosingBookmark) {
            var items: [TVChoice] = [
                TVChoice("Add Bookmark at \(SiloAudiobookTimeline.formatClock(player.currentTime))",
                         symbol: "plus.circle.fill", id: "add-bm") {
                    player.addBookmark()
                    bookmarkFlash = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        bookmarkFlash = false
                    }
                }
            ]
            items += player.bookmarks.map { bm in
                let label = "\(SiloAudiobookTimeline.formatClock(bm.positionSeconds))" + (bm.chapterTitle.map { " · \($0)" } ?? "")
                return TVChoice(label, symbol: "bookmark", id: "bm-\(bm.id.uuidString)") {
                    player.seek(to: bm.positionSeconds, autoplay: true)
                }
            }
            return items
        }
    }

    private var backdrop: some View {
        ZStack {
            LineupPresentationStyle.ground
            if let img = player.artworkImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 90, opaque: true)
                    .saturation(1.3)
                    .opacity(0.42)
            }
            LinearGradient(
                colors: [Color.black.opacity(0.35), Color.black.opacity(0.75)],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    private var progressSection: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.16))
                    Capsule()
                        .fill(LineupStyle.highlight)
                        .frame(width: max(12, geo.size.width * player.bookProgress))
                        .shadow(color: LineupStyle.highlight.opacity(0.5), radius: 8)
                }
            }
            .frame(height: 10)

            HStack {
                Text(SiloAudiobookTimeline.formatClock(player.currentTime))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
                Text("\(Int((player.bookProgress * 100).rounded()))% · \(SiloAudiobookTimeline.formatDuration(player.bookRemainingSeconds)) left")
                    .foregroundStyle(Color.white.opacity(0.62))
                Spacer()
                Text("-\(SiloAudiobookTimeline.formatClock(player.bookRemainingSeconds))")
                    .foregroundStyle(Color.white.opacity(0.76))
            }
            .font(.interDigits(20, .semibold))
        }
    }

    private var transportRow: some View {
        HStack(spacing: 24) {
            transportButton(symbol: "backward.end.fill", label: "Previous Chapter", id: .prevChapter, size: 78) {
                player.previousChapter()
            }
            transportButton(symbol: "gobackward.15", label: "Back 15 Seconds", id: .back15, size: 84) {
                player.skip(by: -15)
            }
            transportButton(
                symbol: player.isLoading ? "ellipsis" : (player.isPlaying ? "pause.fill" : "play.fill"),
                label: player.isPlaying ? "Pause" : "Play",
                id: .playPause,
                size: 104,
                prominent: true
            ) {
                player.togglePlayPause()
            }
            transportButton(symbol: "goforward.30", label: "Forward 30 Seconds", id: .forward30, size: 84) {
                player.skip(by: 30)
            }
            transportButton(symbol: "forward.end.fill", label: "Next Chapter", id: .nextChapter, size: 78) {
                player.nextChapter()
            }
        }
    }

    private func transportButton(symbol: String, label: String, id: FocusID, size: CGFloat,
                                 prominent: Bool = false, action: @escaping () -> Void) -> some View {
        let isFocused = focus == id
        return Button(action: action) {
            ZStack {
                Circle()
                    .fill(prominent
                          ? (isFocused ? Color.white : LineupStyle.highlight)
                          : (isFocused ? Color.white : Color.white.opacity(0.12)))
                Image(systemName: symbol)
                    .font(.system(size: prominent ? 38 : 28, weight: .bold, design: .rounded))
                    .foregroundStyle(isFocused ? Color.black : .white)
            }
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.white.opacity(isFocused ? 0.9 : 0.18), lineWidth: isFocused ? 3 : 1))
            .scaleEffect(isFocused ? 1.12 : 1.0)
            .shadow(color: isFocused ? Color.white.opacity(0.35) : Color.black.opacity(0.4), radius: isFocused ? 20 : 10, y: 6)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isFocused)
        }
        .lineupFlatButton()
        .focused($focus, equals: id)
        .accessibilityLabel(label)
    }

    private var toolsRow: some View {
        HStack(spacing: 18) {
            toolChip(title: String(format: "%.2g×", player.rate), symbol: "gauge.with.dots.needle.67percent",
                     id: .speed, active: abs(player.rate - 1.0) > 0.01) { choosingSpeed = true }
            toolChip(title: player.sleepMode == .off ? "Sleep" : player.sleepMode.label, symbol: "moon.fill",
                     id: .sleep, active: player.sleepMode != .off) { choosingSleep = true }
            if !player.chapters.isEmpty {
                toolChip(title: "Chapters", symbol: "list.bullet", id: .chapters, active: false) { choosingChapter = true }
            }
            toolChip(title: bookmarkFlash ? "Saved" : "Bookmarks", symbol: bookmarkFlash ? "checkmark" : "bookmark.fill",
                     id: .bookmark, active: bookmarkFlash || !player.bookmarks.isEmpty) { choosingBookmark = true }
            toolChip(title: "Stop", symbol: "stop.fill", id: .stop, active: false) {
                player.stop()
                dismiss()
            }
        }
    }

    private func toolChip(title: String, symbol: String, id: FocusID, active: Bool, action: @escaping () -> Void) -> some View {
        let isFocused = focus == id
        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(title)
                    .font(.inter(21, .bold))
            }
            .foregroundStyle(isFocused ? Color.black : (active ? LineupStyle.highlight : .white.opacity(0.88)))
            .padding(.horizontal, 24).frame(height: 58)
            .background(
                isFocused ? Color.white : (active ? LineupStyle.highlight.opacity(0.18) : Color.white.opacity(0.09)),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(isFocused ? 0.9 : 0.14), lineWidth: isFocused ? 2 : 1))
            .scaleEffect(isFocused ? 1.06 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isFocused)
        }
        .lineupFlatButton()
        .focused($focus, equals: id)
    }
}
#endif
