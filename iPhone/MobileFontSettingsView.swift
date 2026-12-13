import SwiftUI
import UIKit

/// Appearance › Font picker on iPhone with a live sports-card typography preview
/// and each option rendered in its own real typeface.
struct MobileFontSettingsView: View {
    @AppStorage(LineupFontChoice.storageKey) private var fontRaw = LineupFontChoice.sfRounded.rawValue
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex

    private var activeChoice: LineupFontChoice {
        LineupFontChoice(rawValue: fontRaw) ?? .sfRounded
    }

    private var accentColor: Color {
        LineupAccent.accent(forHex: accentHex).color
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                livePreviewCard(for: activeChoice)

                VStack(spacing: 10) {
                    ForEach(LineupFontChoice.allCases) { choice in
                        let selected = choice == activeChoice
                        Button {
                            guard fontRaw != choice.rawValue else { return }
                            fontRaw = choice.rawValue
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(choice.title)
                                        .font(choice.font(size: 17, weight: .bold, digits: false))
                                        .foregroundStyle(.white)
                                    Text(choice.subtitle)
                                        .font(choice.font(size: 12.5, weight: .regular, digits: false))
                                        .foregroundStyle(Color.white.opacity(0.62))
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack(spacing: 10) {
                                        Text("LAL 108 – 104 BOS")
                                            .font(choice.font(size: 12, weight: .bold, digits: true))
                                            .foregroundStyle(Color.white.opacity(0.86))
                                        Text("Q4 · 01:42")
                                            .font(choice.font(size: 11.5, weight: .semibold, digits: true))
                                            .foregroundStyle(accentColor)
                                    }
                                    .padding(.top, 3)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(selected ? accentColor : Color.white.opacity(0.24))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                selected ? accentColor.opacity(0.14) : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(
                                        selected ? accentColor.opacity(0.65) : Color.white.opacity(0.10),
                                        lineWidth: selected ? 1.4 : 0.8
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 36)
        }
        .background { MobileThemeBackdrop().ignoresSafeArea() }
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func livePreviewCard(for choice: LineupFontChoice) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PREVIEW · NFL")
                    .font(choice.font(size: 11, weight: .bold, digits: true))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.72))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(LineupStyle.liveDot).frame(width: 6, height: 6)
                    Text("Q3 · 04:12")
                        .font(choice.font(size: 11.5, weight: .bold, digits: true))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color.black.opacity(0.36), in: Capsule())
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Seattle Seahawks")
                        .font(choice.font(size: 16, weight: .bold, digits: false))
                        .foregroundStyle(.white)
                    Text("Dallas Cowboys")
                        .font(choice.font(size: 16, weight: .bold, digits: false))
                        .foregroundStyle(Color.white.opacity(0.76))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("24")
                        .font(choice.font(size: 18, weight: .bold, digits: true))
                        .foregroundStyle(.white)
                    Text("17")
                        .font(choice.font(size: 18, weight: .bold, digits: true))
                        .foregroundStyle(Color.white.opacity(0.76))
                }
            }

            HStack(spacing: 8) {
                Text("ESPN 4K")
                    .font(choice.font(size: 11, weight: .bold, digits: true))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.white.opacity(0.14), in: Capsule())
                Text("Lumen Field · 5:15 PM")
                    .font(choice.font(size: 12, weight: .medium, digits: false))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
            }
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.16, blue: 0.34),
                    Color(red: 0.07, green: 0.11, blue: 0.22)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }
}
