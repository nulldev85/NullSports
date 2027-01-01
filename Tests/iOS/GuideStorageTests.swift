import XCTest
@testable import LineupiOS

/// What is kept between launches, and the readings that were made faster:
/// each must say exactly what the slower way said.
final class GuideStorageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_789_732_800)

    private func guide() -> [String: [CurrentProgram]] {
        func program(_ channel: String, _ title: String, _ detail: String, _ offset: Double, isNew: Bool?) -> CurrentProgram {
            CurrentProgram(channelID: channel, title: title, detail: detail, start: now.addingTimeInterval(offset),
                           end: now.addingTimeInterval(offset + 1800.5), isNew: isNew)
        }
        return ["espn.us": [program("espn.us", "Falcons at Saints", "Live from New Orleans", 0, isNew: true),
                            program("ESPN.us", "Café 🏀", "", 1800.25, isNew: false)],
                "": [program("", "", "Line one\nLine two", -3600, isNew: nil)],
                "empty.us": []]
    }

    func testTheGuideComesBackAsItWasSaved() throws {
        let data = GuideArchive.encode(guide())
        XCTAssertEqual(GuideArchive.decode(data), guide())
        XCTAssertEqual(GuideArchive.decode(GuideArchive.encode([:])), [:])
        // Read from the middle of something larger, as a mapped file may be.
        XCTAssertEqual(GuideArchive.decode((Data([1, 2, 3]) + data).dropFirst(3)), guide())
    }

    func testADamagedGuideIsRefusedRatherThanPartlyRead() {
        let data = GuideArchive.encode(guide())
        for length in 0..<data.count { XCTAssertNil(GuideArchive.decode(data.prefix(length)), "\(length) bytes") }
        XCTAssertNil(GuideArchive.decode(data + [0]))
        XCTAssertNil(GuideArchive.decode(Data("{\"programsByChannel\":{}}".utf8)))
        // Any one byte changed: refused or read, and never a crash.
        for index in data.indices {
            var damaged = data
            damaged[index] = 0xFF
            _ = GuideArchive.decode(damaged)
        }
    }

    private func read(_ listings: String) throws -> [String: [CurrentProgram]] {
        try XMLTVParser.programs(fromGuide: Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><tv>\(listings)</tv>".utf8), now: now)
    }

    /// A comment inside a listing sends it to the XML parser; without one it
    /// is read straight from its bytes.
    func testAListingReadsTheSameEitherWay() throws {
        let times = "start=\"20260918120000 +0000\" stop=\"20260918130000 +0000\""
        let bodies = [
            "<title>News</title><desc>Today</desc>",
            "<title lang=\"en\">Law &amp; Order</title><desc>&lt;b&gt; &quot;x&quot; &apos;y&apos;</desc>",
            "<title>Caf&#233; &#xE9; &#x1F3C0;</title>",
            "<title>\u{00A0}Padded \u{3000}</title><desc>\r\nTwo\r\nlines\r\n</desc>",
            "<title>The View \u{1D3A}\u{1D49}\u{02B7}</title>",
            "<title>First</title><title>Second</title><new/>",
            "<title/><desc></desc>",
            "<titles>no</titles><credits><actor role=\"a&amp;b\">J</actor></credits><title>Yes</title >",
            "<icon src='http://x/?a=1&amp;b=2'/><title>Icon</title><new></new>",
            "<title>A &nbsp; B</title>",
            "<title><b>Bold</b> move</title>",
            "<title><![CDATA[Tom & Jerry <3]]></title>"
        ]
        for body in bodies {
            for channel in ["\"a.us\"", "'A&amp;E.us'", "\"x&#233;\""] {
                let direct = try read("<programme \(times) channel=\(channel)>\(body)</programme>")
                let parsed = try read("<programme \(times) channel=\(channel)>\(body)<!-- c --></programme>")
                XCTAssertEqual(direct, parsed, body)
                XCTAssertEqual(direct.count, 1, body)
            }
        }
    }

    func testOneBrokenListingDoesNotTakeTheOthersWithIt() throws {
        let times = "start=\"20260918120000 +0000\" stop=\"20260918130000 +0000\""
        let found = try read("<programme \(times) channel=\"a\"><title>Before</title></programme>"
            + "<programme \(times) channel=\"b\"><title>Broken < here</desc></programme>"
            + "<programme \(times) channel=\"c\"><title>After</title></programme>")
        XCTAssertEqual(found["a"]?.first?.title, "Before")
        XCTAssertEqual(found["c"]?.first?.title, "After")
    }

    func testSharedWorkKeepsItsOrderAndStopsWhenCancelled() async throws {
        let numbers = Array(0..<5_000)
        let doubled = try await ConcurrentWork.map(numbers) { $0 * 2 }
        XCTAssertEqual(doubled, numbers.map { $0 * 2 })
        let none = try await ConcurrentWork.map([Int]()) { $0 }
        XCTAssertEqual(none, [])
        let stopped = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await ConcurrentWork.map(numbers) { $0 }
        }
        stopped.cancel()
        do {
            _ = try await stopped.value
            XCTFail("Cancelled work must not answer")
        } catch is CancellationError { }
    }

    func testTheSportsIndexIsKeptAsPlacesInTheChannelList() throws {
        let streams = try JSONDecoder().decode([XtreamStream].self, from: Data("""
            [{"stream_id":5,"name":"ESPN"},{"stream_id":9,"name":"NFL 1"},{"stream_id":2,"name":"Movies"}]
            """.utf8))
        let index = SportsIndex(professional: [streams[1], streams[0]], leagues: [.nfl: [streams[1]], .nba: []])
        let data = try JSONEncoder().encode(ChannelCache(categories: [], streams: streams, sportsIndex: index))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"sportsIndex\""))
        let restored = try JSONDecoder().decode(ChannelCache.self, from: data)
        XCTAssertEqual(restored.streams, streams)
        XCTAssertEqual(restored.sportsIndex?.professional, index.professional)
        XCTAssertEqual(restored.sportsIndex?.leagues, index.leagues)

        // As earlier versions wrote it, with every channel spelled out.
        struct Older: Encodable { let categories: [XtreamCategory]; let streams: [XtreamStream]; let sportsIndex: SportsIndex }
        let older = try JSONDecoder().decode(ChannelCache.self, from: JSONEncoder().encode(
            Older(categories: [], streams: streams, sportsIndex: index)))
        XCTAssertEqual(older.sportsIndex?.leagues, index.leagues)

        // A place outside the list: no index, and the channels still restored.
        let wrong = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "[1,0]", with: "[1,7]").utf8)
        let damaged = try JSONDecoder().decode(ChannelCache.self, from: wrong)
        XCTAssertNil(damaged.sportsIndex)
        XCTAssertEqual(damaged.streams, streams)
    }
}
