import Foundation
import AVFoundation
import MediaPlayer
import Observation
import UIKit

extension Notification.Name {
    static let lineupAudiobookDidStart = Notification.Name("Lineup.audiobookDidStart")
    static let lineupVideoPlaybackDidStart = Notification.Name("Lineup.videoPlaybackDidStart")
    static let lineupAudiobookProgressDidSync = Notification.Name("Lineup.audiobookProgressDidSync")
}

/// Sleep timer selection for the Audiobook Player.
enum AudiobookSleepTimerMode: Equatable, Hashable, Sendable {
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

/// App-wide native iOS Audiobook Player engine powered by AVPlayer,
/// MPNowPlayingInfoCenter, MPRemoteCommandCenter, and Silo v2/v3 playback.
///
/// Handles both single-file (`.m4b`, `.mp3`, `.flac`) and multi-part stitched
/// audiobooks seamlessly with true background audio, Lock Screen / CarPlay
/// controls, smart rewind, sleep timer with fade-out, per-book speed memory,
/// local bookmarks, and two-way Silo progress sync.
@MainActor
@Observable
final class MobileAudiobookPlayer {
    static let shared = MobileAudiobookPlayer()

    // MARK: - Active Book & Presentation

    private(set) var book: SiloAudiobookDetail?
    private(set) var serverProfileID: UUID?
    private(set) var artworkImage: UIImage?
    var isExpanded = false

    var hasActiveBook: Bool { book != nil }

    // MARK: - Playback State

    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var isSwitchingPart = false
    private(set) var error: String?
    private(set) var currentTime: Double = 0
    private(set) var bufferedTime: Double = 0
    private(set) var activePartIndex: Int = 0
    private(set) var rate: Double = 1.0
    private(set) var isPlayingOffline: Bool = false

    // MARK: - Preferences

    var skipBackSeconds: Int {
        didSet {
            defaults.set(skipBackSeconds, forKey: Self.skipBackKey)
            updateRemoteSkipIntervals()
        }
    }

    var skipForwardSeconds: Int {
        didSet {
            defaults.set(skipForwardSeconds, forKey: Self.skipForwardKey)
            updateRemoteSkipIntervals()
        }
    }

    var smartRewindEnabled: Bool {
        didSet { defaults.set(smartRewindEnabled, forKey: Self.smartRewindKey) }
    }

    var showChapterTimeline: Bool {
        didSet { defaults.set(showChapterTimeline, forKey: Self.chapterTimelineKey) }
    }

    // MARK: - Sleep Timer

    private(set) var sleepMode: AudiobookSleepTimerMode = .off
    private(set) var sleepRemainingSeconds: Double?

    // MARK: - Bookmarks

    private(set) var bookmarks: [SiloAudiobookBookmark] = []

    // MARK: - Computed Progress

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

    var sleepBadgeText: String? {
        switch sleepMode {
        case .off: return nil
        case .endOfChapter: return "Ch."
        case .minutes:
            guard let remaining = sleepRemainingSeconds else { return nil }
            let secs = max(0, Int(ceil(remaining)))
            let mins = secs / 60
            let rem = secs % 60
            return mins >= 60 ? "\(mins)m" : String(format: "%d:%02d", mins, rem)
        }
    }

    // MARK: - Private Internals

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client: SiloClient?
    @ObservationIgnored private var _player: AVPlayer?
    private var player: AVPlayer {
        if let existing = _player { return existing }
        let created = AVPlayer()
        created.automaticallyWaitsToMinimizeStalling = true
        _player = created
        return created
    }
    @ObservationIgnored private var siloSession: SiloPlaybackSession?
    @ObservationIgnored private var currentAsset: SiloPlaybackAsset?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var sleepDeadline: Date?
    @ObservationIgnored private var sleepChapterEnd: Double?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var itemEndObserver: NSObjectProtocol?
    @ObservationIgnored private var itemFailObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
    @ObservationIgnored private var videoStartObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastSyncAt = Date.distantPast
    @ObservationIgnored private var lastSyncedPosition: Double = -1
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var remoteCommandsInstalled = false
    @ObservationIgnored private var wasPlayingBeforeInterruption = false

