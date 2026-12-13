import SwiftUI
import UIKit

// MARK: - Sleep Timer

enum MobilePlayerSleepPreset: Equatable, Hashable {
    case off
    case minutes(Int)
    case endOfVideo

    var title: String {
        switch self {
        case .off: "Off"
        case .minutes(let m): "\(m) minutes"
        case .endOfVideo: "End of video"
        }
    }

    static var standardPresets: [MobilePlayerSleepPreset] {
        [.minutes(15), .minutes(30), .minutes(45), .minutes(60), .minutes(90)]
    }
}

@MainActor
final class MobilePlayerSleepTimer: ObservableObject {
    @Published private(set) var preset: MobilePlayerSleepPreset = .off
    @Published private(set) var remainingSeconds: Int?
    @Published private(set) var didExpireNotice = false

    private var timerTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    var isActive: Bool { preset != .off }

    var shortBadgeText: String? {
        switch preset {
        case .off:
            return nil
        case .endOfVideo:
            return "End"
        case .minutes:
            guard let secs = remainingSeconds else { return nil }
            let mins = max(1, Int(ceil(Double(secs) / 60.0)))
            if secs < 60 { return "\(secs)s" }
            return "\(mins)m"
        }
    }

    func select(_ next: MobilePlayerSleepPreset, onExpire: @escaping @MainActor () -> Void) {
        cancel()
        preset = next
        switch next {
        case .off:
            remainingSeconds = nil
        case .endOfVideo:
            remainingSeconds = nil
        case .minutes(let mins):
            let total = max(1, mins * 60)
            let deadline = Date().addingTimeInterval(TimeInterval(total))
            remainingSeconds = total
            timerTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    let left = Int(ceil(deadline.timeIntervalSinceNow))
                    if left <= 0 {
                        self.preset = .off
                        self.remainingSeconds = nil
                        self.timerTask = nil
                        self.showExpiredNotice()
                        onExpire()
                        return
                    }
                    self.remainingSeconds = left
                }
            }
        }
    }

    func cancel() {
        timerTask?.cancel()
        timerTask = nil
        preset = .off
        remainingSeconds = nil
    }

    private func showExpiredNotice() {
        noticeTask?.cancel()
        didExpireNotice = true
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.didExpireNotice = false
        }
    }

    deinit {
        timerTask?.cancel()
        noticeTask?.cancel()
    }
}

// MARK: - Sleep Timer Top-Bar Menu Button

struct MobilePlayerSleepTimerButton: View {
    @ObservedObject var timer: MobilePlayerSleepTimer
    let allowsEndOfVideo: Bool
    let onInteract: () -> Void
    let onExpire: @MainActor () -> Void

    var body: some View {
        Menu {
            if timer.isActive {
                Button(role: .destructive) {
                    onInteract()
                    timer.cancel()
                } label: {
                    Label("Turn Off Sleep Timer", systemImage: "xmark.circle")
                }
                Divider()
            }
            ForEach(MobilePlayerSleepPreset.standardPresets, id: \.self) { option in
                Button {
                    onInteract()
                    timer.select(option, onExpire: onExpire)
                } label: {
                    if timer.preset == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            if allowsEndOfVideo {
                Button {
                    onInteract()
                    timer.select(.endOfVideo, onExpire: onExpire)
                } label: {
                    if timer.preset == .endOfVideo {
                        Label(MobilePlayerSleepPreset.endOfVideo.title, systemImage: "checkmark")
                    } else {
                        Text(MobilePlayerSleepPreset.endOfVideo.title)
                    }
                }
            }
        } label: {
            if let badge = timer.shortBadgeText {
                HStack(spacing: 5) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                    Text(badge)
                        .font(.interDigits(12, .heavy))
                }
                .foregroundStyle(LineupStyle.onHighlight)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(LineupStyle.highlight, in: Capsule())
            } else {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupStyle.mediaText)
                    .frame(width: 44, height: 44)
                    .lineupPlayerControlGlass(Circle())
            }
        }
        .accessibilityLabel(timer.isActive ? "Sleep Timer: \(timer.shortBadgeText ?? "On")" : "Sleep Timer")
    }
}

// MARK: - Pro Edge Gestures (Brightness, Volume & Hold-to-2x Speed)

struct MobilePlayerProGestureBackdrop: View {
    @ObservedObject var brightnessController: MobileScreenBrightnessController
    @ObservedObject var volumeController: MobileSystemVolumeController
    let enabled: Bool
    let allowsSpeedBoost: Bool
    let onTap: () -> Void
    var onSpeedBoostChanged: ((Bool) -> Void)? = nil

