import SwiftUI
import UIKit
import LineupAetherPlayback
import LineupMPVPlayback

/// What the player says about a recorded title, in the corner its controls
/// keep for that: what it is, the line under it, and a line of detail.
struct TVPlayerSynopsis {
    let title: String
    let subtitle: String?
    let detail: String?
    var artworkURL: String? = nil
    /// A film or show from a media server, whose logo sits above the seek
    /// bar. Needs the media library in the environment.
    var logoItem: MediaItem? = nil
}

/// The episode after the one playing, offered in the player's last half
/// minute. Choosing it plays it at once, on the best stream there is.
struct TVNextEpisodeOffer {
    /// Its season and number, as S02E05.
    let code: String?
    let title: String
    let play: () -> Void
}

/// One episode of the season playing, in the player's Episodes row.
struct TVEpisodeChoice: Identifiable {
    let id: String
    /// Its season and number, as S3: E5.
    let code: String?
    /// Its length, as 58 min.
    let runtime: String?
    let title: String
    let image: URL?
    let isCurrent: Bool
    let watched: Bool
    /// How far into it the viewer got, from 0 to 1, when it was begun and
    /// not finished.
    let progress: Double?
    /// Plays it at once, on the best stream there is, as Next Episode does.
    let play: () -> Void
}

/// The season playing, for the player's Episodes button: what it is called,
/// and its episodes, fetched as the player opens.
struct TVEpisodeList {
    let season: String?
    let load: @MainActor () async -> [TVEpisodeChoice]
}

/// The Episodes row, while it is up: the season, its episodes as far as they
/// have come, and what choosing one and going Back do.
private struct TVEpisodesShown {
    let season: String?
    let episodes: [TVEpisodeChoice]
    let loading: Bool
    let choose: (TVEpisodeChoice) -> Void
    let close: () -> Void
}

/// The season's episodes in the lower part of the player, in place of the
/// seek bar and buttons, as Apple's own player has them: a grey panel only as
/// tall as its row, running off the right of the screen, each episode on its
/// still with its number, length and name. Select plays one; Back puts the
/// controls back.
private struct TVEpisodesPanel: View {
    let row: TVEpisodesShown
    let focus: FocusState<TVPlayerControl?>.Binding

    /// Inside the panel, before the first still and between stills.
    static let gutter: CGFloat = 30
    /// How far the panel runs past the right of the screen, so it has no
    /// right edge of its own.
    static let overhang: CGFloat = 60

    /// Where the remote lands as the row opens: the episode after the one
    /// playing, else the one playing, else the first.
    static func landing(in episodes: [TVEpisodeChoice]) -> String? {
        guard let current = episodes.firstIndex(where: \.isCurrent) else { return episodes.first?.id }
        return episodes.indices.contains(current + 1) ? episodes[current + 1].id : episodes[current].id
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("Episodes").font(.inter(32, .bold)).foregroundStyle(LineupPresentationStyle.text)
                if let season = row.season {
                    Text(season).font(.inter(22, .semibold)).foregroundStyle(LineupPresentationStyle.secondary)
                }
            }
            .padding(.horizontal, Self.gutter + 4).padding(.top, 26)
            if row.episodes.isEmpty {
                // Somewhere for the remote to be while the list comes, or
                // when the server has none to give.
                TVSelectable(scale: LineupStyle.controlLift, action: row.close) {
                    Text(row.loading ? "Finding this season's episodes…" : "No other episodes in this season")
                        .font(.inter(22, .medium)).foregroundStyle(LineupPanelStyle.caption)
                        .padding(.horizontal, 18).frame(height: 60)
                }
                .focused(focus, equals: .episode(""))
                .padding(.horizontal, Self.gutter - 4).padding(.top, 18).padding(.bottom, 30)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // The gap sits before each still, inside its id, so
                        // the one scrolled to lands a gap in from the edge
                        // rather than against it.
                        // Not lazy: a season is a couple of dozen at most,
                        // and the one scrolled to must be there to be found.
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(row.episodes) { episode in
                                TVEpisodeTile(episode: episode, focus: focus) { row.choose(episode) }
                                    .padding(.leading, Self.gutter)
                                    .id(episode.id)
                            }
                        }
                        .padding(.trailing, Self.gutter + Self.overhang)
                        // Room for the lift of the one the remote is on.
                        .padding(.top, 22).padding(.bottom, 30)
                    }
                    // Its own height, not all the screen offers: a sideways
                    // scroll view takes every point it is given.
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear {
                        if let landing = Self.landing(in: row.episodes) { proxy.scrollTo(landing, anchor: .leading) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LineupPresentationStyle.row.opacity(0.94), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(shape)
        .padding(.trailing, -Self.overhang)
        .focusSection()
        .onExitCommand(perform: row.close)
    }
}

/// Where the episode playing has got to, over the Episodes row: the time,
/// and a pause mark while it is paused.
private struct TVEpisodesClock: View {
    @ObservedObject var controller: TVPlaybackController
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(TVSeekBar.clock(clock.elapsed)).font(.interDigits(28, .semibold))
            if !controller.isPlaying {
                Image(systemName: "pause.fill").font(.system(size: 22, weight: .bold, design: .rounded))
            }
            if controller.duration > 0 {
                Text("−" + TVSeekBar.clock(max(0, controller.duration - clock.elapsed)))
                    .font(.interDigits(22, .medium)).opacity(0.66)
            }
        }
        .foregroundStyle(LineupStyle.mediaText)
        .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
    }
}

/// One episode in the row: its still, marked when it is the one playing or
/// one already watched, and its number, length and name under it. The one
/// the remote is on lifts, with a white rim round its still.
private struct TVEpisodeTile: View {
    let episode: TVEpisodeChoice
    let focus: FocusState<TVPlayerControl?>.Binding
    let action: () -> Void

    static let still = CGSize(width: 396, height: 223)

    var body: some View {
        let selected = focus.wrappedValue == .episode(episode.id)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [LineupPresentationStyle.row, LineupPresentationStyle.card],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    LineupArtView(url: episode.image, width: Self.still.width) { loaded in
                        if let loaded { loaded.resizable().scaledToFill() }
                        else {
                            Image(systemName: "film").font(.system(size: 38, weight: .light, design: .rounded))
                                .foregroundStyle(LineupPresentationStyle.secondary)
                        }
                    }
                    if let progress = episode.progress, !episode.isCurrent {
                        LineupProgressBar(value: progress, height: 6, track: .white.opacity(0.28))
                            .padding(.horizontal, 14).padding(.bottom, 14)
                    }
                }
                .frame(width: Self.still.width, height: Self.still.height)
                .clipShape(shape)
                .overlay(shape.strokeBorder(selected ? Color.white : Color.white.opacity(0.1),
                                            lineWidth: selected ? 4 : 1))
                .overlay(alignment: .topLeading) { mark.padding(12) }
                .shadow(color: .black.opacity(selected ? 0.5 : 0), radius: selected ? 22 : 0, y: selected ? 12 : 0)
                VStack(alignment: .leading, spacing: 3) {
                    let facts = [episode.code, episode.runtime].compactMap { $0 }
                    if !facts.isEmpty {
                        Text(facts.joined(separator: " · "))
                            .font(.interDigits(21, .semibold)).foregroundStyle(LineupPanelStyle.caption)
                    }
                    Text(episode.title).font(.inter(25, .bold)).foregroundStyle(LineupPresentationStyle.text)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
                .frame(width: Self.still.width, alignment: .leading)
            }
            .scaleEffect(selected ? 1.05 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.82), value: selected)
        }
        // The tile draws its own focus, so tvOS's plate would sit on top of
        // it as a second, larger highlight.
        .lineupFlatButton().focused(focus, equals: .episode(episode.id)).focusEffectDisabled()
        .accessibilityLabel([episode.code, episode.title, episode.isCurrent ? "playing now" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder private var mark: some View {
        if episode.isCurrent {
            Text("NOW PLAYING")
                .font(.inter(14, .heavy)).tracking(0.8)
                .foregroundStyle(LineupPresentationStyle.text)
                .padding(.horizontal, 12).frame(height: 28)
                .background(LineupPresentationStyle.card.opacity(0.9), in: Capsule())
        } else if episode.watched {
            Image(systemName: "checkmark").font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(LineupPresentationStyle.ground)
                .frame(width: 30, height: 30)
                .background(LineupStyle.lightPurple, in: Circle())
        }
    }
}

/// Next Episode, in the bottom corner over the picture: a panel with the
/// panels' header, the episode's number and name, and Play Now. The whole
/// card is the button; Back sends it away.
private struct TVNextEpisodeCard: View {
    let offer: TVNextEpisodeOffer
    var focused: FocusState<Bool>.Binding
    let play: () -> Void
    let decline: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LineupPanelStyle.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            LineupPanelHeader("Next Episode", systemImage: "forward.end.fill")
                .padding(.bottom, 14)
            Rectangle().fill(LineupStyle.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                if let code = offer.code {
                    Text(code).font(.interDigits(18, .heavy)).tracking(LineupPanelStyle.headerTracking)
                        .foregroundStyle(LineupPanelStyle.quiet)
                }
                Text(offer.title).font(.inter(28, .bold)).foregroundStyle(LineupStyle.text)
                    .lineLimit(2)
            }
            .padding(.top, 16)
            HStack(spacing: 10) {
                Image(systemName: "play.fill").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("Play Now").font(.inter(22, .bold))
            }
            .foregroundStyle(LineupStyle.onHighlight)
            .padding(.horizontal, 26).frame(height: 56)
            .background(LineupStyle.highlight, in: Capsule())
            .padding(.top, 20)
        }
        .padding(LineupPanelStyle.inset)
        .frame(width: 520, alignment: .leading)
        .background(LineupPanelStyle.fill.opacity(0.96), in: shape)
        .lineupFocusLayer(focused.wrappedValue, in: shape, lifts: false)
        // Over the picture, a clear rise rather than a frame.
        .brightness(focused.wrappedValue ? 0.12 : 0)
        .scaleEffect(focused.wrappedValue ? 1.08 : 1)
        .animation(.easeOut(duration: 0.18), value: focused.wrappedValue)
        .contentShape(shape)
        .focusable()
        .focused(focused)
        .focusEffectDisabled()
        .onTapGesture(perform: play)
        .onExitCommand(perform: decline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Next episode, \(offer.code.map { $0 + ", " } ?? "")\(offer.title)")
        .accessibilityAddTraits(.isButton)
    }
}

/// What Skip does: the end of the recap or the intro the picture is in.
struct TVSkipAction: Equatable {
    enum Kind: Hashable { case intro, recap }
    let kind: Kind
    let destination: Double
    var title: String { kind == .recap ? "Skip Recap" : "Skip Intro" }

    static func active(segments: MobilePlaybackSegments?, position: Double, duration: Double,
                       introEnabled: Bool, recapEnabled: Bool,
                       recentlySkipped: TVSkipAction?) -> TVSkipAction? {
        guard let segments, duration > 0 else { return nil }
        let candidate: TVSkipAction?
        if recapEnabled, let to = segments.recap?.destination(at: position, duration: duration) {
            candidate = TVSkipAction(kind: .recap, destination: to)
        } else if introEnabled, let to = segments.intro?.destination(at: position, duration: duration) {
            candidate = TVSkipAction(kind: .intro, destination: to)
        } else {
            candidate = nil
        }
        guard let candidate else { return nil }
        if recentlySkipped == candidate, position >= candidate.destination - 4 {
            return nil
        }
        return candidate
    }
}

/// Skip Intro or Skip Recap, in the bottom corner over the picture: a direct
/// focusable control (matching Next Episode and the seek bar) so Siri Remote
/// Select clicks always execute `skip` cleanly and Back declines the segment.
private struct TVSkipSegmentButton: View {
    let action: TVSkipAction
    var focused: FocusState<Bool>.Binding
    let skip: () -> Void
    let decline: () -> Void
    let onMove: (MoveCommandDirection) -> Void

