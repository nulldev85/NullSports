#if os(tvOS)
import SwiftUI

/// The Sports tab on Apple TV — "Stadium Glass" broadcast edition:
/// architectural masthead, one-tap horizontal sport & league pill rail,
/// full-width Marquee Hero spotlight with ghosted team crests and monumental
/// scoreboard, and Head-to-Head Broadcast Duel cards carrying each matchup's
/// signature dual team-color gradients.
struct TVSportsBoard: View {
    @Environment(SportsLibrary.self) private var library
    let events: [SportsGame]
    @Binding var selectedLeague: SportsLeague?
    @Binding var soccerCompetition: String?
    @Binding var onlyFollowed: Bool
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
    @State private var cardFocus = TVSportsCardFocus()
    @State private var topRequest = 0
    @State private var showFinished = false
    @Namespace private var scope
    @Environment(\.resetFocus) private var resetFocus

    static let columns = 3
    static let margin: CGFloat = 80
    static let gap: CGFloat = 32
    static let sectionGap: CGFloat = 38
    static let headingGap: CGFloat = 22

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

    private func pickFeatured(from slate: Slate) -> SportsGame? {
        if !slate.live.isEmpty {
            return slate.live.max { lhs, rhs in
                liveRank(lhs) < liveRank(rhs)
            }
        }
        guard let firstDay = slate.days.first?.games, !firstDay.isEmpty else { return nil }
        return firstDay.max { lhs, rhs in
            upcomingRank(lhs) < upcomingRank(rhs)
        }
    }

    private func liveRank(_ game: SportsGame) -> (Int, Int, Int, Int, Int) {
        let followed = library.isFollowing(game) ? 1 : 0
        let ot = GameAlertRules.isOvertime(game) ? 1 : 0
        let close = GameAlertRules.isCloseLate(game) ? 1 : 0
        let margin = GameAlertRules.margin(of: game)
        let hasScore = (!game.isEvent && margin != nil) ? 1 : 0
        let closeness = margin.map { -$0 } ?? -999
        let tier: Int
        if followed == 1 && (ot == 1 || close == 1) { tier = 6 }
        else if ot == 1 { tier = 5 }
        else if close == 1 { tier = 4 }
        else if followed == 1 { tier = 3 }
        else if hasScore == 1 { tier = 2 }
        else { tier = 1 }
        let ranked = (game.awayRank != nil ? 1 : 0) + (game.homeRank != nil ? 1 : 0)
        return (tier, followed, closeness, ranked, game.isEvent ? 0 : 1)
    }

    private func upcomingRank(_ game: SportsGame) -> (Int, Int, Int, Double) {
        let followed = library.isFollowing(game) ? 1 : 0
        let ranked = (game.awayRank != nil ? 1 : 0) + (game.homeRank != nil ? 1 : 0)
        let hasNetwork = !game.broadcast.isEmpty ? 1 : 0
        return (followed, ranked, hasNetwork, -game.start.timeIntervalSince1970)
    }

    private var leagueStripEntries: [(league: SportsLeague, live: Int, total: Int)] {
        let hidden = SportsVisibility.hidden(hiddenLeaguesRaw)
        let all = library.games(for: nil).filter {
            !hidden.contains($0.league) && (!onlyFollowed || library.isFollowing($0))
        }
        var totalByLeague: [SportsLeague: Int] = [:]
        var liveByLeague: [SportsLeague: Int] = [:]
        for game in all {
            totalByLeague[game.league, default: 0] += 1
            if game.isLive { liveByLeague[game.league, default: 0] += 1 }
        }
        return SportsLeague.allCases
            .filter { !hidden.contains($0) }
            .map { ($0, liveByLeague[$0] ?? 0, totalByLeague[$0] ?? 0) }
            .sorted { lhs, rhs in
                if (lhs.live > 0) != (rhs.live > 0) { return lhs.live > 0 }
                if (lhs.total > 0) != (rhs.total > 0) { return lhs.total > 0 }
                return false
            }
    }

