import SwiftUI

enum TVSettingsCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case sources, playback, library, sports, appearance, cloud, diagnostics, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sources: "Servers & Sources"
        case .playback: "Playback"
        case .library: "Library"
        case .sports: "Sports & Teams"
        case .appearance: "Appearance"
        case .cloud: "iCloud"
        case .diagnostics: "Diagnostics"
        case .about: "About"
        }
    }
    var symbol: String {
        switch self {
        case .sources: "externaldrive"
        case .playback: "play.rectangle"
        case .library: "rectangle.stack"
        case .sports: "sportscourt"
        case .appearance: "rectangle.lefthalf.filled"
        case .cloud: "icloud.and.arrow.up"
        case .diagnostics: "waveform.path.ecg"
        case .about: "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .sources: "All the places you watch, together."
        case .playback: "Choose how each part of Lineup plays."
        case .library: "Make room for the things you love."
        case .sports: "Your teams. Your preferred channels."
        case .appearance: "A little more your own."
        case .cloud: "Your settings, across your devices."
        case .diagnostics: "A clearer view of how Lineup is running."
        case .about: "At home on your Apple TV."
        }
    }
    var tint: Color {
        switch self {
        case .sources: Color(red: 0.24, green: 0.78, blue: 0.56)
        case .playback: LineupStyle.highlight
        case .library: Color(red: 0.58, green: 0.48, blue: 0.98)
        case .sports: Color(red: 0.18, green: 0.78, blue: 0.44)
        case .appearance: Color(red: 0.98, green: 0.56, blue: 0.24)
        case .cloud: Color(red: 0.30, green: 0.66, blue: 1.0)
        case .diagnostics: Color(red: 0.98, green: 0.74, blue: 0.22)
        case .about: Color(red: 0.64, green: 0.68, blue: 0.78)
        }
    }
}

/// The category sidebar stays visible while the settings use the remaining width.
struct TVSettingsLayout {
    let size: CGSize
    var margin: CGFloat { min(50, max(28, size.width * 0.026)) }
    var panelWidth: CGFloat { max(0, size.width - margin * 2) }
    var inset: CGFloat { min(40, panelWidth * 0.023) }
    var sidebarWidth: CGFloat { panelWidth * 0.25 }
    var contentWidth: CGFloat { max(0, panelWidth - inset * 2 - sidebarWidth) }
    var compactHeight: Bool { size.height < 800 }
    var verticalInset: CGFloat { compactHeight ? 22 : 38 }
    var sidebarSpacing: CGFloat { compactHeight ? 4 : 8 }
    var sidebarTitleSize: CGFloat { compactHeight ? 34 : 42 }
    var sidebarRowHeight: CGFloat {
        let header: CGFloat = compactHeight ? 64 : 80
        let available = size.height - 56 - verticalInset * 2 - header - sidebarSpacing * 7
        return min(68, max(44, available / 8))
    }
}

enum TVSettingsPalette {
    static var text: Color { LineupStyle.text }
    static var secondary: Color { LineupStyle.secondary }
    static var focus: Color { LineupStyle.focused }
}

/// Settings is not rebuilt for a new theme, so its ground and its panel each
/// watch for one.
struct TVSettingsBackdrop: View {
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    var body: some View {
        ground.accessibilityHidden(true)
    }

    private var ground: Color {
        LineupGrounds.make(LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic,
                           accent: .accent(forHex: accentHex))?.background ?? LineupGrounds.charcoal
    }
}

struct TVSettingsGlass: ViewModifier {
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    private var surface: Color {
        LineupGrounds.make(LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic,
                           accent: .accent(forHex: accentHex))?.surface ?? LineupStyle.surface
    }
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 40, style: .continuous)
        content
            // The charcoal surface covered almost all of a live material
            // blur. Draw that surface directly, without sampling the screen.
            .background(shape.fill(surface))
            .overlay(shape.strokeBorder(LineupStyle.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.15), radius: 30, y: 16)
    }
}

struct TVSettingsSection: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        HStack(spacing: 14) {
            Text(title.uppercased())
                .font(.inter(16, .heavy)).tracking(1.3)
                .foregroundStyle(TVSettingsPalette.secondary)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
        }
        .padding(.top, 26).padding(.bottom, 8).padding(.horizontal, 18)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct TVSettingsRowFace: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    let symbol: String
    var brand: MediaServerBrand? = nil
    let title: String
    var value: String? = nil
    /// Shown in place of `value`, which is still what is read out.
    var teams: [FollowedTeam] = []
    var swatch: Color? = nil
    var chevron = true
    var destructive = false

    private var iconTint: Color {
        if destructive { return LineupPresentationStyle.destructive }
        return focused ? .white : Color.white.opacity(0.86)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(destructive
                          ? LineupPresentationStyle.destructive.opacity(focused ? 0.28 : 0.16)
                          : Color.white.opacity(focused ? 0.16 : 0.08))
                    .frame(width: 42, height: 42)
                if let brand {
                    MediaServerLogo(brand: brand).frame(width: 24, height: 24)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(iconTint)
                }
            }
            Text(title).font(.inter(24, .medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 20)
            if !teams.isEmpty {
                FollowedTeamLogoCluster(teams: teams, badgeSize: 42, overlap: 8, countSize: 19)
            } else if let value {
                HStack(spacing: 10) {
                    if let swatch { Circle().fill(swatch).frame(width: 16, height: 16) }
                    Text(value)
                        .font(.inter(19, .semibold))
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                }
                    .foregroundStyle(focused ? Color.white.opacity(0.92) : TVSettingsPalette.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color.white.opacity(focused ? 0.14 : 0.06), in: Capsule())
                    .frame(maxWidth: 300, alignment: .trailing)
            }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 16, weight: .semibold))
                    .opacity(focused ? 0.95 : 0.55)
            }
        }
        .foregroundStyle(destructive ? LineupPresentationStyle.destructive : TVSettingsPalette.text)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(minHeight: 74)
        .background(focused ? TVSettingsPalette.focus : Color.white.opacity(0.03), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .lineupFocusLight(focused, in: shape)
        .opacity(enabled ? 1 : 0.36)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct TVSettingsAction: View {
    let symbol: String
    var brand: MediaServerBrand? = nil
    let title: String
    let detail: String
    var value: String? = nil
    var teams: [FollowedTeam] = []
    var swatch: Color? = nil
    var destructive = false
    let action: () -> Void
    var body: some View {
        TVSelectable(scale: 1, drawsFocusChrome: false, action: action) {
            TVSettingsRowFace(symbol: symbol, brand: brand, title: title, value: value, teams: teams,
                              swatch: swatch, destructive: destructive)
        }
        .accessibilityLabel(value.map { "\(title), \($0)" } ?? title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(.isButton)
    }
}

struct TVSettingsLink<Destination: View>: View {
    @FocusState private var focused: Bool
    let symbol: String
    let title: String
    let detail: String
    var value: String? = nil
    @ViewBuilder var destination: Destination
    var body: some View {
        NavigationLink { destination } label: {
            TVSettingsRowFace(symbol: symbol, title: title, value: value)
                .environment(\.lineupTVSelectableFocused, focused)
        }
        .lineupFlatButton()
        .focused($focused)
        .accessibilityLabel(value.map { "\(title), \($0)" } ?? title)
        .accessibilityHint(detail)
    }
}

struct TVSettingsInfo: View {
    let symbol: String
    var brand: MediaServerBrand? = nil
    let title: String
    let value: String
    var body: some View {
        TVSettingsRowFace(symbol: symbol, brand: brand, title: title, value: value, chevron: false)
            .accessibilityElement(children: .combine)
    }
}
