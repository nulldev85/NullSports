import SwiftUI
import AVFoundation
import MediaPlayer

enum MobileLiveTopRightPopover: Equatable {
    case quality
    case brightness
    case volume
}

// MARK: - System Volume & Screen Brightness Bridges

@MainActor
final class MobileSystemVolumeController: ObservableObject {
    @Published private(set) var volume: Double = 0.5
    private var previousNonZeroVolume: Double = 0.5
    private var observation: NSKeyValueObservation?
    private var volumeView: MPVolumeView?
    private weak var volumeSlider: UISlider?

    init() {
        let session = AVAudioSession.sharedInstance()
        let current = Double(session.outputVolume)
        volume = current
        if current > 0.01 { previousNonZeroVolume = current }
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let next = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let clamped = min(max(Double(next), 0), 1)
                if abs(self.volume - clamped) > 0.005 {
                    self.volume = clamped
                    if clamped > 0.01 { self.previousNonZeroVolume = clamped }
                }
            }
        }
        installHiddenVolumeView()
    }

    deinit {
        observation?.invalidate()
    }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        volume = clamped
        if clamped > 0.01 { previousNonZeroVolume = clamped }
        if volumeSlider == nil { installHiddenVolumeView() }
        volumeSlider?.setValue(Float(clamped), animated: false)
        volumeSlider?.sendActions(for: .valueChanged)
    }

    func toggleMute() {
        if volume > 0.01 {
            previousNonZeroVolume = volume
            setVolume(0)
        } else {
            setVolume(max(0.25, previousNonZeroVolume))
        }
    }

    private func installHiddenVolumeView() {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        view.showsVolumeSlider = true
        view.alpha = 0.0001
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) {
            window.addSubview(view)
        }
        volumeView = view
        volumeSlider = view.subviews.first(where: { $0 is UISlider }) as? UISlider
    }

    var speakerSymbol: String {
        if volume <= 0.01 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

@MainActor
final class MobileScreenBrightnessController: ObservableObject {
    @Published private(set) var brightness: Double = 0.5
    private var observer: NSObjectProtocol?

    init() {
        brightness = Double(Self.activeScreen?.brightness ?? 0.5)
        observer = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let screen = Self.activeScreen else { return }
                let next = Double(screen.brightness)
                if abs(self.brightness - next) > 0.005 {
                    self.brightness = next
                }
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func setBrightness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        brightness = clamped
        Self.activeScreen?.brightness = CGFloat(clamped)
    }

    private static var activeScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.screen
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.screen
    }
}

// MARK: - Liquid Glass Capsule Slider

struct MobileLiveGlassSliderCapsule: View {
    let symbol: String
    let value: Double
    let width: CGFloat
    let accessibilityLabel: String
    var onSymbolTap: (() -> Void)? = nil
    let onChange: (Double) -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var dragging = false

    var body: some View {
        HStack(spacing: 10) {
            if let onSymbolTap {
                Button(action: onSymbolTap) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupStyle.mediaText)
                    .frame(width: 22, height: 22)
            }

            GeometryReader { geo in
                let clamped = min(max(value, 0), 1)
                let fillWidth = max(dragging ? 8 : 6, geo.size.width * clamped)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: dragging ? 8 : 6)
                    Capsule()
                        .fill(LineupStyle.highlight)
                        .frame(width: fillWidth, height: dragging ? 8 : 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            if !dragging {
                                dragging = true
                                onEditingChanged(true)
                            }
                            let ratio = geo.size.width > 0 ? Double(gesture.location.x / geo.size.width) : 0
                            onChange(min(max(ratio, 0), 1))
                        }
                        .onEnded { gesture in
                            let ratio = geo.size.width > 0 ? Double(gesture.location.x / geo.size.width) : 0
                            onChange(min(max(ratio, 0), 1))
                            dragging = false
                            onEditingChanged(false)
                        }
                )
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 14)
        .frame(width: width, height: 44)
        .lineupPlayerControlGlass(Capsule())
        .animation(.easeOut(duration: 0.12), value: dragging)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(1, value + 0.1))
            case .decrement: onChange(max(0, value - 0.1))
            @unknown default: break
            }
        }
    }
}

// MARK: - Top-Right Controls Bar

