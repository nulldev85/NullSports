import Foundation

// A live game's own feed from ESPN -- its plays as they happen, each with the
// moment it happened, its box score, its leaders and its win probability --
// and the rule that keeps all of it behind the picture.
//
// The picture is behind the game: a provider's stream trails the broadcast,
// which trails the field. ESPN is behind the game too, by less. Shown as it
// arrives, the feed would tell the viewer what is about to happen on their
// screen. So nothing here is shown when it arrives: everything is held until
// the moment the viewer's picture reaches it, and only then revealed.
//
// Foundation only, so the checks in Tests/ can compile it on its own.

/// What the feed needs to know about the game: where ESPN files it.
struct GameStatsTarget: Hashable, Sendable {
    let sport: String
    let league: String
    let eventID: String

    var summaryURL: URL {
        var parts = URLComponents(string: "https://site.api.espn.com/apis/site/v2/sports/\(sport)/\(league)/summary")!
        parts.queryItems = [URLQueryItem(name: "event", value: eventID)]
        return parts.url!
    }
}

struct GameStatsTeam: Equatable, Sendable {
    let id: String
    let abbreviation: String
    let name: String
    let logo: String?
    let color: String?

    /// The sides of a feed that has none: a race is not two teams.
    static let nobody = GameStatsTeam(id: "", abbreviation: "", name: "", logo: nil, color: nil)
}

/// One play, with the moment it happened on the field.
struct GameStatsPlay: Identifiable, Equatable, Sendable {
    let id: String
    let sequence: Int
    let text: String
    /// "Q3", "2nd", "Top 7th".
    let period: String
    let clock: String?
    /// When it happened, by ESPN's account. Nil where ESPN doesn't say.
    let wallclock: Date?
    let scoring: Bool
    let awayScore: Int
    let homeScore: Int
    /// The team it belongs to, for its colour.
    let teamID: String?
    /// Football: the drive it was part of, "8 plays, 75 yards, 4:12". A
    /// tennis tournament or a fight card: which match or fight it was.
    let drive: String?
    /// For a play worked out by comparing two fetches rather than read from
    /// the feed: it happened after the first came, and by the time the
    /// second did.
    var seen: ClosedRange<Date>? = nil
    /// What its highlight says, where that is not a score: "5–4", "KO/TKO".
    var badge: String? = nil
    /// The match or fight it belongs to, on a board of several.
    var group: String? = nil
    /// The clock in seconds, as ESPN keeps it: time left in the period, or
    /// for soccer and hockey time gone. What Auto Sync matches the clock on
    /// screen to.
    var clockSeconds: Double? = nil
    /// The period by number, as the summary's own status counts it.
    var periodNumber: Int = 0

    /// When it happened, where that is known without the timeline: ESPN's
    /// own time, or the end of the window it was found in.
    var timedMoment: Date? { wallclock ?? seen?.upperBound }
}

/// A team total, the away side's and the home side's.
struct GameStatsLine: Equatable, Sendable {
    let label: String
    let away: String
    let home: String
}

struct GameStatsLeader: Equatable, Sendable {
    let category: String
    let athlete: String
    let teamID: String
    let value: String
    var headshot: String? = nil
    var position: String? = nil
    var jersey: String? = nil
}

/// One player's stat line in the individual box score.
struct GameStatsPlayerRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let position: String?
    let jersey: String?
    let headshot: String?
    let starter: Bool
    let stats: [String]
}

/// One stat table group for a team (e.g. Starters/Bench in NBA, Passing/Rushing/Receiving in NFL).
struct GameStatsPlayerGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let columns: [String]
    let players: [GameStatsPlayerRow]
}

/// All individual player box-score groups for one team.
struct GameStatsTeamPlayers: Identifiable, Equatable, Sendable {
    let teamID: String
    let groups: [GameStatsPlayerGroup]
    var id: String { teamID }
}

/// The game as one fetch found it: its score, its clock and its totals.
struct GameStatsSnapshot: Equatable, Sendable {
    /// When the fetch came back.
    let receivedAt: Date
    /// "pre", "in" or "post".
    let state: String
    let period: Int
    /// ESPN's own short status: "4:52 - 1st", "Final".
    let status: String
    let clock: String?
    let awayScore: Int
    let homeScore: Int
    let lines: [GameStatsLine]
    let leaders: [GameStatsLeader]
    /// Period-by-period scoring (Q1..Q4, 1st..3rd, innings).
    var awayLinescores: [String] = []
    var homeLinescores: [String] = []
    /// Team records (e.g. "12-4").
    var awayRecord: String? = nil
    var homeRecord: String? = nil
    /// Individual player box scores grouped by team.
    var playerBoxes: [GameStatsTeamPlayers] = []
    /// The moment on the field these totals stand for: the latest play the
    /// same fetch carried, when they agree on the score, else the moment
    /// the fetch came. Set as the fetch is taken in.
    var eventTime: Date? = nil
    /// Its moment is when the fetch came, not a play's: its clock is then
    /// one the picture has reached by the time it shows.
    var timedByFetch = false
    /// A scoreboard-only feed's whole account: a draw, a card, a race.
    var board: GameStatsBoard? = nil
    /// How old the answer may already have been when it came: ESPN serves
    /// a copy from its cache for up to ten seconds.
    var staleness: TimeInterval = 0
    /// When these totals may be shown, at a stream with no delay.
    var moment: Date { eventTime ?? receivedAt }
}

