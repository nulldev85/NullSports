import SwiftUI

/// The stats' sizes, as `GameStatsScale` has them on this platform.
private func scaled(_ points: CGFloat) -> CGFloat { GameStatsScale.size(points) }

// Shared Broadcast Center components for Live Stats on both iPhone and Apple TV.
// Uses Lineup's signature colliding dual-team-color cards, glass surfaces,
// animated tabular numbers, head-to-head stat bars, player box scores, and leader cards.

extension SportsGame {
    /// A side's short name on a scoreboard: its abbreviation, else the first
    /// three letters of its name.
    static func code(_ abbreviation: String, _ name: String) -> String {
        let trimmed = abbreviation.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(name.prefix(3)).uppercased() : trimmed
    }
}

/// How large the live stats are drawn: the phone's own sizes, and the
/// television's, half as large again and more.
enum GameStatsScale {
    #if os(tvOS)
    static let factor: CGFloat = 1.6
    #else
    static let factor: CGFloat = 1
    #endif

    static func size(_ points: CGFloat) -> CGFloat { (points * factor).rounded() }
}

// MARK: - Colliding Dual-Team-Color Broadcast Scoreboard Hero

/// Lineup's signature broadcast scoreboard card: away & home team colors collide
/// seamlessly across the glass surface with subtle edge ghost logos, animated
/// tabular scores, live clock capsule, and a built-in period-by-period linescore.
struct GameStatsScoreboardHero: View {
    let reveal: GameStatsReveal
    let game: SportsGame
    var compact: Bool = false

    private var awayCode: String { SportsGame.code(reveal.away.abbreviation, game.awayTeam) }
    private var homeCode: String { SportsGame.code(reveal.home.abbreviation, game.homeTeam) }

    private var awayTint: Color {
        MobileTeamColor.vivid(reveal.away.color) ?? Color(red: 0.24, green: 0.34, blue: 0.56)
    }

    private var homeTint: Color {
        MobileTeamColor.vivid(reveal.home.color) ?? Color(red: 0.52, green: 0.22, blue: 0.28)
    }

    private var isLive: Bool { reveal.state == "in" }

    private var hasLinescores: Bool {
        !reveal.awayLinescores.isEmpty && reveal.awayLinescores.count == reveal.homeLinescores.count
    }

    private var periodHeaders: [String] {
        let count = reveal.awayLinescores.count
        switch game.league {
        case .nfl, .ncaaf, .nba, .ncaab:
            return (1...count).map { $0 <= 4 ? "Q\($0)" : ($0 == 5 ? "OT" : "\($0 - 4)OT") }
        case .nhl:
            return (1...count).map { $0 <= 3 ? "\($0)" : ($0 == 4 ? "OT" : "SO") }
        case .soccer:
            return (1...count).map { $0 == 1 ? "1H" : ($0 == 2 ? "2H" : "ET") }
        default:
            return (1...count).map { "\($0)" }
        }
    }

