import Foundation

// MARK: - Silo v2 Download Capability

struct SiloDownloadQualityOption: Codable, Hashable, Sendable, Identifiable {
    let preset: String
    let bitrate_kbps: Int?
    let max_height: Int?

    var id: String { preset }

    var displayTitle: String {
        Self.label(for: preset)
    }

    var detailSubtitle: String? {
        if preset == "original" {
            return "Source file, highest quality"
        }
        if let max_height, max_height > 0 {
            return "Up to \(max_height)p"
        }
        return nil
    }

    static func label(for preset: String) -> String {
        switch preset.lowercased() {
        case "original": return "Original"
        case "20mbps": return "20 Mbps"
        case "10mbps": return "10 Mbps"
        case "5mbps": return "5 Mbps"
        case "2mbps": return "2 Mbps"
        case "1mbps": return "1 Mbps"
        default:
            if preset.lowercased().hasSuffix("mbps") {
                return preset.dropLast(4) + " Mbps"
            }
            return preset.capitalized
        }
    }
}

struct SiloDownloadCapability: Codable, Hashable, Sendable {
    let revision: String?
    let state: String?
    let allowed: Bool?
    let enabled: Bool
    let download_allowed: Bool
    let file_delivery: Bool?
    let bounded_creation: Bool?
    let bounded_manifests: Bool?
    let proxy_delivery: Bool?
    let ordered_status: Bool?
    let quality_presets: [String]
    let quality_options: [SiloDownloadQualityOption]?
    let transcode_enabled: Bool?
    let transcode_user_allowed: Bool?
    let season_download: Bool?
    let series_monitoring: Bool?
    let bulk_quality: Bool?
    let batch_version: Bool?
    let preparation_progress: Bool?
    let direct_download_links: Bool?
    let prepare_again: Bool?
    let revoked_removes_local: Bool?

    var isEffectivelyAllowed: Bool {
        if let allowed { return enabled && allowed }
        return enabled && download_allowed
    }

    var canDownload: Bool {
        isEffectivelyAllowed && !quality_presets.isEmpty
    }

    var allowsSeasonDownload: Bool {
        canDownload && (season_download == true)
    }

    var allowsBulkQuality: Bool {
        bulk_quality == true
    }

    var resolvedQualityOptions: [SiloDownloadQualityOption] {
        if let quality_options, !quality_options.isEmpty {
            return quality_options
        }
        return quality_presets.map { SiloDownloadQualityOption(preset: $0, bitrate_kbps: nil, max_height: nil) }
    }
}

// MARK: - Silo v2 Download Registry Models

struct SiloDownloadPreparation: Codable, Hashable, Sendable {
    let state: String
    let queue_position: Int?
    let progress: Double?
    let remaining_seconds: Int?
}

struct SiloDownloadEntry: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let content_id: String
    let episode_id: String?
    let batch_id: String?
    let device_id: String?
    let media_file_id: String
    let file_size: Int64
    let bytes_sent: Int64?
    let kind: String?
    let status: String
    let quality: String
    let effective_quality: String?
    let delivery_format: String?
    let target_bitrate_kbps: Int?
    let revision: Int
    let created_at: String?
    let completed_at: String?
    let status_event_at: String?
    let preparation: SiloDownloadPreparation?
}

struct SiloDownloadSkipped: Codable, Hashable, Sendable {
    let episode_id: String?
    let download_id: String?
    let reason: String
}

struct SiloDownloadPageInfo: Codable, Hashable, Sendable {
    let has_more: Bool
    let next_cursor: String?
}

struct SiloDownloadPage: Codable, Hashable, Sendable {
    let items: [SiloDownloadEntry]
    let page: SiloDownloadPageInfo?
}

struct SiloDownloadCreatedPage: Codable, Hashable, Sendable {
    let items: [SiloDownloadEntry]
    let batch_id: String?
    let skipped: [SiloDownloadSkipped]?
    let page: SiloDownloadPageInfo?
}

// MARK: - Silo v2 Offline Manifest (v3)

struct SiloDownloadManifest: Codable, Hashable, Sendable {
    struct ArtworkURLs: Codable, Hashable, Sendable {
        let poster: String?
        let backdrop: String?
        let logo: String?
        let series_poster: String?
    }

    struct AudioTrack: Codable, Hashable, Sendable {
        let index: Int
        let language: String?
        let title: String?
        let codec: String?
        let channels: Int?
        let `default`: Bool?
    }