    var body: some View {
        let slate = Slate(onlyFollowed ? events.filter { library.isFollowing($0) } : events)
        let featured = multiviewTitle == nil ? pickFeatured(from: slate) : nil
        let remainingLive = featured.map { hero in slate.live.filter { $0.id != hero.id } } ?? slate.live
        let remainingDays: [(day: Date, games: [SportsGame])] = slate.days.compactMap { day, dayGames in
            let filtered = featured.map { hero in dayGames.filter { $0.id != hero.id } } ?? dayGames
            return filtered.isEmpty ? nil : (day, filtered)
        }
        let orderedGrid = remainingLive + remainingDays.flatMap(\.games)
        let positions = Dictionary(orderedGrid.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    masthead(slate).id("top")

                    controls
                        .prefersDefaultFocus(in: scope)
                        .focusSection()
                        .padding(.top, 22)

                    if let multiviewTitle {
                        multiviewBanner(multiviewTitle)
                            .padding(.top, Self.sectionGap)
                    }

                    if let scheduleErrorMessage, slate.all.isEmpty {
                        Label(scheduleErrorMessage, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                            .font(.inter(22, .medium)).foregroundStyle(LineupStyle.secondary)
                            .padding(.top, Self.sectionGap)
                    }

                    if let featured {
                        featuredHero(featured)
                            .focusSection()
                            .padding(.top, 28)
                    }

                    if !remainingLive.isEmpty {
                        section("On Now", isLiveSection: true,
                                detail: "\(slate.live.count) live", games: remainingLive, key: "live",
                                positions: positions)
                    }

                    ForEach(remainingDays, id: \.day) { day, games in
                        let today = Calendar.current.isDateInToday(day)
                        section(today ? "Up Next" : day.formatted(.dateTime.weekday(.wide)),
                                isLiveSection: false,
                                detail: day.formatted(.dateTime.month(.abbreviated).day()),
                                games: games, key: "day-\(Int(day.timeIntervalSinceReferenceDate))",
                                positions: positions, showsDay: false)
                    }

                    if !slate.finished.isEmpty {
                        finishedSection(slate.finished, basePosition: orderedGrid.count)
                    }

                    if slate.all.isEmpty { emptyState.padding(.top, Self.sectionGap) }
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, 20)
                .padding(.bottom, 84)
            }
            .scrollClipDisabled()
            .onChange(of: topRequest) { _, _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("top", anchor: .top) }
                resetFocus(in: scope)
            }
        }
        .focusScope(scope)
        .modifier(TVSportsBackAction(focus: cardFocus, returnToTop: { topRequest &+= 1 }))
    }

    // MARK: Header & Sport Rail

    private func masthead(_ slate: Slate) -> some View {
        let isLive = !slate.live.isEmpty
        return HStack(alignment: .center, spacing: 18) {
            if let league = selectedLeague {
                LeagueLogo(league: league, size: 54)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                    .font(.inter(17, .heavy)).tracking(1.6)
                    .foregroundStyle(LineupStyle.secondary)
                Text(selectedLeague.map(liveLeagueName) ?? "All Sports")
                    .font(.inter(50, .black)).tracking(-0.8).foregroundStyle(LineupStyle.text)
            }
            Spacer()
            HStack(spacing: 12) {
                Circle()
                    .fill(isLive ? LineupStyle.liveDot : LineupStyle.secondary.opacity(0.6))
                    .frame(width: 11, height: 11)
                    .shadow(color: isLive ? LineupStyle.liveDot.opacity(0.8) : .clear, radius: 6)
                Text(isLive
                     ? "\(slate.live.count) LIVE NOW"
                     : "\(slate.all.count) \(selectedLeague?.isRacing == true ? "EVENTS" : "GAMES")")
                    .font(.interDigits(18, .heavy)).tracking(1.2)
            }
            .foregroundStyle(isLive ? Color.white : LineupStyle.secondary)
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(isLive ? LineupStyle.liveDot.opacity(0.20) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isLive ? LineupStyle.liveDot.opacity(0.50) : Color.white.opacity(0.11), lineWidth: 1.2))
        }
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        let entries = leagueStripEntries
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                             action: {
                                 selectedLeague = nil
                                 soccerCompetition = nil
                             }) {
                    TVSportRailPill(
                        title: "All Sports",
                        symbol: "sportscourt.fill",
                        league: nil,
                        liveCount: events.filter(\.isLive).count,
                        selected: selectedLeague == nil
                    )
                }

                if !library.followedTeams.isEmpty {
                    TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                                 action: { onlyFollowed.toggle() }) {
                        TVSportRailPill(
                            title: "My Teams",
                            symbol: onlyFollowed ? "star.fill" : "star",
                            league: nil,
                            liveCount: 0,
                            selected: onlyFollowed,
                            tint: Color(red: 1.0, green: 0.80, blue: 0.25)
                        )
                    }
                    .accessibilityLabel(onlyFollowed ? "Showing My Teams" : "Showing all teams")
                }

                ForEach(entries, id: \.league) { entry in
                    TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                                 action: {
                                     if selectedLeague == entry.league {
                                         selectedLeague = nil
                                         soccerCompetition = nil
                                     } else {
                                         selectedLeague = entry.league
                                         if entry.league != .soccer { soccerCompetition = nil }
                                     }
                                 }) {
                        TVSportRailPill(
                            title: entry.league.shortName,
                            symbol: nil,
                            league: entry.league,
                            liveCount: entry.live,
                            selected: selectedLeague == entry.league
                        )
                    }
                }

                if selectedLeague == .soccer {
                    SoccerCompetitionFilter(selected: $soccerCompetition)
                }

                if MobileGameReplayPolicy.isVisible(myTeams: onlyFollowed, league: selectedLeague) {
                    TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false, action: onShowReplays) {
                        TVSportRailPill(
                            title: "Replays",
                            symbol: "clock.arrow.circlepath",
                            league: nil,
                            liveCount: 0,
                            selected: false
                        )
                    }
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
        }
        .scrollClipDisabled()
    }

    // MARK: Marquee Hero Stage

    private func featuredHero(_ game: SportsGame) -> some View {
        let isFollowed = !onlyFollowed && library.isFollowing(game)
        return TVSelectable(scale: 1.03, fillRadius: 30, drawsFocusChrome: false,
                            action: { onPlay(game) },
                            onFocusChange: { focused in
                                if focused { cardFocus.position = 0 }
                            }) {
            TVFeaturedGameHero(game: game, isFollowed: isFollowed)
        }
        .modifier(LiveGameMenu(game: game, isPrimary: false, onStartMultiview: { onStartMultiview(game) }))
    }

    // MARK: Finished Drawer & Banners

    @ViewBuilder
    private func finishedSection(_ games: [SportsGame], basePosition: Int) -> some View {
        HStack(spacing: 16) {
            TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                         action: { withAnimation(.easeOut(duration: 0.2)) { showFinished.toggle() } }) {
                TVSportRailPill(
                    title: "Final Scores (\(games.count))",
                    symbol: "flag.checkered",
                    league: nil,
                    liveCount: 0,
                    selected: showFinished,
                    trailingSymbol: showFinished ? "chevron.up" : "chevron.down"
                )
            }
            Spacer(minLength: 0)
        }
        .focusSection()
        .padding(.top, Self.sectionGap)

        if showFinished {
            ForEach(Row.rows(games, section: "final")) { row in
                HStack(alignment: .top, spacing: Self.gap) {
                    ForEach(Array(row.games.enumerated()), id: \.element.id) { index, game in
                        card(game, position: basePosition + index, showsDay: false)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    ForEach(row.games.count..<Self.columns, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                    }
                }
                .focusSection()
                .padding(.top, row.isFirst ? Self.headingGap : Self.gap)
            }
        }
    }

    private func multiviewBanner(_ title: String) -> some View {
        HStack(spacing: 24) {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 30, weight: .semibold))
                .foregroundStyle(LineupStyle.highlight)
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a second game").font(.inter(28, .bold)).foregroundStyle(LineupStyle.text)
                Text("Watching \(firstGame?.matchupLine ?? title) first")
                    .font(.inter(20, .medium)).foregroundStyle(LineupStyle.secondary).lineLimit(1)
            }
            Spacer()
            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: onCancelMultiview) {
                LiveChipLabel(symbol: "xmark", title: "Cancel")
            }
        }
        .padding(24)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .focusSection()
    }

    private var firstGame: SportsGame? {
        guard let multiviewPrimaryID else { return nil }
        return events.first { library.stream(for: $0)?.id == multiviewPrimaryID }
    }

    // MARK: Sections

    @ViewBuilder
    private func section(_ title: String, isLiveSection: Bool, detail: String, games: [SportsGame],
                         key: String, positions: [String: Int], showsDay: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Capsule()
                .fill(isLiveSection ? LineupStyle.liveStatus : LineupStyle.highlight)
                .frame(width: 5, height: 24)
            Text(title.uppercased())
                .font(.inter(24, .black)).tracking(1.6)
                .foregroundStyle(Color.white.opacity(0.92))
            Text(detail.uppercased())
                .font(.inter(16, .heavy)).tracking(0.8)
                .foregroundStyle(isLiveSection ? LineupStyle.liveStatus : LineupStyle.secondary)
                .padding(.horizontal, 14).padding(.vertical, 5)
                .background((isLiveSection ? LineupStyle.liveStatus : Color.white).opacity(0.10), in: Capsule())
        }
        .padding(.top, Self.sectionGap)

        ForEach(Row.rows(games, section: key)) { row in
            HStack(alignment: .top, spacing: Self.gap) {
                ForEach(row.games) { game in
                    card(game, position: positions[game.id] ?? 0, showsDay: showsDay)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                ForEach(row.games.count..<Self.columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                }
            }
            .focusSection()
            .padding(.top, row.isFirst ? Self.headingGap : Self.gap)
        }
    }

    private func card(_ game: SportsGame, position: Int, showsDay: Bool) -> some View {
        let isPrimary = multiviewPrimaryID != nil && library.stream(for: game)?.id == multiviewPrimaryID
        let isFollowed = !onlyFollowed && library.isFollowing(game)
        return TVSelectable(scale: LineupStyle.cardLift, fillRadius: TVGameCard.radius, drawsFocusChrome: false,
                            action: { onPlay(game) },
                            onFocusChange: { focused in
                                if focused { cardFocus.position = position }
                                else if cardFocus.position == position { cardFocus.position = nil }
                            }) {
            TVGameCard(game: game, showsDay: showsDay, isFirstOfMultiview: isPrimary, isFollowed: isFollowed).equatable()
        }
        .modifier(LiveGameMenu(game: game, isPrimary: isPrimary,
                               onStartMultiview: { onStartMultiview(game) }))
    }

    private var emptyState: some View {
        let title: String
        let detail: String
        if isScheduleLoading {
            title = "Games are loading…"
            detail = "The list fills in as each league answers."
        } else if onlyFollowed {
            title = "Nothing for your teams"
            detail = "None of the teams you follow are playing soon. Choose All Sports to see everything."
        } else if !isScheduleAvailable {
            title = "Schedule unavailable"
            detail = "Your channels are still in TV Guide."
        } else if let selectedLeague {
            title = "No \(liveLeagueName(selectedLeague)) games soon"
            detail = "Choose All Sports to see every league."
        } else {
            title = "No games scheduled"
            detail = "Your channels are still in TV Guide."
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.inter(34, .bold)).foregroundStyle(LineupStyle.text)
            Text(detail).font(.inter(22, .medium)).foregroundStyle(LineupStyle.secondary)
        }
        .padding(.top, 40)
    }
}

