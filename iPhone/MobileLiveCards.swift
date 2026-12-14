import SwiftUI

// The Live tab's score bar: the strip under a game being previewed, turning
// through everything on now.

extension SportsGame {
    /// The first network only: the score bar has room for one, and the
    /// first is the one the game is on.
    var leadNetwork: String? {
        let first = broadcast.split(separator: ",").first.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first, !first.isEmpty else { return nil }
        return first
    }

    /// "Number 5 Georgia" for a ranked college team, to be read aloud.
    static func spokenName(_ name: String, rank: Int?) -> String {
        rank.map { "Number \($0) \(name)" } ?? name
    }

    /// The whole card, to be read aloud: who, the score or the start, and
    /// where it is on.
    var spokenScoreline: String {
        let network = leadNetwork.map { ", on \($0)" } ?? ""
        let when = isLive ? (status.isEmpty ? "Live" : status) : startLabel
        if isEvent { return "\(matchupLine), \(when)\(network)" }
        let away = Self.spokenName(awayTeam, rank: awayRank)
        let home = Self.spokenName(homeTeam, rank: homeRank)
        guard isLive else { return "\(away) \(sidesWord == "vs" ? "versus" : "at") \(home), \(when)\(network)" }
        if league.isTennis {
            return "\(away) versus \(home), sets \(awayScore) to \(homeScore), \(when)\(network)"
        }
        return "\(away) \(awayScore), \(home) \(homeScore), \(when)\(network)"
    }
}

/// A team's name with its Top 25 place raised after it, the way ESPN prints
/// a ranked college team. Unranked, it is the name alone.
func mobileRankedName(_ name: String, rank: Int?, size: CGFloat) -> Text {
    guard let rank else { return Text(verbatim: name) }
    let mark = Text(verbatim: "\(rank)")
        .font(.interDigits((size * 0.64).rounded(), .heavy))
        .baselineOffset((size * 0.38).rounded())
    return Text("\(Text(verbatim: name))\u{200A}\(mark)")
}

/// Under the preview, a scoreboard for everything on now: the game being
/// watched first, then every other live game in every league, a new one
/// every three seconds. Tapping one plays it in the preview.
struct MobileLiveScoreboard: View {
    let watching: SportsGame
    /// Everything live, in the Live tab's own order. The watched game is
    /// taken out and put first.
    let live: [SportsGame]
    let onWatch: (SportsGame) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    /// The place on the board's roll: a game's index, or one past the last
    /// while the first game's copy rolls into view.
    @State private var position = 0

    /// How long a game rests on the board before the next rolls up.
    static let interval: Duration = .seconds(4)
    /// The roll from one game to the next: slow to start, long and soft to
    /// land, so no part of it reads as a jump.
    private static let roll = Animation.timingCurve(0.42, 0, 0.18, 1, duration: 1.15)
    /// The roll's length and a little over, before the loop starts over.
    private static let rollTime: Duration = .milliseconds(1_250)

