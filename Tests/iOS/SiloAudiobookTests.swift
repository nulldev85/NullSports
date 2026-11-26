import XCTest
@testable import LineupiOS

final class SiloAudiobookTests: XCTestCase {
    override func tearDown() {
        SiloAudiobookStubProtocol.reset()
        super.tearDown()
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SiloAudiobookStubProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: - Timeline Stitching & Chapter Math

    func testMultiPartTimelineStitchesDurationsAndFlattensChapters() {
        let files: [SiloAudiobookTimeline.InputFile] = [
            .init(
                fileID: "f-2",
                fileName: "02_part_two.mp3",
                container: "mp3",
                codecAudio: "mp3",
                bitrate: 128_000,
                fileSize: 10_000_000,
                durationSeconds: 1800,
                partIndex: 2,
                chapters: [
                    .init(index: 0, title: "Chapter 3", startSeconds: 0, endSeconds: 900, source: "embedded"),
                    .init(index: 1, title: "Chapter 4", startSeconds: 900, endSeconds: 1800, source: "embedded")
                ]
            ),
            .init(
                fileID: "f-1",
                fileName: "01_part_one.mp3",
                container: "mp3",
                codecAudio: "mp3",
                bitrate: 128_000,
                fileSize: 9_000_000,
                durationSeconds: 1200,
                partIndex: 1,
                chapters: [
                    .init(index: 0, title: "Prologue", startSeconds: 0, endSeconds: 300, source: "embedded"),
                    .init(index: 1, title: "Chapter 1", startSeconds: 300, endSeconds: 1200, source: "embedded")
                ]
            )
        ]

        let built = SiloAudiobookTimeline.build(from: files)
        XCTAssertEqual(built.totalDurationSeconds, 3000)
        XCTAssertEqual(built.parts.map(\.fileID), ["f-1", "f-2"])
        XCTAssertEqual(built.parts[0].startOffsetSeconds, 0)
        XCTAssertEqual(built.parts[0].endOffsetSeconds, 1200)
        XCTAssertEqual(built.parts[1].startOffsetSeconds, 1200)
        XCTAssertEqual(built.parts[1].endOffsetSeconds, 3000)

        XCTAssertEqual(built.chapters.map(\.title), ["Prologue", "Chapter 1", "Chapter 3", "Chapter 4"])
        XCTAssertEqual(built.chapters.map(\.startSeconds), [0, 300, 1200, 2100])
        XCTAssertEqual(built.chapters.map(\.endSeconds), [300, 1200, 2100, 3000])
        XCTAssertEqual(built.chapters.map(\.index), [0, 1, 2, 3])

        XCTAssertEqual(SiloAudiobookTimeline.partIndex(in: built.parts, at: 0), 0)
        XCTAssertEqual(SiloAudiobookTimeline.partIndex(in: built.parts, at: 1199), 0)
        XCTAssertEqual(SiloAudiobookTimeline.partIndex(in: built.parts, at: 1200), 1)
        XCTAssertEqual(SiloAudiobookTimeline.localTime(in: built.parts[1], for: 1550), 350)
        XCTAssertEqual(
            SiloAudiobookTimeline.absoluteTime(part: built.parts[1], timelineOffsetSeconds: 100, playerSeconds: 250),
            1550
        )

        let active = SiloAudiobookTimeline.chapter(in: built.chapters, at: 1350)
        XCTAssertEqual(active?.title, "Chapter 3")
        XCTAssertEqual(SiloAudiobookTimeline.nextChapterStart(in: built.chapters, after: active), 2100)
        // >3s into Chapter 3 restarts Chapter 3; <=3s jumps to Chapter 1.
        XCTAssertEqual(SiloAudiobookTimeline.previousChapterStart(in: built.chapters, current: active, currentTime: 1210), 1200)
        XCTAssertEqual(SiloAudiobookTimeline.previousChapterStart(in: built.chapters, current: active, currentTime: 1202), 300)
    }

    func testMultiPartWithoutEmbeddedChaptersSynthesizesPartChapters() {
        let files: [SiloAudiobookTimeline.InputFile] = [
            .init(fileID: "p1", fileName: "01_Opening.mp3", container: "mp3", codecAudio: "mp3", bitrate: 128_000, fileSize: 1000, durationSeconds: 600, partIndex: 0, chapters: []),
            .init(fileID: "p2", fileName: "02_Middle.mp3", container: "mp3", codecAudio: "mp3", bitrate: 128_000, fileSize: 1000, durationSeconds: 900, partIndex: 1, chapters: [])
        ]

        let built = SiloAudiobookTimeline.build(from: files)
        XCTAssertEqual(built.chapters.count, 2)
        XCTAssertEqual(built.chapters[0].title, "01 Opening")
        XCTAssertEqual(built.chapters[0].startSeconds, 0)
        XCTAssertEqual(built.chapters[1].title, "02 Middle")
        XCTAssertEqual(built.chapters[1].startSeconds, 600)
        XCTAssertEqual(built.chapters[1].endSeconds, 1500)
    }

    func testSmartRewindAndFormattingHelpers() {
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 5), 0)
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 30), 2)
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 120), 5)
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 900), 10)
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 3600), 15)
        XCTAssertEqual(SiloAudiobookTimeline.smartRewindSeconds(forPausedDuration: 10_000), 20)

        XCTAssertEqual(SiloAudiobookTimeline.formatClock(65), "1:05")
        XCTAssertEqual(SiloAudiobookTimeline.formatClock(3661), "1:01:01")
        XCTAssertEqual(SiloAudiobookTimeline.formatRemaining(3600, rate: 1.0), "1h left")
        XCTAssertEqual(SiloAudiobookTimeline.formatRemaining(3600, rate: 2.0), "30m left")
        XCTAssertEqual(SiloAudiobookTimeline.formatDuration(5400), "1h 30m")
    }

    // MARK: - Silo v2 Audiobook API Contracts

    func testSiloAudiobookDetailDecodesRichMetadataVariantsAndChapters() async throws {
        let network = stubSession()
        defer { network.invalidateAndCancel() }
        let client = try SiloClient(
            address: "https://silo-audiobook.test",
            credential: .init(accessToken: "fixture-token"),
            profileID: "profile:1",
            deviceID: "fixture-device",
            session: network
        )

        SiloAudiobookStubProtocol.install { request in
            switch request.url?.path {
            case "/api/v2/catalog/items/book:dune":
                return .json("""
                {
                  "content_id": "book:dune",
                  "title": "Dune",
                  "overview": "Set on the desert planet Arrakis.",
                  "year": 1965,
                  "genres": ["Sci-Fi"],
                  "poster_url": "/api/v2/art/dune.jpg",
                  "user_state": {"played": false, "is_favorite": true, "in_watchlist": true},
                  "audiobook": {
                    "authors": [{"name": "Frank Herbert", "person_id": "p:fh"}],
                    "narrators": [{"name": "Scott Brick", "person_id": "p:sb"}],
                    "publisher": "Macmillan Audio",
                    "total_duration_seconds": 75600,
                    "series": {
                      "name": "Dune Chronicles",
                      "entries": [
                        {"content_id": "book:dune", "title": "Dune", "series_index": 1, "poster_url": "/api/v2/art/dune.jpg"},
                        {"content_id": "book:messiah", "title": "Dune Messiah", "series_index": 2, "poster_url": "/api/v2/art/messiah.jpg"}
                      ]
                    },
                    "other_narrations": [
                      {"content_id": "book:dune-alt", "title": "Dune", "narrators": ["Simon Vance"], "year": 2007}
                    ],
                    "related": {
                      "also_by_author": [{"content_id": "book:messiah", "title": "Dune Messiah"}],
                      "similar": [{"content_id": "book:foundation", "title": "Foundation"}]
                    }
                  }
                }
                """)
            case "/api/v2/watch/book:dune":
                return .json("""
                {
                  "content_id": "book:dune",
                  "title": "Dune",
                  "user_data": {"position_seconds": 1450, "played": false},
                  "versions": [],
                  "playback_variants": [{
                    "variant_id": "v1",
                    "part_count": 2,
                    "parts": [
                      {
                        "part_index": 1,
                        "default_file_id": "file:1",
                        "versions": [{
                          "file_id": "file:1",
                          "file_name": "Dune_Part1.m4b",
                          "container": "m4b",
                          "codec_audio": "aac",
                          "bitrate": 128000,
                          "file_size": 50000000,
                          "duration_seconds": 3600,
                          "chapters": [
                            {"index": 0, "title": "Book One: Dune", "start_seconds": 0, "end_seconds": 1800, "source": "embedded"},
                            {"index": 1, "title": "Chapter 2", "start_seconds": 1800, "end_seconds": 3600, "source": "embedded"}
                          ]
                        }]
                      },
                      {
                        "part_index": 2,
                        "default_file_id": "file:2",
                        "versions": [{
                          "file_id": "file:2",
                          "file_name": "Dune_Part2.m4b",
                          "container": "m4b",
                          "codec_audio": "aac",
                          "bitrate": 128000,
                          "file_size": 50000000,
                          "duration_seconds": 2400,
                          "chapters": [
                            {"index": 0, "title": "Book Two: Muad'Dib", "start_seconds": 0, "end_seconds": 2400, "source": "embedded"}
                          ]
                        }]
                      }
                    ]
                  }]
                }
                """)
            default:
                throw URLError(.badURL)
            }
        }

        let detail = try await client.audiobookDetail(itemID: "book:dune")
        XCTAssertEqual(detail.title, "Dune")
        XCTAssertEqual(detail.authorLine, "Frank Herbert")
        XCTAssertEqual(detail.narratorLine, "Scott Brick")
        XCTAssertEqual(detail.publisher, "Macmillan Audio")
        XCTAssertEqual(detail.series?.name, "Dune Chronicles")
        XCTAssertEqual(detail.series?.entries.count, 2)
        XCTAssertEqual(detail.otherNarrations.first?.narrators, ["Simon Vance"])
        XCTAssertTrue(detail.isFavorite)
        XCTAssertTrue(detail.inWatchlist)
        XCTAssertTrue(detail.isMultiPart)
        XCTAssertEqual(detail.totalDurationSeconds, 6000)
        XCTAssertEqual(detail.resumePositionSeconds, 1450)
        XCTAssertEqual(detail.chapters.map(\.title), ["Book One: Dune", "Chapter 2", "Book Two: Muad'Dib"])
        XCTAssertEqual(detail.chapters[2].startSeconds, 3600)
    }

    func testSiloAudiobookLibraryViewsGroupsAndProgressSync() async throws {
        let network = stubSession()
        defer { network.invalidateAndCancel() }
        let client = try SiloClient(
            address: "https://silo-audiobook.test",
            credential: .init(accessToken: "fixture-token"),
            profileID: "profile:1",
            deviceID: "fixture-device",
            session: network
        )

        SiloAudiobookStubProtocol.install { request in
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch path {
            case "/api/v2/user/libraries":
                return .json(#"{"items":[{"id":"lib-1","name":"Movies","type":"movies"},{"id":"lib-audio","name":"Audiobooks","type":"audiobooks"}]}"#)
            case "/api/v2/catalog":
                XCTAssertEqual(query.first(where: { $0.name == "type" })?.value, "audiobook")
                return .json(#"{"items":[{"content_id":"book:1","type":"audiobook","title":"Project Hail Mary","duration_seconds":58000}]}"#)
            case "/api/v2/catalog/audiobook-groups":
                XCTAssertEqual(query.first(where: { $0.name == "library_id" })?.value, "lib-audio")
                XCTAssertEqual(query.first(where: { $0.name == "group_by" })?.value, "author")
                return .json(#"{"items":[{"name":"Andy Weir","item_count":3,"total_duration_seconds":140000,"in_progress_count":1,"finished_count":1,"poster_urls":["/api/v2/art/phm.jpg"]}]}"#)
            case "/api/v2/sync/progress":
                let body = try SiloAudiobookStubProtocol.body(request)
                let items = try XCTUnwrap(body["items"] as? [[String: Any]])
                XCTAssertEqual(items.count, 1)
                XCTAssertEqual(items[0]["media_item_id"] as? String, "book:1")
                XCTAssertEqual(items[0]["position_ms"] as? Int, 1_234_500)
                XCTAssertEqual(items[0]["duration_ms"] as? Int, 58_000_000)
                XCTAssertEqual(items[0]["force_overwrite"] as? Bool, true)
                return .json(#"{"items":[],"summary":{"total":1,"succeeded":1,"failed":0}}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let libraries = try await client.views(userID: "u")
        let audioLibrary = try XCTUnwrap(libraries.first(where: \.isAudiobookLibrary))
        XCTAssertEqual(audioLibrary.name, "Audiobooks")
        XCTAssertEqual(SiloClient.libraryID(audioLibrary), "lib-audio")

        let page = try await client.serverLibraryTitles(userID: "u", library: audioLibrary, browse: ServerLibraryBrowse(), cursor: nil)
        XCTAssertEqual(page.items.first?.type, "Audiobook")
        XCTAssertTrue(page.items.first?.isAudiobook == true)
        XCTAssertEqual(page.items.first?.primaryImageAspectRatio, 1.0)

        let groups = try await client.audiobookGroups(libraryID: "lib-audio", groupBy: .author)
        XCTAssertEqual(groups.first?.name, "Andy Weir")
        XCTAssertEqual(groups.first?.itemCount, 3)

        try await client.syncAudiobookProgress(contentID: "book:1", positionSeconds: 1234.5, durationSeconds: 58000)
    }

    func testAudiobookLibraryHomeHydratesMultipleInProgressBooksAndPeopleSearch() async throws {
        let network = stubSession()
        defer { network.invalidateAndCancel() }
        let client = try SiloClient(
            address: "https://silo-audiobook.test",
            credential: .init(accessToken: "fixture-token"),
            profileID: "profile:1",
            deviceID: "fixture-device",
            session: network
        )

        SiloAudiobookStubProtocol.install { request in
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v2/library/lib-audio/sections":
                // Simulate Silo's single-item featured Continue Listening hero.
                return .json("""
                {"sections":[
                  {"id":"sec-cl","title":"Continue Listening","items":[
                    {"content_id":"book:2","type":"audiobook","title":"Book Two","duration_seconds":3600,"position_seconds":600}
                  ],"total_count":1}
                ]}
                """)
            case "/api/v2/progress":
                return .json("""
                {"items":[
                  {"media_item_id":"book:2","position_seconds":600,"duration_seconds":3600,"completed":false,"updated_at":"2026-11-25T21:05:00.000Z"},
                  {"media_item_id":"book:1","position_seconds":1200,"duration_seconds":7200,"completed":false,"updated_at":"2026-11-25T21:00:00.000Z"}
                ]}
                """)
            case "/api/v2/catalog/items/book:1":
                return .json(#"{"content_id":"book:1","type":"audiobook","title":"Book One","duration_seconds":7200}"#)
            case "/api/v2/catalog/people":
                return .json(#"{"items":[{"id":"p:1","name":"Frank Herbert","photo_url":"/api/v2/art/fh.jpg"}]}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let audioLib = MediaItem(
            id: "silo-audiobook-library:lib-audio",
            name: "Audiobooks",
            type: "CollectionFolder",
            overview: nil,
            productionYear: nil,
            primaryImageAspectRatio: 1.0,
            childCount: nil
        )
        let home = try await client.serverLibraryHome(userID: "u", library: audioLib)
        let cl = try XCTUnwrap(home.rows.first(where: { $0.title == "Continue Listening" }))
        XCTAssertEqual(cl.items.map(\.id), ["book:2", "book:1"])
        XCTAssertEqual(cl.items[1].userData?.playedPercentage ?? 0, 100 * 1200 / 7200.0, accuracy: 0.01)

        let people = await client.searchPeople(query: "Frank")
        XCTAssertEqual(people.map(\.name), ["Frank Herbert"])
        XCTAssertEqual(people.first?.photoURL?.path, "/api/v2/art/fh.jpg")
    }

    func testLocalAudiobookProgressStoreTracksMultipleBooksBelowServerFloor() throws {
        let suite = "SiloLocalAudiobookProgress.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SiloLocalAudiobookProgressStore(defaults: defaults)
        let profileID = UUID()
        let t1 = Date(timeIntervalSinceNow: -120)
        let t2 = Date(timeIntervalSinceNow: -30)

        // Two long audiobooks listened for < 5% (below Silo's server min_resume_threshold).
        store.save(profileID: profileID, contentID: "book:old", title: "Old Book", posterURL: nil,
                   positionSeconds: 180, durationSeconds: 50_000, completed: false, now: t1)
        store.save(profileID: profileID, contentID: "book:new", title: "Blood Reunion", posterURL: "https://example.test/br.jpg",
                   positionSeconds: 45, durationSeconds: 52_620, completed: false, now: t2)

        XCTAssertEqual(store.resolvedResumePosition(profileID: profileID, contentID: "book:new", serverPosition: 0, serverCompleted: false), 45)
        XCTAssertEqual(store.inProgressItems(for: profileID).map(\.id), ["book:new", "book:old"])

        // Merging into a server Continue Listening row that only has 1 old book preserves all active books.
        let serverOld = MediaItem(id: "book:server", name: "Server Book", type: "Audiobook", overview: nil,
                                  productionYear: 2024, primaryImageAspectRatio: 1.0, childCount: nil,
                                  userData: MediaUserData(played: false, isFavorite: nil, playedPercentage: 22),
                                  serverID: profileID)
        let rows = [ServerLibraryRow(id: "cl", title: "Continue Listening", items: [serverOld], total: 1)]
        let merged = store.mergeContinueListening(into: rows, profileID: profileID)
        XCTAssertEqual(merged.first?.items.map(\.id), ["book:new", "book:old", "book:server"])

        // Marking a book finished removes it from local Continue Listening.
        store.markCompleted(profileID: profileID, contentID: "book:old", completed: true)
        XCTAssertEqual(store.inProgressItems(for: profileID).map(\.id), ["book:new"])
    }

    @MainActor
    func testSiloAudiobookPlaybackSessionDeclaresAudioContainersAndClientPersistence() async throws {
        let network = stubSession()
        defer { network.invalidateAndCancel() }
        let client = try SiloClient(
            address: "https://silo-audiobook.test",
            credential: .init(accessToken: "fixture-token"),
            profileID: "profile:1",
            deviceID: "fixture-device",
            session: network
        )

        SiloAudiobookStubProtocol.install { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/capabilities") {
                return .json(#"{"protocol_versions":[3],"features":["playback_plan_v3","seek_reanchor_v1"],"deliveries":["original_http","server_remux_hls"],"installation_id":"inst:1","state":"available","allowed":true}"#)
            }
            if path.hasSuffix("/start") {
                let body = try SiloAudiobookStubProtocol.body(request)
                XCTAssertEqual(body["progress_persistence"] as? String, "client")
                XCTAssertEqual(body["file_id"] as? String, "file:m4b-1")
                let caps = try XCTUnwrap(body["client_capabilities"] as? [String: Any])
                let containers = try XCTUnwrap(caps["containers"] as? [String])
                XCTAssertTrue(containers.contains("m4b"))
                XCTAssertTrue(containers.contains("mp3"))
                XCTAssertTrue(containers.contains("flac"))
                // OGG intentionally omitted from original_http so Silo adapts it for AVPlayer.
                XCTAssertFalse(containers.contains("ogg"))
                return .json("""
                {
                  "protocol_version": 3,
                  "outcome": "playable",
                  "session_id": "sess:audio-1",
                  "playback_plan": {
                    "plan_id": "plan:1",
                    "plan_attempt_key": "v3:orig",
                    "delivery": "original_http",
                    "stream": {"url": "/api/v2/stream/sess:audio-1?st=sig", "headers": {}, "header_refresh": "none"},
                    "timeline": {"source_start_seconds": 120, "player_start_seconds": 120, "timeline_offset_seconds": 0, "can_seek_anywhere": true},
                    "selected_tracks": {},
                    "source": {"duration_seconds": 3600}
                  }
                }
                """, status: 201)
            }
            return .json(#"{"outcome":"stopped"}"#)
        }

        let session = SiloPlaybackSession()
        let asset = try await session.open(
            client: client,
            fileID: "file:m4b-1",
            position: 120,
            mode: .audiobook,
            progressPersistence: "client",
            bestEffortProgress: true
        )
        XCTAssertEqual(asset.lease.sessionID, "sess:audio-1")
        XCTAssertFalse(asset.requiresServerSeek)
        await session.stop()
    }
}

private final class SiloAudiobookStubProtocol: URLProtocol {
    struct Reply {
        let status: Int
        let json: String
        static func json(_ value: String, status: Int = 200) -> Self { .init(status: status, json: value) }
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> Reply)?

    static func install(_ value: @escaping (URLRequest) throws -> Reply) {
        lock.lock(); defer { lock.unlock() }; handler = value
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }; handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "silo-audiobook.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            Self.lock.lock(); let current = Self.handler; Self.lock.unlock()
            guard let reply = try current?(request) else { throw URLError(.badURL) }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: reply.status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func body(_ request: URLRequest) throws -> [String: Any] {
        if let data = request.httpBody {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