/// Horizontal sport rail pill. Under the remote it looks as a tab does in the
/// tab bar -- a light glass capsule with a white edge, its text and logo kept --
/// rather than turning solid white.
private struct TVSportRailPill: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let title: String
    let symbol: String?
    let league: SportsLeague?
    let liveCount: Int
    let selected: Bool
    var tint: Color = LineupStyle.highlight
    var trailingSymbol: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let league {
                LeagueLogo(league: league, size: 26)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(selected || focused ? tint : tint.opacity(0.9))
            }

            Text(title)
                .font(.inter(20, focused || selected ? .heavy : .semibold))
                .foregroundStyle(Color.white.opacity(focused || selected ? 0.98 : 0.84))
                .lineLimit(1)

            if liveCount > 0 {
                Circle()
                    .fill(LineupStyle.liveDot)
                    .frame(width: 8, height: 8)
            }

            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(focused ? 0.85 : 0.60))
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        // Focused, the tab bar's own look: the same fill and edge as a tab
        // under the remote.
        .background(
            focused
                ? Color.white.opacity(0.20)
                : (selected ? tint.opacity(0.24) : Color.white.opacity(0.08)),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                focused
                    ? Color.white.opacity(0.50)
                    : (selected ? tint.opacity(0.65) : Color.white.opacity(0.14)),
                lineWidth: focused ? 1.5 : (selected ? 1.6 : 1)
            )
        )
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: focused)
    }
}