/// One fetch, parsed.
struct GameStatsReport: Sendable {
    let away: GameStatsTeam
    let home: GameStatsTeam
    let snapshot: GameStatsSnapshot
    let plays: [GameStatsPlay]
    /// Home's chance of winning after a play, by play.
    let winProbability: [String: Double]
}

extension GameStatsReport {
    /// A board as a report: its plays are worked out as it is taken in,
    /// against the board before it.
    init(board: GameStatsBoard, receivedAt: Date, staleness: TimeInterval = 0) {
        var away = GameStatsTeam.nobody, home = GameStatsTeam.nobody
        var scores = (away: 0, home: 0)
        let state: String, status: String
        switch board {
        case .tennis(let draw):
            if let match = draw.focused {
                away = match.away; home = match.home
                scores = (match.awaySets, match.homeSets)
                state = match.state; status = match.status
            } else {
                let live = draw.live.count
                state = live > 0 ? "in" : (draw.matches.contains { $0.state == "pre" } ? "pre" : "post")
                status = live == 0 ? "" : (live == 1 ? "1 match live" : "\(live) matches live")
            }
        case .card(let card):
            if let headline = card.headline { away = headline.away; home = headline.home }
            state = card.live != nil ? "in"
                : (card.bouts.allSatisfy { $0.state == "post" } ? "post"
                   : (card.bouts.contains { $0.state == "post" } ? "in" : "pre"))
            status = card.status
        case .race(let race):
            state = race.state; status = race.status
        }
        self.init(away: away, home: home,
                  snapshot: GameStatsSnapshot(receivedAt: receivedAt, state: state, period: 0, status: status,
                                              clock: nil, awayScore: scores.away, homeScore: scores.home,
                                              lines: [], leaders: [], board: board, staleness: staleness),
                  plays: [], winProbability: [:])
    }
}

// MARK: - Reading ESPN's summary

enum GameStatsParser {
    private static let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let iso = ISO8601DateFormatter()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return iso.date(from: text) ?? isoWithFraction.date(from: text)
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// Nil unless both teams and the status are there: a reply that can't say
    /// who is playing says nothing worth showing.
    static func parse(_ data: Data, sport: String, receivedAt: Date, staleness: TimeInterval = 0) -> GameStatsReport? {
        guard data.count <= 8_000_000,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let header = root["header"] as? [String: Any],
              let competition = (header["competitions"] as? [[String: Any]])?.first,
              let competitors = competition["competitors"] as? [[String: Any]],
              let status = competition["status"] as? [String: Any] else { return nil }

        var away: (team: GameStatsTeam, score: Int, linescores: [String], record: String?)?
        var home: (team: GameStatsTeam, score: Int, linescores: [String], record: String?)?
        for competitor in competitors {
            guard let team = competitor["team"] as? [String: Any], let id = string(team["id"]) else { continue }
            let logo = string(team["logo"])
                ?? ((team["logos"] as? [[String: Any]])?.first.flatMap { string($0["href"]) })
            let parsed = GameStatsTeam(id: id,
                                       abbreviation: string(team["abbreviation"]) ?? "",
                                       name: string(team["displayName"]) ?? string(team["name"]) ?? "",
                                       logo: logo, color: string(team["color"]))
            let score = int(competitor["score"]) ?? 0
            let periodScores: [String] = (competitor["linescores"] as? [[String: Any]] ?? []).compactMap { entry in
                if let disp = string(entry["displayValue"]) { return disp }
                if let num = entry["value"] as? NSNumber { return "\(num.intValue)" }
                return nil
            }
            let record = (competitor["record"] as? [[String: Any]] ?? competitor["records"] as? [[String: Any]] ?? [])
                .first
                .flatMap { string($0["displayValue"]) ?? string($0["summary"]) }
            if string(competitor["homeAway"]) == "home" {
                home = (parsed, score, periodScores, record)
            } else {
                away = (parsed, score, periodScores, record)
            }
        }
        guard let away, let home else { return nil }

        let type = status["type"] as? [String: Any]
        let box = root["boxscore"] as? [String: Any]
        let snapshot = GameStatsSnapshot(
            receivedAt: receivedAt,
            state: string(type?["state"]) ?? "pre",
            period: int(status["period"]) ?? 0,
            status: string(type?["shortDetail"]) ?? string(type?["detail"]) ?? "",
            clock: string(status["displayClock"]),
            awayScore: away.score, homeScore: home.score,
            lines: lines(box, sport: sport, away: away.team.id, home: home.team.id),
            leaders: leaders(root["leaders"] as? [[String: Any]]),
            awayLinescores: away.linescores,
            homeLinescores: home.linescores,
            awayRecord: away.record,
            homeRecord: home.record,
            playerBoxes: playerBoxes(box, sport: sport),
            staleness: staleness)

        var probability: [String: Double] = [:]
        for entry in root["winprobability"] as? [[String: Any]] ?? [] {
            guard let play = string(entry["playId"]),
                  let value = (entry["homeWinPercentage"] as? NSNumber)?.doubleValue,
                  value.isFinite, value >= 0, value <= 1 else { continue }
            probability[play] = value
        }

        let plays = sport == "soccer" ? soccerPlays(root, away: away.team, home: home.team) : plays(root, sport: sport)
        return GameStatsReport(away: away.team, home: home.team, snapshot: snapshot,
                               plays: plays, winProbability: probability)
    }

