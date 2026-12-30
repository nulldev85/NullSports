#if os(tvOS)
import SwiftUI
import Observation

/// The remodeled Sports tab on Apple TV:
/// - Full-bleed dynamic two-tone matchup backdrop flowing behind `TVTabStrip`
/// - Horizontal Day Selector Bar (past 4 days through next 6 days, loaded & cached on demand)
/// - Pinned Focused Matchup Hero Stage (honoring No Spoilers)
/// - One-row-at-a-time vertical shelf browser (matching Library's smooth paging)
/// - Per-card league logo + name headers on mixed-league rows (Live Now / My Teams)
/// - Customizable shelf order via Settings › Sports › Sports Shelf Order
/// - Vibrant team-color split gradient game cards with matched channel strips
///
/// Reads the day's games and builds its shelves here, so they are built again
/// only when the games, the day or a setting changes. Moving the remote
/// redraws `TVSportsBoardScreen` alone.
struct TVSportsBoard: View {
    @Environment(SportsLibrary.self) private var library
    let events: [SportsGame]
    @Binding var selectedLeague: SportsLeague?
    @Binding var soccerCompetition: String?
    @Binding var onlyFollowed: Bool
    var isActive: Bool = true
    let multiviewPrimaryID: Int?
    let multiviewTitle: String?
    let isScheduleLoading: Bool
    let isScheduleAvailable: Bool
    let scheduleErrorMessage: String?
    let onPlay: (SportsGame) -> Void
    let onStartMultiview: (SportsGame) -> Void
    let onCancelMultiview: () -> Void
    let onShowReplays: () -> Void

    @AppStorage(SportsVisibility.storageKey) private var hiddenLeaguesRaw = ""
    @AppStorage(SportsShelfOrder.storageKey) private var shelfOrderRaw = ""
    /// Day offset relative to today (-4 ... +6, where 0 is Today).
    @State private var selectedDayOffset = 0
    /// Selected pill inside the "Other leagues" shelf.
    @State private var selectedOtherLeagueKey: String?

    typealias Slate = TVSportsBoardScreen.Slate
    typealias Row = TVSportsBoardScreen.Row
    static let columns = TVSportsBoardScreen.columns
    fileprivate typealias SportsShelf = TVSportsBoardScreen.SportsShelf
    fileprivate typealias OtherLeagueBucket = TVSportsBoardScreen.OtherLeagueBucket

    private func date(for offset: Int) -> Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
    }

    var body: some View {
        let hiddenLeagues = SportsVisibility.hidden(hiddenLeaguesRaw)
        let selectedDate = date(for: selectedDayOffset)
        let dayGames = library.games(forDay: selectedDate, hiddenLeagues: hiddenLeagues)
        let games = onlyFollowed ? dayGames.filter { library.isFollowing($0) } : dayGames
        let dayDots = Set(TVSportsBoardScreen.dayOffsets.filter {
            library.hasKnownGames(forDay: date(for: $0), hiddenLeagues: hiddenLeagues)
        })
        let isDayLoading = (selectedDayOffset == 0 || selectedDayOffset == 1)
            ? (isScheduleLoading && games.isEmpty)
            : library.isLoadingDay(selectedDate)

        TVSportsBoardScreen(
            events: events,
            selectedLeague: $selectedLeague,
            soccerCompetition: $soccerCompetition,
            onlyFollowed: $onlyFollowed,
            isActive: isActive,
            multiviewPrimaryID: multiviewPrimaryID,
            multiviewTitle: multiviewTitle,
            isScheduleLoading: isScheduleLoading,
            isScheduleAvailable: isScheduleAvailable,
            scheduleErrorMessage: scheduleErrorMessage,
            onPlay: onPlay,
            onStartMultiview: onStartMultiview,
            onCancelMultiview: onCancelMultiview,
            onShowReplays: onShowReplays,
            games: games,
            shelves: buildShelves(from: games),
            matchedStreams: matchedStreams(for: games),
            dayDots: dayDots,
            isDayLoading: isDayLoading,
            hiddenLeagues: hiddenLeagues,
            selectedDayOffset: $selectedDayOffset,
            selectedOtherLeagueKey: $selectedOtherLeagueKey
        )
    }

    private func matchedStreams(for games: [SportsGame]) -> [String: XtreamStream] {
        var matched: [String: XtreamStream] = [:]
        matched.reserveCapacity(games.count)
        for game in games {
            if let stream = library.stream(for: game) {
                matched[game.id] = stream
            }
        }
        return matched
    }

    private func buildShelves(from games: [SportsGame]) -> [SportsShelf] {
        guard !games.isEmpty else { return [] }
        let order = SportsShelfOrder.ordered(shelfOrderRaw)
        let liveGames = games.filter(\.isLive)
        let followedGames = games.filter { library.isFollowing($0) }
        let byLeague = Dictionary(grouping: games, by: \.league)

        // Major leagues with 2+ games (or any major US league with 1+ game) get
        // their own dedicated shelf; smaller 1-game leagues or secondary soccer
        // competitions group cleanly into "Other leagues · N".
        var otherBuckets: [OtherLeagueBucket] = []
        var dedicatedLeagues: Set<SportsLeague> = []

        for league in SportsLeague.allCases {
            guard let leagueGames = byLeague[league], !leagueGames.isEmpty else { continue }
            if league == .soccer {
                let byComp = Dictionary(grouping: leagueGames) { $0.competition?.id ?? "soccer" }
                if byComp.count > 1 {
                    let sortedComps = byComp.values.sorted { lhs, rhs in
                        if lhs.count != rhs.count { return lhs.count > rhs.count }
                        return (lhs.first?.competition?.name ?? "") < (rhs.first?.competition?.name ?? "")
                    }
                    for compGames in sortedComps {
                        let comp = compGames.first?.competition
                        otherBuckets.append(OtherLeagueBucket(
                            id: comp?.id ?? "soccer-\(compGames.first?.id ?? "")",
                            title: comp?.name ?? "Soccer",
                            league: .soccer,
                            competition: comp,
                            games: compGames
                        ))
                    }
                    dedicatedLeagues.insert(.soccer)
                } else {
                    dedicatedLeagues.insert(.soccer)
                }
            } else if leagueGames.count >= 2 || [.nfl, .nba, .nhl, .mlb, .ufc, .f1].contains(league) {
                dedicatedLeagues.insert(league)
            } else {
                otherBuckets.append(OtherLeagueBucket(
                    id: league.rawValue,
                    title: liveLeagueName(league),
                    league: league,
                    competition: nil,
                    games: leagueGames
                ))
            }
        }

        var result: [SportsShelf] = []
        for item in order {
            switch item {
            case .liveNow:
                if !liveGames.isEmpty {
                    result.append(SportsShelf(
                        id: "liveNow",
                        title: "Live Now",
                        league: nil,
                        symbol: "dot.radiowaves.left.and.right",
                        showsPerCardLeagueHeader: true,
                        games: liveGames,
                        otherBuckets: []
                    ))
                }
            case .followed:
                if !followedGames.isEmpty && !onlyFollowed {
                    result.append(SportsShelf(
                        id: "followed",
                        title: "My Teams",
                        league: nil,
                        symbol: "star.fill",
                        showsPerCardLeagueHeader: true,
                        games: followedGames,
                        otherBuckets: []
                    ))
                }
            case .otherLeagues:
                if !otherBuckets.isEmpty {
                    let activeBucket = otherBuckets.first { $0.id == selectedOtherLeagueKey } ?? otherBuckets[0]
                    result.append(SportsShelf(
                        id: "otherLeagues",
                        title: "Other leagues · \(otherBuckets.count)",
                        league: nil,
                        symbol: nil,
                        showsPerCardLeagueHeader: false,
                        games: activeBucket.games,
                        otherBuckets: otherBuckets
                    ))
                }
            default:
                if let league = item.league, dedicatedLeagues.contains(league),
                   let leagueGames = byLeague[league], !leagueGames.isEmpty {
                    // If soccer was split into competitions inside otherBuckets, skip
                    // duplicating all soccer games as a raw shelf unless there's only 1 comp.
                    if league == .soccer && otherBuckets.contains(where: { $0.league == .soccer }) {
                        continue
                    }
                    result.append(SportsShelf(
                        id: "league-\(league.rawValue)",
                        title: liveLeagueName(league),
                        league: league,
                        symbol: nil,
                        showsPerCardLeagueHeader: false,
                        games: leagueGames,
                        otherBuckets: []
                    ))
                }
            }
        }
        return result
    }
}

