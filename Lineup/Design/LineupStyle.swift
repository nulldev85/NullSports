import SwiftUI

/// One colour per league, so a theme decides the whole set rather than each
/// league carrying a literal that was picked against one background.
fileprivate struct LeagueColors {
    let football: Color
    let college: Color
    let basketball: Color
    let hockey: Color
    let baseball: Color
    let combat: Color
    let tennis: Color
}

fileprivate struct LineupPalette {
    let accent: Color
    let background: Color
    let surface: Color
    let raised: Color
    let sidebar: Color
    let selected: Color
    let focused: Color
    let warning: Color
    /// The theme's own colour, as opposed to its text tint. Live borders, the
    /// active chip, the line down the guide -- anything meant to be the
    /// sharpest thing on screen reads from here.
    let highlight: Color
    /// The same colour, lighter. A fill that covers area cannot be the sharp
    /// one: at the strength a mark wants, a wash across half of every cell in
    /// the guide reads as the ground having changed colour. Lighter and it
    /// reads as fill, which is what it is.
    let highlightSoft: Color
    let selectionBorder: Color
    let positive: Color
    /// A team badge arrives as artwork drawn for a light background, so a pale
    /// rim is thrown behind its own silhouette to keep a dark crest legible.
    /// Which pale is the theme's call.
    let logoPlate: Color
    /// Dividers and card edges. Derived from the text tint in both themes, but
    /// at its own weight: how far a hairline has to carry depends on how dark
    /// the ground under it is.
    let line: Color
    let leagues: LeagueColors
}

fileprivate extension LineupPalette {
    /// The phone's only look. It was one of four themes, Signal, and the one
    /// the app opened in; the others are gone, and with them the setting.
    // Charcoal and broadcast red: a charcoal ground with surfaces that
    // climb clear of it, white type, and one red carrying every live and
    // active state in the app. It is the
    // red of the on-air dot, so the marks that say "active" and the
    // ones that say "live" are one colour rather than two that clash;
    // this was an electric blue, the only blue left in the app.
    //
    // White is the whole light-grey tier as well. Secondary text here
    // is the accent at reduced opacity, which is how the app has
    // always drawn it, and white at two thirds is a light grey -- so
    // the four colours asked for are four, not five.
    static let phone = LineupPalette(
        // Neutral greys, not cool ones. These leaned towards blue by a
        // dozen levels and more, which is invisible in a swatch and
        // reads as navy on a television -- most sets run a cool picture
        // and a dark grey with any blue in it is where that shows. The
        // colour in this theme is the accent's job and nothing else's.
        // The reference app's Settings, measured: a dark grey ground, cards a
        // step lighter, and a step lighter again for what is chosen, pressed
        // or in focus. Nothing in the app sits on black but a picture.
        accent: rgb(0xFFFFFF), background: rgb(0x1C1C1E), surface: rgb(0x2C2C2E),
        raised: rgb(0x2C2C2E), sidebar: rgb(0x232325), selected: rgb(0x3A3A3C),
        // Focus is a step up in the same grey. It used to lean towards
        // the accent, which is a good idea on paper and another source
        // of navy in a room; the accent's border and glow around a
        // focused thing say it far more clearly than its fill ever did.
        focused: rgb(0x3A3A3C), warning: rgb(0xFFB224),
        highlight: rgb(0xFF3347), highlightSoft: rgb(0xFF8A95),
        selectionBorder: rgb(0xFF3347),
        positive: rgb(0x3DDC84), logoPlate: rgb(0xEDF1F6),
        // On a card this lands on the panel's own divider grey, #404043.
        line: rgb(0xFFFFFF).opacity(0.09),
        // A league chip in the accent's own colour reads as the app
        // talking rather than as the league it stands for. Combat's is
        // the deeper red of its own posters, not the accent's.
        leagues: LeagueColors(
            football: rgb(0x8B5CF6), college: rgb(0x00C2A8), basketball: rgb(0xFF6A1F),
            hockey: rgb(0xE14D8A), baseball: rgb(0x3DDC84), combat: rgb(0xD20A0A),
            tennis: rgb(0xC9DC3A)
        )
    )
}