    /// Team totals, side by side. Baseball files its totals in groups with
    /// no labels of their own, so a few are picked out and named.
    private static func lines(_ box: [String: Any]?, sport: String, away: String, home: String) -> [GameStatsLine] {
        guard let teams = box?["teams"] as? [[String: Any]] else { return [] }
        func totals(_ id: String) -> [(label: String, value: String)] {
            guard let entry = teams.first(where: { string(($0["team"] as? [String: Any])?["id"]) == id }),
                  let statistics = entry["statistics"] as? [[String: Any]] else { return [] }
            if sport == "soccer" {
                // The totals a match is talked about by, in that order, and
                // ESPN's fractions as the percentages they are.
                let wanted: [(name: String, label: String, percent: Bool)] = [
                    ("possessionPct", "Possession", true), ("totalShots", "Shots", false),
                    ("shotsOnTarget", "Shots on Target", false), ("wonCorners", "Corners", false),
                    ("saves", "Saves", false), ("foulsCommitted", "Fouls", false),
                    ("yellowCards", "Yellow Cards", false), ("redCards", "Red Cards", false),
                    ("offsides", "Offsides", false), ("totalPasses", "Passes", false),
                    ("passPct", "Pass Accuracy", true)]
                return wanted.compactMap { want in
                    guard let stat = statistics.first(where: { string($0["name"]) == want.name }),
                          let value = string(stat["displayValue"]) else { return nil }
                    guard want.percent, let number = Double(value) else { return (want.label, value) }
                    return (want.label, "\(Int((number <= 1 ? number * 100 : number).rounded()))%")
                }
            }
            if sport == "baseball" {
                let wanted: [(group: String, name: String, label: String)] = [
                    ("batting", "hits", "Hits"), ("batting", "homeRuns", "Home Runs"),
                    ("batting", "RBIs", "RBI"), ("batting", "walks", "Walks"),
                    ("batting", "strikeouts", "Strikeouts"), ("fielding", "errors", "Errors"),
                    ("pitching", "pitches", "Pitches")]
                return wanted.compactMap { want in
                    guard let group = statistics.first(where: { string($0["name"]) == want.group }),
                          let stat = (group["stats"] as? [[String: Any]])?.first(where: { string($0["name"]) == want.name }),
                          let value = string(stat["displayValue"]) else { return nil }
                    return (want.label, value)
                }
            }
            return statistics.compactMap { stat in
                guard let label = string(stat["label"]) ?? string(stat["displayName"]),
                      let value = string(stat["displayValue"]) else { return nil }
                return (label, value)
            }
        }
        let awayTotals = totals(away)
        let homeTotals = Dictionary(totals(home).map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first })
        return awayTotals.compactMap { total in
            homeTotals[total.label].map { GameStatsLine(label: total.label, away: total.value, home: $0) }
        }
    }

    private static func leaders(_ teams: [[String: Any]]?) -> [GameStatsLeader] {
        var found: [GameStatsLeader] = []
        for team in teams ?? [] {
            guard let teamID = string((team["team"] as? [String: Any])?["id"]) else { continue }
            for category in team["leaders"] as? [[String: Any]] ?? [] {
                guard let name = string(category["displayName"]),
                      let top = (category["leaders"] as? [[String: Any]])?.first,
                      let athlete = top["athlete"] as? [String: Any],
                      let who = string(athlete["shortName"]) ?? string(athlete["displayName"]),
                      let value = string(top["displayValue"]) else { continue }
                let headshot = (athlete["headshot"] as? [String: Any]).flatMap { string($0["href"]) }
                    ?? string(athlete["headshot"])
                let pos = (athlete["position"] as? [String: Any]).flatMap { string($0["abbreviation"]) }
                let jersey = string(athlete["jersey"])
                found.append(GameStatsLeader(
                    category: name,
                    athlete: who,
                    teamID: teamID,
                    value: value,
                    headshot: headshot,
                    position: pos,
                    jersey: jersey
                ))
            }
        }
        return found
    }

    /// Individual player box scores from ESPN's `boxscore.players`, selecting the
    /// highest-signal columns per sport so tables stay crisp and scannable.
    private static func playerBoxes(_ box: [String: Any]?, sport: String) -> [GameStatsTeamPlayers] {
        guard let teamEntries = box?["players"] as? [[String: Any]] else { return [] }
        var result: [GameStatsTeamPlayers] = []

        for entry in teamEntries {
            guard let teamID = string((entry["team"] as? [String: Any])?["id"]),
                  let statGroups = entry["statistics"] as? [[String: Any]] else { continue }

            var groups: [GameStatsPlayerGroup] = []
            for (gIdx, group) in statGroups.enumerated() {
                let rawLabels = (group["labels"] as? [String]) ?? (group["names"] as? [String]) ?? []
                let athletes = group["athletes"] as? [[String: Any]] ?? []
                guard !rawLabels.isEmpty, !athletes.isEmpty else { continue }

                let groupName = string(group["text"]) ?? string(group["name"]) ?? ""
                let pickedIndices = preferredColumnIndices(labels: rawLabels, sport: sport, groupName: groupName)
                guard !pickedIndices.isEmpty else { continue }
                let columns = pickedIndices.map { rawLabels[$0] }

                var rows: [GameStatsPlayerRow] = []
                for (aIdx, item) in athletes.enumerated() {
                    if item["didNotPlay"] as? Bool == true { continue }
                    guard let athlete = item["athlete"] as? [String: Any],
                          let name = string(athlete["shortName"]) ?? string(athlete["displayName"]) else { continue }
                    let rawStats = item["stats"] as? [String] ?? []
                    guard !rawStats.isEmpty else { continue }
                    let values = pickedIndices.map { $0 < rawStats.count ? rawStats[$0] : "—" }
                    if values.allSatisfy({ $0 == "—" || $0.isEmpty }) { continue }
                    let headshot = (athlete["headshot"] as? [String: Any]).flatMap { string($0["href"]) }
                        ?? string(athlete["headshot"])
                    let pos = (athlete["position"] as? [String: Any]).flatMap { string($0["abbreviation"]) }
                    let jersey = string(athlete["jersey"])
                    let starter = item["starter"] as? Bool ?? false
                    let id = string(athlete["id"]) ?? "\(teamID)-\(gIdx)-\(aIdx)"
                    rows.append(GameStatsPlayerRow(
                        id: id,
                        name: name,
                        position: pos,
                        jersey: jersey,
                        headshot: headshot,
                        starter: starter,
                        stats: values
                    ))
                }
                guard !rows.isEmpty else { continue }
                let title = formattedGroupTitle(groupName, sport: sport)
                groups.append(GameStatsPlayerGroup(
                    id: "\(teamID)-\(gIdx)-\(title)",
                    name: title,
                    columns: columns,
                    players: Array(rows.prefix(18))
                ))
            }
            if !groups.isEmpty {
                result.append(GameStatsTeamPlayers(teamID: teamID, groups: groups))
            }
        }
        return result
    }

    private static func preferredColumnIndices(labels: [String], sport: String, groupName: String) -> [Int] {
        let lower = labels.map { $0.lowercased() }
        let preferred: [String]
        let g = groupName.lowercased()
        switch sport {
        case "basketball":
            preferred = ["pts", "reb", "ast", "fg", "min"]
        case "football":
            if g.contains("pass") { preferred = ["c/att", "yds", "td", "int", "qbr"] }
            else if g.contains("rush") { preferred = ["car", "yds", "avg", "td", "long"] }
            else if g.contains("receiv") { preferred = ["rec", "yds", "avg", "td", "tgts"] }
            else if g.contains("defen") { preferred = ["tot", "solo", "sacks", "tfl", "pd"] }
            else { preferred = [] }
        case "hockey":
            if g.contains("goalie") { preferred = ["sa", "ga", "sv", "sv%", "toi"] }
            else { preferred = ["g", "a", "sog", "+/-", "toi"] }
        case "baseball":
            if g.contains("pitch") { preferred = ["ip", "h", "er", "k", "bb"] }
            else { preferred = ["ab", "h", "r", "rbi", "hr"] }
        default:
            preferred = []
        }

        var chosen: [Int] = []
        for want in preferred {
            if let idx = lower.firstIndex(of: want), !chosen.contains(idx) {
                chosen.append(idx)
            }
        }
        if chosen.isEmpty {
            chosen = Array(0..<min(5, labels.count))
        }
        return Array(chosen.prefix(5))
    }

    private static func formattedGroupTitle(_ raw: String, sport: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return sport == "basketball" ? "Box Score" : "Players"
        }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    static func periodLabel(sport: String, number: Int, half: String?) -> String {
        guard number > 0 else { return "" }
        func ordinal(_ n: Int) -> String {
            switch n % 100 {
            case 11, 12, 13: return "\(n)th"
            default:
                switch n % 10 {
                case 1: return "\(n)st"
                case 2: return "\(n)nd"
                case 3: return "\(n)rd"
                default: return "\(n)th"
                }
            }
        }
        switch sport {
        case "football", "basketball": return number > 4 ? (number == 5 ? "OT" : "\(number - 4)OT") : "Q\(number)"
        case "hockey": return number > 3 ? (number == 4 ? "OT" : "SO") : ordinal(number)
        case "soccer":
            switch number {
            case 1: return "1H"
            case 2: return "2H"
            case 3, 4: return "ET"
            default: return "Pens"
            }
        case "baseball":
            let side = half?.lowercased()
            let prefix = side == "top" ? "Top " : side == "bottom" ? "Bot " : side == "end" ? "End " : side == "middle" ? "Mid " : ""
            return prefix + ordinal(number)
        default: return ordinal(number)
        }
    }

    /// Every play, oldest first. Football's sit inside its drives; baseball's
    /// are pitch by pitch, of which only each at-bat's outcome is kept.
    private static func plays(_ root: [String: Any], sport: String) -> [GameStatsPlay] {
        var result: [GameStatsPlay] = []
        func play(_ raw: [String: Any], team fallbackTeam: String? = nil, drive: String? = nil) -> GameStatsPlay? {
            guard let id = string(raw["id"]), let text = string(raw["text"]) else { return nil }
            let period = raw["period"] as? [String: Any]
            let clock = (raw["clock"] as? [String: Any]).flatMap { string($0["displayValue"]) }
            let clockValue = ((raw["clock"] as? [String: Any])?["value"] as? NSNumber)?.doubleValue
            return GameStatsPlay(
                id: id,
                sequence: int(raw["sequenceNumber"]) ?? Int(id.suffix(9)) ?? 0,
                text: text,
                period: periodLabel(sport: sport, number: int(period?["number"]) ?? 0, half: string(period?["type"])),
                clock: sport == "baseball" ? nil : clock,
                wallclock: date(raw["wallclock"]),
                scoring: raw["scoringPlay"] as? Bool ?? false,
                awayScore: int(raw["awayScore"]) ?? 0,
                homeScore: int(raw["homeScore"]) ?? 0,
                teamID: string((raw["team"] as? [String: Any])?["id"]) ?? fallbackTeam,
                drive: drive,
                clockSeconds: sport == "baseball" ? nil : clockValue ?? clock.flatMap(clockSeconds),
                periodNumber: int(period?["number"]) ?? 0)
        }
        if let drives = root["drives"] as? [String: Any] {
            var all = drives["previous"] as? [[String: Any]] ?? []
            if let current = drives["current"] as? [String: Any] { all.append(current) }
            var seen = Set<String>()
            for drive in all {
                let team = string((drive["team"] as? [String: Any])?["id"])
                let description = string(drive["description"])
                for raw in drive["plays"] as? [[String: Any]] ?? [] {
                    guard let parsed = play(raw, team: team, drive: description), seen.insert(parsed.id).inserted else { continue }
                    result.append(parsed)
                }
            }
        } else {
            for raw in root["plays"] as? [[String: Any]] ?? [] {
                if sport == "baseball" {
                    let kind = string((raw["type"] as? [String: Any])?["type"]) ?? ""
                    let scoring = raw["scoringPlay"] as? Bool ?? false
                    guard scoring || ["play-result", "end-inning", "stolen-base"].contains(kind) else { continue }
                }
                if sport == "basketball",
                   (string((raw["type"] as? [String: Any])?["text"]) ?? "").lowercased().contains("substitution") { continue }
                if let parsed = play(raw) { result.append(parsed) }
            }
        }
        return result.sorted { $0.sequence < $1.sequence }
    }

    /// "10:55" as 655 seconds; nil for anything else -- "45.2", "6'".
    static func clockSeconds(_ display: String) -> Double? {
        let parts = display.split(separator: ":")
        guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]),
              (0..<60).contains(seconds) else { return nil }
        return Double(minutes * 60 + seconds)
    }

    /// Soccer's plays are its commentary -- every shot, corner, card and
    /// change, each with the moment it happened -- and any key event the
    /// commentary missed. Goals carry no running score, so it is counted.
    private static func soccerPlays(_ root: [String: Any], away: GameStatsTeam, home: GameStatsTeam) -> [GameStatsPlay] {
        let keyEvents = root["keyEvents"] as? [[String: Any]] ?? []
        let goals = Set(keyEvents.filter { $0["scoringPlay"] as? Bool == true }.compactMap { string($0["id"]) })
        var entries: [(raw: [String: Any], text: String?)] = []
        var ids = Set<String>()
        for entry in root["commentary"] as? [[String: Any]] ?? [] {
            guard let play = entry["play"] as? [String: Any], let id = string(play["id"]),
                  ids.insert(id).inserted else { continue }
            entries.append((play, string(entry["text"])))
        }
        for event in keyEvents {
            guard let id = string(event["id"]), ids.insert(id).inserted else { continue }
            entries.append((event, nil))
        }
        let ordered = entries.enumerated()
            .map { (at: date($0.element.raw["wallclock"]) ?? .distantFuture, offset: $0.offset, entry: $0.element) }
            .sorted { ($0.at, $0.offset) < ($1.at, $1.offset) }
            .map(\.entry)

        func side(_ raw: [String: Any]) -> GameStatsSide? {
            let team = raw["team"] as? [String: Any]
            if let id = string(team?["id"]) { return id == home.id ? .home : (id == away.id ? .away : nil) }
            let name = string(team?["displayName"])
            return name == home.name ? .home : (name == away.name ? .away : nil)
        }
        var score = (away: 0, home: 0)
        var result: [GameStatsPlay] = []
        for (index, entry) in ordered.enumerated() {
            let raw = entry.raw
            guard let id = string(raw["id"]), let text = entry.text ?? string(raw["text"]) else { continue }
            let kind = string((raw["type"] as? [String: Any])?["type"])?.lowercased() ?? ""
            let shootout = raw["shootout"] as? Bool == true
            let scoring = !shootout && (raw["scoringPlay"] as? Bool == true || goals.contains(id))
            let team = side(raw)
            if scoring {
                if let stated = statedScore(text, away: away.name, home: home.name) {
                    score = stated
                } else if let team {
                    // An own goal counts for the other side.
                    let credited: GameStatsSide = kind.contains("own") ? (team == .away ? .home : .away) : team
                    if credited == .away { score.away += 1 } else { score.home += 1 }
                }
            }
            let period = raw["period"] as? [String: Any]
            result.append(GameStatsPlay(
                id: id, sequence: index, text: text,
                period: periodLabel(sport: "soccer", number: int(period?["number"]) ?? 0, half: nil),
                clock: (raw["clock"] as? [String: Any]).flatMap { string($0["displayValue"]) },
                wallclock: date(raw["wallclock"]), scoring: scoring,
                awayScore: score.away, homeScore: score.home,
                teamID: team.map { $0 == .away ? away.id : home.id }, drive: nil,
                clockSeconds: ((raw["clock"] as? [String: Any])?["value"] as? NSNumber)?.doubleValue))
        }
        return result
    }

    /// "Goal! Leeds United 0, Manchester United 1." The score after a goal,
    /// as its commentary states it, whichever side it names first.
    static func statedScore(_ text: String, away: String, home: String) -> (away: Int, home: Int)? {
        guard !away.isEmpty, !home.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for (first, second, homeFirst) in [(home, away, true), (away, home, false)] {
            let pattern = NSRegularExpression.escapedPattern(for: first) + #" (\d+), "#
                + NSRegularExpression.escapedPattern(for: second) + #" (\d+)"#
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: text, range: range),
                  let one = Range(match.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
                  let two = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) }) else { continue }
            return homeFirst ? (two, one) : (one, two)
        }
        return nil
    }
}

