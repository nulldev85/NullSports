import SwiftUI

/// Slim collapsible live-score pill anchored at the bottom of portrait
/// full-screen playback. Tapping or swiping up docks the 16:9 video cleanly
/// to the top and expands the full Game Center underneath.
struct MobileCompactStatsTab: View {
    @ObservedObject var stats: MobileGameStats
    let game: SportsGame
    let onExpand: () -> Void

    private var isLive: Bool {
        if let reveal = stats.reveal { return reveal.state == "in" }
        return game.isLive
    }

    private var statusText: String {
        if let reveal = stats.reveal, !reveal.status.isEmpty {
            return reveal.status
        }
        let detail = game.status.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "LIVE" : detail
    }

    private var awayLabel: String {
        if let reveal = stats.reveal, !reveal.away.abbreviation.isEmpty { return reveal.away.abbreviation }
        return game.awayAbbreviation.isEmpty ? game.awayTeam : game.awayAbbreviation
    }

    private var homeLabel: String {
        if let reveal = stats.reveal, !reveal.home.abbreviation.isEmpty { return reveal.home.abbreviation }
        return game.homeAbbreviation.isEmpty ? game.homeTeam : game.homeAbbreviation
    }

    private var awayScoreText: String {
        if let reveal = stats.reveal { return "\(reveal.awayScore)" }
        return game.awayScore.isEmpty ? "–" : game.awayScore
    }

    private var homeScoreText: String {
        if let reveal = stats.reveal { return "\(reveal.homeScore)" }
        return game.homeScore.isEmpty ? "–" : game.homeScore
    }

    private var awayLogoURL: String? { stats.reveal?.away.logo ?? (game.awayLogo.isEmpty ? nil : game.awayLogo) }
    private var homeLogoURL: String? { stats.reveal?.home.logo ?? (game.homeLogo.isEmpty ? nil : game.homeLogo) }

    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 10) {
                Circle()
                    .fill(isLive ? LineupStyle.liveStatus : LineupStyle.highlight)
                    .frame(width: 6, height: 6)

                if game.statsSource?.isBoard == true {
                    Text(game.eventName ?? game.awayTeam)
                        .font(.inter(13, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text("Game Center")
                        .font(.inter(11.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.68))
                } else {
                    HStack(spacing: 6) {
                        teamLogo(awayLogoURL)
                        Text(awayLabel)
                            .font(.inter(12.5, .bold))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .lineLimit(1)
                        Text(awayScoreText)
                            .font(.interDigits(15, .heavy))
                            .foregroundStyle(.white)
                    }

                    Text(statusText)
                        .font(.inter(11, .semibold))
                        .foregroundStyle(Color.white.opacity(0.70))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())

                    HStack(spacing: 6) {
                        Text(homeScoreText)
                            .font(.interDigits(15, .heavy))
                            .foregroundStyle(.white)
                        Text(homeLabel)
                            .font(.inter(12.5, .bold))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .lineLimit(1)
                        teamLogo(homeLogoURL)
                    }
                }

                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.52), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    if value.translation.height < -24,
                       abs(value.translation.height) > abs(value.translation.width) {
                        onExpand()
                    }
                }
        )
        .accessibilityLabel("Expand Game Center stats")
    }

    @ViewBuilder
    private func teamLogo(_ raw: String?) -> some View {
        if let url = LineupArt.resolvedURL(raw) {
            LineupArtView(url: url, width: 36) { image in
                if let image {
                    image.resizable().scaledToFit()
                }
            }
            .frame(width: 18, height: 18)
        }
    }
}

/// Live stats for the game being watched, beside or under the picture: the
/// score as far as the picture has got, its chances, and its plays, box
/// score and leaders, every one of them held until the picture shows it.
struct MobileGameStatsPanel: View {
    @ObservedObject var stats: MobileGameStats
    let game: SportsGame
    /// Beside a full-screen picture, rather than under an upright one.
    var sideways = false
    /// Whether the scoreboard on screen is keeping the stats in step.
    var autoSync: MobileAutoSync.Status = .off
    let onSync: () -> Void
    var onClose: (() -> Void)? = nil

    enum StatsSection: String, CaseIterable, Identifiable {
        case plays = "Plays", box = "Team", players = "Players", leaders = "Leaders"
        case courts = "Courts", card = "Fight Card", positions = "Positions"
        var id: String { rawValue }
    }
    /// Nil until chosen: the first of the game's own.
    @State private var section: StatsSection?
    @State private var scoringPlaysOnly = false
    @State private var selectedHomePlayers = false

