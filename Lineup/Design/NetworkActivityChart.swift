import Charts
import SwiftUI

/// Network Activity's live graph: requests in each of the last sixty
/// seconds as a smooth line over a soft fill in the accent colour, a glowing
/// dot on now, and faint guides behind. The same on the phone and the
/// television, sized for each.
struct NetworkActivityChart: View {
    let perSecond: [Int]
    var lineWidth: CGFloat = 2.5
    var dotSize: CGFloat = 9
    var labelSize: CGFloat = 11

    private var accent: Color { LineupStyle.highlight }

    var body: some View {
        let values = perSecond.map(Double.init)
        let peak = max(values.max() ?? 0, 4)
        VStack(spacing: labelSize * 0.6) {
            Chart {
                ForEach(Array(values.enumerated()), id: \.offset) { second, value in
                    AreaMark(x: .value("Second", second),
                             yStart: .value("Floor", 0.0),
                             yEnd: .value("Requests", value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [accent.opacity(0.42), accent.opacity(0.12), accent.opacity(0)],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Second", second), y: .value("Requests", value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(accent)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
                if let now = values.indices.last {
                    PointMark(x: .value("Second", now), y: .value("Requests", values[now]))
                        .symbol {
                            Circle()
                                .fill(accent)
                                .frame(width: dotSize, height: dotSize)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: dotSize * 0.18))
                                .shadow(color: accent.opacity(0.9), radius: dotSize * 0.8)
                        }
                }
            }
            .chartXScale(domain: 0...Double(max(values.count - 1, 1)))
            .chartYScale(domain: 0...(peak * 1.18))
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, peak / 2, peak]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                        .foregroundStyle(Color.white.opacity(0.09))
                }
            }
            .chartLegend(.hidden)
            .animation(.easeOut(duration: 0.4), value: perSecond)

            HStack {
                Text("60s ago")
                Spacer()
                Text("now")
            }
            .font(.inter(labelSize, .medium))
            .monospacedDigit()
            .foregroundStyle(LineupStyle.secondary.opacity(0.8))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Requests per second over the last minute")
        .accessibilityValue("\(perSecond.last ?? 0) in the last second, peak \(perSecond.max() ?? 0)")
    }
}