private func rgb(_ value: UInt32) -> Color {
    Color(
        red: Double((value >> 16) & 0xFF) / 255,
        green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}

/// The panels: a dark grey ground with cards a step lighter, big soft corners,
/// and a header inside each card -- an icon and a heavy rounded caption in
/// light grey, over a hairline. Measured off a reference screen, not picked
/// by eye, so every screen that uses them agrees to the point. The television
/// takes the same look at the size it is read at, across a room.
enum LineupPanelStyle {
    #if os(tvOS)
    static let radius: CGFloat = 32
    static let margin: CGFloat = 80
    static let inset: CGFloat = 30
    static let gap: CGFloat = 28
    /// The header's caption and icon.
    static let headerSize: CGFloat = 22
    static let headerTracking: CGFloat = 0.6
    #else
    static let radius: CGFloat = 24
    /// Card edge to screen edge.
    static let margin: CGFloat = 20
    /// Card edge to what is in it, the header and its hairline included.
    static let inset: CGFloat = 20
    /// Card to card.
    static let gap: CGFloat = 14
    static let headerSize: CGFloat = 15
    static let headerTracking: CGFloat = 0.4
    #endif
    #if os(iOS)
    static let fill = LineupPresentationStyle.card
    static let well = LineupPresentationStyle.row
    static let divider = LineupPresentationStyle.divider
    #else
    static let fill = rgb(0x2C2C2E)
    /// Inside a card: a bar's empty track, a pressed row, a chosen one.
    static let well = rgb(0x3A3A3C)
    static let divider = rgb(0x404043)
    #endif
    /// Headers and body copy. White is kept for the numbers and names a card
    /// is about, so they stand out from the words around them.
    #if os(iOS)
    static let caption = LineupPresentationStyle.text
    static let quiet = LineupPresentationStyle.secondary
    #else
    static let caption = rgb(0xCCCCCC)
    static let quiet = rgb(0x9E9EA5)
    #endif
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    // Settings and the lists under it, as the reference app draws its own:
    // a dark grey ground with its rows a step lighter, hairlines between
    // them, and values in a quiet grey.
    #if os(iOS)
    static let listGround = LineupPresentationStyle.ground
    static let listCard = LineupPresentationStyle.card
    static let listSeparator = LineupPresentationStyle.divider
    #else
    static let listGround = rgb(0x1C1C1E)
    static let listCard = rgb(0x2C2C2E)
    static let listSeparator = rgb(0x404043)
    #endif
    #if os(iOS)
    static let listValue = LineupPresentationStyle.secondary
    static let listChevron = Color.white.opacity(0.32)
    static let listLogoTile = LineupPresentationStyle.row
    #else
    static let listValue = rgb(0x9E9EA5)
    static let listChevron = rgb(0x656569)
    /// Under a server's own mark, as an app icon's dark ground.
    static let listLogoTile = rgb(0x1F1F1F)
    #endif
}

/// A symbol on a small square of colour, the way Settings draws its rows --
/// and, so the app reads as one, every panel's header too. Each symbol
/// keeps one colour wherever it appears.
struct LineupIconTile: View {
    @Environment(\.lineupIsPresentation) private var presentation
    let symbol: String
    var size: CGFloat = 30
    var tint: Color? = nil

    var body: some View {
        let style = Self.style(for: symbol)
        Image(systemName: style.symbol)
            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            .foregroundStyle(presentation ? (tint ?? style.color).opacity(0.88) : Color.white)
            .frame(width: size, height: size)
            .background(presentation ? (tint ?? style.color).opacity(0.15) : (tint ?? style.color),
                        in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }

    // The system's own colours, as its Settings uses them.
    static let blue = rgb(0x0A84FF)
    static let green = rgb(0x30D158)
    static let red = rgb(0xFF453A)
    static let orange = rgb(0xFF9F0A)
    static let yellow = rgb(0xFFCC00)
    static let pink = rgb(0xFF375F)
    static let purple = rgb(0xBF5AF2)
    static let indigo = rgb(0x5E5CE6)
    static let teal = rgb(0x30B0C7)
    static let gray = rgb(0x8E8E93)

    /// The symbol drawn, filled where it has a filled form, and its colour.
    static func style(for symbol: String) -> (symbol: String, color: Color) {
        switch symbol {
        case "flame": ("flame.fill", orange)
        case "play.circle": ("play.circle.fill", blue)
        case "heart", "heart.fill": ("heart.fill", pink)
        case "eye.fill": ("eye.fill", blue)
        case "shuffle": ("shuffle", purple)
        case "play.fill": ("play.fill", green)
        case "list.bullet": ("list.bullet", teal)
        case "square.grid.2x2": ("square.grid.2x2.fill", indigo)
        case "link": ("link", blue)
        case "point.3.connected.trianglepath.dotted": ("point.3.connected.trianglepath.dotted", teal)
        case "speedometer": ("speedometer", orange)
        case "list.bullet.rectangle.portrait": ("list.bullet.rectangle.portrait.fill", green)
        case "captions.bubble.fill": ("captions.bubble.fill", blue)
        case "gearshape.fill": ("gearshape.fill", gray)
        case "sportscourt.fill": ("sportscourt.fill", green)
        case "rectangle.on.rectangle": ("rectangle.on.rectangle", purple)
        case "arrow.left.arrow.right": ("arrow.left.arrow.right", blue)
        case "line.3.horizontal.decrease": ("line.3.horizontal.decrease", teal)
        case "heart.text.square": ("heart.text.square.fill", pink)
        case "tv": ("tv.fill", purple)
        case "list.star": ("list.star", teal)
        case "rectangle.stack": ("rectangle.stack.fill", indigo)
        case "dot.radiowaves.left.and.right": ("dot.radiowaves.left.and.right", red)
        case "clock": ("clock.fill", blue)
        case "calendar": ("calendar", red)
        case "star": ("star.fill", yellow)
        case "sportscourt": ("sportscourt.fill", green)
        case "film": ("film.fill", indigo)
        case "play.rectangle": ("play.rectangle.fill", red)
        case "play.rectangle.on.rectangle": ("play.rectangle.on.rectangle.fill", purple)
        case "person.2": ("person.2.fill", blue)
        case "square.stack": ("square.stack.fill", indigo)
        case "list.number": ("list.number", teal)
        case "paintpalette": ("paintpalette.fill", pink)
        case "slider.horizontal.3": ("slider.horizontal.3", gray)
        case "bookmark": ("bookmark.fill", orange)
        case "antenna.radiowaves.left.and.right": ("antenna.radiowaves.left.and.right", blue)
        case "play.square.stack", "play.square.stack.fill": ("play.square.stack.fill", purple)
        case "waveform.path.ecg": ("waveform.path.ecg", teal)
        case "info.circle": ("info.circle.fill", gray)
        case "forward.end.fill": ("forward.end.fill", blue)
        case "magnifyingglass": ("magnifyingglass", gray)
        case "sparkles.rectangle.stack": ("sparkles.rectangle.stack.fill", purple)
        case "star.square.on.square": ("star.square.on.square.fill", yellow)
        case "plus": ("plus", green)
        case "icloud": ("icloud.fill", blue)
        case "number": ("number", gray)
        case "trash": ("trash.fill", red)
        case "rectangle.stack.badge.play": ("rectangle.stack.badge.play.fill", teal)
        case "plus.rectangle.on.rectangle": ("plus.rectangle.on.rectangle", green)
        case "minus.rectangle": ("minus.rectangle.fill", red)
        case "arrow.up.arrow.down": ("arrow.up.arrow.down", orange)
        case "arrow.clockwise": ("arrow.clockwise", teal)
        case "externaldrive.badge.plus": ("externaldrive.fill.badge.plus", indigo)
        case "bell": ("bell.fill", red)
        case "rectangle.stack.badge.plus": ("rectangle.stack.fill.badge.plus", indigo)
        case "chart.line.uptrend.xyaxis": ("chart.line.uptrend.xyaxis", green)
        case "film.stack": ("film.stack.fill", indigo)
        case "play.slash": ("play.slash.fill", gray)
        case "wifi.exclamationmark": ("wifi.exclamationmark", orange)
        case "pencil": ("pencil", orange)
        case "sparkles.tv": ("sparkles.tv.fill", purple)
        case "rectangle.split.2x1": ("rectangle.split.2x1.fill", purple)
        case "waveform": ("waveform", blue)
        case "gearshape": ("gearshape.fill", gray)
        case "checkmark": ("checkmark", green)
        case "arrow.uturn.backward": ("arrow.uturn.backward", blue)
        case "rectangle.stack.badge.minus": ("rectangle.stack.fill.badge.minus", red)
        case "eye": ("eye.fill", blue)
        case "eye.slash": ("eye.slash.fill", gray)
        case "heart.slash": ("heart.slash.fill", gray)
        case "star.slash": ("star.slash.fill", gray)
        case "arrow.up": ("arrow.up", blue)
        case "arrow.down": ("arrow.down", blue)
        case "backward.end": ("backward.end.fill", indigo)
        case "bell.slash": ("bell.slash.fill", gray)
        case "captions.bubble": ("captions.bubble.fill", blue)
        case "exclamationmark.triangle": ("exclamationmark.triangle.fill", orange)
        case "doc.text": ("doc.text.fill", orange)
        case "timer": ("timer", blue)
        case "list.bullet.rectangle": ("list.bullet.rectangle.fill", green)
        case "clock.arrow.circlepath": ("clock.arrow.circlepath", orange)
        case "chart.bar", "chart.bar.fill": ("chart.bar.fill", green)
        case "tablecells": ("tablecells.fill", indigo)
        default: (symbol, gray)
        }
    }
}

/// The progress bar every player draws, the way the reference app draws its
/// own: a thick, fully rounded track in a quiet grey, filled from the left in
/// the viewer's accent. No knob and no gloss -- and a new accent repaints it
/// with everything else.
struct LineupProgressBar: View {
    /// How far along, from 0 to 1.
    let value: Double
    /// Further along than `value`, in a softer accent: how far a broadcast
    /// has got, which is the part of it that can be played.
    var reach: Double? = nil
    var height: CGFloat = Self.standardHeight
    /// A touch brighter over artwork, which is lighter than a panel.
    var track: Color = Self.track
    var tint: Color = LineupStyle.highlight

    #if os(tvOS)
    static let standardHeight: CGFloat = 12
    #else
    static let standardHeight: CGFloat = 8
    #endif
    /// Reads as the same grey track over a dark panel and over a picture.
    static let track = Color.white.opacity(0.16)

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                if let reach {
                    Capsule().fill(tint.opacity(0.38))
                        .frame(width: fill(reach, of: width))
                }
                Capsule().fill(tint)
                    .frame(width: fill(value, of: width))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    /// Never narrower than the bar is tall once it has started, so its end
    /// stays round instead of pinching into a sliver.
    private func fill(_ fraction: Double, of width: CGFloat) -> CGFloat {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        guard clamped > 0 else { return 0 }
        return min(width, max(height, width * clamped))
    }
}

/// A screen with nothing to show yet, in the reference app's manner rather
/// than the system's: the subject's tile, large; what it is, in white; what
/// to do about it, quietly; and the action that fixes it, if there is one.
struct LineupUnavailableView<Actions: View>: View {
    let title: String
    let symbol: String
    var description: Text?
    @ViewBuilder var actions: Actions

    #if os(tvOS)
    private static var tile: CGFloat { 96 }
    private static var titleSize: CGFloat { 34 }
    private static var bodySize: CGFloat { 22 }
    private static var width: CGFloat { 900 }
    #else
    private static var tile: CGFloat { 64 }
    private static var titleSize: CGFloat { 20 }
    private static var bodySize: CGFloat { 15 }
    private static var width: CGFloat { 420 }
    #endif

    var body: some View {
        VStack(spacing: 14) {
            LineupIconTile(symbol: symbol, size: Self.tile)
                .padding(.bottom, 4)
            Text(title)
                .font(.inter(Self.titleSize, .bold))
                .foregroundStyle(LineupStyle.text)
                .multilineTextAlignment(.center)
            if let description {
                description
                    .font(.inter(Self.bodySize))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .multilineTextAlignment(.center)
            }
            actions.padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: Self.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension LineupUnavailableView where Actions == EmptyView {
    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.init(title: title, symbol: systemImage, description: description) { EmptyView() }
    }
}

/// An icon and its words the way the reference app sets them: the icon on its
/// coloured tile, the words beside it. Every labelled control uses it, so a
/// button and a Settings row read as one family.
struct LineupTileLabel: View {
    let title: String
    let symbol: String
    var tileSize: CGFloat = 26
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: tileSize * 0.42) {
            LineupIconTile(symbol: symbol, size: tileSize, tint: tint)
            Text(title).lineLimit(1)
        }
    }
}

/// The one action a message is waiting on, such as Retry: the accent, filled,
/// in a capsule, its words in the colour that reads on it.
struct LineupProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.inter(17, .bold))
            .foregroundStyle(LineupStyle.onHighlight)
            .padding(.horizontal, 22).frame(minHeight: 46)
            .background(LineupStyle.highlight, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// A panel's own header: icon, upper-case title, and whatever the panel puts
/// on the right, such as See All.
struct LineupPanelHeader<Accessory: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                LineupIconTile(symbol: systemImage, size: LineupPanelStyle.headerSize * 1.6)
            }
            Text(title.uppercased())
                .font(.inter(LineupPanelStyle.headerSize, .heavy)).tracking(LineupPanelStyle.headerTracking)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory()
        }
        .foregroundStyle(LineupPanelStyle.caption)
    }
}