// MARK: - Holding it back

/// What the viewer's picture has reached, and so what may be shown.
struct GameStatsReveal: Equatable, Sendable {
    var away: GameStatsTeam
    var home: GameStatsTeam
    var awayScore: Int
    var homeScore: Int
    var state: String
    var status: String
    /// Newest first.
    var plays: [GameStatsPlay]
    var lines: [GameStatsLine]
    var leaders: [GameStatsLeader]
    var homeWinProbability: Double?
    /// Period-by-period scoring (Q1..Q4, 1st..3rd, innings).
    var awayLinescores: [String] = []
    var homeLinescores: [String] = []
    var awayRecord: String? = nil
    var homeRecord: String? = nil
    var playerBoxes: [GameStatsTeamPlayers] = []
    /// No totals the picture has reached yet: every one fetched so far is
    /// still ahead of it.
    var catchingUp: Bool
    /// While catching up, how long until the picture reaches the first.
    var catchingUpFor: Int? = nil
    /// A scoreboard-only feed's account, as far as the picture has got.
    var board: GameStatsBoard? = nil
    /// The same, half a minute before: what a race's order has moved from.
    var earlierBoard: GameStatsBoard? = nil
    /// The newest board, ahead of the picture. Only for what is not on the
    /// viewer's screen: the other courts of a tournament.
    var latestBoard: GameStatsBoard? = nil
}

