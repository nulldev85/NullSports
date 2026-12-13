import SwiftUI
import UIKit
import Observation

/// Temporarily disables the fullscreen pull-down-to-dismiss gesture whenever a
/// scrollable player popover or drawer (e.g. Quality switcher, Info/Matches)
/// is open so scrolling back up to the top never closes the video.
@Observable
@MainActor
final class MobileDismissSuspension {
    static let shared = MobileDismissSuspension()
    var isSuspended = false
}

enum MobileDismissPolicy {
    static func shouldDismiss(x: CGFloat, y: CGFloat, projectedY: CGFloat) -> Bool {
        y > 24 && y > abs(x) * 1.3 && (y > 110 || projectedY > 230)
    }
}

struct MobileDismissGesture: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGFloat = 0
    @State private var completing = false
    @State private var exitOffset: CGFloat = 0
    /// How big the dismissed content is, so pull-to-dismiss stays in the center
    /// band and never fights the left/right brightness & volume edge swipes.
    @State private var containerSize: CGSize = .zero
    let enabled: Bool
    /// Called the moment the exit is committed, before anything moves, so a
    /// live picture can be stilled first.
    var onBeginExit: () -> Void = {}
    let onDismiss: () -> Void

    private func isInCenterDismissBand(_ startX: CGFloat) -> Bool {
        guard containerSize.width > 0 else { return true }
        return startX > containerSize.width * 0.36 && startX < containerSize.width * 0.64
    }

    func body(content: Content) -> some View {
        // A locked screen or an open scrollable popover/drawer can't be pulled closed.
        let enabled = self.enabled && !MobileScreenLock.shared.isLocked && !MobileDismissSuspension.shared.isSuspended
        return content
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { containerSize = $0 }
            .offset(y: reduceMotion ? 0 : (completing ? exitOffset : drag))
            .scaleEffect(reduceMotion ? 1 : 1 - min((completing ? exitOffset : drag) / 1800, 0.08))
            .opacity(reduceMotion ? 1 : 1 - min((completing ? exitOffset : drag) / 1200, 0.25))
            .animation(completing || reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: drag == 0)
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .updating($drag) { value, state, _ in
                        guard enabled,
                              isInCenterDismissBand(value.startLocation.x),
                              value.translation.height > abs(value.translation.width) * 1.3 else { return }
                        state = max(0, value.translation.height)
                    }
                    .onEnded { value in
                        guard enabled, !completing,
                              isInCenterDismissBand(value.startLocation.x),
                              MobileDismissPolicy.shouldDismiss(x: value.translation.width, y: value.translation.height,
                                                               projectedY: value.predictedEndTranslation.height) else { return }
                        if reduceMotion { onDismiss(); return }
                        // Finish from the release position before tearing down VLC.
                        // The video stays alive during the outgoing movement --
                        // as a still, so it travels with the frame rather than
                        // trailing it.
                        onBeginExit()
                        exitOffset = max(0, value.translation.height)
                        completing = true
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.22)) {
                                exitOffset = containerSize.height > 0 ? containerSize.height : 1000
                            } completion: {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { onDismiss() }
                                completing = false
                                exitOffset = 0
                            }
                        }
                    }, including: enabled ? .all : .subviews
            )
            .accessibilityAction(.escape) { if enabled { onDismiss() } }
            .onChange(of: enabled) { _, active in
                if !active { completing = false; exitOffset = 0 }
            }
    }
}