extension LineupPanelHeader where Accessory == EmptyView {
    init(_ title: String, systemImage: String? = nil) {
        self.init(title: title, systemImage: systemImage) { EmptyView() }
    }
}

enum LineupStyle {
    /// Shared semantic colors. iOS pages use the current presentation tones;
    /// television retains its approved surfaces and both retain custom accents.
    private static var palette: LineupPalette { .phone }
    /// The theme's text tint. Named for Velvet's lilac, which is no longer the
    /// only thing it can be.
    static var lightPurple: Color { text }
    /// The frame on a selected Live card: the one place a theme is allowed its
    /// brightest edge.
    static var liveSelectionBorder: Color {
        return LineupAccent.current.color
    }
    #if os(iOS)
    static var background: Color { LineupPresentationStyle.ground }
    static var surface: Color { LineupPresentationStyle.card }
    static var raised: Color { LineupPresentationStyle.row }
    static var sidebarRow: Color { LineupPresentationStyle.card }
    static var selected: Color { LineupPresentationStyle.row }
    static var focused: Color { LineupPresentationStyle.row }
    #else
    /// Set by Black or a theme's colour; Dynamic is the palette's charcoal.
    private static var grounds: LineupGrounds? { LineupAppearanceCache.shared.grounds }
    static var background: Color { grounds?.background ?? palette.background }
    static var surface: Color { grounds?.surface ?? palette.surface }
    static var raised: Color { grounds?.surface ?? palette.raised }
    static var sidebarRow: Color { grounds?.sidebar ?? palette.sidebar }
    static var selected: Color { grounds?.selected ?? palette.selected }
    static var focused: Color { grounds?.selected ?? palette.focused }
    #endif
    /// The accent the viewer chose, on the phone and the television alike.
    static var highlight: Color {
        return LineupAccent.current.color
    }
    static var highlightSoft: Color {
        return LineupAccent.current.soft
    }
    /// Type set on the highlight, legible whatever accent was chosen.
    static var onHighlight: Color {
        return LineupAccent.current.onAccent
    }
    #if os(iOS)
    static var line: Color { LineupPresentationStyle.border }
    static var text: Color { LineupPresentationStyle.text }
    static var secondary: Color { LineupPresentationStyle.secondary }
    #else
    static var line: Color { palette.line }
    static var text: Color { palette.accent }
    static var secondary: Color { lightPurple.opacity(0.66) }
    #endif
    /// Playback chrome stays legible against video.
    static var mediaText: Color { .white }
    static var mediaSecondary: Color { Color.white.opacity(0.66) }
    static var field: Color { lightPurple }
    /// An error is red whatever the accent.
    static var live: Color {
        return broadcastRed
    }
    static var warning: Color { palette.warning }
    /// What is on air: the accent, on the phone and the television alike, so
    /// the live marks and the active ones are one colour whatever the viewer
    /// chose -- Red by default, which is the broadcast red it always was.
    static var liveDot: Color {
        return LineupAccent.current.color
    }
    static var liveStatus: Color { liveDot }
    /// Type set on a live mark, legible whatever the accent is.
    static var onLive: Color {
        return LineupAccent.current.onAccent
    }
    /// The red of failure, which is not a matter of taste.
    static var broadcastRed: Color { rgb(0xFF3347) }
    /// Confirmation -- a channel was found, a server answered.
    static var positive: Color { palette.positive }
    static var logoPlate: Color { palette.logoPlate }
    #if os(tvOS)
    static let compactRadius: CGFloat = 8
    static let panelRadius: CGFloat = 12
    #else
    static let compactRadius: CGFloat = 14
    static let panelRadius: CGFloat = 24
    #endif