    var body: some View {
        let games = [watching] + live.filter { $0.id != watching.id }
        let ids = games.map(\.id)
        let index = position % max(games.count, 1)
        let shown = games[min(index, games.count - 1)]
        // A scoreboard that moves under VoiceOver's cursor reads as noise,
        // so with VoiceOver it stays on the game being watched.
        let rotates = ids.count > 1 && !voiceOver && scenePhase == .active
        // A panel's own fill and corners; the strip says itself whether the
        // game is on.
        let shape = RoundedRectangle(cornerRadius: LineupStyle.compactRadius, style: .continuous)
        // Every game stays on the board, one above the next, and the board
        // rolls up a game at a time: logos, scores and clocks are already
        // there when they come into view, rather than each game being built
        // afresh mid-slide and its logos popping in after. The first game is
        // on the end again, so the roll from the last game to the first
        // carries on upward, then quietly starts over.
        let looped = games.count > 1 ? games + [games[0]] : games
        // Plain values for the fade below, which is worked out off the main
        // actor while the board moves.
        let stripHeight = MobileNowPlayingStrip.height
        let board = Self.board
        Button {
            if shown.id != watching.id { onWatch(shown) }
        } label: {
            Group {
                if reduceMotion {
                    // Under Reduce Motion the games trade places where they
                    // stand.
                    ZStack {
                        MobileNowPlayingStrip(game: shown)
                            .id(shown.id)
                            .transition(.opacity)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(looped.enumerated()), id: \.offset) { offset, game in
                            MobileNowPlayingStrip(game: game)
                                .accessibilityHidden(offset != position)
                                // The game leaving fades and softens as it
                                // goes, and the one arriving sharpens as it
                                // comes, so the two cross rather than one
                                // shoving the other out.
                                .visualEffect { content, proxy in
                                    let middle = proxy.frame(in: .named(board)).midY
                                    let away = min(1, abs(middle - stripHeight / 2) / stripHeight)
                                    return content
                                        .opacity(1 - away * 0.95)
                                        .blur(radius: away * 4)
                                        .scaleEffect(1 - away * 0.04)
                                }
                        }
                    }
                    .offset(y: -CGFloat(position) * MobileNowPlayingStrip.height)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: MobileNowPlayingStrip.height, alignment: .top)
            .coordinateSpace(name: board)
            .background(LineupPanelStyle.fill)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityHint(shown.id == watching.id ? "" : "Plays this game in the preview")
        // Restarted whenever the games on now, or whether to turn at all,
        // change. The closure holds this render's list, never a stale one.
        .task(id: "\(rotates)|" + ids.joined(separator: ",")) {
            // A game that ended or began moves the board back to the one
            // being watched rather than onto whatever now sits at its place.
            settle(at: 0)
            guard rotates else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? .easeInOut(duration: 0.35) : Self.roll) {
                    position += 1
                }
                // Past the last game, the first game's copy is in view: once
                // it has settled, swap it for the real first game unseen.
                if position >= games.count {
                    try? await Task.sleep(for: Self.rollTime)
                    guard !Task.isCancelled else { return }
                    settle(at: 0)
                }
            }
        }
        // A newly opened game starts the board again from itself.
        .onChange(of: watching.id) { settle(at: 0) }
    }

    private static let board = "MobileLiveScoreboard.board"

    /// Moves the board without a roll.
    private func settle(at place: Int) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = place }
    }
}

/// One game on the scoreboard: the score, the clock and the network on one
/// line.
struct MobileNowPlayingStrip: View {
    let game: SportsGame
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var noSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var noSpoilerTeamsRaw = ""

    static let height: CGFloat = 58

    private var showsScore: Bool {
        game.isLive && !SportsSpoilerSettings.hidesScore(for: game, hideAll: noSpoilers, teamRaw: noSpoilerTeamsRaw)
    }