    struct Chapter: Codable, Hashable, Sendable {
        let index: Int?
        let title: String?
        let start_seconds: Double
        let end_seconds: Double?
    }

    struct Marker: Codable, Hashable, Sendable {
        let start: Double
        let end: Double
    }

    struct MarkerSegment: Codable, Hashable, Sendable {
        let kind: String
        let start_seconds: Double
        let end_seconds: Double
    }

    struct Subtitle: Codable, Hashable, Sendable {
        let language: String?
        let title: String?
        let format: String?
        let forced: Bool?
        let hearing_impaired: Bool?
        let external: Bool?
        let fetch_url: String?
        let file_size: Int64?
        let revision: String?
    }

    struct StableIdentity: Codable, Hashable, Sendable {
        let stable_type: String?
        let provider_ids: [String: String]?
    }

    struct Integrity: Codable, Hashable, Sendable {
        let expected_bytes: Int64?
        let media_file_hash: String?
        let metadata_etag: String?
    }

    let download_id: String
    let content_id: String
    let episode_id: String?
    let type: String
    let revision: Int
    let quality: String
    let effective_quality: String?
    let delivery_format: String?
    let target_bitrate_kbps: Int?
    let media_file_id: String
    let file_size: Int64

    let title: String
    let year: Int?
    let overview: String?
    let runtime: Int?
    let content_rating: String?
    let genres: [String]?
    let series_id: String?
    let series_title: String?
    let season_number: Int?
    let episode_number: Int?

    let poster_thumbhash: String?
    let backdrop_thumbhash: String?
    let series_poster_thumbhash: String?
    let artwork_urls: ArtworkURLs?

    let container: String?
    let codec_video: String?
    let codec_audio: String?
    let resolution: String?
    let hdr: Bool?
    let duration_seconds: Int?
    let selected_audio_track_index: Int?
    let audio_tracks: [AudioTrack]?

    let chapters: [Chapter]?
    let intro: Marker?
    let credits: Marker?
    let recap: Marker?
    let preview: Marker?
    let marker_segments: [MarkerSegment]?

    let subtitles: [Subtitle]?
    let stable_identity: StableIdentity?
    let integrity: Integrity?

    let manifest_version: Int?
    let generated_at: String?

    var playbackChapters: [PlaybackChapter] {
        (chapters ?? []).enumerated().map { idx, ch in
            let title = ch.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return PlaybackChapter(
                start: max(0, ch.start_seconds),
                title: (title?.isEmpty == false) ? title : "Chapter \(idx + 1)"
            )
        }
    }

    /// Builds Skip Intro / Recap / Credits cues directly from the offline manifest
    /// so skip prompts work identically in Airplane Mode.
    var offlinePlaybackSegments: MobilePlaybackSegments? {
        func seg(_ start: Double, _ end: Double) -> MobileIntroSegment? {
            guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
            return MobileIntroSegment(start: start, end: end)
        }
        var introSeg = intro.flatMap { seg($0.start, $0.end) }
        var recapSeg = recap.flatMap { seg($0.start, $0.end) }
        var outroSeg = credits.flatMap { seg($0.start, $0.end) }
        for occurrence in marker_segments ?? [] {
            guard let parsed = seg(occurrence.start_seconds, occurrence.end_seconds) else { continue }
            switch occurrence.kind.lowercased() {
            case "intro" where introSeg == nil: introSeg = parsed
            case "recap" where recapSeg == nil: recapSeg = parsed
            case "credits", "outro":
                if outroSeg == nil { outroSeg = parsed }
            default: break
            }
        }
        let segments = MobilePlaybackSegments(intro: introSeg, recap: recapSeg, outro: outroSeg, postCredits: nil)
        return segments.isEmpty ? nil : segments
    }

    var resolvedDurationSeconds: Double {
        if let duration_seconds, duration_seconds > 0 { return Double(duration_seconds) }
        if let runtime, runtime > 0 { return Double(runtime) }
        return 0
    }

    var preferredFileExtension: String {
        let raw = (container ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw {
        case "mp4", "m4v", "mov", "mkv", "webm", "ts", "m4b", "m4a", "mp3", "aac", "flac", "wav", "ogg", "opus":
            return raw
        case "matroska":
            return "mkv"
        case "mpegts":
            return "ts"
        default:
            if delivery_format == "remux" || delivery_format == "transcode" {
                return "mp4"
            }
            if type.lowercased() == "audiobook" {
                return "m4b"
            }
            return "mp4"
        }
    }
}

// MARK: - Local Offline Download Persistence Models

enum SiloDownloadMediaKind: String, Codable, Hashable, Sendable, CaseIterable {
    case movie
    case episode
    case audiobook