    /// How far a focused thing rises, in two steps.
    ///
    /// A lift is proportional, so the same percentage moves a poster a long
    /// way and a chip barely at all. Matching the *feel* across the app
    /// therefore means two numbers, not one: a small control takes the larger
    /// step and a large surface the smaller. These were six numbers picked one
    /// at a time -- 1.02, 1.025, 1.03, 1.04, 1.055, 1.06 -- so crossing the
    /// app with the remote, the amount things jumped changed screen by screen.
    ///
    /// Cards, rows, posters and panels.
    static let cardLift: CGFloat = 1.06
    /// Chips, labels, header buttons, player controls.
    static let controlLift: CGFloat = 1.08

    static func leagueColor(_ league: SportsLeague) -> Color {
        let leagues = palette.leagues
        switch league {
        case .nfl: return leagues.football
        case .ncaaf, .ncaab: return leagues.college
        case .nba: return leagues.basketball
        case .nhl: return leagues.hockey
        case .mlb: return leagues.baseball
        case .ufc: return leagues.combat
        case .atp, .wta: return leagues.tennis
        case .soccer: return leagues.football
        case .f1: return leagues.combat
        case .nascar: return leagues.college
        case .cricket: return Color(red: 0.14, green: 0.68, blue: 0.38)
        }
    }
}

extension LineupStyle {
    /// What is chosen on the phone wears a light, see-through white layer
    /// with one crisp edge.
    static let focusLayer = Color.white.opacity(0.12)
    static let focusEdge = Color.white.opacity(0.6)

    #if os(tvOS)
    /// What the remote is on lights up, evenly from edge to edge, and rises.
    /// There is no frame and no shine: a frame bright along the top and grey
    /// along the bottom, with a sheen between, read as a smudge on anything
    /// as wide as a row of results.
    static let focusLight = Color.white.opacity(0.20)
    /// For what can't rise, being packed edge to edge with its neighbours.
    static let focusLightFlush = Color.white.opacity(0.28)
    /// Artwork isn't washed over; it takes a hairline and rises further.
    static let focusHairline = Color.white.opacity(0.45)
    static let focusHairlineWidth: CGFloat = 1.5
    #endif
}