struct TVSportsBoardScreen: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.tvTabStripInset) private var tabStripInset
    let events: [SportsGame]
    @Binding var selectedLeague: SportsLeague?
    @Binding var soccerCompetition: String?
    @Binding var onlyFollowed: Bool
    var isActive: Bool = true
    let multiviewPrimaryID: Int?
    let multiviewTitle: String?
    let isScheduleLoading: Bool
    let isScheduleAvailable: Bool
    let scheduleErrorMessage: String?
    let onPlay: (SportsGame) -> Void
    let onStartMultiview: (SportsGame) -> Void
    let onCancelMultiview: () -> Void
    let onShowReplays: () -> Void
    /// The selected day's games and shelves, built by `TVSportsBoard`.
    let games: [SportsGame]
    fileprivate let shelves: [SportsShelf]
    let matchedStreams: [String: XtreamStream]
    /// The day pills with games known for them.
    let dayDots: Set<Int>
    let isDayLoading: Bool
    let hiddenLeagues: Set<SportsLeague>

    @AppStorage(SportsSpoilerSettings.hideAllKey) private var hideAllSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var spoilerTeamsRaw = ""

    /// Day offset relative to today (-4 ... +6, where 0 is Today).
    @Binding var selectedDayOffset: Int
    /// Currently displayed vertical shelf index (one shelf on screen at a time).
    @State private var shelfIndex = 0
    /// Last focused column remembered per shelf ID (non-observed so moving
    /// horizontally never triggers a full-screen SwiftUI redraw).
    @State private var shelfColumns = TVSportsShelfColumns()
    /// Direction of the most recent vertical shelf step for slide transitions.
    @State private var shelfStepDown = true
    /// Isolated hero/backdrop state with focus-settle debounce (matching Library's
    /// `TVMediaPreviewState`) so rapid horizontal navigation stays locked at 60fps.
    @State private var heroState = TVSportsHeroState()
    /// Selected pill inside the "Other leagues" shelf.
    @Binding var selectedOtherLeagueKey: String?
    @FocusState private var boardFocus: BoardFocus?
    /// Where focus was on the board, to put it back when a page over the
    /// board closes -- tvOS hands focus back to the first day pill.
    @State private var lastBoardFocus: BoardFocus?
    /// When focus last came back onto the board.
    @State private var focusReturnedAt = Date.distantPast
    /// When focus last left the board. Stepping rows swaps the cards and
    /// leaves the board without focus for a moment; only a longer absence --
    /// a page over the board, the tab bar -- is coming back.
    @State private var focusLeftAt = Date.distantPast
    /// When the board last moved between rows itself.
    @State private var shelfSteppedAt = Date.distantPast

    static let columns = 3
    static let margin: CGFloat = 80
    static let gap: CGFloat = 28
    static let sectionGap: CGFloat = 34
    static let headingGap: CGFloat = 18

    static let dayOffsets = Array(-4...6)

    private enum BoardFocus: Hashable {
        case day(Int)
        case otherLeaguePill(String)
        case shelfAbove
        case card(Int)
        case multiviewCancel
        case replays
    }

    // MARK: - Preserved Public / Test APIs (`TVSportsBackgroundTests`)

    /// The games, sorted once per render into what the screen draws.
    struct Slate {
        let all: [SportsGame]
        let live: [SportsGame]
        let days: [(day: Date, games: [SportsGame])]
        let finished: [SportsGame]

        init(_ games: [SportsGame]) {
            all = games
            let calendar = Calendar.current
            var byDay: [Date: [SportsGame]] = [:]
            var live: [SportsGame] = []
            var finished: [SportsGame] = []
            for game in games {
                if game.isLive { live.append(game) }
                else if game.isUpcoming { byDay[calendar.startOfDay(for: game.start), default: []].append(game) }
                else if game.state == "post" { finished.append(game) }
            }
            self.live = live
            days = byDay.keys.sorted().map { ($0, (byDay[$0] ?? []).sorted { $0.start < $1.start }) }
            self.finished = finished.sorted { $0.start > $1.start }
        }

        /// Every card in the order it is drawn, for its place on screen.
        var ordered: [SportsGame] { live + days.flatMap(\.games) }
    }

    /// One line of cards.
    struct Row: Identifiable {
        let id: String
        let games: [SportsGame]
        let isFirst: Bool

        static func rows(_ games: [SportsGame], section: String) -> [Row] {
            stride(from: 0, to: games.count, by: TVSportsBoard.columns).enumerated().map { index, start in
                Row(id: "\(section)-\(index)",
                    games: Array(games[start..<min(start + TVSportsBoard.columns, games.count)]),
                    isFirst: index == 0)
            }
        }
    }

    // MARK: - Shelf Model

    fileprivate struct OtherLeagueBucket: Identifiable, Hashable {
        let id: String
        let title: String
        let league: SportsLeague
        let competition: SportsCompetition?
        let games: [SportsGame]
    }

    fileprivate struct SportsShelf: Identifiable {
        let id: String
        let title: String
        let league: SportsLeague?
        let symbol: String?
        let showsPerCardLeagueHeader: Bool
        let games: [SportsGame]
        let otherBuckets: [OtherLeagueBucket]
    }

    // MARK: - Day & Shelf Data

    private var todayStart: Date {
        Calendar.current.startOfDay(for: Date())
    }

    private func date(for offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
    }

    private var selectedDate: Date {
        date(for: selectedDayOffset)
    }

    private func hidesScore(for game: SportsGame) -> Bool {
        SportsSpoilerSettings.hidesScore(for: game, hideAll: hideAllSpoilers, teamRaw: spoilerTeamsRaw)
    }

    // MARK: - Body

    var body: some View {
        let activeIndex = min(shelfIndex, max(0, shelves.count - 1))
        let activeShelf = shelves.indices.contains(activeIndex) ? shelves[activeIndex] : nil
        let nextShelf = shelves.indices.contains(activeIndex + 1) ? shelves[activeIndex + 1] : nil
        let fallbackHero = activeShelf?.games.first ?? games.first

        ZStack {
            TVSportsHeroBackdropHost(heroState: heroState, fallback: fallbackHero, active: isActive)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                daySelectorBar
                    .padding(.top, tabStripInset + 10)
                    .focusSection()

                if let multiviewTitle {
                    multiviewBanner(multiviewTitle)
                        .padding(.horizontal, Self.margin)
                        .padding(.top, 14)
                }

                Spacer(minLength: 12)

                TVSportsHeroStageHost(
                    heroState: heroState,
                    fallback: fallbackHero,
                    dayWord: dayLabel(for: selectedDayOffset, date: selectedDate),
                    hideAllSpoilers: hideAllSpoilers,
                    spoilerTeamsRaw: spoilerTeamsRaw
                )
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, Self.margin)
                .allowsHitTesting(false)

                Spacer(minLength: 16)

                if let activeShelf {
                    shelfViewport(
                        activeShelf,
                        index: activeIndex,
                        nextShelf: nextShelf,
                        totalShelves: shelves.count
                    )
                    .overlay(alignment: .top) {
                        // A row with league pills goes up to its pills first.
                        shelfAboveStrip(shown: activeIndex > 0 && isCardFocused
                                        && activeShelf.otherBuckets.isEmpty)
                    }
                    .lineupFocusRegion()
                } else if isDayLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                            .tint(.white)
                        Text("Loading schedule…")
                            .font(.inter(24, .semibold))
                            .foregroundStyle(Color.white.opacity(0.84))
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    emptyState
                        .padding(.horizontal, Self.margin)
                        .frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .onChange(of: selectedDayOffset) { _, newOffset in
            shelfIndex = 0
            selectedOtherLeagueKey = nil
            let targetDate = date(for: newOffset)
            library.loadGamesIfNeeded(forDay: targetDate)
            let updated = library.games(forDay: targetDate, hiddenLeagues: hiddenLeagues)
            heroState.setImmediate(updated.first)
        }
        .onChange(of: shelves.count) { _, count in
            if shelfIndex >= count { shelfIndex = max(0, count - 1) }
        }
        .onChange(of: boardFocus) { previous, current in
            // Back from a page over the board: to the card or day that had
            // focus, not the first day pill tvOS lands on.
            if current == nil { focusLeftAt = Date() }
            if previous == nil, let current, current != .shelfAbove,
               Date().timeIntervalSince(focusLeftAt) > 0.3,
               Date().timeIntervalSince(shelfSteppedAt) > 1 {
                focusReturnedAt = Date()
                if let remembered = lastBoardFocus, remembered != current, canRestore(remembered) {
                    boardFocus = remembered
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        // If the remembered card couldn't take focus.
                        if case .day(let offset)? = boardFocus, offset != selectedDayOffset {
                            boardFocus = .day(selectedDayOffset)
                        }
                    }
                    return
                }
            }
            if let current, current != .shelfAbove { lastBoardFocus = current }
            if current == .shelfAbove {
                stepShelfUp(from: previous, shelves: shelves)
            } else if case .card(let slot)? = current, let shelf = activeShelf,
                      shelf.games.indices.contains(slot) {
                shelfColumns.values[shelf.id] = slot
                heroState.schedule(shelf.games[slot])
            }
        }
        .onAppear {
            if heroState.game == nil {
                heroState.setImmediate(activeShelf?.games.first ?? games.first)
            }
            library.restoreSavedDays()
        }
        // Coming to the Sports tab opens on Today. Set as the tab is left, so
        // it is already there on the way back.
        .onChange(of: isActive) { _, active in
            guard !active else { return }
            selectedDayOffset = 0
            lastBoardFocus = .day(0)
        }
    }

    private func canRestore(_ focus: BoardFocus) -> Bool {
        let activeIndex = min(shelfIndex, max(0, shelves.count - 1))
        let activeShelf = shelves.indices.contains(activeIndex) ? shelves[activeIndex] : nil
        switch focus {
        case .day: return true
        case .card(let slot): return activeShelf?.games.indices.contains(slot) == true
        case .otherLeaguePill(let id): return activeShelf?.otherBuckets.contains { $0.id == id } == true
        case .multiviewCancel: return multiviewPrimaryID != nil
        case .replays: return MobileGameReplayPolicy.isVisible(myTeams: onlyFollowed, league: selectedLeague)
        case .shelfAbove: return false
        }
    }

    /// A press that closed a page over the board can reach whichever pill
    /// focus came back to; only a press made on the board picks a day.
    private func selectDay(_ offset: Int) {
        guard Date().timeIntervalSince(focusReturnedAt) > 0.5 else { return }
        selectedDayOffset = offset
    }

    private var isCardFocused: Bool {
        if case .card? = boardFocus { return true }
        return false
    }

    // MARK: - Day Selector Bar

    private var daySelectorBar: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Self.dayOffsets, id: \.self) { offset in
                            let day = date(for: offset)
                            let selected = selectedDayOffset == offset
                            let focused = boardFocus == .day(offset)
                            let hasDot = dayDots.contains(offset)
                            TVDaySelectorPill(
                                title: dayLabel(for: offset, date: day),
                                selected: selected,
                                focused: focused,
                                showsDot: hasDot
                            )
                            .focusable()
                            .focused($boardFocus, equals: .day(offset))
                            .focusEffectDisabled()
                            .tvSelectAction { selectDay(offset) }
                            .tvRemoteTrackFocus(focused, select: { selectDay(offset) })
                            .id(offset)
                        }

                        if MobileGameReplayPolicy.isVisible(myTeams: onlyFollowed, league: selectedLeague) {
                            let focused = boardFocus == .replays
                            TVDaySelectorPill(
                                title: "Replays",
                                selected: false,
                                focused: focused,
                                showsDot: false,
                                symbol: "clock.arrow.circlepath"
                            )
                            .focusable()
                            .focused($boardFocus, equals: .replays)
                            .focusEffectDisabled()
                            .tvSelectAction(onShowReplays)
                            .tvRemoteTrackFocus(focused, select: onShowReplays)
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 10)
                    .frame(minWidth: geo.size.width, alignment: .center)
                }
                .scrollClipDisabled()
                .onAppear {
                    proxy.scrollTo(0, anchor: .center)
                }
                .onChange(of: selectedDayOffset) { _, newOffset in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(newOffset, anchor: .center)
                    }
                }
                // The bar scrolled to the first pill as focus passed it.
                .onChange(of: focusReturnedAt) { _, _ in
                    proxy.scrollTo(selectedDayOffset, anchor: .center)
                }
            }
        }
        .frame(height: 76)
    }

    private func dayLabel(for offset: Int, date: Date) -> String {
        switch offset {
        case -1: "Yesterday"
        case 0: "Today"
        case 1: "Tomorrow"
        default: date.formatted(.dateTime.weekday(.abbreviated).day())
        }
    }

    // MARK: - Pinned Matchup Hero Stage

    private func pinnedHeroStage(_ game: SportsGame) -> some View {
        let masked = hidesScore(for: game)
        let showsScore = (game.isLive || game.state == "post") && !masked

        return VStack(spacing: 18) {
            // League logo + competition/league name
            HStack(spacing: 12) {
                SportsMark(league: game.isNFLRedZone ? .nfl : game.league,
                           competition: game.competition, size: 36)
                Text(game.competition?.name ?? liveLeagueName(game.league))
                    .font(.inter(26, .bold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
            }
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)

            if game.isEvent {
                VStack(spacing: 14) {
                    LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 110)
                    Text(game.eventName ?? game.matchupLine)
                        .font(.inter(46, .black))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(heroSubtitle(for: game))
                        .font(.inter(24, .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                }
                .padding(.vertical, 8)
            } else {
                HStack(alignment: .top, spacing: 48) {
                    // Away side
                    VStack(spacing: 14) {
                        TeamBadge(url: game.awayLogo, fallback: game.awayAbbreviation, size: 144, tight: true)
                            .frame(width: 148, height: 148)
                            .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
                        Text(game.awayTeam)
                            .font(.inter(32, .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                    }
                    .frame(width: 440)

                    // Center score or start time
                    VStack(spacing: 14) {
                        if showsScore {
                            if let sets = game.tennis {
                                VStack(spacing: 8) {
                                    TennisSetColumns(score: sets, isAway: true, size: 34)
                                    TennisSetColumns(score: sets, isAway: false, size: 34)
                                }
                            } else {
                                HStack(spacing: 22) {
                                    Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                        .font(.interDigits(84, .black))
                                        .foregroundStyle(.white)
                                    Text("–")
                                        .font(.inter(52, .bold))
                                        .foregroundStyle(Color.white.opacity(0.78))
                                    Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                        .font(.interDigits(84, .black))
                                        .foregroundStyle(.white)
                                }
                                .shadow(color: .black.opacity(0.42), radius: 14, y: 4)
                            }

                            heroStatusPill(for: game)
                        } else {
                            Text(game.start.formatted(.dateTime.hour().minute()))
                                .font(.interDigits(82, .black))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.42), radius: 14, y: 4)
                            if masked && (game.isLive || game.state == "post") {
                                Text("Score hidden")
                                    .font(.inter(19, .bold))
                                    .foregroundStyle(Color.white.opacity(0.88))
                                    .padding(.horizontal, 18).padding(.vertical, 7)
                                    .background(Color.black.opacity(0.38), in: Capsule())
                            }
                        }
                    }
                    .frame(minWidth: 320)
                    .padding(.top, 18)

                    // Home side
                    VStack(spacing: 14) {
                        TeamBadge(url: game.homeLogo, fallback: game.homeAbbreviation, size: 144, tight: true)
                            .frame(width: 148, height: 148)
                            .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
                        Text(game.homeTeam)
                            .font(.inter(32, .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                    }
                    .frame(width: 440)
                }

                Text(heroSubtitle(for: game))
                    .font(.inter(24, .semibold))
                    .foregroundStyle(Color.white.opacity(0.90))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
                    .padding(.top, 2)
            }
        }
        .id(game.id)
        .transition(.opacity)
        .animation(.easeOut(duration: 0.18), value: game.id)
    }

    @ViewBuilder
    private func heroStatusPill(for game: SportsGame) -> some View {
        if game.isLive {
            HStack(spacing: 9) {
                Circle().fill(LineupStyle.liveDot).frame(width: 10, height: 10)
                Text(game.status.isEmpty ? "Live" : game.status)
                    .font(.inter(20, .heavy))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22).padding(.vertical, 8)
            .background(Color.black.opacity(0.42), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        } else {
            Text(game.status.isEmpty || game.status.lowercased() == "final" ? "Full time" : game.status)
                .font(.inter(20, .bold))
                .foregroundStyle(Color.white.opacity(0.94))
                .padding(.horizontal, 22).padding(.vertical, 8)
                .background(Color.black.opacity(0.38), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
    }

    private func heroSubtitle(for game: SportsGame) -> String {
        let dayWord = dayLabel(for: selectedDayOffset, date: selectedDate)
        var parts: [String] = [dayWord]
        if game.state == "post" {
            parts.append(game.start.formatted(.dateTime.hour().minute()))
        }
        if let venue = game.venue?.trimmingCharacters(in: .whitespacesAndNewlines), !venue.isEmpty {
            parts.append(venue)
        } else if let location = game.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
            parts.append(location)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - One-Row-at-a-Time Shelf Viewport

    private func shelfViewport(
        _ shelf: SportsShelf,
        index: Int,
        nextShelf: SportsShelf?,
        totalShelves: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Shelf header. Live Now and My Teams keep it too, over cards that
            // also name their own leagues.
            HStack(spacing: 12) {
                if let league = shelf.league {
                    LeagueLogo(league: league, size: 36)
                } else if let symbol = shelf.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text(shelf.title)
                    .font(.inter(30, .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, Self.margin)
            .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
            .id("header-\(shelf.id)")
            .transition(.opacity.combined(with: .offset(y: shelfStepDown ? 18 : -18)))

            // Optional league selector pills inside "Other leagues · N"
            if !shelf.otherBuckets.isEmpty {
                let activeKey = selectedOtherLeagueKey ?? shelf.otherBuckets.first?.id
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(shelf.otherBuckets) { bucket in
                            let selected = bucket.id == activeKey
                            let focused = boardFocus == .otherLeaguePill(bucket.id)
                            TVOtherLeaguePill(
                                title: bucket.title,
                                league: bucket.league,
                                competition: bucket.competition,
                                selected: selected,
                                focused: focused
                            )
                            .focusable()
                            .focused($boardFocus, equals: .otherLeaguePill(bucket.id))
                            .focusEffectDisabled()
                            .tvSelectAction {
                                selectedOtherLeagueKey = bucket.id
                                heroState.setImmediate(bucket.games.first)
                            }
                            .tvRemoteTrackFocus(focused, select: {
                                selectedOtherLeagueKey = bucket.id
                                heroState.setImmediate(bucket.games.first)
                            })
                            .onMoveCommand { direction in
                                if direction == .up { stepShelfUp(from: boardFocus, shelves: shelves) }
                            }
                        }
                    }
                    .padding(.horizontal, Self.margin)
                    .padding(.vertical, 6)
                }
                .scrollClipDisabled()
                .focusSection()
            }

            // Active horizontal card row
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: Self.gap) {
                        ForEach(Array(shelf.games.enumerated()), id: \.offset) { slot, game in
                            shelfCardItem(
                                game: game,
                                slot: slot,
                                shelf: shelf,
                                index: index,
                                totalShelves: totalShelves
                            )
                            .id(slot)
                        }
                    }
                    .padding(.vertical, 10)
                }
                .contentMargins(.horizontal, Self.margin, for: .scrollContent)
                .scrollClipDisabled()
                // Only as tall as its cards, so the row's title sits just
                // above them rather than at the top of the spare height.
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: shelf.id) { _, id in
                    proxy.scrollTo(shelfColumns.values[id] ?? 0, anchor: .leading)
                }
            }

            // Peeking next shelf heading at the bottom edge of the screen
            if let nextShelf {
                HStack(spacing: 12) {
                    if let league = nextShelf.league {
                        LeagueLogo(league: league, size: 30)
                    } else if let symbol = nextShelf.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.84))
                    }
                    Text(nextShelf.title)
                        .font(.inter(26, .bold))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, 6)
                .padding(.bottom, 16)
                .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
                .allowsHitTesting(false)
            } else {
                Spacer().frame(height: 28)
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: shelf.id)
    }

    private func shelfCardItem(
        game: SportsGame,
        slot: Int,
        shelf: SportsShelf,
        index: Int,
        totalShelves: Int
    ) -> some View {
        let focusedSlot: Int = {
            if case .card(let current)? = boardFocus { return current }
            return shelfColumns.values[shelf.id] ?? 0
        }()
        let focused = boardFocus == .card(slot)
        let matchedStream = matchedStreams[game.id]
        let isPrimary = multiviewPrimaryID != nil && matchedStream?.id == multiviewPrimaryID
        let masked = hidesScore(for: game)

        return VStack(alignment: .leading, spacing: 10) {
            if shelf.showsPerCardLeagueHeader {
                HStack(spacing: 10) {
                    SportsMark(league: game.isNFLRedZone ? .nfl : game.league,
                               competition: game.competition, size: 30)
                    Text(game.competition?.name ?? liveLeagueName(game.league))
                        .font(.inter(24, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.leading, 4)
            }

            TVSportsShelfCard(
                game: game,
                matchedStream: matchedStream,
                focused: focused,
                isFirstOfMultiview: isPrimary,
                hidesScore: masked
            )
            .equatable()
            .environment(\.lineupArtDeferred, abs(slot - focusedSlot) > 5)
            .contentShape(RoundedRectangle(cornerRadius: TVSportsShelfCard.radius, style: .continuous))
            .focusable()
            .focused($boardFocus, equals: .card(slot))
            .focusEffectDisabled()
            .tvSelectAction { onPlay(game) }
            .tvRemoteTrackFocus(focused, select: { onPlay(game) })
            .onMoveCommand { direction in
                switch direction {
                case .down:
                    if index + 1 < totalShelves {
                        shelfStepDown = true
                        shelfSteppedAt = Date()
                        shelfIndex = index + 1
                        boardFocus = .card(0)
                    }
                case .up:
                    if let pill = shelf.otherBuckets.first(where: { $0.id == selectedOtherLeagueKey })
                        ?? shelf.otherBuckets.first {
                        // Up to the row's own league pills, not past them.
                        boardFocus = .otherLeaguePill(pill.id)
                    } else if index > 0 {
                        shelfStepDown = false
                        shelfSteppedAt = Date()
                        shelfIndex = index - 1
                        boardFocus = .card(0)
                    }
                default:
                    break
                }
            }
            .scaleEffect(focused ? LineupStyle.cardLift : 1.0)
            .zIndex(focused ? 10 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: focused)
            .modifier(LiveGameMenu(game: game, isPrimary: isPrimary,
                                   onStartMultiview: { onStartMultiview(game) }))
        }
        .id("\(shelf.id)-\(game.id)")
    }

    private func shelfAboveStrip(shown: Bool) -> some View {
        Color.black.opacity(0.02)
            .frame(height: 4)
            .focusable(shown)
            .focused($boardFocus, equals: .shelfAbove)
            .focusEffectDisabled()
            .accessibilityHidden(true)
    }

    private func stepShelfUp(from previous: BoardFocus?, shelves: [SportsShelf]) {
        guard shelfIndex > 0 else {
            boardFocus = .day(selectedDayOffset)
            return
        }
        let targetIndex = min(shelfIndex, shelves.count) - 1
        guard shelves.indices.contains(targetIndex) else {
            shelfIndex = 0
            boardFocus = .day(selectedDayOffset)
            return
        }
        shelfStepDown = false
        shelfSteppedAt = Date()
        shelfIndex = targetIndex
        let targetShelf = shelves[targetIndex]
        let col = min(shelfColumns.values[targetShelf.id] ?? 0, max(0, targetShelf.games.count - 1))
        boardFocus = .card(col)
        if targetShelf.games.indices.contains(col) {
            heroState.setImmediate(targetShelf.games[col])
        }
    }

    // MARK: - Multiview Banner & Empty State

    private func multiviewBanner(_ title: String) -> some View {
        HStack(spacing: 24) {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 28, weight: .semibold))
                .foregroundStyle(LineupStyle.highlight)
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a second game").font(.inter(24, .bold)).foregroundStyle(.white)
                Text("Watching \(firstGame?.matchupLine ?? title) first")
                    .font(.inter(18, .medium)).foregroundStyle(Color.white.opacity(0.78)).lineLimit(1)
            }
            Spacer()
            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: onCancelMultiview) {
                LiveChipLabel(symbol: "xmark", title: "Cancel")
            }
            .focused($boardFocus, equals: .multiviewCancel)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .focusSection()
    }

    private var firstGame: SportsGame? {
        guard let multiviewPrimaryID else { return nil }
        return events.first { library.stream(for: $0)?.id == multiviewPrimaryID }
    }

    private var emptyState: some View {
        let title: String
        let detail: String
        if let scheduleErrorMessage, selectedDayOffset == 0 {
            title = "Schedule unavailable"
            detail = scheduleErrorMessage
        } else if onlyFollowed {
            title = "No games for your teams"
            detail = "None of the teams you follow are playing on \(dayLabel(for: selectedDayOffset, date: selectedDate))."
        } else if !isScheduleAvailable && selectedDayOffset == 0 {
            title = "Schedule unavailable"
            detail = "Your channels are still in TV Guide."
        } else {
            title = "No games scheduled"
            detail = "Try another day in the bar above, or check TV Guide for live channels."
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.inter(34, .bold)).foregroundStyle(.white)
            Text(detail).font(.inter(22, .medium)).foregroundStyle(Color.white.opacity(0.76))
        }
        .padding(.top, 20)
    }
}

