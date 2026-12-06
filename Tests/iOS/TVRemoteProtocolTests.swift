import CoreGraphics
import XCTest
#if os(tvOS)
@testable import Lineup
#else
@testable import LineupiOS
#endif

final class TVRemoteProtocolTests: XCTestCase {
    func testStateRoundTripsThroughWireFraming() throws {
        let state = TVRemoteState(
            tvName: "Living Room Apple TV",
            activeTab: 1,
            isPlayerOpen: true,
            isPlaying: true,
            isLive: false,
            isMuted: true,
            title: "Severance",
            subtitle: "S02 · E04",
            elapsed: 1245.5,
            duration: 3120.0,
            engine: "aether",
            engineTitle: "Aether",
            availableEngines: [
                TVRemoteEngineOption(id: "aether", title: "Aether"),
                TVRemoteEngineOption(id: "vlc", title: "VLC"),
                TVRemoteEngineOption(id: "mpv", title: "MPV")
            ],
            statsAvailable: true,
            statsShown: true,
            lastChannelName: "ESPN",
            searchQuery: "lakers"
        )

        let payload = try JSONEncoder().encode(state)
        let frame = try TVRemoteWire.encodeFrame(payload)
        let decodedLength = try TVRemoteWire.decodeFrameLength(frame.prefix(4))
        XCTAssertEqual(decodedLength, payload.count)
        let decoded = try JSONDecoder().decode(TVRemoteState.self, from: frame.dropFirst(4))
        XCTAssertEqual(decoded, state)
    }

