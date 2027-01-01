import Foundation
import Observation
import UIKit

// MARK: - Durable Local Storage (Application Support, Excluded from iCloud Backup)

/// Manages durable on-disk metadata and media files for Silo offline downloads.
/// All paths stored in `SiloLocalDownloadRecord` are relative to `rootDirectory`
/// so iOS container UUID rotations across updates never break downloaded files.
final class SiloDownloadLocalStore: @unchecked Sendable {
    let rootDirectory: URL
    private let fm = FileManager.default

    private var indexURL: URL { rootDirectory.appendingPathComponent("downloads-index.json") }
    private var progressQueueURL: URL { rootDirectory.appendingPathComponent("offline-progress.json") }
    private var pendingDeletesURL: URL { rootDirectory.appendingPathComponent("pending-deletes.json") }

    init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = base.appendingPathComponent("LineupSiloDownloads", isDirectory: true)
        }
        ensureRootDirectory()
    }

    private func ensureRootDirectory() {
        if !fm.fileExists(atPath: rootDirectory.path) {
            try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        }
        var url = rootDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func folderURL(for folderName: String) -> URL {
        let dir = rootDirectory.appendingPathComponent(folderName, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func fileURL(relativePath: String) -> URL {
        rootDirectory.appendingPathComponent(relativePath)
    }

    func fileExists(relativePath: String) -> Bool {
        fm.fileExists(atPath: fileURL(relativePath: relativePath).path)
    }

    func fileSize(relativePath: String) -> Int64 {
        let path = fileURL(relativePath: relativePath).path
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    /// Computes total bytes stored on disk inside a download's folder.
    func folderDiskUsage(folderName: String) -> Int64 {
        let dir = rootDirectory.appendingPathComponent(folderName, isDirectory: true)
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    /// Moves a temporary file (e.g. from `URLSessionDownloadTask`) atomically
    /// into durable storage under `<folderName>/<fileName>`. Must be called
    /// synchronously inside `didFinishDownloadingTo`.
    func moveDownloadedFile(from temporaryURL: URL, folderName: String, fileName: String) throws -> (relativePath: String, byteCount: Int64) {
        let dir = folderURL(for: folderName)
        let destination = dir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: temporaryURL, to: destination)
        let relative = "\(folderName)/\(fileName)"
        return (relative, fileSize(relativePath: relative))
    }

    func writeAsset(_ data: Data, folderName: String, subfolder: String?, fileName: String) throws -> String {
        var dir = folderURL(for: folderName)
        if let subfolder, !subfolder.isEmpty {
            dir = dir.appendingPathComponent(subfolder, isDirectory: true)
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
        let destination = dir.appendingPathComponent(fileName)
        try data.write(to: destination, options: .atomic)
        if let subfolder, !subfolder.isEmpty {
            return "\(folderName)/\(subfolder)/\(fileName)"
        }
        return "\(folderName)/\(fileName)"
    }

    func writeManifest(_ manifest: SiloDownloadManifest, folderName: String) throws -> String {
        let data = try JSONEncoder().encode(manifest)
        return try writeAsset(data, folderName: folderName, subfolder: nil, fileName: "manifest.json")
    }

    func readManifest(relativePath: String) -> SiloDownloadManifest? {
        guard let data = try? Data(contentsOf: fileURL(relativePath: relativePath)) else { return nil }
        return try? JSONDecoder().decode(SiloDownloadManifest.self, from: data)
    }

    func removeFolder(folderName: String) {
        let dir = rootDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: dir)
    }

    // MARK: Index Persistence

    func loadRecords() -> [SiloLocalDownloadRecord] {
        guard let data = try? Data(contentsOf: indexURL),
              let records = try? JSONDecoder().decode([SiloLocalDownloadRecord].self, from: data) else {
            return []
        }
        return records
    }

    func saveRecords(_ records: [SiloLocalDownloadRecord]) {
        ensureRootDirectory()
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    func loadOfflineProgress() -> [SiloOfflineProgressEvent] {
        guard let data = try? Data(contentsOf: progressQueueURL),
              let items = try? JSONDecoder().decode([SiloOfflineProgressEvent].self, from: data) else {
            return []
        }
        return items
    }

    func saveOfflineProgress(_ events: [SiloOfflineProgressEvent]) {
        ensureRootDirectory()
        guard let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: progressQueueURL, options: .atomic)
    }

    func loadPendingDeletes() -> [SiloPendingDownloadDelete] {
        guard let data = try? Data(contentsOf: pendingDeletesURL),
              let items = try? JSONDecoder().decode([SiloPendingDownloadDelete].self, from: data) else {
            return []
        }
        return items
    }

    func savePendingDeletes(_ deletes: [SiloPendingDownloadDelete]) {
        ensureRootDirectory()
        guard let data = try? JSONEncoder().encode(deletes) else { return }
        try? data.write(to: pendingDeletesURL, options: .atomic)
    }
}

// MARK: - Native Background Download Manager

@MainActor
@Observable
final class MobileSiloDownloadManager {
    static let shared = MobileSiloDownloadManager()
    static let backgroundSessionIdentifier = "com.nulldev85.Lineup.siloDownloads"
    static let maxConcurrentMediaTransfers = 2

    private(set) var records: [SiloLocalDownloadRecord] = []
    private(set) var capabilitiesByProfile: [UUID: SiloDownloadCapability] = [:]
    private(set) var capabilityErrorsByProfile: [UUID: String] = [:]
    private(set) var offlineProgressQueue: [SiloOfflineProgressEvent] = []
    private(set) var pendingDeletes: [SiloPendingDownloadDelete] = []
    var wifiOnlyDownloads: Bool {
        didSet { UserDefaults.standard.set(wifiOnlyDownloads, forKey: Self.wifiOnlyKey) }
    }
    private(set) var lastNotice: String?

    @ObservationIgnored let store: SiloDownloadLocalStore
    @ObservationIgnored private var _backgroundSession: URLSession?
    @ObservationIgnored private var _sessionDelegate: SiloDownloadSessionDelegate?
    @ObservationIgnored private var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var resumeDataByRecordID: [String: Data] = [:]
    @ObservationIgnored private var clientsByProfile: [UUID: SiloClient] = [:]
    @ObservationIgnored private var preparationPollTask: Task<Void, Never>?
    @ObservationIgnored private var lastProgressEmit: [String: Date] = [:]
    @ObservationIgnored private var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var activeFileNameByTaskKey: [String: String] = [:]

    private static let wifiOnlyKey = "Lineup.siloDownloads.wifiOnly.v1"

    /// Lazily created so unit tests that never start transfers don't spin up
    /// system background URLSession daemons during CI.
    private var backgroundSession: URLSession {
        if let existing = _backgroundSession { return existing }
        let config = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = !wifiOnlyDownloads
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let delegate = SiloDownloadSessionDelegate(manager: self, store: store)
        _sessionDelegate = delegate
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        _backgroundSession = session
        return session
    }

    init(store: SiloDownloadLocalStore = SiloDownloadLocalStore()) {
        self.store = store
        self.wifiOnlyDownloads = UserDefaults.standard.bool(forKey: Self.wifiOnlyKey)
        self.records = store.loadRecords()
        self.offlineProgressQueue = store.loadOfflineProgress()
        self.pendingDeletes = store.loadPendingDeletes()
        repairOrphanedStatesOnLaunch()
    }

    /// Called by `LineupAppDelegate` when iOS wakes the app after background
    /// downloads complete.
    func handleBackgroundSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundCompletionHandler = completionHandler
        _ = backgroundSession
    }

    // MARK: - Derived Queries

    var activeRecords: [SiloLocalDownloadRecord] {
        records.filter { $0.state == .queued || $0.state == .preparing || $0.state == .downloading || $0.state == .paused }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var completedRecords: [SiloLocalDownloadRecord] {
        records.filter(\.isCompleted)
            .sorted { ($0.completedAt ?? $0.updatedAt) > ($1.completedAt ?? $1.updatedAt) }
    }

    var failedRecords: [SiloLocalDownloadRecord] {
        records.filter { $0.state == .failed }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var activeTransferCount: Int {
        records.filter { $0.state.isActive }.count
    }

    var aggregateActiveProgress: Double? {
        let active = records.filter { $0.state.isActive }
        guard !active.isEmpty else { return nil }
        let sum = active.reduce(0.0) { $0 + $1.transferProgress }
        return min(max(sum / Double(active.count), 0), 1)
    }

    var totalStorageBytes: Int64 {
        records.reduce(0) { sum, rec in
            if rec.isCompleted {
                return sum + max(rec.effectiveByteSize, store.folderDiskUsage(folderName: rec.folderName))
            }
            return sum + rec.bytesDownloaded
        }
    }

    func capability(for profileID: UUID) -> SiloDownloadCapability? {
        capabilitiesByProfile[profileID]
    }

    func canDownload(on profileID: UUID) -> Bool {
        capabilitiesByProfile[profileID]?.canDownload == true
    }

    /// Explains why downloads are unavailable for a Silo server profile, or
    /// returns `nil` when downloads are enabled and ready.
    func capabilityUnavailableReason(for profile: MediaServerProfile) -> String? {
        if let cap = capabilitiesByProfile[profile.id] {
            if cap.canDownload { return nil }
            if !cap.enabled {
                return "Downloads are disabled on \(profile.name). Enable Downloads in your Silo admin settings."
            }
            if !cap.isEffectivelyAllowed {
                return "Your account does not have download permission on \(profile.name). Enable Downloads for this user in Silo settings."
            }
            if cap.quality_presets.isEmpty {
                return "No download quality presets are available for your account on \(profile.name)."
            }
            return nil
        }
        if let err = capabilityErrorsByProfile[profile.id], !err.isEmpty {
            return "Could not check download support on \(profile.name): \(err)"
        }
        return nil
    }

    func record(for item: MediaItem, profileID: UUID) -> SiloLocalDownloadRecord? {
        if item.isAudiobook {
            return record(forAudiobook: item.id, profileID: profileID)
        }
        if item.type == "Episode" {
            return records.first {
                $0.serverProfileID == profileID && $0.mediaKind == .episode && $0.episodeID == item.id && $0.state != .revoked
            }
        }
        return records.first {
            $0.serverProfileID == profileID && $0.mediaKind == .movie && $0.contentID == item.id && $0.state != .revoked
        }
    }

    func record(forAudiobook contentID: String, profileID: UUID) -> SiloLocalDownloadRecord? {
        records.first {
            $0.serverProfileID == profileID && $0.mediaKind == .audiobook && $0.contentID == contentID && $0.state != .revoked
        }
    }

    func records(forSeries seriesID: String, profileID: UUID) -> [SiloLocalDownloadRecord] {
        records.filter {
            $0.serverProfileID == profileID && $0.mediaKind == .episode && $0.seriesID == seriesID && $0.state != .revoked
        }
    }

    func completedRecord(for item: MediaItem, profileID: UUID? = nil) -> SiloLocalDownloadRecord? {
        records.first { rec in
            guard rec.isCompleted else { return false }
            if let profileID, rec.serverProfileID != profileID { return false }
            if item.isAudiobook { return rec.mediaKind == .audiobook && rec.contentID == item.id }
            if item.type == "Episode" { return rec.mediaKind == .episode && rec.episodeID == item.id }
            return rec.mediaKind == .movie && rec.contentID == item.id
        }
    }

    /// Returns the local `file://` URL for a downloaded movie, episode, or audiobook part.
    func localMediaURL(for record: SiloLocalDownloadRecord, partIndex: Int = 0) -> URL? {
        guard record.localMediaPaths.indices.contains(partIndex) else { return nil }
        let relative = record.localMediaPaths[partIndex]
        guard store.fileExists(relativePath: relative) else { return nil }
        return store.fileURL(relativePath: relative)
    }

    /// Convenience lookup used by `MobileAudiobookPlayer` so downloaded audiobooks
    /// play seamlessly from disk with zero network calls.
    func localAudiobookPartURL(profileID: UUID, contentID: String, partIndex: Int) -> URL? {
        guard let rec = record(forAudiobook: contentID, profileID: profileID),
              rec.isCompleted else { return nil }
        return localMediaURL(for: rec, partIndex: partIndex)
    }

    func localPosterURL(for record: SiloLocalDownloadRecord) -> URL? {
        guard let rel = record.localPosterPath, store.fileExists(relativePath: rel) else { return nil }
        return store.fileURL(relativePath: rel)
    }

    func localBackdropURL(for record: SiloLocalDownloadRecord) -> URL? {
        guard let rel = record.localBackdropPath, store.fileExists(relativePath: rel) else { return nil }
        return store.fileURL(relativePath: rel)
    }

    func localSeriesPosterURL(for record: SiloLocalDownloadRecord) -> URL? {
        guard let rel = record.localSeriesPosterPath, store.fileExists(relativePath: rel) else { return nil }
        return store.fileURL(relativePath: rel)
    }

    func localManifest(for record: SiloLocalDownloadRecord) -> SiloDownloadManifest? {
        guard let rel = record.localManifestPath else { return nil }
        return store.readManifest(relativePath: rel)
    }

    func localSubtitleFiles(for record: SiloLocalDownloadRecord) -> [(url: URL, title: String, language: String)] {
        record.localSubtitles.compactMap { sub in
            guard store.fileExists(relativePath: sub.relativePath) else { return nil }
            return (store.fileURL(relativePath: sub.relativePath), sub.title, sub.language)
        }
    }

    // MARK: - Capability & Server Reconciliation

    func registerClient(_ client: SiloClient, for profileID: UUID) {
        clientsByProfile[profileID] = client
    }

    @discardableResult
    func refreshCapability(for profile: MediaServerProfile, client: SiloClient) async -> SiloDownloadCapability? {
        clientsByProfile[profile.id] = client
        do {
            let cap = try await client.downloadCapability()
            capabilitiesByProfile[profile.id] = cap
            capabilityErrorsByProfile.removeValue(forKey: profile.id)
            return cap
        } catch {
            capabilityErrorsByProfile[profile.id] = error.localizedDescription
            return capabilitiesByProfile[profile.id]
        }
    }

    /// Runs on app foreground and when opening Silo:
    /// 1. Refreshes download capability
    /// 2. Flushes queued offline watch/listen progress
    /// 3. Flushes pending offline deletes
    /// 4. Reconciles server download registry (revocations & preparing -> ready transitions)
    func reconcileWithServer(profile: MediaServerProfile, client: SiloClient) async {
        clientsByProfile[profile.id] = client
        let cap = await refreshCapability(for: profile, client: client)
        await flushOfflineProgress(for: profile.id, client: client)
        await flushPendingDeletes(for: profile.id, client: client)

        guard let remoteEntries = try? await client.listAllDownloads() else { return }
        let removeRevoked = cap?.revoked_removes_local ?? true
        var changed = false

        for entry in remoteEntries {
            if entry.status == "revoked" {
                if let idx = records.firstIndex(where: { $0.serverProfileID == profile.id && $0.serverDownloadID == entry.id }) {
                    if removeRevoked {
                        let removed = records.remove(at: idx)
                        cancelActiveTask(for: removed.id)
                        store.removeFolder(folderName: removed.folderName)
                        changed = true
                        try? await client.deleteDownload(id: entry.id)
                    } else {
                        records[idx].state = .revoked
                        changed = true
                    }
                } else if removeRevoked {
                    try? await client.deleteDownload(id: entry.id)
                }
                continue
            }

            guard let idx = records.firstIndex(where: { $0.serverProfileID == profile.id && $0.serverDownloadID == entry.id }) else {
                continue
            }

            var rec = records[idx]
            if entry.revision > rec.revision && rec.isCompleted {
                // Server replaced the managed entry with a newer revision; mark for re-fetch.
                rec.revision = entry.revision
                rec.fileSize = entry.file_size
                rec.state = entry.status == "preparing" ? .preparing : .queued
                rec.localMediaPaths = []
                rec.bytesDownloaded = 0
                rec.updatedAt = Date()
                records[idx] = rec
                changed = true
                continue
            }

            if rec.state == .preparing {
                applyServerEntryState(entry, toIndex: idx)
                changed = true
            }
        }

        if changed { persistRecords() }
        scheduleNextTransfers()
        ensurePreparationPollingIfNeeded()
    }

    /// Reconciles every connected Silo server in `MediaLibrary` (called on app foreground).
    func reconcileAllServers(media: MediaLibrary) async {
        for profile in media.profiles where profile.brand == .silo {
            guard let client = media.siloClient(for: profile) else { continue }
            await reconcileWithServer(profile: profile, client: client)
        }
    }

    // MARK: - Start Downloads (Movies, Episodes, Seasons, Audiobooks)

    /// Starts a managed Silo v2 download for a single Movie or Episode.
    func startMovieOrEpisodeDownload(
        item: MediaItem,
        seriesItem: MediaItem? = nil,
        profile: MediaServerProfile,
        client: SiloClient,
        quality: String = "original",
        mediaFileID: String? = nil
    ) async {
        clientsByProfile[profile.id] = client
        let isEpisode = item.type == "Episode"
        let contentID = isEpisode ? (item.seriesID ?? seriesItem?.id ?? item.id) : item.id
        let episodeID = isEpisode ? item.id : nil

        // Check existing local record to reuse or replace with exact revision guard.
        let existing = record(for: item, profileID: profile.id)
        if let existing, existing.state.isActive || existing.isCompleted {
            return
        }

        let expectedRevision = existing?.serverDownloadID != nil ? (existing?.revision ?? 0) : 0
        let expectedDownloadID = expectedRevision > 0 ? existing?.serverDownloadID : nil

        do {
            let entry = try await client.createSingleDownload(
                contentID: contentID,
                episodeID: episodeID,
                mediaFileID: mediaFileID,
                quality: quality,
                expectedRevision: expectedRevision,
                expectedDownloadID: expectedDownloadID,
                audioOnly: false
            )
            let record = upsertManagedRecord(
                from: entry,
                profile: profile,
                mediaKind: isEpisode ? .episode : .movie,
                title: item.name,
                year: item.productionYear,
                overview: item.overview,
                contentRating: item.officialRating,
                genres: item.genres ?? [],
                seriesID: isEpisode ? contentID : nil,
                seriesTitle: isEpisode ? (item.seriesName ?? seriesItem?.name) : nil,
                seasonNumber: item.parentIndexNumber,
                episodeNumber: item.indexNumber,
                durationSeconds: item.runTimeTicks.map { Double($0) / 10_000_000 } ?? 0,
                remotePosterURL: item.posterURL
            )
            persistRecords()
            if record.state == .preparing {
                ensurePreparationPollingIfNeeded()
            } else {
                scheduleNextTransfers()
            }
        } catch {
            lastNotice = "Couldn't start download for \(item.name): \(error.localizedDescription)"
        }
    }

    /// Starts a managed Silo v2 season (or whole series) download across all pages.
    func startSeasonDownload(
        series: MediaItem,
        seasonNumber: Int?,
        episodes: [MediaItem],
        profile: MediaServerProfile,
        client: SiloClient,
        quality: String = "original"
    ) async {
        clientsByProfile[profile.id] = client
        let episodeByID = Dictionary(episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        do {
            let result = try await client.createSeriesDownloads(
                contentID: series.id,
                seasonNumber: seasonNumber,
                quality: quality
            )
            guard !result.items.isEmpty else {
                lastNotice = "No downloadable episodes were found for this season."
                return
            }
            for entry in result.items {
                let ep = entry.episode_id.flatMap { episodeByID[$0] }
                // Don't overwrite already-completed local downloads.
                if let existing = records.first(where: { $0.serverProfileID == profile.id && $0.serverDownloadID == entry.id }),
                   existing.isCompleted {
                    continue
                }
                _ = upsertManagedRecord(
                    from: entry,
                    profile: profile,
                    mediaKind: .episode,
                    title: ep?.name ?? "Episode",
                    year: ep?.productionYear ?? series.productionYear,
                    overview: ep?.overview,
                    contentRating: ep?.officialRating ?? series.officialRating,
                    genres: ep?.genres ?? series.genres ?? [],
                    seriesID: series.id,
                    seriesTitle: series.name,
                    seasonNumber: ep?.parentIndexNumber ?? seasonNumber,
                    episodeNumber: ep?.indexNumber,
                    durationSeconds: ep?.runTimeTicks.map { Double($0) / 10_000_000 } ?? 0,
                    remotePosterURL: ep?.posterURL ?? series.posterURL
                )
            }
            persistRecords()
            scheduleNextTransfers()
            ensurePreparationPollingIfNeeded()
        } catch {
            lastNotice = "Couldn't download season: \(error.localizedDescription)"
        }
    }

    /// Starts an offline download for a Silo Audiobook (handles both 1-part managed
    /// downloads and multi-part audiobooks seamlessly!).
    func startAudiobookDownload(
        detail: SiloAudiobookDetail,
        profile: MediaServerProfile,
        client: SiloClient
    ) async {
        clientsByProfile[profile.id] = client
        guard !detail.parts.isEmpty else {
            lastNotice = "This audiobook has no audio files available to download."
            return
        }

        if let existing = record(forAudiobook: detail.contentID, profileID: profile.id),
           existing.state.isActive || existing.isCompleted {
            return
        }

        let now = Date()
        let parts = detail.parts

        if parts.count == 1 {
            // Single-file audiobook: use Silo's managed /api/v2/downloads entry so
            // incompatible audio formats (e.g. .ogg/.wma) are transparently remuxed.
            let existing = record(forAudiobook: detail.contentID, profileID: profile.id)
            let expectedRev = existing?.serverDownloadID != nil ? (existing?.revision ?? 0) : 0
            let expectedID = expectedRev > 0 ? existing?.serverDownloadID : nil
            do {
                let entry = try await client.createSingleDownload(
                    contentID: detail.contentID,
                    mediaFileID: parts[0].fileID,
                    quality: "original",
                    expectedRevision: expectedRev,
                    expectedDownloadID: expectedID,
                    audioOnly: true
                )
                var rec = upsertManagedRecord(
                    from: entry,
                    profile: profile,
                    mediaKind: .audiobook,
                    title: detail.title,
                    year: detail.year,
                    overview: detail.overview,
                    contentRating: nil,
                    genres: detail.genres,
                    seriesID: nil,
                    seriesTitle: detail.series?.name,
                    seasonNumber: nil,
                    episodeNumber: nil,
                    durationSeconds: detail.totalDurationSeconds,
                    remotePosterURL: detail.posterURL?.absoluteString
                )
                rec.authorLine = detail.authorLine
                rec.narratorLine = detail.narratorLine
                rec.audiobookDetail = detail
                rec.totalParts = 1
                if let idx = records.firstIndex(where: { $0.id == rec.id }) {
                    records[idx] = rec
                }
                persistRecords()
                await cacheAudiobookCover(for: rec.id, posterURL: detail.posterURL, client: client)
                if rec.state == .preparing {
                    ensurePreparationPollingIfNeeded()
                } else {
                    scheduleNextTransfers()
                }
                return
            } catch {
                // Fall back to direct part download if the server doesn't allow managed
                // entries for audiobooks on older Silo builds.
            }
        }

        // Multi-part audiobook (or fallback): download every part sequentially via
        // Silo's authenticated `/api/v2/direct-download?file_id=...`.
        let localID = "audiobook:\(profile.id.uuidString):\(detail.contentID)"
        let folder = SiloDownloadFormatters.sanitizedFolderName(for: localID)
        let rec = SiloLocalDownloadRecord(
            id: localID,
            serverDownloadID: nil,
            serverProfileID: profile.id,
            serverName: profile.name,
            contentID: detail.contentID,
            episodeID: nil,
            batchID: nil,
            mediaFileID: parts.first?.fileID,
            mediaKind: .audiobook,
            title: detail.title,
            year: detail.year,
            overview: detail.overview,
            contentRating: nil,
            genres: detail.genres,
            seriesID: nil,
            seriesTitle: detail.series?.name,
            seasonNumber: nil,
            episodeNumber: nil,
            authorLine: detail.authorLine,
            narratorLine: detail.narratorLine,
            durationSeconds: detail.totalDurationSeconds,
            quality: "original",
            effectiveQuality: "original",
            deliveryFormat: "original",
            revision: 1,
            state: .queued,
            preparationState: nil,
            preparationProgress: nil,
            queuePosition: nil,
            remainingSeconds: nil,
            bytesDownloaded: 0,
            totalBytes: 0,
            fileSize: 0,
            totalParts: parts.count,
            completedParts: 0,
            folderName: folder,
            localMediaPaths: [],
            localManifestPath: nil,
            localPosterPath: nil,
            localBackdropPath: nil,
            localSeriesPosterPath: nil,
            localSubtitles: [],
            audiobookDetail: detail,
            remotePosterURL: detail.posterURL?.absoluteString,
            lastError: nil,
            createdAt: now,
            updatedAt: now,
            completedAt: nil
        )
        if let idx = records.firstIndex(where: { $0.id == localID }) {
            records[idx] = rec
        } else {
            records.insert(rec, at: 0)
        }
        persistRecords()
        await cacheAudiobookCover(for: localID, posterURL: detail.posterURL, client: client)
        scheduleNextTransfers()
    }

    // MARK: - Pause / Resume / Cancel / Retry / Delete

    func pauseDownload(id: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel { [weak self] resumeData in
                Task { @MainActor in
                    guard let self else { return }
                    if let resumeData { self.resumeDataByRecordID[id] = resumeData }
                }
            }
        }
        records[idx].state = .paused
        records[idx].updatedAt = Date()
        persistRecords()
        scheduleNextTransfers()
    }

    func resumeDownload(id: String, client: SiloClient? = nil) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        if let client { clientsByProfile[records[idx].serverProfileID] = client }
        records[idx].lastError = nil
        records[idx].state = .queued
        records[idx].updatedAt = Date()
        persistRecords()
        scheduleNextTransfers()
    }

    func retryDownload(id: String, client: SiloClient? = nil) {
        resumeDataByRecordID.removeValue(forKey: id)
        resumeDownload(id: id, client: client)
    }

    func deleteDownload(id: String, client: SiloClient? = nil) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let removed = records.remove(at: idx)
        cancelActiveTask(for: id)
        resumeDataByRecordID.removeValue(forKey: id)
        store.removeFolder(folderName: removed.folderName)
        persistRecords()

        if let serverID = removed.serverDownloadID {
            let resolvedClient = client ?? clientsByProfile[removed.serverProfileID]
            if let resolvedClient {
                Task {
                    do {
                        try await resolvedClient.deleteDownload(id: serverID)
                    } catch {
                        await MainActor.run {
                            self.enqueuePendingDelete(profileID: removed.serverProfileID, serverDownloadID: serverID)
                        }
                    }
                }
            } else {
                enqueuePendingDelete(profileID: removed.serverProfileID, serverDownloadID: serverID)
            }
        }
        scheduleNextTransfers()
        ensurePreparationPollingIfNeeded()
    }

    func deleteSeriesDownloads(seriesID: String, profileID: UUID, client: SiloClient? = nil) {
        let ids = records.filter {
            $0.serverProfileID == profileID && $0.mediaKind == .episode && $0.seriesID == seriesID
        }.map(\.id)
        for id in ids {
            deleteDownload(id: id, client: client)
        }
    }

    func deleteAllDownloads(media: MediaLibrary? = nil) {
        let allIDs = records.map(\.id)
        for id in allIDs {
            let profileID = records.first(where: { $0.id == id })?.serverProfileID
            let client = profileID.flatMap { pid in
                clientsByProfile[pid] ?? media?.profiles.first(where: { $0.id == pid }).flatMap { media?.siloClient(for: $0) }
            }
            deleteDownload(id: id, client: client)
        }
    }

    func clearNotice() { lastNotice = nil }

    // MARK: - Offline Progress Queue

    func queueOfflineProgress(
        profileID: UUID,
        mediaItemID: String,
        positionSeconds: Double,
        durationSeconds: Double,
        isAudiobook: Bool = false,
        updatedAt: Date = Date()
    ) {
        guard positionSeconds.isFinite, positionSeconds >= 0 else { return }
        let event = SiloOfflineProgressEvent(
            serverProfileID: profileID,
            mediaItemID: mediaItemID,
            positionSeconds: positionSeconds,
            durationSeconds: max(0, durationSeconds),
            updatedAt: updatedAt,
            isAudiobook: isAudiobook
        )
        if let idx = offlineProgressQueue.firstIndex(where: { $0.id == event.id }) {
            offlineProgressQueue[idx] = event
        } else {
            offlineProgressQueue.append(event)
        }
        store.saveOfflineProgress(offlineProgressQueue)
    }

    func flushOfflineProgress(for profileID: UUID, client: SiloClient) async {
        let pending = offlineProgressQueue.filter { $0.serverProfileID == profileID }
        guard !pending.isEmpty else { return }

        let videoEvents = pending.filter { !$0.isAudiobook }
        let bookEvents = pending.filter { $0.isAudiobook }
        var succeededIDs: Set<String> = []

        if !videoEvents.isEmpty {
            if let okIndices = try? await client.syncOfflineProgress(events: videoEvents) {
                for idx in okIndices where videoEvents.indices.contains(idx) {
                    succeededIDs.insert(videoEvents[idx].id)
                }
            }
        }

        for book in bookEvents {
            if (try? await client.syncAudiobookProgress(
                contentID: book.mediaItemID,
                positionSeconds: book.positionSeconds,
                durationSeconds: book.durationSeconds
            )) != nil {
                succeededIDs.insert(book.id)
            }
        }

        if !succeededIDs.isEmpty {
            offlineProgressQueue.removeAll { succeededIDs.contains($0.id) }
            store.saveOfflineProgress(offlineProgressQueue)
        }
    }

    private func enqueuePendingDelete(profileID: UUID, serverDownloadID: String) {
        let entry = SiloPendingDownloadDelete(
            serverProfileID: profileID,
            serverDownloadID: serverDownloadID,
            queuedAt: Date()
        )
        guard !pendingDeletes.contains(where: { $0.id == entry.id }) else { return }
        pendingDeletes.append(entry)
        store.savePendingDeletes(pendingDeletes)
    }

    private func flushPendingDeletes(for profileID: UUID, client: SiloClient) async {
        let matching = pendingDeletes.filter { $0.serverProfileID == profileID }
        guard !matching.isEmpty else { return }
        var cleared: Set<String> = []
        for item in matching {
            do {
                try await client.deleteDownload(id: item.serverDownloadID)
                cleared.insert(item.id)
            } catch let error as MediaIntegrationError {
                if case .http(404, _) = error {
                    cleared.insert(item.id)
                }
            } catch {}
        }
        if !cleared.isEmpty {
            pendingDeletes.removeAll { cleared.contains($0.id) }
            store.savePendingDeletes(pendingDeletes)
        }
    }

    // MARK: - Internal Transfer Orchestration

    private func scheduleNextTransfers() {
        let runningCount = activeTasks.count
        let availableSlots = max(0, Self.maxConcurrentMediaTransfers - runningCount)
        guard availableSlots > 0 else { return }

        let queued = records.filter { $0.state == .queued && activeTasks[$0.id] == nil }
            .sorted { $0.createdAt < $1.createdAt }
        for rec in queued.prefix(availableSlots) {
            beginTransfer(for: rec.id)
        }
    }

    private func beginTransfer(for recordID: String) {
        guard let idx = records.firstIndex(where: { $0.id == recordID }),
              activeTasks[recordID] == nil else { return }
        let rec = records[idx]
        guard let client = clientsByProfile[rec.serverProfileID] else {
            records[idx].state = .paused
            records[idx].lastError = "Reconnect to \(rec.serverName) to resume."
            persistRecords()
            return
        }

        records[idx].state = .downloading
        records[idx].lastError = nil
        records[idx].updatedAt = Date()
        persistRecords()

        let useProxy = capabilitiesByProfile[rec.serverProfileID]?.proxy_delivery == true

        Task {
            do {
                if let serverDownloadID = rec.serverDownloadID {
                    // 1. Fetch & persist manifest + artwork + subtitles (if not already cached)
                    var fileExt = rec.mediaKind == .audiobook ? "m4b" : "mp4"
                    if rec.localManifestPath == nil {
                        if let manifest = try? await client.downloadManifest(id: serverDownloadID) {
                            await self.storeManifestAndAssets(manifest, for: recordID, client: client)
                            fileExt = manifest.preferredFileExtension
                        }
                    } else if let manifest = self.localManifest(for: rec) {
                        fileExt = manifest.preferredFileExtension
                    }

                    // 2. Report `downloading` to Silo registry (best-effort)
                    _ = try? await client.reportDownloadStatus(
                        id: serverDownloadID,
                        status: "downloading",
                        revision: rec.revision,
                        updatedAt: Date()
                    )

                    // 3. Start (or resume) background URLSession download task
                    let fileName = "media.\(fileExt)"
                    await MainActor.run {
                        self.startURLSessionTask(
                            recordID: recordID,
                            partIndex: 0,
                            fileName: fileName,
                            requestBuilder: { try await client.downloadFileRequest(id: serverDownloadID, useProxy: useProxy) }
                        )
                    }
                } else if rec.mediaKind == .audiobook, let detail = rec.audiobookDetail {
                    // Multi-part audiobook: download the next unfinished part
                    let partIndex = rec.completedParts
                    guard detail.parts.indices.contains(partIndex) else {
                        await MainActor.run { self.markRecordCompleted(recordID: recordID) }
                        return
                    }
                    let part = detail.parts[partIndex]
                    let ext = Self.audiobookExtension(from: part.container)
                    let fileName = "part-\(partIndex).\(ext)"
                    await MainActor.run {
                        self.startURLSessionTask(
                            recordID: recordID,
                            partIndex: partIndex,
                            fileName: fileName,
                            requestBuilder: { try await client.directDownloadFileRequest(fileID: part.fileID, useProxy: useProxy) }
                        )
                    }
                } else {
                    await MainActor.run { self.failRecord(recordID: recordID, message: "Missing download source metadata.") }
                }
            } catch {
                await MainActor.run { self.failRecord(recordID: recordID, message: error.localizedDescription) }
            }
        }
    }

    private func startURLSessionTask(
        recordID: String,
        partIndex: Int,
        fileName: String,
        requestBuilder: @escaping @Sendable () async throws -> URLRequest
    ) {
        Task {
            do {
                let task: URLSessionDownloadTask
                if let resumeData = self.resumeDataByRecordID.removeValue(forKey: recordID) {
                    task = self.backgroundSession.downloadTask(withResumeData: resumeData)
                } else {
                    let request = try await requestBuilder()
                    task = self.backgroundSession.downloadTask(with: request)
                }
                let descriptor = "\(recordID)|\(partIndex)|\(fileName)"
                task.taskDescription = descriptor
                self.activeTasks[recordID] = task
                self.activeFileNameByTaskKey[descriptor] = fileName
                task.resume()
            } catch {
                self.failRecord(recordID: recordID, message: error.localizedDescription)
            }
        }
    }

    private func storeManifestAndAssets(_ manifest: SiloDownloadManifest, for recordID: String, client: SiloClient) async {
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }
        let folder = records[idx].folderName

        if let manifestRel = try? store.writeManifest(manifest, folderName: folder) {
            records[idx].localManifestPath = manifestRel
        }
        if !manifest.title.isEmpty { records[idx].title = manifest.title }
        if let year = manifest.year, year > 0 { records[idx].year = year }
        if let overview = manifest.overview, !overview.isEmpty { records[idx].overview = overview }
        if let rating = manifest.content_rating, !rating.isEmpty { records[idx].contentRating = rating }
        if let genres = manifest.genres, !genres.isEmpty { records[idx].genres = genres }
        if let sID = manifest.series_id, !sID.isEmpty { records[idx].seriesID = sID }
        if let sTitle = manifest.series_title, !sTitle.isEmpty { records[idx].seriesTitle = sTitle }
        if let season = manifest.season_number { records[idx].seasonNumber = season }
        if let epNum = manifest.episode_number { records[idx].episodeNumber = epNum }
        if manifest.resolvedDurationSeconds > 0 { records[idx].durationSeconds = manifest.resolvedDurationSeconds }
        if manifest.file_size > 0 { records[idx].fileSize = manifest.file_size }
        if let eff = manifest.effective_quality { records[idx].effectiveQuality = eff }
        if let fmt = manifest.delivery_format { records[idx].deliveryFormat = fmt }

        // Download artwork assets once while online
        if let art = manifest.artwork_urls {
            if let poster = art.poster, !poster.isEmpty, let data = try? await client.downloadAssetData(relativePath: poster),
               let rel = try? store.writeAsset(data, folderName: folder, subfolder: "artwork", fileName: "poster.img") {
                if let i = records.firstIndex(where: { $0.id == recordID }) { records[i].localPosterPath = rel }
            }
            if let backdrop = art.backdrop, !backdrop.isEmpty, let data = try? await client.downloadAssetData(relativePath: backdrop),
               let rel = try? store.writeAsset(data, folderName: folder, subfolder: "artwork", fileName: "backdrop.img") {
                if let i = records.firstIndex(where: { $0.id == recordID }) { records[i].localBackdropPath = rel }
            }
            if let seriesPoster = art.series_poster, !seriesPoster.isEmpty, let data = try? await client.downloadAssetData(relativePath: seriesPoster),
               let rel = try? store.writeAsset(data, folderName: folder, subfolder: "artwork", fileName: "series-poster.img") {
                if let i = records.firstIndex(where: { $0.id == recordID }) { records[i].localSeriesPosterPath = rel }
            }
        }

        // Download sidecar subtitle files once while online
        if let subtitles = manifest.subtitles, !subtitles.isEmpty {
            var cachedSubs: [SiloDownloadedSubtitle] = []
            for (subIdx, sub) in subtitles.enumerated() {
                guard let fetchURL = sub.fetch_url, !fetchURL.isEmpty,
                      let data = try? await client.downloadAssetData(relativePath: fetchURL) else { continue }
                let ext = Self.subtitleExtension(from: sub.format)
                let fileName = "sub-\(subIdx).\(ext)"
                guard let rel = try? store.writeAsset(data, folderName: folder, subfolder: "subtitles", fileName: fileName) else { continue }
                let lang = (sub.language ?? "und").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = sub.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = (title?.isEmpty == false) ? title! : (Locale.current.localizedString(forLanguageCode: lang)?.capitalized ?? lang.uppercased())
                cachedSubs.append(SiloDownloadedSubtitle(
                    id: "\(subIdx)-\(lang)",
                    language: lang,
                    title: displayTitle,
                    format: ext,
                    forced: sub.forced == true,
                    hearingImpaired: sub.hearing_impaired == true,
                    relativePath: rel,
                    revision: sub.revision
                ))
            }
            if let i = records.firstIndex(where: { $0.id == recordID }) {
                records[i].localSubtitles = cachedSubs
            }
        }
        persistRecords()
    }

    private func cacheAudiobookCover(for recordID: String, posterURL: URL?, client: SiloClient) async {
        guard let posterURL, let idx = records.firstIndex(where: { $0.id == recordID }),
              records[idx].localPosterPath == nil else { return }
        let folder = records[idx].folderName
        if let (data, response) = try? await URLSession.shared.data(from: posterURL),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty,
           let rel = try? store.writeAsset(data, folderName: folder, subfolder: "artwork", fileName: "poster.img") {
            if let i = records.firstIndex(where: { $0.id == recordID }) {
                records[i].localPosterPath = rel
                persistRecords()
            }
        }
    }

    // MARK: - Preparation Polling (5s interval per Silo v2 spec)

    private func ensurePreparationPollingIfNeeded() {
        let hasPreparing = records.contains { $0.state == .preparing }
        if !hasPreparing {
            preparationPollTask?.cancel()
            preparationPollTask = nil
            return
        }
        guard preparationPollTask == nil else { return }
        preparationPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { break }
                await self.pollPreparingEntriesOnce()
                if !self.records.contains(where: { $0.state == .preparing }) {
                    break
                }
            }
            self?.preparationPollTask = nil
        }
    }

    private func pollPreparingEntriesOnce() async {
        let preparingProfiles = Set(records.filter { $0.state == .preparing }.map(\.serverProfileID))
        var anyChanged = false
        for profileID in preparingProfiles {
            guard let client = clientsByProfile[profileID],
                  let entries = try? await client.listAllDownloads() else { continue }
            for entry in entries {
                guard let idx = records.firstIndex(where: { $0.serverProfileID == profileID && $0.serverDownloadID == entry.id }) else {
                    continue
                }
                if records[idx].state == .preparing {
                    applyServerEntryState(entry, toIndex: idx)
                    anyChanged = true
                }
            }
        }
        if anyChanged {
            persistRecords()
            scheduleNextTransfers()
        }
    }

    private func applyServerEntryState(_ entry: SiloDownloadEntry, toIndex idx: Int) {
        records[idx].revision = entry.revision
        if entry.file_size > 0 { records[idx].fileSize = entry.file_size }
        records[idx].effectiveQuality = entry.effective_quality ?? records[idx].effectiveQuality
        records[idx].deliveryFormat = entry.delivery_format ?? records[idx].deliveryFormat
        records[idx].preparationState = entry.preparation?.state
        records[idx].preparationProgress = entry.preparation?.progress
        records[idx].queuePosition = entry.preparation?.queue_position
        records[idx].remainingSeconds = entry.preparation?.remaining_seconds
        records[idx].updatedAt = Date()

        switch entry.status {
        case "ready":
            records[idx].state = .queued
            records[idx].preparationState = nil
            records[idx].preparationProgress = nil
            records[idx].queuePosition = nil
            records[idx].remainingSeconds = nil
        case "failed":
            records[idx].state = .failed
            records[idx].lastError = "Server failed to prepare this download."
        case "revoked":
            records[idx].state = .revoked
            records[idx].lastError = "Revoked by server administrator."
        default:
            records[idx].state = .preparing
        }
    }

    // MARK: - Helpers

    private func upsertManagedRecord(
        from entry: SiloDownloadEntry,
        profile: MediaServerProfile,
        mediaKind: SiloDownloadMediaKind,
        title: String,
        year: Int?,
        overview: String?,
        contentRating: String?,
        genres: [String],
        seriesID: String?,
        seriesTitle: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        durationSeconds: Double,
        remotePosterURL: String?
    ) -> SiloLocalDownloadRecord {
        let now = Date()
        let initialState: SiloLocalDownloadState = entry.status == "preparing" ? .preparing : .queued
        let folder = SiloDownloadFormatters.sanitizedFolderName(for: entry.id)

        let record = SiloLocalDownloadRecord(
            id: entry.id,
            serverDownloadID: entry.id,
            serverProfileID: profile.id,
            serverName: profile.name,
            contentID: entry.content_id,
            episodeID: entry.episode_id,
            batchID: entry.batch_id,
            mediaFileID: entry.media_file_id,
            mediaKind: mediaKind,
            title: title,
            year: year,
            overview: overview,
            contentRating: contentRating,
            genres: genres,
            seriesID: seriesID,
            seriesTitle: seriesTitle,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            authorLine: nil,
            narratorLine: nil,
            durationSeconds: durationSeconds,
            quality: entry.quality,
            effectiveQuality: entry.effective_quality,
            deliveryFormat: entry.delivery_format,
            revision: entry.revision,
            state: initialState,
            preparationState: entry.preparation?.state,
            preparationProgress: entry.preparation?.progress,
            queuePosition: entry.preparation?.queue_position,
            remainingSeconds: entry.preparation?.remaining_seconds,
            bytesDownloaded: 0,
            totalBytes: entry.file_size,
            fileSize: entry.file_size,
            totalParts: 1,
            completedParts: 0,
            folderName: folder,
            localMediaPaths: [],
            localManifestPath: nil,
            localPosterPath: nil,
            localBackdropPath: nil,
            localSeriesPosterPath: nil,
            localSubtitles: [],
            audiobookDetail: nil,
            remotePosterURL: remotePosterURL,
            lastError: nil,
            createdAt: now,
            updatedAt: now,
            completedAt: nil
        )

        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            records[idx] = record
        } else {
            records.insert(record, at: 0)
        }
        return record
    }

    private func markRecordCompleted(recordID: String) {
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[idx].state = .completed
        records[idx].completedAt = Date()
        records[idx].updatedAt = Date()
        records[idx].lastError = nil
        let diskBytes = store.folderDiskUsage(folderName: records[idx].folderName)
        if diskBytes > 0 {
            records[idx].fileSize = diskBytes
            records[idx].bytesDownloaded = diskBytes
            records[idx].totalBytes = diskBytes
        }
        let rec = records[idx]
        persistRecords()

        if let serverID = rec.serverDownloadID, let client = clientsByProfile[rec.serverProfileID] {
            let revision = rec.revision
            let completedAt = rec.completedAt ?? Date()
            Task {
                _ = try? await client.reportDownloadStatus(
                    id: serverID,
                    status: "completed",
                    revision: revision,
                    updatedAt: completedAt
                )
            }
        }
        scheduleNextTransfers()
    }

    private func failRecord(recordID: String, message: String) {
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }
        activeTasks.removeValue(forKey: recordID)
        records[idx].state = .failed
        records[idx].lastError = message
        records[idx].updatedAt = Date()
        persistRecords()
        scheduleNextTransfers()
    }

    private func cancelActiveTask(for recordID: String) {
        if let task = activeTasks.removeValue(forKey: recordID) {
            task.cancel()
        }
    }

    private func persistRecords() {
        store.saveRecords(records)
    }

    /// On fresh launch, any record left `.downloading` without an active session
    /// task is moved cleanly to `.paused` so the user can resume it with one tap.
    private func repairOrphanedStatesOnLaunch() {
        var changed = false
        for i in records.indices {
            if records[i].state == .downloading {
                records[i].state = .paused
                changed = true
            } else if records[i].state == .completed {
                // Verify primary media file still exists on disk.
                let valid = !records[i].localMediaPaths.isEmpty &&
                    records[i].localMediaPaths.allSatisfy { store.fileExists(relativePath: $0) }
                if !valid {
                    records[i].state = .failed
                    records[i].lastError = "Downloaded file is missing. Tap Retry to download again."
                    changed = true
                }
            }
        }
        if changed { persistRecords() }
    }

    private static func audiobookExtension(from container: String?) -> String {
        let lower = (container ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch lower {
        case "m4b", "m4a", "mp4", "mp3", "aac", "flac", "wav", "ogg", "opus": return lower
        default: return "m4b"
        }
    }

    private static func subtitleExtension(from format: String?) -> String {
        let lower = (format ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch lower {
        case "srt", "vtt", "ass", "ssa", "sup", "ttml": return lower
        case "webvtt": return "vtt"
        case "subrip": return "srt"
        default: return "srt"
        }
    }

    fileprivate nonisolated static func parseDescriptor(_ descriptor: String?) -> (recordID: String, partIndex: Int, fileName: String)? {
        guard let descriptor else { return nil }
        let parts = descriptor.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let partIndex = Int(parts[1]) else { return nil }
        return (String(parts[0]), partIndex, String(parts[2]))
    }

    fileprivate func handleProgressUpdate(recordID: String, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        if let last = lastProgressEmit[recordID], now.timeIntervalSince(last) < 0.25,
           totalBytesExpectedToWrite <= 0 || totalBytesWritten < totalBytesExpectedToWrite {
            return
        }
        lastProgressEmit[recordID] = now
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[idx].bytesDownloaded = totalBytesWritten
        if totalBytesExpectedToWrite > 0 {
            records[idx].totalBytes = totalBytesExpectedToWrite
        }
        if records[idx].state != .downloading {
            records[idx].state = .downloading
        }
    }

    fileprivate func handleHTTPError(recordID: String, statusCode: Int, isPreparedExpired: Bool) async {
        activeTasks.removeValue(forKey: recordID)
        if isPreparedExpired, let idx = records.firstIndex(where: { $0.id == recordID }),
           let serverID = records[idx].serverDownloadID,
           let client = clientsByProfile[records[idx].serverProfileID] {
            // Per Silo v2 §4.12: ask server to prepare expired file again seamlessly!
            if let updated = try? await client.prepareDownloadAgain(id: serverID) {
                applyServerEntryState(updated, toIndex: idx)
                persistRecords()
                ensurePreparationPollingIfNeeded()
                scheduleNextTransfers()
                return
            }
        }
        failRecord(recordID: recordID, message: "Server returned HTTP \(statusCode).")
    }

    fileprivate func handleMovedDownload(recordID: String, partIndex: Int, moveResult: Result<(relativePath: String, byteCount: Int64), Error>) {
        activeTasks.removeValue(forKey: recordID)
        lastProgressEmit.removeValue(forKey: recordID)
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }

        switch moveResult {
        case .failure(let error):
            failRecord(recordID: recordID, message: "Couldn't save file: \(error.localizedDescription)")
        case .success(let moved):
            if records[idx].localMediaPaths.count <= partIndex {
                while records[idx].localMediaPaths.count < partIndex {
                    records[idx].localMediaPaths.append("")
                }
                records[idx].localMediaPaths.append(moved.relativePath)
            } else {
                records[idx].localMediaPaths[partIndex] = moved.relativePath
            }
            records[idx].completedParts = max(records[idx].completedParts, partIndex + 1)

            if records[idx].completedParts < records[idx].totalParts {
                records[idx].bytesDownloaded = 0
                records[idx].totalBytes = 0
                records[idx].state = .queued
                persistRecords()
                scheduleNextTransfers()
            } else {
                markRecordCompleted(recordID: recordID)
            }
        }
    }

    fileprivate func handleTaskError(recordID: String, cancelled: Bool, resumeData: Data?, message: String) {
        activeTasks.removeValue(forKey: recordID)
        if let resumeData { resumeDataByRecordID[recordID] = resumeData }
        guard let idx = records.firstIndex(where: { $0.id == recordID }) else { return }
        if cancelled {
            if records[idx].state == .downloading {
                records[idx].state = .paused
                persistRecords()
            }
            return
        }
        failRecord(recordID: recordID, message: message)
    }

    fileprivate func finishBackgroundEvents() {
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        handler?()
    }
}

