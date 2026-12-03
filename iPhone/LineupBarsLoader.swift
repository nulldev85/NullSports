import SwiftUI

/// Animated three-bar Lineup brand mark used while a live stream is loading,
/// buffering, or reconnecting. Sweeps a smooth luminous wave upward through
/// the three slanted bars in the app's chosen accent color (`LineupStyle.highlight`).
struct LineupBarsLoader: View {
    var size: CGFloat = 32
    var tint: Color = LineupStyle.highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            // Smooth 1.25s upward wave cycle across bottom -> middle -> top bar.
            let cycle = (t / 1.25).truncatingRemainder(dividingBy: 1.0)
            bars(phase: cycle)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Loading")
    }

    private func bars(phase: Double) -> some View {
        let barHeight = size * 0.22
        let spacing = size * 0.10
        let slant = size * 0.16

        // Bar specs from top (shortest) to bottom (widest), left edge aligned
        // along the same forward slant diagonal as `LineupBrandMark`.
        let specs: [(index: Int, widthRatio: CGFloat, leftShift: CGFloat)] = [
            (2, 0.48, slant * 1.40), // Top bar
            (1, 0.74, slant * 0.70), // Middle bar
            (0, 1.00, 0.0)           // Bottom bar
        ]

        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(specs, id: \.index) { spec in
                let intensity = barIntensity(barIndex: spec.index, phase: phase)
                SlantedBarShape(slant: slant * 0.65, cornerRadius: barHeight * 0.28)
                    .fill(tint.opacity(0.22 + 0.78 * intensity))
                    .shadow(color: tint.opacity(0.45 * intensity), radius: 5 * intensity)
                    .frame(width: size * spec.widthRatio, height: barHeight)
                    .scaleEffect(reduceMotion ? 1.0 : (0.96 + 0.05 * intensity), anchor: .leading)
                    .offset(x: spec.leftShift - slant * 0.15)
            }
        }
        .frame(width: size, height: size, alignment: .center)
    }

    /// Returns 0...1 brightness for `barIndex` (0 = bottom, 1 = middle, 2 = top).
    private func barIntensity(barIndex: Int, phase: Double) -> Double {
        let center = Double(barIndex) * 0.24 + 0.18
        var distance = abs(phase - center)
        distance = min(distance, 1.0 - distance)
        let width = 0.26
        guard distance < width else { return 0 }
        let normalized = distance / width
        return 0.5 * (1.0 + cos(normalized * .pi))
    }
}

/// Forward-slanted rounded parallelogram matching Lineup's three-bar mark.
private struct SlantedBarShape: Shape {
    let slant: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let s = min(slant, rect.width * 0.35)
        let r = min(cornerRadius, rect.height * 0.45)

        let topLeft = CGPoint(x: rect.minX + s, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX - s, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)

        var path = Path()
        path.move(to: CGPoint(x: topLeft.x + r, y: topLeft.y))
        path.addLine(to: CGPoint(x: topRight.x - r, y: topRight.y))
        path.addQuadCurve(to: CGPoint(x: topRight.x - s * 0.18, y: topRight.y + r), control: topRight)
        path.addLine(to: CGPoint(x: bottomRight.x + s * 0.18, y: bottomRight.y - r))
        path.addQuadCurve(to: CGPoint(x: bottomRight.x - r, y: bottomRight.y), control: bottomRight)
        path.addLine(to: CGPoint(x: bottomLeft.x + r, y: bottomLeft.y))
        path.addQuadCurve(to: CGPoint(x: bottomLeft.x + s * 0.18, y: bottomLeft.y - r), control: bottomLeft)
        path.addLine(to: CGPoint(x: topLeft.x - s * 0.18, y: topLeft.y + r))
        path.addQuadCurve(to: CGPoint(x: topLeft.x + r, y: topLeft.y), control: topLeft)
        path.closeSubpath()
        return path
    }
}