    var displayLabel: String {
        switch self {
        case .movie: "Movie"
        case .episode: "Episode"
        case .audiobook: "Audiobook"
        }
    }

    var mediaItemType: String {
        switch self {
        case .movie: "Movie"
        case .episode: "Episode"
        case .audiobook: "Audiobook"
        }
    }
}

enum SiloLocalDownloadState: String, Codable, Hashable, Sendable {
    case queued
    case preparing
    case downloading
    case paused
    case completed
    case failed
    case revoked

    var isActive: Bool {
        self == .queued || self == .preparing || self == .downloading
    }

    var isIncomplete: Bool {
        self != .completed && self != .revoked
    }
}

struct SiloDownloadedSubtitle: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let language: String
    let title: String
    let format: String
    let forced: Bool
    let hearingImpaired: Bool
    let relativePath: String
    let revision: String?
}

struct SiloLocalDownloadRecord: Codable, Hashable, Sendable, Identifiable {
    /// Durable local primary key: Silo `download_id` for managed rows, or
    /// `audiobook:<profileID>:<contentID>` for multi-part audiobooks.
    let id: String
    /// Silo server `download_id` when backed by a managed `/api/v2/downloads` row.
    var serverDownloadID: String?
    let serverProfileID: UUID
    var serverName: String

    let contentID: String
    var episodeID: String?
    var batchID: String?
    var mediaFileID: String?
    let mediaKind: SiloDownloadMediaKind

    var title: String
    var year: Int?
    var overview: String?
    var contentRating: String?
    var genres: [String]
    var seriesID: String?
    var seriesTitle: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var authorLine: String?
    var narratorLine: String?
    var durationSeconds: Double

    var quality: String
    var effectiveQuality: String?
    var deliveryFormat: String?
    var revision: Int

    var state: SiloLocalDownloadState
    var preparationState: String?
    var preparationProgress: Double?
    var queuePosition: Int?
    var remainingSeconds: Int?

    var bytesDownloaded: Int64
    var totalBytes: Int64
    var fileSize: Int64
    /// Multi-part audiobook tracking (1 for single-file movies/episodes/audiobooks).
    var totalParts: Int
    var completedParts: Int

    /// Paths relative to `Application Support/LineupSiloDownloads/`.
    var folderName: String
    var localMediaPaths: [String]
    var localManifestPath: String?
    var localPosterPath: String?
    var localBackdropPath: String?
    var localSeriesPosterPath: String?
    var localSubtitles: [SiloDownloadedSubtitle]
    var audiobookDetail: SiloAudiobookDetail?
    var remotePosterURL: String?

    var lastError: String?
    var createdAt: Date
    var updatedAt: Date
    var completedAt: Date?

    var isCompleted: Bool { state == .completed && !localMediaPaths.isEmpty }

    var episodeCode: String? {
        guard let episodeNumber else { return nil }
        return String(format: "S%02dE%02d", seasonNumber ?? 1, episodeNumber)
    }

    /// The Silo `media_item_id` used for `/api/v2/sync/progress` and local resume tracking.
    var progressMediaItemID: String {
        if mediaKind == .episode, let episodeID, !episodeID.isEmpty {
            return episodeID
        }
        return contentID
    }

    var qualityDisplayLabel: String {
        SiloDownloadQualityOption.label(for: effectiveQuality ?? quality)
    }

    var effectiveByteSize: Int64 {
        if fileSize > 0 { return fileSize }
        if totalBytes > 0 { return totalBytes }
        return bytesDownloaded
    }

    var transferProgress: Double {
        switch state {
        case .completed:
            return 1.0
        case .preparing:
            if let preparationProgress, preparationProgress.isFinite {
                return min(max(preparationProgress, 0), 0.99)
            }
            return 0
        case .downloading, .paused:
            if totalParts > 1 {
                let partFrac: Double = totalBytes > 0 ? min(max(Double(bytesDownloaded) / Double(totalBytes), 0), 1) : 0
                return min(max((Double(completedParts) + partFrac) / Double(totalParts), 0), 0.99)
            }
            if totalBytes > 0 {
                return min(max(Double(bytesDownloaded) / Double(totalBytes), 0), 0.99)
            }
            if fileSize > 0 && bytesDownloaded > 0 {
                return min(max(Double(bytesDownloaded) / Double(fileSize), 0), 0.99)
            }
            return 0
        case .queued, .failed, .revoked:
            return 0
        }
    }

