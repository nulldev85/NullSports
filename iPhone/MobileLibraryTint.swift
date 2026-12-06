import Observation
import SwiftUI

/// The Library tab's page colour: the colour of what is being looked at.
///
/// The Library's own page takes it from the title its hero is showing; a
/// title's page from that title's artwork; every other page in the tab from
/// the page it was opened from. Kept apart from any screen's own state, so a
/// new colour repaints only the layers drawn in it, never the shelves.
@MainActor @Observable
final class MobileLibraryTint {
    private(set) var color: Color?
    /// Whether this page has settled on a colour of its own yet.
    private var settled = false
    /// The colour of the page this one was opened from, shown until it has
    /// one of its own, so a page never opens on the plain ground first.
    @ObservationIgnored weak var opener: MobileLibraryTint?

    /// What the page shows now.
    var shown: Color? { settled ? color : (opener?.shown ?? color) }

    /// Blends to a new colour over the hero's own crossfade, so the page and
    /// the picture change together.
    func show(_ tint: Color?, animation: Animation? = .easeInOut(duration: 0.75)) {
        guard !settled || tint != color else { return }
        withAnimation(animation) {
            settled = true
            color = tint
        }
    }
}

/// The page colour itself, filling whatever it is put behind.
struct MobileLibraryTintFill: View {
    let tint: MobileLibraryTint?
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex

    var body: some View {
        let mode = LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
        switch mode {
        case .black:
            Rectangle().fill(Color.black)
        case .tinted:
            Rectangle().fill(LineupAccent.accent(forHex: accentHex).tintedGround)
        case .dynamic:
            Rectangle().fill(tint?.shown ?? LineupStyle.background)
        }
    }
}

private struct MobileLibraryTintKey: EnvironmentKey {
    static let defaultValue: MobileLibraryTint? = nil
}

extension EnvironmentValues {
    /// The Library tab's page colour; nil anywhere else in the app.
    var mobileLibraryTint: MobileLibraryTint? {
        get { self[MobileLibraryTintKey.self] }
        set { self[MobileLibraryTintKey.self] = newValue }
    }
}

extension View {
    /// The page's ground: in the Library tab, the colour of what is being
    /// looked at; anywhere else, the plain ground every page has.
    func mobileLibraryGround() -> some View {
        modifier(MobileLibraryGround())
    }

    /// A title's page: its own colour, from its artwork, for it and every
    /// page opened from it. Only in the Library tab.
    func mobileLibraryTint(from artwork: URL?, title: String) -> some View {
        modifier(MobileTitleTint(artwork: artwork, title: title))
    }
}

private struct MobileLibraryGround: ViewModifier {
    @Environment(\.mobileLibraryTint) private var tint

    func body(content: Content) -> some View {
        content.background { MobileLibraryPageGround(tint: tint).ignoresSafeArea() }
    }
}

/// The colour across a whole page, deepening down the lower half of the
/// screen rather than one flat fill.
private struct MobileLibraryPageGround: View {
    let tint: MobileLibraryTint?
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundRaw = LineupBackgroundTheme.dynamic.rawValue

    var body: some View {
        let mode = LineupBackgroundTheme(rawValue: backgroundRaw) ?? .dynamic
        MobileLibraryTintFill(tint: tint)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                       .init(color: .black.opacity(mode == .tinted ? 0.22 : 0.3), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    // Black is already pure black; plain dynamic ground is dark enough already.
                    .opacity(mode == .black || (mode == .dynamic && tint?.shown == nil) ? 0 : 1)
            }
    }
}

private struct MobileTitleTint: ViewModifier {
    let artwork: URL?
    /// The title's library key: its colour may be known already from the
    /// hero, which opens the page in it with no blend at all.
    let title: String
    @Environment(\.mobileLibraryTint) private var opener
    @State private var own = MobileLibraryTint()

    func body(content: Content) -> some View {
        if let opener {
            // Not observed, so naming the opener doesn't redraw the page.
            let _ = (own.opener = opener)
            content
                .environment(\.mobileLibraryTint, own)
                .onAppear {
                    // The colour the hero found for this title, so a title
                    // is the same colour on its slide and on its page.
                    if let known = MobileArtworkTint.known(title: title) ?? MobileArtworkTint.known(artwork) {
                        own.show(known, animation: nil)
                    }
                }
                .task(id: artwork) {
                    // Without a picture yet, the opener's colour stays.
                    guard let artwork, MobileArtworkTint.known(title: title) == nil else { return }
                    let colour = await MobileArtworkTint.tint(artwork)
                    guard !Task.isCancelled else { return }
                    MobileArtworkTint.remember(colour, title: title)
                    own.show(colour)
                }
        } else {
            content
        }
    }
}

/// The page's colour where it is drawn, for a picture to fade into.
struct MobileLibraryGroundColor: View {
    @Environment(\.mobileLibraryTint) private var tint

    var body: some View {
        MobileLibraryTintFill(tint: tint)
    }
}