/// Only the Back handler observes focus. Moving between cards must not
/// re-sort the schedule and rebuild every game's position.
@Observable private final class TVSportsCardFocus {
    var position: Int?
}

private struct TVSportsBackAction: ViewModifier {
    let focus: TVSportsCardFocus
    let returnToTop: () -> Void

    func body(content: Content) -> some View {
        content.onExitCommand(perform: (focus.position ?? 0) >= TVSportsBoard.columns ? returnToTop : nil)
    }
}

/// Crunch-time pill ("OT" / "CLOSE") powered by shared `GameAlertRules`.
private struct TVGameCrunchBadge: View {
    let game: SportsGame

    private var label: (text: String, tint: Color)? {
        guard game.isLive else { return nil }
        if GameAlertRules.isOvertime(game) {
            return ("OT", Color(red: 1.0, green: 0.72, blue: 0.16))
        }
        if GameAlertRules.isCloseLate(game) {
            return ("CLOSE", Color(red: 0.98, green: 0.30, blue: 0.30))
        }
        return nil
    }

    var body: some View {
        if let badge = label {
            Text(badge.text)
                .font(.inter(13, .black)).tracking(0.9)
                .foregroundStyle(badge.tint)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(badge.tint.opacity(0.22), in: Capsule())
                .overlay(Capsule().strokeBorder(badge.tint.opacity(0.55), lineWidth: 1))
                .fixedSize()
        }
    }
}

