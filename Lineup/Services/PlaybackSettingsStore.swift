import Foundation

/// Centralized keys and option types for the Playback settings screens.
/// Every option persists in `UserDefaults.standard` and stays compatible with
/// existing `MobilePlaybackPreference`, `MobileSubtitlePreferences`, and
/// `PlaybackAudioPreference` keys.
enum PlaybackSettingsStore {
    // MARK: - Player & Engines

    static let profileKey = "Lineup.playback.profile.v1"
    static let vodEngineKey = "Lineup.playback.vodEngine.v1"
    static let liveEngineKey = "Lineup.playback.liveEngine.v1"
    static let liveStreamFormatKey = "Lineup.playback.liveStreamFormat.v1"
    static let customUserAgentKey = "Lineup.playback.customUserAgent.v1"

    enum Profile: String, CaseIterable, Identifiable {
        case quality
        case stability

        var id: String { rawValue }
        var title: String {
            switch self {
            case .quality: "Quality"
            case .stability: "Stability"
            }
        }
    }

    enum EngineChoice: String, CaseIterable, Identifiable {
        case auto
        case aether
        case mpv

        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Auto"
            case .aether: "AetherEngine"
            case .mpv: "MPVKit"
            }
        }
    }

    enum LiveStreamFormat: String, CaseIterable, Identifiable {
        case auto
        case hls
        case mpegts

        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Auto"
            case .hls: "m3u8 (HLS)"
            case .mpegts: "ts (MPEG-TS)"
            }
        }
    }

    // MARK: - Subtitles & Audio

    static let subtitleStyleModeKey = "Lineup.subtitle.styleMode.v1"
    static let subtitleFontKey = "Lineup.subtitle.font.v1"
    static let subtitleTextColorKey = "Lineup.subtitle.textColor.v1"
    static let subtitleBackgroundStyleKey = "Lineup.subtitle.backgroundStyle.v1"
    static let subtitleEdgeKey = "Lineup.subtitle.edge.v1"
    static let subtitleBoldKey = "Lineup.subtitle.bold.v1"
    static let subtitlePositionKey = "Lineup.subtitle.position.v1"

    enum SubtitleStyleMode: String, CaseIterable, Identifiable {
        case system
        case custom

        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "System settings"
            case .custom: "Custom"
            }
        }
    }

    enum SubtitleFont: String, CaseIterable, Identifiable {
        case `default`
        case rounded
        case serif
        case monospaced

        var id: String { rawValue }
        var title: String {
            switch self {
            case .default: "Default"
            case .rounded: "Rounded"
            case .serif: "Serif"
            case .monospaced: "Monospaced"
            }
        }
    }

    enum SubtitleColor: String, CaseIterable, Identifiable {
        case white
        case yellow
        case cyan
        case green

        var id: String { rawValue }
        var title: String {
            switch self {
            case .white: "White"
            case .yellow: "Yellow"
            case .cyan: "Cyan"
            case .green: "Green"
            }
        }
    }

    enum SubtitleBackground: String, CaseIterable, Identifiable {
        case none
        case semiTransparent
        case solid

        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "None"
            case .semiTransparent: "Semi-transparent"
            case .solid: "Solid"
            }
        }
    }

    enum SubtitleEdge: String, CaseIterable, Identifiable {
        case none
        case shadow
        case outline

        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "None"
            case .shadow: "Shadow"
            case .outline: "Outline"
            }
        }
    }

    enum SubtitlePosition: String, CaseIterable, Identifiable {
        case bottom
        case lower
        case top

        var id: String { rawValue }
        var title: String {
            switch self {
            case .bottom: "Bottom"
            case .lower: "Lower"
            case .top: "Top"
            }
        }
    }

    // MARK: - While Watching

    static let playWithOneTapKey = "Lineup.playback.playWithOneTap.v1"
    static let showAgeRatingKey = "Lineup.playback.showAgeRating.v1"
    static let defaultAspectRatioKey = "Lineup.playback.defaultAspectRatio.v1"
    static let autoSkipKey = "Lineup.playback.autoSkip.v1"

    enum AspectRatioChoice: String, CaseIterable, Identifiable {
        case original
        case fill
        case stretch

        var id: String { rawValue }
        var title: String {
            switch self {
            case .original: "Original"
            case .fill: "Fill"
            case .stretch: "Stretch"
            }
        }
    }

    // MARK: - Multiple Versions

    static let vodChooseAutomaticallyKey = "Lineup.playback.vodChooseAutomatically.v1"
    static let vodSharedProgressKey = "Lineup.playback.vodSharedProgress.v1"
    static let channelsGroupSimilarKey = "Lineup.playback.channelsGroupSimilar.v1"
    static let channelsChooseAutomaticallyKey = "Lineup.playback.channelsChooseAutomatically.v1"
    static let channelsSwitchOnFreezeKey = "Lineup.playback.channelsSwitchOnFreeze.v1"

    // MARK: - Helpers

    static func effectiveProfileLabel(profileRaw: String, vodRaw: String, liveRaw: String) -> String {
        let vod = EngineChoice(rawValue: vodRaw) ?? .auto
        let live = EngineChoice(rawValue: liveRaw) ?? .auto
        let profile = Profile(rawValue: profileRaw) ?? .quality
        if profile == .quality && vod == .auto && live == .auto {
            return Profile.quality.title
        }
        if profile == .stability && vod == .mpv && live == .mpv {
            return Profile.stability.title
        }
        return "Custom"
    }

    static func defaultAspectRatio(in defaults: UserDefaults = .standard) -> AspectRatioChoice {
        defaults.string(forKey: defaultAspectRatioKey).flatMap(AspectRatioChoice.init(rawValue:)) ?? .original
    }

    static func preferredEngine(isLive: Bool, in defaults: UserDefaults = .standard) -> EngineChoice {
        let key = isLive ? liveEngineKey : vodEngineKey
        return defaults.string(forKey: key).flatMap(EngineChoice.init(rawValue:)) ?? .auto
    }

    static func customUserAgent(in defaults: UserDefaults = .standard) -> String? {
        let trimmed = (defaults.string(forKey: customUserAgentKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func liveStreamFormat(in defaults: UserDefaults = .standard) -> LiveStreamFormat {
        defaults.string(forKey: liveStreamFormatKey).flatMap(LiveStreamFormat.init(rawValue:)) ?? .auto
    }
}
