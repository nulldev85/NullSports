import Foundation
import XCTest
@testable import LineupiOS

final class ArtworkWarmingTests: XCTestCase {
    private func art(_ name: String, pixels: Int = 300) -> ArtRequest {
        ArtRequest(url: URL(string: "https://art.example/\(name).jpg")!, pixels: pixels)
    }

    /// Records what was made, in order, and holds pictures back on request.
    private actor Maker {
        private(set) var made: [(name: String, effort: ArtWarmQueue.Effort)] = []
        private(set) var running = 0
        private(set) var most = 0
        private let cost: Int
        private var held = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(cost: Int = 0, held: Bool = false) { self.cost = cost; self.held = held }

        func make(_ request: ArtRequest, _ effort: ArtWarmQueue.Effort) async -> Int {
            running += 1
            most = max(most, running)
            if held { await withCheckedContinuation { waiting.append($0) } }
            await Task.yield()
            running -= 1
            made.append((request.url.deletingPathExtension().lastPathComponent, effort))
            return effort == .decoded ? cost : 0
        }
        func release() {
            held = false
            waiting.forEach { $0.resume() }
            waiting = []
        }
        var names: [String] { made.map(\.name) }
        func names(_ effort: ArtWarmQueue.Effort) -> Set<String> { Set(made.filter { $0.effort == effort }.map(\.name)) }
    }