// MARK: - Dynamic Full-Bleed Matchup Backdrop

struct TVSportsDynamicBackdrop: View {
    let game: SportsGame?
    var active: Bool = true

    var body: some View {
        let away = game.flatMap { MobileTeamColor.readable($0.awayColor) ?? LineupStyle.leagueColor($0.league) }
            ?? Color(red: 0.06, green: 0.12, blue: 0.26)
        let home = game.flatMap { MobileTeamColor.readable($0.homeColor) ?? LineupStyle.leagueColor($0.league) }
            ?? Color(red: 0.04, green: 0.06, blue: 0.14)

        // Dynamic takes the teams' colours; Black and a theme's own don't.
        let followsGame = LineupBackgroundTheme.current == .dynamic

        ZStack {
            if followsGame { SportsCardWash(away: away, home: home) } else { LineupStyle.background }

            // Soft radial glow behind the focused matchup hero
            RadialGradient(
                colors: [Color.white.opacity(0.10), Color.clear],
                center: UnitPoint(x: 0.5, y: 0.34),
                startRadius: 20,
                endRadius: 560
            )

            // Oversized ghosted team watermark crests bleeding off left & right edges
            if let game {
                Color.clear
                    .overlay {
                        if game.isEvent {
                            LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 110)
                                .scaleEffect(4.2)
                                .opacity(0.08)
                                .offset(y: -40)
                        } else {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 144, tight: true)
                                    .scaleEffect(4.2)
                                    .opacity(0.11)
                                    .offset(x: -110, y: -30)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 144, tight: true)
                                    .scaleEffect(4.2)
                                    .opacity(0.11)
                                    .offset(x: 110, y: -30)
                            }
                        }
                    }
                    .clipped()
                    .allowsHitTesting(false)
            }

            // Gentle bottom & top readability scrim, for the teams' colours
            if followsGame {
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.32),
                        Color.black.opacity(0.12),
                        Color.black.opacity(0.28),
                        Color.black.opacity(0.52)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .animation(active ? .easeInOut(duration: 0.42) : nil, value: game?.id)
    }
}

