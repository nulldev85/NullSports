import SwiftUI
import UIKit

/// The one colour the phone lets a viewer choose.
///
/// Everything else stays as it is -- the charcoal ground, the greys, the
/// white type. The accent is what marks the active tab, the chosen filter,
/// the bar beside the masthead, a switch that is on. Red, the colour of the
/// on-air dot, until something else is chosen.
struct LineupAccent: Identifiable, Equatable, Sendable {
    let name: String
    /// Six hex digits, upper case, no `#`.
    let hex: String
    var id: String { hex }

    static let storageKey = "lineup.appearance.accent"
    /// The colours a viewer has kept, as their hex codes, comma-separated.
    static let savedKey = "lineup.appearance.savedAccents"
    static let savedLimit = 12

    static func savedList(_ raw: String) -> [String] {
        var seen: Set<String> = []
        return raw.split(separator: ",").compactMap { normalized(String($0)) }.filter { seen.insert($0).inserted }
    }

    static func joined(_ list: [String]) -> String { list.joined(separator: ",") }
    static let red = LineupAccent(name: "Red", hex: "FF3347")

    /// Twelve curated app themes (Lineup's signature Red plus Gold, Silver,
    /// White, Brown, Fuchsia, Green, Indigo, Lime, Orange, Purple, and Teal).
    static let presets: [LineupAccent] = [
        .red,
        LineupAccent(name: "Gold", hex: "D9A621"),
        LineupAccent(name: "Silver", hex: "A9B2BC"),
        LineupAccent(name: "White", hex: "FFFFFF"),
        LineupAccent(name: "Brown", hex: "8F5829"),
        LineupAccent(name: "Fuchsia", hex: "D6268F"),
        LineupAccent(name: "Green", hex: "1E9E56"),
        LineupAccent(name: "Indigo", hex: "3B5CE6"),
        LineupAccent(name: "Lime", hex: "73C71E"),
        LineupAccent(name: "Orange", hex: "E86C17"),
        LineupAccent(name: "Purple", hex: "7E3BE8"),
        LineupAccent(name: "Teal", hex: "18A899")
    ]

    /// The accent stored on this device, Red until one is chosen.
    static var current: LineupAccent {
        LineupAppearanceCache.shared.accent
    }

    /// A preset by its colour, or a colour of the viewer's own.
    static func accent(forHex hex: String?) -> LineupAccent {
        guard let hex = normalized(hex) else { return .red }
        return presets.first { $0.hex == hex } ?? LineupAccent(name: "Custom", hex: hex)
    }

    /// "#ff3347", " FF3347 " and "FF3347" are one colour; anything that is
    /// not six hex digits is none.
    static func normalized(_ hex: String?) -> String? {
        guard var value = hex?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    var isPreset: Bool { Self.presets.contains { $0.hex == hex } }

    var components: (red: Double, green: Double, blue: Double) {
        let value = UInt32(hex, radix: 16) ?? 0xFF3347
        return (Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255)
    }

    var color: Color {
        let c = components
        return Color(red: c.red, green: c.green, blue: c.blue)
    }

    /// The same colour, lighter, for a fill that covers area: at full
    /// strength a wash reads as the ground having changed colour.
    var soft: Color {
        let c = components
        return Color(red: c.red + (1 - c.red) * 0.45,
                     green: c.green + (1 - c.green) * 0.45,
                     blue: c.blue + (1 - c.blue) * 0.45)
    }

    /// How light it reads, from 0 to 1.
    var luminance: Double {
        let c = components
        return 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
    }

    /// Type set on the accent: near-black on a light one, white on a dark.
    var onAccent: Color {
        luminance > 0.55 ? Color(red: 0.11, green: 0.11, blue: 0.12) : .white
    }

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let c = components
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return (Double(hue), Double(saturation), Double(brightness))
    }

    static func hex(hue: Double, saturation: Double, brightness: Double) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(hue: CGFloat(hue.truncatingRemainder(dividingBy: 1)), saturation: CGFloat(saturation),
                brightness: CGFloat(brightness), alpha: 1)
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// True for achromatic themes like White and Silver where forcing chromatic
    /// saturation would tint them red.
    var isNeutral: Bool { hsb.saturation < 0.08 }