// MARK: - URLSessionDownloadDelegate Bridge

private final class SiloDownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var manager: MobileSiloDownloadManager?
    let store: SiloDownloadLocalStore

    init(manager: MobileSiloDownloadManager, store: SiloDownloadLocalStore) {
        self.manager = manager
        self.store = store
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let meta = MobileSiloDownloadManager.parseDescriptor(downloadTask.taskDescription) else { return }
        Task { @MainActor [weak manager] in
            manager?.handleProgressUpdate(
                recordID: meta.recordID,
                totalBytesWritten: totalBytesWritten,
                totalBytesExpectedToWrite: totalBytesExpectedToWrite
            )
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let meta = MobileSiloDownloadManager.parseDescriptor(downloadTask.taskDescription) else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let statusCode = http.statusCode
            let errorData = try? Data(contentsOf: location)
            let isPreparedExpired = statusCode == 409 &&
                (errorData.flatMap { String(data: $0, encoding: .utf8) }?.contains("prepared_file_expired") == true)
            Task { @MainActor [weak manager] in
                await manager?.handleHTTPError(
                    recordID: meta.recordID,
                    statusCode: statusCode,
                    isPreparedExpired: isPreparedExpired
                )
            }
            return
        }

        // CRITICAL: Move temp file synchronously before delegate callback returns!
        let folder = SiloDownloadFormatters.sanitizedFolderName(for: meta.recordID)
        let moveResult: Result<(relativePath: String, byteCount: Int64), Error>
        do {
            let moved = try store.moveDownloadedFile(from: location, folderName: folder, fileName: meta.fileName)
            moveResult = .success(moved)
        } catch {
            moveResult = .failure(error)
        }

        Task { @MainActor [weak manager] in
            manager?.handleMovedDownload(recordID: meta.recordID, partIndex: meta.partIndex, moveResult: moveResult)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        guard let meta = MobileSiloDownloadManager.parseDescriptor(task.taskDescription) else { return }
        let nsError = error as NSError
        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        let message = error.localizedDescription

        Task { @MainActor [weak manager] in
            manager?.handleTaskError(
                recordID: meta.recordID,
                cancelled: cancelled,
                resumeData: resumeData,
                message: message
            )
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak manager] in
            manager?.finishBackgroundEvents()
        }
    }
}