/// What the remote's light falls on.
enum LineupFocusSurface {
    /// A row, a chip, a button: lit evenly, over what it says.
    case control
    /// A poster or a still: a hairline around it, and nothing over it.
    case artwork
    /// Lit from behind, so what stands on it -- posters, colours, small
    /// type -- keeps its own look. Goes before the view's own background.
    case behind
}

#if os(tvOS)
/// The light alone, for a control that does its own rising.
private struct LineupFocusLight<S: InsettableShape>: ViewModifier {
    let focused: Bool
    let shape: S
    let surface: LineupFocusSurface

    func body(content: Content) -> some View {
        content
            .background {
                if focused && surface == .behind { shape.fill(LineupStyle.focusLight) }
            }
            .overlay {
                if focused {
                    Group {
                        switch surface {
                        case .control: shape.fill(LineupStyle.focusLight)
                        case .artwork: shape.strokeBorder(LineupStyle.focusHairline,
                                                          lineWidth: LineupStyle.focusHairlineWidth)
                        case .behind: EmptyView()
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

/// The same, reading focus from the `TVSelectable` around it.
private struct LineupSelectableLight<S: InsettableShape>: ViewModifier {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let shape: S
    let surface: LineupFocusSurface

    func body(content: Content) -> some View {
        content.modifier(LineupFocusLight(focused: focused, shape: shape, surface: surface))
    }
}

extension View {
    func lineupFocusLight<S: InsettableShape>(_ focused: Bool, in shape: S,
                                              over surface: LineupFocusSurface = .control) -> some View {
        modifier(LineupFocusLight(focused: focused, shape: shape, surface: surface))
    }

    func lineupSelectableLight<S: InsettableShape>(in shape: S, over surface: LineupFocusSurface) -> some View {
        modifier(LineupSelectableLight(shape: shape, surface: surface))
    }
}
#endif

extension View {
    /// What is focused, shown.
    ///
    /// On the television it lights up and rises: a step larger, a shadow
    /// under it, above its neighbours. Artwork takes a hairline instead of
    /// the light, so a poster looks as it is, only nearer. Inside something
    /// that already rises (`TVSelectable`, `focusLift`) only artwork rises
    /// again, by a little, and where the caller scales the view itself
    /// (`lifts: false`) this adds only the light and the shadow.
    ///
    /// On the phone, which has no remote, it is the layer it always was.
    @ViewBuilder
    func lineupFocusLayer<S: InsettableShape>(_ focused: Bool, in shape: S,
                                              over surface: LineupFocusSurface = .control,
                                              lifts: Bool = true) -> some View {
        #if os(tvOS)
        self
            .lineupFocusLight(focused, in: shape, over: surface)
            .modifier(LineupFocusLift(focused: focused, scales: lifts, artwork: surface == .artwork))
        #else
        overlay {
            if focused {
                ZStack {
                    shape.fill(LineupStyle.focusLayer)
                    shape.strokeBorder(LineupStyle.focusEdge, lineWidth: 1.5)
                }
                .allowsHitTesting(false)
            }
        }
        #endif
    }
}

#if os(tvOS)
private struct LineupLiftedByParentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set inside something that already rises when focused, so what is in
    /// it doesn't rise a second time.
    var lineupLiftedByParent: Bool {
        get { self[LineupLiftedByParentKey.self] }
        set { self[LineupLiftedByParentKey.self] = newValue }
    }
}

/// Focus as a rise: a step larger, a shadow, drawn above what is around it.
struct LineupFocusLift: ViewModifier {
    @Environment(\.lineupLiftedByParent) private var liftedByParent
    let focused: Bool
    var scales = true
    var artwork = false

    static let scale: CGFloat = 1.06
    /// What a picture adds to the card it is on, since it has no light over
    /// it to say the remote is there.
    static let artworkScale: CGFloat = 1.03

    func body(content: Content) -> some View {
        if liftedByParent {
            content
                .scaleEffect(focused && scales && artwork ? Self.artworkScale : 1)
        } else {
            content
                .scaleEffect(focused && scales ? Self.scale : 1)
                .lineupShadow(.lifted, on: focused)
                .zIndex(focused ? 10 : 0)
                .animation(.spring(response: 0.24, dampingFraction: 0.78), value: focused)
        }
    }
}
#endif

/// How high something sits, in steps.
///
/// Depth was eight different shadows: radius ten, twelve, eighteen, twenty-four,
/// twenty-eight and thirty-six, dropped five, six, seven, twelve or eighteen
/// points, at five opacities. A shadow's offset and blur are what tell the eye
/// where the light is and how far the thing is off the surface, so eight of
/// them read as eight different rooms.
///
/// Four steps, and a shadow now says how high something is rather than how
/// whoever wrote it felt that afternoon. Coloured glows are a separate matter
/// and keep their own values: a pulsing dot or the line down the guide is not
/// casting a shadow, it is giving off light.
enum LineupDepth {
    /// A card resting on the surface behind it.
    case resting
    /// The same height, for something that repeats many times on one screen.
    /// Ten rows each casting a full shadow is not depth, it is soot.
    case restingQuiet
    /// Raised, because the remote is on it.
    case lifted
    /// A panel over the screen.
    case overlay
    /// A panel that slid in from an edge, so it casts sideways rather than down.
    case overlayFromEdge

    var radius: CGFloat {
        switch self {
        case .resting, .restingQuiet: 12
        case .lifted: 26
        case .overlay, .overlayFromEdge: 28
        }
    }

    var offset: (x: CGFloat, y: CGFloat) {
        switch self {
        case .resting, .restingQuiet: (0, 6)
        case .lifted: (0, 16)
        case .overlay: (0, 16)
        case .overlayFromEdge: (10, 0)
        }
    }

    var opacity: Double {
        switch self {
        case .resting: 0.38
        case .restingQuiet: 0.18
        case .lifted: 0.68
        case .overlay, .overlayFromEdge: 0.42
        }
    }
}

extension View {
    /// A black shadow at one of the four heights. `on` is for the ones that
    /// only cast while focused, so the height is stated in one place and the
    /// call site only decides when.
    func lineupShadow(_ depth: LineupDepth, on: Bool = true) -> some View {
        // Off is no shadow at all, not a clear one: a clear shadow at full
        // radius is still a blur, and every card in a shelf carries one of
        // these for the moment it is focused.
        shadow(color: .black.opacity(on ? depth.opacity : 0),
               radius: on ? depth.radius : 0,
               x: on ? depth.offset.x : 0, y: on ? depth.offset.y : 0)
    }
}

extension View {
    /// Rebuilds this subtree when the accent changes.
    ///
    /// Every colour is read from `LineupStyle`, which answers from stored
    /// state rather than from anything SwiftUI watches, so a view is not
    /// drawn again just because the accent moved. Re-identifying the subtree
    /// draws all of it again in the new colour. Apply it below whatever holds
    /// state worth keeping, such as the selected tab.
    @ViewBuilder
    func lineupAccentScope(_ accent: String) -> some View {
        id(accent)
    }

    /// A region the remote can land in as a whole.
    ///
    /// tvOS moves focus geometrically: pressing up looks for something focusable
    /// directly above what is focused now, and if the search comes up empty
    /// nothing happens. In a screen of shelves that is easy to arrange by
    /// accident -- a card scrolled far to the right with only empty margin
    /// above it, a row of controls the next row does not line up with -- and
    /// the press is simply swallowed, which is the "stuck" feeling.
    ///
    /// Marking a region tells the engine it may hand focus to that region
    /// rather than to a particular view inside it, so a direction that finds no
    /// neighbour still arrives somewhere sensible instead of nowhere. And
    /// nowhere is not harmless on this platform: focus with no home falls back
    /// to the tab bar, where the next press changes tab.
    ///
    /// A no-op off tvOS, which has no such engine.
    func lineupFocusRegion() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    /// The app's button style, with tvOS's own focus effect switched off.
    ///
    /// `LineupButtonStyle` already draws focus -- a filled background and a
    /// lift. tvOS adds its plate on top of that, sized to the whole button, so
    /// a focused button carried two highlights and the outer one was enormous.
    /// Applying the style is what asks for that plate, so the two travel
    /// together here and a new button cannot pick up one without the other.
    func lineupButtonStyle() -> some View {
        buttonStyle(LineupButtonStyle()).focusEffectDisabled()
    }
}

struct LineupButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PurpleButtonLabel(configuration: configuration)
    }

    // The reference app's control: a capsule a step lighter than the card it
    // sits on, its words in white -- red for one that takes something away --
    // and its icon on a tile in the accent.
    private struct PurpleButtonLabel: View {
        @Environment(\.lineupPresentationTint) private var presentationTint
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        let configuration: ButtonStyle.Configuration

        var body: some View {
            let shape = Capsule()
            configuration.label
                .labelStyle(LineupTileLabelStyle())
                .font(.inter(17, .semibold))
                .foregroundStyle(configuration.role == .destructive ? LineupIconTile.red : LineupStyle.text)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(minHeight: Self.height)
                .background(presentationTint?.opacity(0.15) ?? LineupPanelStyle.well, in: shape)
                .lineupFocusLayer(focused, in: shape, lifts: false)
                .scaleEffect(focused ? LineupStyle.controlLift : 1)
                .zIndex(focused ? 10 : 0)
                .animation(.easeOut(duration: 0.16), value: focused)
                .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
        }

        #if os(tvOS)
        static let height: CGFloat = 60
        #else
        static let height: CGFloat = 46
        #endif
    }
}

/// A Label's icon on a tile in the accent, beside its words: how a control
/// with an icon reads anywhere in the app.
struct LineupTileLabelStyle: LabelStyle {
    @Environment(\.lineupPresentationTint) private var presentationTint
    #if os(tvOS)
    var tile: CGFloat = 34
    #else
    var tile: CGFloat = 26
    #endif

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: tile * 0.42) {
            configuration.icon
                .font(.system(size: tile * 0.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: tile, height: tile)
                .background(presentationTint ?? LineupStyle.highlight,
                            in: RoundedRectangle(cornerRadius: tile * 0.26, style: .continuous))
            configuration.title
        }
    }
}

/// A button in a bar: its words in white on a capsule of the card grey with a
/// hairline of light, as the reference app draws its round close button. The
/// one that finishes the screen -- Done, Use -- is the accent, filled.
struct LineupBarButtonStyle: ButtonStyle {
    var prominent = false
    /// A prominent button's fill and words in a colour of their own -- the
    /// accent picker's, which shows the colour being tried.
    var fill: Color? = nil
    var ink: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent, fill: fill, ink: ink)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        let configuration: ButtonStyle.Configuration
        let prominent: Bool
        let fill: Color?
        let ink: Color?

        var body: some View {
            configuration.label
                .font(.inter(15, .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(prominent ? (ink ?? LineupStyle.onHighlight)
                                 : (configuration.role == .destructive ? LineupIconTile.red : LineupStyle.text))
                .padding(.horizontal, 14)
                .frame(minWidth: 36, minHeight: 34)
                .background(prominent ? (fill ?? LineupStyle.highlight) : LineupPanelStyle.fill, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0 : 0.08), lineWidth: 1))
                .contentShape(Capsule())
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
        }
    }
}

