import SwiftUI

enum MobileLiveToolKind: String, CaseIterable, Identifiable {
    case audio
    case subtitles
    case aspect
    case engine
    case sleep

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .aspect: "aspectratio"
        case .engine: "gearshape.2"
        case .sleep: "moon.stars"
        }
    }

    var title: String {
        switch self {
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .aspect: "Aspect Ratio"
        case .engine: "Player Engine"
        case .sleep: "Sleep Timer"
        }
    }
}

enum MobileLiveSleepOption: String, CaseIterable, Identifiable, Hashable {
    case endOfProgram
    case minutes60
    case minutes45
    case minutes30
    case minutes15
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .endOfProgram: "At the end of\nthe program"
        case .minutes60: "60 minutes"
        case .minutes45: "45 minutes"
        case .minutes30: "30 minutes"
        case .minutes15: "15 minutes"
        case .off: "Off"
        }
    }

    var shortLabel: String? {
        switch self {
        case .endOfProgram: "Program end"
        case .minutes60: "60m"
        case .minutes45: "45m"
        case .minutes30: "30m"
        case .minutes15: "15m"
        case .off: nil
        }
    }

    func fireDate(programEnd: Date?) -> Date? {
        switch self {
        case .endOfProgram:
            guard let programEnd, programEnd > Date() else { return nil }
            return programEnd
        case .minutes60: return Date().addingTimeInterval(60 * 60)
        case .minutes45: return Date().addingTimeInterval(45 * 60)
        case .minutes30: return Date().addingTimeInterval(30 * 60)
        case .minutes15: return Date().addingTimeInterval(15 * 60)
        case .off: return nil
        }
    }
}

// MARK: - Bottom-Right Liquid Glass Toolbar

struct MobileLiveRightToolbar: View {
    let isLandscape: Bool
    @Binding var activeTool: MobileLiveToolKind?
    @Binding var showToolsMenu: Bool
    let sleepActive: Bool
    let onInteract: () -> Void

