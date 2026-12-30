#if os(tvOS)
import SwiftUI

/// The phone's Theme page, for the remote: every theme at once, the room
/// behind taking the colour of the one the remote is on, and Black, the
/// theme's colour or Dynamic underneath.
///
/// What is chosen is handed back when the page closes. Every tab is drawn
/// again for a new theme, which is no work to do under a page still open.
struct TVThemeView: View {
    struct Choice: Equatable {
        var hex: String
        var background: LineupBackgroundTheme
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chosen: Choice
    @State private var lookingAt: String?
    @State private var mixingOwn = false
    let onChoose: (Choice) -> Void

    init(_ current: Choice, onChoose: @escaping (Choice) -> Void) {
        _chosen = State(initialValue: current)
        self.onChoose = onChoose
    }

    private var accent: LineupAccent { .accent(forHex: lookingAt ?? chosen.hex) }
    private let columns = Array(repeating: GridItem(.fixed(230), spacing: 34), count: 6)

    /// A theme being looked at is shown as it would be if it were chosen.
    private var ground: Color {
        let background = lookingAt == nil || lookingAt == chosen.hex ? chosen.background : Self.background(chosen.background, withNewColor: true)
        return LineupGrounds.make(background, accent: accent)?.background ?? LineupGrounds.charcoal
    }

    /// A colour chosen while on Dynamic becomes the background too, as on the
    /// phone; Black stays Black.
    private static func background(_ current: LineupBackgroundTheme, withNewColor: Bool) -> LineupBackgroundTheme {
        withNewColor && current == .dynamic ? .tinted : current
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(accent.isPreset ? accent.name : "#\(accent.hex)")
                .font(.inter(48, .bold)).foregroundStyle(.white)
            Text("Choose a theme for every screen.")
                .font(.inter(22, .medium)).foregroundStyle(Color.white.opacity(0.62))
                .padding(.top, 6)

            LazyVGrid(columns: columns, spacing: 26) {
                ForEach(LineupAccent.presets) { theme($0) }
            }
            .frame(width: 1550)
            .padding(.top, 40)
            .focusSection()

            Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1550, height: 1)
                .padding(.vertical, 34)

            Text("Background").font(.inter(24, .semibold)).foregroundStyle(Color.white.opacity(0.92))
            HStack(spacing: 20) {
                ForEach(LineupBackgroundTheme.allCases) { option in
                    TVThemePill(title: option.label(for: .accent(forHex: chosen.hex)),
                                fill: chosen.background == option ? LineupAccent.accent(forHex: chosen.hex) : nil) {
                        chosen.background = option
                    }
                }
                Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 40)
                TVThemePill(title: "Custom Theme", symbol: "paintpalette", fill: nil) { mixingOwn = true }
            }
            .padding(.top, 18)
            .focusSection()
            Text(explanation)
                .font(.inter(20, .medium)).foregroundStyle(Color.white.opacity(0.62))
                .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ground.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: lookingAt)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: chosen)
        .preferredColorScheme(.dark)
        .onExitCommand { finish() }
        .lineupFullScreenCover(isPresented: $mixingOwn) {
            TVAccentPicker(hex: chosen.hex) { choose($0) }
        }
    }

    private var explanation: String {
        switch chosen.background {
        case .black: "Black behind every tab. Press Back when you’re done."
        case .tinted: "The theme’s own color behind every tab. Press Back when you’re done."
        case .dynamic: "Follows the game, channel or title you’re on. Press Back when you’re done."
        }
    }

    private func theme(_ preset: LineupAccent) -> some View {
        TVSelectable(scale: LineupStyle.cardLift, drawsFocusChrome: false, action: { choose(preset.hex) },
                     onFocusChange: { focused in
                         if focused { lookingAt = preset.hex } else if lookingAt == preset.hex { lookingAt = nil }
                     }, requestInitialFocus: preset.hex == chosen.hex) {
            TVThemeTile(accent: preset, chosen: preset.hex == chosen.hex)
        }
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(preset.hex == chosen.hex ? [.isButton, .isSelected] : .isButton)
    }

    private func choose(_ hex: String) {
        if hex != chosen.hex { chosen.background = Self.background(chosen.background, withNewColor: true) }
        chosen.hex = hex
    }

    private func finish() {
        onChoose(chosen)
        dismiss()
    }
}

private struct TVThemeTile: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let accent: LineupAccent
    let chosen: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        VStack(spacing: 12) {
            Image("LineupBrandMark")
                .renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(LinearGradient(colors: [accent.soft, accent.color],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 92, height: 92)
                .frame(width: 150, height: 150)
                .background(accent.themeTileFill, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 32, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(accent.onAccent, accent.color)
                            .offset(x: 9, y: -9)
                    }
                }
                .lineupFocusLayer(focused, in: shape, over: .artwork)
            Text(accent.name).font(.inter(21, .semibold)).lineLimit(1)
                .foregroundStyle(Color.white.opacity(focused || chosen ? 1 : 0.68))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TVThemePill: View {
    let title: String
    var symbol: String? = nil
    let fill: LineupAccent?
    let action: () -> Void

    var body: some View {
        TVSelectable(scale: LineupStyle.controlLift, fillRadius: 32, action: action) {
            HStack(spacing: 12) {
                if let symbol { Image(systemName: symbol).font(.system(size: 22, weight: .semibold)) }
                Text(title).font(.inter(24, .semibold)).lineLimit(1)
            }
            .foregroundStyle(fill?.onAccent ?? Color.white.opacity(0.86))
            .padding(.horizontal, 36).frame(minWidth: 190).frame(height: 64)
            .background(fill?.themePillFill ?? Color.white.opacity(0.09), in: Capsule())
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(fill != nil ? [.isButton, .isSelected] : .isButton)
    }
}
#endif
