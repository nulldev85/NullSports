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
        accent(forHex: UserDefaults.standard.string(forKey: storageKey))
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
        if isNeutral {
            return Color(hue: hsb.hue, saturation: hsb.saturation * 0.45, brightness: hsb.brightness > 0.9 ? 0.22 : 0.19)
        }
        return Color(hue: hsb.hue, saturation: min(0.74, max(0.50, hsb.saturation * 0.80)), brightness: 0.22)
    }

    /// Soft ambient charcoal-tinted ground used in Dynamic mode.
    var dynamicGuideGround: Color {
        if isNeutral {
            return Color(hue: hsb.hue, saturation: hsb.saturation * 0.30, brightness: 0.17)
        }
        return Color(hue: hsb.hue, saturation: 0.16, brightness: 0.19)
    }

    /// Center glow on the Theme preview screen.
    var themeGlowCenter: Color {
        if isNeutral {
            return Color(hue: hsb.hue, saturation: hsb.saturation * 0.35, brightness: hsb.brightness > 0.9 ? 0.32 : 0.27)
        }
        return Color(hue: hsb.hue, saturation: min(0.78, max(0.54, hsb.saturation * 0.84)), brightness: 0.34)
    }

    /// Outer edge tone on the Theme preview screen.
    var themeGlowEdge: Color {
        if isNeutral {
            return Color(hue: hsb.hue, saturation: hsb.saturation * 0.25, brightness: 0.14)
        }
        return Color(hue: hsb.hue, saturation: min(0.72, max(0.48, hsb.saturation * 0.78)), brightness: 0.14)
    }

    /// Squircle icon tile backdrop on the Theme preview screen.
    var themeTileFill: Color {
        if isNeutral {
            return Color(hue: hsb.hue, saturation: hsb.saturation * 0.35, brightness: hsb.brightness > 0.9 ? 0.28 : 0.24)
        }
        return Color(hue: hsb.hue, saturation: min(0.74, max(0.50, hsb.saturation * 0.80)), brightness: 0.25)
    }

    /// Active segment pill color on the Theme screen's Background selector.
    var themePillFill: Color {
        if hsb.saturation < 0.14 {
            return color
        }
        return Color(hue: hsb.hue, saturation: min(0.86, max(0.60, hsb.saturation * 0.92)), brightness: 0.68)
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
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let value = LineupBackgroundTheme(rawValue: raw) else {
            return .dynamic
        }
        return value
    }

    func label(for accent: LineupAccent) -> String {
        switch self {
        case .black: "Black"
        case .tinted: accent.name
        case .dynamic: "Dynamic"
        }
    }
}

/// Shared background canvas honoring Black, <Accent>, Dynamic, and opt-in Christmas theme.
struct LineupThemeBackdrop: View {
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(LineupHolidayTheme.enabledKey) private var christmasEnabled = false

    var body: some View {
        let mode = LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
        let accent = LineupAccent.accent(forHex: accentHex)
        if christmasEnabled && mode != .black {
            LineupChristmasBackdrop()
        } else {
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
}