struct MobileLiveTopRightControls: View {
    let isLandscape: Bool
    let qualityLabel: String
    @Binding var activePopover: MobileLiveTopRightPopover?
    @ObservedObject var brightness: MobileScreenBrightnessController
    @ObservedObject var volume: MobileSystemVolumeController
    let onEditingSlider: (Bool) -> Void
    let onInteract: () -> Void

    var body: some View {
        let buttonSize: CGFloat = isLandscape ? 44 : 40
        HStack(spacing: isLandscape ? 8 : 6) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    activePopover = (activePopover == .quality) ? nil : .quality
                }
                onInteract()
            } label: {
                HStack(spacing: 3) {
                    Text(qualityLabel)
                        .font(.system(size: qualityLabel.count > 2 ? 11.5 : 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText.opacity(0.76))
                }
                .padding(.horizontal, isLandscape ? 12 : 10)
                .frame(height: buttonSize)
                .background {
                    if activePopover == .quality {
                        Capsule().fill(Color.white.opacity(0.18))
                    }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(MobilePlayerButtonStyle())
            .lineupPlayerControlGlass(Capsule())
            .accessibilityLabel("Channel quality, \(qualityLabel)")

            if isLandscape {
                MobileLiveGlassSliderCapsule(
                    symbol: "sun.max",
                    value: brightness.brightness,
                    width: 172,
                    accessibilityLabel: "Screen brightness",
                    onChange: { brightness.setBrightness($0) },
                    onEditingChanged: onEditingSlider
                )

                MobileLiveGlassSliderCapsule(
                    symbol: volume.speakerSymbol,
                    value: volume.volume,
                    width: 172,
                    accessibilityLabel: "Volume",
                    onSymbolTap: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        volume.toggleMute()
                        onInteract()
                    },
                    onChange: { volume.setVolume($0) },
                    onEditingChanged: onEditingSlider
                )
            } else {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        activePopover = (activePopover == .brightness) ? nil : .brightness
                    }
                    onInteract()
                } label: {
                    Image(systemName: "sun.max")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .frame(width: buttonSize, height: buttonSize)
                        .background {
                            if activePopover == .brightness {
                                Circle().fill(Color.white.opacity(0.18))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(MobilePlayerButtonStyle())
                .lineupPlayerControlGlass(Circle())
                .accessibilityLabel("Screen brightness")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        activePopover = (activePopover == .volume) ? nil : .volume
                    }
                    onInteract()
                } label: {
                    Image(systemName: volume.speakerSymbol)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .frame(width: buttonSize, height: buttonSize)
                        .background {
                            if activePopover == .volume {
                                Circle().fill(Color.white.opacity(0.18))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(MobilePlayerButtonStyle())
                .lineupPlayerControlGlass(Circle())
                .accessibilityLabel("Volume")
            }
        }
    }
}

// MARK: - Quality Switcher Popover (All Connected Playlists)

struct MobileLiveQualityPopover: View {
    let versions: [SportsLibrary.ChannelQualityVersion]
    @Binding var autoSwitchOnFreeze: Bool
    let onSelectVersion: (SportsLibrary.ChannelQualityVersion) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(versions) { version in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if !version.isCurrent {
                                onSelectVersion(version)
                            }
                            onDismiss()
                        } label: {
                            HStack(alignment: .center, spacing: 14) {
                                Group {
                                    if version.isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(LineupStyle.mediaText)
                                    } else if version.hasCatchUp {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(LineupStyle.mediaText.opacity(0.88))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(width: 22, height: 22)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(version.stream.name)
                                        .font(.inter(.body, .bold))
                                        .foregroundStyle(LineupStyle.mediaText)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    if !version.subtitleLine.isEmpty {
                                        Text(version.subtitleLine)
                                            .font(.inter(.caption, .medium))
                                            .foregroundStyle(LineupStyle.mediaText.opacity(0.72))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 270)

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(height: 1)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                autoSwitchOnFreeze.toggle()
            } label: {
                HStack(spacing: 12) {
                    Text("Switch version if\nit freezes")
                        .font(.inter(.subheadline, .semibold))
                        .foregroundStyle(LineupStyle.mediaText)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: autoSwitchOnFreeze ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(autoSwitchOnFreeze ? LineupStyle.highlight : LineupStyle.mediaText.opacity(0.45))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .frame(width: 288)
        .lineupPlayerPanelGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.38), radius: 22, y: 12)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(LineupStyle.mediaText)
        .transition(.scale(scale: 0.94, anchor: .top).combined(with: .opacity))
    }
}
