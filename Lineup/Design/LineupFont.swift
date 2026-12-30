import CoreText
import SwiftUI
import UIKit

/// Selectable typography styles for Lineup across iPhone and Apple TV.
enum LineupFontChoice: String, CaseIterable, Identifiable, Sendable {
    case sfRounded
    case sfPro
    case ibmPlexPaired
    case ibmPlexMono

    static let storageKey = "lineup.appearance.font.v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sfRounded: "SF Pro Rounded"
        case .sfPro: "SF Pro"
        case .ibmPlexPaired: "IBM Plex Sans + Mono"
        case .ibmPlexMono: "IBM Plex Mono"
        }
    }

    var subtitle: String {
        switch self {
        case .sfRounded: "Friendly rounded system type — Lineup's default."
        case .sfPro: "Crisp standard Apple broadcast typography."
        case .ibmPlexPaired: "IBM Plex Sans for text with IBM Plex Mono for scores & clocks."
        case .ibmPlexMono: "Full precision monospace telemetry everywhere."
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .sfRounded: .rounded
        case .sfPro, .ibmPlexPaired: .default
        case .ibmPlexMono: .monospaced
        }
    }

    /// Reads the cached active font choice so every `.font(.inter(...))` call
    /// avoids repeated `UserDefaults` lookups during scrolling.
    static var current: LineupFontChoice {
        LineupAppearanceCache.shared.font
    }

    func font(size: CGFloat, weight: Font.Weight, digits: Bool) -> Font {
        switch self {
        case .sfRounded:
            let f = Font.system(size: size, weight: weight, design: .rounded)
            return digits ? f.monospacedDigit() : f
        case .sfPro:
            let f = Font.system(size: size, weight: weight, design: .default)
            return digits ? f.monospacedDigit() : f
        case .ibmPlexPaired:
            let name = digits ? Self.monoPostScriptName(for: weight) : Self.sansPostScriptName(for: weight)
            let f = Font.custom(name, fixedSize: size)
            return digits ? f.monospacedDigit() : f
        case .ibmPlexMono:
            let name = Self.monoPostScriptName(for: weight)
            return Font.custom(name, fixedSize: size)
        }
    }

    func font(style: Font.TextStyle, weight: Font.Weight?, digits: Bool) -> Font {
        let resolvedWeight = weight ?? LineupFonts.weight(for: style)
        switch self {
        case .sfRounded:
            let f = Font.system(style, design: .rounded, weight: resolvedWeight)
            return digits ? f.monospacedDigit() : f
        case .sfPro:
            let f = Font.system(style, design: .default, weight: resolvedWeight)
            return digits ? f.monospacedDigit() : f
        case .ibmPlexPaired:
            let name = digits ? Self.monoPostScriptName(for: resolvedWeight) : Self.sansPostScriptName(for: resolvedWeight)
            let f = Font.custom(name, size: Self.pointSize(for: style), relativeTo: style)
            return digits ? f.monospacedDigit() : f
        case .ibmPlexMono:
            let name = Self.monoPostScriptName(for: resolvedWeight)
            return Font.custom(name, size: Self.pointSize(for: style), relativeTo: style)
        }
    }

    func uiFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        switch self {
        case .sfRounded:
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        case .sfPro:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .ibmPlexPaired:
            return UIFont(name: Self.sansPostScriptName(for: weight), size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .ibmPlexMono:
            return UIFont(name: Self.monoPostScriptName(for: weight), size: size)
                ?? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
    }

    private static func monoPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: "IBMPlexMono-Bold"
        case .semibold: "IBMPlexMono-SemiBold"
        case .medium: "IBMPlexMono-Medium"
        default: "IBMPlexMono-Regular"
        }
    }

    private static func sansPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: "IBMPlexSans-Bold"
        case .semibold: "IBMPlexSans-SemiBold"
        case .medium: "IBMPlexSans-Medium"
        default: "IBMPlexSans-Regular"
        }
    }

    private static func monoPostScriptName(for weight: UIFont.Weight) -> String {
        if weight.rawValue >= UIFont.Weight.bold.rawValue { return "IBMPlexMono-Bold" }
        if weight.rawValue >= UIFont.Weight.semibold.rawValue { return "IBMPlexMono-SemiBold" }
        if weight.rawValue >= UIFont.Weight.medium.rawValue { return "IBMPlexMono-Medium" }
        return "IBMPlexMono-Regular"
    }

    private static func sansPostScriptName(for weight: UIFont.Weight) -> String {
        if weight.rawValue >= UIFont.Weight.bold.rawValue { return "IBMPlexSans-Bold" }
        if weight.rawValue >= UIFont.Weight.semibold.rawValue { return "IBMPlexSans-SemiBold" }
        if weight.rawValue >= UIFont.Weight.medium.rawValue { return "IBMPlexSans-Medium" }
        return "IBMPlexSans-Regular"
    }

    /// A text style's size in the bundled faces. The system's own faces carry
    /// theirs; a face of the app's has to be told, and was told the phone's on
    /// both, so on the television captions came out at 12 points.
    ///
    /// The television's are nine tenths of tvOS's own sizes. IBM Plex is
    /// taller and wider for its size, so at that it takes the room the
    /// system's faces do, which is the room the screens were laid out for.
    static func pointSize(for style: Font.TextStyle) -> CGFloat {
        #if os(tvOS)
        switch style {
        case .largeTitle, .title: 68
        case .title2: 51
        case .title3: 43
        case .headline: 34
        case .callout: 28
        // tvOS draws a subheadline at body's size, not a headline's.
        case .subheadline, .body: 27
        case .caption: 23
        case .footnote, .caption2: 21
        @unknown default: 27
        }
        #else
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline: 17
        case .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
        #endif
    }
}

enum LineupFonts {
    private static var didRegister = false

    /// Registers bundled IBM Plex Mono & Sans TTF files with CoreText at app
    /// startup so `Font.custom(...)` and `UIFont(name:size:)` work seamlessly
    /// on both iOS and tvOS.
    static func registerBundledFonts() {
        guard !didRegister else { return }
        didRegister = true
        let rootURLs = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        let subURLs = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        let allURLs = Array(Set(rootURLs + subURLs))
        for url in allURLs {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// A text style's weight when none is asked for. Every style is regular
    /// except headline, which the system draws semibold.
    static func weight(for style: Font.TextStyle) -> Font.Weight {
        style == .headline ? .semibold : .regular
    }
}

extension Font {
    // The helpers keep the names they had when the app shipped its own face,
    // so every call site stays as it was and automatically honors the user's
    // selected `LineupFontChoice`.

    /// The app's active face at a fixed point size.
    static func inter(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        LineupFontChoice.current.font(size: size, weight: weight, digits: false)
    }

    /// A fixed size on each platform, for small print on a screen both share:
    /// what reads in the hand is lost from across a room.
    static func inter(phone: CGFloat, tv: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        #if os(tvOS)
        inter(tv, weight)
        #else
        inter(phone, weight)
        #endif
    }

    /// The app's active face at a text style's size, scaling with Dynamic Type.
    static func inter(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        LineupFontChoice.current.font(style: style, weight: weight, digits: false)
    }

    /// Fixed-width figures (or IBM Plex Mono in paired mode) for clocks, scores,
    /// and running times.
    static func interDigits(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        LineupFontChoice.current.font(size: size, weight: weight, digits: true)
    }

    static func interDigits(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        LineupFontChoice.current.font(style: style, weight: weight, digits: true)
    }
}
