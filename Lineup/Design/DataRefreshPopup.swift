import SwiftUI

/// "Refreshing Data", the step under way and how far through the whole
/// refresh it is -- in words and on the app's progress bar -- in a panel at
/// the top of the screen while the app brings
/// its channels, guide and matches up to date. It takes no touches and no
/// focus, and leaves on its own once the refresh has said 100%.
struct DataRefreshPopup: View {
    @EnvironmentObject private var progress: DataRefreshProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let status = progress.status {
                DataRefreshCapsule(status: status, fraction: progress.fraction)
                    .transition(reduceMotion ? .opacity
                                : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.18),
                   value: progress.status == nil)
        .allowsHitTesting(false)
    }
}

struct DataRefreshCapsule: View {
    let status: DataRefreshProgress.Status
    let fraction: Double

    private var detail: String {
        status.completed ? status.detail : "\(status.step.title) · \(Int((min(1, max(0, fraction)) * 100).rounded(.down)))%"
    }

    private var accessibilityDetail: String {
        #if os(iOS)
        detail
        #else
        status.detail
        #endif
    }

    var body: some View {
        #if os(iOS)
        iosToast
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Refreshing Data")
            .accessibilityValue(accessibilityDetail)
            .accessibilityAddTraits(.updatesFrequently)
        #else
        tvToast
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Refreshing Data")
            .accessibilityValue(accessibilityDetail)
            .accessibilityAddTraits(.updatesFrequently)
        #endif
    }

    #if !os(iOS)
    private var tvToast: some View {
        let clamped = min(1, max(0, fraction))
        let percent = status.completed ? 100 : Int((clamped * 100).rounded(.down))
        let accent = status.completed
            ? Color(red: 0.18, green: 0.80, blue: 0.44)
            : LineupStyle.highlight
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return VStack(spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.20))
                        .frame(width: 40, height: 40)
                    Image(systemName: status.completed ? "checkmark" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 17, weight: .black, design: .rounded))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(status.completed ? "Guide Up to Date" : "Refreshing Data")
                        .font(.inter(19, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(status.completed ? "Ready to watch" : status.step.title)
                        .font(.inter(16, .medium))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                Text("\(percent)%")
                    .font(.interDigits(17, .heavy))
                    .foregroundStyle(status.completed ? accent : Color.white.opacity(0.94))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(accent.opacity(status.completed ? 0.20 : 0.15), in: Capsule())
                    .fixedSize()
            }

            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.85), accent],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .frame(width: max(10, bar.size.width * clamped))
                }
            }
            .frame(height: 5)
            .animation(.easeOut(duration: 0.26), value: clamped)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(width: 360)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color(red: 0.065, green: 0.07, blue: 0.095).opacity(0.86))
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.24), Color.white.opacity(0.08)],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: 1.2
            )
        )
        .shadow(color: .black.opacity(0.55), radius: 26, y: 12)
    }
    #endif

    #if os(iOS)
    private var iosToast: some View {
        let clamped = min(1, max(0, fraction))
        let percent = status.completed ? 100 : Int((clamped * 100).rounded(.down))
        let accent = status.completed
            ? Color(red: 0.18, green: 0.80, blue: 0.44)
            : LineupStyle.highlight
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.18))
                        .frame(width: 28, height: 28)
                    if status.completed {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .black, design: .rounded))
                            .foregroundStyle(accent)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(accent)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(status.completed ? "Guide Up to Date" : "Refreshing Data")
                        .font(.inter(12.5, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(status.completed ? "Ready to watch" : status.step.title)
                        .font(.inter(11, .medium))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                Text("\(percent)%")
                    .font(.interDigits(12, .heavy))
                    .foregroundStyle(status.completed ? accent : Color.white.opacity(0.92))
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(accent.opacity(status.completed ? 0.18 : 0.14), in: Capsule())
                    .contentTransition(.numericText())
            }

            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.11))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.85), accent],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, bar.size.width * clamped))
                }
            }
            .frame(height: 3.5)
            .animation(.easeOut(duration: 0.22), value: clamped)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .frame(width: 256)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color(red: 0.065, green: 0.07, blue: 0.095).opacity(0.84))
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.07)],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: 0.9
            )
        )
        .shadow(color: .black.opacity(0.48), radius: 18, y: 8)
    }
    #endif
}
