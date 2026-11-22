import SwiftUI

/// Compact micro-pills displaying playback-verified live channel quality
/// (`4K60`, `1080p60`, `HDR`, `5.1`), shared across iPhone and Apple TV.
struct ChannelQualityBadges: View {
    let quality: VerifiedChannelQuality
    var limit: Int = 2
    #if os(tvOS)
    var fontSize: CGFloat = 12
    #else
    var fontSize: CGFloat = 9
    #endif

    var body: some View {
        let pills = quality.badges(limit: limit)
        if !pills.isEmpty {
            HStack(spacing: badgeSpacing) {
                ForEach(pills, id: \.self) { label in
                    let tint = Self.tint(for: label)
                    Text(label)
                        .font(.inter(fontSize, .heavy)).tracking(0.35)
                        .foregroundStyle(tint ?? Color.white.opacity(0.88))
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .background((tint ?? Color.white).opacity(tint == nil ? 0.10 : 0.16), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder((tint ?? Color.white).opacity(tint == nil ? 0.16 : 0.36), lineWidth: 0.7)
                        )
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(quality.accessibilitySummary)
        }
    }

    #if os(tvOS)
    private var badgeSpacing: CGFloat { 6 }
    private var horizontalPadding: CGFloat { 9 }
    private var verticalPadding: CGFloat { 3.5 }
    #else
    private var badgeSpacing: CGFloat { 4 }
    private var horizontalPadding: CGFloat { 6 }
    private var verticalPadding: CGFloat { 2 }
    #endif

    private static func tint(for label: String) -> Color? {
        if label.hasPrefix("4K") { return Color(red: 0.98, green: 0.76, blue: 0.22) }
        if label == "DV" || label.hasPrefix("HDR") || label == "HLG" {
            return Color(red: 0.76, green: 0.56, blue: 1.0)
        }
        if label.hasSuffix("60") || label.hasSuffix("50") || label.hasSuffix("120") {
            return Color(red: 0.30, green: 0.80, blue: 0.98)
        }
        return nil
    }
}
