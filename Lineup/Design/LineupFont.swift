import CoreText
import SwiftUI
import UIKit

/// Selectable typography styles for Lineup across iPhone and Apple TV.
enum LineupFontChoice: String, CaseIterable, Identifiable, Sendable {
    case sfRounded
    case sfPro
    case ibmPlexPaired
    case ibmPlexMono
    case graffitiPaired

    static let storageKey = "lineup.appearance.font.v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sfRounded: "SF Pro Rounded"
        case .sfPro: "SF Pro"
        case .ibmPlexPaired: "IBM Plex Sans + Mono"
        case .ibmPlexMono: "IBM Plex Mono"
        case .graffitiPaired: "Graffiti"
        }
    }

    var subtitle: String {
        switch self {
        case .sfRounded: "Friendly rounded system type — Lineup's default."
        case .sfPro: "Crisp standard Apple broadcast typography."
        case .ibmPlexPaired: "IBM Plex Sans for text with IBM Plex Mono for scores & clocks."
        case .ibmPlexMono: "Full precision monospace telemetry everywhere."
        case .graffitiPaired: "Sedgwick Ave street-art headers paired with crisp rounded text & scores."
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .sfRounded: .rounded
        case .sfPro, .ibmPlexPaired, .graffitiPaired: .default
        case .ibmPlexMono: .monospaced
        }
    }

    /// Reads the active font choice directly from `UserDefaults` so any SwiftUI
    /// view rebuilding after a font change immediately picks up the new typeface.
    static var current: LineupFontChoice {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let choice = LineupFontChoice(rawValue: raw) else {
            return .sfRounded
        }
        return choice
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
        case .graffitiPaired:
            if !digits && Self.usesGraffitiDisplay(size: size, weight: weight) {
                let scaled = size * Self.graffitiOpticalScale
                if let ui = Self.graffitiUIFont(size: scaled) {
                    return Font(ui)
                }
                return Font.custom(LineupFonts.graffitiFontName, fixedSize: scaled)
            }
            let f = Font.system(size: size, weight: weight, design: .rounded)
            return digits ? f.monospacedDigit() : f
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
        case .graffitiPaired:
            if !digits && Self.usesGraffitiDisplay(style: style) {
                let scaled = Self.pointSize(for: style) * Self.graffitiOpticalScale
                if let ui = Self.graffitiUIFont(size: scaled) {
                    return Font(ui)
                }
                return Font.custom(LineupFonts.graffitiFontName, size: scaled, relativeTo: style)
            }
            let f = Font.system(style, design: .rounded, weight: resolvedWeight)
            return digits ? f.monospacedDigit() : f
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
        case .graffitiPaired:
            if size >= 15, let graffiti = Self.graffitiUIFont(size: size * Self.graffitiOpticalScale) {
                return graffiti
            }
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        }
    }

    private static let graffitiOpticalScale: CGFloat = 1.15

    private static func graffitiUIFont(size: CGFloat) -> UIFont? {
        LineupFonts.registerBundledFonts()
        return UIFont(name: LineupFonts.graffitiFontName, size: size)
            ?? UIFont(name: "SedgwickAveDisplay-Regular", size: size)
            ?? UIFont(name: "Sedgwick Ave Display", size: size)
    }

    /// Uses street-art display lettering for titles, headers, team names, and
    /// prominent labels while keeping smaller body copy and scores crisp.
    private static func usesGraffitiDisplay(size: CGFloat, weight: Font.Weight) -> Bool {
        if size >= 18 { return true }
        if size >= 13.5 && (weight == .semibold || weight == .bold || weight == .heavy || weight == .black) {
            return true
        }
        if size >= 12 && (weight == .bold || weight == .heavy || weight == .black) {
            return true
        }
        return false
    }

    private static func usesGraffitiDisplay(style: Font.TextStyle) -> Bool {
        switch style {
        case .largeTitle, .title, .title2, .title3, .headline: true
        default: false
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

    private static func pointSize(for style: Font.TextStyle) -> CGFloat {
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
    }
}

enum LineupFonts {
    private static var didRegister = false
    private(set) static var graffitiFontName = "SedgwickAveDisplay-Regular"

    /// Registers bundled TTF files with CoreText at app startup (in addition to
    /// `UIAppFonts` in Info.plist) and records the exact PostScript name for
    /// Sedgwick Ave Display directly from its CoreText font descriptor.
    static func registerBundledFonts() {
        guard !didRegister else { return }
        didRegister = true
        let rootURLs = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        let subURLs = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        let allURLs = Array(Set(rootURLs + subURLs))
        for url in allURLs {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if url.lastPathComponent.lowercased().contains("sedgwick"),
               let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
               let first = descriptors.first,
               let psName = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String,
               !psName.isEmpty {
                graffitiFontName = psName
            }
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
