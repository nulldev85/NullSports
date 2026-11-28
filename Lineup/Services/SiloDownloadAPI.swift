import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Silo v2 Downloads & Offline Sync API

extension SiloClient {
    /// Device metadata headers accepted by Silo's `POST /api/v2/downloads`.
    private static func downloadDeviceHeaders() -> [String: String] {
        #if os(tvOS)
        let platform = "tvos"
        let fallbackName = "Apple TV"
        #else
        let platform = "ios"
        let fallbackName = "iPhone"
        #endif
        var headers: [String: String] = ["X-Silo-Device-Platform": platform]
        #if canImport(UIKit)
        let modelName = MainActor.assumeIsolatedIfPossible { UIDevice.current.name } ?? fallbackName
        let trimmed = String(modelName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if !trimmed.isEmpty { headers["X-Silo-Device-Name"] = trimmed }
        #else
        headers["X-Silo-Device-Name"] = fallbackName
        #endif
        return headers
    }

    /// Flat device decode capabilities sent with `POST /api/v2/downloads` so
    /// Silo knows which source files direct-download untouched and which need
    /// server-side compatibility remuxing.
    static func defaultDownloadCapabilities(audioOnly: Bool) -> [String: Any] {
        if audioOnly {
            return [
                "codecs_video": ["h264"],
                "codecs_audio": ["aac", "mp3", "alac", "flac", "ac3", "eac3", "pcm_s16le", "pcm_s24le", "opus"],
                "audio_passthrough_codecs": [],
                "containers": ["m4b", "m4a", "mp4", "mp3", "aac", "flac", "alac", "wav", "aiff", "caf", "mpegts", "ts"],
                "max_resolution": "1080p",
                "hdr": false
            ]
        }
        // Lineup plays downloaded video with Aether/MPV, so MKV/MP4/MOV and
        // modern codecs (H.264, HEVC, VP9, AV1) direct-download cleanly without
        // forcing an unnecessary server remux when Original is selected.
        return [
            "codecs_video": ["h264", "hevc", "vp9", "av1"],
            "codecs_audio": ["aac", "ac3", "eac3", "flac", "mp3", "opus", "dts", "truehd", "alac", "pcm_s16le", "pcm_s24le"],
            "audio_passthrough_codecs": ["ac3", "eac3"],
            "containers": ["mp4", "mkv", "mov", "m4v", "webm", "ts"],
            "max_resolution": "2160p",
            "hdr": true
        ]
    }

    /// `GET /api/v2/capabilities/downloads`
    func downloadCapability() async throws -> SiloDownloadCapability {
        try await transport.get(["capabilities", "downloads"])
    }

    /// `GET /api/v2/downloads` (single page)
    func listDownloads(cursor: String? = nil, limit: Int = 50) async throws -> SiloDownloadPage {
        var query: [URLQueryItem] = [.init(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let cursor, !cursor.isEmpty {
            query.append(.init(name: "cursor", value: cursor))
        }
        return try await transport.get(["downloads"], query: query)
    }

    /// Walks every page of `GET /api/v2/downloads` for this device/profile.
    func listAllDownloads(maxPages: Int = 20) async throws -> [SiloDownloadEntry] {
        var all: [SiloDownloadEntry] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        for _ in 0..<maxPages {
            let page = try await listDownloads(cursor: cursor, limit: 100)
            all.append(contentsOf: page.items)
            guard page.page?.has_more == true,
                  let next = page.page?.next_cursor, !next.isEmpty,
                  seenCursors.insert(next).inserted else {
                break
            }
            cursor = next
        }
        return all
    }

    /// `POST /api/v2/downloads` for a single movie, episode, or single-file audiobook.
    func createSingleDownload(
        contentID: String,
        episodeID: String? = nil,
        mediaFileID: String? = nil,
        quality: String = "original",
        expectedRevision: Int = 0,
        expectedDownloadID: String? = nil,
        audioOnly: Bool = false
    ) async throws -> SiloDownloadEntry {
        var body: [String: Any] = [
            "content_id": contentID,
            "quality": quality,
            "expected_revision": max(0, expectedRevision),
            "caps": Self.defaultDownloadCapabilities(audioOnly: audioOnly)
        ]
        if let episodeID, !episodeID.isEmpty {
            body["episode_id"] = episodeID
        }
        if let mediaFileID, !mediaFileID.isEmpty {
            body["media_file_id"] = mediaFileID
        }
        if expectedRevision > 0, let expectedDownloadID, !expectedDownloadID.isEmpty {
            body["expected_download_id"] = expectedDownloadID
        }
        let response: SiloDownloadCreatedPage = try await transport.get(
            ["downloads"],
            method: "POST",
            body: body,
            extraHeaders: Self.downloadDeviceHeaders()
        )
        guard let first = response.items.first else {
            throw MediaIntegrationError.invalidResponse
        }
        return first
    }

    /// `POST /api/v2/downloads` with `series: true` (whole series or one season),
    /// following all cursor pages automatically.
    func createSeriesDownloads(
        contentID: String,
        seasonNumber: Int? = nil,
        batchID: String = "b_" + UUID().uuidString.lowercased(),
        quality: String = "original",
        mediaFileID: String? = nil,
        maxPages: Int = 25
    ) async throws -> (batchID: String, items: [SiloDownloadEntry], skipped: [SiloDownloadSkipped]) {
        var collected: [SiloDownloadEntry] = []
        var skipped: [SiloDownloadSkipped] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        let extraHeaders = Self.downloadDeviceHeaders()

        for _ in 0..<maxPages {
            var body: [String: Any] = [
                "content_id": contentID,
                "series": true,
                "batch_id": batchID,
                "quality": quality,
                "caps": Self.defaultDownloadCapabilities(audioOnly: false)
            ]
            if let seasonNumber { body["season_number"] = seasonNumber }
            if let mediaFileID, !mediaFileID.isEmpty { body["media_file_id"] = mediaFileID }

            var query: [URLQueryItem] = [.init(name: "limit", value: "50")]
            if let cursor, !cursor.isEmpty {
                query.append(.init(name: "cursor", value: cursor))
            }

            let page: SiloDownloadCreatedPage = try await transport.get(
                ["downloads"],
                method: "POST",
                query: query,
                body: body,
                extraHeaders: extraHeaders
            )
            collected.append(contentsOf: page.items)
            if let pageSkipped = page.skipped { skipped.append(contentsOf: pageSkipped) }

            guard page.page?.has_more == true,
                  let next = page.page?.next_cursor, !next.isEmpty,
                  seenCursors.insert(next).inserted else {
                break
            }
            cursor = next
        }
        return (batchID, collected, skipped)
    }

    /// `PATCH /api/v2/downloads/{id}` — reports `downloading` or `completed`
    /// with revision + captured UTC timestamp.
    @discardableResult
    func reportDownloadStatus(
        id: String,
        status: String,
        revision: Int,
        updatedAt: Date = Date()
    ) async throws -> SiloDownloadEntry {
        let body: [String: Any] = [
            "status": status,
            "revision": max(1, revision),
            "updated_at": SiloDownloadFormatters.rfc3339UTC(updatedAt)
        ]
        return try await transport.get(["downloads", id], method: "PATCH", body: body)
    }

    /// `DELETE /api/v2/downloads/{id}` — removes managed entry (or confirms
    /// local deletion of a revoked entry).
    func deleteDownload(id: String) async throws {
        try await transport.mutate(["downloads", id], method: "DELETE")
    }

    /// `POST /api/v2/downloads/{id}/prepare` — asks Silo to prepare an expired
    /// transcode/remux artifact again.
    func prepareDownloadAgain(id: String) async throws -> SiloDownloadEntry {
        try await transport.get(["downloads", id, "prepare"], method: "POST")
    }

    /// `GET /api/v2/downloads/{id}/manifest`
    func downloadManifest(id: String) async throws -> SiloDownloadManifest {
        try await transport.get(["downloads", id, "manifest"])
    }

    /// Builds an authenticated `URLRequest` for streaming a managed download's
    /// media file bytes (supports HTTP Range & background `URLSession`).
    func downloadFileRequest(id: String, useProxy: Bool) async throws -> URLRequest {
        let endpoint = useProxy ? "file-proxy" : "file"
        let url = try http.url(["api", "v2", "downloads", id, endpoint])
        let headers = try await transport.authorizedHeaders()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// Builds an authenticated `URLRequest` for downloading an individual file
    /// by `file_id` (used for multi-part audiobook parts).
    func directDownloadFileRequest(fileID: String, useProxy: Bool) async throws -> URLRequest {
        let endpoint = useProxy ? "direct-download-proxy" : "direct-download"
        let url = try http.url(["api", "v2", endpoint], query: [.init(name: "file_id", value: fileID)])
        let headers = try await transport.authorizedHeaders()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// Fetches artwork or subtitle bytes from a manifest's authenticated proxy path.
    func downloadAssetData(relativePath: String) async throws -> Data {
        try await transport.fetchAsset(relativePath: relativePath)
    }

    /// `POST /api/v2/sync/progress` — flushes queued offline watch/listen events.
    /// Returns the indices of events the server confirmed as `"success"`.
    func syncOfflineProgress(events: [SiloOfflineProgressEvent]) async throws -> Set<Int> {
        guard !events.isEmpty else { return [] }
        struct SyncItemResult: Decodable {
            let index: Int
            let status: String
        }
        struct SyncResponse: Decodable {
            let items: [SyncItemResult]
        }
        let items: [[String: Any]] = events.map { event in
            [
                "media_item_id": event.mediaItemID,
                "position_ms": max(0, Int64((event.positionSeconds * 1000).rounded())),
                "duration_ms": max(0, Int64((event.durationSeconds * 1000).rounded())),
                "updated_at": SiloDownloadFormatters.rfc3339UTC(event.updatedAt)
            ]
        }
        let response: SyncResponse = try await transport.get(["sync", "progress"], method: "POST", body: ["items": items])
        return Set(response.items.filter { $0.status == "success" }.map(\.index))
    }
}

private extension MainActor {
    /// Reads a quick UIKit string on main if already on main, otherwise returns nil
    /// so non-isolated callers never deadlock.
    static func assumeIsolatedIfPossible<T: Sendable>(_ body: @MainActor () -> T) -> T? {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(body)
        }
        return nil
    }
}