    private static let skipBackKey = "Lineup.audiobook.skipBack"
    private static let skipForwardKey = "Lineup.audiobook.skipForward"
    private static let smartRewindKey = "Lineup.audiobook.smartRewind"
    private static let chapterTimelineKey = "Lineup.audiobook.chapterTimeline"

    static let speedPresets: [Double] = [0.75, 0.85, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    static let skipBackOptions: [Int] = [10, 15, 30]
    static let skipForwardOptions: [Int] = [15, 30, 45, 60]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedBack = defaults.integer(forKey: Self.skipBackKey)
        self.skipBackSeconds = savedBack > 0 ? savedBack : 15
        let savedForward = defaults.integer(forKey: Self.skipForwardKey)
        self.skipForwardSeconds = savedForward > 0 ? savedForward : 30
        if defaults.object(forKey: Self.smartRewindKey) != nil {
            self.smartRewindEnabled = defaults.bool(forKey: Self.smartRewindKey)
        } else {
            self.smartRewindEnabled = true
        }
        if defaults.object(forKey: Self.chapterTimelineKey) != nil {
            self.showChapterTimeline = defaults.bool(forKey: Self.chapterTimelineKey)
        } else {
            self.showChapterTimeline = true
        }
        installSystemObservers()
    }

    // MARK: - Public Actions

    /// Starts or resumes a downloaded audiobook straight from local storage,
    /// working even with zero network connection (Airplane Mode).
    func playDownloaded(_ record: SiloLocalDownloadRecord,
                        client: SiloClient? = nil,
                        startAt: Double? = nil,
                        openPlayer: Bool = true) {
        let detail: SiloAudiobookDetail
        if let saved = record.audiobookDetail {
            detail = saved
        } else {
            let duration = max(record.durationSeconds, 1)
            let part = SiloAudiobookPart(
                index: 0,
                fileID: record.mediaFileID ?? record.id,
                fileName: record.title,
                container: "m4b",
                codecAudio: "aac",
                bitrate: 0,
                fileSize: record.effectiveByteSize,
                durationSeconds: duration,
                startOffsetSeconds: 0,
                endOffsetSeconds: duration,
                rawChapters: []
            )
            let authors = record.authorLine.map { [SiloAudiobookPerson(id: "author:0", name: $0, photoURL: nil)] } ?? []
            let narrators = record.narratorLine.map { [SiloAudiobookPerson(id: "narrator:0", name: $0, photoURL: nil)] } ?? []
            detail = SiloAudiobookDetail(
                contentID: record.contentID,
                title: record.title,
                overview: record.overview,
                year: record.year,
                genres: record.genres,
                publisher: nil,
                posterURL: record.remotePosterURL.flatMap(URL.init(string:)),
                backdropURL: nil,
                authors: authors,
                narrators: narrators,
                series: nil,
                otherNarrations: [],
                alsoByAuthor: [],
                similar: [],
                parts: [part],
                chapters: [],
                totalDurationSeconds: duration,
                resumePositionSeconds: 0,
                isPlayed: false,
                isFavorite: false,
                inWatchlist: false
            )
        }
        play(book: detail, client: client, profileID: record.serverProfileID, startAt: startAt, openPlayer: openPlayer)
    }

