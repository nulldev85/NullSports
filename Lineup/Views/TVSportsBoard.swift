#if os(tvOS)
import SwiftUI

/// The Sports tab on the television, laid out as the phone lays it out: a
/// line saying what is on, the sport and My Teams, then every game as a card
/// in sections -- on now, then each day ahead. Select plays a game full
/// screen; hold Select for its channels, reminders, team pages and the rest.
///
/// Nothing moves on this screen but focus. There is no picture behind it, no
/// colour following the remote and no crawl along the bottom: each card
/// carries its own teams' colours, and the screen stays still and quick to
/// move around however many games are on.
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

    /// The game under the remote, as an index into the cards on screen: Back
    /// goes to the top from anywhere below the first row.
    @State private var cardFocus = TVSportsCardFocus()
    @State private var topRequest = 0
    @State private var showFinished = false
    @Namespace private var scope
    @Environment(\.resetFocus) private var resetFocus

    static let columns = 3
    static let margin: CGFloat = 80
    static let gap: CGFloat = 36
    /// Between the head of the screen and each section, and between a
    /// section's heading and its first line of cards.
    static let sectionGap: CGFloat = 44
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

        /// Best live game to spotlight at the top of the Sports tab.
        func featured(isFollowing: (SportsGame) -> Bool) -> SportsGame? {
            guard !live.isEmpty else { return nil }
            return live.max { lhs, rhs in
                featureScore(lhs, followed: isFollowing(lhs)) < featureScore(rhs, followed: isFollowing(rhs))
            }
        }

        private func featureScore(_ game: SportsGame, followed: Bool) -> Int {
            var score = 0
            if followed { score += 100 }
            if GameAlertRules.isOvertime(game) { score += 60 }
            if GameAlertRules.isCloseLate(game) { score += 45 }
            if !game.isEvent { score += 10 }
            return score
        }
    }

    /// One line of cards.
    ///
    /// The cards were a grid inside each section, and a section was one item
    /// of the list: every card in it was made the moment its section came
    /// near the screen. A Saturday of college basketball is a hundred and
    /// fifty games in one section, each with two crests to fetch and draw,
    /// all made at once on opening the tab and looked over again with every
    /// refresh of the scores. A line of three is an item of the list itself,
    /// so only the lines on screen exist.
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

    var body: some View {
        let slate = Slate(onlyFollowed ? events.filter { library.isFollowing($0) } : events)
        let positions = Dictionary(slate.ordered.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // No spacing of the list's own: a section's heading and its
                // lines of cards are items side by side here, and each
                // brings the room above it.
                LazyVStack(alignment: .leading, spacing: 0) {
                    masthead(slate).id("top")
                    controls
                        .prefersDefaultFocus(in: scope)
                        .focusSection()
                        .padding(.top, Self.sectionGap)
                    if let multiviewTitle { multiviewBanner(multiviewTitle).padding(.top, Self.sectionGap) }
                    if multiviewTitle == nil, let hero = slate.featured(isFollowing: { library.isFollowing($0) }) {
                        featuredHero(hero)
                            .focusSection()
                            .padding(.top, Self.sectionGap)
                    }
                    if let scheduleErrorMessage, slate.all.isEmpty {
                        Label(scheduleErrorMessage, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                            .font(.inter(22, .medium)).foregroundStyle(LineupStyle.secondary)
                            .padding(.top, Self.sectionGap)
                    }
                    if !slate.live.isEmpty {
                        section("On Now", symbol: "dot.radiowaves.left.and.right",
                                detail: "\(slate.live.count) live", games: slate.live, key: "live",
                                positions: positions)
                    }
                    ForEach(slate.days, id: \.day) { day, games in
                        let today = Calendar.current.isDateInToday(day)
                        section(today ? "Up Next" : day.formatted(.dateTime.weekday(.wide)),
                                symbol: today ? "clock" : "calendar",
                                detail: day.formatted(.dateTime.month(.abbreviated).day()),
                                games: games, key: "day-\(Int(day.timeIntervalSinceReferenceDate))",
                                positions: positions, showsDay: false)
                    }
                    if !slate.finished.isEmpty {
                        finishedSection(slate.finished, basePosition: slate.ordered.count)
                    }
                    if slate.all.isEmpty { emptyState.padding(.top, Self.sectionGap) }
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, 20)
                .padding(.bottom, 80)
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

    // MARK: Header

    private func masthead(_ slate: Slate) -> some View {
        let isLive = !slate.live.isEmpty
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.inter(22, .semibold)).tracking(0.3)
                    .foregroundStyle(LineupStyle.secondary)
                Text(selectedLeague.map(liveLeagueName) ?? "All Sports")
                    .font(.inter(52, .heavy)).tracking(-0.5).foregroundStyle(LineupStyle.text)
            }
            Spacer()
            HStack(spacing: 11) {
                Circle()
                    .fill(isLive ? LineupStyle.liveDot : LineupStyle.secondary.opacity(0.6))
                    .frame(width: 11, height: 11)
                Text(isLive
                     ? "\(slate.live.count) LIVE NOW"
                     : "\(slate.all.count) \(selectedLeague?.isRacing == true ? "EVENTS" : "GAMES")")
                    .font(.interDigits(19, .heavy)).tracking(1.1)
            }
            .foregroundStyle(isLive ? Color.white : LineupStyle.secondary)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(isLive ? LineupStyle.liveDot.opacity(0.18) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isLive ? LineupStyle.liveDot.opacity(0.45) : Color.white.opacity(0.10), lineWidth: 1.2))
        }
        .accessibilityElement(children: .combine)
    }

    private func featuredHero(_ game: SportsGame) -> some View {
        let isPrimary = multiviewPrimaryID != nil && library.stream(for: game)?.id == multiviewPrimaryID
        let isFollowed = !onlyFollowed && library.isFollowing(game)
        return TVSelectable(scale: 1.02, fillRadius: 28, drawsFocusChrome: false,
                            action: { onPlay(game) },
                            onFocusChange: { focused in
                                if focused { cardFocus.position = 0 }
                            }) {
            TVFeaturedGameHero(game: game, isFollowed: isFollowed)
        }
        .modifier(LiveGameMenu(game: game, isPrimary: isPrimary,
                               onStartMultiview: { onStartMultiview(game) }))
    }

    @ViewBuilder
    private func finishedSection(_ games: [SportsGame], basePosition: Int) -> some View {
        HStack(spacing: 16) {
            TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                         action: { withAnimation(.easeOut(duration: 0.2)) { showFinished.toggle() } }) {
                HStack(spacing: 12) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(LineupStyle.secondary)
                    Text("FINAL SCORES")
                        .font(.inter(20, .heavy)).tracking(1.1)
                        .foregroundStyle(LineupStyle.text.opacity(0.9))
                    Text("\(games.count)")
                        .font(.interDigits(17, .heavy))
                        .foregroundStyle(LineupStyle.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    Image(systemName: showFinished ? "chevron.up" : "chevron.down")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(LineupStyle.secondary)
                }
                .padding(.horizontal, 24).frame(height: 54)
                .background(LineupPanelStyle.fill, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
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

    private var controls: some View {
        HStack(spacing: 20) {
            LiveLeagueFilter(selectedLeague: $selectedLeague)
            if selectedLeague == .soccer { SoccerCompetitionFilter(selected: $soccerCompetition) }
            if !library.followedTeams.isEmpty {
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false,
                             action: { onlyFollowed.toggle() }) {
                    LiveChipLabel(symbol: onlyFollowed ? "star.fill" : "star",
                                  title: onlyFollowed ? "My Teams" : "All Teams")
                }
                .accessibilityLabel(onlyFollowed ? "Showing My Teams" : "Showing all teams")
            }
            if MobileGameReplayPolicy.isVisible(myTeams: onlyFollowed, league: selectedLeague) {
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: onShowReplays) {
                    LiveChipLabel(symbol: "clock.arrow.circlepath", title: "Game Replays")
                }
            }
            Spacer(minLength: 0)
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

    /// A section's heading, then its cards three to a line: each an item of
    /// the list, so a line is made as it nears the screen and no sooner.
    @ViewBuilder
    private func section(_ title: String, symbol: String, detail: String, games: [SportsGame],
                         key: String, positions: [String: Int], showsDay: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LineupStyle.highlight)
            Text(title.uppercased()).font(.inter(24, .heavy)).tracking(1.4)
                .foregroundStyle(LineupStyle.text.opacity(0.86))
            Text(detail).font(.inter(20, .medium)).foregroundStyle(LineupStyle.secondary)
        }
        .padding(.top, Self.sectionGap)
        ForEach(Row.rows(games, section: key)) { row in
            HStack(alignment: .top, spacing: Self.gap) {
                ForEach(row.games) { game in
                    card(game, position: positions[game.id] ?? 0, showsDay: showsDay)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                // A short last line keeps its cards the width of the rest.
                ForEach(row.games.count..<Self.columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                }
            }
            // The whole line takes the remote, so Down from the third
            // column still lands on a last line of one.
            .focusSection()
            .padding(.top, row.isFirst ? Self.headingGap : Self.gap)
        }
    }

    private func card(_ game: SportsGame, position: Int, showsDay: Bool) -> some View {
        let isPrimary = multiviewPrimaryID != nil && library.stream(for: game)?.id == multiviewPrimaryID
        let isFollowed = !onlyFollowed && library.isFollowing(game)
        return TVSelectable(scale: 1.04, fillRadius: TVGameCard.radius, drawsFocusChrome: false,
                            action: { onPlay(game) },
                            onFocusChange: { focused in
                                if focused { cardFocus.position = position }
                                else if cardFocus.position == position { cardFocus.position = nil }
                            }) {
            // Drawn again only when its game changes: a refresh of the
            // scores leaves every card whose game did not move alone.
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
            detail = "None of the teams you follow are playing soon. Choose All Teams to see everything."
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
                .background(badge.tint.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(badge.tint.opacity(0.45), lineWidth: 1))
                .fixedSize()
        }
    }
}

/// Spotlight banner for the top live game on Apple TV.
private struct TVFeaturedGameHero: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let game: SportsGame
    let isFollowed: Bool

    private var scoreLead: (away: Double, home: Double) {
        guard let away = Int(game.awayScore.trimmingCharacters(in: .whitespaces)),
              let home = Int(game.homeScore.trimmingCharacters(in: .whitespaces)),
              away != home else { return (1, 1) }
        return away > home ? (1, 0.56) : (0.56, 1)
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)

        HStack(alignment: .center, spacing: 36) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Circle().fill(LineupStyle.liveDot).frame(width: 9, height: 9)
                        Text("FEATURED LIVE")
                            .font(.inter(14, .black)).tracking(1.1)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(LineupStyle.liveDot.opacity(0.24), in: Capsule())
                    .overlay(Capsule().strokeBorder(LineupStyle.liveDot.opacity(0.5), lineWidth: 1))

                    TVGameCrunchBadge(game: game)

                    if isFollowed {
                        HStack(spacing: 6) {
                            Image(systemName: "star.fill").font(.system(size: 13, weight: .bold))
                            Text("MY TEAM").font(.inter(13, .heavy)).tracking(0.8)
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.22))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Color(red: 1.0, green: 0.80, blue: 0.22).opacity(0.16), in: Capsule())
                    }

                    SportsMark(league: game.league, competition: game.competition, size: 30)

                    if !game.broadcast.isEmpty {
                        Text(game.broadcast.uppercased())
                            .font(.inter(13, .heavy)).tracking(0.6)
                            .foregroundStyle(Color.white.opacity(0.82))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                }

                if game.isEvent {
                    HStack(spacing: 18) {
                        LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 58)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(game.eventName ?? game.matchupLine)
                                .font(.inter(36, .heavy)).foregroundStyle(.white).lineLimit(1)
                            if let place = game.placeLine {
                                Text(place).font(.inter(19, .medium)).foregroundStyle(Color.white.opacity(0.68)).lineLimit(1)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 34) {
                        heroTeam(name: game.awayTeam, logo: game.awayLogo, rank: game.awayRank,
                                 record: game.awayRecord, score: game.awayScore, opacity: scoreLead.away)
                        Text(game.sidesSymbol.uppercased())
                            .font(.inter(18, .black))
                            .foregroundStyle(Color.white.opacity(0.36))
                        heroTeam(name: game.homeTeam, logo: game.homeLogo, rank: game.homeRank,
                                 record: game.homeRecord, score: game.homeScore, opacity: scoreLead.home)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 14) {
                Text(game.status.isEmpty ? "Live Now" : game.status)
                    .font(.interDigits(24, .bold))
                    .foregroundStyle(LineupStyle.liveStatus)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Image(systemName: "play.fill").font(.system(size: 16, weight: .bold))
                    Text("Watch Live").font(.inter(20, .bold))
                }
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal, 26).frame(height: 52)
                .background(focused ? Color.white : Color.white.opacity(0.16), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0 : 0.22), lineWidth: 1))
            }
        }
        .padding(.horizontal, 36).padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [awayColor.opacity(focused ? 0.42 : 0.28), homeColor.opacity(focused ? 0.42 : 0.28)],
                startPoint: .leading, endPoint: .trailing
            ),
            in: shape
        )
        .background(LineupPanelStyle.fill, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(focused ? 0.62 : 0.12), lineWidth: focused ? 2.2 : 1))
        .contentShape(shape)
        .animation(.easeOut(duration: 0.14), value: focused)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Featured live game, \(game.matchupLine), \(game.status)")
    }

    private func heroTeam(name: String, logo: String, rank: Int?, record: String?, score: String,
                          opacity: Double) -> some View {
        HStack(spacing: 14) {
            TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 54, tight: true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let rank { Text("\(rank)").font(.interDigits(17, .bold)).foregroundStyle(Color.white.opacity(0.55)) }
                    Text(name).font(.inter(26, .bold)).foregroundStyle(Color.white.opacity(opacity)).lineLimit(1)
                }
                if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                    Text(record).font(.interDigits(16, .medium)).foregroundStyle(Color.white.opacity(0.54))
                }
            }
            if !score.isEmpty {
                Text(score)
                    .font(.interDigits(40, .heavy))
                    .foregroundStyle(Color.white.opacity(opacity))
                    .padding(.leading, 8)
            }
        }
    }
}