    var body: some View {
        let shape = Capsule()
        let isFocused = focused.wrappedValue
        HStack(spacing: 14) {
            LineupIconTile(symbol: "forward.end.fill", size: 38)
            Text(action.title)
                .font(.inter(24, .bold))
                .foregroundStyle(isFocused ? Color.white : LineupStyle.mediaText)
        }
        .padding(.leading, 14).padding(.trailing, 32)
        .frame(height: 68)
        // The panel stays behind the light, so the words read over any picture.
        .background(LineupPanelStyle.fill.opacity(0.94), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .lineupFocusLight(isFocused, in: shape)
        .lineupShadow(isFocused ? .lifted : .resting)
        .scaleEffect(isFocused ? 1.08 : 1)
        .animation(.spring(response: 0.16, dampingFraction: 0.78), value: isFocused)
        .contentShape(shape)
        .focusable()
        .focused(focused)
        .focusEffectDisabled()
        .onTapGesture(perform: skip)
        .onExitCommand(perform: decline)
        .onMoveCommand(perform: onMove)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(.isButton)
    }
}

/// A film's credits, with a scene after them: said in the corner, and
/// gone when the scene begins.
private struct TVPostCreditsNotice: View {
    var body: some View {
        let shape = Capsule()
        HStack(spacing: 12) {
            LineupIconTile(symbol: "film.stack", size: 32)
            Text("Post-credit scene ahead").font(.inter(20, .semibold)).foregroundStyle(LineupStyle.text)
        }
        .padding(.leading, 10).padding(.trailing, 24)
        .frame(height: 54)
        .background(LineupPanelStyle.fill.opacity(0.94), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct TVPlaybackPlaceKey: EnvironmentKey {
    static let defaultValue: TVPlaybackPlace = .library
}

extension EnvironmentValues {
    /// The tab a player is opened in, for that tab's playback engine. Each
    /// tab says which it is; a title's streams are opened by the same screen
    /// from the Library, Search and Settings, so this is how it knows.
    var tvPlaybackPlace: TVPlaybackPlace {
        get { self[TVPlaybackPlaceKey.self] }
        set { self[TVPlaybackPlaceKey.self] = newValue }
    }
}

struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SportsLibrary.self) private var library
    /// The tab it was opened from, whose engine it plays with.
    @Environment(\.tvPlaybackPlace) private var place
    let urls: [URL]
    var title: String = "Live TV"
    var program: CurrentProgram? = nil
    var isLive = true
    var initialPosition: TimeInterval? = nil
    var expectedDuration: TimeInterval? = nil
    var nativeSiloPlayback: SiloPlaybackSession? = nil
    var preserveURLOrder: Bool = false
    var onProgress: ((TimeInterval, TimeInterval) -> Void)? = nil
    var onTrackingSample: ((LibraryPlaybackSample) -> Void)? = nil
    var game: SportsGame? = nil
    var channelID: Int? = nil
    /// For a Library title: its show, episode and details, which the stream
    /// URL and name alone cannot say.
    var synopsis: TVPlayerSynopsis? = nil
    /// The channels Up and Down step through, in the order the screen it
    /// was opened from lists them. Empty: Up and Down just bring up the
    /// controls.
    var lineup: [XtreamStream] = []
    /// Told when the viewer moves to another channel, so the screen beneath
    /// can show that channel when full screen closes.
    var onChannelChange: ((XtreamStream) -> Void)? = nil
    /// An episode's next one, offered in the last half minute.
    var nextEpisode: TVNextEpisodeOffer? = nil
    /// Told when the title played to its end, before the player closes, so
    /// the screen beneath can lead on from it.
    var onReachedEnd: (() -> Void)? = nil
    private let onClose: (() -> Void)?
    /// A Library title's intro, recap and credits from IntroDB, as the
    /// phone's player has them.
    var segmentsLookup: (() async -> MobilePlaybackSegments?)? = nil
    /// A Library title as OpenSubtitles knows it, for Find Subtitles Online.
    var subtitleIdentityLookup: (() async -> MobileSubtitleIdentity?)? = nil
    /// An episode's show: its sound and subtitles are kept for the next one.
    var trackMemoryShow: String? = nil
    /// The server's scrubbing thumbnails for the copy playing, where it
    /// has them.
    var seekPreviewLookup: (() async -> MobileSeekPreviewSource?)? = nil
    private let sourceChapters: [PlaybackChapter]
    @State private var playbackOptionsOpen = false
    @AppStorage("Lineup.player.autoPlayNext.v1") private var autoPlayNext = false
    private var chapters: [PlaybackChapter] {
        guard !isLive else { return [] }
        return PlaybackChapter.ordered(sourceChapters.isEmpty ? controller.chapters : sourceChapters,
                                       duration: controller.duration)
    }

    /// An episode's season, for the Episodes button.
    var episodeList: TVEpisodeList? = nil
    /// The season's episodes, once fetched.
    @State private var episodeChoices: [TVEpisodeChoice] = []
    @State private var episodesLoaded = false
    /// The Episodes row is up in place of the seek bar and buttons.
    @State private var episodesShown = false
    @State private var findingSubtitles = false
    @State private var subtitleSettingsShown = false
    @State private var onlineSubtitleSession = UUID()
    /// Holds the thumbnails without the player redrawing for each one: only
    /// the seek bar watches them.
    @StateObject private var seekPreview = MobileSeekPreviewSession()
    @StateObject private var controller: TVPlaybackController
    @ObservedObject private var alerts = GameAlertCenter.shared
    /// The channel on screen, which Up and Down change.
    @State private var currentChannel: XtreamStream?
    /// The channel before it, for Last Channel.
    @State private var previousChannel: XtreamStream?
    /// What the guide says is on the channel on screen.
    @State private var channelProgram: CurrentProgram?
    /// The game being watched, which an alert about it would be no news of.
    @State private var watchingGame: SportsGame?
    /// A game recovered from exact, current channel evidence when playback was
    /// opened from the Guide without a Sports-tab event attached.
    @State private var channelStatsGame: SportsGame?
    @State private var statsResolvedChannelID: Int?
    /// The channel just moved to, named for a moment over the picture.
    @State private var channelBanner: XtreamStream?
    @State private var bannerTask: Task<Void, Never>?
    /// The viewer has moved off the channel full screen opened on. A
    /// preview's player isn't given back playing someone else's channel.
    @State private var channelChanged = false
    /// Opened on a recording or from the programme's start rather than
    /// live; each is acted on once, when the channel's recording is ready.
    @State private var openingRecording: CatchUpProgramme?
    @State private var openingStartOver: Bool
    /// The preview's player, already playing, rather than one of its own.
    /// It is not opened here, and closing full screen gives it back to the
    /// preview still playing rather than stopping it.
    @State private var continuesPreview: Bool
    /// What the preview does when its channel fails, put back with it.
    @State private var previewFailover: TVPlaybackController.FailoverContext? = nil
    @State private var choosingGame: SportsGame? = nil
    @State private var pickedChannel: TVPickedChannel? = nil
    @State private var scopingChannel: TVPickedChannel? = nil
    @State private var chosenTitle: String? = nil
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>? = nil
    /// A subtitle, audio, video or quality list is open. The controls stay up
    /// until it closes: the lists hang off the controls, so hiding them on the
    /// usual timer closed a list before anything could be chosen in it.
    @State private var chooserOpen = false
    @FocusState private var focusedControl: TVPlayerControl?
    @State private var preferredFocus: TVPlayerControl?
    @FocusState private var surfaceFocused: Bool
    /// In the last half minute of an episode with one after it.
    @State private var nextEpisodeDue = false
    /// The viewer pressed Back on Next Episode: it stays away.
    @State private var nextEpisodeDeclined = false
    @FocusState private var nextEpisodeFocused: Bool
    /// The title's intro, recap and credits, once IntroDB has answered.
    @State private var segments: MobilePlaybackSegments?
    /// Skip Intro or Skip Recap, while the picture is inside one.
    @State private var skipAction: TVSkipAction?
    /// The segment most recently skipped, so an early-landing keyframe does
    /// not flash the Skip button back on screen.
    @State private var recentlySkipped: TVSkipAction?
    /// The segments the viewer pressed Back on: their prompts stay away.
    @State private var declinedSkips: Set<TVSkipAction.Kind> = []
    @FocusState private var skipFocused: Bool
    /// The credits of a film with a scene after them.
    @State private var postCreditsAhead = false
    @AppStorage("Lineup.library.introDB.v1") private var introEnabled = true
    @AppStorage("Lineup.library.skipRecaps.v1") private var recapEnabled = true
    @AppStorage("Lineup.library.creditsPrompt.v1") private var creditsEnabled = true
    @AppStorage("Lineup.library.postCreditsNotice.v1") private var postCreditsEnabled = true
    @State private var lastReportedPosition: TimeInterval = 0
    /// A replay: the recording or nothing. Without a recording to play it
    /// says so, rather than going to the channel live.
    var recordingOnly = false
    /// The player is closing because the viewer or the film said so. Any other
    /// way of going -- the screens around it torn down -- is noted in the log
    /// as such, because that is the one nobody asked for.
    @State private var closing = false
    @State private var liveSessionToken: UUID?
    /// The live stats beside the picture, for a game ESPN keeps an account
    /// of, and the scoreboard reading that keeps them in step.
    @StateObject private var gameStats = MobileGameStats()
    @StateObject private var autoSync = MobileAutoSync()
    /// Open from one game to the next, until the viewer closes them.
    @AppStorage("Lineup.tv.liveStats.v1") private var statsWanted = false
    /// The remote on the stats' sync chip, as it comes into the panel.
    @FocusState private var statsEntryFocused: Bool
    @State private var remotePlayerID = UUID()
    /// Slide-up live quick-switcher drawer (Matches / Favorites / Recent).
    @State private var liveDrawerTab: TVLiveDrawerTab? = nil

    private var liveDrawerMatches: [SportsGame] {
        library.games(for: nil).filter { game in
            guard game.isLive else { return false }
            if case .play = library.preferredChannel(for: game) { return true }
            return false
        }
    }

    private var showsLiveDrawerButton: Bool {
        // The matches last: finding them puts every live game to its channel,
        // and this is asked each time the player is drawn.
        isLive && (!library.recentStreams.isEmpty || !library.favoriteStreams.isEmpty || !liveDrawerMatches.isEmpty)
    }

    private var isCurrentChannelFavorite: Bool {
        guard let currentChannel else { return false }
        return library.isFavorite(currentChannel)
    }

    private func toggleCurrentFavorite() {
        guard let currentChannel else { return }
        if library.isFavorite(currentChannel) {
            library.removeFavorite(currentChannel)
        } else {
            library.addFavorite(currentChannel)
        }
        keepControlsVisible()
    }

    private func openLiveDrawer() {
        if !liveDrawerMatches.isEmpty {
            liveDrawerTab = .matches
        } else if !library.favoriteStreams.isEmpty {
            liveDrawerTab = .favorites
        } else {
            liveDrawerTab = .recent
        }
        chooserChanged(true)
    }

    private func closeLiveDrawer() {
        liveDrawerTab = nil
        chooserChanged(false)
        revealControls(focus: true, on: .liveDrawer)
    }

    private var remotePlayerSnapshot: TVRemotePlayerSnapshot {
        let displayTitle = controller.activeChannelName ?? chosenTitle ?? synopsis?.title ?? title
        let displaySubtitle = channelProgram?.title ?? synopsis?.subtitle
        let artwork = [synopsis?.artworkURL, currentChannel?.streamIcon, game?.homeLogo]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return TVRemotePlayerSnapshot(
            isPlaying: controller.isPlaying,
            isLive: isLive,
            isMuted: controller.isMuted,
            title: displayTitle,
            subtitle: displaySubtitle,
            artworkURL: artwork,
            elapsed: controller.elapsed,
            duration: controller.duration,
            engine: controller.engineKind,
            statsAvailable: statsGame != nil,
            statsShown: statsShown,
            lastChannelName: lastChannel?.name
        )
    }

    init(urls: [URL], title: String = "Live TV", program: CurrentProgram? = nil, isLive: Bool = true,
         initialPosition: TimeInterval? = nil, expectedDuration: TimeInterval? = nil,
         nativeSiloPlayback: SiloPlaybackSession? = nil,
         preserveURLOrder: Bool = false,
         onProgress: ((TimeInterval, TimeInterval) -> Void)? = nil,
         onTrackingSample: ((LibraryPlaybackSample) -> Void)? = nil,
         game: SportsGame? = nil, channelID: Int? = nil, synopsis: TVPlayerSynopsis? = nil,
         channel: XtreamStream? = nil, lineup: [XtreamStream] = [],
         recording: CatchUpProgramme? = nil, startsOver: Bool = false, recordingOnly: Bool = false,
         onChannelChange: ((XtreamStream) -> Void)? = nil,
         nextEpisode: TVNextEpisodeOffer? = nil, onReachedEnd: (() -> Void)? = nil,
         segmentsLookup: (() async -> MobilePlaybackSegments?)? = nil,
         subtitleIdentityLookup: (() async -> MobileSubtitleIdentity?)? = nil,
         trackMemoryShow: String? = nil,
         seekPreviewLookup: (() async -> MobileSeekPreviewSource?)? = nil,
         sourceChapters: [PlaybackChapter] = [],
         episodes: TVEpisodeList? = nil, onClose: (() -> Void)? = nil,
         continuing preview: TVPreviewHandoff? = nil, playbackController: TVPlaybackController? = nil) {
        self.urls = urls
        self.title = title
        self.program = program
        self.isLive = isLive
        self.initialPosition = initialPosition
        self.expectedDuration = expectedDuration
        self.nativeSiloPlayback = nativeSiloPlayback
        self.preserveURLOrder = preserveURLOrder
        self.onProgress = onProgress
        self.onTrackingSample = onTrackingSample
        self.game = game
        self.channelID = channelID
        self.synopsis = synopsis
        self.lineup = lineup
        self.onChannelChange = onChannelChange
        self.nextEpisode = nextEpisode
        self.onReachedEnd = onReachedEnd
        self.onClose = onClose
        self.segmentsLookup = segmentsLookup
        self.subtitleIdentityLookup = subtitleIdentityLookup
        self.trackMemoryShow = trackMemoryShow
        self.seekPreviewLookup = seekPreviewLookup
        self.sourceChapters = sourceChapters
        self.episodeList = episodes
        self.recordingOnly = recordingOnly
        _controller = StateObject(wrappedValue: preview?.controller ?? playbackController ?? TVPlaybackController())
        _continuesPreview = State(initialValue: preview != nil)
        _currentChannel = State(initialValue: channel)
        _channelProgram = State(initialValue: program)
        _watchingGame = State(initialValue: game)
        _openingRecording = State(initialValue: recording)
        _openingStartOver = State(initialValue: startsOver)
    }

    /// An alert about a game other than the one being watched.
    private var visibleAlert: GameAlert? {
        guard isLive, let alert = alerts.current, alert.game.id != watchingGame?.id else { return nil }
        return alert
    }

    /// The channel Last Channel goes back to: the one before this in full
    /// screen, else the last one watched anywhere.
    private var lastChannel: XtreamStream? {
        guard isLive else { return nil }
        if let previousChannel, previousChannel.id != currentChannel?.id { return previousChannel }
        return library.recentStreams.first { $0.id != currentChannel?.id }
    }

    /// The game the stats can follow: one ESPN keeps an account of, on a
    /// channel. Guide playback has no event context, so it may use the unique
    /// live event that the current channel is verified to carry.
    private var statsGame: SportsGame? {
        guard isLive else { return nil }
        if let watchingGame, MobileGameStats.supports(watchingGame) { return watchingGame }
        guard watchingGame == nil, statsResolvedChannelID == currentChannel?.id else { return nil }
        return channelStatsGame
    }
    private var statsResolutionKey: String {
        "\(currentChannel?.id ?? -1)|\(watchingGame?.id ?? "")|\(library.gamesRevision)|\(library.guideRevision)|\(library.activeProfile?.id.uuidString ?? "")"
    }
    private var statsShown: Bool { statsWanted && statsGame != nil }
    /// The room the stats take from the right of the screen. The picture,
    /// the controls and anything over them keep the rest.
    private var statsInset: CGFloat { statsShown ? TVGameStatsPanel.width : 0 }
    private var statsChannelID: Int? { currentChannel?.id ?? channelID }
    private var statsFollowKey: String { "\(statsGame?.id ?? "")|\(statsChannelID ?? -1)" }
    private var autoSyncKey: String { statsFollowKey + "|\(statsShown)|\(autoSync.isEnabled)" }

    var body: some View {
        ZStack {
            // Narrowed by a value, never by a modifier that comes and goes:
            // the surface keeps its identity, and VLC its drawable.
            TVHostedSurface(controller: controller, fullScreen: true)
                .overlay { TVAmbientGlow(controller: controller, allowCapture: !isLive) }
                .overlay { TVPlaybackStatus(controller: controller) }
                .padding(.trailing, statsInset)
                .background(Color.black).ignoresSafeArea()
            // Keep the remote target mounted while the stream changes, but let
            // Skip Intro, Next Episode, and Playback Options own focus cleanly
            // when they are visible over a bare picture.
            Color.clear
                .contentShape(Rectangle())
                .focusable((!controlsVisible && !showsSkip && !showsNextEpisode && !playbackOptionsOpen)
                           || controller.error != nil)
                .focused($surfaceFocused)
                .onMoveCommand(perform: moveWithControlsHidden)
                .onTapGesture {
                    if let alert = visibleAlert { watch(alert.game) } else { revealControls(focus: true) }
                }
                .padding(.trailing, statsInset)
            if controlsVisible && controller.error == nil && !playbackOptionsOpen {
                TVPlayerChrome(title: controller.activeChannelName ?? chosenTitle ?? title,
                    channelIconURL: currentChannel?.streamIcon.flatMap(URL.init(string:)),
                    program: channelProgram, synopsis: synopsis, isLive: isLive, controller: controller,
                    focusedControl: $focusedControl, preferredFocus: preferredFocus,
                    lastChannelName: lastChannel?.name,
                    alert: visibleAlert, onInteraction: keepControlsVisible,
                    // Moving from one control to the next is using the
                    // controls. The countdown used to run from when they
                    // appeared, so they went away under a viewer still
                    // looking through them.
                    onFocusMoved: { if controlsVisible { scheduleAutoHide() } },
                    onManualSeek: { recentlySkipped = nil },
                    onLastChannel: { if let lastChannel { tune(lastChannel) } },
                    onWatchAlert: { if let alert = visibleAlert { watch(alert.game) } },
                    onChooseChannel: chooseChannelAction,
                    isFavorite: isCurrentChannelFavorite,
                    onToggleFavorite: isLive && currentChannel != nil ? toggleCurrentFavorite : nil,
                    onShowLiveDrawer: showsLiveDrawerButton ? openLiveDrawer : nil,
                    liveDrawer: liveDrawerTab.map { tab in
                        TVLiveDrawerShown(
                            tab: tab,
                            matches: liveDrawerMatches,
                            favorites: library.favoriteStreams,
                            recents: library.recentStreams,
                            currentChannelID: currentChannel?.id,
                            currentGameID: watchingGame?.id,
                            selectTab: { liveDrawerTab = $0 },
                            chooseChannel: { stream in
                                closeLiveDrawer()
                                tune(stream)
                            },
                            chooseGame: { game in
                                closeLiveDrawer()
                                watch(game)
                            },
                            close: closeLiveDrawer
                        )
                    },
                    statsShown: statsShown,
                    onToggleStats: statsGame == nil ? nil : toggleStats,
                    seekPreview: seekPreview.store,
                    chapters: chapters, onOptions: openPlaybackOptions,
                    onClose: { close(because: "Close selected") },
                    onShowEpisodes: showsEpisodesButton ? showEpisodes : nil,
                    episodes: episodesShown
                        ? TVEpisodesShown(season: episodeList?.season, episodes: episodeChoices,
                                          loading: !episodesLoaded, choose: chooseEpisode, close: closeEpisodes)
                        : nil,
                    onUpToPlaybackOffer: showsNextEpisode || showsSkip ? { focusPicture() } : nil)
                    .padding(.trailing, statsInset)
                    .transition(.opacity)
            }
            if playbackOptionsOpen, controller.error == nil {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
                PlaybackOptionsPanel(tabs: PlaybackOptionsTab.allCases.filter { $0 != .chapters || !chapters.isEmpty },
                                     close: closePlaybackOptions, rows: playbackOptionRows)
                    .frame(maxWidth: 1280)
                    .padding(.horizontal, 72).padding(.top, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
            if statsShown, let statsGame {
                TVGameStatsPanel(stats: gameStats, autoSync: autoSync, game: statsGame,
                                 entry: $statsEntryFocused, onClose: closeStats)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .ignoresSafeArea()
                    .transition(.move(edge: .trailing))
            }
            if !controlsVisible, let channelBanner {
                TVChannelBanner(stream: channelBanner, program: channelProgram)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 72).padding(.top, 56)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let alert = visibleAlert {
                TVGameAlertBanner(alert: alert, selectWatches: !controlsVisible)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.leading, 72).padding(.trailing, 72 + statsInset).padding(.top, 56)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if showsNextEpisode, let nextEpisode {
                TVNextEpisodeCard(offer: nextEpisode, focused: $nextEpisodeFocused,
                                  play: { playNext(nextEpisode) },
                                  decline: declineNextEpisode)
                    .onAppear {
                        if !controlsVisible {
                            Task { @MainActor in await Task.yield(); if showsNextEpisode && !controlsVisible { nextEpisodeFocused = true } }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    // Above the seek bar and buttons while they are up, so
                    // Up from the seek bar reaches it.
                    .padding(.trailing, 80 + statsInset).padding(.bottom, controlsVisible ? 360 : 72)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            if let skipAction, showsSkip {
                TVSkipSegmentButton(action: skipAction, focused: $skipFocused,
                                    skip: { skip(skipAction) },
                                    decline: { declineSkip(skipAction) }) { direction in
                    if direction == .down && controlsVisible { focusAfterSkip() }
                    else if !controlsVisible { moveWithControlsHidden(direction) }
                }
                .onAppear {
                    if !controlsVisible {
                        Task { @MainActor in await Task.yield(); if showsSkip && !controlsVisible { skipFocused = true } }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                // Above the seek bar and buttons while they are up.
                .padding(.trailing, 80).padding(.bottom, controlsVisible ? 360 : 72)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            if postCreditsAhead && controller.error == nil && !controller.isScrubbing {
                TVPostCreditsNotice()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 80).padding(.top, 56)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if urls.isEmpty {
                Text("This stream is unavailable").font(.inter(.title2))
                    .foregroundStyle(LineupStyle.mediaText).padding(60)
            }
        }
        .background(Color.black)
        .lineupFullScreenCover(item: $choosingGame, onDismiss: {
            scopingChannel = library.asksScope(for: pickedChannel)
            pickedChannel = nil
        }) { game in
            ManualGameChannelPicker(game: game) { chosen in
                library.saveGameSelection(chosen, for: game)
                pickedChannel = TVPickedChannel(game: game, stream: chosen, startsMultiview: false)
                choosingGame = nil
                tune(chosen, for: game)
            }
        }
        .channelScopePrompt($scopingChannel)
        .onPlayPauseCommand { controller.togglePlayback(); revealControls() }
        // Back clears the controls first, as Apple's own player does, and
        // closes the player from there. One press used to end the film even
        // when it was only meant to clear the screen.
        .onExitCommand {
            if playbackOptionsOpen {
                closePlaybackOptions()
            } else if episodesShown {
                closeEpisodes()
            } else if controlsVisible && controller.error == nil {
                hideControls()
            } else {
                close(because: "Back pressed")
            }
        }
        .onAppear {
            if TVAudiobookPlayer.shared.isPlaying {
                TVAudiobookPlayer.shared.pause()
            }
            if isLive, liveSessionToken == nil {
                liveSessionToken = library.beginLivePlaybackSession()
            }
            if continuesPreview { previewFailover = controller.failover }
            controller.libraryTrackingEvent = onTrackingSample
            controller.configureSiloPlayback(nativeSiloPlayback)
            if let game {
                configureGameFailover(controller, game: game, library: library) { choosingGame = game }
            }
            controller.watched = .fullScreen
            // Nothing plays under full screen but its own player: two would
            // be two sounds at once.
            TVPreviewHandoff.stopPreviews(except: controller)
            // Its tab's engine, before anything opens on it. A preview's own
            // player already has its tab.
            if !continuesPreview { controller.place = place }
            if continuesPreview && controller.isOpen {
                PlaybackJournal.shared.note(openingNote + ", carried on from the preview")
            } else if openingRecording != nil || openingStartOver {
                // Opened by the task below, once the channel's recording can
                // be addressed.
                PlaybackJournal.shared.note(openingNote)
            } else {
                PlaybackJournal.shared.note(openingNote)
                controller.remembersTracks(forShow: isLive ? nil : trackMemoryShow)
                controller.start(urls: urls, initialPosition: isLive ? nil : initialPosition,
                                 channelID: channelID, isLive: isLive, expectedDuration: expectedDuration,
                                 preserveURLOrder: preserveURLOrder)
            }
            if isLive, let currentChannel { library.recordRecentChannel(currentChannel) }
            if continuesPreview { controller.lentToFullScreen = true }
            revealControls(focus: true)
            TVRemoteHost.shared.attachPlayer(
                id: remotePlayerID,
                bridge: TVRemotePlayerBridge(
                    playPause: { controller.togglePlayback() },
                    seekBy: { seconds in controller.seek(by: seconds) },
                    goLive: { controller.goLive() },
                    toggleMute: { controller.toggleMute() },
                    toggleStats: { if statsGame != nil { toggleStats() } },
                    switchEngine: { engine in controller.switchEngine(to: engine) },
                    lastChannel: { if let lastChannel { tune(lastChannel) } },
                    closePlayer: { close(because: "Closed from iPhone remote") },
                    back: {
                        if playbackOptionsOpen {
                            closePlaybackOptions()
                        } else if episodesShown {
                            closeEpisodes()
                        } else if statsShown {
                            closeStats()
                        } else if controlsVisible && controller.error == nil {
                            hideControls()
                        } else {
                            close(because: "Back pressed from iPhone remote")
                        }
                    },
                    revealControls: { revealControls(focus: true) },
                    toggleOptions: {
                        if playbackOptionsOpen {
                            closePlaybackOptions()
                        } else if controller.error == nil {
                            openPlaybackOptions()
                        }
                    },
                    hasVisibleOverlay: {
                        controlsVisible || playbackOptionsOpen || episodesShown || statsShown || controller.error != nil
                    },
                    navigateOverlay: { direction in
                        handleRemoteOverlayNavigation(direction)
                    }
                ),
                snapshot: remotePlayerSnapshot
            )
        }
        .onDisappear {
            TVRemoteHost.shared.detachPlayer(id: remotePlayerID)
            if let token = liveSessionToken {
                liveSessionToken = nil
                library.endLivePlaybackSession(token)
            }
            if !closing {
                PlaybackJournal.shared.note("Closed by the app, not by Back or the end of the title"
                    + (isLive ? "" : " (at \(PlaybackJournal.clock(controller.elapsed)))"))
            }
            controller.finishScrubbing(resume: false)
            reportProgress(force: true)
            hideControlsTask?.cancel()
            bannerTask?.cancel()
            autoSync.stop()
            gameStats.stop()
            seekPreview.store.cancel()
            finishPlayback()
        }
        .lineupFullScreenCover(isPresented: $findingSubtitles, onDismiss: { revealControls(focus: true, on: .playbackOptions) }) {
            if let subtitleIdentityLookup {
                TVOnlineSubtitlesScreen(name: synopsis?.title ?? title, identity: subtitleIdentityLookup) { data, subtitle in
                    try await controller.addOnlineSubtitle(data, title: subtitle.title, language: subtitle.language,
                                                           session: onlineSubtitleSession)
                }
            }
        }
        .lineupFullScreenCover(isPresented: $subtitleSettingsShown, onDismiss: { revealControls(focus: true, on: .playbackOptions) }) {
            TVSubtitleSettingsScreen(controller: controller)
        }
        // The server's thumbnails for this copy, as the phone's player asks.
        .task(id: urls) {
            seekPreview.store.configure(nil)
            guard !isLive, let seekPreviewLookup else { return }
            let source = await seekPreviewLookup()
            guard !Task.isCancelled else { return }
            seekPreview.store.configure(source)
        }
        // The stats follow the game on screen from the moment it opens,
        // shown or not, so what the picture needs is there when they are.
        .task(id: statsFollowKey) { followStats() }
        .task(id: statsResolutionKey) { resolveChannelStatsGame() }
        // Auto Sync reads the scoreboard while the stats are open beside a
        // game, from whichever engine is playing it.
        .task(id: autoSyncKey) {
            guard statsShown, autoSync.isEnabled else { autoSync.stop(); return }
            // Following first: Auto Sync reads the game the stats follow.
            followStats()
            let player = controller
            autoSync.run(for: gameStats, channel: statsChannelID,
                         frames: { [weak player] in await player?.captureFrame() },
                         release: { [weak player] in player?.releaseFrameOutput() })
        }
        // Gone with the game -- another channel, or one with no account --
        // the panel leaves the remote on the picture.
        .onChange(of: statsShown) { _, shown in
            if !shown, !controlsVisible { surfaceFocused = true }
            TVRemoteHost.shared.updatePlayer(id: remotePlayerID, snapshot: remotePlayerSnapshot)
        }
        .onChange(of: remotePlayerSnapshot) { _, snapshot in
            TVRemoteHost.shared.updatePlayer(id: remotePlayerID, snapshot: snapshot)
        }
        .task(id: controller.isPlaying && !isLive) {
            guard !isLive && controller.isPlaying else { return }
            while !Task.isCancelled {
                TVRemoteHost.shared.updatePlayer(id: remotePlayerID, snapshot: remotePlayerSnapshot)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        // The channel's recording, once the server's time zone is known:
        // Start Over, rewinding, and pausing live all need it.
        .task(id: currentChannel?.id) {
            guard isLive, let stream = currentChannel else { return }
            let source = await library.catchUpSource(for: stream)
            guard currentChannel?.id == stream.id else { return }
            controller.catchUpSource = source
            if let recording = openingRecording {
                openingRecording = nil
                if source != nil {
                    controller.playRecording(of: recording)
                } else if recordingOnly {
                    controller.unavailable("This recording can't be opened from your provider right now.")
                } else {
                    startLive(stream)
                }
            } else if openingStartOver {
                openingStartOver = false
                if controller.canStartOver { controller.startOver() } else { startLive(stream) }
            }
        }
        // Keep lightweight score alerts fresh only when the viewer actually
        // follows teams; sleep first so stream startup has full bandwidth and
        // CPU, while `liveSessionToken` blocks heavy catalog/EPG downloads.
        .task(id: isLive && !library.followedTeams.isEmpty) {
            guard isLive, !library.followedTeams.isEmpty else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                library.refreshSchedule(includeTomorrow: false)
            }
        }
        .onReceive(controller.clock.$elapsed) { position in
            reportProgress(at: position)
            updateNextEpisode(at: position)
            updateSegments(at: position)
        }
        // The season's episodes, fetched as the player opens so the
        // Episodes row is full the moment it is asked for.
        .task(id: urls) {
            episodeChoices = []
            episodesLoaded = false
            guard !isLive, let episodeList else { return }
            let found = await episodeList.load()
            guard !Task.isCancelled else { return }
            episodeChoices = found
            episodesLoaded = true
        }
        .animation(.easeInOut(duration: 0.28), value: episodesShown)
        // IntroDB's answer for this title; nothing is shown until it comes.
        .task(id: urls) {
            segments = nil
            recentlySkipped = nil
            declinedSkips = []
            guard !isLive, let segmentsLookup else { return }
            let found = await segmentsLookup()
            guard !Task.isCancelled else { return }
            segments = found
        }
        // Skip takes the remote when it appears over a bare picture, so one
        // press of Select skips; with the controls up it waits above them.
        .onChange(of: showsSkip) { _, shown in
            if shown, !controlsVisible {
                Task { @MainActor in await Task.yield(); if showsSkip && !controlsVisible { focusPicture() } }
            } else if !shown, skipFocused {
                focusAfterSkip()
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsSkip)
        .animation(.easeOut(duration: 0.2), value: postCreditsAhead)
        // A film or an episode played to its end is saved as watched and the
        // player closes, as it would on the remote's Menu button; the screen
        // beneath is told first, so it can lead on to what comes next.
        .onChange(of: controller.finished) { _, finished in
            guard finished else { return }
            onReachedEnd?()
            if autoPlayNext { nextEpisode?.play() }
            close(because: "Reached the end")
        }
        // Next Episode takes the remote when it appears over the picture, so
        // one press of Select plays it.
        .onChange(of: showsNextEpisode) { _, shown in
            // It takes the remote only when nothing else has it: never from
            // under the viewer while they are using the controls.
            if shown, !controlsVisible {
                Task { @MainActor in await Task.yield(); if showsNextEpisode && !controlsVisible { nextEpisodeFocused = true } }
            }
        }
        .animation(.easeOut(duration: 0.22), value: showsNextEpisode)
        .onChange(of: controller.isPlaying) { _, playing in
            if playing {
                scheduleAutoHide()
            } else {
                hideControlsTask?.cancel()
                // Tuning and rebuffering briefly report false. Leave the
                // picture focused so the next Up or Down still tunes.
                if !isLive && !skipFocused && !nextEpisodeFocused {
                    controlsVisible = true
                }
            }
        }
        .onChange(of: skipFocused) { _, focused in
            if focused, controlsVisible { scheduleAutoHide() }
        }
        .onChange(of: controller.error) { _, error in
            if error != nil && !statsEntryFocused { surfaceFocused = true }
        }
        .animation(.easeOut(duration: 0.16), value: controlsVisible)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: playbackOptionsOpen)
        .animation(.easeInOut(duration: 0.3), value: statsShown)
        .animation(.easeInOut(duration: 0.22), value: channelBanner?.id)
        .animation(.easeInOut(duration: 0.3), value: visibleAlert?.id)
    }

    private func openPlaybackOptions() {
        hideControlsTask?.cancel()
        focusedControl = nil
        playbackOptionsOpen = true
    }

    private func closePlaybackOptions() {
        playbackOptionsOpen = false
        revealControls(focus: true, on: .playbackOptions)
    }

    private func playbackOptionRows(_ tab: PlaybackOptionsTab) -> [PlaybackOptionRow] {
        let media = controller.mediaInfo
        switch tab {
        case .info:
            var rows = [PlaybackOptionRow(title: synopsis?.title ?? channelProgram?.title ?? title,
                                          detail: synopsis?.subtitle,
                                          section: "Now Playing", symbol: "play.rectangle.fill")]
            if let description = synopsis?.detail ?? channelProgram?.detail, !description.isEmpty {
                rows.append(.init(title: description, key: "overview", section: "Now Playing", style: .overview))
            }
            rows.append(.init(title: "Playback engine", detail: controller.engineTitle, section: "Details", symbol: "cpu"))
            rows.append(.init(title: "Audio", detail: controller.selectedAudioTitle, section: "Details", symbol: "waveform"))
            rows.append(.init(title: "Subtitles", detail: controller.selectedSubtitleTitle, section: "Details", symbol: "captions.bubble"))
            if let index = chapters.lastIndex(where: { $0.start <= controller.elapsed }) {
                rows.append(.init(title: "Chapter", detail: chapters[index].label(at: index),
                                  section: "Details", symbol: "bookmark.fill"))
            }
            return rows
        case .stats:
            let status = controller.reconnecting ? "Reconnecting" : controller.isPlaying ? "Playing" : "Paused"
            var rows = [PlaybackOptionRow(title: "Playback", detail: status, symbol: "play.circle.fill"),
                        .init(title: "Engine", detail: controller.engineTitle, symbol: "cpu"),
                        .init(title: "Quality", detail: controller.qualityLabel, symbol: "sparkles.tv")]
            rows += PlaybackOptionRow.metrics(buffer: controller.forwardBufferSeconds, dropped: controller.droppedFrames,
                                              network: controller.networkMbps)
            if !media.badges.isEmpty {
                rows.append(.init(title: "Formats", detail: media.badges.joined(separator: " · "),
                                  symbol: "rectangle.badge.checkmark"))
            }
            if let host = urls.first?.host {
                rows.append(.init(title: "Source", detail: host, symbol: "server.rack"))
            }
            return rows
        case .video:
            var rows = controller.videoTracks.map { track in
                PlaybackOptionRow(title: track.title, selected: track.id == controller.selectedVideoTrackID,
                                  key: "video-\(track.id)", section: "Video Track", symbol: "film",
                                  action: { controller.selectVideoTrack(track) })
            }
            if rows.isEmpty {
                rows.append(.init(title: "Source quality", detail: controller.qualityLabel,
                                  section: "Video Track", symbol: "sparkles.tv"))
            }
            if !isLive {
                rows += PlaybackOptionRow.speedRows(controller.playbackSpeed, set: controller.setPlaybackSpeed)
                if controller.canFillVideo {
                    rows.append(.init(title: "Fit picture", selected: !controller.videoFills,
                                      section: "Aspect Ratio", symbol: "arrow.down.right.and.arrow.up.left",
                                      action: { controller.setVideoFill(false) }))
                    rows.append(.init(title: "Fill screen", selected: controller.videoFills,
                                      section: "Aspect Ratio", symbol: "arrow.up.left.and.arrow.down.right",
                                      action: { controller.setVideoFill(true) }))
                }
                if nextEpisode != nil {
                    rows.append(.init(title: "Auto-play next", detail: autoPlayNext ? "On" : "Off",
                                      section: "Up Next", symbol: "forward.end.fill", style: .toggle,
                                      action: { autoPlayNext.toggle() }))
                }
            }
            rows.append(.init(title: isLive ? "Refresh stream" : "Restart playback",
                              section: "Stream", symbol: "arrow.clockwise", style: .action, action: {
                controller.goLive()
                closePlaybackOptions()
            }))
            return rows
        case .audio:
            var rows = controller.audioTracks.map { track in
                PlaybackOptionRow(title: track.title, selected: track.id == controller.selectedAudioTrackID,
                                  key: "audio-\(track.id)", section: "Audio Track", symbol: "waveform",
                                  action: { controller.selectAudioTrack(track) })
            }
            rows.append(.init(title: controller.isMuted ? "Unmute" : "Mute",
                              detail: controller.isMuted ? "Off" : "On",
                              section: "Sound", symbol: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                              style: .toggle, action: controller.toggleMute))
            if let codec = media.audioCodec {
                rows.append(.init(title: "Codec", detail: codec.uppercased(), section: "Stream Details", symbol: "speaker.wave.2"))
            }
            if let channels = media.audioChannels {
                rows.append(.init(title: "Channels", detail: media.audioLayout ?? String(channels),
                                  section: "Stream Details", symbol: "hifispeaker.2"))
            }
            return rows.isEmpty ? [.init(title: "No audio track information", section: "Audio Track", symbol: "speaker.slash")] : rows
        case .subtitles:
            var rows = controller.subtitleTracks.map { track in
                PlaybackOptionRow(title: track.title, selected: track.id == controller.selectedSubtitleID,
                                  key: track.id, section: "Subtitle Track", symbol: "captions.bubble",
                                  action: { controller.selectSubtitle(track) })
            }
            if let findSubtitlesAction {
                rows.append(.init(title: "Find subtitles online", section: "Online",
                                  symbol: "magnifyingglass", style: .action, action: {
                    closePlaybackOptions()
                    findSubtitlesAction()
                }))
            }
            if !isLive {
                rows += PlaybackOptionRow.subtitleTiming(controller.subtitleDelaySeconds, set: controller.setSubtitleDelay)
                rows.append(.init(title: "Remember delay on this device",
                                  detail: controller.remembersSubtitleDelay ? "On" : "Off",
                                  section: "Timing", symbol: "clock.arrow.circlepath", style: .toggle,
                                  action: controller.toggleRememberedSubtitleDelay))
                if controller.canPositionSubtitles {
                    rows.append(.init(title: "Subtitle position", detail: controller.subtitlesAtTop ? "Top" : "Bottom",
                                      section: "Appearance", symbol: "arrow.up.and.down.text.horizontal",
                                      action: { controller.setSubtitlesAtTop(!controller.subtitlesAtTop) }))
                }
                rows.append(.init(title: "Subtitle appearance and language", detail: controller.subtitlePreferences.sizeName,
                                  section: "Appearance", symbol: "textformat.size", style: .action, action: {
                    closePlaybackOptions()
                    subtitleSettingsShown = true
                }))
            }
            return rows
        case .chapters:
            return PlaybackOptionRow.chapterRows(chapters, position: controller.elapsed, clock: TVSeekBar.clock) { start in
                recentlySkipped = nil
                controller.seek(to: start)
                closePlaybackOptions()
            }
        }
    }

    private func revealControls(focus: Bool = false, on control: TVPlayerControl? = nil) {
        let destination = control ?? (isLive ? .goLive : .playPause)
        if focus { preferredFocus = destination }
        controlsVisible = true
        if focus {
            focusedControl = destination
            Task { @MainActor in
                await Task.yield()
                if controlsVisible && !playbackOptionsOpen && focusedControl == nil {
                    focusedControl = destination
                }
            }
        }
        scheduleAutoHide()
    }

    /// A press while the controls are away. Up and Down move through the
    /// channels in the order of the screen full screen came from; Left and
    /// Right step back and on through a recorded channel and bring up its
    /// timeline. Anything else brings up the controls.
    private func moveWithControlsHidden(_ direction: MoveCommandDirection) {
        switch direction {
        case .up where !lineup.isEmpty:
            flip(by: -1)
        case .down where !lineup.isEmpty:
            flip(by: 1)
        case .left where isLive && controller.catchUpSource != nil:
            controller.skip(by: -CatchUpPolicy.skip)
            revealControls(focus: true, on: .scrubber)
        case .right where isLive && controller.catchUp != nil:
            controller.skip(by: CatchUpPolicy.skip)
            revealControls(focus: true, on: .scrubber)
        case .right where statsShown:
            // Into the stats beside the picture.
            statsEntryFocused = true
        default:
            revealControls(focus: true)
        }
    }

    /// The next or previous channel in the list, round from the end to the
    /// start. A channel not in the list starts from the top of it.
    private func flip(by step: Int) {
        guard !lineup.isEmpty else { return }
        let index = lineup.firstIndex { $0.id == currentChannel?.id }
        let next: Int
        if let index {
            next = (index + step + lineup.count) % lineup.count
        } else {
            next = step > 0 ? 0 : lineup.count - 1
        }
        tune(lineup[next])
    }

    /// Changes the channel in place: the same player, the controls left as
    /// they are, the channel named over the picture for a moment.
    private func tune(_ stream: XtreamStream, for game: SportsGame? = nil) {
        guard stream.id != currentChannel?.id || game != nil else { return }
        if let currentChannel, currentChannel.id != stream.id { previousChannel = currentChannel }
        currentChannel = stream
        channelChanged = true
        watchingGame = game
        chosenTitle = stream.name
        channelProgram = library.guidePrograms(for: stream).normalizedEPG().first { $0.isLive }
        controller.catchUpSource = nil
        controller.failover = nil
        if let game {
            configureGameFailover(controller, game: game, library: library) { choosingGame = game }
        }
        PlaybackJournal.shared.note("Changed channel to " + stream.name)
        startLive(stream)
        library.recordRecentChannel(stream)
        onChannelChange?(stream)
        showChannelBanner(stream)
    }

    private func startLive(_ stream: XtreamStream) {
        controller.start(urls: library.playbackURLs(for: stream), muted: controller.isMuted,
                         channelID: stream.id, isLive: true)
    }

    /// One of the viewer's teams' games, from an alert: on its channel, or
    /// the channel list to choose one when it has none.
    /// Offered while a game is on screen: another channel for it.
    private var chooseChannelAction: (() -> Void)? {
        guard isLive, let game = watchingGame else { return nil }
        return { choosingGame = game }
    }

    private func watch(_ game: SportsGame) {
        alerts.dismiss()
        guard case let .play(streamID, _) = library.preferredChannel(for: game),
              let stream = library.stream(withID: streamID) else {
            choosingGame = game
            return
        }
        tune(stream, for: game)
    }

    private func showChannelBanner(_ stream: XtreamStream) {
        channelBanner = stream
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if channelBanner?.id == stream.id { channelBanner = nil }
        }
    }

    /// The controls cleared at once, with focus handed to the picture so the
    /// next press has somewhere to land, as when they time out.
    private func hideControls() {
        hideControlsTask?.cancel()
        let inChrome = focusedControl != nil
        controlsVisible = false
        Task { @MainActor in
            await Task.yield()
            // The remote in the stats stays there as the controls go.
            if inChrome || !statsShown { focusPicture() }
        }
    }

    /// Where the remote lands as the controls go: Next Episode or Skip when
    /// one is up, so one press plays or skips, else the picture itself.
    private func focusPicture() {
        if showsNextEpisode { nextEpisodeFocused = true }
        else if showsSkip { skipFocused = true }
        else { surfaceFocused = true }
    }

    /// The stats on the game on screen, on the channel it is on, held behind
    /// the picture by however far the viewer has paused or rewound it.
    private func followStats() {
        let player = controller
        gameStats.playerLag = { [weak player] in player?.secondsBehindLive ?? 0 }
        gameStats.follow(statsGame, channelID: statsChannelID)
    }

    /// Recover stats context for a live channel opened from the Guide. A
    /// provider/channel name alone is insufficient; only SportsLibrary's
    /// current verified game match is accepted, and ambiguous broadcasts stay
    /// without a stats button rather than showing another event's data.
    private func resolveChannelStatsGame() {
        guard isLive, watchingGame == nil, let currentChannel else {
            channelStatsGame = nil
            statsResolvedChannelID = currentChannel?.id
            return
        }
        let candidates = library.games(for: nil).filter { candidate in
            candidate.isLive && MobileGameStats.supports(candidate)
                && library.isStream(currentChannel, verifiedFor: candidate)
        }
        channelStatsGame = LiveStatsGameSelection.uniqueVerifiedGame(from: candidates)
        statsResolvedChannelID = currentChannel.id
    }

    /// Find Subtitles Online, where the title is one OpenSubtitles can be
    /// asked about and the engine can take a file.
    private var findSubtitlesAction: (() -> Void)? {
        guard !isLive, subtitleIdentityLookup != nil, MobileOpenSubtitles.configured,
              controller.canAttachOnlineSubtitles else { return nil }
        return {
            onlineSubtitleSession = controller.subtitleSession
            findingSubtitles = true
        }
    }

    /// Stats from the controls: open, with the remote in them, or closed.
    private func toggleStats() {
        if statsShown { closeStats(); return }
        statsWanted = true
        PlaybackJournal.shared.note("Live stats opened")
        Task { @MainActor in await Task.yield(); statsEntryFocused = true }
    }

    private func closeStats() {
        statsWanted = false
        PlaybackJournal.shared.note("Live stats closed")
        if controlsVisible { focusedControl = .stats } else { surfaceFocused = true }
    }

    /// Next Episode is up: the last half minute of an episode with one after
    /// it. It stays while the controls are up, raised above them, and Up
    /// from the seek bar goes to it: it used to go away whenever the viewer
    /// touched the remote, and could only be had by leaving the controls.
    private var showsNextEpisode: Bool {
        nextEpisode != nil && nextEpisodeDue && !nextEpisodeDeclined && !episodesShown
            && !playbackOptionsOpen && controller.error == nil
    }

    private func updateNextEpisode(at position: TimeInterval) {
        guard nextEpisode != nil, !isLive else { return }
        let duration = controller.duration
        // From the credits when IntroDB knows where they start, as on the
        // phone; otherwise the last half minute.
        let due = position < duration
            && (segments ?? MobilePlaybackSegments()).offersNext(at: position, duration: duration,
                                                                 creditsEnabled: creditsEnabled)
        if due != nextEpisodeDue { nextEpisodeDue = due }
    }

    /// Skip Intro or Skip Recap while the picture is inside one, and the
    /// post-credits notice while a film's credits run.
    private func updateSegments(at position: TimeInterval) {
        let duration = controller.duration
        let action = isLive ? nil : TVSkipAction.active(
            segments: segments, position: position, duration: duration,
            introEnabled: introEnabled, recapEnabled: recapEnabled,
            recentlySkipped: recentlySkipped
        )
        if action != skipAction { skipAction = action }
        let credits = !isLive && postCreditsEnabled
            && segments?.hasPostCreditsAhead(at: position, duration: duration) == true
        if credits != postCreditsAhead { postCreditsAhead = credits }
    }

    /// Skip is up: inside an intro or recap the viewer hasn't sent away,
    /// while nothing else holds the bottom corner.
    private var showsSkip: Bool {
        guard let skipAction else { return false }
        return !declinedSkips.contains(skipAction.kind) && !episodesShown && !playbackOptionsOpen
            && controller.error == nil && !controller.isScrubbing && !showsNextEpisode
    }

    private func skip(_ action: TVSkipAction) {
        PlaybackJournal.shared.note(action.title + " to " + PlaybackJournal.clock(action.destination))
        recentlySkipped = action
        controller.seek(to: action.destination)
        skipAction = nil
        focusAfterSkip()
    }

    private func declineSkip(_ action: TVSkipAction) {
        declinedSkips.insert(action.kind)
        focusAfterSkip()
    }

    private func focusAfterSkip() {
        if controlsVisible {
            revealControls(focus: true, on: controller.duration > 0 ? .scrubber : nil)
        } else {
            focusPicture()
        }
    }

    private func playNext(_ offer: TVNextEpisodeOffer) {
        offer.play()
        close(because: "Next episode")
    }

    /// Episodes, while there is a season to show: until the list has come,
    /// and then only with an episode in it besides this one.
    private var showsEpisodesButton: Bool {
        !isLive && episodeList != nil && (!episodesLoaded || episodeChoices.contains { !$0.isCurrent })
    }

    /// The row in place of the seek bar and buttons, with the remote on the
    /// episode after this one. The controls stay up while it is.
    private func showEpisodes() {
        episodesShown = true
        chooserChanged(true)
        PlaybackJournal.shared.note("Episodes opened")
        let landing = TVEpisodesPanel.landing(in: episodeChoices).map(TVPlayerControl.episode) ?? .episode("")
        Task { @MainActor in await Task.yield(); focusedControl = landing }
    }

    private func closeEpisodes() {
        episodesShown = false
        chooserChanged(false)
        revealControls(focus: true, on: .episodes)
    }

    /// An episode from the row plays on its best stream, as Next Episode
    /// does; the one already playing just puts the controls back.
    private func chooseEpisode(_ episode: TVEpisodeChoice) {
        guard !episode.isCurrent else { closeEpisodes(); return }
        episode.play()
        close(because: "Chose " + ([episode.code, episode.title].compactMap { $0 }.joined(separator: " ")) + " from Episodes")
    }

    private func declineNextEpisode() {
        nextEpisodeDeclined = true
        surfaceFocused = true
    }

    private func close(because reason: String) {
        closing = true
        controller.finishScrubbing(resume: false)
        PlaybackJournal.shared.note("Closed: " + reason
            + (isLive ? "" : " at \(PlaybackJournal.clock(controller.elapsed))"))
        reportProgress(force: true)
        finishPlayback()
        if let onClose { onClose() }
        else { dismiss() }
    }

    /// Stops the player, or gives the preview's back to it still playing.
    /// The picture goes back at once, so the preview is already playing as
    /// full screen fades away from over it.
    private func finishPlayback() {
        guard continuesPreview else { controller.stop(); return }
        guard controller.lentToFullScreen else { return }
        controller.watched = nil
        controller.failover = previewFailover
        controller.lentToFullScreen = false
        controller.catchUpSource = nil
        // A preview is given back its own channel, live, or nothing: moved
        // to another channel or into a recording, the player stops, and the
        // preview opens its channel again as it reappears.
        if channelChanged || controller.catchUp != nil {
            controller.stop()
            return
        }
        // A preview that has gone meanwhile has nowhere to show the picture,
        // and its sound would play on over whatever is there instead.
        if !controller.isShownOutsideFullScreen { controller.stop() }
    }

    /// The log's first line for this title.
    private var openingNote: String {
        if isLive { return "Watching " + (chosenTitle ?? title) }
        let name = synopsis?.title ?? title
        guard let initialPosition, initialPosition >= 10 else { return "Playing " + name + " from the beginning" }
        return "Playing " + name + " from " + PlaybackJournal.clock(initialPosition)
    }

    private func keepControlsVisible() { controlsVisible = true; scheduleAutoHide() }

    private var visibleRemoteToolbarControls: [TVPlayerControl] {
        var controls: [TVPlayerControl] = []
        if !isLive {
            controls.append(contentsOf: [.skipBack, .playPause, .skipForward])
        }
        if showsEpisodesButton {
            controls.append(.episodes)
        }
        if isLive {
            controls.append(.goLive)
            if controller.canStartOver { controls.append(.startOver) }
            controls.append(.mute)
            if currentChannel != nil { controls.append(.favorite) }
            if showsLiveDrawerButton { controls.append(.liveDrawer) }
            if lastChannel != nil { controls.append(.lastChannel) }
            if chooseChannelAction != nil { controls.append(.chooseChannel) }
            if statsGame != nil { controls.append(.stats) }
            if visibleAlert != nil { controls.append(.alert) }
        }
        controls.append(contentsOf: [.playbackOptions, .close])
        return controls
    }

    private func handleRemoteOverlayNavigation(_ direction: MoveCommandDirection) -> Bool {
        if liveDrawerTab != nil { return false }
        if episodesShown {
            guard !episodeChoices.isEmpty else { return false }
            let ids = episodeChoices.map(\.id)
            let currentIndex: Int = {
                if case .episode(let id)? = focusedControl, let idx = ids.firstIndex(of: id) { return idx }
                return 0
            }()
            switch direction {
            case .left:
                focusedControl = .episode(ids[max(0, currentIndex - 1)])
                keepControlsVisible()
                return true
            case .right:
                focusedControl = .episode(ids[min(ids.count - 1, currentIndex + 1)])
                keepControlsVisible()
                return true
            default:
                return false
            }
        }

        guard controlsVisible && !playbackOptionsOpen && controller.error == nil else { return false }
        let toolbar = visibleRemoteToolbarControls
        guard !toolbar.isEmpty else { return false }
        let hasScrubber = (!isLive && controller.duration > 0) || (isLive && (controller.catchUp != nil || controller.catchUpSource != nil))

        if focusedControl == .scrubber {
            switch direction {
            case .left:
                if !isLive { controller.seek(by: -15) }
                keepControlsVisible()
                return true
            case .right:
                if !isLive { controller.seek(by: 15) }
                keepControlsVisible()
                return true
            case .down:
                focusedControl = toolbar.first
                keepControlsVisible()
                return true
            default:
                return true
            }
        }

        let currentIndex = focusedControl.flatMap { toolbar.firstIndex(of: $0) }
        switch direction {
        case .left:
            let next = currentIndex.map { max(0, $0 - 1) } ?? 0
            focusedControl = toolbar[next]
            keepControlsVisible()
            return true
        case .right:
            let next = currentIndex.map { min(toolbar.count - 1, $0 + 1) } ?? 0
            focusedControl = toolbar[next]
            keepControlsVisible()
            return true
        case .up:
            if hasScrubber {
                focusedControl = .scrubber
                keepControlsVisible()
                return true
            }
            return false
        case .down:
            if currentIndex == nil {
                focusedControl = toolbar.first
                keepControlsVisible()
                return true
            }
            return false
        @unknown default:
            return false
        }
    }

    private func chooserChanged(_ open: Bool) {
        chooserOpen = open
        if open {
            hideControlsTask?.cancel()
            controlsVisible = true
        } else {
            scheduleAutoHide()
        }
    }

    private func reportProgress(force: Bool = false, at position: TimeInterval? = nil) {
        guard !isLive, !controller.isScrubbing, controller.duration > 0 else { return }
        let position = position ?? controller.elapsed
        guard force || abs(position - lastReportedPosition) >= 5 else { return }
        lastReportedPosition = position
        onProgress?(position, controller.duration)
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        guard controller.isPlaying, !chooserOpen, !playbackOptionsOpen, !controller.isScrubbing else { return }
        // Counted from the last press, not from when the controls appeared.
        hideControlsTask = Task {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled, !controller.isScrubbing else { return }
            let inChrome = focusedControl != nil
            controlsVisible = false
            // Hand focus to the video surface as the chrome leaves, so the next
            // press on the remote has somewhere to arrive -- unless it is in
            // the stats, which stay.
            await Task.yield()
            if inChrome || !statsShown { focusPicture() }
        }
    }
}

enum TVPlayerControl: Hashable {
    case scrubber, goLive, startOver, mute, favorite, liveDrawer, lastChannel, chooseChannel, stats, alert
    case episodes, playbackOptions, close, skipBack, playPause, skipForward
    /// One of the season's episodes in the Episodes row, by its id.
    case episode(String)
}

enum TVLiveDrawerTab: String, CaseIterable, Identifiable {
    case matches = "Matches"
    case favorites = "Favorites"
    case recent = "Recent"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .matches: "sportscourt.fill"
        case .favorites: "heart.fill"
        case .recent: "clock.arrow.circlepath"
        }
    }
}

private struct TVLiveDrawerShown {
    let tab: TVLiveDrawerTab
    let matches: [SportsGame]
    let favorites: [XtreamStream]
    let recents: [XtreamStream]
    let currentChannelID: Int?
    let currentGameID: String?
    let selectTab: (TVLiveDrawerTab) -> Void
    let chooseChannel: (XtreamStream) -> Void
    let chooseGame: (SportsGame) -> Void
    let close: () -> Void
}

private struct TVLiveDrawerPanel: View {
    let drawer: TVLiveDrawerShown

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                ForEach(TVLiveDrawerTab.allCases) { tab in
                    let active = drawer.tab == tab
                    TVSelectable(scale: LineupStyle.controlLift, fillRadius: 24, drawsFocusChrome: false,
                                 action: { drawer.selectTab(tab) }) {
                        HStack(spacing: 10) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                            Text(tab.rawValue)
                                .font(.inter(20, .bold))
                        }
                        .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
                        .padding(.horizontal, 22).frame(height: 48)
                        .background(
                            active ? LineupStyle.highlight.opacity(0.28) : Color.white.opacity(0.08),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                active ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(0.16),
                                lineWidth: active ? 2 : 1
                            )
                        )
                    }
                }
                Spacer(minLength: 0)
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: 24, action: drawer.close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 48, height: 48)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
            }
            .padding(.horizontal, 34).padding(.top, 26)
            .focusSection()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    switch drawer.tab {
                    case .matches:
                        if drawer.matches.isEmpty {
                            emptyPill("No live matches right now")
                        } else {
                            ForEach(drawer.matches) { game in
                                matchCard(game)
                            }
                        }
                    case .favorites:
                        if drawer.favorites.isEmpty {
                            emptyPill("No favorite channels yet")
                        } else {
                            ForEach(drawer.favorites) { stream in
                                channelCard(stream)
                            }
                        }
                    case .recent:
                        if drawer.recents.isEmpty {
                            emptyPill("No recent channels yet")
                        } else {
                            ForEach(drawer.recents) { stream in
                                channelCard(stream)
                            }
                        }
                    }
                }
                .padding(.horizontal, 34).padding(.top, 8).padding(.bottom, 30)
            }
            .fixedSize(horizontal: false, vertical: true)
            .focusSection()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LineupPresentationStyle.row.opacity(0.95), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        .clipShape(shape)
        .focusSection()
        .onExitCommand(perform: drawer.close)
    }