    /// Starts or resumes an audiobook. If the same book is already loaded and
    /// `startAt` is nil, resumes immediately without tearing down the stream.
    func play(book: SiloAudiobookDetail,
              client: SiloClient?,
              profileID: UUID,
              startAt: Double? = nil,
              openPlayer: Bool = true) {
        guard !book.parts.isEmpty else {
            self.error = "This audiobook has no playable audio files on your Silo server."
            return
        }

        if openPlayer { isExpanded = true }

        // Same book already loaded: seek or resume in place.
        if self.book?.contentID == book.contentID, self.serverProfileID == profileID,
           (siloSession != nil || isPlayingOffline) {
            self.book = book
            if let client { self.client = client }
            if let startAt {
                seek(to: startAt, autoplay: true)
            } else if !isPlaying {
                resume()
            }
            return
        }

        // Switching to a new audiobook: save outgoing book locally AND flush to Silo
        // so both books remain tracked in Continue Listening simultaneously.
        let previousSession = siloSession
        let previousBook = self.book
        let previousClient = self.client
        let previousProfileID = self.serverProfileID
        let previousPosition = max(currentTime, previousBook != nil ? 1.0 : 0)
        siloSession = nil
        currentAsset = nil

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
        self.pausedAt = nil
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
        self.bufferedTime = initialTime
        let partIndex = SiloAudiobookTimeline.partIndex(in: book.parts, at: initialTime)
        self.activePartIndex = max(0, partIndex)

        // Immediately record this book locally as active so it appears in Continue Listening right away.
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

        loadArtwork(url: book.posterURL)
        installRemoteCommands()
        openPart(index: self.activePartIndex,
                 absolutePosition: initialTime,
                 autoplay: true,
                 previousSessionToStop: previousSession,
                 beforeStart: flushPrevious)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        guard book != nil else { return }
        pausedAt = Date()
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
        syncProgressNow(paused: true)
    }

    func resume() {
        guard let book else { return }
        // If playback previously errored or reached the end with no live session/item, reopen cleanly.
        if (!isPlayingOffline && siloSession == nil) || player.currentItem == nil {
            let restartAt = (currentTime >= max(0, book.totalDurationSeconds - 2)) ? 0 : currentTime
            let idx = max(0, SiloAudiobookTimeline.partIndex(in: book.parts, at: restartAt))
            openPart(index: idx, absolutePosition: restartAt, autoplay: true)
            return
        }

        // Apply Smart Rewind after a pause so you never lose context.
        if smartRewindEnabled, let pausedSince = pausedAt {
            let elapsed = Date().timeIntervalSince(pausedSince)
            let rewind = SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: elapsed)
            pausedAt = nil
            if rewind > 0 {
                let target = max(0, currentTime - rewind)
                seek(to: target, autoplay: true)
                return
            }
        }
        pausedAt = nil

        activateAudioSession()
        NotificationCenter.default.post(name: .lineupAudiobookDidStart, object: nil)
        player.volume = 1.0
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        updateNowPlayingInfo()
        syncSessionSample(paused: false)
    }

    func skipBackward() {
        skip(by: -Double(skipBackSeconds))
    }

    func skipForward() {
        skip(by: Double(skipForwardSeconds))
    }

    func skip(by delta: Double) {
        guard let book else { return }
        pausedAt = nil
        let target = SiloAudiobookTimeline.clampedBookTime(currentTime + delta, duration: book.totalDurationSeconds)
        seek(to: target, autoplay: isPlaying)
    }

    func nextChapter() {
        guard let target = SiloAudiobookTimeline.nextChapterStart(in: chapters, after: currentChapter) else { return }
        pausedAt = nil
        seek(to: target, autoplay: isPlaying || true)
    }

    func previousChapter() {
        guard let target = SiloAudiobookTimeline.previousChapterStart(
            in: chapters,
            current: currentChapter,
            currentTime: currentTime
        ) else { return }
        pausedAt = nil
        seek(to: target, autoplay: isPlaying)
    }

