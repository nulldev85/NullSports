import XCTest
@testable import LineupiOS

final class PlaybackSettingsStoreTests: XCTestCase {
    func testEffectiveProfileLabelDetectsQualityStabilityAndCustom() {
        XCTAssertEqual(
            PlaybackSettingsStore.effectiveProfileLabel(profileRaw: "quality", vodRaw: "auto", liveRaw: "auto"),
            "Quality"
        )
        XCTAssertEqual(
            PlaybackSettingsStore.effectiveProfileLabel(profileRaw: "stability", vodRaw: "mpv", liveRaw: "mpv"),
            "Stability"
        )
        XCTAssertEqual(
            PlaybackSettingsStore.effectiveProfileLabel(profileRaw: "quality", vodRaw: "mpv", liveRaw: "auto"),
            "Custom"
        )
    }

    func testDefaultAspectRatioAndCustomUserAgentRoundTrip() throws {
        let suite = "PlaybackSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(PlaybackSettingsStore.defaultAspectRatio(in: defaults), .original)
        defaults.set(PlaybackSettingsStore.AspectRatioChoice.fill.rawValue, forKey: PlaybackSettingsStore.defaultAspectRatioKey)
        XCTAssertEqual(PlaybackSettingsStore.defaultAspectRatio(in: defaults), .fill)

        XCTAssertNil(PlaybackSettingsStore.customUserAgent(in: defaults))
        defaults.set("   ", forKey: PlaybackSettingsStore.customUserAgentKey)
        XCTAssertNil(PlaybackSettingsStore.customUserAgent(in: defaults))
        defaults.set("Lineup/1.0", forKey: PlaybackSettingsStore.customUserAgentKey)
        XCTAssertEqual(PlaybackSettingsStore.customUserAgent(in: defaults), "Lineup/1.0")
    }
}
