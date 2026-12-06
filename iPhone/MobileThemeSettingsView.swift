import SwiftUI
import UIKit

/// Full-screen Theme customizer with a swipeable Lineup icon carousel across
/// all 10 accent presets and a Black / <Accent> / Dynamic background switcher.
struct MobileThemeSettingsView: View {
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    @State private var selectedIndex: Int = 0
    @State private var showingCustomPicker = false
    @Namespace private var segmentNamespace

    private let presets = LineupAccent.presets

    private var activeAccent: LineupAccent {
        LineupAccent.accent(forHex: accentHex)
    }

    private var backgroundMode: LineupBackgroundTheme {
        LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
    }

    var body: some View {
        let accent = activeAccent
        ZStack {
            themeBackdrop(accent: accent)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 24)

                // Swipeable Lineup logo carousel
                TabView(selection: $selectedIndex) {
                    ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                        ThemeIconShowcase(accent: preset)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 224)
                .onChange(of: selectedIndex) { _, newIndex in
                    guard presets.indices.contains(newIndex) else { return }
                    let chosen = presets[newIndex]
                    if accentHex != chosen.hex {
                        accentHex = chosen.hex
                        CloudSettingsSync.shared.localSettingsChanged()
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }

                // Custom page indicator dots
                HStack(spacing: 8) {
                    ForEach(presets.indices, id: \.self) { idx in
                        Circle()
                            .fill(idx == selectedIndex && accent.isPreset
                                  ? Color.white
                                  : Color.white.opacity(0.24))
                            .frame(width: 6.5, height: 6.5)
                            .scaleEffect(idx == selectedIndex && accent.isPreset ? 1.12 : 1.0)
                            .animation(.easeOut(duration: 0.2), value: selectedIndex)
                            .onTapGesture {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    selectedIndex = idx
                                }
                            }
                    }
                }
                .padding(.top, 10)

                // Active theme name & subtitle
                VStack(spacing: 8) {
                    Text(accent.name)
                        .font(.inter(30, .bold))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("Customize the look of your app.")
                        .font(.inter(14.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.58))
                }
                .padding(.top, 20)

                Spacer(minLength: 28)

                // Subtle divider matching reference
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 0.8)
                    .padding(.horizontal, 20)

                // Background mode segmented pill
                VStack(spacing: 14) {
                    Text("Background")
                        .font(.inter(16, .medium))
                        .foregroundStyle(Color.white.opacity(0.92))

                    backgroundSegmentedControl(accent: accent)

                    Button {
                        showingCustomPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "paintpalette")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(accent.isPreset ? "Custom color…" : "Custom color (#\(accent.hex))")
                                .font(.inter(13, .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.74))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)

                    HStack(spacing: 5) {
                        Image(systemName: "icloud")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Syncs across all your devices")
                            .font(.inter(12, .medium))
                    }
                    .foregroundStyle(Color.white.opacity(0.38))
                    .padding(.top, 6)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: accentHex)
        .animation(.easeInOut(duration: 0.24), value: backgroundRaw)
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            if let idx = presets.firstIndex(where: { $0.hex == activeAccent.hex }) {
                selectedIndex = idx
            }
        }
        .lineupSheet(isPresented: $showingCustomPicker) {
            MobileAccentPicker(hex: accentHex) { chosen in
                accentHex = chosen
                if let idx = presets.firstIndex(where: { $0.hex == chosen }) {
                    selectedIndex = idx
                }
            }
        }
    }

    @ViewBuilder
    private func themeBackdrop(accent: LineupAccent) -> some View {
        switch backgroundMode {
        case .black:
            ZStack {
                Color.black
                RadialGradient(
                    colors: [accent.color.opacity(0.22), .clear],
                    center: UnitPoint(x: 0.5, y: 0.36),
                    startRadius: 10,
                    endRadius: 290
                )
            }
        case .tinted:
            ZStack {
                accent.themeGlowEdge
                RadialGradient(
                    colors: [accent.themeGlowCenter, accent.themeGlowEdge.opacity(0.0)],
                    center: UnitPoint(x: 0.5, y: 0.36),
                    startRadius: 10,
                    endRadius: 340
                )
            }
        case .dynamic:
            ZStack {
                accent.dynamicGuideGround
                RadialGradient(
                    colors: [accent.color.opacity(0.24), .clear],
                    center: UnitPoint(x: 0.5, y: 0.36),
                    startRadius: 10,
                    endRadius: 320
                )
            }
        }
    }

    private func backgroundSegmentedControl(accent: LineupAccent) -> some View {
        HStack(spacing: 4) {
            ForEach(LineupBackgroundTheme.allCases) { option in
                let isSelected = option == backgroundMode
                Button {
                    guard backgroundRaw != option.rawValue else { return }
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        backgroundRaw = option.rawValue
                    }
                    CloudSettingsSync.shared.localSettingsChanged()
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text(option.label(for: accent))
                        .font(.inter(14, isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : Color.white.opacity(0.68))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(accent.themePillFill)
                                    .matchedGeometryEffect(id: "themeBackgroundSegment", in: segmentNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.09), in: Capsule())
        .overlay(
            Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.8)
        )
    }
}

/// Centered Lineup app icon squircle tinted in a given accent preset.
private struct ThemeIconShowcase: View {
    let accent: LineupAccent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 42, style: .continuous)
        ZStack {
            // Soft outer halo behind the icon tile
            Circle()
                .fill(accent.color.opacity(0.24))
                .frame(width: 210, height: 210)
                .blur(radius: 36)

            // App icon squircle
            ZStack {
                shape.fill(accent.themeTileFill)
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.08), .clear, Color.black.opacity(0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                Image("LineupBrandMark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(
                        LinearGradient(
                            colors: [accent.soft, accent.color],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 112, height: 112)
                    .shadow(color: accent.color.opacity(0.35), radius: 14, y: 6)
            }
            .frame(width: 176, height: 176)
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared background canvas for Sports and TV Guide that honors the active
/// Black, <Accent>, or Dynamic theme mode.
struct MobileThemeBackdrop: View {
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

extension View {
    /// Hides the iOS 26+ system scroll-edge pockets at the top and bottom so
    /// content flows cleanly behind floating Liquid Glass bars.
    @ViewBuilder
    func mobileHideScrollEdges() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}