/// Full-width cinematic Stadium Glass marquee banner at the top of the tvOS Sports tab.
private struct TVFeaturedGameHero: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let game: SportsGame
    var isFollowed = false

    private var showsScore: Bool { game.isLive || game.state == "post" }

    private var scoreLead: (away: Double, home: Double) {
        guard showsScore,
              let away = Int(game.awayScore.trimmingCharacters(in: .whitespaces)),
              let home = Int(game.homeScore.trimmingCharacters(in: .whitespaces)),
              away != home else { return (1.0, 1.0) }
        return away > home ? (1.0, 0.44) : (0.44, 1.0)
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        VStack(spacing: 18) {
            // Top Broadcast Bar
            HStack(spacing: 12) {
                SportsMark(league: game.league, competition: game.competition, size: 30)
                Text((game.competition?.name ?? liveLeagueName(game.league)).uppercased())
                    .font(.inter(16, .heavy)).tracking(1.4)
                    .foregroundStyle(Color.white.opacity(0.84))

                TVGameCrunchBadge(game: game)

                if isFollowed {
                    HStack(spacing: 5) {
                        Image(systemName: "star.fill").font(.system(size: 12, weight: .bold))
                        Text("MY TEAM").font(.inter(13, .heavy)).tracking(0.8)
                    }
                    .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Color(red: 1.0, green: 0.80, blue: 0.25).opacity(0.18), in: Capsule())
                } else {
                    Text(game.isLive ? "MARQUEE LIVE" : "FEATURED MATCHUP")
                        .font(.inter(13, .heavy)).tracking(1.0)
                        .foregroundStyle(Color.white.opacity(0.72))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }

                Spacer()

                if !game.broadcast.isEmpty {
                    Text(game.broadcast.uppercased())
                        .font(.inter(15, .heavy)).tracking(0.8)
                        .foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.black.opacity(0.36), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        .lineLimit(1)
                }

                if game.isLive {
                    HStack(spacing: 8) {
                        Circle().fill(LineupStyle.liveDot).frame(width: 9, height: 9)
                        Text(game.status.isEmpty ? "LIVE" : game.status)
                            .font(.inter(16, .heavy))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LineupStyle.liveStatus)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Color.black.opacity(0.42), in: Capsule())
                    .overlay(Capsule().strokeBorder(LineupStyle.liveStatus.opacity(0.45), lineWidth: 1))
                } else {
                    Text(game.startLabel)
                        .font(.interDigits(17, .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(Color.black.opacity(0.36), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                }
            }

            // Center Monumental Duel Arena
            if game.isEvent {
                HStack(spacing: 28) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [awayColor.opacity(0.42), .clear],
                                    center: .center,
                                    startRadius: 8,
                                    endRadius: 64
                                )
                            )
                            .frame(width: 128, height: 128)
                        LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 84)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(game.eventName ?? game.matchupLine)
                            .font(.inter(38, .black))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let session = game.race?.title {
                            Text(session).font(.inter(22, .bold)).foregroundStyle(LineupStyle.highlight)
                        }
                        if let place = game.placeLine {
                            Text(place).font(.inter(18, .medium)).foregroundStyle(Color.white.opacity(0.68))
                        }
                    }
                    Spacer()
                    ctaPill
                }
                .padding(.vertical, 8)
            } else {
                HStack(alignment: .center, spacing: 24) {
                    heroTeam(
                        name: game.awayTeam,
                        logo: game.awayLogo,
                        rank: game.awayRank,
                        record: game.awayRecord,
                        tint: awayColor,
                        opacity: scoreLead.away,
                        alignment: .trailing
                    )

                    VStack(spacing: 12) {
                        if showsScore {
                            if let sets = game.tennis {
                                VStack(spacing: 6) {
                                    TennisSetColumns(score: sets, isAway: true, size: 26)
                                    TennisSetColumns(score: sets, isAway: false, size: 26)
                                }
                            } else {
                                HStack(spacing: 18) {
                                    Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                        .font(.interDigits(62, .black))
                                        .foregroundStyle(Color.white.opacity(scoreLead.away))
                                    Text("–")
                                        .font(.inter(32, .bold))
                                        .foregroundStyle(Color.white.opacity(0.28))
                                    Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                        .font(.interDigits(62, .black))
                                        .foregroundStyle(Color.white.opacity(scoreLead.home))
                                }
                            }
                        } else {
                            Text(game.sidesWord == "vs" ? "VS" : "@")
                                .font(.inter(24, .black)).tracking(2)
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 68, height: 68)
                                .background(Color.black.opacity(0.32), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1.2))
                        }

                        ctaPill

                        if let place = game.soccer?.detail ?? game.placeLine {
                            Text(place)
                                .font(.inter(15, .medium))
                                .foregroundStyle(Color.white.opacity(0.58))
                                .lineLimit(1)
                        }
                    }
                    .frame(minWidth: 260)

                    heroTeam(
                        name: game.homeTeam,
                        logo: game.homeLogo,
                        rank: game.homeRank,
                        record: game.homeRecord,
                        tint: homeColor,
                        opacity: scoreLead.home,
                        alignment: .leading
                    )
                }
            }
        }
        .padding(.horizontal, 36).padding(.top, 26).padding(.bottom, 28)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                shape.fill(Color(red: 0.06, green: 0.065, blue: 0.085))
                shape.fill(
                    LinearGradient(
                        colors: [awayColor.opacity(focused ? 0.44 : 0.34), homeColor.opacity(focused ? 0.44 : 0.34)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                if !game.isEvent {
                    Color.clear
                        .overlay {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 220, tight: true)
                                    .opacity(0.10)
                                    .offset(x: -44, y: 12)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 220, tight: true)
                                    .opacity(0.10)
                                    .offset(x: 44, y: 12)
                            }
                        }
                        .allowsHitTesting(false)
                }
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color.white.opacity(focused ? 0.14 : 0.09), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 84)
                    Spacer(minLength: 0)
                }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        stops: [
                            .init(color: awayColor.opacity(0.95), location: 0),
                            .init(color: awayColor.opacity(0.75), location: 0.47),
                            .init(color: homeColor.opacity(0.75), location: 0.53),
                            .init(color: homeColor.opacity(0.95), location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 4)
                }
            }
            .clipShape(shape)
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: focused
                        ? [Color.white.opacity(0.98), Color.white.opacity(0.76), Color.white.opacity(0.46)]
                        : [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: focused ? 3.5 : 1.2
            )
        )
        .shadow(color: focused ? Color.white.opacity(0.24) : .clear, radius: focused ? 16 : 0)
        .contentShape(shape)
        .animation(.easeOut(duration: 0.14), value: focused)
        .accessibilityElement(children: .combine)
    }

    private var ctaPill: some View {
        HStack(spacing: 8) {
            Image(systemName: game.isLive ? "play.fill" : "calendar.badge.clock")
                .font(.system(size: 14, weight: .bold))
            Text(game.isLive ? "Watch Live" : "Pregame")
                .font(.inter(17, .heavy))
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 22).padding(.vertical, 10)
        // With the card under the remote, the tab bar's focused look: glass
        // and a white edge rather than solid white.
        .background(Color.white.opacity(focused ? 0.20 : 0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0.50 : 0.24), lineWidth: focused ? 1.5 : 1))
    }

    private func heroTeam(name: String, logo: String, rank: Int?, record: String?,
                          tint: Color, opacity: Double, alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 22) {
            if alignment == .leading {
                crest(logo: logo, name: name, tint: tint)
            }
            VStack(alignment: alignment, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let rank, alignment == .leading {
                        Text("#\(rank)").font(.interDigits(18, .heavy)).foregroundStyle(LineupStyle.secondary)
                    }
                    Text(name)
                        .font(.inter(30, opacity >= 0.99 ? .heavy : .bold))
                        .foregroundStyle(Color.white.opacity(opacity))
                        .lineLimit(2)
                        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
                    if let rank, alignment == .trailing {
                        Text("#\(rank)").font(.interDigits(18, .heavy)).foregroundStyle(LineupStyle.secondary)
                    }
                }
                if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                    Text(record)
                        .font(.interDigits(18, .semibold))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
            }
            if alignment == .trailing {
                crest(logo: logo, name: name, tint: tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func crest(logo: String, name: String, tint: Color) -> some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [tint.opacity(0.42), .clear],
                        center: .center,
                        startRadius: 8,
                        endRadius: 60
                    )
                )
                .frame(width: 118, height: 118)
            TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 88, tight: true)
        }
    }
}

