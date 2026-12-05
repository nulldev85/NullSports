#if os(tvOS)
import SwiftUI
import UIKit
import LineupAetherPlayback
import LineupMPVPlayback

struct TVPlaybackLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private var sections: [String] {
        let combined = AetherPlaybackSession.openSourceNotices() + "\n\n" + MPVPlaybackSession.openSourceNotices()
        let raw = combined
            .components(separatedBy: "\n\n────────────────────────\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Split very long license blocks into scrollable chunks so tvOS focus can
        // step all the way through them smoothly.
        var chunks: [String] = []
        for block in raw {
            let paragraphs = block.components(separatedBy: "\n\n")
            var current = ""
            for paragraph in paragraphs {
                if !current.isEmpty && current.count + paragraph.count > 900 {
                    chunks.append(current)
                    current = paragraph
                } else {
                    current = current.isEmpty ? paragraph : (current + "\n\n" + paragraph)
                }
            }
            if !current.isEmpty { chunks.append(current) }
        }
        return chunks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Playback acknowledgements").font(.inter(36, .bold))
                    PlaybackEngineText("AetherEngine \(PlaybackEngineVersions.aether), MPVKit (LGPL), and their decoder libraries", size: 21)
                        .font(.inter(21)).foregroundStyle(LineupPresentationStyle.secondary)
                }
                Spacer(minLength: 20)
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: 24, action: { dismiss() }, requestInitialFocus: true) {
                    Label("Back", systemImage: "chevron.left")
                        .font(.inter(22, .semibold))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, chunk in
                        TVLicenseChunkCard(text: chunk)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(40)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, 100).padding(.vertical, 50)
        .background(LineupPresentationStyle.ground)
        .focusSection()
        .onExitCommand { dismiss() }
    }
}

private struct TVLicenseChunkCard: View {
    let text: String
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: {}) {
            Text(text)
                .font(.inter(21, .regular))
                .foregroundStyle(LineupPresentationStyle.text.opacity(focused ? 1.0 : 0.86))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .background(Color.white.opacity(focused ? 0.12 : 0.05),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(focused ? 0.45 : 0.08), lineWidth: focused ? 2 : 1)
                )
        }
        .lineupFlatButton()
        .focused($focused)
    }
}
#endif