    private enum EdgeDragMode {
        case brightness
        case volume
    }

    @State private var dragMode: EdgeDragMode?
    @State private var dragStartValue: Double = 0.5
    @State private var hudMode: EdgeDragMode?
    @State private var hudHideTask: Task<Void, Never>?
    @State private var speedBoostActive = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !speedBoostActive else { return }
                        onTap()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 10, coordinateSpace: .local)
                            .onChanged { value in
                                guard enabled, !MobileScreenLock.shared.isLocked, !speedBoostActive else { return }
                                if dragMode == nil {
                                    // Require predominantly vertical drag near left or right edge
                                    // so center vertical dismiss & horizontal scrubbing stay untouched.
                                    let dx = abs(value.translation.width)
                                    let dy = abs(value.translation.height)
                                    guard dy > dx * 1.3 else { return }
                                    let x = value.startLocation.x
                                    let width = max(geo.size.width, 1)
                                    if x <= width * 0.36 {
                                        dragMode = .brightness
                                        dragStartValue = brightnessController.brightness
                                    } else if x >= width * 0.64 {
                                        dragMode = .volume
                                        dragStartValue = volumeController.volume
                                    } else {
                                        return
                                    }
                                    MobileDismissSuspension.shared.isSuspended = true
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }

                                guard let mode = dragMode else { return }
                                let travel = max(min(geo.size.height * 0.55, 240), 140)
                                let delta = Double(-value.translation.height / travel)
                                let next = min(max(dragStartValue + delta, 0), 1)
                                switch mode {
                                case .brightness:
                                    brightnessController.setBrightness(next)
                                case .volume:
                                    volumeController.setVolume(next)
                                }
                                showHUD(mode)
                            }
                            .onEnded { _ in
                                if dragMode != nil {
                                    MobileDismissSuspension.shared.isSuspended = false
                                }
                                dragMode = nil
                                scheduleHUDHide()
                            }
                    )
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.35, maximumDistance: 12)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                guard enabled, allowsSpeedBoost, !MobileScreenLock.shared.isLocked, dragMode == nil else { return }
                                switch value {
                                case .second(true, _):
                                    if !speedBoostActive {
                                        speedBoostActive = true
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                        onSpeedBoostChanged?(true)
                                    }
                                default:
                                    break
                                }
                            }
                            .onEnded { _ in
                                endSpeedBoostIfNeeded()
                            }
                    )
                    .accessibilityLabel("Video. Tap to show playback controls")

                // Floating Brightness / Volume HUD pill
                if let hudMode {
                    VStack {
                        edgeHUD(for: hudMode)
                            .padding(.top, 56)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                // Floating 2x Speed pill while holding
                if speedBoostActive {
                    VStack {
                        HStack(spacing: 7) {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text("2× Speed")
                                .font(.inter(13.5, .heavy))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .lineupPlayerPanelGlass(Capsule())
                        .padding(.top, 56)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: hudMode != nil)
            .animation(.easeOut(duration: 0.14), value: speedBoostActive)
        }
        .ignoresSafeArea()
        .onDisappear {
            hudHideTask?.cancel()
            if dragMode != nil {
                dragMode = nil
                MobileDismissSuspension.shared.isSuspended = false
            }
            endSpeedBoostIfNeeded()
        }
    }

    private func edgeHUD(for mode: EdgeDragMode) -> some View {
        let value = mode == .brightness ? brightnessController.brightness : volumeController.volume
        let symbol = mode == .brightness
            ? (value < 0.35 ? "sun.min.fill" : "sun.max.fill")
            : volumeController.speakerSymbol
        let percent = Int((min(max(value, 0), 1) * 100).rounded())

        return HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 112, height: 6)
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(6, 112 * min(max(value, 0), 1)), height: 6)
            }

            Text("\(percent)%")
                .font(.interDigits(12.5, .bold))
                .foregroundStyle(Color.white.opacity(0.90))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .lineupPlayerPanelGlass(Capsule())
    }

    private func showHUD(_ mode: EdgeDragMode) {
        hudHideTask?.cancel()
        hudMode = mode
    }

    private func scheduleHUDHide() {
        hudHideTask?.cancel()
        hudHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            hudMode = nil
        }
    }

    private func endSpeedBoostIfNeeded() {
        guard speedBoostActive else { return }
        speedBoostActive = false
        onSpeedBoostChanged?(false)
    }
}
