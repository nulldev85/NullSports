import SwiftUI

struct MobileLiveView: View {
    @Environment(SportsLibrary.self) private var rootLibrary
    @State private var combinedLibrary: SportsLibrary?
    private var library: SportsLibrary { combinedLibrary ?? rootLibrary }
    @EnvironmentObject private var reminders: GameReminders
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.mobileUsesNativeTabBarLayout) private var usesNativeTabBarLayout
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    /// On the unfolded Duo, the header sits up in the band beside the clock.
    @State private var topBand = false
    @State private var screenWidth: CGFloat = 0
    @State private var league: SportsLeague?
    @State private var soccerCompetition: String?
    @State private var onlyFollowed = false
    @State private var finalsExpanded = false
    /// Selected calendar day offset relative to today (-4 ... +6, where 0 is Today).
    @State private var selectedDayOffset = 0
    @State private var homeRevision = 0
    private static let dayOffsets = Array(-4...6)
    @StateObject private var gameReplays = MobileGameReplayStore()
    @State private var selectedGameReplay: MobileGameReplaySelection?
    @State private var catchUpChannel: MobileSportsCatchUpChannel?
    @State private var pendingCatchUp: MobileGameReplaySelection?
    @State private var catchUpLookup: Task<Void, Never>?
    @State private var choosingChannel: SportsGame?
    @State private var showingEventChannels: SportsGame?
    @State private var pendingStream: XtreamStream?
    @State private var pendingProviderChannel: MobileProviderChannel?
    @State private var providerSelectionTask: Task<Void, Never>?
    @State private var connectingProvider: String?
    @ScaledMetric(relativeTo: .caption2) private var providerInfoHeight = MobilePlayerLayout.inlineProviderHeight
    @State private var providerSelectionError: String?
    @State private var pendingGame: SportsGame?
    @State private var upcomingGame: SportsGame?
    @State private var racingDetails: SportsGame?
    @State private var teamPage: MobileTeamPageTarget?
    @State private var showsChannelSyncMessage = false
    @State private var previewStream: XtreamStream?
    @State private var expanded = false
    /// The game the preview belongs to. Needed to offer "Choose another
    /// channel" and to scope a saved preference after the picker returns.
    @State private var previewGame: SportsGame?
    /// The channel before the one in the preview, for Last Channel.
    @State private var previousChannel: XtreamStream?
    /// The channel just moved to, named over the picture for a moment.
    @State private var channelBanner: MobileChannelBannerInfo?
    @State private var bannerTask: Task<Void, Never>?
    /// Both teams have a usable preference and they disagree.
    @State private var feedChoice: FeedChoice?
    /// A channel was just chosen for this game; ask how long it should apply.
    @State private var scopingSelection: PendingSelection?
    @StateObject private var playbackSlot = MobilePlaybackSlot()
    /// The watched game's stats, held behind the picture.
    @StateObject private var gameStats = MobileGameStats()
    @StateObject private var autoSync = MobileAutoSync()
    /// The stats are open: under the picture upright, beside it on its side.
    @State private var showsStats = false
    @State private var syncingStats = false
    @State private var playerControlsVisible = true
    /// Two games at once, full screen.
    @State private var multiview: MobileMultiviewSession?
    @State private var railMemo = MobileSportsRailMemo()
    @State private var pickingMultiviewSecond = false
    /// The game on screen, kept while a channel is chosen for the one to
    /// watch beside it.
    @State private var multiviewFirst: MobileMultiviewSession.Tile?
    @State private var multiviewPicking: SportsGame?
    @State private var multiviewSecond: MobileMultiviewSession.Tile?
    /// A new selection gets a new controller; see `MobilePlaybackSlot`.
    private var playback: MobilePlaybackController {
        get { playbackSlot.controller }
        nonmutating set { playbackSlot.controller = newValue }
    }
    /// The sports list, dropped from the pill under the masthead.
    @State private var leagueMenuOpen = false
    /// Sports turned off for this tab; see `SportsVisibility`.
    @AppStorage(SportsVisibility.storageKey) private var hiddenLeaguesRaw = ""
    @AppStorage(SportsCompetitionVisibility.storageKey) private var hiddenCompetitionsRaw = ""
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var noSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var noSpoilerTeamsRaw = ""
    @AppStorage(LineupHolidayTheme.enabledKey) private var christmasEnabled = false
    @State private var choosingSports = false
    private var hiddenLeagues: Set<SportsLeague> { SportsVisibility.hidden(hiddenLeaguesRaw) }
    private var hiddenCompetitions: Set<String> { SportsCompetitionVisibility.hidden(hiddenCompetitionsRaw) }
    var isActive = true
    var onFullscreenChange: (Bool) -> Void = { _ in }
    let onPlay: (XtreamStream) -> Void

    /// Today's games, sorted into what the screen actually draws.
    ///
    /// Computed once per render and passed down. These used to be computed
    /// properties, and a computed property is recomputed at every mention:
    /// one pass over this screen walked every game, checked every clock and
    /// sorted the lot ten times over, which is what a tab switch waited for.
    struct Slate {
        let all: [SportsGame]
        /// The viewer's own games, live first and soonest next. Held out of
        /// the sections below rather than repeated in them.
        let mine: [SportsGame]
        let live: [SportsGame]
        /// Upcoming games already grouped, so the section loop does not filter
        /// the whole list again for each day it draws.
        let days: [(day: Date, games: [SportsGame])]
        /// Today's completed games, held in a collapsed drawer below the live
        /// and upcoming slate.
        let final: [SportsGame]
    }

    private var selectedDate: Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: selectedDayOffset, to: today) ?? today
    }

    private func date(for offset: Int) -> Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
    }

    private func dayLabel(for offset: Int, date: Date) -> String {
        switch offset {
        case -1: "Yesterday"
        case 0: "Today"
        case 1: "Tomorrow"
        default: date.formatted(.dateTime.weekday(.abbreviated).day())
        }
    }

    private func slate() -> Slate {
        let hidden = league == nil ? hiddenLeagues : []
        let hiddenComps = soccerCompetition == nil ? hiddenCompetitions : []
        let calendar = Calendar.current

        // When browsing a specific past or future day, read directly from the
        // cached on-demand day slate in `SportsLibrary`.
        if selectedDayOffset != 0 {
            let dayPool = library.games(forDay: selectedDate, hiddenLeagues: hidden).map(gameStats.shield).filter {
                (league == nil || $0.league == league)
                    && !($0.league == .soccer && $0.competition.map { hiddenComps.contains($0.id) } == true)
                    && (!onlyFollowed || library.isFollowing($0))
                    && (league != .soccer || soccerCompetition == nil || $0.competition?.id == soccerCompetition)
            }
            var byDay: [Date: [SportsGame]] = [:]
            var live: [SportsGame] = []
            var finals: [SportsGame] = []
            for game in dayPool {
                if game.isLive { live.append(game) }
                else if game.isUpcoming {
                    byDay[calendar.startOfDay(for: game.start), default: []].append(game)
                } else if game.state == "post" {
                    finals.append(game)
                }
            }
            let active = live + byDay.values.flatMap { $0 }
            return Slate(all: active, mine: [], live: live,
                         days: byDay.keys.sorted().map { ($0, (byDay[$0] ?? []).sorted { $0.start < $1.start }) },
                         final: finals.sorted { $0.start > $1.start })
        }

        let all = library.games(for: league).map(gameStats.shield).filter {
            !hidden.contains($0.league)
                && !($0.league == .soccer && $0.competition.map { hiddenComps.contains($0.id) } == true)
                && (!onlyFollowed || library.isFollowing($0))
                && (league != .soccer || soccerCompetition == nil || $0.competition?.id == soccerCompetition)
        }
        let now = Date()
        var byDay: [Date: [SportsGame]] = [:]
        var live: [SportsGame] = []
        // Followed teams' games sit in the list where their time puts them;
        // My Teams narrows the list to them rather than lifting them out, so
        // there is no separate list of them.
        for game in all {
            if game.isLive { live.append(game) }
            if game.isUpcoming {
                byDay[calendar.startOfDay(for: game.start), default: []].append(game)
            }
        }
        let rawForFinals = league.map { library.gamesByLeague[$0] ?? [] }
            ?? SportsLeague.allCases.flatMap { library.gamesByLeague[$0] ?? [] }
        let finalGames = rawForFinals.map(gameStats.shield).filter {
            let age = now.timeIntervalSince($0.start)
            let recent = calendar.isDateInToday($0.start) || (age >= 0 && age < 12 * 60 * 60)
            return $0.state == "post"
                && recent
                && library.isListed($0)
                && !hidden.contains($0.league)
                && !($0.league == .soccer && $0.competition.map { hiddenComps.contains($0.id) } == true)
                && (!onlyFollowed || library.isFollowing($0))
                && (league != .soccer || soccerCompetition == nil || $0.competition?.id == soccerCompetition)
        }.sorted { $0.start > $1.start }
        return Slate(all: all, mine: [], live: live,
                     days: byDay.keys.sorted().map { ($0, byDay[$0] ?? []) },
                     final: finalGames)
    }

    /// Everything on now in every league, for the scoreboard under the
    /// preview, whichever league or teams the list below it is showing.
    private func liveEverywhere() -> [SportsGame] {
        let hidden = hiddenLeagues
        let hiddenComps = hiddenCompetitions
        return library.games(for: nil).map(gameStats.shield).filter {
            $0.isLive
                && !hidden.contains($0.league)
                && !($0.league == .soccer && $0.competition.map { hiddenComps.contains($0.id) } == true)
        }
            .map { (game: $0, followed: library.isFollowing($0)) }
            .sorted { left, right in
                if left.followed != right.followed { return left.followed }
                return left.game.start < right.game.start
            }
            .map(\.game)
    }

    /// The phone is on its side. Every iPhone has a compact height there and
    /// only there.
    private var sideways: Bool { verticalSizeClass == .compact }

    /// The preview fills the screen when asked to, and whenever the phone is
    /// on its side. Worked out from the orientation rather than set when it
    /// changes, so the preview fills the screen inside the rotation itself
    /// instead of a beat after it, and upright again it is back among the
    /// cards in the same single move.
    ///
    /// Only on this tab: a player kept for Picture in Picture while another
    /// tab is open must not take the screen from it when the phone turns.
    private var fillsScreen: Bool { isActive && previewStream != nil && (expanded || sideways) && !splitsScreen }

    /// Expanded on the unfolded Duo held upright: the picture takes the top
    /// half of the screen, edge to edge, and the page carries on in the
    /// bottom half -- the score, the stats, the games. Folded into laptop
    /// mode, the picture is on the upper screen and the rest on the lower,
    /// where filling the screen left it straddling the fold. Every other
    /// phone, and the Duo on its side, fills the screen as before.
    private var splitsScreen: Bool { isActive && previewStream != nil && expanded && !sideways && topBand }

    /// The picture has the screen to itself, or its top half.
    private var immersive: Bool { fillsScreen || splitsScreen }

    /// The masthead, league strip, and day bar at fixed heights so the preview
    /// knows where to sit below them.
    private static let mastheadHeight: CGFloat = 62
    private static let leagueStripHeight: CGFloat = 48
    private static let dayStripHeight: CGFloat = 40
    private static var headerHeight: CGFloat { mastheadHeight + leagueStripHeight + dayStripHeight }
    /// The margin the preview and the score bar under it keep from the edges.
    private static let inset: CGFloat = LineupPanelStyle.margin

    var body: some View {
        // Avoid rebuilding and sorting the full multi-league slate on every
        // player control or stats update while a fullscreen game covers it.
        let slate = fillsScreen ? nil : slate()
        // The game in the preview, as the schedule has it now, so its score
        // keeps up while it plays.
        let watching = previewGame.map { game in
            slate?.all.first { $0.id == game.id }
                // Narrowed to a league or to followed teams, the list may not
                // hold the game being watched; the schedule still does.
                ?? library.gamesByLeague[game.league]?.first { $0.id == game.id }.map(gameStats.shield)
                ?? gameStats.shield(game)
        }
        // The game the stats panel can follow: on ESPN's play-by-play.
        let statsGame = MobileGameStats.supports(watching) ? watching : nil
        let statsOpen = showsStats && statsGame != nil && previewStream != nil
        let statsBeside = statsOpen && fillsScreen && sideways
        let statsBelow = statsOpen && fillsScreen && !sideways
        return NavigationStack {
            GeometryReader { viewport in
                // The preview sits in the same margins as the cards, under the
                // header, and moves to the top of the screen as it expands.
                let videoHeight = (viewport.size.width - Self.inset * 2) * 9 / 16
                let metadataHeight: CGFloat = watching == nil ? 106 : 0
                let timelineHeight: CGFloat = playback.catchUpSource != nil && playback.error == nil
                    ? MobilePlayerLayout.inlineTimelineHeight : 0
                let providerHeight = previewStream == nil ? 0 : providerInfoHeight
                let previewTop = Self.headerHeight + 4
                let fullHeight = MobilePlayerLayout.fullscreenHeight(
                    containerHeight: viewport.size.height,
                    safeAreaTop: viewport.safeAreaInsets.top,
                    safeAreaBottom: viewport.safeAreaInsets.bottom)
                // The upper half of the unfolded Duo, down to the fold.
                let splitHeight = (fullHeight / 2).rounded()
                // In portrait fullscreen with Game Center expanded, dock the
                // 16:9 picture cleanly below the status bar so stats never
                // cover a single pixel of the game.
                let dockedVideoHeight = (viewport.size.width * 9 / 16).rounded()
                let dockedTopInset = max(viewport.safeAreaInsets.top, 0)
                let dockedPlayerHeight = dockedTopInset + dockedVideoHeight
                let statsCollapsedTab = !statsOpen && !playerControlsVisible && fillsScreen && !sideways
                    && statsGame != nil && previewStream != nil && !pickingMultiviewSecond
                let playerHeight = statsBelow ? dockedPlayerHeight
                    : fillsScreen ? fullHeight
                    : splitsScreen ? splitHeight
                    : videoHeight + providerHeight + metadataHeight + timelineHeight
                ZStack(alignment: .top) {
                    if let slate {
                        VStack(spacing: 0) {
                            if !splitsScreen {
                                masthead(slate)
                                    .padding(.trailing, topBand ? MobileTopBand.clockCorner(screenWidth) : 0)
                                leagueBar
                                dayBar
                            }
                            if previewStream != nil && !pickingMultiviewSecond {
                                Color.clear.frame(height: splitsScreen ? splitHeight
                                                  : 4 + videoHeight + providerHeight + metadataHeight + timelineHeight)
                                if statsOpen, let statsGame {
                                    // Upright, the stats take the room under the
                                    // picture that the games had.
                                    MobileGameStatsPanel(stats: gameStats, game: statsGame, autoSync: autoSync.status,
                                                         onSync: { syncingStats = true },
                                                         onClose: { toggleStats() })
                                        .clipShape(RoundedRectangle(cornerRadius: LineupStyle.compactRadius, style: .continuous))
                                        .padding(.horizontal, Self.inset).padding(.top, 10).padding(.bottom, 8)
                                        .transition(.opacity)
                                } else if let watching {
                                    MobileLiveScoreboard(watching: watching, live: liveEverywhere()) { open($0) }
                                        .padding(.horizontal, Self.inset).padding(.top, 10)
                                        .padding(.bottom, 4)
                                }
                            }
                            if !statsOpen { slateList(slate) }
                        }
                        .allowsHitTesting(!fillsScreen)
                        .accessibilityHidden(fillsScreen)
                    }

                    if let stream = previewStream {
                        if pickingMultiviewSecond && !fillsScreen {
                            TimelineView(.periodic(from: .now, by: 15)) { clock in
                                let currentProgram = library.guidePrograms(for: stream).first {
                                    $0.start <= clock.date && clock.date < $0.end
                                }
                                VStack {
                                    Spacer(minLength: 0)
                                    HStack {
                                        Spacer(minLength: 0)
                                        MobileLiveMultiviewMiniPlayer(
                                            controller: playback,
                                            stream: stream,
                                            program: currentProgram,
                                            onReturnToPlayer: {
                                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                                    pickingMultiviewSecond = false
                                                    setExpanded(true)
                                                }
                                            },
                                            onClose: {
                                                pickingMultiviewSecond = false
                                                closePreview()
                                            }
                                        )
                                    }
                                }
                                .padding(.trailing, 16)
                                .padding(.bottom, 16)
                            }
                            .id(ObjectIdentifier(playback))
                        } else {
                        TimelineView(.periodic(from: .now, by: 30)) { clock in
                            MobileGuidePlayer(
                                controller: playback,
                                stream: stream,
                                program: library.guidePrograms(for: stream).first {
                                    $0.start <= clock.date && clock.date < $0.end
                                },
                                expanded: immersive,
                                showsMetadata: watching == nil,
                                videoHeight: statsBelow ? dockedVideoHeight : (fillsScreen ? fullHeight : splitsScreen ? splitHeight : videoHeight),
                                // In the top half or docked above Game Center,
                                // controls stay neatly inside the 16:9 frame.
                                screenInsets: statsBelow
                                    ? EdgeInsets(top: 6, leading: viewport.safeAreaInsets.leading, bottom: 6,
                                                 trailing: viewport.safeAreaInsets.trailing)
                                    : splitsScreen
                                    ? EdgeInsets(top: max(viewport.safeAreaInsets.top, 16),
                                                 leading: viewport.safeAreaInsets.leading, bottom: 0,
                                                 trailing: viewport.safeAreaInsets.trailing)
                                    : viewport.safeAreaInsets,
                                providerName: library.providerName(for: stream),
                                onClose: closePreview,
                                // On its side the phone itself is the control:
                                // upright again is the way back.
                                onExpand: sideways ? nil : { setExpanded(!expanded) },
                                onRetry: {
                                    playback.start(urls: library.playbackURLs(for: stream),
                                                   channelID: stream.id)
                                },
                                onChooseChannel: chooseAnotherChannelAction,
                                // Up and down the viewer's favourites.
                                onStepChannel: channelStepper(around: stream),
                                lastChannelName: lastChannel?.name,
                                onLastChannel: { if let last = lastChannel { tune(last) } },
                                channelBanner: channelBanner,
                                watchingGameID: previewGame?.id,
                                onWatchGame: { watchGame($0) },
                                onSelectChannel: { tune($0) },
                                onStartMultiview: {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                        setExpanded(false)
                                        pickingMultiviewSecond = true
                                    }
                                },
                                onToggleStats: statsGame == nil ? nil : { toggleStats() },
                                statsShown: statsOpen,
                                onControlsVisibilityChange: { visible in
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        playerControlsVisible = visible
                                    }
                                }
                            )
                            .environment(library)
                            .padding(.top, statsBelow ? dockedTopInset : 0)
                            .frame(height: playerHeight, alignment: .top)
                            // On its side, the picture makes room for the
                            // stats beside it rather than going under them.
                            .padding(.trailing, statsBeside ? Self.statsWidth(viewport) + viewport.safeAreaInsets.trailing : 0)
                            .background(statsBelow ? Color.black : LineupStyle.background)
                            // Squared off like the Guide's own cells until it
                            // fills the screen.
                            .clipShape(RoundedRectangle(cornerRadius: immersive ? 0 : LineupStyle.compactRadius,
                                                        style: .continuous))
                            .padding(.horizontal, immersive ? 0 : Self.inset)
                        }
                        .offset(y: immersive ? 0 : previewTop)
                        .ignoresSafeArea(fillsScreen ? .all : [], edges: .all)
                        .id(ObjectIdentifier(playback))
                        .modifier(MobileDismissGesture(
                            enabled: immersive,
                            onBeginExit: { playback.freezePictureForExit() },
                            onDismiss: closePreview))
                        .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }

                    if statsBeside, let statsGame {
                        MobileGameStatsPanel(stats: gameStats, game: statsGame, sideways: true, autoSync: autoSync.status,
                                             onSync: { syncingStats = true },
                                             onClose: { toggleStats() })
                            .padding(.top, viewport.safeAreaInsets.top)
                            // Clear of the home indicator, so the last row can
                            // be scrolled to and read.
                            .padding(.bottom, viewport.safeAreaInsets.bottom)
                            .frame(width: Self.statsWidth(viewport))
                            .padding(.trailing, viewport.safeAreaInsets.trailing)
                            .background(LineupPanelStyle.fill)
                            // The screen's height, as the picture beside it
                            // has. Left to grow, it took the height of the page
                            // behind the picture, taller than the screen, and
                            // the end of a long list sat off the bottom.
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .frame(height: fullHeight, alignment: .top)
                            .ignoresSafeArea()
                            .transition(.move(edge: .trailing))
                    }

                    if statsBelow, let statsGame {
                        let panelHeight = max(240, fullHeight - dockedPlayerHeight)
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            MobileGameStatsPanel(stats: gameStats, game: statsGame, sideways: false, autoSync: autoSync.status,
                                                 onSync: { syncingStats = true },
                                                 onClose: { toggleStats() })
                                .padding(.bottom, viewport.safeAreaInsets.bottom)
                                .frame(maxWidth: .infinity)
                                .frame(height: panelHeight, alignment: .top)
                                .background(LineupStyle.background)
                                .overlay(alignment: .top) {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.08))
                                        .frame(height: 0.5)
                                }
                        }
                        .frame(height: fullHeight, alignment: .bottom)
                        .ignoresSafeArea()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if statsCollapsedTab, let statsGame {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            MobileCompactStatsTab(stats: gameStats, game: statsGame) {
                                toggleStats()
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, max(viewport.safeAreaInsets.bottom, 10) + 8)
                        }
                        .frame(height: fullHeight, alignment: .bottom)
                        .ignoresSafeArea()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if leagueMenuOpen && !immersive {
                        // Everything under the header steps back. The pill
                        // stays in reach: it is how the list closes, too.
                        Color.black.opacity(MobileMenuGlass.backdrop)
                            .padding(.top, Self.headerHeight)
                            .onTapGesture { setLeagueMenu(false) }
                            .transition(.opacity)
                            .accessibilityHidden(true)
                        MobileLeagueMenu(entries: leagueEntries(), selected: league,
                                         maxHeight: viewport.size.height - Self.headerHeight - 20,
                                         onChooseSports: {
                                             setLeagueMenu(false)
                                             choosingSports = true
                                         }) { choice in
                            league = choice
                            setLeagueMenu(false)
                        }
                        // A column hung from the pill, down the left side:
                        // it opens where the thumb already is.
                        .frame(width: min(300, viewport.size.width - 32))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .padding(.top, Self.headerHeight - 4)
                        // Opens with a little growth from the pill; closes
                        // fading out. Not a compositing group: drawn apart
                        // from the screen, the frost would have nothing behind
                        // it to see.
                        .transition(.asymmetric(
                            insertion: reduceMotion ? AnyTransition.opacity
                                : AnyTransition.scale(scale: 0.94, anchor: .topLeading).combined(with: .opacity),
                            removal: AnyTransition.opacity.animation(.easeOut(duration: 0.14))))
                        .accessibilityAction(.escape) { setLeagueMenu(false) }
                    }
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                screenWidth = size.width
                topBand = MobileTopBand.isOpen(size, verticalBars: verticalBars)
            }
            // Up into the band beside the clock, which is otherwise empty
            // above the header. The full-screen player takes the whole
            // screen whichever way.
            .ignoresSafeArea(.container, edges: topBand && !fillsScreen ? .top : [])
            .mobileHideScrollEdges()
            .background { MobileThemeBackdrop().ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(immersive || !usesNativeTabBarLayout ? .hidden : .visible, for: .tabBar)
            .statusBarHidden(immersive)
            .persistentSystemOverlays(immersive ? .hidden : .automatic)
            // Turning the phone needs no animation of its own: the rotation
            // already carries everything that follows from it.
            .onChange(of: immersive) { _, value in
                onFullscreenChange(value)
                if value { leagueMenuOpen = false }
            }
            .onChange(of: sideways) { _, value in
                // A preview made full screen by hand, then turned on its side,
                // comes back upright as the preview, not as full screen.
                if value { expanded = false }
            }
            .lineupSheet(item: $racingDetails) { RacingSessionDetails(game: $0) }
            .lineupSheet(isPresented: $choosingSports) {
                NavigationStack { MobileSportsVisibilityView(showsDone: true) }
                    .tint(LineupStyle.highlight)
                    .preferredColorScheme(.dark)
            }
            // A sport turned off while it is the one on screen gives way to
            // every sport.
            .onChange(of: hiddenLeaguesRaw) { _, _ in
                if let league, hiddenLeagues.contains(league) { self.league = nil }
            }
            // Something else began playing -- a film from the Library, a
            // channel in TV Guide -- and stopped this game: put it away.
            .onReceive(NotificationCenter.default.publisher(for: MobilePlaybackController.stoppedForAnother)) { note in
                if (note.object as AnyObject?) === playback { closePreview() }
            }
            .lineupFullScreenCover(item: $teamPage) { MobileTeamPage(target: $0) }
            .lineupFullScreenCover(item: $multiview) { session in
                MobileMultiviewView(session: session).environment(library)
            }
            .lineupFullScreenCover(item: $multiviewPicking, onDismiss: {
                // Opened once the picker has gone: one full-screen cover
                // can't come up while a sheet is still leaving.
                if let first = multiviewFirst, let second = multiviewSecond { launchMultiview([first, second]) }
                multiviewFirst = nil
                multiviewSecond = nil
            }) { game in
                MobileChannelPicker(library: library, game: game) { stream in
                    multiviewSecond = MobileMultiviewSession.Tile(stream: stream, game: game)
                    multiviewPicking = nil
                }
            }
            .lineupSheet(isPresented: $syncingStats) {
                if let statsGame {
                    MobileStatsSyncSheet(stats: gameStats, game: statsGame,
                                         autoSync: gameStats.autoSyncSport == nil ? nil : autoSync)
                }
            }
            // Auto Sync reads the scoreboard while the stats are open on a
            // live game, from whichever player is showing it.
            .task(id: "\(statsOpen)|\(watching?.isLive == true)|\(previewStream?.id ?? -1)|\(autoSync.isEnabled)") {
                guard statsOpen, autoSync.isEnabled else { autoSync.stop(); return }
                let slot = playbackSlot
                autoSync.run(for: gameStats, channel: previewStream?.id,
                             frames: { [weak slot] in await slot?.controller.captureFrame() },
                             release: { [weak slot] in slot?.controller.releaseFrameOutput() })
            }
            // The stats follow the game on screen from the moment it opens,
            // shown or not, so what the picture needs is there when they are.
            .task(id: "\(previewGame?.id ?? "")|\(previewStream?.id ?? -1)") {
                let slot = playbackSlot
                gameStats.playerLag = { [weak slot] in slot?.controller.secondsBehindLive ?? 0 }
                gameStats.follow(previewStream == nil ? nil : previewGame, channelID: previewStream?.id)
                if previewGame == nil { showsStats = false }
            }
            .lineupFullScreenCover(item: $selectedGameReplay) { selection in
                MobileGameReplayPlayer(selection: selection).environment(library)
            }
            .lineupFullScreenCover(item: $catchUpChannel, onDismiss: finishCatchUpSelection) { channel in
                sportsCatchUpSheet(channel)
            }
            .overlay(alignment: .top) {
                if let connectingProvider {
                    ProgressView("Opening \(connectingProvider)…")
                        .font(.inter(14, .semibold)).padding(16)
                        .background(LineupStyle.background, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .onDisappear { catchUpLookup?.cancel(); autoSync.stop() }
            .task(id: rootLibrary.eventChannelsInputs + [AnyHashable(isActive)]) {
                guard isActive else { return }
                let combined = await rootLibrary.combinedGuide { guide in
                    if !Task.isCancelled { combinedLibrary = guide }
                }
                if !Task.isCancelled { combinedLibrary = combined }
            }
            .lineupSheet(item: $showingEventChannels, onDismiss: finishChannelSelection) { game in
                MobileEventChannelsSheet(library: library, game: game,
                    playingID: previewStream.map { library.playbackSource(for: $0).stream.id },
                    playingProfileID: previewStream.flatMap { library.playbackSource(for: $0).library.activeProfile?.id }) { source in
                    pendingProviderChannel = source
                    pendingGame = game
                    showingEventChannels = nil
                }
            }
            .lineupMessage("Channel unavailable", symbol: "exclamationmark.triangle",
                isPresented: Binding(get: { providerSelectionError != nil }, set: { if !$0 { providerSelectionError = nil } }),
                message: providerSelectionError ?? "")
            // A game still to come opens its own page: when and where, where
            // it is on in the guide, a reminder, and each side's form.
            .lineupFullScreenCover(item: $upcomingGame, onDismiss: finishChannelSelection) { game in
                MobileGamePreview(library: library, game: game) { source in
                    pendingProviderChannel = source
                    pendingGame = game
                }
                .environmentObject(reminders)
            }
            .lineupChoices("Streams are still syncing…", symbol: "arrow.clockwise",
                           isPresented: $showsChannelSyncMessage,
                           message: "Lineup is still matching channels to games. The channel list is incomplete until it finishes — try this game again in a moment.",
                           cancelTitle: "OK") { [] }
            .lineupFullScreenCover(item: $choosingChannel, onDismiss: finishChannelSelection) { game in
                MobileChannelPicker(library: library, game: game) { stream in
                    pendingStream = stream
                    pendingGame = game
                    choosingChannel = nil
                }
            }
            // Both teams have a saved channel and they disagree — the one case
            // where a preference cannot answer on its own.
            .lineupChoices("Which feed?", symbol: "tv", isPresented: presenting($feedChoice),
                           message: feedChoice.map {
                               "\($0.home.team) prefers \($0.home.channelName). \($0.away.team) prefers \($0.away.channelName)."
                           }) {
                guard let choice = feedChoice else { return [] }
                return [
                    MobileMenuItem(choice.home.channelName, id: "home") {
                        feedChoice = nil
                        if let stream = library.stream(withID: choice.home.streamID) {
                            showPreview(stream, for: choice.game)
                        }
                    },
                    MobileMenuItem(choice.away.channelName, id: "away") {
                        feedChoice = nil
                        if let stream = library.stream(withID: choice.away.streamID) {
                            showPreview(stream, for: choice.game)
                        }
                    },
                    MobileMenuItem("Choose Another Channel", symbol: "list.bullet.rectangle", id: "other") {
                        let game = choice.game
                        feedChoice = nil
                        choosingChannel = game
                    }
                ]
            } onCancel: { feedChoice = nil }
            // After a manual pick: how long should it apply?
            .lineupChoices("Use this channel for…", symbol: "star.square.on.square",
                           isPresented: presenting($scopingSelection),
                           message: scopingSelection.map {
                               "\($0.stream.name) is playing now. Lineup can remember it for one of these teams."
                           }) {
                guard let selection = scopingSelection else { return [] }
                let sides = library.preferenceSides(for: selection.game).map { side in
                    MobileMenuItem("Always for the \(side.role) (\(side.team))", symbol: "star",
                                   id: "side-\(side.id)") {
                        // The broader team preference also remembers the
                        // channel for this exact game. That makes all three
                        // scope choices deterministic even when an ad-hoc
                        // sports channel has no guide data to verify it later.
                        library.saveGameSelection(selection.stream, for: selection.game)
                        library.savePreference(selection.stream, for: side.key, teamName: side.team)
                        scopingSelection = nil
                    }
                }
                return [MobileMenuItem("Just This Game", symbol: "sportscourt", id: "game") {
                    library.saveGameSelection(selection.stream, for: selection.game)
                    scopingSelection = nil
                }] + sides
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    catchUpLookup?.cancel()
                    providerSelectionTask?.cancel(); connectingProvider = nil
                }
                // Leaving the Live tab still closes the preview, unless it is
                // the stream currently playing in the PiP window.
                if active { playback.resume() } else { leagueMenuOpen = false }
                if !active && !playback.pictureInPictureActive { closePreview() }
            }
            .onChange(of: library.streamsRevision) { _, _ in
                if let stream = previewStream, library.stream(withID: stream.id) == nil {
                    closePreview(); previousChannel = nil; scopingSelection = nil
                    catchUpLookup?.cancel(); pendingCatchUp = nil; catchUpChannel = nil
                }
            }
            .onChange(of: rootLibrary.enabledProfiles.map(\.id)) { _, _ in
                if let stream = previewStream {
                    let source = library.playbackSource(for: stream)
                    if library.stream(withID: stream.id) == nil
                        || source.library.activeProfile.map({ rootLibrary.isProviderEnabled($0.id) }) != true { closePreview() }
                }
            }
            .onChange(of: playback.isPlaying) { _, playing in
                // Genuinely playing, not merely selected: a channel that never
                // decodes must not reach the recent list.
                if playing, let stream = previewStream { library.recordRecentChannel(stream) }
            }
            .onChange(of: scenePhase) { _, phase in
                guard previewStream != nil else { return }
                // Backgrounding no longer stops the stream; MobileBackgroundPolicy
                // decides whether this transition touches playback at all.
                playback.handleScenePhase(active: phase == .active)
            }
        }
        .id(homeRevision)
        .mobileTabHome(.sports) {
            guard !fillsScreen else { return }
            league = nil
            soccerCompetition = nil
            onlyFollowed = false
            selectedDayOffset = 0
            homeRevision &+= 1
        }
    }

    private func masthead(_ slate: Slate) -> some View {
        let liveCount = slate.live.count + slate.mine.filter(\.isLive).count
        let hasLive = liveCount > 0
        return HStack(alignment: .center) {
            HStack(spacing: 10) {
                Image("LineupBrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("LINEUP").font(.inter(20, .black)).tracking(-0.5)
                            .foregroundStyle(LineupStyle.text.opacity(0.95))
                        if christmasEnabled {
                            LineupChristmasSparkle(size: 13)
                        }
                    }
                    Text(Date().formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased())
                        .font(.inter(10, .bold)).tracking(0.8).lineLimit(1)
                        .foregroundStyle(LineupStyle.secondary.opacity(0.76))
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                MobileTVRemoteButton()
                HStack(spacing: 6) {
                    if hasLive {
                        MobileLiveDot()
                    } else {
                        Circle().fill(LineupStyle.secondary.opacity(0.68)).frame(width: 5, height: 5)
                    }
                    Text(hasLive ? "\(liveCount) LIVE" : "\(slate.all.count) \(league?.isRacing == true ? "EVENTS" : "MATCHUPS")")
                        .font(.inter(10.5, .heavy)).tracking(0.8)
                }
                .foregroundStyle(hasLive ? LineupStyle.liveStatus : LineupStyle.secondary.opacity(0.82))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(hasLive ? LineupStyle.liveStatus.opacity(0.14) : Color.white.opacity(0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(hasLive ? LineupStyle.liveStatus.opacity(0.32) : Color.white.opacity(0.09), lineWidth: 0.8))
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
        .frame(height: Self.mastheadHeight, alignment: .bottom)
    }

    /// Horizontal one-tap Sport & League filter rail, keeping the exact 48pt
    /// strip height so the inline preview player never shifts.
    private var leagueBar: some View {
        let cached = railMemo.resolve(
            gamesRevision: library.gamesRevision,
            followedCount: library.followedTeams.count,
            hiddenLeaguesRaw: hiddenLeaguesRaw,
            onlyFollowed: onlyFollowed,
            computeEntries: { leagueEntries() },
            computeDayDots: {
                let hidden = hiddenLeagues
                return Set(Self.dayOffsets.filter { library.hasKnownGames(forDay: date(for: $0), hiddenLeagues: hidden) })
            }
        )
        let entries = cached.entries
        let activeLeagues = cached.activeLeagues

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                sportRailPill(
                    title: "All",
                    symbol: "sportscourt.fill",
                    league: nil,
                    liveCount: entries.first?.live ?? 0,
                    selected: league == nil
                ) {
                    league = nil
                    soccerCompetition = nil
                }

                if !library.followedTeams.isEmpty {
                    let gold = Color(red: 1.0, green: 0.80, blue: 0.25)
                    Button {
                        onlyFollowed.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: onlyFollowed ? "star.fill" : "star")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(gold)
                            Text("My Teams")
                                .font(.inter(12.5, onlyFollowed ? .bold : .semibold))
                                .foregroundStyle(onlyFollowed ? Color.white : Color.white.opacity(0.88))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(
                            onlyFollowed
                                ? AnyShapeStyle(gold.opacity(0.18))
                                : AnyShapeStyle(Color.white.opacity(0.075)),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                onlyFollowed ? gold.opacity(0.65) : Color.white.opacity(0.11),
                                lineWidth: onlyFollowed ? 1 : 0.8
                            )
                        )
                    }
                    .buttonStyle(MobileCardButtonStyle())
                    .accessibilityLabel("My teams")
                    .accessibilityAddTraits(onlyFollowed ? .isSelected : [])
                }

                ForEach(activeLeagues, id: \.league) { entry in
                    if let itemLeague = entry.league {
                        sportRailPill(
                            title: itemLeague.shortName,
                            symbol: nil,
                            league: itemLeague,
                            liveCount: entry.live,
                            selected: league == itemLeague
                        ) {
                            if league == itemLeague {
                                league = nil
                                soccerCompetition = nil
                            } else {
                                league = itemLeague
                                if itemLeague != .soccer { soccerCompetition = nil }
                            }
                        }
                    }
                }

                if league == .soccer {
                    SoccerCompetitionFilter(selected: $soccerCompetition)
                }

                Button {
                    choosingSports = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.075), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8))
                }
                .buttonStyle(MobileCardButtonStyle())
                .accessibilityLabel("Choose Sports")
            }
            .padding(.horizontal, Self.inset)
        }
        .frame(height: Self.leagueStripHeight)
        .sensoryFeedback(.selection, trigger: league)
        .sensoryFeedback(.selection, trigger: onlyFollowed)
    }

    /// Horizontal multi-day schedule strip (-4 ... +6 days) reusing `SportsLibrary`'s
    /// on-demand day cache so switching between Yesterday, Today, Tomorrow, and future
    /// dates stays instant without hammering ESPN.
    private var dayBar: some View {
        let dayDots = railMemo.resolve(
            gamesRevision: library.gamesRevision,
            followedCount: library.followedTeams.count,
            hiddenLeaguesRaw: hiddenLeaguesRaw,
            onlyFollowed: onlyFollowed,
            computeEntries: { leagueEntries() },
            computeDayDots: {
                let hidden = hiddenLeagues
                return Set(Self.dayOffsets.filter { library.hasKnownGames(forDay: date(for: $0), hiddenLeagues: hidden) })
            }
        ).dayDots
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(Self.dayOffsets, id: \.self) { offset in
                        let day = date(for: offset)
                        let selected = selectedDayOffset == offset
                        let hasDot = dayDots.contains(offset)
                        Button {
                            selectedDayOffset = offset
                            library.loadGamesIfNeeded(forDay: day)
                        } label: {
                            HStack(spacing: 5) {
                                Text(dayLabel(for: offset, date: day))
                                    .font(.inter(12, selected ? .bold : .semibold))
                                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.84))
                                    .lineLimit(1)
                                if hasDot && !selected {
                                    Circle()
                                        .fill(LineupStyle.highlight)
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(
                                selected ? LineupStyle.highlight.opacity(0.18) : Color.white.opacity(0.075),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    selected ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.11),
                                    lineWidth: selected ? 1 : 0.8
                                )
                            )
                        }
                        .buttonStyle(MobileCardButtonStyle())
                        .id(offset)
                    }
                }
                .padding(.horizontal, Self.inset)
            }
            .onAppear {
                proxy.scrollTo(selectedDayOffset, anchor: .center)
            }
            .onChange(of: selectedDayOffset) { _, newOffset in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(newOffset, anchor: .center)
                }
            }
        }
        .frame(height: Self.dayStripHeight)
        .sensoryFeedback(.selection, trigger: selectedDayOffset)
    }

    private func sportRailPill(
        title: String,
        symbol: String?,
        league itemLeague: SportsLeague?,
        liveCount: Int,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let itemLeague {
                    MobileLeagueLogo(league: itemLeague, size: 17)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight)
                }
                Text(title)
                    .font(.inter(12.5, selected ? .bold : .semibold))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.88))
                    .lineLimit(1)
                if liveCount > 0 {
                    Circle()
                        .fill(LineupStyle.liveDot)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
                selected ? LineupStyle.highlight.opacity(0.18) : Color.white.opacity(0.075),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    selected ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.11),
                    lineWidth: selected ? 1 : 0.8
                )
            )
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func setLeagueMenu(_ open: Bool) {
        guard leagueMenuOpen != open else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86)) {
            leagueMenuOpen = open
        }
    }

    /// Every league with what it has on, counted once for the open list.
    private func leagueEntries() -> [MobileLeagueMenu.Entry] {
        let hidden = hiddenLeagues
        let all = library.games(for: nil).filter {
            !hidden.contains($0.league) && (!onlyFollowed || library.isFollowing($0))
        }
        var games: [SportsLeague: Int] = [:]
        var live: [SportsLeague: Int] = [:]
        for game in all {
            games[game.league, default: 0] += 1
            if game.isLive { live[game.league, default: 0] += 1 }
        }
        return [MobileLeagueMenu.Entry(league: nil, games: all.count, live: live.values.reduce(0, +))]
            + SportsLeague.allCases.filter { !hidden.contains($0) }.map {
                MobileLeagueMenu.Entry(league: $0, games: games[$0] ?? 0, live: live[$0] ?? 0)
            }
    }

    /// Only appears once there is somebody to follow. An empty filter is a
    /// control that can only disappoint.
    private var followedChip: some View {
        Button {
            onlyFollowed.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: onlyFollowed ? "star.fill" : "star")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                if league != .soccer { Text("My Teams") }
            }
            .lineupChip(onlyFollowed)
            .frame(height: 36)
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityLabel("My teams")
        .accessibilityAddTraits(onlyFollowed ? .isSelected : [])
    }

    /// A compact section heading followed by independent list rows. Keeping
    /// each event row separate lets its team colors identify it at a glance.
    private func slateSection(_ title: String, systemImage: String, detail: String,
                              games: [SportsGame], showsDay: Bool = false) -> some View {
        Section {
            ForEach(games) { game in
                matchup(game, showsDay: showsDay)
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, game.id == games.last?.id ? LineupPanelStyle.gap : 9)
            }
        } header: {
            HStack(spacing: 8) {
                Capsule()
                    .fill(title == "On Air" ? LineupStyle.liveStatus : LineupStyle.highlight.opacity(0.78))
                    .frame(width: 3.5, height: 14)
                Text(title.uppercased())
                    .font(.inter(13, .heavy)).tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.88))
                Spacer(minLength: 6)
                Text(detail.uppercased())
                    .font(.inter(10.5, .heavy)).tracking(0.5)
                    .foregroundStyle(title == "On Air" ? LineupStyle.liveStatus
                                                        : Color.white.opacity(0.56))
                    .padding(.horizontal, 8.5).padding(.vertical, 3.5)
                    .background(
                        (title == "On Air" ? LineupStyle.liveStatus : Color.white).opacity(0.10),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, Self.inset)
            .padding(.bottom, 10)
        }
    }

    private struct ScheduleFilter: Hashable {
        let onlyFollowed: Bool
        let league: SportsLeague?
        let competition: String?
    }

    /// The list stays mounted underneath the player while it expands. Only the
    /// player's frame changes, so the controller, decoder, PiP layer and network
    /// connection all remain the same objects throughout the transition.
    private func slateList(_ slate: Slate) -> some View {
        let selectedDayUpcoming = slate.days.first { Calendar.current.isDate($0.day, inSameDayAs: selectedDate) }?.games ?? []
        let featuredGames = previewStream == nil
            ? MobileFeaturedGamePicker.followedGames(
                from: slate.live,
                upcoming: selectedDayUpcoming,
                isFollowing: { library.isFollowing($0) }
            )
            : []
        let singleFeaturedID = featuredGames.count == 1 ? featuredGames[0].id : nil
        let remainingLive = singleFeaturedID.map { id in slate.live.filter { $0.id != id } } ?? slate.live
        let remainingDays: [(day: Date, games: [SportsGame])] = slate.days.compactMap { day, dayGames in
            let filtered = singleFeaturedID.map { id in dayGames.filter { $0.id != id } } ?? dayGames
            return filtered.isEmpty ? nil : (day, filtered)
        }
        return ScrollView {
            // A refresh of the channels is said in the pop-up at the top of the
            // screen, not in a line of its own above the games.
            LazyVStack(spacing: 0) {
                if let error = library.scheduleErrorMessage {
                    Label(error, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                        .font(.inter(.caption)).foregroundStyle(LineupStyle.lightPurple.opacity(0.65))
                        .padding(16)
                }
                if !featuredGames.isEmpty {
                    MobileFeaturedGameCarousel(games: featuredGames, isActive: isActive && previewStream == nil) { game in
                        featuredHero(game)
                    }
                    .padding(.horizontal, Self.inset)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                if !slate.mine.isEmpty {
                    let onNow = slate.mine.filter(\.isLive).count
                    slateSection("My Teams", systemImage: "star",
                               detail: onNow > 0 ? "\(onNow) live" : "\(slate.mine.count) today",
                               games: slate.mine, showsDay: true)
                }
                if !remainingLive.isEmpty {
                    slateSection("On Air", systemImage: "dot.radiowaves.left.and.right",
                               detail: "\(slate.live.count) live", games: remainingLive)
                }
                ForEach(remainingDays, id: \.day) { day, dayGames in
                    let today = Calendar.current.isDateInToday(day)
                    slateSection(today ? "Up Next" : day.formatted(.dateTime.weekday(.wide)),
                               systemImage: today ? "clock" : "calendar",
                               detail: day.formatted(.dateTime.month(.abbreviated).day()),
                               games: dayGames)
                }
                if selectedDayOffset != 0 && library.isLoadingDay(selectedDate) && slate.all.isEmpty && slate.final.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Loading \(dayLabel(for: selectedDayOffset, date: selectedDate))…")
                            .font(.inter(14, .semibold))
                            .foregroundStyle(LineupStyle.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 56)
                } else if slate.all.isEmpty && slate.final.isEmpty && onlyFollowed && !library.isScheduleLoading {
                    LineupUnavailableView("Nothing for your teams",
                        systemImage: "star",
                        description: Text("None of the teams you follow are playing in this range. Tap My Teams again to see everything."))
                        .padding(.top, 40)
                } else if slate.all.isEmpty && slate.final.isEmpty && !library.isScheduleLoading {
                    LineupUnavailableView(
                        library.scheduleAvailable(for: league) ? "No games scheduled" : "Schedule unavailable",
                        systemImage: "sportscourt",
                        description: Text(selectedDayOffset == 0
                            ? "Pull down to refresh, or find your channels in Guide."
                            : "Try another day in the bar above, or switch back to Today."))
                        .padding(.top, 40)
                }
                if !slate.final.isEmpty {
                    finalsSection(slate.final, isStandalone: slate.all.isEmpty)
                }
                if MobileGameReplayPolicy.isVisible(myTeams: onlyFollowed, league: league) {
                    MobileGameReplaysSection(library: library, store: gameReplays, enabled: isActive) { selection in
                        closePreview()
                        selectedGameReplay = selection
                    }
                    .padding(.horizontal, Self.inset)
                    .padding(.top, LineupPanelStyle.gap)
                }
            }
            .padding(.bottom, 16)
        }
        .refreshable { library.refreshSchedule(showsLoading: true) }
        // A different schedule starts at its top with fresh row measurements.
        // Live score updates retain the scroll position within that schedule.
        .id(ScheduleFilter(onlyFollowed: onlyFollowed, league: league, competition: soccerCompetition))
        .transition(.identity)
    }

    private func featuredHero(_ game: SportsGame) -> some View {
        let followed = followedSides(of: game)
        return MobileFeaturedGameHero(game: game, awayFollowed: followed.away, homeFollowed: followed.home)
            .lineupHoldMenu(game.matchupLine, symbol: "sportscourt", tint: LineupStyle.leagueColor(game.league), press: .well,
                            items: { gameMenuItems(game) },
                            onPresent: { menu in loadCatchUpOption(for: game, menu: menu) }) {
                if game.isUpcoming {
                    upcomingGame = game
                } else {
                    open(game)
                }
            }
            .accessibilityHint(game.isUpcoming ? "Open pregame details" : "Watch featured game or choose a channel")
    }

    private func finalsSection(_ games: [SportsGame], isStandalone: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                    finalsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupPanelStyle.quiet.opacity(0.84))
                    Text("FINAL")
                        .font(.inter(12.5, .heavy)).tracking(0.8)
                        .foregroundStyle(LineupStyle.text.opacity(0.84))
                    Text("\(games.count) \(games.count == 1 ? "GAME" : "GAMES")")
                        .font(.inter(10.5, .bold)).tracking(0.4)
                        .foregroundStyle(LineupStyle.secondary.opacity(0.84))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(LineupStyle.secondary.opacity(0.75))
                        .rotationEffect(.degrees(finalsExpanded ? 180 : 0))
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(MobileCardButtonStyle())
            .padding(.horizontal, Self.inset)
            .padding(.top, isStandalone ? 6 : 4)
            .padding(.bottom, finalsExpanded ? 10 : LineupPanelStyle.gap)
            .accessibilityLabel("Final games, \(games.count)")
            .accessibilityValue(finalsExpanded ? "Expanded" : "Collapsed")

            if finalsExpanded {
                LazyVStack(spacing: 0) {
                    ForEach(games) { game in
                        matchup(game, isFinal: true)
                            .padding(.horizontal, Self.inset)
                            .padding(.bottom, game.id == games.last?.id ? LineupPanelStyle.gap : 9)
                    }
                }
            }
        }
    }

    private func followedSides(of game: SportsGame) -> (away: Bool, home: Bool) {
        guard !game.isEvent else { return (false, false) }
        var away = false
        var home = false
        for side in library.followableSides(of: game) where library.isFollowing(side.key) {
            if side.name == game.awayTeam { away = true }
            if side.name == game.homeTeam { home = true }
        }
        return (away, home)
    }

    private func matchup(_ game: SportsGame, showsDay: Bool = false, isFinal: Bool = false) -> some View {
        let followed = followedSides(of: game)
        let hidesScores = SportsSpoilerSettings.hidesScore(for: game, hideAll: noSpoilers, teamRaw: noSpoilerTeamsRaw)
        return MobileMatchupRow(game: game, showsDay: showsDay,
                                isWatching: !isFinal && previewStream != nil && previewGame?.id == game.id,
                                awayFollowed: followed.away,
                                homeFollowed: followed.home,
                                isFinal: isFinal,
                                hidesScores: hidesScores)
            // A card whose game has not changed is not drawn again. Every
            // card on screen used to be laid out afresh -- badges, halos and
            // all -- whenever anything on the tab changed: the sports list
            // opening, a channel's name appearing over the picture, a score
            // elsewhere moving.
            .equatable()
            .accessibilityElement(children: .combine)
            .lineupHoldMenu(game.matchupLine, symbol: "sportscourt", tint: LineupStyle.leagueColor(game.league), press: .well,
                            items: { gameMenuItems(game) },
                            onPresent: { menu in loadCatchUpOption(for: game, menu: menu) }) {
                if isFinal {
                    if let side = library.followableSides(of: game).first,
                       let target = MobileTeamPageTarget(side: side, competition: game.competition?.id) {
                        teamPage = target
                    }
                    return
                }
                guard !game.isUpcoming else {
                    upcomingGame = game
                    return
                }
                open(game)
            }
            .accessibilityHint(isFinal ? "Open team details"
                               : (game.isUpcoming ? "Show the game, where to watch it and a reminder" : "Watch game or choose a channel"))
    }

    /// Touch and hold on any game: watch it or be reminded, another channel,
    /// or follow either side -- following happens here rather than on a
    /// settings screen, because this is where the team is already in front
    /// of the viewer.
    private func gameMenuItems(_ game: SportsGame) -> [MobileMenuItem] {
        var items: [MobileMenuItem] = []
        if game.league.isRacing {
            items.append(MobileMenuItem("Race Details", symbol: "flag.checkered") { racingDetails = game })
        }
        if game.isLive {
            let watching = previewGame?.id == game.id && previewStream != nil
            items.append(MobileMenuItem(watching ? "Watching" : "Watch", symbol: "play.circle",
                                        isEnabled: !watching) { open(game) })
            items.append(MobileMenuItem("Channels", symbol: "tv") { showingEventChannels = game })
            // Beside the game already playing, rather than instead of it.
            if previewStream != nil && !watching {
                items.append(MobileMenuItem("Watch Side by Side", symbol: "rectangle.split.2x1") {
                    watchSideBySide(game)
                })
            }
        } else if game.isUpcoming {
            let on = reminders.reminds(game)
            items.append(MobileMenuItem(on ? "Remove Reminder" : "Remind Me", symbol: on ? "bell.slash" : "bell") {
                reminders.toggleGame(game)
            })
        }
        if game.isLive || game.isUpcoming {
            items.append(MobileMenuItem("Choose Another Channel", symbol: "list.bullet.rectangle") {
                choosingChannel = game
            })
        }
        // Each side's page: its schedule, standing, roster, injuries, news.
        for side in library.followableSides(of: game) {
            if let target = MobileTeamPageTarget(side: side, competition: game.competition?.id) {
                items.append(MobileMenuItem(side.name, symbol: "person.2", id: "team-\(side.id)") { teamPage = target })
            }
        }
        for side in library.followableSides(of: game) {
            let following = library.isFollowing(side.key)
            items.append(MobileMenuItem(following ? "Remove \(side.name) from My Teams" : "Add \(side.name) to My Teams",
                                        symbol: following ? "star.slash" : "star", id: "follow-\(side.id)") {
                library.toggleFollow(side)
            })
        }
        return items
    }

    private func loadCatchUpOption(for game: SportsGame, menu: MobileHoldMenu) {
        catchUpLookup?.cancel()
        guard game.isLive, let profile = library.activeProfile,
              let requestID = menu.request?.id else { return }
        catchUpLookup = Task { @MainActor [weak menu] in
            guard let menu, menu.request?.id == requestID else { return }
            let matched = await library.eventChannels(for: game)
            guard !Task.isCancelled, isActive, library.activeProfile?.id == profile.id,
                  menu.request?.id == requestID else { return }
            let current = library.gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
            let channels = MobileSportsCatchUpPolicy.channels(matched, live: current.isLive, playlist: false)
                .filter { library.playbackSource(for: $0).library.activeProfile?.isPlaylist != true }
            guard !channels.isEmpty else { return }
            var items = gameMenuItems(current)
            let catchUp = MobileMenuItem("Catch Up", symbol: "clock.arrow.circlepath", id: "catch-up") { [weak menu] in
                guard let menu, library.activeProfile?.id == profile.id else { return }
                if channels.count == 1, let stream = channels.first {
                    chooseCatchUpChannel(stream, for: current, profileID: profile.id)
                } else {
                    menu.present("Catch Up Channels", symbol: "clock.arrow.circlepath", message: current.matchupLine,
                        items: channels.map { stream in
                            MobileMenuItem(stream.name, symbol: "tv", id: String(stream.id)) {
                                chooseCatchUpChannel(stream, for: current, profileID: profile.id)
                            }
                        })
                }
            }
            let position = items.firstIndex { $0.title == "Channels" }.map { $0 + 1 } ?? 0
            items.insert(catchUp, at: position)
            menu.updateItems(items, requestID: requestID)
        }
    }

    private func chooseCatchUpChannel(_ selected: XtreamStream, for game: SportsGame, profileID: UUID) {
        guard library.activeProfile?.id == profileID,
              let stream = library.stream(withID: selected.id), stream.hasCatchUp,
              library.isEventChannel(stream, verifiedFor: game) else { return }
        catchUpChannel = MobileSportsCatchUpChannel(profileID: profileID, stream: stream)
    }

    private func sportsCatchUpSheet(_ channel: MobileSportsCatchUpChannel) -> some View {
        MobileCatchUpSheet(stream: channel.stream) { program in
            guard library.activeProfile?.id == channel.profileID else { catchUpChannel = nil; return }
            pendingCatchUp = channel.selection(for: program)
            catchUpChannel = nil
        }
        .environment(library).tint(LineupStyle.highlight).preferredColorScheme(.dark)
    }

    private func finishCatchUpSelection() {
        guard let selection = pendingCatchUp else { return }
        pendingCatchUp = nil
        guard library.activeProfile?.id == selection.profileID,
              let stream = library.stream(withID: selection.recording.stream.id), stream.hasCatchUp else { return }
        closePreview()
        // Present only after the program sheet dismisses. The recording player
        // retains the selected program for retries and never silently goes live.
        selectedGameReplay = selection
    }

    /// One game, one decision. `PreferredChannel` is resolved entirely from
    /// saved preferences plus what the provider currently carries — see
    /// `TeamChannelPreferences.resolve`.
    private func open(_ game: SportsGame) {
        if pickingMultiviewSecond {
            pickingMultiviewSecond = false
            watchSideBySide(game)
            return
        }
        switch library.preferredChannel(for: game) {
        case .syncing:
            showsChannelSyncMessage = true
        case let .play(streamID, _):
            if let stream = library.stream(withID: streamID) {
                showPreview(stream, for: game)
            }
            else { choosingChannel = game }
        case let .chooseFeed(home, away):
            feedChoice = FeedChoice(game: game, home: home, away: away)
        case .pick:
            choosingChannel = game
        }
    }

    /// Offered only while the preview knows which game it belongs to.
    private var chooseAnotherChannelAction: (() -> Void)? {
        guard let game = previewGame else { return nil }
        return { choosingChannel = game }
    }

    /// Drives a dialog from an optional: SwiftUI clears the optional on dismiss,
    /// which a `.constant` binding cannot do — that strands the dialog.
    private func presenting<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil },
                set: { if !$0 { value.wrappedValue = nil } })
    }

    private func showPreview(_ stream: XtreamStream, for game: SportsGame?) {
        pickingMultiviewSecond = false
        playback.shutdown()
        playback = MobilePlaybackController()
        if let current = previewStream, current.id != stream.id { previousChannel = current }
        previewStream = stream
        previewGame = game
        setExpanded(true)
        // Failover only exists where there is a game to verify against. Without
        // it the controller retries this channel's own URLs and stops, which is
        // the right behaviour for plain channel playback.
        if let game { playback.failover = failoverContext(for: game) }
        playback.remoteHandoffTitle = game?.matchupLine ?? stream.name
        playback.remoteHandoffSubtitle = game != nil ? stream.name : nil
        playback.start(urls: library.playbackURLs(for: stream), channelID: stream.id)
        playback.loadCatchUpSource(for: stream, from: library)
    }

    private func failoverContext(for game: SportsGame) -> MobilePlaybackController.FailoverContext {
        // Bound once, so the stored closures hold the library directly
        // rather than a copy of this view.
        let library = self.library
        let automaticID = library.verifiedStream(for: game)?.id
        var context = MobilePlaybackController.FailoverContext(
            plan: { library.failoverPlan(for: game) },
            urls: { id in library.stream(withID: id).map { library.playbackURLs(for: $0) } ?? [] },
            didSwitch: { channel in
                // Keep the on-screen channel in step with what is playing,
                // so metadata and Choose Another Channel stay truthful.
                if let switched = library.stream(withID: channel.streamID) { previewStream = switched }
            },
            didPlay: { id in
                // Normal automatic playback must not become a manual pin that
                // overrides a later quality-ranked match. Keep chosen/recovery feeds.
                guard id != automaticID else { return }
                if let working = library.stream(withID: id) {
                    library.saveGameSelection(working, for: game)
                }
            })
        context.didFail = { id in library.noteChannelFailed(id) }
        context.didShowPicture = { id in library.noteChannelPlayed(id) }
        return context
    }

    /// The channel Last Channel goes back to: the one played before this,
    /// else the last one watched anywhere.
    private var lastChannel: XtreamStream? {
        guard let current = previewStream else { return nil }
        if let previousChannel, previousChannel.id != current.id { return previousChannel }
        return library.recentStreams.first { $0.id != current.id }
    }

    /// Steps through the viewer's favourites from the channel playing, round
    /// from the end to the start. Nil with nothing else to step to.
    private func channelStepper(around stream: XtreamStream) -> ((Int) -> Void)? {
        let lineup = library.guideStreams(categoryID: nil, favoritesOnly: true, query: "")
        guard lineup.count > 1 || (lineup.count == 1 && lineup[0].id != stream.id) else { return nil }
        return { step in
            let index = lineup.firstIndex { $0.id == stream.id }
            let next = index.map { ($0 + step + lineup.count) % lineup.count } ?? (step > 0 ? 0 : lineup.count - 1)
            tune(lineup[next])
        }
    }

    /// Changes channel on the same player, so full screen stays full screen,
    /// and names the new channel over the picture for a moment. A game comes
    /// with its own failover; a plain channel has none.
    private func tune(_ stream: XtreamStream, for game: SportsGame? = nil) {
        guard let current = previewStream, current.id != stream.id || game != nil else { return }
        if current.id != stream.id { previousChannel = current }
        previewStream = stream
        previewGame = game
        playback.failover = game.map { failoverContext(for: $0) }
        playback.start(urls: library.playbackURLs(for: stream), channelID: stream.id)
        playback.loadCatchUpSource(for: stream, from: library)
        let info = MobileChannelBannerInfo(
            stream: stream,
            program: library.guidePrograms(for: stream).normalizedEPG().first { $0.isLive })
        channelBanner = info
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if channelBanner == info { channelBanner = nil }
        }
    }

    /// One of the viewer's teams' games, from an alert: on its channel in
    /// place when it has one, else opened as a tap on the game would.
    private func watchGame(_ game: SportsGame) {
        GameAlertCenter.shared.dismiss()
        if case let .play(streamID, _) = library.preferredChannel(for: game),
           let stream = library.stream(withID: streamID), previewStream != nil {
            tune(stream, for: game)
        } else {
            open(game)
        }
    }

    private func closePreview() {
        pickingMultiviewSecond = false
        setExpanded(false)
        playback.shutdown()
        previewStream = nil
        previewGame = nil
        showsStats = false
        gameStats.stop()
    }

    /// The game playing now and this one, side by side. This one's channel
    /// is the one it would play on its own; without one, it is chosen.
    private func watchSideBySide(_ game: SportsGame) {
        guard let current = previewStream else { return }
        let first = MobileMultiviewSession.Tile(stream: current, game: previewGame)
        switch library.preferredChannel(for: game) {
        case .syncing:
            showsChannelSyncMessage = true
        case let .play(streamID, _):
            if let stream = library.stream(withID: streamID) {
                launchMultiview([first, MobileMultiviewSession.Tile(stream: stream, game: game)])
            } else {
                multiviewFirst = first
                multiviewPicking = game
            }
        case .chooseFeed, .pick:
            multiviewFirst = first
            multiviewPicking = game
        }
    }

    private func launchMultiview(_ tiles: [MobileMultiviewSession.Tile]) {
        // Its connection goes before multiview opens two of its own.
        closePreview()
        multiview = MobileMultiviewSession(tiles: tiles)
    }

    private func toggleStats() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { showsStats.toggle() }
    }

    /// The stats beside a full-screen picture: room for a box score, and
    /// the picture still the larger part.
    private static func statsWidth(_ viewport: GeometryProxy) -> CGFloat {
        min(380, max(300, (viewport.size.width + viewport.safeAreaInsets.leading + viewport.safeAreaInsets.trailing) * 0.38))
    }

    /// Full screen is a layout state of the existing preview, not a new player.
    /// Starting a second controller here was the source of the reconnect, the
    /// doubled background audio, and the disappearing PiP button.
    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.34)
        withAnimation(animation) {
            expanded = value
            onFullscreenChange(isActive && previewStream != nil && (value || sideways))
        }
    }

    /// A channel came back from the picker. Play it now, and ask whether it
    /// should stick to either team.
    private func finishChannelSelection() {
        // Scope prompts wait until the outgoing channel sheet is gone.
        if let source = pendingProviderChannel, let game = pendingGame {
            pendingProviderChannel = nil
            pendingGame = nil
            pendingStream = nil
            providerSelectionTask?.cancel()
            connectingProvider = source.profile.name
            providerSelectionTask = Task { @MainActor in
                let prepared = await rootLibrary.prepareEventChannel(source, for: game)
                guard !Task.isCancelled, isActive else { return }
                let combined = await rootLibrary.combinedGuide()
                guard !Task.isCancelled, isActive else { return }
                combinedLibrary = combined
                connectingProvider = nil
                guard let prepared, let stream = combined.displayStream(for: prepared) else {
                    providerSelectionError = "This feed from \(source.profile.name) could not be verified. Open Channels to refresh the results."
                    return
                }
                let current = library.gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
                guard current.isLive || current.isUpcoming,
                      combined.isEventChannel(stream, verifiedFor: current) else {
                    providerSelectionError = "This feed is no longer verified for this event. Refresh Channels and try again."
                    return
                }
                applySelection(stream, for: current)
            }
            return
        }
        if let stream = pendingStream, let game = pendingGame {
            pendingStream = nil
            pendingGame = nil
            applySelection(stream, for: game)
        }
    }

    private func applySelection(_ stream: XtreamStream, for game: SportsGame) {
        showPreview(stream, for: game)
        let sides = library.preferenceSides(for: game)
        guard !sides.isEmpty else { return }
        scopingSelection = PendingSelection(game: game, stream: stream)
    }

    struct FeedChoice: Identifiable {
        let game: SportsGame
        let home: TeamFeedOption
        let away: TeamFeedOption
        var id: String { game.id }
    }

    struct PendingSelection: Identifiable {
        let game: SportsGame
        let stream: XtreamStream
        var id: String { game.id + "." + String(stream.id) }
    }
}