    func testEveryCommandRoundTripsThroughJSON() throws {
        let commands: [TVRemoteCommand] = [
            .playPause,
            .seekBy(-15),
            .seekBy(15),
            .goLive,
            .toggleMute,
            .toggleStats,
            .switchEngine("aether"),
            .lastChannel,
            .closePlayer,
            .selectTab(4),
            .setSearchQuery("knicks"),
            .tuneFavorite(streamID: 777, name: "TNT", url: "https://tv.example.com/live/u/p/777.m3u8"),
            .handoff(
                title: "Lakers at Celtics",
                subtitle: "ESPN",
                url: "https://tv.example.com/live/u/p/101.m3u8",
                isLive: true,
                position: 0
            ),
            .handoff(
                title: "Dune: Part Two",
                subtitle: "2024",
                url: "https://jellyfin.example.com/videos/abc123/stream?static=true&MediaSourceId=src1&PlaySessionId=ps1&api_key=tok",
                isLive: false,
                position: 1420.5,
                media: TVRemoteHandoffMedia(
                    serverURL: "https://jellyfin.example.com",
                    serverBrand: "jellyfin",
                    itemID: "abc123",
                    mediaSourceID: "src1",
                    siloFileID: nil,
                    expectedDuration: 9960
                )
            ),
            .navigate(.up),
            .navigate(.down),
            .navigate(.left),
            .navigate(.right),
            .navigate(.select),
            .navigate(.holdSelect),
            .navigate(.back)
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for command in commands {
            let data = try encoder.encode(command)
            let decoded = try decoder.decode(TVRemoteCommand.self, from: data)
            XCTAssertEqual(decoded, command)
        }
    }

    func testAllowedStreamURLAcceptsOnlyHTTPAndHTTPS() {
        XCTAssertNotNil(TVRemoteProtocol.allowedStreamURL(from: "http://192.168.1.50:8096/stream.m3u8"))
        XCTAssertNotNil(TVRemoteProtocol.allowedStreamURL(from: "https://cdn.example.com/live/123.ts"))
        XCTAssertNil(TVRemoteProtocol.allowedStreamURL(from: "file:///etc/passwd"))
        XCTAssertNil(TVRemoteProtocol.allowedStreamURL(from: "javascript:alert(1)"))
        XCTAssertNil(TVRemoteProtocol.allowedStreamURL(from: "lineup://setup"))
        XCTAssertNil(TVRemoteProtocol.allowedStreamURL(from: "   "))
    }

    func testWireFramingRejectsOversizedFrames() {
        let oversized = Data(repeating: 0x41, count: TVRemoteProtocol.maxFrameBytes + 1)
        XCTAssertThrowsError(try TVRemoteWire.encodeFrame(oversized)) { error in
            XCTAssertEqual(error as? TVRemoteWireError, .frameTooLarge)
        }

        var zeroHeader = UInt32(0).bigEndian
        let zeroData = Data(bytes: &zeroHeader, count: 4)
        XCTAssertThrowsError(try TVRemoteWire.decodeFrameLength(zeroData)) { error in
            XCTAssertEqual(error as? TVRemoteWireError, .frameTooLarge)
        }
    }

    func testDirectionalFocusGeometryPicksAlignedNeighbors() {
        // 2x3 grid of cards
        let row1Col1 = TVRemoteFocusBox(id: 1, rect: CGRect(x: 100, y: 100, width: 200, height: 120))
        let row1Col2 = TVRemoteFocusBox(id: 2, rect: CGRect(x: 340, y: 100, width: 200, height: 120))
        let row1Col3 = TVRemoteFocusBox(id: 3, rect: CGRect(x: 580, y: 100, width: 200, height: 120))
        let row2Col1 = TVRemoteFocusBox(id: 4, rect: CGRect(x: 100, y: 260, width: 200, height: 120))
        let row2Col2 = TVRemoteFocusBox(id: 5, rect: CGRect(x: 340, y: 260, width: 200, height: 120))
        let row2Col3 = TVRemoteFocusBox(id: 6, rect: CGRect(x: 580, y: 260, width: 200, height: 120))
        let all = [row1Col1, row1Col2, row1Col3, row2Col1, row2Col2, row2Col3]

        // Moving down from row 1 col 2 lands on row 2 col 2
        XCTAssertEqual(
            TVRemoteFocusGeometry.bestCandidate(
                from: row1Col2.rect,
                direction: .down,
                in: all.filter { $0.id != 2 }
            ),
            5
        )
        // Moving right from row 1 col 1 lands on row 1 col 2
        XCTAssertEqual(
            TVRemoteFocusGeometry.bestCandidate(
                from: row1Col1.rect,
                direction: .right,
                in: all.filter { $0.id != 1 }
            ),
            2
        )
        // Moving left from row 2 col 3 lands on row 2 col 2
        XCTAssertEqual(
            TVRemoteFocusGeometry.bestCandidate(
                from: row2Col3.rect,
                direction: .left,
                in: all.filter { $0.id != 6 }
            ),
            5
        )
        // Moving up from top row finds nothing
        XCTAssertNil(
            TVRemoteFocusGeometry.bestCandidate(
                from: row1Col2.rect,
                direction: .up,
                in: all.filter { $0.id != 2 }
            )
        )
        // Nil current picks top-left item
        XCTAssertEqual(TVRemoteFocusGeometry.bestCandidate(from: nil, direction: .down, in: all), 1)
    }

    func testLiftedTabBarMovesDownToContentInsteadOfNeighborTab() {
        // Focused tab is lifted upward by 5pt relative to sibling tabs on the same strip
        let focusedTab = TVRemoteFocusBox(id: 1, rect: CGRect(x: 420, y: 17, width: 160, height: 54))
        let siblingRight = TVRemoteFocusBox(id: 2, rect: CGRect(x: 600, y: 22, width: 160, height: 54))
        let siblingLeft = TVRemoteFocusBox(id: 3, rect: CGRect(x: 240, y: 22, width: 160, height: 54))
        let contentCard = TVRemoteFocusBox(id: 10, rect: CGRect(x: 400, y: 180, width: 220, height: 140))

        // Pressing Down from lifted tab MUST go to content below, never jump to sibling tab
        XCTAssertEqual(
            TVRemoteFocusGeometry.bestCandidate(
                from: focusedTab.rect,
                direction: .down,
                in: [siblingLeft, siblingRight, contentCard]
            ),
            10
        )

        // Pressing Right from lifted tab still moves to siblingRight
        XCTAssertEqual(
            TVRemoteFocusGeometry.bestCandidate(
                from: focusedTab.rect,
                direction: .right,
                in: [siblingLeft, siblingRight, contentCard]
            ),
            2
        )
    }
}
