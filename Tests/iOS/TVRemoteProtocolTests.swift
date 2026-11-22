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
            )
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
}
