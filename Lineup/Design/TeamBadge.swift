import SwiftUI

/// A team's badge, lit by its own silhouette.
///
/// The badge used to sit on a pale disc. Almost no team mark is round — they
/// are shields, wordmarks, animals, letters — so most of that disc was empty
/// light around the artwork, and a ring of blank white read as a sticker
/// pasted onto the card rather than part of it. It did nothing for the badge
/// it was supposedly helping.
///
/// The light is the badge's own shape now. The artwork masks a pale fill and a
/// blur spreads that fill a little past its edges, so what is lit is the mark
/// and a soft rim around it and nothing else. A dark navy shield still reads
/// on a near-black row, which is the only thing the disc was ever for.
///
/// The blur scales with the badge, because a rim sized for a 58-point crest
/// swallows a 28-point one.
struct TeamBadge: View {
    let url: String
    let fallback: String
    /// The badge's drawn size. The rim is derived from it.
    var size: CGFloat
    /// A rim just wide enough to keep a dark badge off a dark row, where a
    /// visible glow would be the loudest thing on the screen.
    var tight = false
    /// Keep that rim on the television too, for the few badges of a row that
    /// stays still. Everywhere else there it costs more than it shows.
    var rimOnTelevision = false

    private var inset: CGFloat { tight ? max(1, size * 0.05) : max(2, size * 0.09) }
    private var rim: CGFloat { tight ? max(0.8, size * 0.035) : max(2, size * 0.1) }

    var body: some View {
        LineupArtView(url: URL(string: url), width: size) { loaded in
            if let image = loaded {
                let art = image.resizable().scaledToFit().padding(inset)
                // The halo is two blurred copies of the badge, and a blur is an
                // offscreen pass the compositor redoes whenever what is under
                // it changes. On the phone, where these scroll past in lists,
                // the three layers are flattened once and that one picture is
                // what moves.
                //
                // The television flattens it too now. I left it alone there on
                // the theory that a focused card grows and a flattened picture
                // grows by stretching -- true, but the stretch is a 34-point
                // badge at 1.06, which is two points, and the cost is four
                // blurred layers on every badge of every card. A grid of
                // seventy games carries three hundred of them, recomposited
                // whenever anything moves. Two points of softening on the one
                // badge being looked at is the cheaper side of that trade.
                #if os(tvOS)
                // On the television, the mark alone. Each glow was a blur
                // and an offscreen pass made the moment a card scrolled into
                // view, two to a game, and a row of cards arriving at once
                // was enough of them to hold up the frame.
                if rimOnTelevision { art.background { halo(art) }.drawingGroup() } else { art }
                #else
                art.background { halo(art) }.drawingGroup()
                #endif
            } else {
                Text(fallback)
                    .font(.inter(max(7, size * 0.3), .black))
                    .foregroundStyle(LineupStyle.lightPurple.opacity(0.7))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        }
        .transaction { $0.animation = nil }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Two passes of the same blurred silhouette. One alone is too faint to
    /// carry a dark badge, and blurring further only spreads the rim wider
    /// rather than making it brighter.
    private func halo(_ art: some View) -> some View {
        ZStack {
            LineupStyle.logoPlate.mask { art.blur(radius: rim) }
            if !tight { LineupStyle.logoPlate.mask { art.blur(radius: rim) } }
        }
        .opacity(tight ? 0.75 : 0.9)
    }
}