/// Everything the feed has said, each held to the moment on the field it
/// describes.
///
/// A play happened when ESPN says it did. The viewer's picture shows it
/// that long after, by however far the stream is behind live; so a play is
/// shown once now, less that delay, has passed the moment it happened.
/// Totals go with the plays they arrived with: a fetch's box score stands
/// for the moment of the latest play in the same fetch, and is shown when
/// that play is.
///
/// One delay for everything, in real seconds behind live, is what makes
/// syncing a single tap: the viewer says which play is on their screen
/// now, and the delay is how long ago that play happened.
struct GameStatsTimeline: Sendable {
    /// Long enough to reach back across a long pause.
    static let retention: TimeInterval = 3 * 60 * 60

    private(set) var away: GameStatsTeam?
    private(set) var home: GameStatsTeam?
    private(set) var snapshots: [GameStatsSnapshot] = []
    /// The clock counts down within a period (basketball, football), so of
    /// two clocks the lower is the later.
    var countsDown = false
    private var plays: [String: (play: GameStatsPlay, firstSeen: Date)] = [:]
    private var winProbability: [String: Double] = [:]
    /// Numbers for plays worked out from boards, which come without any.
    private var nextSequence = 0

    var isEmpty: Bool { snapshots.isEmpty }

    mutating func ingest(_ report: GameStatsReport) {
        away = report.away
        home = report.home
        let received = report.snapshot.receivedAt
        if let last = snapshots.last, last.receivedAt >= received {
            // Out of order: a slow reply overtaken by a faster one.
        } else {
            var snapshot = report.snapshot
            if let board = snapshot.board {
                snapshot.board = GameStatsBoardChanges.carryingServe(from: snapshots.last?.board, into: board)
            }
            let latest = report.plays.filter { ($0.wallclock ?? .distantFuture) <= received }
                .max { ($0.wallclock!, $0.sequence) < ($1.wallclock!, $1.sequence) }
            // ESPN's own score and clock run ahead of its plays: a play is
            // posted from twenty seconds to a minute after it happened, the
            // score and clock within seconds. A fetch past its latest play
            // -- another score, or the clock run on -- is as far on as the
            // moment it came, and held to that, or the score would be on
            // screen before the picture had it.
            let agrees = latest.map { play in
                play.awayScore == snapshot.awayScore && play.homeScore == snapshot.homeScore
                    && (snapshot.clock == nil || play.clock == snapshot.clock)
            } ?? false
            snapshot.timedByFetch = !agrees
            // Never earlier than the totals before it: the plays it carried
            // can't take the game backwards.
            snapshot.eventTime = max((agrees ? latest?.wallclock : nil) ?? received,
                                     snapshots.last?.moment ?? .distantPast)
            // A board says what happened only against the one before it:
            // after that one's account was taken -- which may have been
            // before it came -- and by the time this one came.
            if let board = snapshot.board, let previous = snapshots.last {
                let after = min(received, previous.receivedAt.addingTimeInterval(-previous.staleness))
                for play in GameStatsBoardChanges.plays(from: previous.board, to: board,
                                                        between: after...received,
                                                        sequence: nextSequence) where plays[play.id] == nil {
                    plays[play.id] = (play, received)
                    nextSequence = max(nextSequence, play.sequence + 1)
                }
            }
            snapshots.append(snapshot)
        }
        for play in report.plays {
            if let known = plays[play.id] {
                // ESPN corrects a play's text after the fact; it keeps the
                // moment it was first seen.
                plays[play.id] = (play, known.firstSeen)
            } else {
                plays[play.id] = (play, received)
            }
        }
        winProbability.merge(report.winProbability) { _, new in new }
        let oldest = received.addingTimeInterval(-Self.retention)
        if let first = snapshots.first, first.receivedAt < oldest {
            snapshots.removeAll { $0.receivedAt < oldest }
        }
    }