    func jumpToChapter(_ chapter: SiloAudiobookChapter) {
        pausedAt = nil
        seek(to: chapter.startSeconds, autoplay: true)
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func scrub(to absoluteSeconds: Double) {
        guard let book else { return }
        currentTime = SiloAudiobookTimeline.clampedBookTime(absoluteSeconds, duration: book.totalDurationSeconds)
    }

    func endScrubbing(at absoluteSeconds: Double) {
        isScrubbing = false
        pausedAt = nil
        seek(to: absoluteSeconds, autoplay: isPlaying)
    }

    func seek(to absoluteSeconds: Double, autoplay: Bool) {
        guard let book, !book.parts.isEmpty else { return }
        let target = SiloAudiobookTimeline.clampedBookTime(absoluteSeconds, duration: book.totalDurationSeconds)
        let targetPartIndex = max(0, SiloAudiobookTimeline.partIndex(in: book.parts, at: target))
        currentTime = target

        // Different part: seamlessly tear down old part session and open target part.
        if targetPartIndex != activePartIndex || (!isPlayingOffline && siloSession == nil) || player.currentItem == nil {
            activePartIndex = targetPartIndex
            openPart(index: targetPartIndex, absolutePosition: target, autoplay: autoplay)
            return
        }

        guard let part = activePart else { return }
        let localTarget = SiloAudiobookTimeline.localTime(in: part, for: target)

        // If Silo returned a server-reanchor stream that cannot seek freely, ask Silo to reanchor.
        if let asset = currentAsset, asset.requiresServerSeek, let session = siloSession {
            isLoading = true
            session.seek(to: localTarget)
            updateNowPlayingInfo()
            return
        }

        let offset = currentAsset?.lease.timelineOffset ?? 0
        let playerTarget = max(0, localTarget - offset)
        let cmTime = CMTime(seconds: playerTarget, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if autoplay {
                    self.activateAudioSession()
                    NotificationCenter.default.post(name: .lineupAudiobookDidStart, object: nil)
                    self.player.playImmediately(atRate: Float(self.rate))
                    self.isPlaying = true
                }
                self.updateNowPlayingInfo()
                self.syncProgressNow(paused: !self.isPlaying)
            }
        }
    }

    func setRate(_ newRate: Double) {
        let clamped = min(3.0, max(0.5, (newRate * 20).rounded() / 20))
        rate = clamped
        if let contentID = book?.contentID {
            defaults.set(clamped, forKey: rateKey(for: contentID))
        }
        if isPlaying {
            player.rate = Float(clamped)
        }
        updateNowPlayingInfo()
    }

    // MARK: - Sleep Timer