/// App-owned toolbar controls keep their intrinsic label width and their own
/// charcoal/accent surface. Native iOS glass would otherwise wrap them again.
struct LineupToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    let content: () -> Content

    init(placement: ToolbarItemPlacement, @ViewBuilder content: @escaping () -> Content) {
        self.placement = placement
        self.content = content
    }

    @ToolbarContentBuilder var body: some ToolbarContent {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: placement) { content().fixedSize(horizontal: true, vertical: false) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content().fixedSize(horizontal: true, vertical: false) }
        }
        #else
        ToolbarItem(placement: placement) { content() }
        #endif
    }
}

/// Glass controls that sit together -- a player's row of buttons. Glass
/// cannot sample other glass, so neighbours drawn apart each guess at what
/// is behind them; inside one container they are drawn as one sheet and
/// read as one set. `spacing` is how near two have to come before they run
/// together, kept under the gap between them so they never do.
struct LineupGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    // Pages keep their solid surfaces; the player's controls are glass, and
    // a group of them shares one sheet of it so neighbours blend as the
    // system's own do.
    var body: some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
extension View {
    // Apple's Liquid Glass for the iPhone app's chrome and floating controls.
    // Below iOS 26 the same surfaces keep the theme's own fill and hairline, so
    // nothing shifts in size, shape or spacing on older systems.
    //
    // Glass no longer: every floating surface is the reference app's card --
    // its grey, solid, with a hairline of light round it -- so a panel over
    // a picture and a panel on a page are the same thing.
    func lineupLiquidGlass<S: InsettableShape, F: ShapeStyle>(
        _ shape: S, clear: Bool = false, fallback: F,
        border: Color = .white.opacity(0.12)
    ) -> some View {
        self.background(LineupPresentationStyle.card.opacity(clear ? 0.92 : 0.98), in: shape)
            .overlay(shape.strokeBorder(LineupPresentationStyle.border, lineWidth: 1))
    }