    /// What a game of this kind has to show, the one to open on first.
    /// Tennis has the scoreboard and the courts and nothing more: ESPN gives
    /// a game at a time and no points, too little for a list of plays. The
    /// games still sync it, from the sync sheet.
    private var sections: [StatsSection] {
        switch game.statsSource {
        case .tennis?: return [.courts]
        case .card?: return [.card, .plays]
        case .race?: return [.positions, .plays]
        default:
            if let boxes = stats.reveal?.playerBoxes, !boxes.isEmpty {
                return [.plays, .box, .players, .leaders]
            }
            return [.plays, .box, .leaders]
        }
    }

    var body: some View {
        Group {
            if sideways {
                // Beside a full-screen picture, the panel is the screen's
                // height: the score stays put and the plays scroll under it.
                VStack(spacing: 0) {
                    header
                    summary(scrolls: true)
                }
            } else {
                // Under an upright top-docked picture, keep the drag-to-collapse
                // header pinned at the top while the score, win probability, and
                // plays scroll smoothly underneath.
                VStack(spacing: 0) {
                    header
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 14)
                                .onEnded { value in
                                    if value.translation.height > 36,
                                       abs(value.translation.height) > abs(value.translation.width) {
                                        onClose?()
                                    }
                                }
                        )
                    ScrollView {
                        VStack(spacing: 0) {
                            summary(scrolls: false)
                        }
                        // Clear of the home indicator / tab bar so the last row reads cleanly.
                        .padding(.bottom, 100)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .foregroundStyle(LineupStyle.text)
        .background(LineupStyle.background)
    }

    private var header: some View {
        VStack(spacing: 6) {
            if !sideways, onClose != nil {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(width: 36, height: 4)
                    .padding(.top, 8)
            }
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(stats.reveal?.state == "in" ? LineupStyle.liveStatus : LineupStyle.highlight)
                        .frame(width: 7, height: 7)
                    Text("GAME CENTER")
                        .font(.inter(12, .black))
                        .tracking(1.1)
                        .foregroundStyle(Color.white.opacity(0.76))
                }
                Spacer(minLength: 8)
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: sideways ? "xmark" : "chevron.down")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.09), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(sideways ? "Close stats" : "Collapse stats")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, (!sideways && onClose != nil) ? 2 : 14)
            .padding(.bottom, 10)
        }
    }

    /// The score, its chances and the chosen section. `scrolls`: the section
    /// scrolls on its own under a fixed score; otherwise the whole panel
    /// scrolls as one.
    @ViewBuilder
    private func summary(scrolls: Bool) -> some View {
        if let reveal = stats.reveal {
            let options = sections
            let shown = section.flatMap { options.contains($0) ? $0 : nil } ?? options[0]

            headline(reveal)
                .padding(.horizontal, 14)

            syncChip(reveal)
                .padding(.horizontal, 14)
                .padding(.top, 10)

            if let home = reveal.homeWinProbability {
                WinProbabilityBar(reveal: reveal, home: home)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
            }

            // Sleek segmented broadcast section pills
            if options.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(options) { option in
                            let active = shown == option
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) { section = option }
                            } label: {
                                Text(option.rawValue)
                                    .font(.inter(13, active ? .bold : .semibold))
                                    .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
                                    .padding(.horizontal, 14)
                                    .frame(height: 33)
                                    .background(active ? LineupStyle.highlight.opacity(0.18) : Color.white.opacity(0.075), in: Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(
                                            active ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.11),
                                            lineWidth: active ? 1 : 0.8
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.top, 14)
                .padding(.bottom, 12)
            } else {
                Color.clear.frame(height: 12)
            }

            if scrolls {
                ScrollView { sectionContent(shown, reveal).padding(.bottom, 24) }
                    .scrollIndicators(.hidden)
            } else {
                sectionContent(shown, reveal)
            }
        } else if stats.unavailable {
            message("Stats aren't available for this game.", symbol: "chart.bar")
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(LineupStyle.highlight)
                Text("Loading live stats…").font(.inter(14, .medium)).foregroundStyle(LineupPanelStyle.quiet)
            }
            .frame(maxWidth: .infinity, minHeight: scrolls ? nil : 220, maxHeight: scrolls ? .infinity : nil)
        }
    }

    @ViewBuilder
    private func sectionContent(_ shown: StatsSection, _ reveal: GameStatsReveal) -> some View {
        switch shown {
        case .plays: plays(reveal)
        case .box: box(reveal)
        case .players: players(reveal)
        case .leaders: leaders(reveal)
        case .courts:
            // The newest draw, at once: only the match on
            // screen waits for the picture.
            if let latest = reveal.latestBoard?.tennis {
                let onScreen = latest.focus ?? stats.focus
                // A tournament asks which match is on screen; a
                // match's own panel already knows.
                let pick: ((String) -> Void)? = latest.focus == nil ? { (id: String) in stats.focus = id } : nil
                MobileTennisCourts(courts: GameStatsTennisBoard.courts(latest: latest, shown: reveal.board?.tennis,
                                                                       onScreen: onScreen),
                                   onScreen: onScreen, onPick: pick)
            } else {
                message("No courts yet.", symbol: "sportscourt")
            }
        case .card:
            if let card = reveal.board?.card {
                MobileFightCardList(card: card)
            } else {
                message("The card appears once your stream reaches it.", symbol: "list.bullet")
            }
        case .positions:
            if let race = reveal.board?.race {
                MobileRacePositions(race: race, earlier: reveal.earlierBoard?.race)
            } else {
                message("The order appears once your stream reaches it.", symbol: "list.bullet")
            }
        }
    }

    // MARK: Score

    /// The top of the panel: a team game's score, or the board's own.
    @ViewBuilder
    private func headline(_ reveal: GameStatsReveal) -> some View {
        switch reveal.board {
        case .tennis(let draw)?:
            MobileTennisHeader(draw: draw, match: draw.focused ?? stats.focus.flatMap { id in
                draw.matches.first { $0.id == id }
            })
        case .card(let card)?: MobileFightHeader(card: card)
        case .race(let race)?: MobileRaceHeader(race: race)
        case nil:
            if let latest = reveal.latestBoard?.tennis {
                // Not reached yet: who is playing, and nothing of the score.
                let match = latest.focused ?? stats.focus.flatMap { id in latest.matches.first { $0.id == id } }
                MobileTennisHeader(draw: latest, match: match?.withheld, catchingUp: true)
            } else if game.statsSource?.isBoard == true {
                waitingHeader
            } else {
                scoreboard(reveal)
            }
        }
    }

    /// A board not yet reached: what it is, and nothing of how it stands.
    private var waitingHeader: some View {
        let title = game.isEvent ? [game.eventName, game.race?.title].compactMap { $0 }.joined(separator: " · ")
                                 : "\(game.awayTeam) vs \(game.homeTeam)"
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.inter(17, .bold)).lineLimit(2)
            Text("Held until your stream gets here").font(.inter(13)).foregroundStyle(LineupPanelStyle.quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private func scoreboard(_ reveal: GameStatsReveal) -> some View {
        GameStatsScoreboardHero(reveal: reveal, game: game, compact: sideways)
    }

    /// How the stats are kept with the picture, and the way to set it.
    private func syncChip(_ reveal: GameStatsReveal) -> some View {
        Button(action: onSync) {
            HStack(spacing: 8) {
                Image(systemName: stats.calibrated ? "checkmark.circle.fill" : "timer")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(stats.calibrated ? LineupIconTile.green : LineupStyle.highlight)
                Text(syncText(reveal))
                    .font(.inter(12, .semibold))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Text(stats.calibrated ? "Adjust" : "Sync")
                    .font(.inter(11.5, .bold))
                    .foregroundStyle(LineupStyle.highlight)
            }
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Matches the stats to your picture")
    }

    private func syncText(_ reveal: GameStatsReveal) -> String {
        let seconds = Int(stats.totalDelay.rounded())
        if reveal.catchingUp { return "Catching up to your stream · \(reveal.catchingUpFor ?? seconds)s" }
        if stats.needsFocus { return "Pick the match on your screen to sync" }
        if autoSync == .synced { return "Auto-synced · your stream is \(seconds)s behind live" }
        if !stats.calibrated {
            switch autoSync {
            case .reading(.starting): return "Auto Sync is reading the scoreboard…"
            case .reading(.noPicture): return "Auto Sync isn't getting a picture"
            case .reading(.noScoreboard): return "Auto Sync is looking for the scoreboard…"
            case .reading(.matching(let clock?, let agreeing, let needed)):
                return "Auto Sync · \(MobileAutoSync.clock(clock)) · \(agreeing) of \(needed) matched"
            case .reading(.matching(nil, let agreeing, let needed)):
                return "Auto Sync · score read · \(agreeing) of \(needed) matched"
            case .resting: return "Auto Sync paused: iPhone is warm"
            case .off, .synced: break
            }
        }
        return stats.calibrated ? "In sync · your stream is \(seconds)s behind live"
                                : "Held \(seconds)s behind live · tap to sync"
    }

    // MARK: Sections

    @ViewBuilder
    private func plays(_ reveal: GameStatsReveal) -> some View {
        let allPlays = reveal.plays
        let scoringCount = allPlays.filter(\.scoring).count
        let shown = scoringPlaysOnly ? allPlays.filter(\.scoring) : allPlays

        if allPlays.isEmpty {
            message(reveal.state == "pre" ? "Plays appear here once it starts."
                    : (reveal.board == nil ? "No plays yet." : "Plays appear here as they happen."),
                    symbol: "list.bullet")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                // Quick All / Scoring Plays filter toggle
                if scoringCount > 0 {
                    HStack(spacing: 6) {
                        playFilterPill("All Plays", count: allPlays.count, selected: !scoringPlaysOnly) {
                            withAnimation(.easeInOut(duration: 0.16)) { scoringPlaysOnly = false }
                        }
                        playFilterPill("Scoring", count: scoringCount, selected: scoringPlaysOnly) {
                            withAnimation(.easeInOut(duration: 0.16)) { scoringPlaysOnly = true }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 2)
                }

                if shown.isEmpty {
                    message("No scoring plays yet.", symbol: "flame")
                } else {
                    let slice = Array(shown.prefix(120))
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(slice.enumerated()), id: \.element.id) { idx, play in
                            let prevPeriod = idx > 0 ? slice[idx - 1].period : nil
                            if !play.period.isEmpty && play.period != prevPeriod {
                                HStack(spacing: 8) {
                                    Text(play.period.uppercased())
                                        .font(.inter(10.5, .black))
                                        .tracking(1.0)
                                        .foregroundStyle(Color.white.opacity(0.46))
                                    Rectangle()
                                        .fill(Color.white.opacity(0.08))
                                        .frame(height: 0.75)
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, idx == 0 ? 2 : 12)
                                .padding(.bottom, 6)
                            }

                            GameStatsPlayRow(play: play, reveal: reveal, game: game)
                                // Hold a play the moment it shows on screen: the stats sync to it.
                                .lineupHoldMenu(play.text, symbol: "timer",
                                                message: "Sync the stats to this play.", press: .well,
                                                items: {
                                                    guard play.timedMoment != nil else { return [] }
                                                    return [MobileMenuItem("It Just Happened on My Screen", symbol: "checkmark.circle") {
                                                        stats.sync(to: play)
                                                    }]
                                                }) {}
                            if !play.scoring && idx + 1 < slice.count && !slice[idx + 1].scoring {
                                Rectangle()
                                    .fill(Color.white.opacity(0.06))
                                    .frame(height: 0.6)
                                    .padding(.leading, 30)
                            }
                        }
                    }
                }
            }
        }
    }

    private func playFilterPill(_ title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.inter(11.5, selected ? .bold : .semibold))
                Text("\(count)")
                    .font(.interDigits(10.5, .heavy))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.white.opacity(0.46))
            }
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.66))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? 0.22 : 0.08), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func box(_ reveal: GameStatsReveal) -> some View {
        if reveal.lines.isEmpty {
            message(reveal.catchingUp ? "Team stats appear once your stream reaches them."
                                      : "No team stats yet.", symbol: "chart.bar.xaxis")
        } else {
            let awayColor = MobileTeamColor.readable(reveal.away.color) ?? Color.white.opacity(0.68)
            let homeColor = MobileTeamColor.readable(reveal.home.color) ?? LineupStyle.highlight

            VStack(spacing: 0) {
                HStack {
                    HStack(spacing: 6) {
                        TeamBadge(url: game.awayLogo, fallback: SportsGame.code(reveal.away.abbreviation, game.awayTeam), size: 20)
                        Text(SportsGame.code(reveal.away.abbreviation, game.awayTeam))
                            .font(.inter(12, .black))
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    Text("TEAM COMPARISON")
                        .font(.inter(10, .heavy))
                        .tracking(0.8)
                        .foregroundStyle(Color.white.opacity(0.42))
                    Spacer()
                    HStack(spacing: 6) {
                        Text(SportsGame.code(reveal.home.abbreviation, game.homeTeam))
                            .font(.inter(12, .black))
                            .foregroundStyle(.white)
                        TeamBadge(url: game.homeLogo, fallback: SportsGame.code(reveal.home.abbreviation, game.homeTeam), size: 20)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75)

                ForEach(Array(reveal.lines.enumerated()), id: \.offset) { idx, line in
                    GameStatsComparisonRow(line: line, awayColor: awayColor, homeColor: homeColor)
                    if idx + 1 < reveal.lines.count {
                        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.6).padding(.horizontal, 14)
                    }
                }
            }
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
            )
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private func players(_ reveal: GameStatsReveal) -> some View {
        if reveal.playerBoxes.isEmpty {
            message(reveal.catchingUp ? "Player box scores appear once your stream reaches them."
                                      : "No player stats yet.", symbol: "person.3")
        } else {
            GameStatsPlayerBoxView(reveal: reveal, game: game, selectedHomeTeam: $selectedHomePlayers)
        }
    }

    @ViewBuilder
    private func leaders(_ reveal: GameStatsReveal) -> some View {
        if reveal.leaders.isEmpty {
            message(reveal.catchingUp ? "Leaders appear once your stream reaches them." : "No leaders yet.",
                    symbol: "person.2")
        } else {
            let awayColor = MobileTeamColor.readable(reveal.away.color) ?? Color.white.opacity(0.68)
            let homeColor = MobileTeamColor.readable(reveal.home.color) ?? LineupStyle.highlight

            VStack(spacing: 10) {
                ForEach(Array(reveal.leaders.enumerated()), id: \.offset) { _, leader in
                    let isHome = leader.teamID == reveal.home.id
                    GameStatsLeaderCard(
                        leader: leader,
                        teamLogo: isHome ? game.homeLogo : game.awayLogo,
                        teamCode: isHome ? SportsGame.code(reveal.home.abbreviation, game.homeTeam)
                                         : SportsGame.code(reveal.away.abbreviation, game.awayTeam),
                        teamColor: isHome ? homeColor : awayColor
                    )
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            LineupIconTile(symbol: symbol, size: 34)
            Text(text).font(.inter(14)).foregroundStyle(LineupPanelStyle.quiet).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24).padding(.vertical, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Matching the stats to the picture, one play at a time.
///
/// It shows the latest play the stats have shown and asks whether it is on
/// the viewer's screen. "It Just Happened" syncs to that moment exactly.
/// "Not Yet" holds it back and waits for the viewer to say when it plays.
/// "Already Saw It" steps on to the next play and asks again. A few taps
/// at most, and nothing to line up by eye.
struct MobileStatsSyncSheet: View {
    @ObservedObject var stats: MobileGameStats
    let game: SportsGame
    /// Nil where the scoreboard cannot be read: tennis, fights, races.
    var autoSync: MobileAutoSync? = nil
    @Environment(\.dismiss) private var dismiss

    private enum Step: Equatable {
        /// Is this play on the viewer's screen?
        case asking(GameStatsPlay)
        /// Held back; tap when it plays.
        case waiting(GameStatsPlay)
        /// Synced to this play.
        case synced(GameStatsPlay)
        /// ESPN has nothing later: the stream is as far on as the feed.
        case caughtUp(GameStatsPlay)
    }
    @State private var step: Step?
    @State private var started = false
    @State private var showsFineTune = false
    @State private var syncs = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    LineupIconTile(symbol: "timer", size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync Stats to Your Stream").font(.inter(19, .bold))
                        Text("Every score, play and stat waits until your picture shows it.")
                            .font(.inter(13)).foregroundStyle(LineupPanelStyle.quiet)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 22)

                if let autoSync { AutoSyncToggle(autoSync: autoSync).padding(.top, 18) }

                Group {
                    if stats.needsFocus {
                        pickMatch
                    } else {
                        switch step {
                        case .asking(let play)?: asking(play)
                        case .waiting(let play)?: waiting(play)
                        case .synced(let play)?: synced(play, caughtUp: false)
                        case .caughtUp(let play)?: synced(play, caughtUp: true)
                        case nil: noPlays
                        }
                    }
                }
                .padding(.top, 18)
                .animation(.easeInOut(duration: 0.2), value: step)

                fineTune.padding(.top, 20)

                HStack {
                    Button("Start Over") { stats.resetDelay(); begin() }.buttonStyle(LineupBarButtonStyle())
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(LineupBarButtonStyle(prominent: true))
                }
                .padding(.top, 18).padding(.bottom, 20)
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(LineupStyle.text)
        .background(LineupPanelStyle.fill.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(LineupPanelStyle.fill)
        // The picture stays live above the sheet, to be watched against.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .sensoryFeedback(.success, trigger: syncs)
        .onAppear { if !started { started = true; begin() } }
        // A sheet opened before the first play has one to ask about once
        // ESPN times one.
        .onChange(of: stats.reveal?.plays.first?.id) { _, _ in if step == nil { begin() } }
    }

    private func begin() {
        step = stats.latestShownPlay.map(Step.asking)
    }

    // MARK: Steps

    private func asking(_ play: GameStatsPlay) -> some View {
        VStack(spacing: 12) {
            playCard(play, caption: "LATEST PLAY IN YOUR STATS")
            Text("Is this on your screen yet?").font(.inter(16, .semibold))
            Button {
                stats.sync(to: play)
                syncs += 1
                step = .synced(play)
            } label: {
                Label("It Just Happened", systemImage: "checkmark").frame(maxWidth: .infinity)
            }
            .lineupProminentButton()
            HStack(spacing: 10) {
                choice("Not Yet", symbol: "hourglass") {
                    stats.hold(before: play)
                    step = .waiting(play)
                }
                choice("Already Saw It", symbol: "forward.fill") {
                    if let next = stats.play(after: play) {
                        // Shown now, so it can be asked about.
                        stats.sync(to: next)
                        step = .asking(next)
                    } else {
                        stats.caughtUp(past: play)
                        syncs += 1
                        step = .caughtUp(play)
                    }
                }
            }
        }
    }

    private func waiting(_ play: GameStatsPlay) -> some View {
        VStack(spacing: 12) {
            playCard(play, caption: "WAITING FOR THIS PLAY")
            Text("Tap the moment it happens on your screen. Stats are held back until then.")
                .font(.inter(14)).foregroundStyle(LineupPanelStyle.quiet).multilineTextAlignment(.center)
            Button {
                stats.sync(to: play)
                syncs += 1
                step = .synced(play)
            } label: {
                Label("It's Happening Now", systemImage: "hand.tap.fill").frame(maxWidth: .infinity)
            }
            .lineupProminentButton()
        }
    }

    private func synced(_ play: GameStatsPlay, caughtUp: Bool) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(LineupIconTile.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("In sync").font(.inter(18, .bold))
                    Text(caughtUp || stats.delay == 0
                         ? "Your stream is as current as ESPN's feed. Stats show the moment ESPN has them."
                         : "Your stream is \(Self.duration(stats.delay)) behind live. Lineup remembers this for the channel.")
                        .font(.inter(13)).foregroundStyle(LineupPanelStyle.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text("Synced to: \(play.text)").font(.inter(12)).foregroundStyle(LineupPanelStyle.quiet)
                .lineLimit(2).multilineTextAlignment(.center)
        }
    }

    /// A tournament with several matches on: which one is on screen.
    private var pickMatch: some View {
        VStack(spacing: 10) {
            Text("Which match is on your screen?").font(.inter(16, .semibold))
            // Every match that could be on screen, each as the picture has
            // it or withheld: the one on screen is among them.
            if let latest = stats.reveal?.latestBoard?.tennis {
                ForEach(GameStatsTennisBoard.courts(latest: latest, shown: stats.reveal?.board?.tennis, onScreen: nil)
                    .map(\.match).filter { $0.state == "in" }) { match in
                    Button {
                        stats.focus = match.id
                        begin()
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text([match.round, match.court ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.inter(11, .semibold)).foregroundStyle(LineupPanelStyle.quiet)
                            MobileTennisMatchBoard(match: match, compact: true)
                        }
                        .padding(14)
                        .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var noPlays: some View {
        VStack(spacing: 10) {
            LineupIconTile(symbol: "list.bullet", size: 34)
            Text(stats.reveal?.board == nil ? "Syncing works once the game's plays start."
                 : "Syncing works once something happens: a game, a round, a lap.")
                .font(.inter(15, .semibold)).multilineTextAlignment(.center)
            Text(stats.delay > 0 ? "Until then, stats are held \(Self.duration(stats.delay)) behind live."
                 : "Until then, stats show the moment ESPN has them.")
                .font(.inter(13)).foregroundStyle(LineupPanelStyle.quiet).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func playCard(_ play: GameStatsPlay, caption: String) -> some View {
        VStack(spacing: 6) {
            Text(caption).font(.inter(10, .heavy)).tracking(0.8).foregroundStyle(LineupPanelStyle.quiet)
            Text([play.period, play.clock].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.interDigits(15, .heavy)).foregroundStyle(LineupStyle.highlight)
            Text(play.text).font(.inter(17, .semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if play.seen != nil {
                // A board's play: what it made, and which match or fight.
                Text([play.badge, play.drive].compactMap { $0 }.joined(separator: " · "))
                    .font(.interDigits(13, .semibold)).foregroundStyle(LineupPanelStyle.quiet)
                    .multilineTextAlignment(.center)
            } else if let reveal = stats.reveal {
                Text("\(reveal.away.abbreviation) \(play.awayScore) – \(play.homeScore) \(reveal.home.abbreviation)")
                    .font(.interDigits(13, .semibold)).foregroundStyle(LineupPanelStyle.quiet)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16).padding(.horizontal, 14)
        .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func choice(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.inter(15, .semibold))
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(LineupPanelStyle.well, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Fine-tune

    private var fineTune: some View {
        VStack(spacing: 10) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { showsFineTune.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Fine-tune").font(.inter(13, .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(showsFineTune ? 180 : 0))
                }
                .foregroundStyle(LineupPanelStyle.quiet)
            }
            .buttonStyle(.plain)
            if showsFineTune {
                HStack(spacing: 10) {
                    nudge("−5", by: -5)
                    nudge("−1", by: -1)
                    VStack(spacing: 1) {
                        Text("\(Int(stats.delay.rounded()))s").font(.interDigits(22, .bold)).contentTransition(.numericText())
                        Text("BEHIND LIVE").font(.inter(10, .heavy)).tracking(0.8).foregroundStyle(LineupPanelStyle.quiet)
                    }
                    .frame(minWidth: 96)
                    nudge("+1", by: 1)
                    nudge("+5", by: 5)
                }
                Text("More seconds hold the stats back longer. Fewer show them sooner.")
                    .font(.inter(12)).foregroundStyle(LineupPanelStyle.quiet).multilineTextAlignment(.center)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: stats.delay)
    }

    private func nudge(_ title: String, by seconds: TimeInterval) -> some View {
        Button { stats.nudge(by: seconds) } label: {
            Text(title).font(.interDigits(16, .bold)).frame(width: 48, height: 40)
                .background(LineupPanelStyle.well, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(seconds < 0 ? "Show stats \(Int(-seconds)) seconds sooner"
                                        : "Hold stats \(Int(seconds)) seconds longer")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 60 ? "\(whole / 60)m \(whole % 60)s" : "\(whole)s"
    }
}

/// Auto Sync on or off, and what it is doing.
private struct AutoSyncToggle: View {
    @ObservedObject var autoSync: MobileAutoSync

    var body: some View {
        Toggle(isOn: $autoSync.isEnabled) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Auto Sync").font(.inter(16, .semibold))
                Text(detail).font(.inter(13)).foregroundStyle(LineupPanelStyle.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(LineupStyle.highlight)
        .padding(16)
        .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var detail: String {
        guard autoSync.isEnabled else {
            return "Reads the clock and score on your picture to keep the stats in step, on this iPhone."
        }
        switch autoSync.status {
        case .synced: return "In step with the scoreboard on your picture. It keeps watching in case your stream moves."
        case .reading(.starting): return "Reading the clock and score on your picture. It takes a minute of play."
        case .reading(.noPicture):
            return "This player isn't handing Auto Sync its picture, so the scoreboard can't be read. Syncing by hand still works."
        case .reading(.noScoreboard):
            return "No game clock on your picture right now. Ads and replays hide the scoreboard; it's picked up again when it's back."
        case .reading(.matching(let clock, let agreeing, let needed)):
            let reading = clock.map { "the clock at \(MobileAutoSync.clock($0))" } ?? "the score"
            return "Reading \(reading) on your picture. It locks on once \(needed) plays agree; \(agreeing) so far."
        case .resting: return "Paused while your iPhone is warm. It carries on once it cools."
        case .off: return "Starts when the stats are open on a live game."
        }
    }
}