// MARK: - Day Selector & Other League Pills

private struct TVDaySelectorPill: View {
    let title: String
    let selected: Bool
    let focused: Bool
    let showsDot: Bool
    var symbol: String? = nil

    private static let activeRed = Color(red: 0.95, green: 0.13, blue: 0.16)

    var body: some View {
        HStack(spacing: 9) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .bold))
            }
            Text(title)
                .font(.inter(22, selected || focused ? .heavy : .semibold))
                .lineLimit(1)
            if showsDot && !selected {
                Circle()
                    .fill(Self.activeRed)
                    .frame(width: 8, height: 8)
            }
        }
        .foregroundStyle(Color.white.opacity(selected || focused ? 1.0 : 0.90))
        .padding(.horizontal, 26)
        .frame(height: 54)
        .background(
            selected
                ? Self.activeRed
                : Color.white.opacity(0.14),
            in: Capsule()
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? 0.25 : 0.14), lineWidth: 1))
        .lineupFocusLight(focused, in: Capsule())
        .scaleEffect(focused ? 1.06 : 1.0)
        .shadow(color: focused ? Color.black.opacity(0.35) : .clear, radius: 10, y: 4)
        .animation(.spring(response: 0.20, dampingFraction: 0.84), value: focused)
        .animation(.easeOut(duration: 0.16), value: selected)
    }
}