    var body: some View {
        HStack(spacing: 10) {
            if game.isEvent {
                MobileLeagueLogo(league: game.league, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(game.matchupLine).font(.inter(14, .bold)).lineLimit(1)
                    if game.isLive { clock } else {
                        Text(game.startLabel).font(.interDigits(12, .heavy))
                    }
                }
                Spacer(minLength: 4)
            } else {
                badge(logo: game.awayLogo, code: SportsGame.code(game.awayAbbreviation, game.awayTeam), rank: game.awayRank)
                if showsScore { score(game.awayScore, leads: leads(game.awayScore, game.homeScore)) }
                VStack(spacing: 1) {
                    if game.isLive { clock } else {
                        Text(game.startLabel).font(.interDigits(12, .heavy))
                    }
                    HStack(spacing: 4) {
                        SportsMark(league: game.league, competition: game.competition, size: 16)
                        if let network = game.leadNetwork {
                            Text(network.uppercased()).font(.inter(10, .semibold)).foregroundStyle(LineupStyle.secondary.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                if showsScore { score(game.homeScore, leads: leads(game.homeScore, game.awayScore)) }
                badge(logo: game.homeLogo, code: SportsGame.code(game.homeAbbreviation, game.homeTeam), rank: game.homeRank)
            }
        }
        .foregroundStyle(LineupStyle.text.opacity(0.74))
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(game.spokenScoreline)
    }

    private var clock: some View {
        HStack(spacing: 5) {
            MobileLiveDot()
            Text(game.status.isEmpty ? "Live" : game.status).font(.inter(11, .heavy)).lineLimit(1)
        }
        .foregroundStyle(LineupStyle.liveStatus)
    }

    private func leads(_ score: String, _ other: String) -> Bool {
        guard let mine = Int(score), let theirs = Int(other) else { return true }
        return mine >= theirs
    }

    /// The strip has logos rather than names, so a Top 25 place is raised
    /// after the logo instead.
    private func badge(logo: String, code: String, rank: Int?) -> some View {
        HStack(alignment: .top, spacing: 1) {
            TeamBadge(url: logo, fallback: code, size: 30, tight: true)
            if let rank {
                Text(verbatim: "\(rank)").font(.interDigits(10, .heavy))
                    .foregroundStyle(LineupStyle.text.opacity(0.76))
            }
        }
    }

    private func score(_ value: String, leads: Bool) -> some View {
        Text(value).font(.interDigits(22, .heavy))
            .foregroundStyle(leads ? LineupStyle.text.opacity(0.76)
                                   : LineupStyle.secondary.opacity(0.72))
    }
}

/// Late-game excitement callout derived from the existing `GameAlertRules`.
enum MobileGameCrunchBadge: Equatable {
    case overtime(String)
    case close

    var label: String {
        switch self {
        case .overtime(let text): return text
        case .close: return "CLOSE"
        }
    }

    var tint: Color {
        switch self {
        case .overtime: return Color(red: 1.0, green: 0.27, blue: 0.27)
        case .close: return Color(red: 1.0, green: 0.68, blue: 0.14)
        }
    }

    static func badge(for game: SportsGame) -> Self? {
        if GameAlertRules.isOvertime(game) {
            if game.league == .soccer { return .overtime("ET") }
            if game.league == .mlb { return .overtime("EXTRAS") }
            return .overtime("OT")
        }
        if GameAlertRules.isCloseLate(game) {
            return .close
        }
        return nil
    }
}

/// Picks the most compelling game for the Sports tab's Stadium Hero:
/// live games first (followed team in crunch time → OT / close late →
/// followed live team → tightest margin), or the #1 marquee upcoming
/// headliner when nothing is live yet so the Sports tab always opens strong.
enum MobileFeaturedGamePicker {
    static func pick(from live: [SportsGame], upcoming: [SportsGame] = [],
                     isFollowing: (SportsGame) -> Bool) -> SportsGame? {
        if !live.isEmpty {
            return live.max { lhs, rhs in
                rank(lhs, followed: isFollowing(lhs)) < rank(rhs, followed: isFollowing(rhs))
            }
        }
        guard !upcoming.isEmpty else { return nil }
        return upcoming.max { lhs, rhs in
            upcomingRank(lhs, followed: isFollowing(lhs)) < upcomingRank(rhs, followed: isFollowing(rhs))
        }
    }

    /// Returns ONLY games involving teams the user follows, ordered with live
    /// games first (crunch time → live) followed by upcoming games on the
    /// selected day (soonest first). Never returns unfollowed games.
    static func followedGames(from live: [SportsGame], upcoming: [SportsGame] = [],
                              isFollowing: (SportsGame) -> Bool) -> [SportsGame] {
        let followedLive = live
            .filter(isFollowing)
            .sorted { rank($0, followed: true) > rank($1, followed: true) }
        var seen = Set(followedLive.map(\.id))
        let followedUpcoming = upcoming
            .filter { isFollowing($0) && seen.insert($0.id).inserted }
            .sorted { upcomingRank($0, followed: true) > upcomingRank($1, followed: true) }
        return followedLive + followedUpcoming
    }

    private static func rank(_ game: SportsGame, followed: Bool) -> (Int, Int, Int, Int, Int) {
        let ot = GameAlertRules.isOvertime(game) ? 1 : 0
        let close = GameAlertRules.isCloseLate(game) ? 1 : 0
        let myTeam = followed ? 1 : 0
        let margin = GameAlertRules.margin(of: game)
        let hasScore = (!game.isEvent && margin != nil) ? 1 : 0
        let closeness = margin.map { -$0 } ?? -999
        let tier: Int
        if myTeam == 1 && (ot == 1 || close == 1) { tier = 6 }
        else if ot == 1 { tier = 5 }
        else if close == 1 { tier = 4 }
        else if myTeam == 1 { tier = 3 }
        else if hasScore == 1 { tier = 2 }
        else { tier = 1 }
        let rankedBoost = (game.awayRank != nil ? 1 : 0) + (game.homeRank != nil ? 1 : 0)
        return (tier, myTeam, closeness, rankedBoost, game.isEvent ? 0 : 1)
    }

    private static func upcomingRank(_ game: SportsGame, followed: Bool) -> (Int, Int, Int, Double) {
        let myTeam = followed ? 1 : 0
        let rankedBoost = (game.awayRank != nil ? 1 : 0) + (game.homeRank != nil ? 1 : 0)
        let hasNetwork = game.leadNetwork != nil ? 1 : 0
        let soonness = -game.start.timeIntervalSince1970
        return (myTeam, rankedBoost, hasNetwork, soonness)
    }
}

/// Rotates cleanly between a user's followed-team games at the top of the
/// Sports tab. A single followed game renders directly; two or more rotate
/// automatically every six seconds and respond to horizontal swipes or taps on
/// the page dots without interfering with vertical list scrolling.
struct MobileFeaturedGameCarousel<Card: View>: View {
    let games: [SportsGame]
    let isActive: Bool
    @ViewBuilder let card: (SportsGame) -> Card

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var index = 0
    @State private var direction = 1
    @State private var isDragging = false
    @State private var dragOffset: CGFloat = 0

    private struct RotationKey: Equatable {
        let ids: [String]
        let index: Int
        let rotates: Bool
    }

    private var safeIndex: Int {
        guard !games.isEmpty else { return 0 }
        return min(max(index, 0), games.count - 1)
    }

    private var rotates: Bool {
        games.count > 1 && isActive && scenePhase == .active && !isDragging && !reduceMotion && !voiceOver
    }

    private var glideAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.7)
    }

    private var cardTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let insertionEdge: Edge = direction >= 0 ? .trailing : .leading
        let removalEdge: Edge = direction >= 0 ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: removalEdge).combined(with: .opacity)
        )
    }

    var body: some View {
        if let current = games.indices.contains(safeIndex) ? games[safeIndex] : games.first {
            VStack(spacing: 10) {
                ZStack {
                    card(current)
                        .id(current.id)
                        .offset(x: dragOffset)
                        .transition(cardTransition)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .animation(glideAnimation, value: current.id)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 20)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if isDragging || abs(dx) > abs(dy) * 1.25 {
                                isDragging = true
                                dragOffset = max(-72, min(72, dx * 0.42))
                            }
                        }
                        .onEnded { value in
                            let wasDragging = isDragging
                            isDragging = false
                            guard games.count > 1 else {
                                dragOffset = 0
                                return
                            }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if wasDragging, abs(dx) > 36, abs(dx) > abs(dy) * 1.2 {
                                let delta = dx < 0 ? 1 : -1
                                direction = delta
                                withAnimation(glideAnimation) {
                                    dragOffset = 0
                                    index = (safeIndex + delta + games.count) % games.count
                                }
                            } else {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.85)) {
                                    dragOffset = 0
                                }
                            }
                        }
                )

                if games.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(games.indices, id: \.self) { page in
                            Button {
                                guard page != safeIndex else { return }
                                direction = page > safeIndex ? 1 : -1
                                withAnimation(glideAnimation) {
                                    index = page
                                }
                            } label: {
                                Capsule()
                                    .fill(page == safeIndex ? LineupStyle.highlight : Color.white.opacity(0.28))
                                    .frame(width: page == safeIndex ? 18 : 5, height: 5)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Featured game \(page + 1) of \(games.count)")
                        }
                    }
                    .animation(.easeOut(duration: 0.28), value: safeIndex)
                }
            }
            .onChange(of: games.map(\.id)) { _, ids in
                if ids.isEmpty {
                    index = 0
                } else if index >= ids.count {
                    index = 0
                }
            }
            .task(id: RotationKey(ids: games.map(\.id), index: safeIndex, rotates: rotates)) {
                guard rotates else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard !Task.isCancelled else { return }
                step(1)
            }
        }
    }

    private func step(_ delta: Int) {
        guard games.count > 1 else { return }
        direction = delta >= 0 ? 1 : -1
        let target = (safeIndex + delta + games.count) % games.count
        withAnimation(glideAnimation) {
            index = target
        }
    }
}