    var body: some View {
        let radius = scaled(20)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        VStack(spacing: 0) {
            // Main colliding-color matchup row
            HStack(spacing: scaled(8)) {
                teamColumn(
                    logo: game.awayLogo.isEmpty ? (reveal.away.logo ?? "") : game.awayLogo,
                    code: awayCode,
                    record: reveal.awayRecord,
                    leading: reveal.awayScore > reveal.homeScore
                )

                Text("\(reveal.awayScore)")
                    .font(.interDigits(scaled(compact ? 30 : 36), .black))
                    .foregroundStyle(reveal.awayScore >= reveal.homeScore ? Color.white : Color.white.opacity(0.54))
                    .contentTransition(.numericText())
                    .animation(.spring(response: 0.32, dampingFraction: 0.85), value: reveal.awayScore)

                VStack(spacing: scaled(5)) {
                    HStack(spacing: scaled(5)) {
                        if isLive {
                            Circle()
                                .fill(LineupStyle.liveStatus)
                                .frame(width: scaled(6), height: scaled(6))
                                .shadow(color: LineupStyle.liveStatus.opacity(0.8), radius: scaled(4))
                        }
                        Text(reveal.status.isEmpty ? (isLive ? "LIVE" : "—") : reveal.status.uppercased())
                            .font(.interDigits(scaled(10.5), .heavy))
                            .tracking(0.5)
                            .foregroundStyle(isLive ? Color.white : Color.white.opacity(0.76))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, scaled(10))
                    .padding(.vertical, scaled(4.5))
                    .background(
                        isLive ? Color.black.opacity(0.42) : Color.black.opacity(0.32),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            isLive ? LineupStyle.liveStatus.opacity(0.45) : Color.white.opacity(0.14),
                            lineWidth: scaled(0.8)
                        )
                    )

                    Text(game.league.rawValue.uppercased())
                        .font(.inter(scaled(9.5), .heavy))
                        .tracking(0.8)
                        .foregroundStyle(Color.white.opacity(0.50))
                }
                .frame(maxWidth: .infinity)

                Text("\(reveal.homeScore)")
                    .font(.interDigits(scaled(compact ? 30 : 36), .black))
                    .foregroundStyle(reveal.homeScore >= reveal.awayScore ? Color.white : Color.white.opacity(0.54))
                    .contentTransition(.numericText())
                    .animation(.spring(response: 0.32, dampingFraction: 0.85), value: reveal.homeScore)

                teamColumn(
                    logo: game.homeLogo.isEmpty ? (reveal.home.logo ?? "") : game.homeLogo,
                    code: homeCode,
                    record: reveal.homeRecord,
                    leading: reveal.homeScore > reveal.awayScore
                )
            }
            .padding(.horizontal, scaled(14))
            .padding(.vertical, scaled(compact ? 14 : 18))

            // Period-by-period linescore strip
            if hasLinescores {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 0.75)

                linescoreGrid
                    .padding(.horizontal, scaled(14))
                    .padding(.vertical, scaled(10))
                    .background(Color.black.opacity(0.28))
            }
        }
        .background {
            ZStack {
                Color(red: 0.075, green: 0.08, blue: 0.10)
                // Colliding dual-team-color wash (no black gap in the middle)
                LinearGradient(
                    stops: [
                        .init(color: awayTint.opacity(0.44), location: 0.0),
                        .init(color: awayTint.opacity(0.26), location: 0.44),
                        .init(color: homeTint.opacity(0.26), location: 0.56),
                        .init(color: homeTint.opacity(0.44), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                // Edge ghost logos for signature Lineup broadcast depth
                HStack {
                    TeamBadge(url: game.awayLogo, fallback: awayCode, size: scaled(84))
                        .opacity(0.11)
                        .offset(x: scaled(-14))
                    Spacer()
                    TeamBadge(url: game.homeLogo, fallback: homeCode, size: scaled(84))
                        .opacity(0.11)
                        .offset(x: scaled(14))
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [awayTint.opacity(0.55), Color.white.opacity(0.14), homeTint.opacity(0.55)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                lineWidth: scaled(1)
            )
        )
        .shadow(color: .black.opacity(0.32), radius: scaled(14), y: scaled(6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(reveal.away.name) \(reveal.awayScore), \(reveal.home.name) \(reveal.homeScore), \(reveal.status)")
    }

    private func teamColumn(logo: String, code: String, record: String?, leading: Bool) -> some View {
        VStack(spacing: scaled(4)) {
            TeamBadge(url: logo, fallback: code, size: scaled(compact ? 34 : 40))
                .shadow(color: .black.opacity(0.35), radius: scaled(6), y: scaled(3))
            Text(code)
                .font(.inter(scaled(12), .black))
                .tracking(0.4)
                .foregroundStyle(leading ? Color.white : Color.white.opacity(0.78))
            if let record, !record.isEmpty {
                Text(record)
                    .font(.interDigits(scaled(10), .semibold))
                    .foregroundStyle(Color.white.opacity(0.50))
                    .lineLimit(1)
            }
        }
        .frame(width: scaled(compact ? 48 : 56))
    }

    private var linescoreGrid: some View {
        let headers = periodHeaders
        let maxPeriods = min(headers.count, 9)
        return VStack(spacing: scaled(5)) {
            HStack(spacing: 0) {
                Text("TEAM")
                    .font(.inter(scaled(9.5), .heavy))
                    .tracking(0.7)
                    .foregroundStyle(Color.white.opacity(0.42))
                    .frame(width: scaled(46), alignment: .leading)
                ForEach(0..<maxPeriods, id: \.self) { i in
                    Text(headers[i])
                        .font(.interDigits(scaled(10), .bold))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .frame(maxWidth: .infinity)
                }
                Text("T")
                    .font(.inter(scaled(10), .black))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .frame(width: scaled(30), alignment: .trailing)
            }
            linescoreRow(code: awayCode, values: Array(reveal.awayLinescores.prefix(maxPeriods)),
                         total: reveal.awayScore, leading: reveal.awayScore >= reveal.homeScore, accent: awayTint)
            linescoreRow(code: homeCode, values: Array(reveal.homeLinescores.prefix(maxPeriods)),
                         total: reveal.homeScore, leading: reveal.homeScore >= reveal.awayScore, accent: homeTint)
        }
    }

    private func linescoreRow(code: String, values: [String], total: Int, leading: Bool, accent: Color) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: scaled(5)) {
                Circle().fill(accent).frame(width: scaled(5), height: scaled(5))
                Text(code)
                    .font(.inter(scaled(11), .bold))
                    .foregroundStyle(leading ? Color.white : Color.white.opacity(0.68))
            }
            .frame(width: scaled(46), alignment: .leading)
            ForEach(Array(values.enumerated()), id: \.offset) { _, val in
                Text(val)
                    .font(.interDigits(scaled(11.5), .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .frame(maxWidth: .infinity)
            }
            Text("\(total)")
                .font(.interDigits(scaled(12.5), .black))
                .foregroundStyle(leading ? Color.white : Color.white.opacity(0.58))
                .frame(width: scaled(30), alignment: .trailing)
        }
    }
}

// MARK: - Upgraded Play-by-Play Row (Scoring Hero Cards + Clean Timeline Rows)

/// One play: when it happened, what it was, and the score it made.
struct GameStatsPlayRow: View {
    let play: GameStatsPlay
    let reveal: GameStatsReveal
    let game: SportsGame

    var body: some View {
        let isHome = play.teamID == reveal.home.id
        let isAway = play.teamID == reveal.away.id
        let teamColor = MobileTeamColor.readable(isHome ? reveal.home.color : (isAway ? reveal.away.color : nil))
        let accent = teamColor ?? (play.scoring ? LineupStyle.highlight : Color.white.opacity(0.24))
        let timeLabel = [play.period, play.clock].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        if play.scoring {
            // Elevated scoring-play hero card
            HStack(alignment: .top, spacing: scaled(11)) {
                if isHome || isAway {
                    TeamBadge(
                        url: isHome ? game.homeLogo : game.awayLogo,
                        fallback: isHome ? SportsGame.code(reveal.home.abbreviation, game.homeTeam)
                                         : SportsGame.code(reveal.away.abbreviation, game.awayTeam),
                        size: scaled(28)
                    )
                    .padding(.top, scaled(2))
                } else {
                    RoundedRectangle(cornerRadius: scaled(2))
                        .fill(accent)
                        .frame(width: scaled(3.5))
                }

                VStack(alignment: .leading, spacing: scaled(5)) {
                    HStack(spacing: scaled(7)) {
                        if !timeLabel.isEmpty {
                            Text(timeLabel)
                                .font(.interDigits(scaled(11), .heavy))
                                .foregroundStyle(Color.white.opacity(0.68))
                        }
                        if let badge = play.badge {
                            Text(badge)
                                .font(.interDigits(scaled(10.5), .black))
                                .foregroundStyle(.white)
                                .padding(.horizontal, scaled(8)).padding(.vertical, scaled(2.5))
                                .background(accent.opacity(0.85), in: Capsule())
                        } else {
                            Text("\(SportsGame.code(reveal.away.abbreviation, game.awayTeam)) \(play.awayScore) – \(play.homeScore) \(SportsGame.code(reveal.home.abbreviation, game.homeTeam))")
                                .font(.interDigits(scaled(10.5), .black))
                                .foregroundStyle(.white)
                                .padding(.horizontal, scaled(8)).padding(.vertical, scaled(2.5))
                                .background(accent.opacity(0.85), in: Capsule())
                        }
                        Spacer(minLength: 0)
                    }

                    Text(play.text)
                        .font(.inter(scaled(14), .semibold))
                        .foregroundStyle(.white)
                        .lineSpacing(scaled(2))
                        .fixedSize(horizontal: false, vertical: true)

                    if let context = play.drive, !context.isEmpty {
                        Text(context)
                            .font(.inter(scaled(11.5), .medium))
                            .foregroundStyle(Color.white.opacity(0.56))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, scaled(13))
            .padding(.vertical, scaled(12))
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: scaled(14), style: .continuous)
                        .fill(Color.white.opacity(0.055))
                    RoundedRectangle(cornerRadius: scaled(14), style: .continuous)
                        .fill(LinearGradient(
                            colors: [accent.opacity(0.22), accent.opacity(0.04)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: scaled(14), style: .continuous)
                    .strokeBorder(accent.opacity(0.36), lineWidth: scaled(0.85))
            )
            .padding(.horizontal, scaled(14))
            .padding(.vertical, scaled(4))
            .accessibilityElement(children: .combine)
        } else {
            // Crisp scannable regular play row
            HStack(alignment: .top, spacing: scaled(11)) {
                RoundedRectangle(cornerRadius: scaled(2))
                    .fill(accent.opacity(0.85))
                    .frame(width: scaled(3))
                    .padding(.vertical, scaled(2))

                VStack(alignment: .leading, spacing: scaled(3.5)) {
                    HStack(spacing: scaled(7)) {
                        if !timeLabel.isEmpty {
                            Text(timeLabel)
                                .font(.interDigits(scaled(11), .bold))
                                .foregroundStyle(Color.white.opacity(0.50))
                        }
                        if let badge = play.badge {
                            Text(badge)
                                .font(.interDigits(scaled(10.5), .bold))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .padding(.horizontal, scaled(7)).padding(.vertical, scaled(2))
                                .background(Color.white.opacity(0.09), in: Capsule())
                        }
                        Spacer(minLength: 0)
                        if play.seen == nil, (play.awayScore > 0 || play.homeScore > 0) {
                            Text("\(play.awayScore)–\(play.homeScore)")
                                .font(.interDigits(scaled(11), .semibold))
                                .foregroundStyle(Color.white.opacity(0.36))
                        }
                    }

                    Text(play.text)
                        .font(.inter(scaled(13.5), .regular))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineSpacing(scaled(1.5))
                        .fixedSize(horizontal: false, vertical: true)

                    if play.seen != nil, let context = play.drive, !context.isEmpty {
                        Text(context)
                            .font(.inter(scaled(11.5)))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, scaled(16))
            .padding(.vertical, scaled(10))
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Win Probability Momentum Card

/// Who is likely to win, as of the last play the picture has shown.
struct WinProbabilityBar: View {
    let reveal: GameStatsReveal
    let home: Double

    var body: some View {
        let away = max(0, min(1, 1 - home))
        let clampedHome = max(0, min(1, home))
        let awayColor = MobileTeamColor.readable(reveal.away.color) ?? Color.white.opacity(0.55)
        let homeColor = MobileTeamColor.readable(reveal.home.color) ?? LineupStyle.highlight

        VStack(spacing: scaled(8)) {
            HStack {
                HStack(spacing: scaled(5)) {
                    Circle().fill(awayColor).frame(width: scaled(6), height: scaled(6))
                    Text("\(reveal.away.abbreviation) \(Int((away * 100).rounded()))%")
                        .foregroundStyle(away >= clampedHome ? Color.white : Color.white.opacity(0.66))
                }
                Spacer()
                Text("WIN PROBABILITY")
                    .font(.inter(scaled(9.5), .heavy))
                    .tracking(0.9)
                    .foregroundStyle(Color.white.opacity(0.46))
                Spacer()
                HStack(spacing: scaled(5)) {
                    Text("\(Int((clampedHome * 100).rounded()))% \(reveal.home.abbreviation)")
                        .foregroundStyle(clampedHome >= away ? Color.white : Color.white.opacity(0.66))
                    Circle().fill(homeColor).frame(width: scaled(6), height: scaled(6))
                }
            }
            .font(.interDigits(scaled(12), .heavy))

            GeometryReader { proxy in
                let totalW = max(8, proxy.size.width)
                let splitW = max(scaled(6), min(totalW - scaled(6), totalW * away))
                HStack(spacing: scaled(2.5)) {
                    Capsule()
                        .fill(LinearGradient(colors: [awayColor.opacity(0.75), awayColor], startPoint: .leading, endPoint: .trailing))
                        .frame(width: splitW)
                    Capsule()
                        .fill(LinearGradient(colors: [homeColor, homeColor.opacity(0.75)], startPoint: .leading, endPoint: .trailing))
                }
            }
            .frame(height: scaled(7))
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: home)
        }
        .padding(.horizontal, scaled(14))
        .padding(.vertical, scaled(11))
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: scaled(14), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: scaled(14), style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: scaled(0.8))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Win probability: \(reveal.away.name) \(Int((away * 100).rounded())) percent, \(reveal.home.name) \(Int((clampedHome * 100).rounded())) percent")
    }
}

// MARK: - Head-to-Head Visual Team Stat Comparison Row

/// Visual dual-team comparison bar for a team total (FG%, Yards, Shots, Possession, etc.).
struct GameStatsComparisonRow: View {
    let line: GameStatsLine
    let awayColor: Color
    let homeColor: Color

    private var awayValue: Double? { Self.numericValue(line.away) }
    private var homeValue: Double? { Self.numericValue(line.home) }

    private var awayLeads: Bool {
        guard let a = awayValue, let h = homeValue else { return false }
        return a > h
    }

    private var homeLeads: Bool {
        guard let a = awayValue, let h = homeValue else { return false }
        return h > a
    }

    private var ratios: (away: Double, home: Double)? {
        guard let a = awayValue, let h = homeValue, a >= 0, h >= 0, (a + h) > 0 else { return nil }
        let total = a + h
        return (a / total, h / total)
    }

    var body: some View {
        VStack(spacing: scaled(7)) {
            HStack(spacing: scaled(8)) {
                Text(line.away)
                    .font(.interDigits(scaled(14.5), awayLeads ? .heavy : .semibold))
                    .foregroundStyle(awayLeads ? Color.white : Color.white.opacity(0.62))
                    .frame(minWidth: scaled(64), alignment: .leading)

                Text(line.label)
                    .font(.inter(scaled(12), .semibold))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)

                Text(line.home)
                    .font(.interDigits(scaled(14.5), homeLeads ? .heavy : .semibold))
                    .foregroundStyle(homeLeads ? Color.white : Color.white.opacity(0.62))
                    .frame(minWidth: scaled(64), alignment: .trailing)
            }

            if let ratios {
                GeometryReader { geo in
                    let half = max(4, (geo.size.width - scaled(4)) / 2)
                    HStack(spacing: scaled(4)) {
                        // Away bar grows leftward from center
                        ZStack(alignment: .trailing) {
                            Capsule().fill(Color.white.opacity(0.07))
                            Capsule()
                                .fill(awayLeads ? awayColor : awayColor.opacity(0.48))
                                .frame(width: max(scaled(4), half * ratios.away))
                        }
                        .frame(width: half)

                        // Home bar grows rightward from center
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.07))
                            Capsule()
                                .fill(homeLeads ? homeColor : homeColor.opacity(0.48))
                                .frame(width: max(scaled(4), half * ratios.home))
                        }
                        .frame(width: half)
                    }
                }
                .frame(height: scaled(5))
            }
        }
        .padding(.horizontal, scaled(14))
        .padding(.vertical, scaled(11))
    }

    /// Extracts a comparable number from strings like "48.2%", "342", "18-35" (uses made/first), "31:45" (minutes).
    static func numericValue(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":")
            if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
                return m * 60 + s
            }
        }
        let cleaned = trimmed.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: "")
        if let direct = Double(cleaned) { return direct }
        // Handle "18-35" or "18/35" shooting/completion splits by evaluating percentage if denominator > 0
        for sep in ["-", "/"] where cleaned.contains(sep) {
            let parts = cleaned.split(separator: Character(sep))
            if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 {
                return a / b
            }
        }
        return nil
    }
}

// MARK: - Leader Card (with Athlete Headshot & Team Accent)

struct GameStatsLeaderCard: View {
    let leader: GameStatsLeader
    let teamLogo: String
    let teamCode: String
    let teamColor: Color

    var body: some View {
        HStack(spacing: scaled(12)) {
            // Circular athlete headshot with clean team badge fallback
            ZStack {
                Circle()
                    .fill(teamColor.opacity(0.22))
                if let raw = leader.headshot, let url = URL(string: raw) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            TeamBadge(url: teamLogo, fallback: teamCode, size: scaled(26))
                        }
                    }
                } else {
                    TeamBadge(url: teamLogo, fallback: teamCode, size: scaled(26))
                }
            }
            .frame(width: scaled(44), height: scaled(44))
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(teamColor.opacity(0.65), lineWidth: scaled(1.4)))

            VStack(alignment: .leading, spacing: scaled(3)) {
                HStack(spacing: scaled(6)) {
                    Text(leader.category.uppercased())
                        .font(.inter(scaled(9.5), .heavy))
                        .tracking(0.7)
                        .foregroundStyle(teamColor)
                    if let pos = leader.position, !pos.isEmpty {
                        Text(leader.jersey.map { "\(pos) #\($0)" } ?? pos)
                            .font(.interDigits(scaled(9.5), .bold))
                            .foregroundStyle(Color.white.opacity(0.46))
                    }
                }
                Text(leader.athlete)
                    .font(.inter(scaled(15), .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(leader.value)
                    .font(.interDigits(scaled(12.5), .semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            TeamBadge(url: teamLogo, fallback: teamCode, size: scaled(22))
                .opacity(0.75)
        }
        .padding(.horizontal, scaled(13))
        .padding(.vertical, scaled(11))
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: scaled(16), style: .continuous)
                    .fill(Color.white.opacity(0.045))
                RoundedRectangle(cornerRadius: scaled(16), style: .continuous)
                    .fill(LinearGradient(
                        colors: [teamColor.opacity(0.14), Color.clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: scaled(16), style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: scaled(0.8))
        )
    }
}

// MARK: - Individual Player Box Score Table (Away / Home Switcher + Clean Grid)

struct GameStatsPlayerBoxView: View {
    let reveal: GameStatsReveal
    let game: SportsGame
    @Binding var selectedHomeTeam: Bool

    private var awayCode: String { SportsGame.code(reveal.away.abbreviation, game.awayTeam) }
    private var homeCode: String { SportsGame.code(reveal.home.abbreviation, game.homeTeam) }
    private var awayColor: Color { MobileTeamColor.readable(reveal.away.color) ?? Color.white.opacity(0.7) }
    private var homeColor: Color { MobileTeamColor.readable(reveal.home.color) ?? LineupStyle.highlight }

    private var activeTeamID: String { selectedHomeTeam ? reveal.home.id : reveal.away.id }
    private var activeColor: Color { selectedHomeTeam ? homeColor : awayColor }
    private var activeGroups: [GameStatsPlayerGroup] {
        reveal.playerBoxes.first(where: { $0.teamID == activeTeamID })?.groups
            ?? reveal.playerBoxes.first?.groups
            ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: scaled(14)) {
            // Away / Home Team Switcher
            HStack(spacing: scaled(8)) {
                teamToggleButton(
                    code: awayCode,
                    name: reveal.away.name,
                    logo: game.awayLogo,
                    color: awayColor,
                    selected: !selectedHomeTeam
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedHomeTeam = false }
                }
                teamToggleButton(
                    code: homeCode,
                    name: reveal.home.name,
                    logo: game.homeLogo,
                    color: homeColor,
                    selected: selectedHomeTeam
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedHomeTeam = true }
                }
            }
            .padding(.horizontal, scaled(14))

            ForEach(activeGroups) { group in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(group.name.uppercased())
                            .font(.inter(scaled(10.5), .heavy))
                            .tracking(0.8)
                            .foregroundStyle(activeColor)
                        Spacer()
                    }
                    .padding(.horizontal, scaled(14))
                    .padding(.top, scaled(12))
                    .padding(.bottom, scaled(8))

                    // Column header
                    HStack(spacing: scaled(4)) {
                        Text("PLAYER")
                            .font(.inter(scaled(9.5), .heavy))
                            .tracking(0.6)
                            .foregroundStyle(Color.white.opacity(0.42))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(Array(group.columns.enumerated()), id: \.offset) { _, col in
                            Text(col)
                                .font(.interDigits(scaled(9.5), .heavy))
                                .foregroundStyle(Color.white.opacity(0.48))
                                .frame(width: scaled(42), alignment: .trailing)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .padding(.horizontal, scaled(14))
                    .padding(.bottom, scaled(7))

                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75)

                    ForEach(Array(group.players.enumerated()), id: \.element.id) { idx, player in
                        HStack(spacing: scaled(4)) {
                            HStack(spacing: scaled(6)) {
                                if player.starter {
                                    Circle()
                                        .fill(activeColor)
                                        .frame(width: scaled(4.5), height: scaled(4.5))
                                }
                                VStack(alignment: .leading, spacing: scaled(1)) {
                                    Text(player.name)
                                        .font(.inter(scaled(12.5), player.starter ? .bold : .medium))
                                        .foregroundStyle(player.starter ? Color.white : Color.white.opacity(0.82))
                                        .lineLimit(1)
                                    if let pos = player.position, !pos.isEmpty {
                                        Text(player.jersey.map { "\(pos) #\($0)" } ?? pos)
                                            .font(.interDigits(scaled(9.5), .medium))
                                            .foregroundStyle(Color.white.opacity(0.42))
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            ForEach(Array(player.stats.enumerated()), id: \.offset) { sIdx, val in
                                Text(val)
                                    .font(.interDigits(scaled(12), sIdx == 0 ? .bold : .medium))
                                    .foregroundStyle(sIdx == 0 ? Color.white : Color.white.opacity(0.76))
                                    .frame(width: scaled(42), alignment: .trailing)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                        }
                        .padding(.horizontal, scaled(14))
                        .padding(.vertical, scaled(8.5))
                        .lineupRowFocus()

                        if idx + 1 < group.players.count {
                            Rectangle()
                                .fill(Color.white.opacity(0.06))
                                .frame(height: 0.6)
                                .padding(.leading, scaled(14))
                        }
                    }
                }
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: scaled(16), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: scaled(16), style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: scaled(0.8))
                )
                .padding(.horizontal, scaled(14))
            }
        }
    }

    @ViewBuilder
    private func teamToggleButton(code: String, name: String, logo: String, color: Color,
                                  selected: Bool, action: @escaping () -> Void) -> some View {
        let face = HStack(spacing: scaled(7)) {
            TeamBadge(url: logo, fallback: code, size: scaled(20))
            Text(code)
                .font(.inter(scaled(13), .heavy))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity)
        .frame(height: scaled(38))
        .background {
            if selected {
                ZStack {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(color.opacity(0.28))
                }
            } else {
                Capsule().fill(Color.white.opacity(0.045))
            }
        }
        .overlay(
            Capsule().strokeBorder(selected ? color.opacity(0.65) : Color.white.opacity(0.08), lineWidth: scaled(selected ? 1.1 : 0.75))
        )

        #if os(tvOS)
        TVSelectable(scale: LineupStyle.controlLift, fillRadius: 24, drawsFocusChrome: false, action: action) {
            face
        }
        #else
        Button(action: action) { face }
            .buttonStyle(.plain)
        #endif
    }
}

