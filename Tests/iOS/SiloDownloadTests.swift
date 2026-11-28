import XCTest
@testable import LineupiOS

final class SiloDownloadTests: XCTestCase {

    // MARK: - Capability Decoding & Gating

    func testDownloadCapabilityDecodesAndGatesQualityPresets() throws {
        let json = """
        {
          "revision": "rev-1",
          "state": "available",
          "allowed": true,
          "enabled": true,
          "download_allowed": true,
          "file_delivery": true,
          "bounded_creation": true,
          "bounded_manifests": true,
          "proxy_delivery": false,
          "ordered_status": true,
          "quality_presets": ["original", "10mbps", "2mbps"],
          "quality_options": [
            { "preset": "original" },
            { "preset": "10mbps", "bitrate_kbps": 10000, "max_height": 1080 },
            { "preset": "2mbps", "bitrate_kbps": 2000, "max_height": 720 }
          ],
          "transcode_enabled": true,
          "transcode_user_allowed": true,
          "season_download": true,
          "bulk_quality": true,
          "prepare_again": true,
          "revoked_removes_local": true
        }
        """.data(using: .utf8)!

        let cap = try JSONDecoder().decode(SiloDownloadCapability.self, from: json)
        XCTAssertTrue(cap.canDownload)
        XCTAssertTrue(cap.allowsSeasonDownload)
        XCTAssertTrue(cap.allowsBulkQuality)
        XCTAssertEqual(cap.resolvedQualityOptions.map(\.displayTitle), ["Original", "10 Mbps", "2 Mbps"])
        XCTAssertEqual(cap.resolvedQualityOptions[1].detailSubtitle, "Up to 1080p")
    }

    func testDownloadCapabilityHidesDownloadsWhenAllowedIsFalseOrPresetsEmpty() throws {
        let demoRefused = """
        {
          "enabled": true,
          "download_allowed": true,
          "allowed": false,
          "quality_presets": ["original"]
        }
        """.data(using: .utf8)!
        let cap1 = try JSONDecoder().decode(SiloDownloadCapability.self, from: demoRefused)
        XCTAssertFalse(cap1.canDownload)

        let emptyPresets = """
        {
          "enabled": true,
          "download_allowed": true,
          "allowed": true,
          "quality_presets": []
        }
        """.data(using: .utf8)!
        let cap2 = try JSONDecoder().decode(SiloDownloadCapability.self, from: emptyPresets)
        XCTAssertFalse(cap2.canDownload)
    }

    // MARK: - Manifest Decoding (Chapters, Markers, Extensions)