    /// Deep, rich accent-tinted page canvas matching across every theme.
    var tintedGround: Color {
        let c = hsb
        if c.saturation < 0.08 {
            return Color(hue: c.hue, saturation: c.saturation * 0.45, brightness: c.brightness > 0.9 ? 0.22 : 0.19)
        }
        return Color(hue: c.hue, saturation: min(0.74, max(0.50, c.saturation * 0.80)), brightness: 0.22)
    }

    /// Soft ambient charcoal-tinted ground used in Dynamic mode.
    var dynamicGuideGround: Color {
        let c = hsb
        if c.saturation < 0.08 {
            return Color(hue: c.hue, saturation: c.saturation * 0.30, brightness: 0.17)
        }
        return Color(hue: c.hue, saturation: 0.16, brightness: 0.19)
    }

    /// Center glow on the Theme preview screen.
    var themeGlowCenter: Color {
        let c = hsb
        if c.saturation < 0.08 {
            return Color(hue: c.hue, saturation: c.saturation * 0.35, brightness: c.brightness > 0.9 ? 0.32 : 0.27)
        }
        return Color(hue: c.hue, saturation: min(0.78, max(0.54, c.saturation * 0.84)), brightness: 0.34)
    }

    /// Outer edge tone on the Theme preview screen.
    var themeGlowEdge: Color {
        let c = hsb
        if c.saturation < 0.08 {
            return Color(hue: c.hue, saturation: c.saturation * 0.25, brightness: 0.14)
        }
        return Color(hue: c.hue, saturation: min(0.72, max(0.48, c.saturation * 0.78)), brightness: 0.14)
    }

    /// Squircle icon tile backdrop on the Theme preview screen.
    var themeTileFill: Color {
        let c = hsb
        if c.saturation < 0.08 {
            return Color(hue: c.hue, saturation: c.saturation * 0.35, brightness: c.brightness > 0.9 ? 0.28 : 0.24)
        }
        return Color(hue: c.hue, saturation: min(0.74, max(0.50, c.saturation * 0.80)), brightness: 0.25)
    }

    /// Active segment pill color on the Theme screen's Background selector.
    var themePillFill: Color {
        let c = hsb
        if c.saturation < 0.14 {
            return color
        }
        return Color(hue: c.hue, saturation: min(0.86, max(0.60, c.saturation * 0.92)), brightness: 0.68)
    }
}

/// Thread-safe in-memory cache for hot-path appearance preferences (`LineupAccent`,
/// `LineupBackgroundTheme`, `LineupFontChoice`) so scrolling
/// never hits `UserDefaults` / `CFPreferences` locks hundreds of times per frame.
/// Automatically invalidated on `UserDefaults.didChangeNotification`.
final class LineupAppearanceCache: @unchecked Sendable {
    static let shared = LineupAppearanceCache()

    private let lock = NSLock()
    private var cachedAccent: LineupAccent?
    private var cachedBackground: LineupBackgroundTheme?
    private var cachedFont: LineupFontChoice?
    /// Outer nil until worked out; inner nil on Dynamic, which has none.
    private var cachedGrounds: LineupGrounds??