// MARK: - Team Colors & tvOS Row Focus

/// A team's colour from its hex, lifted until it reads on dark surfaces.
enum MobileTeamColor {
    static func readable(_ hex: String?) -> Color? {
        guard var value = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "#", with: "")
        guard value.count == 6, let number = UInt64(value, radix: 16) else { return nil }
        var red = Double((number >> 16) & 0xff) / 255
        var green = Double((number >> 8) & 0xff) / 255
        var blue = Double(number & 0xff) / 255
        let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
        if luminance < 0.45 {
            let mix = (0.45 - luminance) / max(0.01, 1 - luminance)
            red += (1 - red) * mix; green += (1 - green) * mix; blue += (1 - blue) * mix
        }
        return Color(red: red, green: green, blue: blue)
    }

    /// Deeper, richer team color ideal for colliding gradient backgrounds (keeps dark navy/crimson rich).
    static func vivid(_ hex: String?) -> Color? {
        guard var value = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "#", with: "")
        guard value.count == 6, let number = UInt64(value, radix: 16) else { return nil }
        var red = Double((number >> 16) & 0xff) / 255
        var green = Double((number >> 8) & 0xff) / 255
        var blue = Double(number & 0xff) / 255
        let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
        if luminance < 0.16 {
            let mix = (0.24 - luminance) / max(0.01, 1 - luminance)
            red += (1 - red) * mix; green += (1 - green) * mix; blue += (1 - blue) * mix
        }
        return Color(red: red, green: green, blue: blue)
    }
}

extension View {
    /// On the television, a row the remote can rest on, so a list of them
    /// scrolls under it; Select on it runs `onSelect`, where there is one.
    /// On the phone, the row as it is. `lifts` is off where the list is cut
    /// off at the row's own edges, so that growing would lose its ends.
    func lineupRowFocus(lifts: Bool = true, onSelect: (() -> Void)? = nil) -> some View {
        #if os(tvOS)
        return modifier(LineupRowFocus(lifts: lifts, onSelect: onSelect))
        #else
        return self
        #endif
    }
}

#if os(tvOS)
private struct LineupRowFocus: ViewModifier {
    let lifts: Bool
    let onSelect: (() -> Void)?
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .contentShape(shape)
            .lineupFocusLayer(focused, in: shape, lifts: lifts)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onTapGesture { onSelect?() }
            .animation(.easeOut(duration: 0.16), value: focused)
    }
}
#endif