/// The score bar pressed in: it gives a little, as the system's own cards do.
struct MobileCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

private struct MobileMatchupRow: View, Equatable {
    nonisolated static func == (lhs: MobileMatchupRow, rhs: MobileMatchupRow) -> Bool {
        lhs.game == rhs.game && lhs.showsDay == rhs.showsDay && lhs.isWatching == rhs.isWatching
            && lhs.awayFollowed == rhs.awayFollowed && lhs.homeFollowed == rhs.homeFollowed
            && lhs.isFinal == rhs.isFinal && lhs.hidesScores == rhs.hidesScores
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    let game: SportsGame
    /// Set where the row is not under a heading that names the day.
    var showsDay = false
    /// The game in the preview above.
    var isWatching = false
    var awayFollowed = false
    var homeFollowed = false
    var isFinal = false
    var hidesScores = false

    /// Both read from the game itself, so the card and the tests agree on what
    /// an event is and on where it is being held.
    private var isEvent: Bool { game.isEvent }
    private var whereItIs: String? { game.placeLine }
    private var showsScores: Bool { (game.isLive || isFinal) && !hidesScores }
    private var awayLeads: Bool {
        guard showsScores, let away = Int(game.awayScore), let home = Int(game.homeScore) else { return true }
        return away >= home
    }
    private var homeLeads: Bool {
        guard showsScores, let away = Int(game.awayScore), let home = Int(game.homeScore) else { return true }
        return home >= away
    }
    private var crunchBadge: MobileGameCrunchBadge? {
        (isFinal || hidesScores) ? nil : MobileGameCrunchBadge.badge(for: game)
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        VStack(spacing: 11) {
            // Top Broadcast Meta Strip
            HStack(spacing: 6) {
                SportsMark(league: game.league, competition: game.competition, size: 20)
                    // A little bigger, drawn into the room the old size took, so the
                    // card keeps its height.
                    .padding(.vertical, -2)
                Text((game.competition?.name ?? game.league.shortName).uppercased())
                    .font(.inter(10, .heavy)).tracking(0.75)
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)

                if let crunchBadge {
                    Text(crunchBadge.label)
                        .font(.inter(8.5, .black)).tracking(0.55)
                        .foregroundStyle(crunchBadge.tint)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(crunchBadge.tint.opacity(0.20), in: Capsule())
                        .overlay(Capsule().strokeBorder(crunchBadge.tint.opacity(0.48), lineWidth: 0.7))
                }

                if isWatching {
                    HStack(spacing: 3.5) {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 8, weight: .bold))
                        Text("WATCHING").font(.inter(8.5, .heavy)).tracking(0.45)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(LineupStyle.highlight.opacity(0.90), in: Capsule())
                    .accessibilityHidden(true)
                }

                Spacer(minLength: 4)

                if let network = game.leadNetwork {
                    Text(network.uppercased())
                        .font(.inter(9, .heavy)).tracking(0.45).lineLimit(1)
                        .foregroundStyle(Color.white.opacity(0.80))
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.32), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 0.6))
                }

                if game.isLive {
                    HStack(spacing: 4) {
                        MobileLiveDot()
                        Text(game.status.isEmpty ? "LIVE" : game.status)
                            .font(.inter(10, .heavy))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LineupStyle.liveStatus)
                    .padding(.horizontal, 7.5).padding(.vertical, 2.5)
                    .background(Color.black.opacity(0.38), in: Capsule())
                    .overlay(Capsule().strokeBorder(LineupStyle.liveStatus.opacity(0.34), lineWidth: 0.7))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Live. \(game.status)")
                } else if isFinal {
                    Text(game.status.isEmpty ? "FINAL" : game.status.uppercased())
                        .font(.inter(9.5, .heavy)).tracking(0.5)
                        .foregroundStyle(Color.white.opacity(0.58))
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                } else {
                    Text(showsDay ? game.startLabel : game.start.formatted(.dateTime.hour().minute()))
                        .font(.interDigits(10.5, .bold))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 7.5).padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.30), in: Capsule())
                }
            }

            // Head-to-Head Broadcast Arena (or Main Event Showcase)
            if isEvent {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [awayColor.opacity(0.32), .clear],
                                    center: .center,
                                    startRadius: 2,
                                    endRadius: 26
                                )
                            )
                            .frame(width: 52, height: 52)
                        MobileLeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 36)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(game.eventName ?? "")
                            .font(.inter(15.5, .bold))
                            .foregroundStyle(Color.white.opacity(isFinal ? 0.72 : 0.96))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        if let session = game.race?.title {
                            Text(session).font(.inter(11.5, .bold))
                                .foregroundStyle(LineupStyle.highlight.opacity(0.92))
                        }
                        if let whereItIs { place(whereItIs) }
                    }
                    Spacer(minLength: 4)
                    if !isFinal && !isWatching {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(game.isLive ? 0.92 : 0.62))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(game.isLive ? 0.16 : 0.08), in: Circle())
                            .accessibilityHidden(true)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 6) {
                    duelSide(
                        name: game.awayTeam,
                        logo: game.awayLogo,
                        rank: game.awayRank,
                        record: game.awayRecord,
                        tint: awayColor,
                        leads: awayLeads,
                        followed: awayFollowed
                    )

                    VStack(spacing: 3) {
                        if showsScores, let sets = game.tennis {
                            TennisSetColumns(score: sets, isAway: true, size: 15)
                            TennisSetColumns(score: sets, isAway: false, size: 15)
                        } else if showsScores {
                            HStack(spacing: 6) {
                                Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                    .font(.interDigits(26, awayLeads ? .black : .bold))
                                    .foregroundStyle(awayLeads ? Color.white : Color.white.opacity(0.42))
                                Text("–")
                                    .font(.inter(14, .bold))
                                    .foregroundStyle(Color.white.opacity(0.28))
                                Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                    .font(.interDigits(26, homeLeads ? .black : .bold))
                                    .foregroundStyle(homeLeads ? Color.white : Color.white.opacity(0.42))
                            }
                            .minimumScaleFactor(0.75)
                            .lineLimit(1)
                        } else {
                            Text(game.sidesWord == "vs" ? "VS" : "@")
                                .font(.inter(11.5, .black)).tracking(0.9)
                                .foregroundStyle(Color.white.opacity(0.74))
                                .frame(width: 30, height: 30)
                                .background(Color.black.opacity(0.28), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                        }

                        if let detail = game.soccer?.detail ?? whereItIs {
                            Text(detail)
                                .font(.inter(9.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.52))
                                .lineLimit(1)
                                .frame(maxWidth: 96)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    duelSide(
                        name: game.homeTeam,
                        logo: game.homeLogo,
                        rank: game.homeRank,
                        record: game.homeRecord,
                        tint: homeColor,
                        leads: homeLeads,
                        followed: homeFollowed
                    )
                }
            }
        }
        .foregroundStyle(LineupStyle.text.opacity(0.92))
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 13)
        .background {
            ZStack {
                SportsCardWash(away: awayColor, home: homeColor, strength: isFinal ? 0.55 : 1, unified: isEvent)
                // Ghosted watermark crests reusing cached sizes scaled up so
                // scrolling stays smooth with zero extra image decodes.
                Color.clear
                    .overlay {
                        if isEvent {
                            HStack {
                                Spacer()
                                MobileLeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 46)
                                    .scaleEffect(2.45)
                                    .opacity(isFinal ? 0.08 : 0.14)
                                    .offset(x: 18, y: 6)
                            }
                        } else {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 46, tight: true)
                                    .scaleEffect(1.82)
                                    .opacity(isFinal ? 0.045 : 0.08)
                                    .offset(x: -14, y: 6)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 46, tight: true)
                                    .scaleEffect(1.82)
                                    .opacity(isFinal ? 0.045 : 0.08)
                                    .offset(x: 14, y: 6)
                            }
                        }
                    }
                    .allowsHitTesting(false)
            }
            .drawingGroup(opaque: true)
            .clipShape(shape)
        }
        .overlay(
            shape.strokeBorder(
                isWatching
                    ? AnyShapeStyle(LineupStyle.highlight.opacity(0.82))
                    : AnyShapeStyle(LinearGradient(
                        colors: [Color.white.opacity(isFinal ? 0.08 : 0.16), Color.white.opacity(0.04)],
                        startPoint: .top, endPoint: .bottom
                    )),
                lineWidth: isWatching ? 1.5 : 0.9
            )
        )
        .contentShape(shape)
    }

    private func place(_ text: String) -> some View {
        Text(text)
            .font(.inter(.caption2))
            .foregroundStyle(LineupStyle.secondary.opacity(0.68))
            .lineLimit(1).truncationMode(.tail)
    }

    private func duelSide(
        name: String,
        logo: String,
        rank: Int?,
        record: String?,
        tint: Color,
        leads: Bool,
        followed: Bool
    ) -> some View {
        let nameStyle = showsScores
            ? (leads ? Color.white : Color.white.opacity(0.50))
            : Color.white.opacity(0.94)

        return VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(isFinal ? 0.18 : 0.34), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 26
                        )
                    )
                    // The card's own size: only the crest inside grows.
                    .frame(width: 50, height: 50)
                TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 46, tight: true)
            }

            HStack(spacing: 3) {
                mobileRankedName(name, rank: rank, size: 12.5)
                    .font(.inter(12.5, showsScores && leads ? .heavy : .semibold))
                    .foregroundStyle(nameStyle)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.82)
                if followed {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                        .accessibilityHidden(true)
                }
            }

            if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                Text(record)
                    .font(.interDigits(10, .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
                    .accessibilityLabel(game.league.isTennis ? record : "Record: \(record)")
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// On air, as a small flat red dot that breathes in and out. It had a halo
/// and a glow; nothing in the app glows now but the pale rim that keeps a
/// dark team badge readable.
struct MobileLiveDot: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(LineupStyle.liveDot.opacity(0.32))
                .frame(width: 9, height: 9)
            Circle()
                .fill(LineupStyle.liveDot)
                .frame(width: 5.5, height: 5.5)
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

struct MobileLeagueLogo: View {
    let league: SportsLeague
    let size: CGFloat
    var body: some View {
        SportsMark(league: league, size: size)
            .accessibilityLabel(league.shortName)
    }
}

/// Memoizes the league filter counts and 11-day schedule dot indicators so
/// scrolling or tapping inside Sports never rescans all leagues and all 11
/// days on every SwiftUI body evaluation.
@MainActor
private final class MobileSportsRailMemo {
    struct Key: Equatable {
        let gamesRevision: Int
        let followedCount: Int
        let hiddenLeaguesRaw: String
        let onlyFollowed: Bool
    }
    struct Value {
        let entries: [MobileLeagueMenu.Entry]
        let activeLeagues: [MobileLeagueMenu.Entry]
        let dayDots: Set<Int>
    }
    private var key: Key?
    private var value: Value?

    func resolve(
        gamesRevision: Int,
        followedCount: Int,
        hiddenLeaguesRaw: String,
        onlyFollowed: Bool,
        computeEntries: () -> [MobileLeagueMenu.Entry],
        computeDayDots: () -> Set<Int>
    ) -> Value {
        let nextKey = Key(
            gamesRevision: gamesRevision,
            followedCount: followedCount,
            hiddenLeaguesRaw: hiddenLeaguesRaw,
            onlyFollowed: onlyFollowed
        )
        if key == nextKey, let value { return value }
        let entries = computeEntries()
        let activeLeagues = entries
            .compactMap { $0.league != nil ? $0 : nil }
            .sorted { lhs, rhs in
                if (lhs.live > 0) != (rhs.live > 0) { return lhs.live > 0 }
                if (lhs.games > 0) != (rhs.games > 0) { return lhs.games > 0 }
                return false
            }
        let nextValue = Value(entries: entries, activeLeagues: activeLeagues, dayDots: computeDayDots())
        key = nextKey
        value = nextValue
        return nextValue
    }
}