    private init() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: nil
        ) { [weak self] _ in
            self?.invalidate()
        }
    }

    func invalidate() {
        lock.lock()
        cachedAccent = nil
        cachedBackground = nil
        cachedFont = nil
        cachedGrounds = nil
        lock.unlock()
    }

    var accent: LineupAccent {
        lock.lock()
        if let cached = cachedAccent {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let resolved = LineupAccent.accent(forHex: UserDefaults.standard.string(forKey: LineupAccent.storageKey))
        lock.lock()
        cachedAccent = resolved
        lock.unlock()
        return resolved
    }

    var background: LineupBackgroundTheme {
        lock.lock()
        if let cached = cachedBackground {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let resolved = UserDefaults.standard.string(forKey: LineupBackgroundTheme.storageKey)
            .flatMap(LineupBackgroundTheme.init(rawValue:)) ?? .dynamic
        lock.lock()
        cachedBackground = resolved
        lock.unlock()
        return resolved
    }

    /// Read for every panel of every screen, so it is worked out once.
    var grounds: LineupGrounds? {
        lock.lock()
        if let cached = cachedGrounds {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let resolved = LineupGrounds.make(background, accent: accent)
        lock.lock()
        cachedGrounds = .some(resolved)
        lock.unlock()
        return resolved
    }

    var font: LineupFontChoice {
        lock.lock()
        if let cached = cachedFont {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let resolved = UserDefaults.standard.string(forKey: LineupFontChoice.storageKey)
            .flatMap(LineupFontChoice.init(rawValue:)) ?? .sfRounded
        lock.lock()
        cachedFont = resolved
        lock.unlock()
        return resolved
    }
}

/// App-wide background treatment for Library, TV Guide, and Settings.
enum LineupBackgroundTheme: String, CaseIterable, Identifiable, Sendable {
    case black
    case tinted
    case dynamic

    static let storageKey = "lineup.appearance.backgroundTheme"
    var id: String { rawValue }

    static var current: LineupBackgroundTheme {
        LineupAppearanceCache.shared.background
    }

    func label(for accent: LineupAccent) -> String {
        switch self {
        case .black: "Black"
        case .tinted: accent.name
        case .dynamic: "Dynamic"
        }
    }
}

/// The Christmas theme is gone. While it was on it stood its own crimson and
/// solid ground in for the viewer's accent and background, so a device that
/// still has it on gets back the ones it kept. A colour chosen since is the
/// viewer's own, and stays.
enum LineupRetiredChristmasTheme {
    private static let prefix = "lineup.appearance.christmas"
    static let enabledKey = prefix + "Theme.v1"
    static let previousAccentKey = prefix + "PreviousAccent.v1"
    static let previousBackgroundKey = prefix + "PreviousBackground.v1"
    static let snowfallKey = prefix + "Snowfall.v1"
    static let crimsonHex = "DC2433"

    static func putBack(in defaults: UserDefaults = .standard) {
        if defaults.bool(forKey: enabledKey), defaults.string(forKey: LineupAccent.storageKey) == crimsonHex {
            defaults.set(defaults.string(forKey: previousAccentKey) ?? LineupAccent.red.hex, forKey: LineupAccent.storageKey)
            if defaults.string(forKey: LineupBackgroundTheme.storageKey) == LineupBackgroundTheme.tinted.rawValue,
               let background = defaults.string(forKey: previousBackgroundKey) {
                defaults.set(background, forKey: LineupBackgroundTheme.storageKey)
            }
        }
        for key in [enabledKey, previousAccentKey, previousBackgroundKey, snowfallKey] { defaults.removeObject(forKey: key) }
    }
}

/// The television's page and what stands on it, for a background other than
/// Dynamic. Its panels are opaque, so each is the ground a step lighter: the
/// charcoal ones would sit on a coloured page as grey patches.
struct LineupGrounds: Equatable, Sendable {
    static let charcoal = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    let background: Color
    let sidebar: Color
    let surface: Color
    let selected: Color

    /// Nil on Dynamic, which keeps the television's own charcoal.
    static func make(_ theme: LineupBackgroundTheme, accent: LineupAccent) -> LineupGrounds? {
        switch theme {
        case .dynamic: nil
        case .black: LineupGrounds(.black)
        case .tinted: LineupGrounds(UIColor(accent.tintedGround))
        }
    }

    private init(_ ground: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        ground.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func lifted(_ amount: CGFloat) -> Color {
            Color(red: red + (1 - red) * amount, green: green + (1 - green) * amount, blue: blue + (1 - blue) * amount)
        }
        background = lifted(0)
        sidebar = lifted(0.04)
        surface = lifted(0.085)
        selected = lifted(0.15)
    }
}

/// Shared background canvas honoring Black, <Accent> and Dynamic.
struct LineupThemeBackdrop: View {
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex

    var body: some View {
        let mode = LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
        let accent = LineupAccent.accent(forHex: accentHex)
        switch mode {
        case .black:
            Color.black
        case .tinted:
            accent.tintedGround
        case .dynamic:
            accent.dynamicGuideGround
        }
    }
}