    var statusSummary: String {
        switch state {
        case .queued:
            return "Queued…"
        case .preparing:
            if preparationState == "queued", let pos = queuePosition, pos > 0 {
                return "Waiting in server queue (#\(pos))…"
            }
            if preparationState == "paused" {
                return "Server preparation paused"
            }
            if let pct = preparationProgress, pct > 0 {
                let percent = Int((min(max(pct, 0), 1) * 100).rounded())
                if let rem = remainingSeconds, rem > 0 {
                    return "Preparing \(percent)% · \(SiloDownloadFormatters.shortDuration(Double(rem))) left"
                }
                return "Preparing \(percent)%…"
            }
            return "Preparing on server…"
        case .downloading:
            if totalParts > 1 {
                let partNum = min(completedParts + 1, totalParts)
                if totalBytes > 0 {
                    return "Part \(partNum)/\(totalParts) · \(SiloDownloadFormatters.bytes(bytesDownloaded)) / \(SiloDownloadFormatters.bytes(totalBytes))"
                }
                return "Downloading part \(partNum) of \(totalParts)…"
            }
            if totalBytes > 0 {
                let pct = Int((min(max(Double(bytesDownloaded) / Double(totalBytes), 0), 1) * 100).rounded())
                return "\(pct)% · \(SiloDownloadFormatters.bytes(bytesDownloaded)) / \(SiloDownloadFormatters.bytes(totalBytes))"
            }
            if bytesDownloaded > 0 {
                return "Downloading · \(SiloDownloadFormatters.bytes(bytesDownloaded))"
            }
            return "Starting download…"
        case .paused:
            if totalBytes > 0 && bytesDownloaded > 0 {
                let pct = Int((min(max(Double(bytesDownloaded) / Double(totalBytes), 0), 1) * 100).rounded())
                return "Paused · \(pct)%"
            }
            return "Paused"
        case .completed:
            var parts: [String] = []
            if effectiveByteSize > 0 { parts.append(SiloDownloadFormatters.bytes(effectiveByteSize)) }
            if mediaKind != .audiobook { parts.append(qualityDisplayLabel) }
            if totalParts > 1 { parts.append("\(totalParts) parts") }
            return parts.joined(separator: " · ")
        case .failed:
            return lastError ?? "Download failed"
        case .revoked:
            return "Revoked by server"
        }
    }

    /// Synthesizes a `MediaItem` suitable for offline playback tracking and UI
    /// rendering even when the server is unreachable.
    func asOfflineMediaItem() -> MediaItem {
        MediaItem(
            id: progressMediaItemID,
            name: title,
            type: mediaKind.mediaItemType,
            overview: overview,
            productionYear: year,
            primaryImageAspectRatio: mediaKind == .audiobook ? 1.0 : (mediaKind == .episode ? 16 / 9 : 2 / 3),
            childCount: nil,
            genres: genres.isEmpty ? nil : genres,
            officialRating: contentRating,
            runTimeTicks: durationSeconds > 0 ? Int64(durationSeconds * 10_000_000) : nil,
            indexNumber: episodeNumber,
            parentIndexNumber: seasonNumber,
            seriesName: seriesTitle,
            seriesID: seriesID,
            posterURL: remotePosterURL,
            serverID: serverProfileID
        )
    }
}

struct SiloOfflineProgressEvent: Codable, Hashable, Sendable, Identifiable {
    var id: String { "\(serverProfileID.uuidString)|\(mediaItemID)" }
    let serverProfileID: UUID
    let mediaItemID: String
    var positionSeconds: Double
    var durationSeconds: Double
    var updatedAt: Date
    var isAudiobook: Bool
}

struct SiloPendingDownloadDelete: Codable, Hashable, Sendable, Identifiable {
    var id: String { "\(serverProfileID.uuidString)|\(serverDownloadID)" }
    let serverProfileID: UUID
    let serverDownloadID: String
    let queuedAt: Date
}

// MARK: - Formatting & Helpers

enum SiloDownloadFormatters {
    static func bytes(_ count: Int64) -> String {
        guard count > 0 else { return "0 MB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = count >= 1_000_000_000 ? [.useGB] : [.useMB, .useKB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: count)
    }

    static func shortDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    static func sanitizedFolderName(for id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let raw = String(cleaned)
        return raw.isEmpty ? UUID().uuidString : String(raw.prefix(96))
    }

    static func rfc3339UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