/// Modern Head-to-Head Broadcast Duel card for the tvOS Sports grid:
/// dual team-color gradient wash, ghosted corner crests, broadcast header bar,
/// centered logo & score duel, and split team-color lower-third ribbon.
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

    static let radius: CGFloat = 26

    private var showsScore: Bool { game.isLive || game.state == "post" }

    private var scoreLead: (away: Double, home: Double) {
        guard showsScore,
              let away = Int(game.awayScore.trimmingCharacters(in: .whitespaces)),
              let home = Int(game.homeScore.trimmingCharacters(in: .whitespaces)),
              away != home else { return (0.96, 0.96) }
        return away > home ? (1.0, 0.46) : (0.46, 1.0)
    }

    private var primaryNetwork: String? {
        let first = game.broadcast.split(separator: ",").first.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first, !first.isEmpty else { return nil }
        return first
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)

        VStack(spacing: 16) {
            // Top Broadcast Meta Strip
            HStack(spacing: 8) {
                SportsMark(league: game.league, competition: game.competition, size: 24)
                Text((game.competition?.name ?? game.league.shortName).uppercased())
                    .font(.inter(13.5, .heavy)).tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)

                TVGameCrunchBadge(game: game)

                if isFirstOfMultiview {
                    Text("1ST").font(.inter(12, .black)).tracking(0.8)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(LineupStyle.highlight, in: Capsule())
                        .foregroundStyle(LineupStyle.onHighlight)
                } else if isFollowed {
                    Image(systemName: "star.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.22))
                }

                Spacer(minLength: 6)

                if let network = primaryNetwork {
                    Text(network.uppercased())
                        .font(.inter(12.5, .heavy)).tracking(0.5)
                        .foregroundStyle(Color.white.opacity(0.84))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.black.opacity(0.34), in: Capsule())
                        .lineLimit(1)
                }

                if game.isLive {
                    HStack(spacing: 6) {
                        Circle().fill(LineupStyle.liveDot).frame(width: 8, height: 8)
                        Text(game.status.isEmpty ? "LIVE" : game.status)
                            .font(.inter(14, .heavy)).lineLimit(1)
                    }
                    .foregroundStyle(LineupStyle.liveStatus)
                    .padding(.horizontal, 11).padding(.vertical, 4)
                    .background(Color.black.opacity(0.42), in: Capsule())
                    .overlay(Capsule().strokeBorder(LineupStyle.liveStatus.opacity(0.38), lineWidth: 0.9))
                } else if game.state == "post" {
                    Text(game.status.isEmpty ? "FINAL" : game.status.uppercased())
                        .font(.inter(13.5, .heavy)).tracking(0.5)
                        .foregroundStyle(Color.white.opacity(0.60))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: Capsule())
                } else {
                    Text(showsDay ? game.startLabel : game.start.formatted(.dateTime.hour().minute()))
                        .font(.interDigits(14.5, .bold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 11).padding(.vertical, 4)
                        .background(Color.black.opacity(0.34), in: Capsule())
                }
            }

            // Main Duel Arena
            if game.isEvent {
                HStack(spacing: 18) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [awayColor.opacity(0.38), .clear],
                                    center: .center,
                                    startRadius: 4,
                                    endRadius: 40
                                )
                            )
                            .frame(width: 80, height: 80)
                        LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 54)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(game.eventName ?? game.matchupLine)
                            .font(.inter(23, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let session = game.race?.title {
                            Text(session).font(.inter(17, .bold)).foregroundStyle(LineupStyle.highlight)
                        }
                        if let place = game.placeLine {
                            Text(place).font(.inter(15)).foregroundStyle(LineupStyle.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    duelSide(
                        name: game.awayTeam,
                        logo: game.awayLogo,
                        rank: game.awayRank,
                        record: game.awayRecord,
                        tint: awayColor,
                        opacity: scoreLead.away
                    )

                    VStack(spacing: 4) {
                        if showsScore, let sets = game.tennis {
                            TennisSetColumns(score: sets, isAway: true, size: 20)
                            TennisSetColumns(score: sets, isAway: false, size: 20)
                        } else if showsScore {
                            HStack(spacing: 8) {
                                Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                    .font(.interDigits(36, scoreLead.away >= 0.99 ? .black : .bold))
                                    .foregroundStyle(Color.white.opacity(scoreLead.away))
                                Text("–")
                                    .font(.inter(20, .bold))
                                    .foregroundStyle(Color.white.opacity(0.28))
                                Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                    .font(.interDigits(36, scoreLead.home >= 0.99 ? .black : .bold))
                                    .foregroundStyle(Color.white.opacity(scoreLead.home))
                            }
                            .minimumScaleFactor(0.75)
                            .lineLimit(1)
                        } else {
                            Text(game.sidesWord == "vs" ? "VS" : "@")
                                .font(.inter(16, .black)).tracking(1.1)
                                .foregroundStyle(Color.white.opacity(0.78))
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.30), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        }

                        if let place = game.soccer?.detail ?? game.placeLine {
                            Text(place)
                                .font(.inter(13, .medium))
                                .foregroundStyle(Color.white.opacity(0.52))
                                .lineLimit(1)
                                .frame(maxWidth: 140)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    duelSide(
                        name: game.homeTeam,
                        logo: game.homeLogo,
                        rank: game.homeRank,
                        record: game.homeRecord,
                        tint: homeColor,
                        opacity: scoreLead.home
                    )
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
        }
        .foregroundStyle(LineupStyle.text.opacity(0.94))
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 20)
        .frame(maxWidth: .infinity, minHeight: 222, alignment: .topLeading)
        .background {
            ZStack {
                shape.fill(Color(red: 0.068, green: 0.072, blue: 0.092))
                // Signature dual team-color gradient colliding cleanly across the card
                shape.fill(
                    LinearGradient(
                        colors: [awayColor.opacity(focused ? 0.40 : 0.28), homeColor.opacity(focused ? 0.40 : 0.28)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                // Ghosted corner watermark crests reusing the exact cached 56pt crest
                // scaled up so there is zero extra image decode while scrolling.
                if !game.isEvent {
                    Color.clear
                        .overlay {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 56, tight: true)
                                    .scaleEffect(2.25)
                                    .opacity(focused ? 0.12 : 0.08)
                                    .offset(x: -20, y: 10)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 56, tight: true)
                                    .scaleEffect(2.25)
                                    .opacity(focused ? 0.12 : 0.08)
                                    .offset(x: 20, y: 10)
                            }
                        }
                        .allowsHitTesting(false)
                }
                // Subtle top specular glass sheen
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color.white.opacity(focused ? 0.14 : 0.07), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 54)
                    Spacer(minLength: 0)
                }
                // Split team-color bottom broadcast ribbon
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        stops: [
                            .init(color: awayColor.opacity(0.90), location: 0),
                            .init(color: awayColor.opacity(0.68), location: 0.46),
                            .init(color: homeColor.opacity(0.68), location: 0.54),
                            .init(color: homeColor.opacity(0.90), location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 3.5)
                }
            }
            .clipShape(shape)
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: focused
                        ? [Color.white.opacity(0.96), Color.white.opacity(0.74), Color.white.opacity(0.46)]
                        : [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: focused ? 3 : 1
            )
        )
        .shadow(color: focused ? Color.white.opacity(0.22) : .clear, radius: focused ? 14 : 0)
        .contentShape(shape)
        .animation(.easeOut(duration: 0.14), value: focused)
        .accessibilityElement(children: .combine)
        .accessibilityHint(game.isUpcoming ? "Open pregame details, or hold for more" : "Watch, or hold for more")
    }

    private func duelSide(name: String, logo: String, rank: Int?, record: String?,
                          tint: Color, opacity: Double) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.38), .clear],
                            center: .center,
                            startRadius: 4,
                            endRadius: 38
                        )
                    )
                    .frame(width: 74, height: 74)
                TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 56, tight: true)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let rank {
                    Text("\(rank)").font(.interDigits(14, .heavy)).foregroundStyle(LineupStyle.secondary)
                }
                Text(name)
                    .font(.inter(19, opacity >= 0.99 ? .heavy : .semibold))
                    .foregroundStyle(Color.white.opacity(opacity))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.82)
            }

            if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                Text(record)
                    .font(.interDigits(14, .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
