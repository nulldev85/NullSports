import SwiftUI
import AVKit

// MARK: - Native AirPlay Route Picker Button

struct MobileLiveAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = UIColor(LineupStyle.highlight)
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = .white
        uiView.activeTintColor = UIColor(LineupStyle.highlight)
    }
}

// MARK: - Top-Left Controls (Close + PiP / Multiview / AirPlay Capsule)

struct MobileLiveTopLeftControls: View {
    @ObservedObject var controller: MobilePlaybackController
    var compact: Bool = false
    let onClose: () -> Void
    let onStartMultiview: (() -> Void)?
    let onInteract: () -> Void

    var body: some View {
        let buttonSize: CGFloat = compact ? 40 : 44
        let itemWidth: CGFloat = compact ? 36 : 42
        HStack(spacing: compact ? 6 : 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: compact ? 16 : 17, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.mediaText)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(Circle())
            }
            .buttonStyle(MobilePlayerButtonStyle())
            .lineupPlayerControlGlass(Circle())
            .accessibilityLabel("Close player")

            HStack(spacing: compact ? 0 : 2) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onInteract()
                    controller.togglePictureInPicture()
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: compact ? 15 : 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .frame(width: itemWidth, height: buttonSize)
                        .contentShape(Circle())
                }
                .buttonStyle(MobilePlayerButtonStyle())
                .disabled(!controller.canOfferPictureInPicture)
                .opacity(controller.canOfferPictureInPicture ? 1 : 0.4)
                .accessibilityLabel("Picture in Picture")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onInteract()
                    onStartMultiview?()
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: compact ? 15 : 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.mediaText)
                        .frame(width: itemWidth, height: buttonSize)
                        .contentShape(Circle())
                }
                .buttonStyle(MobilePlayerButtonStyle())
                .disabled(onStartMultiview == nil)
                .opacity(onStartMultiview == nil ? 0.4 : 1)
                .accessibilityLabel("Multiview")

                MobileLiveAirPlayButton()
                    .frame(width: itemWidth, height: buttonSize)
                    .accessibilityLabel("AirPlay")
            }
            .padding(.horizontal, compact ? 4 : 6)
            .frame(height: buttonSize)
            .lineupPlayerControlGlass(Capsule())
        }
    }
}

// MARK: - Floating Multiview Picker Mini-Player

/// Floating live mini-player shown at the bottom-right while the viewer picks
/// a second channel for Multiview. Tapping the box returns straight to the
/// full-screen player; tapping another channel in the guide launches Multiview.
struct MobileLiveMultiviewMiniPlayer: View {
    @ObservedObject var controller: MobilePlaybackController
    let stream: XtreamStream
    let program: CurrentProgram?
    let onReturnToPlayer: () -> Void
    let onClose: () -> Void

    @State private var isMuted: Bool = false

    var body: some View {
        ZStack {
            MobileVideoSurface(controller: controller)
                .background(.black)

            // Subtle bottom gradient so channel/program text stays legible.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
            }
            .allowsHitTesting(false)

            // Tapping the live mini-player box returns straight to full-screen.
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onReturnToPlayer()
                }
                .accessibilityLabel("Return to \(stream.name) player")

            VStack {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close mini player")
                }
                .padding(.top, 4)
                .padding(.trailing, 4)

                Spacer(minLength: 0)

                HStack(alignment: .bottom, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(stream.name)
                            .font(.inter(12.5, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let title = program?.title, !title.isEmpty {
                            Text(title)
                                .font(.inter(11, .medium))
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(1)
                        }
                    }
                    .allowsHitTesting(false)

                    Spacer(minLength: 4)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let next = !controller.audioMuted
                        controller.audioMuted = next
                        isMuted = next
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isMuted ? "Unmute" : "Mute")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 7)
            }
        }
        .frame(width: 214, height: 126)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
        .onAppear { isMuted = controller.audioMuted }
        .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
    }
}
