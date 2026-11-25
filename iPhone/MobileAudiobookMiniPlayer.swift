import SwiftUI

/// Persistent floating Audiobook Mini-Player bar displayed above Lineup's bottom
/// tab bar whenever an audiobook is loaded and the full-screen player is minimized.
struct MobileAudiobookMiniPlayer: View {
    @Environment(MobileAudiobookPlayer.self) private var injectedPlayer: MobileAudiobookPlayer?
    let liquidGlass: Bool

    private var player: MobileAudiobookPlayer { injectedPlayer ?? .shared }

    var body: some View {
        if let book = player.book {
            VStack(spacing: 0) {
                // Hairline progress bar across top edge
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.10))
                        Rectangle()
                            .fill(LineupStyle.highlight)
                            .frame(width: max(0, min(geo.size.width, geo.size.width * player.bookProgress)))
                    }
                }
                .frame(height: 2.5)

                HStack(spacing: 11) {
                    MobileAudiobookCoverImage(url: book.posterURL, pixels: 140)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(book.title)
                            .font(.inter(14, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(subtitle(for: book))
                            .font(.inter(12, .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.skipBackward()
                        } label: {
                            Image(systemName: "gobackward.15")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Skip Back")

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.togglePlayPause()
                        } label: {
                            ZStack {
                                if player.isLoading && !player.isPlaying {
                                    ProgressView().tint(.white).scaleEffect(0.8)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 17, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 36, height: 36)
                            .background(LineupStyle.highlight, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying ? "Pause Audiobook" : "Play Audiobook")

                        Button {
                            player.close()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Audiobook Player")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.115, blue: 0.145).opacity(liquidGlass ? 0.88 : 0.96))
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture {
                withAnimation(.smooth(duration: 0.28)) {
                    player.isExpanded = true
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func subtitle(for book: SiloAudiobookDetail) -> String {
        if let chapter = player.currentChapter {
            return chapter.title
        }
        if !book.authorLine.isEmpty {
            return book.authorLine
        }
        return SiloAudiobookTimeline.formatRemaining(player.bookRemainingSeconds, rate: player.rate)
    }
}
