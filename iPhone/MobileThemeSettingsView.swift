import SwiftUI
import UIKit

/// Full-screen Theme customizer with a swipeable Lineup icon carousel across
/// all 10 accent presets and a Black / <Accent> / Dynamic background switcher.
struct MobileThemeSettingsView: View {
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    @AppStorage(LineupHolidayTheme.enabledKey) private var christmasEnabled = false
    @AppStorage(LineupHolidayTheme.snowfallKey) private var christmasSnowfall = true
    @State private var selectedIndex: Int = 0
    @State private var showingCustomPicker = false
    @Namespace private var segmentNamespace

    private let presets = LineupAccent.presets

    private var activeAccent: LineupAccent {
        LineupAccent.accent(forHex: accentHex)
    }

    /// The theme currently being previewed in the horizontal carousel.
    private var previewAccent: LineupAccent {
        if presets.indices.contains(selectedIndex) {
            return presets[selectedIndex]
        }
        return activeAccent
    }

    private var isPreviewApplied: Bool {
        !christmasEnabled && previewAccent.hex == activeAccent.hex
    }

    private var backgroundMode: LineupBackgroundTheme {
        LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
    }

    var body: some View {
        let accent = previewAccent
        ZStack {
            themeBackdrop(accent: accent)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 20)

                // Swipeable Lineup logo carousel — swiping previews freely without
                // overwriting your active theme until you tap Apply.
                TabView(selection: $selectedIndex) {
                    ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                        ThemeIconShowcase(accent: preset)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 216)
                .onChange(of: selectedIndex) { _, _ in
                    UISelectionFeedbackGenerator().selectionChanged()
                }

                // Custom page indicator dots
                HStack(spacing: 8) {
                    ForEach(presets.indices, id: \.self) { idx in
                        Circle()
                            .fill(idx == selectedIndex
                                  ? Color.white
                                  : Color.white.opacity(0.24))
                            .frame(width: 6.5, height: 6.5)
                            .scaleEffect(idx == selectedIndex ? 1.12 : 1.0)
                            .animation(.easeOut(duration: 0.2), value: selectedIndex)
                            .onTapGesture {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    selectedIndex = idx
                                }
                            }
                    }
                }
                .padding(.top, 10)

                // Previewed theme name & subtitle
                VStack(spacing: 8) {
                    Text(accent.name)
                        .font(.inter(30, .bold))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("Customize the look of your app.")
                        .font(.inter(14.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.58))
                }
                .padding(.top, 18)

                // Explicit Apply button so swiping previews safely and applying switches
                // all tabs (including Library) to this theme cleanly.
                Button {
                    applyTheme(accent)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isPreviewApplied ? "checkmark.circle.fill" : "paintbrush.fill")
                            .font(.system(size: 15, weight: .bold))
                        Text(isPreviewApplied ? "Active Theme" : "Apply \(accent.name)")
                            .font(.inter(15, .bold))
                    }
                    .foregroundStyle(isPreviewApplied ? Color.white.opacity(0.86) : accent.onAccent)
                    .padding(.horizontal, 24)
                    .frame(height: 42)
                    .background(
                        isPreviewApplied ? Color.white.opacity(0.14) : accent.themePillFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(Color.white.opacity(isPreviewApplied ? 0.20 : 0.14), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isPreviewApplied)
                .padding(.top, 16)

                Spacer(minLength: 20)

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

                    christmasHolidayCard

                    Button {
                        showingCustomPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "paintpalette")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(activeAccent.isPreset ? "Custom Theme…" : "Custom Theme (#\(activeAccent.hex))")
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
        .animation(.easeInOut(duration: 0.28), value: selectedIndex)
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
                if christmasEnabled {
                    UserDefaults.standard.set(false, forKey: LineupHolidayTheme.enabledKey)
                }
                accentHex = chosen
                if backgroundMode == .dynamic {
                    backgroundRaw = LineupBackgroundTheme.tinted.rawValue
                }
                CloudSettingsSync.shared.localSettingsChanged()
                if let idx = presets.firstIndex(where: { $0.hex == chosen }) {
                    selectedIndex = idx
                }
            }
        }
    }

    private func applyTheme(_ chosen: LineupAccent) {
        if christmasEnabled {
            UserDefaults.standard.set(false, forKey: LineupHolidayTheme.enabledKey)
        }
        accentHex = chosen.hex
        // Selecting a solid color theme switches away from Dynamic artwork mode
        // so Library immediately reflects the chosen theme color too (while Black
        // stays Black if the user explicitly chose Black).
        if backgroundMode == .dynamic {
            backgroundRaw = LineupBackgroundTheme.tinted.rawValue
        }
        CloudSettingsSync.shared.localSettingsChanged()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private var christmasHolidayCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LineupHolidayTheme.evergreenGround)
                    Image(systemName: "snowflake")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(LineupHolidayTheme.gold)
                }
                .frame(width: 36, height: 36)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(LineupHolidayTheme.gold.opacity(0.45), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Christmas Theme")
                        .font(.inter(15, .bold))
                        .foregroundStyle(.white)
                    Text("Evergreen canvas, crimson & gold accents")
                        .font(.inter(11.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.62))
                }

                Spacer(minLength: 8)

                Toggle("Christmas Theme", isOn: Binding(
                    get: { christmasEnabled },
                    set: { next in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            LineupHolidayTheme.setEnabled(next)
                        }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                ))
                .labelsHidden()
                .tint(LineupHolidayTheme.crimson)
            }

            if christmasEnabled {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.7)
                HStack {
                    Label("Falling Snow", systemImage: "snow")
                        .font(.inter(13.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                    Spacer()
                    Toggle("Falling Snow", isOn: $christmasSnowfall)
                        .labelsHidden()
                        .tint(LineupHolidayTheme.gold)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            christmasEnabled
                ? LineupHolidayTheme.evergreenGround.opacity(0.85)
                : Color.white.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    christmasEnabled ? LineupHolidayTheme.gold.opacity(0.45) : Color.white.opacity(0.10),
                    lineWidth: 1
                )
        )
        .overlay(alignment: .top) {
            if christmasEnabled {
                LineupChristmasLightsString(bulbCount: 10, swagDepth: 4.5, bulbScale: 0.78)
                    .padding(.horizontal, 12)
                    .offset(y: -3)
            }
        }
    }

    @ViewBuilder
    private func themeBackdrop(accent: LineupAccent) -> some View {
        if christmasEnabled && backgroundMode != .black {
            LineupChristmasBackdrop()
        } else {
            switch backgroundMode {
            case .black:
                Color.black
            case .tinted:
                accent.tintedGround
            case .dynamic:
                accent.dynamicGuideGround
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
                        .foregroundStyle(isSelected ? accent.onAccent : Color.white.opacity(0.68))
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

/// Shared background canvas for Sports, TV Guide, and Search that honors
/// Black, <Theme>, Dynamic, and the opt-in Christmas theme.
struct MobileThemeBackdrop: View {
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