    /// When a play may be shown, at a stream with no delay: ESPN's own time
    /// for it, the fetch it was worked out by, or when it first came --
    /// never before it happened.
    static func moment(of play: GameStatsPlay, firstSeen: Date) -> Date {
        play.timedMoment ?? firstSeen
    }

    /// The game as of `cutoff`: now, less however far the picture is behind
    /// live.
    func reveal(at cutoff: Date) -> GameStatsReveal? {
        guard let away, let home else { return nil }
        let snapshot = snapshots.last { $0.moment <= cutoff }
        let shown = plays.values
            .filter { Self.moment(of: $0.play, firstSeen: $0.firstSeen) <= cutoff }
            .map { $0.play }
            .sorted { $0.sequence > $1.sequence }
        let lastPlay = shown.first
        let probability = shown.lazy.compactMap { winProbability[$0.id] }.first
        var status = snapshot?.status ?? ""
        if snapshot == nil, let lastPlay {
            status = [lastPlay.period, lastPlay.clock].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        } else if countsDown, let snapshot, let lastPlay {
            status = Self.status(of: snapshot, against: lastPlay)
        }
        var waiting: Int?
        if snapshot == nil, let first = snapshots.first {
            waiting = max(0, Int(first.moment.timeIntervalSince(cutoff).rounded(.up)))
        }
        // A board's sides are its headline's, as of what is shown.
        var sides = (away: away, home: home)
        if let snapshot, let board = snapshot.board {
            let report = GameStatsReport(board: board, receivedAt: snapshot.receivedAt)
            sides = (report.away, report.home)
        }
        var earlier: GameStatsBoard?
        if case .race? = snapshot?.board {
            earlier = snapshots.last { $0.moment <= cutoff.addingTimeInterval(-30) }?.board
        }
        return GameStatsReveal(
            away: sides.away, home: sides.home,
            awayScore: max(snapshot?.awayScore ?? 0, lastPlay?.awayScore ?? 0),
            homeScore: max(snapshot?.homeScore ?? 0, lastPlay?.homeScore ?? 0),
            state: snapshot?.state ?? (lastPlay == nil ? "pre" : "in"),
            status: status,
            plays: shown,
            lines: snapshot?.lines ?? [],
            leaders: snapshot?.leaders ?? [],
            homeWinProbability: probability,
            awayLinescores: snapshot?.awayLinescores ?? [],
            homeLinescores: snapshot?.homeLinescores ?? [],
            awayRecord: snapshot?.awayRecord,
            homeRecord: snapshot?.homeRecord,
            playerBoxes: snapshot?.playerBoxes ?? [],
            catchingUp: snapshot == nil,
            catchingUpFor: waiting,
            board: snapshot?.board,
            earlierBoard: earlier,
            latestBoard: snapshots.last?.board)
    }