    func testManifestV3DecodesChaptersMarkersAndFileExtension() throws {
        let json = """
        {
          "download_id": "dl_01",
          "content_id": "sr_10",
          "episode_id": "ep_22",
          "type": "episode",
          "revision": 2,
          "quality": "10mbps",
          "effective_quality": "10mbps",
          "delivery_format": "transcode",
          "target_bitrate_kbps": 10000,
          "media_file_id": "42",
          "file_size": 104857600,
          "title": "Vision Quest",
          "year": 2015,
          "overview": "Elevator bottle episode.",
          "series_id": "sr_10",
          "series_title": "Archer (2009)",
          "season_number": 6,
          "episode_number": 5,
          "container": "mp4",
          "duration_seconds": 1500,
          "chapters": [
            { "index": 0, "title": "Cold Open", "start_seconds": 0, "end_seconds": 120 },
            { "index": 1, "title": "", "start_seconds": 120, "end_seconds": 600 }
          ],
          "marker_segments": [
            { "kind": "intro", "start_seconds": 45, "end_seconds": 95 },
            { "kind": "credits", "start_seconds": 1410, "end_seconds": 1500 }
          ],
          "subtitles": [
            {
              "language": "en",
              "format": "vtt",
              "forced": false,
              "hearing_impaired": false,
              "external": true,
              "fetch_url": "/api/v2/downloads/dl_01/subtitles/external:0"
            }
          ],
          "manifest_version": 3
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(SiloDownloadManifest.self, from: json)
        XCTAssertEqual(manifest.preferredFileExtension, "mp4")
        XCTAssertEqual(manifest.playbackChapters.count, 2)
        XCTAssertEqual(manifest.playbackChapters[0].title, "Cold Open")
        XCTAssertEqual(manifest.playbackChapters[1].title, "Chapter 2")

        let segments = try XCTUnwrap(manifest.offlinePlaybackSegments)
        XCTAssertEqual(segments.intro, MobileIntroSegment(start: 45, end: 95))
        XCTAssertEqual(segments.outro, MobileIntroSegment(start: 1410, end: 1500))
        XCTAssertNil(segments.recap)
    }

    // MARK: - Local Store Persistence & Progress Queue

    func testLocalStorePersistsRecordsFilesAndOfflineProgressQueue() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiloDownloadTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = SiloDownloadLocalStore(rootDirectory: tempRoot)
        let profileID = UUID()
        let now = Date()

        // Move a simulated downloaded file into durable storage
        let tmpFile = tempRoot.appendingPathComponent("incoming.tmp")
        let payload = Data(repeating: 0xAB, count: 4096)
        try payload.write(to: tmpFile)
        let moved = try store.moveDownloadedFile(from: tmpFile, folderName: "dl_abc", fileName: "media.mp4")
        XCTAssertEqual(moved.relativePath, "dl_abc/media.mp4")
        XCTAssertEqual(moved.byteCount, 4096)
        XCTAssertTrue(store.fileExists(relativePath: moved.relativePath))
        XCTAssertEqual(store.folderDiskUsage(folderName: "dl_abc"), 4096)

        // Save and reload index record
        let record = SiloLocalDownloadRecord(
            id: "dl_abc",
            serverDownloadID: "dl_abc",
            serverProfileID: profileID,
            serverName: "Home Silo",
            contentID: "mv_1",
            episodeID: nil,
            batchID: nil,
            mediaFileID: "101",
            mediaKind: .movie,
            title: "Dune",
            year: 2021,
            overview: "Desert epic",
            contentRating: "PG-13",
            genres: ["Sci-Fi"],
            seriesID: nil,
            seriesTitle: nil,
            seasonNumber: nil,
            episodeNumber: nil,
            authorLine: nil,
            narratorLine: nil,
            durationSeconds: 9300,
            quality: "10mbps",
            effectiveQuality: "10mbps",
            deliveryFormat: "transcode",
            revision: 1,
            state: .completed,
            preparationState: nil,
            preparationProgress: nil,
            queuePosition: nil,
            remainingSeconds: nil,
            bytesDownloaded: 4096,
            totalBytes: 4096,
            fileSize: 4096,
            totalParts: 1,
            completedParts: 1,
            folderName: "dl_abc",
            localMediaPaths: [moved.relativePath],
            localManifestPath: nil,
            localPosterPath: nil,
            localBackdropPath: nil,
            localSeriesPosterPath: nil,
            localSubtitles: [],
            audiobookDetail: nil,
            remotePosterURL: nil,
            lastError: nil,
            createdAt: now,
            updatedAt: now,
            completedAt: now
        )
        store.saveRecords([record])
        let reloaded = store.loadRecords()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded[0].id, "dl_abc")
        XCTAssertTrue(reloaded[0].isCompleted)
        XCTAssertEqual(reloaded[0].asOfflineMediaItem().type, "Movie")

        // Save and reload offline progress events + pending deletes
        let event = SiloOfflineProgressEvent(
            serverProfileID: profileID,
            mediaItemID: "mv_1",
            positionSeconds: 1234.5,
            durationSeconds: 9300,
            updatedAt: now,
            isAudiobook: false
        )
        store.saveOfflineProgress([event])
        XCTAssertEqual(store.loadOfflineProgress().count, 1)
        XCTAssertEqual(store.loadOfflineProgress()[0].positionSeconds, 1234.5)

        let pendingDel = SiloPendingDownloadDelete(serverProfileID: profileID, serverDownloadID: "dl_abc", queuedAt: now)
        store.savePendingDeletes([pendingDel])
        XCTAssertEqual(store.loadPendingDeletes().count, 1)

        // Remove folder cleans disk
        store.removeFolder(folderName: "dl_abc")
        XCTAssertFalse(store.fileExists(relativePath: moved.relativePath))
    }

    // MARK: - Manager State & Multi-Part Progress Calculation

    @MainActor
    func testManagerOfflineProgressQueueDeduplicatesAndMultiPartProgressComputes() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiloManagerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let manager = MobileSiloDownloadManager(store: SiloDownloadLocalStore(rootDirectory: tempRoot))
        let profileID = UUID()

        manager.queueOfflineProgress(profileID: profileID, mediaItemID: "ep_9", positionSeconds: 120, durationSeconds: 1800)
        manager.queueOfflineProgress(profileID: profileID, mediaItemID: "ep_9", positionSeconds: 450, durationSeconds: 1800)
        XCTAssertEqual(manager.offlineProgressQueue.count, 1)
        XCTAssertEqual(manager.offlineProgressQueue[0].positionSeconds, 450)

        let now = Date()
        let multiPartBook = SiloLocalDownloadRecord(
            id: "audiobook:test:book_1",
            serverDownloadID: nil,
            serverProfileID: profileID,
            serverName: "Silo",
            contentID: "book_1",
            episodeID: nil,
            batchID: nil,
            mediaFileID: "1",
            mediaKind: .audiobook,
            title: "Multi-Part Book",
            year: 2025,
            overview: nil,
            contentRating: nil,
            genres: [],
            seriesID: nil,
            seriesTitle: nil,
            seasonNumber: nil,
            episodeNumber: nil,
            authorLine: "Author",
            narratorLine: "Narrator",
            durationSeconds: 36000,
            quality: "original",
            effectiveQuality: "original",
            deliveryFormat: "original",
            revision: 1,
            state: .downloading,
            preparationState: nil,
            preparationProgress: nil,
            queuePosition: nil,
            remainingSeconds: nil,
            bytesDownloaded: 500,
            totalBytes: 1000,
            fileSize: 0,
            totalParts: 4,
            completedParts: 1,
            folderName: "book_1",
            localMediaPaths: ["book_1/part-0.m4b"],
            localManifestPath: nil,
            localPosterPath: nil,
            localBackdropPath: nil,
            localSeriesPosterPath: nil,
            localSubtitles: [],
            audiobookDetail: nil,
            remotePosterURL: nil,
            lastError: nil,
            createdAt: now,
            updatedAt: now,
            completedAt: nil
        )
        // Part 1 done (1.0) + half of part 2 (0.5) out of 4 = 0.375
        XCTAssertEqual(multiPartBook.transferProgress, 0.375, accuracy: 0.001)
        XCTAssertTrue(multiPartBook.statusSummary.contains("Part 2/4"))
    }

    // MARK: - Download Capabilities Schema

    func testDefaultDownloadCapabilitiesIncludeRequiredSiloV2Fields() {
        let videoCaps = SiloClient.defaultDownloadCapabilities(audioOnly: false)
        XCTAssertNotNil(videoCaps["codecs_video"] as? [String])
        XCTAssertNotNil(videoCaps["codecs_audio"] as? [String])
        XCTAssertNotNil(videoCaps["containers"] as? [String])
        XCTAssertEqual(videoCaps["max_resolution"] as? String, "2160p")
        XCTAssertEqual(videoCaps["hdr"] as? Bool, true)

        let audioCaps = SiloClient.defaultDownloadCapabilities(audioOnly: true)
        let containers = audioCaps["containers"] as? [String] ?? []
        XCTAssertTrue(containers.contains("m4b"))
        XCTAssertTrue(containers.contains("mp3"))
        XCTAssertFalse(containers.contains("ogg"))
        XCTAssertEqual(audioCaps["hdr"] as? Bool, false)
    }
}