    private func emptyPill(_ text: String) -> some View {
        Text(text)
            .font(.inter(20, .medium))
            .foregroundStyle(Color.white.opacity(0.60))
            .padding(.vertical, 28)
    }

    private func matchCard(_ game: SportsGame) -> some View {
        let isCurrent = drawer.currentGameID == game.id
        let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return TVSelectable(scale: LineupStyle.controlLift, fillRadius: 18, action: { drawer.chooseGame(game) }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PulsingLiveDot(size: 7)
                    Text(game.status.isEmpty ? "LIVE" : game.status.uppercased())
                        .font(.inter(14, .heavy)).tracking(0.6)
                        .foregroundStyle(LineupStyle.liveStatus)
                    Spacer(minLength: 0)
                    Text(game.league.shortName)
                        .font(.inter(17, .bold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                Text(liveHeadline(game))
                    .font(.inter(22, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(width: 340, alignment: .leading)
            .background(
                isCurrent ? LineupStyle.highlight.opacity(0.24) : Color.white.opacity(0.08),
                in: cardShape
            )
            .overlay(
                cardShape.strokeBorder(
                    isCurrent ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(0.14),
                    lineWidth: isCurrent ? 2 : 1
                )
            )
        }
    }

    private func channelCard(_ stream: XtreamStream) -> some View {
        let isCurrent = drawer.currentChannelID == stream.id
        let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return TVSelectable(scale: LineupStyle.controlLift, fillRadius: 18, action: { drawer.chooseChannel(stream) }) {
            HStack(spacing: 14) {
                LineupArtView(url: stream.streamIcon.flatMap(URL.init(string:)), width: 84) { loaded in
                    if let loaded {
                        loaded.resizable().scaledToFit()
                    } else {
                        Image(systemName: "tv")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .frame(width: 52, height: 38)
                Text(stream.name)
                    .font(.inter(20, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(width: 300, alignment: .leading)
            .background(
                isCurrent ? LineupStyle.highlight.opacity(0.24) : Color.white.opacity(0.08),
                in: cardShape
            )
            .overlay(
                cardShape.strokeBorder(
                    isCurrent ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(0.14),
                    lineWidth: isCurrent ? 2 : 1
                )
            )
        }
    }
}

private struct TVPlayerChrome: View {
    let title: String
    var channelIconURL: URL? = nil
    let program: CurrentProgram?
    let synopsis: TVPlayerSynopsis?
    let isLive: Bool
    @ObservedObject var controller: TVPlaybackController
    let focusedControl: FocusState<TVPlayerControl?>.Binding
    let preferredFocus: TVPlayerControl?
    /// The channel Last Channel goes back to, when there is one.
    let lastChannelName: String?
    /// An alert about another game, offered as a button while it is up.
    let alert: GameAlert?
    let onInteraction: () -> Void
    let onFocusMoved: () -> Void
    let onManualSeek: () -> Void
    let onLastChannel: () -> Void
    let onWatchAlert: () -> Void
    /// Another channel for the game on screen, as on iPhone.
    let onChooseChannel: (() -> Void)?
    var isFavorite: Bool = false
    var onToggleFavorite: (() -> Void)? = nil
    var onShowLiveDrawer: (() -> Void)? = nil
    var liveDrawer: TVLiveDrawerShown? = nil
    let statsShown: Bool
    /// The live stats, for a game ESPN keeps an account of.
    let onToggleStats: (() -> Void)?
    /// The server's scrubbing thumbnails, shown over the seek bar.
    let seekPreview: MobileSeekPreviewStore
    let chapters: [PlaybackChapter]
    let onOptions: () -> Void
    let onClose: () -> Void
    /// The season's other episodes, for an episode with some.
    let onShowEpisodes: (() -> Void)?
    /// The Episodes row, while it is up. The seek bar and the buttons make
    /// way for it, and the time sits over it.
    let episodes: TVEpisodesShown?
    /// Up from the seek bar reaches the Skip or Next Episode offer.
    var onUpToPlaybackOffer: (() -> Void)? = nil
    @State private var lastToolbarControl = TVLastToolbarControl()

    /// Keep the first visible action consistent with the order in the row.
    private var firstAction: TVPlayerControl {
        if !isLive { return .playPause }
        return onShowEpisodes == nil ? .goLive : .episodes
    }

    /// Down from the timeline goes back to the button the remote was last on.
    private func controlBelowTimeline() -> TVPlayerControl { lastToolbarControl.control ?? firstAction }

    /// The channel's timeline, while the provider records it: the programme
    /// on now, or the one a recording is playing.
    private var showsTimeline: Bool {
        isLive && controller.catchUpSource != nil && (controller.catchUp != nil || controller.canStartOver)
    }

    /// LIVE, BEHIND LIVE, REPLAY, or for a film NOW PLAYING.
    private var stateLabel: String {
        guard isLive else { return "NOW PLAYING" }
        guard let catchUp = controller.catchUp, let position = controller.catchUpPosition else {
            return controller.isAtLiveEdge ? "LIVE" : "BEHIND LIVE"
        }
        // A programme from the past is a replay of a day, not a delay.
        if controller.recordingEndsWithProgramme {
            return "REPLAY · " + catchUp.programmeStart
                .formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased()
        }
        let behind = max(0, Int(Date().timeIntervalSince(position) / 60))
        return behind < 1 ? "REPLAY" : "REPLAY · \(TVCatchUpBar.duration(minutes: behind)) BEHIND LIVE"
    }

    /// A track's name as a control shows it: long stream descriptions are cut
    /// short so the row of controls keeps its shape.
    private func short(_ name: String) -> String {
        name.count > 24 ? String(name.prefix(23)) + "…" : name
    }

    private var nowPlayingTitle: String {
        if let synopsis { return synopsis.title }
        if let catchUp = controller.catchUp { return catchUp.title }
        guard let program, !program.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return title }
        return program.title
    }
    private var subtitle: String? {
        if let synopsis { return synopsis.subtitle }
        if let catchUp = controller.catchUp {
            return "\(title)  ·  \(catchUp.programmeStart.formatted(date: .omitted, time: .shortened)) – \(catchUp.programmeEnd.formatted(date: .omitted, time: .shortened))"
        }
        guard let program else { return title == nowPlayingTitle ? nil : title }
        let time = "\(program.start.formatted(date: .omitted, time: .shortened)) – \(program.end.formatted(date: .omitted, time: .shortened))"
        return title == nowPlayingTitle ? time : "\(title)  ·  \(time)"
    }

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 286)
                .overlay(alignment: .topLeading) {
                    if isLive {
                    HStack(alignment: .top, spacing: 20) {
                        if let channelIconURL {
                            LineupArtView(url: channelIconURL, width: 140) { loaded in
                                if let loaded {
                                    loaded.resizable().scaledToFit()
                                        .padding(10)
                                }
                            }
                            .frame(width: 84, height: 64)
                            .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 9) {
                                if isLive && controller.catchUp == nil { PulsingLiveDot(size: 8) }
                                PlaybackClockReader(clock: controller.clock) {
                                    Text(stateLabel)
                                        .font(.inter(14, .heavy)).tracking(0.8)
                                        .foregroundStyle(isLive && controller.catchUp == nil
                                                         ? LineupStyle.liveStatus : LineupStyle.mediaText)
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(
                                (isLive && controller.catchUp == nil ? LineupStyle.liveStatus : LineupStyle.highlight).opacity(0.18),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    (isLive && controller.catchUp == nil ? LineupStyle.liveStatus : LineupStyle.highlight).opacity(0.55),
                                    lineWidth: 1
                                )
                            )
                            Text(nowPlayingTitle).font(.inter(36, .semibold)).lineLimit(1)
                            if let subtitle { Text(subtitle).font(.inter(19, .medium)).opacity(0.78).lineLimit(1) }
                            if controller.catchUp == nil, let detail = synopsis?.detail ?? program?.detail, !detail.isEmpty {
                                Text(detail).font(.inter(22, .medium)).opacity(0.84).lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: 1120, alignment: .leading)
                            }
                        }
                    }
                    .foregroundStyle(LineupStyle.mediaText)
                    .padding(.horizontal, 72).padding(.top, 48)
                    }
                }
            Spacer()
            // Lighter than it was: glass shows what is behind it, and over a
            // band of near-black there was nothing behind it to show.
            LinearGradient(colors: [.clear, .black.opacity(0.22), .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                .frame(height: (episodes == nil && liveDrawer == nil) ? 340 : 640)
                .overlay(alignment: .bottom) {
                    if let episodes {
                        VStack(alignment: .leading, spacing: 22) {
                            if !isLive { TVEpisodesClock(controller: controller, clock: controller.clock) }
                            TVEpisodesPanel(row: episodes, focus: focusedControl)
                        }
                        .padding(.leading, 72).padding(.bottom, 52)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if let liveDrawer {
                        TVLiveDrawerPanel(drawer: liveDrawer)
                            .padding(.horizontal, 72).padding(.bottom, 52)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                    LineupGlassGroup {
                    VStack(alignment: .leading, spacing: 26) {
                    // What is playing and how -- the engine, the picture's
                    // size, its formats -- sat on the bar they describe,
                    // large enough to read from the couch.
                    VStack(alignment: .leading, spacing: 14) {
                        // The film's or show's logo in place of its name; the
                        // name until there is one, or where there is none.
                        if !isLive, let logoItem = synopsis?.logoItem {
                            LineupTitleLogo(item: logoItem, width: 760, height: 120, alignment: .bottomLeading,
                                            collapsesWhenMissing: true) {
                                Text(nowPlayingTitle).font(.inter(34, .semibold)).lineLimit(1)
                                    .foregroundStyle(LineupStyle.mediaText)
                            }
                        } else if !isLive {
                            Text(nowPlayingTitle).font(.inter(34, .semibold)).lineLimit(1)
                                .foregroundStyle(LineupStyle.mediaText)
                        }
                        PlaybackBadgeFlow(spacing: 10) {
                            TVPlaybackEngineBadge(engine: controller.engineKind, large: true)
                            if controller.videoHeight > 0 { PlaybackFormatBadge(text: controller.qualityLabel, large: true) }
                            ForEach(controller.mediaInfo.badges, id: \.self) { PlaybackFormatBadge(text: $0, large: true) }
                        }
                        if !isLive && controller.duration > 0 {
                            TVSeekBar(controller: controller, clock: controller.clock, preview: seekPreview,
                                      focus: focusedControl,
                                      firstAction: { controlBelowTimeline() },
                                      onInteraction: onInteraction,
                                      onManualSeek: onManualSeek,
                                      chapters: chapters, onUp: onUpToPlaybackOffer)
                                .focusSection()
                        }
                        if showsTimeline {
                            TVCatchUpBar(controller: controller, clock: controller.clock, focus: focusedControl,
                                         firstAction: { controlBelowTimeline() }, onInteraction: onInteraction)
                                .focusSection()
                        }
                    }
                    HStack(spacing: 14) {
                        if !isLive {
                            TVPlayerButton(title: "Back 10 seconds", symbol: "gobackward.10",
                                           focus: focusedControl, id: .skipBack) {
                                onManualSeek()
                                controller.seek(by: -10); onInteraction()
                            }
                            TVPlayerButton(title: controller.showsPauseControl ? "Pause" : "Play",
                                           symbol: controller.showsPauseControl ? "pause.fill" : "play.fill",
                                           focus: focusedControl, id: .playPause) {
                                controller.togglePlayback(); onInteraction()
                            }
                            TVPlayerButton(title: "Forward 30 seconds", symbol: "goforward.30",
                                           focus: focusedControl, id: .skipForward) {
                                onManualSeek()
                                controller.seek(by: 30); onInteraction()
                            }
                        }
                        if let onShowEpisodes {
                            TVPlayerButton(title: "Episodes", symbol: "rectangle.stack.fill",
                                           focus: focusedControl, id: .episodes) {
                                onShowEpisodes()
                            }
                        }
                        if isLive {
                            TVPlayerButton(title: controller.isAtLiveEdge ? "Live" : "Go Live",
                                symbol: isLive ? "dot.radiowaves.left.and.right" : "backward.end.fill",
                                active: controller.isAtLiveEdge,
                                focus: focusedControl, id: .goLive) {
                                    controller.goLive(); onInteraction()
                                }
                            if isLive && controller.canStartOver {
                                TVPlayerButton(title: "Start Over", symbol: "backward.end.fill",
                                               focus: focusedControl, id: .startOver) {
                                    controller.startOver(); onInteraction()
                                }
                            }
                            TVPlayerButton(title: controller.isMuted ? "Unmute" : "Mute",
                                symbol: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                active: controller.isMuted,
                                focus: focusedControl, id: .mute) { controller.toggleMute(); onInteraction() }
                            if let onToggleFavorite {
                                TVPlayerButton(title: isFavorite ? "Unfavorite" : "Favorite",
                                               symbol: isFavorite ? "heart.fill" : "heart",
                                               active: isFavorite,
                                               focus: focusedControl, id: .favorite) {
                                    onToggleFavorite(); onInteraction()
                                }
                            }
                            if let onShowLiveDrawer {
                                TVPlayerButton(title: "Quick Switch", symbol: "rectangle.stack.fill",
                                               focus: focusedControl, id: .liveDrawer) {
                                    onShowLiveDrawer()
                                }
                            }
                            if let lastChannelName {
                                TVPlayerButton(title: "Last · " + short(lastChannelName), symbol: "arrow.uturn.backward",
                                               focus: focusedControl, id: .lastChannel) {
                                    onLastChannel(); onInteraction()
                                }
                            }
                            if let onChooseChannel {
                                TVPlayerButton(title: "Choose Channel", symbol: "list.bullet",
                                               focus: focusedControl, id: .chooseChannel) {
                                    onChooseChannel(); onInteraction()
                                }
                            }
                            if let onToggleStats {
                                TVPlayerButton(title: statsShown ? "Hide Stats" : "Stats", symbol: "chart.bar.fill",
                                               active: statsShown,
                                               focus: focusedControl, id: .stats) {
                                    onToggleStats(); onInteraction()
                                }
                            }
                            if let alert {
                                TVPlayerButton(title: "Watch " + TVGameAlertBanner.matchup(alert.game),
                                               symbol: "sportscourt.fill", focus: focusedControl, id: .alert) {
                                    onWatchAlert(); onInteraction()
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        TVPlayerButton(title: "Playback Options", symbol: "slider.horizontal.3",
                                       focus: focusedControl, id: .playbackOptions, action: onOptions)
                        TVPlayerButton(title: "Close", symbol: "xmark",
                                       focus: focusedControl, id: .close, action: onClose)
                    }
                    .focusSection()
                    }
                    }
                    .padding(.horizontal, 72).padding(.bottom, 52)
                    }
                }
        }
        .ignoresSafeArea()
        .defaultFocus(focusedControl, preferredFocus ?? firstAction, priority: .userInitiated)
        .background(TVPlayerFocusWatch(focus: focusedControl, last: lastToolbarControl, onMove: onFocusMoved))
    }
}

/// The button the remote was last on. Kept in a box because nothing is drawn
/// from it: a plain state would draw all the controls again at every step.
private final class TVLastToolbarControl {
    var control: TVPlayerControl?
}

/// Follows the remote through the controls. It is a view of its own, drawing
/// nothing, so that a step from one button to the next redraws those two and
/// not the whole player: its title, its logo, its timeline and every button.
private struct TVPlayerFocusWatch: View {
    let focus: FocusState<TVPlayerControl?>.Binding
    let last: TVLastToolbarControl
    let onMove: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: focus.wrappedValue) { _, next in
                guard let next else { return }
                switch next {
                case .scrubber, .episode: break
                default: last.control = next
                }
                onMove()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The light round the timeline the remote is on. A shadow gave it the same
/// light, but a shadow is a blur the width of the screen, worked out again
/// each time the timeline moves -- on every frame while scrubbing.
private struct TVTimelineGlow: View {
    let shown: Bool

    var body: some View {
        LinearGradient(colors: [LineupStyle.highlight.opacity(0), LineupStyle.highlight.opacity(0.26),
                                LineupStyle.highlight.opacity(0)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 38)
            .clipShape(Capsule())
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A recorded channel's timeline: the programme from its start to its end,
/// lit as far as the broadcast has got, with the picture's place on it.
///
/// Left and right step one minute back and on -- from live, back goes into
/// the recording, and on through a recording that reaches the present goes
/// back to live. Up and down hand focus back to the controls.
private struct TVCatchUpBar: View {
    @ObservedObject var controller: TVPlaybackController
    @ObservedObject var clock: PlaybackClock
    let focus: FocusState<TVPlayerControl?>.Binding
    let firstAction: () -> TVPlayerControl
    let onInteraction: () -> Void

    /// "12 MIN", "1 HR 5 MIN".
    static func duration(minutes: Int) -> String {
        minutes < 60 ? "\(minutes) MIN" : "\(minutes / 60) HR" + (minutes % 60 == 0 ? "" : " \(minutes % 60) MIN")
    }

    private func timelineSpan(now: Date) -> (start: Date, end: Date) {
        if let catchUp = controller.catchUp { return (catchUp.programmeStart, catchUp.programmeEnd) }
        if let programme = controller.catchUpSource?.programme(now) { return (programme.start, programme.end) }
        return (now.addingTimeInterval(-1800), now)
    }

    private func fraction(_ time: Date, in span: (start: Date, end: Date)) -> CGFloat {
        let length = span.end.timeIntervalSince(span.start)
        guard length > 0 else { return 0 }
        return CGFloat(min(1, max(0, time.timeIntervalSince(span.start) / length)))
    }

    private func caption(position: Date, now: Date) -> String {
        guard let catchUp = controller.catchUp else { return "LIVE" }
        if catchUp.programmeEnd <= now.addingTimeInterval(-60), position < catchUp.programmeEnd {
            // A programme from the past: how far into it.
            let seconds = max(0, Int(position.timeIntervalSince(catchUp.programmeStart)))
            return PlaybackJournal.clock(TimeInterval(seconds))
        }
        let behind = max(0, Int(now.timeIntervalSince(position) / 60))
        return behind < 1 ? "LIVE" : Self.duration(minutes: behind) + " BEHIND"
    }

    var body: some View {
        let selected = focus.wrappedValue == .scrubber
        let now = Date()
        let span = timelineSpan(now: now)
        let position = controller.catchUpPosition ?? now
        let reached = fraction(now, in: span)
        let place = controller.catchUp == nil ? reached : fraction(position, in: span)
        VStack(spacing: 12) {
            // As far as the broadcast has got, the part that can be played,
            // in translucent white, with the playback position in the selected accent.
            LineupProgressBar(value: place, reach: reached,
                              height: selected ? 10 : 7, tint: LineupStyle.highlight)
                .background { TVTimelineGlow(shown: selected) }
            HStack {
                Text(span.start.formatted(date: .omitted, time: .shortened))
                Spacer(minLength: 0)
                Text(caption(position: position, now: now))
                    .foregroundStyle(LineupStyle.lightPurple)
                Spacer(minLength: 0)
                Text(span.end.formatted(date: .omitted, time: .shortened))
            }
            .font(.interDigits(15, .semibold))
            .foregroundStyle(LineupStyle.lightPurple.opacity(selected ? 1 : 0.68))
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .focusable()
        .focused(focus, equals: .scrubber)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: controller.skip(by: -PlaybackSeekPolicy.remoteTapSkip)
            case .right: controller.skip(by: PlaybackSeekPolicy.remoteTapSkip)
            case .down, .up: focus.wrappedValue = firstAction()
            default: break
            }
            onInteraction()
        }
        .onTapGesture {
            controller.togglePlayback()
            onInteraction()
        }
        .animation(.easeOut(duration: 0.18), value: selected)
        .accessibilityLabel("Program timeline")
        .accessibilityValue(caption(position: position, now: now))
    }
}

/// The channel just moved to, named over the picture for a moment: its
/// mark, its name and what is on.
private struct TVChannelBanner: View {
    let stream: XtreamStream
    let program: CurrentProgram?

    var body: some View {
        HStack(spacing: 18) {
            LineupArtView(url: stream.streamIcon.flatMap(URL.init(string:)), width: 120) { loaded in
                if let loaded {
                    loaded.resizable().scaledToFit()
                } else {
                    Image(systemName: "tv").font(.system(size: 26, weight: .light, design: .rounded)).opacity(0.6)
                }
            }
            .frame(width: 84, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    if let number = stream.num {
                        Text(String(number)).font(.interDigits(20, .bold)).opacity(0.6)
                    }
                    Text(stream.name).font(.inter(26, .bold)).lineLimit(1)
                }
                if let program {
                    Text(program.title).font(.inter(18, .semibold)).opacity(0.85).lineLimit(1)
                    Text("\(program.start.formatted(date: .omitted, time: .shortened)) – \(program.end.formatted(date: .omitted, time: .shortened))")
                        .font(.interDigits(15, .medium)).opacity(0.6)
                }
            }
        }
        .foregroundStyle(LineupStyle.mediaText)
        .padding(.horizontal, 26).padding(.vertical, 18)
        .frame(maxWidth: 760, alignment: .leading)
        .lineupLiquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous),
                           fallback: Color.black.opacity(0.72), border: .clear)
        .accessibilityElement(children: .combine)
    }
}

/// One of the viewer's teams' games, breaking into the picture: what
/// happened, the score, and -- with the controls away -- that Select goes
/// to it.
private struct TVGameAlertBanner: View {
    let alert: GameAlert
    let selectWatches: Bool

    /// "BOS @ NYY", or an event's name.
    static func matchup(_ game: SportsGame) -> String {
        game.isEvent ? game.matchupLine
            : "\(game.awayAbbreviation) \(game.sidesSymbol) \(game.homeAbbreviation)"
    }

    private var scoreline: String {
        let game = alert.game
        guard !game.isEvent, game.isLive, !game.awayScore.isEmpty, !game.homeScore.isEmpty else {
            return Self.matchup(game)
        }
        return "\(game.awayAbbreviation) \(game.awayScore)  –  \(game.homeAbbreviation) \(game.homeScore)"
    }

    var body: some View {
        let game = alert.game
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(LineupStyle.liveDot).frame(width: 8, height: 8)
                Text(alert.headline.uppercased())
                    .font(.inter(14, .heavy)).tracking(0.6)
                    .foregroundStyle(LineupStyle.liveStatus)
                if !game.status.isEmpty {
                    Text(game.status.uppercased())
                        .font(.inter(14, .bold)).tracking(1.2).opacity(0.7)
                        .lineLimit(1)
                }
            }
            HStack(spacing: 14) {
                LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 26)
                Text(scoreline).font(.interDigits(26, .bold)).lineLimit(1)
            }
            if selectWatches {
                Text("Press Select to watch").font(.inter(15, .semibold)).opacity(0.7)
            }
        }
        .foregroundStyle(LineupStyle.mediaText)
        .padding(.horizontal, 24).padding(.vertical, 18)
        .lineupLiquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous),
                           fallback: Color.black.opacity(0.75), border: .clear)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(alert.headline). \(scoreline). \(game.status)")
    }
}

/// A minimal transport bar for recorded media.
///
/// A short left/right click skips fifteen seconds; a held press moves a local
/// destination at display cadence and accelerates. Decoder previews are
/// coalesced separately.
private struct TVSeekBar: View {
    @ObservedObject var controller: TVPlaybackController
    @ObservedObject var clock: PlaybackClock
    /// The server's thumbnails: the one for where the remote has got to
    /// rides over the bar while it scrubs.
    let preview: MobileSeekPreviewStore
    let focus: FocusState<TVPlayerControl?>.Binding
    let firstAction: () -> TVPlayerControl
    let onInteraction: () -> Void
    var onManualSeek: () -> Void = {}
    /// Where Up goes when there is something above the seek bar to go to:
    /// the Next Episode card.
    var chapters: [PlaybackChapter] = []
    var onUp: (() -> Void)? = nil
    @State private var target: Double?
    @State private var nativeRemoteSeekActive = false
    @State private var fallbackDirection: Double?
    @State private var fallbackEndTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private var shown: Double { target ?? controller.elapsed }

    private var progress: Double {
        guard controller.duration > 0 else { return 0 }
        return min(max(shown / controller.duration, 0), 1)
    }

    var body: some View {
        let selected = focus.wrappedValue == .scrubber
        VStack(spacing: 12) {
            PlaybackSeekTrack(value: progress, duration: controller.duration, chapters: chapters,
                              height: selected ? 11 : 7, tint: LineupStyle.highlight)
                .overlay(alignment: .leading) {
                    GeometryReader { bar in
                        let knobSize: CGFloat = selected ? 22 : 14
                        let x = min(max(0, progress * bar.size.width), bar.size.width)
                        Circle()
                            .fill(Color.white)
                            .frame(width: knobSize, height: knobSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(LineupStyle.highlight, lineWidth: selected ? 3.5 : 2)
                            )
                            .background {
                                let glow: CGFloat = selected ? 44 : 22
                                Circle()
                                    .fill(RadialGradient(colors: [LineupStyle.highlight.opacity(selected ? 0.7 : 0.35),
                                                                  LineupStyle.highlight.opacity(0)],
                                                         center: .center, startRadius: knobSize * 0.4, endRadius: glow / 2))
                                    .frame(width: glow, height: glow)
                            }
                            .position(x: x, y: bar.size.height / 2)
                    }
                    .allowsHitTesting(false)
                }
                .background { TVTimelineGlow(shown: selected) }
                .overlay(alignment: .topLeading) {
                    if let target {
                        GeometryReader { bar in
                            let width = TVSeekPreviewBubble.size.width
                            TVSeekPreviewBubble(store: preview, seconds: target)
                                .offset(x: min(max(0, progress * bar.size.width - width / 2), max(0, bar.size.width - width)),
                                        y: -TVSeekPreviewBubble.size.height - 34)
                        }
                        .allowsHitTesting(false)
                    }
                }
            HStack {
                Text(Self.clock(shown))
                Spacer(minLength: 0)
                Text("-" + Self.clock(max(0, controller.duration - shown)))
            }
            .font(.interDigits(15, .semibold))
            .foregroundStyle(LineupStyle.lightPurple.opacity(selected ? 1 : 0.68))
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .focusable()
        .focused(focus, equals: .scrubber)
        .focusEffectDisabled()
        .background(TVSeekRemoteInput(active: selected && scenePhase == .active, onBegin: { direction in
            nativeRemoteSeekActive = true
            fallbackEndTask?.cancel()
            fallbackEndTask = nil
            // onMoveCommand can deliver the click before UIKit recognizes the
            // same held press. Keep that first one-minute step and let the
            // display-cadence hold continue from it instead of double-skipping.
            if target == nil || fallbackDirection == nil {
                beginRemoteSeek(direction: direction)
            }
            fallbackDirection = nil
        }, onFrame: { direction, heldFor, delta in
            guard let target else { return }
            let next = PlaybackSeekPolicy.clamped(target + direction * PlaybackSeekPolicy.rate(heldFor: heldFor) * delta,
                                                   duration: controller.duration)
            guard abs(next - target) > 0.001 else { return }
            self.target = next
            controller.previewScrubbing(at: next)
            preview.request(at: next)
        }, onEnd: {
            nativeRemoteSeekActive = false
            finishScrubbing()
        }).frame(width: 1, height: 1).accessibilityHidden(true))
        .onMoveCommand { direction in
            switch direction {
            case .left:
                handleRemoteMove(-1)
            case .right:
                handleRemoteMove(1)
            case .up where onUp != nil:
                finishScrubbing()
                focus.wrappedValue = nil
                onUp?()
                onInteraction()
            case .down, .up:
                finishScrubbing()
                focus.wrappedValue = firstAction()
                onInteraction()
            default: break
            }
        }
        .onTapGesture {
            finishScrubbing()
            controller.togglePlayback()
            onInteraction()
        }
        .onChange(of: selected) { _, active in if !active { finishScrubbing() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { finishScrubbing() } }
        .onDisappear {
            fallbackEndTask?.cancel()
            fallbackEndTask = nil
            fallbackDirection = nil
            nativeRemoteSeekActive = false
            controller.finishScrubbing(resume: false)
            target = nil
            preview.cancel()
        }
        .transaction { if target != nil { $0.animation = nil } }
        .accessibilityLabel("Playback position")
        .accessibilityValue(Self.clock(shown) + " of " + Self.clock(controller.duration))
        .accessibilityHint("Select to play or pause. Left or right skips one minute. Hold to scrub.")
    }

    private func finishScrubbing() {
        fallbackEndTask?.cancel()
        fallbackEndTask = nil
        fallbackDirection = nil
        guard let target else { return }
        controller.endScrubbing(at: target)
        self.target = nil
        preview.cancel()
        onInteraction()
    }

    /// SwiftUI's standard directional command is the reliable click path on
    /// tvOS. It also acts as a repeat fallback if UIKit does not own a held
    /// press on a particular Siri Remote. Repeats advance in one-minute steps;
    /// the native gesture, when available, takes over for smooth acceleration.
    private func handleRemoteMove(_ direction: Double) {
        guard !nativeRemoteSeekActive else { return }

        if target == nil {
            onManualSeek()
            controller.beginScrubbing()
            guard controller.isScrubbing else { return }
        }
        let base = target ?? controller.elapsed
        let destination = PlaybackSeekPolicy.remoteCommandTarget(
            from: base, direction: direction, duration: controller.duration)
        target = destination
        fallbackDirection = direction
        controller.previewScrubbing(at: destination)
        preview.request(at: destination)
        scheduleFallbackFinish(direction: direction)
        onInteraction()
    }

    private func scheduleFallbackFinish(direction: Double) {
        fallbackEndTask?.cancel()
        fallbackEndTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled,
                  !nativeRemoteSeekActive,
                  fallbackDirection == direction else { return }
            finishScrubbing()
        }
    }

    private func beginRemoteSeek(direction: Double) {
        onManualSeek()
        controller.beginScrubbing()
        guard controller.isScrubbing else { return }
        let destination = PlaybackSeekPolicy.clamped(
            controller.elapsed + direction * PlaybackSeekPolicy.remoteTapSkip,
            duration: controller.duration)
        target = destination
        controller.previewScrubbing(at: destination)
        preview.request(at: destination)
        onInteraction()
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

/// The picture at the place being scrubbed to, from the server's
/// thumbnails, with its time under it. Only drawn where the server has them.
private struct TVSeekPreviewBubble: View {
    static let size = CGSize(width: 336, height: 222)
    @ObservedObject var store: MobileSeekPreviewStore
    let seconds: Double

    var body: some View {
        if let info = store.source?.info {
            let index = info.index(at: seconds)
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            VStack(spacing: 8) {
                ZStack {
                    Color.black
                    if let frame = store.frame, frame.index == index {
                        Image(decorative: frame.image, scale: 1).resizable().scaledToFill()
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(width: Self.size.width - 16, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(PlaybackJournal.clock(seconds)).font(.interDigits(17, .bold))
                    .foregroundStyle(LineupStyle.mediaText)
            }
            .padding(8)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Color.black.opacity(0.88), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
        }
    }
}

private struct TVPlayerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .brightness(configuration.isPressed ? 0.10 : 0)
            .animation(.spring(response: 0.14, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

private struct TVPlayerButton: View {
    let title: String
    let symbol: String
    var active: Bool = false
    let focus: FocusState<TVPlayerControl?>.Binding
    let id: TVPlayerControl
    let action: () -> Void

    var body: some View {
        let selected = focus.wrappedValue == id
        Button(action: action) {
            TVPlayerControlGlyph(symbol: symbol, title: title, active: active, focused: selected)
        }
        // The button draws its own focus and press state, so tvOS's plate
        // would sit on top of it as a second, larger highlight.
        .buttonStyle(TVPlayerButtonStyle()).focused(focus, equals: id).focusEffectDisabled()
        .tvRemoteTrackFocus(selected, select: action)
        .accessibilityLabel(title)
    }
}

/// Every player action uses the same compact, outlined glyph target. The
/// focus treatment follows the symbol's own shape instead of a text capsule,
/// with a floating tooltip label above the focused button.
private struct TVPlayerControlGlyph: View {
    let symbol: String
    let title: String
    var active: Bool = false
    let focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: 23, weight: .semibold, design: .rounded))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(active ? LineupStyle.highlight : LineupStyle.mediaText)
            .frame(width: 58, height: 56)
            // Over a moving picture a small control's ordinary step up can't
            // be seen, so the one the remote is on rises well clear of the
            // row, brightens, and casts a shadow -- still no frame. The
            // shadow is the button's own shape's and only that one's: every
            // button used to cast one of all it held, and the one in hand
            // two more and a filter, worked out again over every frame of
            // the picture behind them.
            .background {
                ZStack {
                    if focused {
                        shape.fill(Color.black).shadow(color: .black.opacity(0.6), radius: 14, y: 9)
                    }
                    shape.fill(LineupPresentationStyle.card.opacity(0.98))
                    shape.fill(Color.white.opacity(focused ? 0.38 : 0))
                }
            }
            .overlay(shape.strokeBorder(LineupPresentationStyle.border, lineWidth: 1))
            .scaleEffect(focused ? Self.focusedScale : 1)
            .offset(y: focused ? -6 : 0)
            .overlay(alignment: .top) {
                if focused {
                    Text(title)
                        .font(.inter(16, .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                        .offset(y: -50)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .allowsHitTesting(false)
                }
            }
            .zIndex(focused ? 10 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.78), value: focused)
    }

    static let focusedScale: CGFloat = 1.22
}