    /// The clock to show for a game whose clock counts down: never one the
    /// picture has yet to reach. A fetch held to its latest play can carry
    /// a clock past that play (ESPN's clock runs ahead of its plays), so its
    /// play's clock is shown; a fetch held to when it came is behind the
    /// picture, so of it and the latest play shown, the later.
    static func status(of snapshot: GameStatsSnapshot, against play: GameStatsPlay) -> String {
        guard snapshot.state == "in", play.periodNumber == snapshot.period,
              let shownClock = snapshot.clock, let playClock = play.clock,
              let shown = gameSeconds(shownClock), let played = gameSeconds(playClock),
              snapshot.status.contains(shownClock) else { return snapshot.status }
        let useFetch = snapshot.timedByFetch && shown <= played
        return useFetch ? snapshot.status : snapshot.status.replacingOccurrences(of: shownClock, with: playClock)
    }

    /// "4:52" or "35.5", in seconds.
    static func gameSeconds(_ display: String) -> Double? {
        if let seconds = GameStatsParser.clockSeconds(display) { return seconds }
        guard display.contains("."), let value = Double(display), value >= 0, value < 60 else { return nil }
        return value
    }

    /// Plays with a moment of their own, oldest first: what syncing steps
    /// through. `group` keeps to one match or fight on a board of several.
    func timedPlays(in group: String? = nil) -> [GameStatsPlay] {
        plays.values.map { $0.play }
            .filter { $0.timedMoment != nil && (group == nil || $0.group == group) }
            .sorted { ($0.timedMoment!, $0.sequence) < ($1.timedMoment!, $1.sequence) }
    }