private struct TVOtherLeaguePill: View {
    let title: String
    let league: SportsLeague
    let competition: SportsCompetition?
    let selected: Bool
    let focused: Bool

    private static let activeRed = Color(red: 0.95, green: 0.13, blue: 0.16)

    var body: some View {
        HStack(spacing: 10) {
            SportsMark(league: league, competition: competition, size: 24)
            Text(title)
                .font(.inter(19, selected || focused ? .heavy : .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .frame(height: 46)
        .background(
            selected
                ? Self.activeRed
                : Color.white.opacity(0.14),
            in: Capsule()
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .lineupFocusLight(focused, in: Capsule())
        .scaleEffect(focused ? 1.05 : 1.0)
        .animation(.spring(response: 0.20, dampingFraction: 0.84), value: focused)
    }
}

// MARK: - Remodeled Team-Color Split Gradient Shelf Card

private struct TVSportsShelfCard: View, Equatable {
    let game: SportsGame
    let matchedStream: XtreamStream?
    let focused: Bool
    let isFirstOfMultiview: Bool
    let hidesScore: Bool

    nonisolated static func == (lhs: TVSportsShelfCard, rhs: TVSportsShelfCard) -> Bool {
        lhs.game == rhs.game
            && lhs.matchedStream?.id == rhs.matchedStream?.id
            && lhs.focused == rhs.focused
            && lhs.isFirstOfMultiview == rhs.isFirstOfMultiview
            && lhs.hidesScore == rhs.hidesScore
    }

    static let width: CGFloat = 436
    static let height: CGFloat = 216
    static let radius: CGFloat = 22

    private var showsScore: Bool {
        (game.isLive || game.state == "post") && !hidesScore
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            // Top-right status / time row
            HStack(spacing: 8) {
                if isFirstOfMultiview {
                    Text("1ST")
                        .font(.inter(16, .black)).tracking(0.8)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(LineupStyle.highlight, in: Capsule())
                        .foregroundStyle(LineupStyle.onHighlight)
                }
                Spacer(minLength: 8)
                topRightStatus
            }

            if game.isEvent {
                HStack(spacing: 14) {
                    LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(game.eventName ?? game.matchupLine)
                            .font(.inter(21, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let place = game.placeLine {
                            Text(place)
                                .font(.inter(15, .medium))
                                .foregroundStyle(Color.white.opacity(0.72))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: 10) {
                    teamRow(
                        logo: game.awayLogo,
                        name: game.awayTeam,
                        abbreviation: game.awayAbbreviation,
                        score: game.awayScore
                    )
                    teamRow(
                        logo: game.homeLogo,
                        name: game.homeTeam,
                        abbreviation: game.homeAbbreviation,
                        score: game.homeScore
                    )
                }
            }

            Spacer(minLength: 0)

            // Matched broadcast channel footer strip
            if let stream = matchedStream {
                HStack(spacing: 12) {
                    TeamBadge(url: stream.streamIcon ?? "", fallback: "TV", size: 38, tight: true)
                        .frame(width: 44, height: 38)
                        .background(Color.black.opacity(0.26), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stream.name)
                            .font(.inter(16, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(channelSubtitle)
                            .font(.inter(14, .medium))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            } else if !game.broadcast.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "tv")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.76))
                    Text(game.broadcast)
                        .font(.inter(15, .semibold))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .background {
            ZStack {
                SportsCardWash(away: awayColor, home: homeColor, strength: 1.0)
                // Ghosted corner team watermark crests reusing the exact cached
                // 32pt crest scaled up so scrolling stays at a locked 60fps.
                if !game.isEvent {
                    Color.clear
                        .overlay {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 32, tight: true)
                                    .scaleEffect(3.6)
                                    .opacity(0.11)
                                    .offset(x: -18, y: 6)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 32, tight: true)
                                    .scaleEffect(3.6)
                                    .opacity(0.11)
                                    .offset(x: 18, y: 6)
                            }
                        }
                        .allowsHitTesting(false)
                }
            }
            .drawingGroup(opaque: true)
            .clipShape(shape)
        }
        // A game's colours are its artwork, so they brighten a little rather
        // than wear the full light.
        .overlay {
            if focused {
                shape.fill(Color.white.opacity(0.12))
            }
        }
        .overlay(
            shape.strokeBorder(
                focused ? LineupStyle.focusHairline : Color.white.opacity(0.18),
                lineWidth: focused ? LineupStyle.focusHairlineWidth : 1.0
            )
        )
        // The card is solid, so its shadow is its shape's. Cast by the shape
        // alone behind it, it looks the same, and the badges, scores and
        // words of every card on screen are not blurred to find an outline.
        .background {
            shape.inset(by: 0.5).fill(Color.black)
                .shadow(
                    color: focused ? Color.black.opacity(0.45) : Color.black.opacity(0.22),
                    radius: focused ? 22 : 10,
                    y: focused ? 10 : 4
                )
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var topRightStatus: some View {
        if game.isLive {
            HStack(spacing: 6) {
                Circle().fill(LineupStyle.liveDot).frame(width: 8, height: 8)
                Text(game.status.isEmpty ? "Live" : game.status)
                    .font(.inter(16, .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        } else if game.state == "post" {
            let startTime = game.start.formatted(.dateTime.hour().minute())
            Text("Full time · \(startTime)")
                .font(.interDigits(16, .bold))
                .foregroundStyle(Color.white.opacity(0.90))
                .lineLimit(1)
        } else {
            Text(game.start.formatted(.dateTime.hour().minute()))
                .font(.interDigits(17, .heavy))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }

    private func teamRow(logo: String, name: String, abbreviation: String, score: String) -> some View {
        HStack(spacing: 12) {
            TeamBadge(url: logo, fallback: abbreviation, size: 32, tight: true)
            Text(name)
                .font(.inter(21, .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 10)
            if showsScore {
                Text(score.isEmpty ? "0" : score)
                    .font(.interDigits(26, .black))
                    .foregroundStyle(.white)
            }
        }
    }

    private var channelSubtitle: String {
        if !game.broadcast.isEmpty {
            return "Match channel · \(game.broadcast)"
        }
        return "Match channel"
    }
}

// MARK: - Preserved `TVGameCard` (Used by `TVSportsBackgroundTests`)

/// Preserved equatable card type so existing tvOS unit tests (`TVSportsBackgroundTests`)
/// continue compiling and verifying card equality semantics.
struct TVGameCard: View, Equatable {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let game: SportsGame
    var showsDay = false
    var isFirstOfMultiview = false
    var isFollowed = false

    nonisolated static func == (lhs: TVGameCard, rhs: TVGameCard) -> Bool {
        lhs.game == rhs.game && lhs.showsDay == rhs.showsDay
            && lhs.isFirstOfMultiview == rhs.isFirstOfMultiview
            && lhs.isFollowed == rhs.isFollowed
    }

    static let radius: CGFloat = 22

    var body: some View {
        TVSportsShelfCard(
            game: game,
            matchedStream: nil,
            focused: focused,
            isFirstOfMultiview: isFirstOfMultiview,
            hidesScore: false
        )
    }
}

// MARK: - Isolated Hero State & Non-Observed Column Memory

private final class TVSportsShelfColumns {
    var values: [String: Int] = [:]
}

@MainActor
@Observable
private final class TVSportsHeroState {
    private(set) var game: SportsGame?
    @ObservationIgnored private var pendingTask: Task<Void, Never>?

    func setImmediate(_ next: SportsGame?) {
        pendingTask?.cancel()
        pendingTask = nil
        if game?.id != next?.id {
            game = next
        }
    }

    func schedule(_ next: SportsGame?) {
        guard game?.id != next?.id else {
            pendingTask?.cancel()
            pendingTask = nil
            return
        }
        pendingTask?.cancel()
        pendingTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.game = next
        }
    }
}

private struct TVSportsHeroBackdropHost: View {
    let heroState: TVSportsHeroState
    let fallback: SportsGame?
    let active: Bool

    var body: some View {
        TVSportsDynamicBackdrop(game: heroState.game ?? fallback, active: active)
    }
}

private struct TVSportsHeroStageHost: View {
    let heroState: TVSportsHeroState
    let fallback: SportsGame?
    let dayWord: String
    let hideAllSpoilers: Bool
    let spoilerTeamsRaw: String

    var body: some View {
        if let game = heroState.game ?? fallback {
            let masked = SportsSpoilerSettings.hidesScore(for: game, hideAll: hideAllSpoilers, teamRaw: spoilerTeamsRaw)
            let showsScore = (game.isLive || game.state == "post") && !masked

            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    SportsMark(league: game.isNFLRedZone ? .nfl : game.league,
                               competition: game.competition, size: 36)
                    Text(game.competition?.name ?? liveLeagueName(game.league))
                        .font(.inter(26, .bold))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                }

                if game.isEvent {
                    VStack(spacing: 14) {
                        LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 110)
                        Text(game.eventName ?? game.matchupLine)
                            .font(.inter(46, .black))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(subtitle(for: game))
                            .font(.inter(24, .semibold))
                            .foregroundStyle(Color.white.opacity(0.88))
                    }
                    .padding(.vertical, 8)
                } else {
                    HStack(alignment: .top, spacing: 48) {
                        VStack(spacing: 14) {
                            TeamBadge(url: game.awayLogo, fallback: game.awayAbbreviation, size: 144, tight: true)
                                .frame(width: 148, height: 148)
                            Text(game.awayTeam)
                                .font(.inter(32, .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        .frame(width: 440)

                        VStack(spacing: 14) {
                            if showsScore {
                                if let sets = game.tennis {
                                    VStack(spacing: 8) {
                                        TennisSetColumns(score: sets, isAway: true, size: 34)
                                        TennisSetColumns(score: sets, isAway: false, size: 34)
                                    }
                                } else {
                                    HStack(spacing: 22) {
                                        Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                            .font(.interDigits(84, .black))
                                            .foregroundStyle(.white)
                                        Text("–")
                                            .font(.inter(52, .bold))
                                            .foregroundStyle(Color.white.opacity(0.78))
                                        Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                            .font(.interDigits(84, .black))
                                            .foregroundStyle(.white)
                                    }
                                }

                                statusPill(for: game)
                            } else {
                                Text(game.start.formatted(.dateTime.hour().minute()))
                                    .font(.interDigits(82, .black))
                                    .foregroundStyle(.white)
                                if masked && (game.isLive || game.state == "post") {
                                    Text("Score hidden")
                                        .font(.inter(19, .bold))
                                        .foregroundStyle(Color.white.opacity(0.88))
                                        .padding(.horizontal, 18).padding(.vertical, 7)
                                        .background(Color.black.opacity(0.38), in: Capsule())
                                }
                            }
                        }
                        .frame(minWidth: 320)
                        .padding(.top, 18)

                        VStack(spacing: 14) {
                            TeamBadge(url: game.homeLogo, fallback: game.homeAbbreviation, size: 144, tight: true)
                                .frame(width: 148, height: 148)
                            Text(game.homeTeam)
                                .font(.inter(32, .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        .frame(width: 440)
                    }

                    Text(subtitle(for: game))
                        .font(.inter(24, .semibold))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .animation(.easeOut(duration: 0.16), value: game.id)
        }
    }

    @ViewBuilder
    private func statusPill(for game: SportsGame) -> some View {
        if game.isLive {
            HStack(spacing: 9) {
                Circle().fill(LineupStyle.liveDot).frame(width: 10, height: 10)
                Text(game.status.isEmpty ? "Live" : game.status)
                    .font(.inter(20, .heavy))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22).padding(.vertical, 8)
            .background(Color.black.opacity(0.42), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        } else {
            Text(game.status.isEmpty || game.status.lowercased() == "final" ? "Full time" : game.status)
                .font(.inter(20, .bold))
                .foregroundStyle(Color.white.opacity(0.94))
                .padding(.horizontal, 22).padding(.vertical, 8)
                .background(Color.black.opacity(0.38), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
    }

    private func subtitle(for game: SportsGame) -> String {
        var parts: [String] = [dayWord]
        if game.state == "post" {
            parts.append(game.start.formatted(.dateTime.hour().minute()))
        }
        if let venue = game.venue?.trimmingCharacters(in: .whitespacesAndNewlines), !venue.isEmpty {
            parts.append(venue)
        } else if let location = game.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
            parts.append(location)
        }
        return parts.joined(separator: " · ")
    }
}
#endif