/// Stadium Glass marquee hero card at the top of the Sports tab (both live
/// spotlight and upcoming headliner) with dual team-color stadium wash,
/// ghosted corner crests and monumental scoreboard on a dark team-colour wash.
struct MobileFeaturedGameHero: View {
    let game: SportsGame
    var awayFollowed = false
    var homeFollowed = false
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var noSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var noSpoilerTeamsRaw = ""

    private var showsLiveScore: Bool {
        game.isLive && !SportsSpoilerSettings.hidesScore(for: game, hideAll: noSpoilers, teamRaw: noSpoilerTeamsRaw)
    }
    private var awayValue: Int? { Int(game.awayScore) }
    private var homeValue: Int? { Int(game.homeScore) }
    private var awayLeads: Bool {
        guard showsLiveScore, let away = awayValue, let home = homeValue else { return true }
        return away >= home
    }
    private var homeLeads: Bool {
        guard showsLiveScore, let away = awayValue, let home = homeValue else { return true }
        return home >= away
    }
    private var crunchBadge: MobileGameCrunchBadge? {
        showsLiveScore ? MobileGameCrunchBadge.badge(for: game) : nil
    }

    var body: some View {
        let awayColor = MobileTeamColor.readable(game.awayColor) ?? LineupStyle.leagueColor(game.league)
        let homeColor = MobileTeamColor.readable(game.homeColor) ?? awayColor
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        VStack(spacing: 14) {
            // Top Broadcast Header
            HStack(spacing: 7) {
                SportsMark(league: game.league, competition: game.competition, size: 22)
                    // A little bigger, drawn into the room the old size took, so the
                    // card keeps its height.
                    .padding(.vertical, -2)
                Text((game.competition?.name ?? game.league.shortName).uppercased())
                    .font(.inter(10.5, .heavy)).tracking(0.85)
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)

                if let crunchBadge {
                    Text(crunchBadge.label)
                        .font(.inter(9.5, .black)).tracking(0.6)
                        .foregroundStyle(crunchBadge.tint)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(crunchBadge.tint.opacity(0.20), in: Capsule())
                        .overlay(Capsule().strokeBorder(crunchBadge.tint.opacity(0.50), lineWidth: 0.8))
                } else if awayFollowed || homeFollowed {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill").font(.system(size: 8.5, weight: .bold))
                        Text("MY TEAM").font(.inter(9, .heavy)).tracking(0.5)
                    }
                    .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color(red: 1.0, green: 0.80, blue: 0.25).opacity(0.18), in: Capsule())
                } else {
                    Text(game.isLive ? "SPOTLIGHT" : "FEATURED")
                        .font(.inter(9, .heavy)).tracking(0.75)
                        .foregroundStyle(Color.white.opacity(0.68))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }

                Spacer(minLength: 6)

                if game.isLive {
                    HStack(spacing: 5) {
                        MobileLiveDot()
                        Text(game.status.isEmpty ? "LIVE" : game.status)
                            .font(.inter(11, .heavy))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LineupStyle.liveStatus)
                    .padding(.horizontal, 10).padding(.vertical, 4.5)
                    .background(Color.black.opacity(0.42), in: Capsule())
                    .overlay(Capsule().strokeBorder(LineupStyle.liveStatus.opacity(0.38), lineWidth: 0.85))
                } else {
                    Text(game.startLabel)
                        .font(.interDigits(11, .heavy))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 10).padding(.vertical, 4.5)
                        .background(Color.black.opacity(0.38), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
            }

            // Main Broadcast Duel Arena
            if game.isEvent {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [awayColor.opacity(0.36), .clear],
                                    center: .center,
                                    startRadius: 4,
                                    endRadius: 34
                                )
                            )
                            .frame(width: 68, height: 68)
                        MobileLeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 48)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(game.eventName ?? game.league.shortName)
                            .font(.inter(19, .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let session = game.race?.title {
                            Text(session)
                                .font(.inter(13, .bold))
                                .foregroundStyle(LineupStyle.highlight)
                        }
                        if let place = game.placeLine {
                            Text(place)
                                .font(.inter(11.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.64))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
            } else {
                HStack(alignment: .center, spacing: 6) {
                    heroSide(name: game.awayTeam, logo: game.awayLogo, rank: game.awayRank,
                             record: game.awayRecord, tint: awayColor, leads: awayLeads, followed: awayFollowed)

                    VStack(spacing: 4) {
                        if showsLiveScore {
                            if let sets = game.tennis {
                                TennisSetColumns(score: sets, isAway: true, size: 17)
                                TennisSetColumns(score: sets, isAway: false, size: 17)
                            } else {
                                HStack(spacing: 7) {
                                    Text(game.awayScore.isEmpty ? "0" : game.awayScore)
                                        .font(.interDigits(34, .black))
                                        .foregroundStyle(awayLeads ? Color.white : Color.white.opacity(0.42))
                                    Text("–")
                                        .font(.inter(18, .bold))
                                        .foregroundStyle(Color.white.opacity(0.28))
                                    Text(game.homeScore.isEmpty ? "0" : game.homeScore)
                                        .font(.interDigits(34, .black))
                                        .foregroundStyle(homeLeads ? Color.white : Color.white.opacity(0.42))
                                }
                                .minimumScaleFactor(0.72)
                                .lineLimit(1)
                            }
                        } else {
                            Text(game.sidesWord == "vs" ? "VS" : "@")
                                .font(.inter(14, .black)).tracking(1.2)
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: 40, height: 40)
                                .background(Color.black.opacity(0.32), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9))
                        }

                        if let detail = game.soccer?.detail {
                            Text(detail)
                                .font(.inter(10, .semibold))
                                .foregroundStyle(Color.white.opacity(0.64))
                                .lineLimit(1)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    heroSide(name: game.homeTeam, logo: game.homeLogo, rank: game.homeRank,
                             record: game.homeRecord, tint: homeColor, leads: homeLeads, followed: homeFollowed)
                }
                .padding(.vertical, 2)
            }

            // Footer Bar
            HStack(spacing: 8) {
                if let network = game.leadNetwork {
                    Text(network.uppercased())
                        .font(.inter(10, .heavy)).tracking(0.6)
                        .foregroundStyle(Color.white.opacity(0.90))
                        .padding(.horizontal, 8.5).padding(.vertical, 4)
                        .background(Color.black.opacity(0.32), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
                        .lineLimit(1)
                }
                if let place = game.placeLine, !game.isEvent {
                    Text(place)
                        .font(.inter(11, .medium))
                        .foregroundStyle(Color.white.opacity(0.60))
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    Image(systemName: game.isLive ? "play.fill" : "calendar.badge.clock")
                        .font(.system(size: 10, weight: .bold))
                    Text(game.isLive ? "Watch Live" : "Pregame")
                        .font(.inter(12, .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13).padding(.vertical, 6.5)
                .background(
                    game.isLive
                        ? AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.14)],
                                                       startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(Color.white.opacity(0.12)),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.26), lineWidth: 0.85))
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 15)
        .background {
            ZStack {
                SportsCardWash(away: awayColor, home: homeColor, unified: game.isEvent)
                // Ghosted corner watermark crests (strictly clipped inside Color.clear.overlay)
                Color.clear
                    .overlay {
                        if game.isEvent {
                            HStack {
                                Spacer()
                                MobileLeagueLogo(league: game.isNFLRedZone ? .nfl : game.league, size: 128)
                                    .opacity(0.14)
                                    .offset(x: 24, y: 4)
                            }
                        } else {
                            HStack {
                                TeamBadge(url: game.awayLogo, fallback: "", size: 112, tight: true)
                                    .opacity(0.10)
                                    .offset(x: -24, y: -6)
                                Spacer()
                                TeamBadge(url: game.homeLogo, fallback: "", size: 112, tight: true)
                                    .opacity(0.10)
                                    .offset(x: 24, y: -6)
                            }
                        }
                    }
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.26), Color.white.opacity(0.07)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.44), radius: 18, y: 9)
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(game.isLive ? "Featured live game" : "Featured matchup"). \(game.spokenScoreline)")
    }

    private func heroSide(name: String, logo: String, rank: Int?, record: String?,
                          tint: Color, leads: Bool, followed: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.38), .clear],
                            center: .center,
                            startRadius: 4,
                            endRadius: 32
                        )
                    )
                    // The card's own size: only the crest inside grows.
                    .frame(width: 64, height: 64)
                TeamBadge(url: logo, fallback: String(name.prefix(3)).uppercased(), size: 56, tight: true)
            }
            HStack(spacing: 3) {
                mobileRankedName(name, rank: rank, size: 13.5)
                    .font(.inter(13.5, leads ? .heavy : .semibold))
                    .foregroundStyle(leads ? Color.white : Color.white.opacity(0.62))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                if followed {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                }
            }
            if let record = record?.trimmingCharacters(in: .whitespacesAndNewlines), !record.isEmpty {
                Text(record)
                    .font(.interDigits(10.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.54))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