    func setSleepTimer(_ mode: AudiobookSleepTimerMode) {
        cancelSleepTimer()
        sleepMode = mode
        switch mode {
        case .off:
            return
        case .minutes(let mins):
            let deadline = Date().addingTimeInterval(Double(mins) * 60)
            sleepDeadline = deadline
            sleepRemainingSeconds = Double(mins) * 60
            startSleepCountdownTask()
        case .endOfChapter:
            sleepChapterEnd = currentChapter?.endSeconds
            sleepRemainingSeconds = chapterRemainingSeconds
            startSleepCountdownTask()
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepMode = .off
        sleepDeadline = nil
        sleepChapterEnd = nil
        sleepRemainingSeconds = nil
        _player?.volume = 1.0
    }

    private func startSleepCountdownTask() {
        sleepTask?.cancel()
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                switch self.sleepMode {
                case .off:
                    return
                case .minutes:
                    guard let deadline = self.sleepDeadline else { return }
                    let remaining = deadline.timeIntervalSinceNow
                    self.sleepRemainingSeconds = max(0, remaining)
                    if remaining <= 3.0 && remaining > 0 && self.isPlaying {
                        self.player.volume = Float(max(0.08, remaining / 3.0))
                    }
                    if remaining <= 0 {
                        self.pause()
                        self.cancelSleepTimer()
                        return
                    }
                case .endOfChapter:
                    let targetEnd = self.sleepChapterEnd ?? self.currentChapter?.endSeconds ?? self.totalDuration
                    let remaining = max(0, (targetEnd - self.currentTime) / max(0.5, self.rate))
                    self.sleepRemainingSeconds = remaining
                    if remaining <= 3.0 && remaining > 0 && self.isPlaying {
                        self.player.volume = Float(max(0.08, remaining / 3.0))
                    }
                    if self.currentTime >= targetEnd - 0.35 {
                        self.pause()
                        self.cancelSleepTimer()
                        return
                    }
                }
            }
        }
    }

    // MARK: - Bookmarks

    func addBookmark(note: String = "") {
        guard let book else { return }
        let entry = SiloAudiobookBookmark(
            contentID: book.contentID,
            positionSeconds: currentTime,
            chapterTitle: currentChapter?.title,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        bookmarks.insert(entry, at: 0)
        bookmarks.sort { $0.positionSeconds < $1.positionSeconds }
        saveBookmarks(bookmarks, for: book.contentID)
    }

    func deleteBookmark(_ bookmark: SiloAudiobookBookmark) {
        guard let book else { return }
        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks(bookmarks, for: book.contentID)
    }

    func jumpToBookmark(_ bookmark: SiloAudiobookBookmark) {
        pausedAt = nil
        seek(to: bookmark.positionSeconds, autoplay: true)
    }

    // MARK: - Mark Finished / Close

    func markFinished() async {
        guard let book, let client else { return }
        if let profileID = serverProfileID {
            SiloLocalAudiobookProgressStore.shared.markCompleted(profileID: profileID, contentID: book.contentID, completed: true)
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: book.contentID)
        }
        try? await client.setPlayed(userID: "", itemID: book.contentID, isPlayed: true)
    }

    func retry() {
        guard let book else { return }
        error = nil
        let idx = max(0, SiloAudiobookTimeline.partIndex(in: book.parts, at: currentTime))
        openPart(index: idx, absolutePosition: currentTime, autoplay: true)
    }

    func close() {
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
        currentAsset = nil
        teardownPlayerItemObservers()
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
        isPlayingOffline = false
        isLoading = false
        isSwitchingPart = false
        isExpanded = false
        error = nil
        book = nil
        client = nil
        serverProfileID = nil
        artworkImage = nil
        bookmarks = []
        currentTime = 0
        bufferedTime = 0
        activePartIndex = 0
        pausedAt = nil

        clearRemoteCommandsAndNowPlaying()
    }

    // MARK: - Part Session Management

    private func openPart(index: Int,
                          absolutePosition: Double,
                          autoplay: Bool,
                          previousSessionToStop: SiloPlaybackSession? = nil,
                          beforeStart: (@Sendable () async -> Void)? = nil) {
        guard let book, index >= 0, index < book.parts.count else { return }
        let part = book.parts[index]
        let localStart = SiloAudiobookTimeline.localTime(in: part, for: absolutePosition)
        let localPartURL = serverProfileID.flatMap {
            MobileSiloDownloadManager.shared.localAudiobookPartURL(
                profileID: $0,
                contentID: book.contentID,
                partIndex: index
            )
        }

        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()

        isLoading = localPartURL == nil
        isSwitchingPart = siloSession != nil || previousSessionToStop != nil || isPlayingOffline
        error = nil
        activePartIndex = index

        let previousSession = previousSessionToStop ?? siloSession
        siloSession = nil
        currentAsset = nil
        isPlayingOffline = localPartURL != nil
        teardownPlayerItemObservers()
        _player?.pause()

        if let localPartURL {
            loadTask = Task { [weak self] in
                guard let self else { return }
                if let beforeStart { await beforeStart() }
                if let previousSession { await previousSession.stop() }
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.installLocalFile(url: localPartURL, startAt: localStart, autoplay: autoplay)
            }
            return
        }

        guard let client else {
            isLoading = false
            isSwitchingPart = false
            isPlaying = false
            error = "Connect to your Silo server or download this audiobook to play offline."
            return
        }

        loadTask = Task { [weak self] in
            guard let self else { return }
            if let beforeStart {
                await beforeStart()
            }
            if let previousSession {
                await previousSession.stop()
            }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }

            let session = SiloPlaybackSession()
            session.assetChanged = { [weak self] newAsset in
                guard let self, self.loadGeneration == generation else { return }
                self.installAsset(newAsset, part: part, autoplay: self.isPlaying || autoplay)
            }
            session.failed = { [weak self] message in
                guard let self, self.loadGeneration == generation else { return }
                self.isLoading = false
                self.isSwitchingPart = false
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
                self.installAsset(asset, part: part, autoplay: autoplay)
            } catch {
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.isLoading = false
                self.isSwitchingPart = false
                self.isPlaying = false
                self.error = error.localizedDescription
            }
        }
    }

    private func installLocalFile(url: URL, startAt: Double, autoplay: Bool) {
        currentAsset = nil
        isPlayingOffline = true
        installPlayerItem(url: url, startAt: startAt, autoplay: autoplay)
    }

    private func installAsset(_ asset: SiloPlaybackAsset, part: SiloAudiobookPart, autoplay: Bool) {
        currentAsset = asset
        isPlayingOffline = false
        installPlayerItem(url: asset.url, startAt: asset.lease.playerStart, autoplay: autoplay)
    }

    private func installPlayerItem(url: URL, startAt: Double, autoplay: Bool) {
        teardownPlayerItemObservers()

        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 30

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.isSwitchingPart = false
                    self.error = nil
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isLoading = false
                    self.isSwitchingPart = false
                    self.isPlaying = false
                    self.error = observed.error?.localizedDescription ?? "This audio stream could not be played."
                default:
                    break
                }
            }
        }

        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handlePartFinished()
            }
        }

        itemFailObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                self.isPlaying = false
                self.error = message ?? "Audio playback was interrupted."
            }
        }

        player.replaceCurrentItem(with: item)
        installPeriodicTimeObserver()

        let beginPlayback: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.isLoading = false
            self.isSwitchingPart = false
            if autoplay {
                self.activateAudioSession()
                NotificationCenter.default.post(name: .lineupAudiobookDidStart, object: nil)
                self.player.volume = 1.0
                self.player.playImmediately(atRate: Float(self.rate))
                self.isPlaying = true
                self.syncSessionSample(paused: false)
            } else {
                self.isPlaying = false
            }
            self.updateNowPlayingInfo()
        }

        if startAt > 0.25 {
            let cm = CMTime(seconds: startAt, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                Task { @MainActor in beginPlayback() }
            }
        } else {
            beginPlayback()
        }
    }

    private func handlePartFinished() {
        guard let book else { return }
        let nextIndex = activePartIndex + 1
        if nextIndex < book.parts.count {
            let nextPart = book.parts[nextIndex]
            currentTime = nextPart.startOffsetSeconds
            if sleepMode == .endOfChapter, let sleepEnd = sleepChapterEnd, currentTime >= sleepEnd - 0.5 {
                pause()
                cancelSleepTimer()
                return
            }
            openPart(index: nextIndex, absolutePosition: nextPart.startOffsetSeconds, autoplay: true)
        } else {
            // Reached the end of the entire audiobook!
            isPlaying = false
            currentTime = book.totalDurationSeconds
            cancelSleepTimer()
            updateNowPlayingInfo()
            if let profileID = serverProfileID {
                SiloLocalAudiobookProgressStore.shared.markCompleted(profileID: profileID, contentID: book.contentID, completed: true)
                NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: book.contentID)
            }
            let finishedClient = client
            let finishedSession = siloSession
            siloSession = nil
            currentAsset = nil
            Task {
                if let finishedClient {
                    try? await finishedClient.syncAudiobookProgress(
                        contentID: book.contentID,
                        positionSeconds: book.totalDurationSeconds,
                        durationSeconds: book.totalDurationSeconds
                    )
                    try? await finishedClient.setPlayed(userID: "", itemID: book.contentID, isPlayed: true)
                }
                await finishedSession?.stop()
            }
        }
    }

    // MARK: - Observers & Progress Sync

    private func installPeriodicTimeObserver() {
        if let timeObserver {
            _player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.handleTimeTick(time)
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isLoading = false
                case .paused:
                    self.isPlaying = false
                case .waitingToPlayAtSpecifiedRate:
                    if self.book != nil { self.isLoading = true }
                @unknown default:
                    break
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    private func teardownPlayerItemObservers() {
        statusObservation?.invalidate(); statusObservation = nil
        timeControlObservation?.invalidate(); timeControlObservation = nil
        if let timeObserver {
            _player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let itemEndObserver {
            NotificationCenter.default.removeObserver(itemEndObserver)
            self.itemEndObserver = nil
        }
        if let itemFailObserver {
            NotificationCenter.default.removeObserver(itemFailObserver)
            self.itemFailObserver = nil
        }
    }

    private func handleTimeTick(_ cmTime: CMTime) {
        guard !isScrubbing, let book, let part = activePart else { return }
        let seconds = cmTime.seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        let offset = currentAsset?.lease.timelineOffset ?? 0
        let absolute = SiloAudiobookTimeline.absoluteTime(
            part: part,
            timelineOffsetSeconds: offset,
            playerSeconds: seconds
        )
        currentTime = SiloAudiobookTimeline.clampedBookTime(absolute, duration: book.totalDurationSeconds)

        if let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue {
            let bufferedEnd = CMTimeGetSeconds(CMTimeAdd(range.start, range.duration))
            if bufferedEnd.isFinite, bufferedEnd >= 0 {
                bufferedTime = SiloAudiobookTimeline.clampedBookTime(
                    part.startOffsetSeconds + offset + bufferedEnd,
                    duration: book.totalDurationSeconds
                )
            }
        }

        // Sync global position to Silo promptly once playback advances past 1s,
        // then every 10 seconds during active listening.
        if isPlaying, currentTime >= 1.0,
           (lastSyncedPosition < 0 || Date().timeIntervalSince(lastSyncAt) >= 10) {
            syncProgressNow(paused: false)
        }
        updateNowPlayingInfo()
    }

    private func syncSessionSample(paused: Bool) {
        guard let part = activePart, let session = siloSession else { return }
        let local = SiloAudiobookTimeline.localTime(in: part, for: currentTime)
        session.sample(position: local, paused: paused)
    }

    private func syncProgressNow(paused: Bool) {
        guard let book, (siloSession != nil || isPlayingOffline) else { return }
        let position = currentTime
        let duration = book.totalDurationSeconds
        lastSyncAt = Date()
        syncSessionSample(paused: paused)
        guard position >= 0.5 else { return }
        guard abs(position - lastSyncedPosition) >= 1.0 || paused else { return }
        lastSyncedPosition = position
        let contentID = book.contentID
        if let profileID = serverProfileID {
            SiloLocalAudiobookProgressStore.shared.save(
                profileID: profileID,
                contentID: contentID,
                title: book.title,
                posterURL: book.posterURL?.absoluteString,
                positionSeconds: position,
                durationSeconds: duration,
                completed: false
            )
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: contentID)
            if isPlayingOffline || client == nil {
                MobileSiloDownloadManager.shared.queueOfflineProgress(
                    profileID: profileID,
                    mediaItemID: contentID,
                    positionSeconds: position,
                    durationSeconds: duration,
                    isAudiobook: true
                )
            }
        }
        if let client {
            Task {
                do {
                    try await client.syncAudiobookProgress(
                        contentID: contentID,
                        positionSeconds: position,
                        durationSeconds: duration
                    )
                } catch {
                    if let profileID = await MainActor.run(body: { self.serverProfileID }) {
                        await MainActor.run {
                            MobileSiloDownloadManager.shared.queueOfflineProgress(
                                profileID: profileID,
                                mediaItemID: contentID,
                                positionSeconds: position,
                                durationSeconds: duration,
                                isAudiobook: true
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Audio Session, Lock Screen & System Observers

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.allowAirPlay, .allowBluetoothA2DP])
        try? session.setActive(true)
    }

    private func installSystemObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self, self.book != nil else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                    if self.wasPlayingBeforeInterruption, options.contains(.shouldResume) {
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor in
                if self?.isPlaying == true { self?.pause() }
            }
        }

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.book != nil else { return }
                self.syncProgressNow(paused: !self.isPlaying)
            }
        }

        videoStartObserver = NotificationCenter.default.addObserver(
            forName: .lineupVideoPlaybackDidStart,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true { self?.pause() }
            }
        }
    }

    private func installRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackSeconds)]
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: -(interval ?? Double(self.skipBackSeconds)))
            }
            return .success
        }

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: interval ?? Double(self.skipForwardSeconds))
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextChapter() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousChapter() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let targetSeconds = posEvent.positionTime
            Task { @MainActor in
                guard let self else { return }
                if let chapter = self.currentChapter {
                    self.seek(to: chapter.startSeconds + targetSeconds, autoplay: self.isPlaying)
                } else {
                    self.seek(to: targetSeconds, autoplay: self.isPlaying)
                }
            }
            return .success
        }

        center.changePlaybackRateCommand.isEnabled = true
        center.changePlaybackRateCommand.supportedPlaybackRates = Self.speedPresets.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let rateEvent = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let chosen = Double(rateEvent.playbackRate)
            Task { @MainActor in self?.setRate(chosen) }
            return .success
        }
    }

    private func updateRemoteSkipIntervals() {
        guard remoteCommandsInstalled else { return }
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackSeconds)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
    }

    private func clearRemoteCommandsAndNowPlaying() {
        if remoteCommandsInstalled {
            let center = MPRemoteCommandCenter.shared()
            for command in [
                center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
                center.skipBackwardCommand, center.skipForwardCommand,
                center.nextTrackCommand, center.previousTrackCommand,
                center.changePlaybackPositionCommand, center.changePlaybackRateCommand
            ] as [MPRemoteCommand] {
                command.removeTarget(nil)
                command.isEnabled = false
            }
            remoteCommandsInstalled = false
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlayingInfo() {
        guard let book else { return }
        var info: [String: Any] = [:]
        if let chapter = currentChapter {
            info[MPMediaItemPropertyTitle] = chapter.title
            info[MPMediaItemPropertyAlbumTitle] = book.title
            info[MPMediaItemPropertyPlaybackDuration] = chapter.durationSeconds
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = chapterElapsedSeconds
        } else {
            info[MPMediaItemPropertyTitle] = book.title
            info[MPMediaItemPropertyPlaybackDuration] = book.totalDurationSeconds
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        }
        let artistParts = [book.authorLine, book.narratorLine].filter { !$0.isEmpty }
        if !artistParts.isEmpty {
            info[MPMediaItemPropertyArtist] = artistParts.joined(separator: " • ")
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        if let artworkImage {
            let image = artworkImage
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(url: URL?) {
        artworkTask?.cancel()
        artworkImage = nil
        if let profileID = serverProfileID, let contentID = book?.contentID,
           let rec = MobileSiloDownloadManager.shared.record(forAudiobook: contentID, profileID: profileID),
           let localPoster = MobileSiloDownloadManager.shared.localPosterURL(for: rec),
           let data = try? Data(contentsOf: localPoster),
           let image = UIImage(data: data) {
            artworkImage = image
            updateNowPlayingInfo()
            return
        }
        guard let url else { return }
        artworkTask = Task { [weak self] in
            if let loaded = await LineupArt.load(url, pixels: 900) {
                guard !Task.isCancelled else { return }
                self?.artworkImage = loaded
                self?.updateNowPlayingInfo()
            }
        }
    }

    // MARK: - Persistence Helpers

    private func rateKey(for contentID: String) -> String {
        "Lineup.audiobook.rate." + contentID
    }

    private func savedRate(for contentID: String) -> Double {
        let stored = defaults.double(forKey: rateKey(for: contentID))
        return stored >= 0.5 && stored <= 3.0 ? stored : 1.0
    }

    private func bookmarksKey(for contentID: String) -> String {
        "Lineup.audiobook.bookmarks." + contentID
    }

    private func loadBookmarks(for contentID: String) -> [SiloAudiobookBookmark] {
        guard let data = defaults.data(forKey: bookmarksKey(for: contentID)),
              let decoded = try? JSONDecoder().decode([SiloAudiobookBookmark].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.positionSeconds < $1.positionSeconds }
    }

    private func saveBookmarks(_ list: [SiloAudiobookBookmark], for contentID: String) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: bookmarksKey(for: contentID))
        }
    }
}