    // The floating-control default: dark scrim and hairline below iOS 26.
    func lineupLiquidGlass<S: InsettableShape>(_ shape: S, clear: Bool = false) -> some View {
        lineupLiquidGlass(shape, clear: clear, fallback: Color.black.opacity(0.6))
    }

    /// Glass for something pressed: it gives under a finger and catches the
    /// light the way the system's own controls do, where `lineupLiquidGlass`
    /// is a surface that only sits there. `prominent` lifts it a shade, for
    /// the one control a screen is about -- play and pause.
    // The reference app's round button, as its close button is drawn: the
    // card grey with a white glyph and a hairline of light. The one a screen
    // is about -- play and pause -- a step lighter.
    func lineupGlassControl<S: InsettableShape, F: ShapeStyle>(
        _ shape: S, fallback: F, prominent: Bool = false
    ) -> some View {
        self.background(prominent ? LineupPanelStyle.well : LineupPanelStyle.fill, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    func lineupGlassControl<S: InsettableShape>(_ shape: S, prominent: Bool = false) -> some View {
        lineupGlassControl(shape, fallback: Color.black.opacity(0.6), prominent: prominent)
    }

    /// The one action a message is waiting on, such as Retry: the system's
    /// prominent glass button, or its filled button below iOS 26.
    func lineupProminentButton() -> some View {
        self.buttonStyle(LineupProminentButtonStyle())
    }
}

/// A card with a header, a hairline, and its content under them. `padded`
/// gives the content the card's insets. Rows that carry their own -- a list
/// of games divided by hairlines, a row of posters that scrolls beneath the
/// card's edges -- take the card's full width instead.
struct LineupPanel<Content: View, Accessory: View>: View {
    @Environment(\.lineupIsPresentation) private var presentation
    let title: String
    var systemImage: String?
    var padded = true
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LineupPanelHeader(title: title, systemImage: systemImage, accessory: accessory)
                .padding(.top, 15).padding(.bottom, 11)
                .padding(.horizontal, LineupPanelStyle.inset)
            Rectangle().fill(LineupPanelStyle.divider).frame(height: 1)
                .padding(.horizontal, LineupPanelStyle.inset)
            content()
                .padding(.horizontal, padded ? LineupPanelStyle.inset : 0)
                .padding(.top, padded ? 16 : 0).padding(.bottom, padded ? 18 : 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(presentation ? LineupPresentationStyle.card : LineupPanelStyle.fill, in: LineupPanelStyle.shape)
        .clipShape(LineupPanelStyle.shape)
    }
}

extension LineupPanel where Accessory == EmptyView {
    init(_ title: String, systemImage: String? = nil, padded: Bool = true,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, systemImage: systemImage, padded: padded,
                  accessory: { EmptyView() }, content: content)
    }
}

extension View {

    /// A filter or choice as a capsule: filled with the accent when chosen,
    /// drawn in its outline otherwise.
    func lineupChip(_ selected: Bool) -> some View {
        self.font(.inter(15, .bold))
            .lineLimit(1)
            .foregroundStyle(selected ? LineupStyle.onHighlight : LineupStyle.highlight)
            .padding(.horizontal, 14).frame(minHeight: 32)
            .background(Capsule().fill(selected ? LineupStyle.highlight : Color.clear))
            .overlay(Capsule().strokeBorder(selected ? Color.clear : LineupStyle.highlight, lineWidth: 1.5))
            .contentShape(Capsule())
    }
}

#endif

#if os(tvOS)
private struct LineupTVSelectableFocusedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Focus owned by `TVSelectable`, exposed to its label so artwork and pill
    /// controls can draw focus on their own exact shapes.
    var lineupTVSelectableFocused: Bool {
        get { self[LineupTVSelectableFocusedKey.self] }
        set { self[LineupTVSelectableFocusedKey.self] = newValue }
    }
}

extension View {
    // Liquid Glass came to the television with tvOS 26, and the shared views
    // that ask for it get it there as on the phone. Before tvOS 26 they keep
    // the theme's own fill and hairline, which is what they always looked
    // like, so nothing shifts in size, shape or spacing on an older system.
    // Focus is not the glass's business on the television: the app's own
    // focus layer and lift sit on top of it, as they sat on the fill.
    //
    // Glass no longer, as on the phone: the reference app's card grey,
    // solid, with a hairline of light; a step lighter for the prominent one.
    func lineupLiquidGlass<S: InsettableShape, F: ShapeStyle>(
        _ shape: S, clear: Bool = false, fallback: F,
        border: Color = .white.opacity(0.12), prominent: Bool = false
    ) -> some View {
        self.background(prominent ? LineupPresentationStyle.row : LineupPresentationStyle.card.opacity(clear ? 0.92 : 0.98),
                        in: shape)
            .overlay(shape.strokeBorder(LineupPresentationStyle.border, lineWidth: 1))
    }