    var timedPlays: [GameStatsPlay] { timedPlays() }

    /// The latest play the picture has reached.
    func latestTimedPlay(at cutoff: Date, in group: String? = nil) -> GameStatsPlay? {
        timedPlays(in: group).last { $0.timedMoment! <= cutoff }
    }

    /// The play after this one, if ESPN has it yet.
    func timedPlay(after play: GameStatsPlay, in group: String? = nil) -> GameStatsPlay? {
        let all = timedPlays(in: group)
        guard let index = all.firstIndex(where: { $0.id == play.id }), index + 1 < all.count else { return nil }
        return all[index + 1]
    }

    /// The delay that puts the picture at this play now: how long ago it
    /// happened. A play worked out from two fetches is reckoned from the
    /// first, the earliest it could have happened, so that nothing after
    /// it is shown early. Nil for a play with no moment.
    static func delay(syncingTo play: GameStatsPlay, now: Date) -> TimeInterval? {
        (play.wallclock ?? play.seen?.lowerBound).map { max(0, now.timeIntervalSince($0)) }
    }
}

/// How far the viewer's picture is behind ESPN, as the viewer has set it,
/// for each channel: providers differ, and a channel's lag stays put.
struct GameStatsDelayStore {
    /// What a delay is reckoned from. A play's moment is when it happened on
    /// the field. A board's is when ESPN posted it, already some way behind
    /// the field, and by a different way for each sport. So a channel keeps
    /// one delay of each kind, and none stands in for another.
    enum Kind: String, CaseIterable, Sendable {
        case plays, tennis, fights, races

        /// Unset. Plays wait long enough that a typical provider's stream is
        /// not overtaken. A tennis game reaches ESPN only after its last
        /// point, and holding it a minute more left scores minutes behind
        /// the picture, so tennis shows the moment ESPN has it until the
        /// viewer syncs.
        var defaultDelay: TimeInterval { self == .tennis ? 0 : 60 }

        // Plays are version 2, counted from the moment on the field; version
        // 1 counted from when ESPN sent it, and its values mean something
        // else.
        var key: String {
            self == .plays ? "Lineup.stats.streamDelay.v2" : "Lineup.stats.streamDelay.\(rawValue).v1"
        }
        var lastKey: String {
            self == .plays ? "Lineup.stats.streamDelay.last.v2" : "Lineup.stats.streamDelay.\(rawValue).last.v1"
        }
    }
    static let range: ClosedRange<TimeInterval> = 0...600

    let defaults: UserDefaults
    var kind: Kind = .plays

    func delay(forChannel id: Int?) -> (seconds: TimeInterval, calibrated: Bool) {
        let saved = defaults.dictionary(forKey: kind.key) as? [String: Double] ?? [:]
        if let id, let value = saved[String(id)] { return (value, true) }
        // Another channel set by hand is a better guess than none: the same
        // provider sends them all.
        if let last = defaults.object(forKey: kind.lastKey) as? Double { return (last, false) }
        return (kind.defaultDelay, false)
    }

    func set(_ seconds: TimeInterval, forChannel id: Int?) {
        let value = min(Self.range.upperBound, max(Self.range.lowerBound, seconds.rounded()))
        if let id {
            var saved = defaults.dictionary(forKey: kind.key) as? [String: Double] ?? [:]
            saved[String(id)] = value
            if saved.count > 400 { saved = [String(id): value] }
            defaults.set(saved, forKey: kind.key)
        }
        defaults.set(value, forKey: kind.lastKey)
    }

    func reset(forChannel id: Int?) {
        guard let id else { return }
        var saved = defaults.dictionary(forKey: kind.key) as? [String: Double] ?? [:]
        saved[String(id)] = nil
        defaults.set(saved, forKey: kind.key)
    }
}
