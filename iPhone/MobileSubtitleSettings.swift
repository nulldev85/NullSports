import SwiftUI

struct MobileSubtitleSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var controller: MobilePlaybackController
    @State private var choosingLanguage = false
    @State private var choosingSize = false
    @AppStorage(PlaybackSettingsStore.subtitleStyleModeKey) private var styleModeRaw = PlaybackSettingsStore.SubtitleStyleMode.system.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleFontKey) private var fontRaw = PlaybackSettingsStore.SubtitleFont.default.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleTextColorKey) private var colorRaw = PlaybackSettingsStore.SubtitleColor.white.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleBackgroundStyleKey) private var backgroundRaw = PlaybackSettingsStore.SubtitleBackground.semiTransparent.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleEdgeKey) private var edgeRaw = PlaybackSettingsStore.SubtitleEdge.shadow.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleBoldKey) private var subtitleBold = false

    private var isCustomStyle: Bool {
        PlaybackSettingsStore.SubtitleStyleMode(rawValue: styleModeRaw) == .custom
    }

    private var previewFont: Font {
        let size = 18 * controller.subtitlePreferences.scale
        let weight: Font.Weight = (isCustomStyle && subtitleBold) ? .bold : .semibold
        guard isCustomStyle else { return .system(size: size, weight: weight) }
        switch PlaybackSettingsStore.SubtitleFont(rawValue: fontRaw) ?? .default {
        case .default: return .system(size: size, weight: weight)
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        case .serif: return .system(size: size, weight: weight, design: .serif)
        case .monospaced: return .system(size: size, weight: weight, design: .monospaced)
        }
    }

    private var previewColor: Color {
        guard isCustomStyle else { return .white }
        switch PlaybackSettingsStore.SubtitleColor(rawValue: colorRaw) ?? .white {
        case .white: return .white
        case .yellow: return Color(red: 1.0, green: 0.90, blue: 0.25)
        case .cyan: return Color(red: 0.25, green: 0.92, blue: 1.0)
        case .green: return Color(red: 0.35, green: 0.96, blue: 0.45)
        }
    }

    private var previewBackground: Color {
        if isCustomStyle {
            switch PlaybackSettingsStore.SubtitleBackground(rawValue: backgroundRaw) ?? .semiTransparent {
            case .none: return .clear
            case .semiTransparent: return Color.black.opacity(0.72)
            case .solid: return .black
            }
        }
        return controller.subtitlePreferences.background ? Color.black.opacity(0.8) : .clear
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                LineupIconTile(symbol: "captions.bubble", size: 32)
                Text("Subtitle Settings").font(.inter(.title3, .bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44).background(LineupPresentationStyle.row, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Close subtitle settings")
            }
            ScrollView {
                VStack(spacing: 16) {
                    Text("This is how your subtitles will look.")
                        .font(previewFont)
                        .multilineTextAlignment(.center).foregroundStyle(previewColor).padding(10)
                        .shadow(color: (!isCustomStyle || edgeRaw != PlaybackSettingsStore.SubtitleEdge.none.rawValue) ? .black : .clear,
                                radius: 2, y: 1.5)
                        .background(previewBackground, in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, minHeight: 96)
                        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 18))
                    VStack(spacing: 0) {
                        choice("Preferred Language", value: controller.subtitlePreferences.languageName) { choosingLanguage = true }
                        Divider()
                        choice("Text Size", value: controller.subtitlePreferences.sizeName) { choosingSize = true }
                        Divider()
                        Toggle("Text Background", isOn: Binding(get: {
                            isCustomStyle ? (backgroundRaw != PlaybackSettingsStore.SubtitleBackground.none.rawValue) : controller.subtitlePreferences.background
                        }, set: { value in
                            if isCustomStyle {
                                backgroundRaw = value
                                    ? PlaybackSettingsStore.SubtitleBackground.semiTransparent.rawValue
                                    : PlaybackSettingsStore.SubtitleBackground.none.rawValue
                            }
                            var preferences = controller.subtitlePreferences; preferences.background = value
                            controller.setSubtitlePreferences(preferences)
                        })).tint(LineupStyle.highlight).padding(14)
                    }.font(.inter(.body, .semibold)).background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 18))
                    Text("Your preferred language is used when starting the next video and for online subtitle search.")
                        .font(.inter(.caption)).foregroundStyle(LineupPresentationStyle.secondary)
                    VStack(spacing: 12) {
                        Text("Subtitle Timing").font(.inter(.headline))
                        HStack {
                            timingButton("Earlier", symbol: "minus", amount: -0.25)
                            Spacer()
                            Text(String(format: "%+.2f s", controller.subtitleDelaySeconds))
                                .font(.inter(.headline).monospacedDigit()).accessibilityIdentifier("SubtitleDelayValue")
                            Spacer()
                            timingButton("Later", symbol: "plus", amount: 0.25)
                        }
                        Button("Reset Timing") { controller.setSubtitleDelay(0) }.lineupFlatButton()
                            .disabled(controller.subtitleDelaySeconds == 0)
                        Text("Earlier or later by 0.25 seconds. Resets for each video.")
                            .font(.inter(.caption)).foregroundStyle(LineupPresentationStyle.secondary)
                    }.padding(14).background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 18))
                    PlaybackEngineText("Text appearance applies in this player. Image-based captions and Picture in Picture can use their own appearance.", style: .caption)
                        .font(.inter(.caption)).foregroundStyle(LineupPresentationStyle.secondary)
                    if controller.engine == .aether {
                        Text("Timing adjustments apply in the main player; native Picture in Picture uses the original timing.")
                            .font(.inter(.caption)).foregroundStyle(LineupPresentationStyle.secondary)
                    }
                }
            }
        }.padding(18).foregroundStyle(LineupPresentationStyle.text).background(LineupPresentationStyle.ground.ignoresSafeArea())
            .presentationDetents([.large]).presentationDragIndicator(.visible)
            .lineupChoices("Preferred Language", symbol: "globe", isPresented: $choosingLanguage) {
                MobileSubtitlePreferences.languages.map { code, name in
                    MobileMenuItem(name, id: "language-" + code, isSelected: controller.subtitlePreferences.language == code) {
                        var preferences = controller.subtitlePreferences; preferences.language = code
                        controller.setSubtitlePreferences(preferences)
                    }
                }
            }
            .lineupChoices("Text Size", symbol: "textformat.size", isPresented: $choosingSize) {
                MobileSubtitlePreferences.sizes.map { scale, name in
                    MobileMenuItem(name, isSelected: controller.subtitlePreferences.scale == scale) {
                        var preferences = controller.subtitlePreferences; preferences.scale = scale
                        controller.setSubtitlePreferences(preferences)
                    }
                }
            }
    }
    private func choice(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack { Text(title); Spacer(); Text(value).foregroundStyle(LineupPresentationStyle.secondary); Image(systemName: "chevron.right") }.padding(14) }
            .buttonStyle(.plain)
    }
    private func timingButton(_ title: String, symbol: String, amount: Double) -> some View {
        Button { controller.setSubtitleDelay(controller.subtitleDelaySeconds + amount) } label: {
            Label(title, systemImage: symbol).font(.inter(.subheadline, .semibold)).padding(10)
                .background(LineupPresentationStyle.row, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityLabel("Subtitles " + title.lowercased() + " by a quarter second")
    }
}