/// One game, the phone's card at the television's size: the two sides with
/// their crests, records and the score once it is on; the league, the clock
/// or the start, and who is showing it. The teams' own colours run across it.
struct TVGameCard: View, Equatable {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let game: SportsGame
    var showsDay = false
    var isFirstOfMultiview = false
    var isFollowed = false

    /// What the card is drawn from. Focus comes through the environment and
    /// redraws it regardless.
    nonisolated static func == (lhs: TVGameCard, rhs: TVGameCard) -> Bool {
        lhs.game == rhs.game && lhs.showsDay == rhs.showsDay
            && lhs.isFirstOfMultiview == rhs.isFirstOfMultiview
            && lhs.isFollowed == rhs.isFollowed
    }

    static let radius: CGFloat = 24

    private var showsScore: Bool { game.isLive || game.state == "post" }

    private var scoreLead: (away: Double, home: Double) {
        guard showsScore,
              let away = Int(game.awayScore.trimmingCharacters(in: .whitespaces)),
              let home = Int(game.homeScore.trimmingCharacters(in: .whitespaces)),
              away != home else { return (0.94, 0.94) }
        return away > home ? (1.0, 0.54) : (0.54, 1.0)
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                if game.isEvent { event } else { matchup }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(Color.white.opacity(0.11))
                .frame(width: 1)
                .padding(.vertical, 6)

            status.frame(width: 146, alignment: .leading)
        }
        .foregroundStyle(LineupStyle.text.opacity(0.92))
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(maxWidth: .infinity, minHeight: 194, alignment: .topLeading)
        .background(LinearGradient(colors: [awayColor.opacity(focused ? 0.36 : 0.22),
                                            homeColor.opacity(focused ? 0.36 : 0.22)],
                                   startPoint: .leading, endPoint: .trailing), in: shape)
        .background(LineupPanelStyle.fill, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(focused ? 0.58 : 0.08), lineWidth: focused ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if isFirstOfMultiview {
                Text("FIRST GAME").font(.inter(14, .heavy)).tracking(1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(LineupStyle.highlight, in: Capsule())
                    .foregroundStyle(LineupStyle.onHighlight)
                    .padding(14)
            } else if isFollowed {
                Image(systemName: "star.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.22))
                    .padding(8)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .padding(12)
            }
        }
        .contentShape(shape)
        .animation(.easeOut(duration: 0.12), value: focused)
        .accessibilityElement(children: .combine)
        .accessibilityHint(game.isUpcoming ? "Open pregame details, or hold for more" : "Watch, or hold for more")
    }

    @ViewBuilder private var matchup: some View {
        if let competition = game.competition {
            Text(competition.name.uppercased()).font(.inter(14, .bold)).tracking(0.6)
                .foregroundStyle(LineupStyle.secondary).lineLimit(1)
        }
        team(game.awayTeam, logo: game.awayLogo, rank: game.awayRank, record: game.awayRecord,
             score: game.awayScore, isAway: true, opacity: scoreLead.away)
        team(game.homeTeam, logo: game.homeLogo, rank: game.homeRank, record: game.homeRecord,
             score: game.homeScore, isAway: false, opacity: scoreLead.home)
        if let place = game.soccer?.detail ?? game.placeLine {
            Text(place).font(.inter(16)).foregroundStyle(LineupStyle.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private var event: some View {
        HStack(spacing: 14) {
            LeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 44)
            Text(game.eventName ?? game.matchupLine).font(.inter(25, .semibold)).lineLimit(2)
        }
        if let session = game.race?.title {
            Text(session).font(.inter(19, .bold)).foregroundStyle(LineupStyle.highlight)
        }
        if let place = game.placeLine {
            Text(place).font(.inter(16)).foregroundStyle(LineupStyle.secondary).lineLimit(1)
        }
    }

    private func team(_ name: String, logo: String, rank: Int?, record: String?, score: String,
                      isAway: Bool, opacity: Double) -> some View {
        HStack(spacing: 14) {
            TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 42, tight: true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let rank { Text("\(rank)").font(.interDigits(15, .bold)).foregroundStyle(LineupStyle.secondary) }
                    Text(name)
                        .font(.inter(23, opacity >= 0.99 ? .bold : .semibold))
                        .foregroundStyle(Color.white.opacity(opacity))
                        .lineLimit(1)
                }
                if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                    Text(record).font(.interDigits(15)).foregroundStyle(LineupStyle.secondary)
                }
            }
            Spacer(minLength: 6)
            if showsScore, let sets = game.tennis {
                TennisSetColumns(score: sets, isAway: isAway, size: 22)
            } else if showsScore {
                Text(score)
                    .font(.interDigits(33, opacity >= 0.99 ? .heavy : .bold))
                    .foregroundStyle(Color.white.opacity(opacity))
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                SportsMark(league: game.league, competition: game.competition, size: 32)
                TVGameCrunchBadge(game: game)
            }
            if game.isLive {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // Still: a breathing dot is a frame drawn for every live
                    // game on screen, all the time.
                    Circle().fill(LineupStyle.liveDot).frame(width: 9, height: 9)
                    Text(game.status.isEmpty ? "Live" : game.status)
                        .font(.inter(17, .bold)).lineLimit(2)
                }
                .foregroundStyle(LineupStyle.liveStatus)
            } else if game.state == "post" {
                Text(game.status.isEmpty ? "Final" : game.status)
                    .font(.inter(17, .bold))
                    .foregroundStyle(LineupStyle.secondary)
            } else {
                Text(showsDay ? game.startLabel : game.start.formatted(.dateTime.hour().minute()))
                    .font(.interDigits(20, .semibold))
            }
            if !game.broadcast.isEmpty {
                Text(game.broadcast.uppercased())
                    .font(.inter(12.5, .heavy)).tracking(0.5)
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
            }
        }
    }
}
#endif