    var body: some View {
        if isLandscape {
            HStack(spacing: 2) {
                ForEach(MobileLiveToolKind.allCases) { tool in
                    let isSelected = activeTool == tool
                    let symbol = (tool == .sleep && sleepActive) ? "moon.stars.fill" : tool.symbol
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showToolsMenu = false
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            activeTool = (activeTool == tool) ? nil : tool
                        }
                        onInteract()
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(iconColor(for: tool, selected: isSelected))
                            .frame(width: 42, height: 42)
                            .background {
                                if isSelected {
                                    Circle().fill(Color.white.opacity(0.18))
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(MobilePlayerButtonStyle())
                    .accessibilityLabel(tool.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .lineupPlayerControlGlass(Capsule())
        } else {
            let open = showToolsMenu || activeTool != nil
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    if open {
                        showToolsMenu = false
                        activeTool = nil
                    } else {
                        showToolsMenu = true
                    }
                }
                onInteract()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(sleepActive ? LineupStyle.highlight : LineupStyle.mediaText)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(MobilePlayerButtonStyle())
            .lineupPlayerControlGlass(Circle())
            .accessibilityLabel("Player options")
        }
    }

    private func iconColor(for tool: MobileLiveToolKind, selected: Bool) -> Color {
        if selected { return LineupStyle.mediaText }
        if tool == .sleep && sleepActive { return LineupStyle.highlight }
        return LineupStyle.mediaText.opacity(0.92)
    }
}

// MARK: - Floating Liquid Glass Popover Card

struct MobileLiveToolPopover: View {
    @ObservedObject var controller: MobilePlaybackController
    @Binding var activeTool: MobileLiveToolKind?
    @Binding var showToolsMenu: Bool
    let programEnd: Date?
    @Binding var sleepOption: MobileLiveSleepOption
    let onOpenSubtitleAppearance: () -> Void
    let onSelectSleep: (MobileLiveSleepOption) -> Void
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if let tool = activeTool {
                switch tool {
                case .audio: audioContent
                case .subtitles: subtitlesContent
                case .aspect: aspectContent
                case .engine: engineContent
                case .sleep: sleepContent
                }
            } else if showToolsMenu {
                portraitMenuContent
            }
        }
        .frame(width: 248)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.42))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(LineupStyle.mediaText)
        .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
    }

    // MARK: - 1. Audio Popover

    private var audioContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) {
                Button {
                    guard controller.audioDelaySeconds != 0 else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.setAudioDelay(0)
                } label: {
                    Text("Audio delay: \(formattedDelay(controller.audioDelaySeconds))")
                        .font(.inter(.subheadline, .medium))
                        .foregroundStyle(LineupStyle.mediaText.opacity(0.74))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityHint(controller.audioDelaySeconds == 0 ? "" : "Tap to reset audio delay to zero")

                HStack(spacing: 0) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        controller.setAudioDelay(controller.audioDelaySeconds - 0.1)
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MobilePlayerButtonStyle())
                    .accessibilityLabel("Decrease audio delay")

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        controller.setAudioDelay(controller.audioDelaySeconds + 0.1)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MobilePlayerButtonStyle())
                    .accessibilityLabel("Increase audio delay")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 10)

            popoverDivider

            if controller.audioTracks.isEmpty {
                let fallbackLabel = audioFallbackLabel
                HStack(spacing: 12) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 18)
                    Text(fallbackLabel)
                        .font(.inter(.body, .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(controller.audioTracks) { track in
                            let selected = track.id == controller.selectedAudioID
                                || (controller.selectedAudioID == nil && track.id == controller.audioTracks.first?.id)
                            popoverRow(title: track.title, selected: selected) {
                                controller.selectAudioTrack(track)
                                onDismiss()
                            }
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
        }
    }

    private var audioFallbackLabel: String {
        if let codec = controller.mediaInfo.audioCodec?.lowercased(), !codec.isEmpty {
            return "Default (\(codec))"
        }
        return "Default"
    }

    private func formattedDelay(_ seconds: Double) -> String {
        let rounded = (seconds * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "0 s" }
        let sign = rounded > 0 ? "+" : ""
        return String(format: "%@%.1f s", sign, rounded)
    }

    // MARK: - 2. Subtitles Popover

    private var subtitlesContent: some View {
        let nonOffTracks = controller.subtitleTracks.filter { $0.id != PlaybackSubtitleTrack.off.id }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDismiss()
                onOpenSubtitleAppearance()
            } label: {
                HStack(spacing: 12) {
                    Text("Aa")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .frame(width: 24, alignment: .leading)
                    Text("Subtitle\nappearance")
                        .font(.inter(.body, .medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LineupStyle.mediaText.opacity(0.65))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            popoverDivider

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(nonOffTracks) { track in
                        popoverRow(title: track.title, selected: controller.selectedSubtitleID == track.id) {
                            controller.selectSubtitle(track)
                            onDismiss()
                        }
                    }
                    popoverRow(
                        title: PlaybackSubtitleTrack.off.title,
                        selected: controller.selectedSubtitleID == PlaybackSubtitleTrack.off.id
                    ) {
                        controller.selectSubtitle(.off)
                        onDismiss()
                    }
                }
            }
            .frame(maxHeight: 200)
        }
    }

    // MARK: - 3. Aspect Ratio Popover

    private var aspectContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MobileVideoAspectMode.allCases) { mode in
                popoverRow(title: mode.title, selected: controller.videoAspectMode == mode) {
                    controller.setVideoAspectMode(mode)
                    onDismiss()
                }
            }
        }
    }

    // MARK: - 4. Engine Popover

    private var engineContent: some View {
        // Order matches the reference popover (MPV above Aether).
        let engines: [MobileStreamEngine] = [.mpv, .aether]
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(engines) { candidate in
                popoverRow(title: candidate.title, selected: controller.engine == candidate) {
                    controller.switchEngine(to: candidate)
                    onDismiss()
                }
            }
        }
    }

    // MARK: - 5. Sleep Timer Popover

    private var sleepContent: some View {
        let canEndWithProgram = (programEnd ?? .distantPast) > Date()
        let options = MobileLiveSleepOption.allCases.filter { option in
            option != .endOfProgram || canEndWithProgram
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(options) { option in
                popoverRow(title: option.title, selected: sleepOption == option) {
                    onSelectSleep(option)
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Portrait Overflow (•••) Menu

    private var portraitMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MobileLiveToolKind.allCases) { tool in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        showToolsMenu = false
                        activeTool = tool
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: (tool == .sleep && sleepOption != .off) ? "moon.stars.fill" : tool.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(tool == .sleep && sleepOption != .off ? LineupStyle.highlight : LineupStyle.mediaText)
                            .frame(width: 22)
                        Text(tool.title)
                            .font(.inter(.body, .medium))
                        Spacer(minLength: 6)
                        if let summary = summaryText(for: tool) {
                            Text(summary)
                                .font(.inter(.caption, .medium))
                                .foregroundStyle(LineupStyle.mediaText.opacity(0.65))
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LineupStyle.mediaText.opacity(0.5))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func summaryText(for tool: MobileLiveToolKind) -> String? {
        switch tool {
        case .audio:
            return controller.audioDelaySeconds == 0 ? nil : formattedDelay(controller.audioDelaySeconds)
        case .subtitles:
            return controller.selectedSubtitleID == PlaybackSubtitleTrack.off.id ? nil : controller.selectedSubtitleTitle
        case .aspect:
            return controller.videoAspectMode == .original ? nil : controller.videoAspectMode.title
        case .engine:
            return controller.engine == .aether ? "Aether" : "MPV"
        case .sleep:
            return sleepOption.shortLabel
        }
    }

    // MARK: - Shared Helpers

    private var popoverDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(height: 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
    }

    private func popoverRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .opacity(selected ? 1 : 0)
                    .frame(width: 18)
                Text(title)
                    .font(.inter(.body, selected ? .semibold : .medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