    private func settled(_ queue: ArtWarmQueue) async throws {
        for _ in 0..<400 {
            if await queue.isIdle { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("the queue never finished")
    }

    func testOnlyAFewAreMadeAtATime() async throws {
        let maker = Maker(held: true)
        let queue = ArtWarmQueue(quietLimit: 2, budget: 1_000) { await maker.make($0, $1) }
        await queue.want((0..<12).map { art("library\($0)") }, for: .library)
        try await Task.sleep(for: .milliseconds(40))
        let atOnce = await maker.running
        XCTAssertEqual(atOnce, 2)
        await maker.release()
        try await settled(queue)
        let count = await maker.names.count, most = await maker.most
        XCTAssertEqual(count, 12)
        XCTAssertLessThanOrEqual(most, 2)
    }

    /// One at a time here: two at once may begin or finish either way round.
    func testTheTabsAreMadeInOrderWhicheverAskedFirst() async throws {
        let maker = Maker(held: true)
        let queue = ArtWarmQueue(quietLimit: 1, budget: 1_000) { await maker.make($0, $1) }
        await queue.want([art("search0"), art("search1")], for: .search)
        await queue.want([art("library0"), art("library1")], for: .library)
        await maker.release()
        try await settled(queue)
        let names = await maker.names
        XCTAssertEqual(names, ["search0", "library0", "library1", "search1"])
    }

    func testWhatIsBesideTheScreenDoesNotWaitForTheTabs() async throws {
        let maker = Maker(held: true)
        let queue = ArtWarmQueue(limit: 4, quietLimit: 2, budget: 1_000) { await maker.make($0, $1) }
        await queue.want((0..<10).map { art("library\($0)") }, for: .library)
        await queue.wantNext(art("next"))
        try await Task.sleep(for: .milliseconds(40))
        let running = await maker.running
        XCTAssertEqual(running, 3)
        await maker.release()
        try await settled(queue)
        let count = await maker.names.count
        XCTAssertEqual(count, 11)
    }

    /// Once the share of memory is full the rest still come to the device, so
    /// a tab opens from the disk rather than the network.
    func testPicturesPastTheBudgetAreKeptButNotDecoded() async throws {
        let maker = Maker(cost: 100)
        let queue = ArtWarmQueue(quietLimit: 1, budget: 1_000) { await maker.make($0, $1) }
        await queue.want((0..<10).map { art("recent\($0)") }, for: .recents)
        await queue.want((0..<20).map { art("library\($0)") }, for: .library)
        try await settled(queue)
        let decoded = await maker.names(.decoded), kept = await maker.names(.kept)
        XCTAssertEqual(decoded.filter { $0.hasPrefix("recent") }.count, 4, "what was drawn last time has a share, not all of it")
        XCTAssertEqual(decoded.filter { $0.hasPrefix("library") }.count, 6)
        XCTAssertEqual(decoded.count + kept.count, 30)
        // The first ones a row shows are the ones made.
        XCTAssertTrue(decoded.contains("library0") && decoded.contains("library5"))
    }

    func testAskingAgainMakesOnlyWhatIsNew() async throws {
        let maker = Maker(cost: 1)
        let queue = ArtWarmQueue(budget: 1_000) { await maker.make($0, $1) }
        await queue.want([art("a"), art("b")], for: .library)
        try await settled(queue)
        await queue.want([art("a"), art("c")], for: .library)
        try await settled(queue)
        let names = await maker.names
        XCTAssertEqual(names.sorted(), ["a", "b", "c"])
    }

    func testARowThatChangedIsNotFetchedFor() async throws {
        let maker = Maker(held: true)
        let queue = ArtWarmQueue(quietLimit: 1, budget: 1_000) { await maker.make($0, $1) }
        await queue.want([art("first"), art("gone")], for: .library)
        await queue.want([art("first"), art("new")], for: .library)
        await maker.release()
        try await settled(queue)
        let names = await maker.names
        XCTAssertEqual(names, ["first", "new"])
    }

    func testComingBackMakesEverythingAgainInOrder() async throws {
        let maker = Maker(cost: 1)
        let queue = ArtWarmQueue(quietLimit: 1, budget: 1_000) { await maker.make($0, $1) }
        await queue.want([art("b"), art("a")], for: .library)
        try await settled(queue)
        await queue.setResting(true)
        await queue.renew()
        try await Task.sleep(for: .milliseconds(30))
        let away = await maker.names
        XCTAssertEqual(away, ["b", "a"], "nothing is made while the app is away")
        await queue.setResting(false)
        try await settled(queue)
        let names = await maker.names
        XCTAssertEqual(names, ["b", "a", "b", "a"])
    }

    func testAMemoryWarningStopsTheTabsAndNotTheScreen() async throws {
        let maker = Maker(cost: 1)
        let queue = ArtWarmQueue(budget: 1_000) { await maker.make($0, $1) }
        await queue.standDown(for: .milliseconds(150))
        await queue.want([art("library")], for: .library)
        await queue.wantNext(art("next"))
        try await Task.sleep(for: .milliseconds(50))
        let during = await maker.names
        XCTAssertEqual(during, ["next"])
        try await settled(queue)
        let after = await maker.names
        XCTAssertEqual(after, ["next", "library"])
    }

    /// One server that never answers must not hold every other tab up.
    func testABusyScreenIsWaitedForButNotForEver() async throws {
        let maker = Maker()
        let queue = ArtWarmQueue(budget: 1_000, patience: .milliseconds(150), isScreenBusy: { true }) { await maker.make($0, $1) }
        await queue.want([art("library")], for: .library)
        try await Task.sleep(for: .milliseconds(40))
        let early = await maker.names
        XCTAssertEqual(early, [])
        try await settled(queue)
        let late = await maker.names
        XCTAssertEqual(late, ["library"])
    }

    func testMemoryFollowsTheDevice() {
        let gigabyte: UInt64 = 1_073_741_824, megabyte = 1024 * 1024
        XCTAssertEqual(ArtMemoryBudget.bytes(physicalMemory: 2 * gigabyte, television: true), 200 * megabyte)
        XCTAssertEqual(ArtMemoryBudget.bytes(physicalMemory: 3 * gigabyte, television: true), 320 * megabyte)
        XCTAssertEqual(ArtMemoryBudget.bytes(physicalMemory: 3 * gigabyte, television: false), 144 * megabyte)
        XCTAssertEqual(ArtMemoryBudget.bytes(physicalMemory: 4 * gigabyte - 300_000_000, television: false), 192 * megabyte)
        XCTAssertEqual(ArtMemoryBudget.bytes(physicalMemory: 6 * gigabyte - 300_000_000, television: false), 288 * megabyte)
        XCTAssertLessThan(ArtMemoryBudget.warming(200 * megabyte), 120 * megabyte)
    }

    func testRecentPicturesKeepTheNewestAndForgetTheOldest() {
        var recents = ArtRecents()
        for index in 0..<(ArtRecents.limit + 10) { XCTAssertTrue(recents.note(art("\(index)"))) }
        XCTAssertEqual(recents.requests.count, ArtRecents.limit)
        XCTAssertEqual(recents.requests.first, art("\(ArtRecents.limit + 9)"))
        XCTAssertFalse(recents.requests.contains(art("9")))
        // Drawn again: to the front, with nothing new to save.
        XCTAssertFalse(recents.note(art("10")))
        XCTAssertEqual(recents.requests.first, art("10"))
        XCTAssertFalse(recents.note(art("backdrop", pixels: 3840)), "a full-screen picture is not a card")
        XCTAssertFalse(recents.note(ArtRequest(url: URL(string: "data:image/png;base64,AAAA")!, pixels: 100)))
    }

    func testAnAddressThatCarriesASignInIsNeverWrittenDown() {
        let plain = ArtRequest(url: URL(string: "https://a.espncdn.com/i/teamlogos/nfl/500/dal.png?w=100&h=100")!, pixels: 138)
        let signedIn = [
            "http://server.local:8096/Items/1/Images/Primary?maxWidth=630&api_key=abc",
            "https://cdn.example/poster.jpg?sig=abc", "https://cdn.example/poster.jpg?X-Amz-Credential=abc",
            "https://cdn.example/poster.jpg?token=abc", "http://name:word@panel.example/logo.png",
            "http://panel.example/logo.php?username=me&password=it"
        ].map { ArtRequest(url: URL(string: $0)!, pixels: 300) }
        let recents = ArtRecents([plain] + signedIn)
        XCTAssertEqual(recents.requests.count, 7, "held in memory, to come back to")
        XCTAssertEqual(recents.storable, [plain])
    }

    func testAPictureAServerForbidsKeepingIsKept() throws {
        XCTAssertNil(ArtStorage.keepableHeaders(["Cache-Control": "max-age=3600", "Content-Type": "image/png"]))
        XCTAssertNil(ArtStorage.keepableHeaders(["Content-Type": "image/png"]))
        for refusal in [["Cache-Control": "no-store, no-cache, must-revalidate"], ["pragma": "no-cache"], ["Vary": "*"]] {
            let headers = try XCTUnwrap(ArtStorage.keepableHeaders(
                refusal.merging(["Content-Type": "image/png", "Content-Length": "9", "Set-Cookie": "a=b"]) { first, _ in first }))
            XCTAssertEqual(headers["Cache-Control"], "max-age=604800")
            XCTAssertEqual(headers["Content-Type"], "image/png")
            XCTAssertEqual(headers.count, 2, "\(headers)")
        }
    }

    // MARK: - Long lists in the settings

    func testALongHistoryIsPackedAndReadBack() throws {
        let plain = Data((0..<4_000).map { "{\"id\":\"episode-\($0)\",\"type\":\"Episode\"}" }.joined(separator: ",").utf8)
        XCTAssertEqual(PackedPreference.pack(plain, packs: false), plain)
        let packed = PackedPreference.pack(plain, packs: true)
        #if canImport(Compression)
        XCTAssertLessThan(packed.count, plain.count / 3)
        #endif
        XCTAssertEqual(PackedPreference.unpack(packed), plain)
    }

    func testAShortOrOlderListIsReadAsItWasWritten() {
        let short = Data("[{\"id\":1}]".utf8)
        XCTAssertEqual(PackedPreference.pack(short, packs: true), short)
        XCTAssertEqual(PackedPreference.unpack(short), short)
        XCTAssertEqual(PackedPreference.unpack(Data()), Data())
    }
}
