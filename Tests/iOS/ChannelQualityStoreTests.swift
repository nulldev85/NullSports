import XCTest
import LineupAetherPlayback
#if os(tvOS)
@testable import Lineup
#else
@testable import LineupiOS
#endif

@MainActor
final class ChannelQualityStoreTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let name = "ChannelQualityStoreTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func makeStream(id: Int, name: String = "ESPN HD") -> XtreamStream {
        XtreamStream(
            num: nil,
            name: name,
            streamType: "live",
            streamID: id,
            streamIcon: nil,
            epgChannelID: nil,
            categoryID: nil
        )
    }

    func testBadgeFormattingCapturesResolutionFPSHDRAndSurround() {
        let uhd = VerifiedChannelQuality(
            width: 3840, height: 2160, frameRate: 59.94,
            dynamicRange: "Dolby Vision", audioLayout: "5.1", updatedAt: Date()
        )
        XCTAssertEqual(uhd.resolutionBadge, "4K60")
        XCTAssertEqual(uhd.hdrBadge, "DV")
        XCTAssertEqual(uhd.surroundBadge, "5.1")
        XCTAssertEqual(uhd.badges(limit: 2), ["4K60", "DV"])
        XCTAssertEqual(uhd.badges(limit: 3), ["4K60", "DV", "5.1"])

        let hd = VerifiedChannelQuality(
            width: 1920, height: 1080, frameRate: 29.97,
            dynamicRange: "SDR", audioLayout: "stereo", updatedAt: Date()
        )
        XCTAssertEqual(hd.resolutionBadge, "1080p")
        XCTAssertNil(hd.hdrBadge)
        XCTAssertNil(hd.surroundBadge)
        XCTAssertEqual(hd.badges(limit: 3), ["1080p"])

        let sevenTwenty60 = VerifiedChannelQuality(
            width: 1280, height: 720, frameRate: 60.0,
            dynamicRange: "HLG", audioLayout: "7.1", updatedAt: Date()
        )
        XCTAssertEqual(sevenTwenty60.resolutionBadge, "720p60")
        XCTAssertEqual(sevenTwenty60.hdrBadge, "HLG")
        XCTAssertEqual(sevenTwenty60.surroundBadge, "7.1")
    }

    func testRecordAndLookupByXtreamHostAndStreamIDWithoutStoringCredentials() throws {
        let defaults = try makeDefaults()
        let store = ChannelQualityStore(defaults: defaults)
        let secretURL = try XCTUnwrap(URL(string: "http://tv.example.com:8080/live/mySecretUser/mySecretPass/4821.ts"))

        let info = PlaybackMediaInfo(
            dynamicRange: "HDR10",
            videoCodec: "hevc",
            frameRate: 59.94,
            audioCodec: "eac3",
            audioChannels: 6,
            audioLayout: "5.1"
        )
        store.record(url: secretURL, width: 3840, height: 2160, mediaInfo: info)

        // Lookup by provider host + stream ID (no password or raw URL required)
        let stream = makeStream(id: 4821, name: "NBC 4K")
        let found = store.quality(for: stream, serverURL: "http://tv.example.com:8080")
        XCTAssertEqual(found?.resolutionBadge, "4K60")
        XCTAssertEqual(found?.hdrBadge, "HDR10")
        XCTAssertEqual(found?.surroundBadge, "5.1")

        // Verify persisted payload never contains raw credentials or hostnames
        let persisted = try XCTUnwrap(defaults.data(forKey: ChannelQualityStore.storageKey))
        let rawText = String(decoding: persisted, as: UTF8.self)
        XCTAssertFalse(rawText.contains("mySecretUser"))
        XCTAssertFalse(rawText.contains("mySecretPass"))
        XCTAssertFalse(rawText.contains("tv.example.com"))

        // Rehydrating from defaults preserves verified quality
        let reloaded = ChannelQualityStore(defaults: defaults)
        let fromDisk = reloaded.quality(for: stream, serverURL: "http://tv.example.com:8080")
        XCTAssertEqual(fromDisk?.resolutionBadge, "4K60")
    }

    func testExpiredMeasurementsAreIgnored() throws {
        let defaults = try makeDefaults()
        let store = ChannelQualityStore(defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://cdn.example.net/stream/99.m3u8"))
        let past = Date().addingTimeInterval(-(ChannelQualityStore.ttl + 60))

        store.record(url: url, width: 1920, height: 1080, mediaInfo: PlaybackMediaInfo(frameRate: 60), now: past)
        let stream = makeStream(id: 99)
        XCTAssertNil(store.quality(for: stream, urls: [url], now: Date()))
    }

    func testInvalidSchemesAndZeroDimensionsAreRejected() throws {
        let defaults = try makeDefaults()
        let store = ChannelQualityStore(defaults: defaults)
        let fileURL = URL(fileURLWithPath: "/tmp/local.ts")
        let validURL = try XCTUnwrap(URL(string: "https://cdn.example.net/live/100.m3u8"))

        store.record(url: fileURL, width: 1920, height: 1080, mediaInfo: PlaybackMediaInfo())
        store.record(url: validURL, width: 0, height: 1080, mediaInfo: PlaybackMediaInfo())

        let stream = makeStream(id: 100)
        XCTAssertNil(store.quality(for: stream, urls: [fileURL, validURL]))
    }
}