    func lineupLiquidGlass<S: InsettableShape>(_ shape: S, clear: Bool = false) -> some View {
        lineupLiquidGlass(shape, clear: clear, fallback: LineupStyle.surface, border: LineupStyle.line)
    }
}

/// A plain view that takes focus and a press, with no Button involved.
///
/// This is exactly what the Live and Guide screens do, and it is why they never
/// showed tvOS's light focus plate: the plate belongs to a button style, so the
/// way past it is not to style a Button but not to use one. Anything that wants
/// to look the same focused as unfocused goes through here.
struct TVSelectable<Content: View>: View {
    @FocusState private var focused: Bool
    /// Defaults to the card step, which is what most of these wrap. A control
    /// passes LineupStyle.controlLift.
    var scale: CGFloat = LineupStyle.cardLift
    /// The corner of the light over the label. It covers the label exactly, so
    /// a label with a ground of its own needs the same corner here.
    var fillRadius: CGFloat = 12
    /// Cards whose visible target is only their artwork, and controls that own
    /// a pill surface, turn this off and use `lineupTVSelectableFocused` to
    /// draw focus on that exact shape instead of around the whole label stack.
    var drawsFocusChrome = true
    let action: () -> Void
    var onFocusChange: ((Bool) -> Void)? = nil
    var requestInitialFocus = false
    @ViewBuilder var content: Content

    var body: some View {
        let focusShape = RoundedRectangle(cornerRadius: fillRadius, style: .continuous)
        content
            .environment(\.lineupTVSelectableFocused, focused)
            .environment(\.lineupLiftedByParent, true)
            .lineupFocusLight(drawsFocusChrome && focused, in: focusShape)
            .contentShape(Rectangle())
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .tvSelectAction(action)
            .tvRemoteTrackFocus(focused, select: action)
            .onChange(of: focused) { _, value in onFocusChange?(value) }
            .onAppear { if requestInitialFocus { focused = true } }
            .scaleEffect(focused ? scale : 1)
            .lineupShadow(.lifted, on: focused)
            .zIndex(focused ? 10 : 0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: focused)
    }
}
#endif

#if os(tvOS)
/// A button that draws nothing but its label.
///
/// tvOS's own button styles paint a light plate behind a focused button. That
/// plate is what put a white slab behind a focused poster and chip, and it is
/// drawn by the style, not by the focus effect, so focusEffectDisabled() never
/// touched it. Replacing the style replaces that drawing entirely.
struct LineupFlatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
#endif

extension View {
    /// A button with no styling of its own, on either platform.
    func lineupFlatButton() -> some View {
        #if os(tvOS)
        return buttonStyle(LineupFlatButtonStyle()).focusEffectDisabled()
        #else
        return buttonStyle(.plain)
        #endif
    }
}

extension View {
    @ViewBuilder
    func nullGlass(clear: Bool = false, cornerRadius: CGFloat = 18) -> some View {
        modifier(LineupScopedSurface(clear: clear, cornerRadius: cornerRadius))
    }

    func focusLift(_ focused: Bool, scale: CGFloat = LineupStyle.cardLift) -> some View {
        self
            .scaleEffect(focused ? scale : 1)
            .offset(y: focused ? -3 : 0)
            // A pale shadow on a dark screen does not read as depth; it reads as
            // a light slab sitting behind the control. At this radius it spread
            // around the whole card and washed out the title under the art. A
            // dark shadow lifts the card without painting anything behind it.
            .lineupShadow(.lifted, on: focused)
            .zIndex(focused ? 10 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.78), value: focused)
    }
}

struct PageTitle: View {
    let eyebrow: String
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(eyebrow.uppercased()).foregroundStyle(LineupStyle.lightPurple)
                .font(.inter(.caption, .bold))
                .tracking(1.8)
                .foregroundStyle(LineupStyle.field)
            Text(title).foregroundStyle(LineupStyle.lightPurple)
                .font(.inter(50, .heavy))
                .foregroundStyle(LineupStyle.text)
            if let detail {
                Text(detail).foregroundStyle(LineupStyle.lightPurple)
                    .font(.inter(.title3))
                    .foregroundStyle(LineupStyle.secondary)
            }
        }
    }
}

/// A group's caption over a list of choices, in the panels' header type:
/// light grey and heavy, at each platform's size.
struct LineupGroupHeading: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        content.font(.inter(18, .heavy)).tracking(LineupPanelStyle.headerTracking)
            .textCase(.uppercase)
            .foregroundStyle(LineupPanelStyle.caption)
        #else
        content.font(.inter(15, .heavy)).tracking(0.4)
            .textCase(.uppercase)
            .foregroundStyle(LineupPanelStyle.caption)
        #endif
    }
}

/// A game card's ground: near-black, each team's colour glowing in from its
/// own side and falling away toward the middle and the foot, so the crests
/// and the score sit on dark. One look for every game card, phone and TV.
struct SportsCardWash: View {
    let away: Color
    let home: Color
    /// Below 1 for a game that's over, above it for a card under the remote.
    var strength: Double = 1
    /// Single-color continuous wash (no dark center seam) for single-event cards
    /// like UFC, F1, NASCAR, Tennis tournaments, and NFL RedZone.
    var unified: Bool = false

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.037, blue: 0.047)
            if unified {
                LinearGradient(stops: [
                    .init(color: away.opacity(0.46 * strength), location: 0),
                    .init(color: away.opacity(0.32 * strength), location: 0.48),
                    .init(color: away.opacity(0.48 * strength), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            } else {
                LinearGradient(stops: [
                    .init(color: away.opacity(0.50 * strength), location: 0),
                    .init(color: away.opacity(0.16 * strength), location: 0.30),
                    .init(color: .clear, location: 0.50),
                    .init(color: home.opacity(0.16 * strength), location: 0.70),
                    .init(color: home.opacity(0.50 * strength), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.36)], startPoint: .center, endPoint: .bottom)
        }
    }
}
