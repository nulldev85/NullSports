import Foundation

/// A line of text read off the picture, where it was: Vision's box, in
/// fractions of the frame, origin at the bottom left.
struct ScoreboardText: Sendable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

/// A part of the frame to read, in Vision's fractions of the frame (origin at
/// the bottom left). A scoreboard is a small box at the top or the bottom;
/// reading only that part gives the reader its text at several times the
/// size, which is what a corner bug's digits need to be read at all.
struct ScoreboardArea: Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    static let whole = ScoreboardArea(x: 0, y: 0, width: 1, height: 1)
    static let top = ScoreboardArea(x: 0, y: 0.66, width: 1, height: 0.34)
    static let bottom = ScoreboardArea(x: 0, y: 0, width: 1, height: 0.34)
    /// Where to look, in turn, while the scoreboard is not yet found.
    static let search: [ScoreboardArea] = [.top, .bottom, .whole]

    /// A line read inside this area, placed in the whole frame.
    func placing(_ line: ScoreboardText) -> ScoreboardText {
        ScoreboardText(text: line.text, x: x + line.x * width, y: y + line.y * height,
                       width: line.width * width, height: line.height * height)
    }

    /// The band across the frame around a line the clock was read in: wide,
    /// for a bar that spreads the score across the screen, and tall enough
    /// for a box that stacks the teams.
    static func around(_ line: ScoreboardText) -> ScoreboardArea {
        let low = max(0, line.y - 0.08)
        let high = min(1, line.y + line.height + 0.08)
        return ScoreboardArea(x: 0, y: low, width: 1, height: high - low)
    }
}

/// Expands ESPN team abbreviations and names into the broadcast codes a
/// television scorebug may print, excluding any token shared by both sides.
enum ScoreboardTeamAliases {
    private static let aliases: [String: [String]] = [
        // NFL / NBA / NHL / MLB common broadcast-vs-ESPN code differences
        "WSH": ["WAS", "WSN"], "WAS": ["WSH"], "WSN": ["WSH", "WAS"],
        "JAC": ["JAX"], "JAX": ["JAC"],
        "LAR": ["LA"], "LAK": ["LA"],
        "GS": ["GSW"], "GSW": ["GS"],
        "SA": ["SAS"], "SAS": ["SA"],
        "NO": ["NOP", "NOH"], "NOP": ["NO"],
        "NY": ["NYK"], "NYK": ["NY"],
        "UTAH": ["UTA"], "UTA": ["UTAH"],
        "WPG": ["WIN"], "WIN": ["WPG"],
        "TBL": ["TB"], "TB": ["TBL", "TBR"], "TBR": ["TB"],
        "VEG": ["VGK"], "VGK": ["VEG"],
        "SJS": ["SJ"], "SJ": ["SJS"],
        "NJD": ["NJ"], "NJ": ["NJD"],
        "CHW": ["CWS"], "CWS": ["CHW"],
        "KCR": ["KC"], "KC": ["KCR"],
        "SDP": ["SD"], "SD": ["SDP"],
        "SFG": ["SF"], "SF": ["SFG"],
        "ARI": ["AZ"], "AZ": ["ARI"],
        "LV": ["LVR"], "LVR": ["LV"],
        "NE": ["NEP"], "NEP": ["NE"],
        "GB": ["GBP"], "GBP": ["GB"],
        "BKN": ["BRK"], "BRK": ["BKN"],
        "PHX": ["PHO"], "PHO": ["PHX"],
        "CHA": ["CHO"], "CHO": ["CHA"]
    ]

    private static let genericWords: Set<String> = [
        "CITY", "STATE", "UNITED", "CLUB", "SPORTING", "INTER", "REAL",
        "SAINT", "NORTH", "SOUTH", "EAST", "WEST", "CENTRAL", "NEW",
        "LOS", "SAN", "LAS", "RED", "BLUE", "WHITE", "BLACK", "GOLD",
        "GOLDEN", "TECH", "UNIVERSITY", "COLLEGE", "ATHLETIC", "FOOTBALL",
        "BASKETBALL", "HOCKEY", "BASEBALL", "SOCCER", "TEAM"
    ]

    static func pair(awayAbbreviation: String, awayTeam: String,
                     homeAbbreviation: String, homeTeam: String) -> (away: [String], home: [String]) {
        let awayRaw = candidates(abbreviation: awayAbbreviation, teamName: awayTeam)
        let homeRaw = candidates(abbreviation: homeAbbreviation, teamName: homeTeam)
        let shared = awayRaw.intersection(homeRaw)
        let awayCode = awayAbbreviation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let homeCode = homeAbbreviation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var away = Array(awayRaw.subtracting(shared)).sorted()
        var home = Array(homeRaw.subtracting(shared)).sorted()
        if !awayCode.isEmpty, !away.contains(awayCode) { away.insert(awayCode, at: 0) }
        if !homeCode.isEmpty, !home.contains(homeCode) { home.insert(homeCode, at: 0) }
        return (away, home)
    }

    private static func candidates(abbreviation: String, teamName: String) -> Set<String> {
        var result: Set<String> = []
        let abbr = abbreviation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !abbr.isEmpty {
            result.insert(abbr)
            for alias in aliases[abbr] ?? [] { result.insert(alias) }
        }
        let tokens = teamName.uppercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !genericWords.contains($0) }
        for token in tokens { result.insert(token) }
        return result
    }
}

/// What a frame's scoreboard says, read from its text.
enum ScoreboardReader {
    /// Every game clock on screen, in seconds: "4:52", "12:00", "67:13".
    /// A time of day ("8:15 PM") is not a clock, and neither is a reading
    /// longer than the sport's longest period.
    static func clocks(in texts: [ScoreboardText], maxMinutes: Int, allowSubMinute: Bool = false) -> Set<Int> {
        Set(clockLines(in: texts, maxMinutes: maxMinutes, allowSubMinute: allowSubMinute).map(\.seconds))
    }

    /// Each clock with the line it was read in, so the scoreboard can be found.
    /// When `allowSubMinute` is true (once the scoreboard band is locked),
    /// final-minute tenths/colon clocks like "59.4", ":42.8", and ":18" are
    /// also recognized.
    static func clockLines(in texts: [ScoreboardText], maxMinutes: Int,
                           allowSubMinute: Bool = false) -> [(seconds: Int, line: ScoreboardText)] {
        guard maxMinutes > 0 else { return [] }
        var found: [(seconds: Int, line: ScoreboardText)] = []
        for line in texts {
            let text = line.text.uppercased() as NSString
            var matchedRanges: [NSRange] = []
            for match in clockPattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                let after = text.substring(from: match.range.location + match.range.length)
                    .trimmingCharacters(in: .whitespaces)
                guard !["AM", "PM", "ET", "PT", "CT", "MT"].contains(where: after.hasPrefix),
                      let minutes = Int(text.substring(with: match.range(at: 1))),
                      let seconds = Int(text.substring(with: match.range(at: 2))),
                      minutes <= maxMinutes else { continue }
                found.append((seconds: minutes * 60 + seconds, line: line))
                matchedRanges.append(match.range)
            }
            guard allowSubMinute else { continue }
            for match in subMinutePattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                if matchedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
                let before = match.range.location > 0
                    ? text.substring(with: NSRange(location: match.range.location - 1, length: 1)) : ""
                guard before != "#", before != "$", before != "." else { continue }
                let after = text.substring(from: match.range.location + match.range.length)
                    .trimmingCharacters(in: .whitespaces)
                guard !nonClockSuffixes.contains(where: after.hasPrefix) else { continue }
                let raw: String
                if match.range(at: 1).location != NSNotFound {
                    raw = text.substring(with: match.range(at: 1))
                } else if match.range(at: 2).location != NSNotFound {
                    raw = text.substring(with: match.range(at: 2))
                } else { continue }
                guard let seconds = Int(raw), (1..<60).contains(seconds) else { continue }
                found.append((seconds: seconds, line: line))
            }
        }
        return found
    }

    /// Keeps clocks in the same vertical band as a recognized team code when
    /// multiple clocks appear in the scanned region (e.g. a bottom ticker on a
    /// game whose scorebug sits at the top).
    static func preferredClocks(from lines: [(seconds: Int, line: ScoreboardText)],
                                in texts: [ScoreboardText],
                                teams: [String]) -> [(seconds: Int, line: ScoreboardText)] {
        guard lines.count > 1 else { return lines }
        let codes = Set(teams.map { $0.uppercased() }.filter { !$0.isEmpty })
        guard !codes.isEmpty else { return lines }
        let teamCenters = texts.compactMap { entry -> Double? in
            Set(words(entry.text)).isDisjoint(with: codes) ? nil : entry.y + entry.height / 2
        }
        guard !teamCenters.isEmpty else { return lines }
        let near = lines.filter { candidate in
            let center = candidate.line.y + candidate.line.height / 2
            return teamCenters.contains { abs($0 - center) <= 0.14 }
        }
        return near.isEmpty ? lines : near
    }

    /// Minutes and seconds standing on their own: not part of a longer
    /// number, a decimal or a time with seconds.
    private static let clockPattern = try! NSRegularExpression(pattern: #"(?<![\d:.])(\d{1,3}):([0-5]\d)(?![\d:])"#)

    /// Final-minute broadcast clocks: ":59", ":42.8", or "59.4".
    private static let subMinutePattern = try! NSRegularExpression(
        pattern: #"(?<![\d:.])(?::([0-5]\d)(?:\.\d)?|([0-5]?\d)\.\d)(?![\d:.])"#
    )

    private static let nonClockSuffixes = ["%", "MPH", "KM", "FT", "YD", "PTS", "PPG", "AVG", "ERA", "WHIP", "FG", "3P", "AM", "PM"]

    /// Each side's score, read beside its code: in the same line ("KC 22",
    /// "22 KC"), or in the line just beside it on the same row.
    static func score(in texts: [ScoreboardText], away: [String], home: [String]) -> (away: Int, home: Int)? {
        guard let awayScore = number(beside: away, in: texts), let homeScore = number(beside: home, in: texts) else {
            return nil
        }
        return (awayScore, homeScore)
    }

    /// The first line naming either side: where a scoreboard without a clock
    /// (baseball's) is.
    static func line(in texts: [ScoreboardText], naming codes: [String]) -> ScoreboardText? {
        let codes = Set(codes.map { $0.uppercased() }.filter { !$0.isEmpty })
        return texts.first { !Set(words($0.text)).isDisjoint(with: codes) }
    }

    private static func words(_ text: String) -> [String] {
        text.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func number(beside codes: [String], in texts: [ScoreboardText]) -> Int? {
        let codes = Set(codes.map { $0.uppercased() }.filter { !$0.isEmpty })
        guard !codes.isEmpty else { return nil }
        for line in texts {
            let tokens = words(line.text)
            guard let at = tokens.firstIndex(where: codes.contains) else { continue }
            // A score is one to three digits; anything longer is a clock
            // read without its colon, a year, a phone number.
            func score(_ token: String) -> Int? {
                guard token.count <= 3, let value = Int(token), value <= 200 else { return nil }
                return value
            }
            if let next = tokens.dropFirst(at + 1).first.flatMap(score) { return next }
            if at > 0, let previous = score(tokens[at - 1]) { return previous }
            // Otherwise the nearest line beside it on the same row, holding
            // one number and nothing else.
            let middle = line.y + line.height / 2
            let beside = texts.filter { other in
                guard other.text != line.text else { return false }
                let sameRow = abs((other.y + other.height / 2) - middle) < max(line.height, 0.02)
                let gap = min(abs(other.x - (line.x + line.width)), abs((other.x + other.width) - line.x))
                return sameRow && gap < 0.12
            }
            .sorted { abs($0.x - line.x) < abs($1.x - line.x) }
            for other in beside {
                let numbers = words(other.text).compactMap(score)
                if numbers.count == 1 { return numbers[0] }
            }
        }
        return nil
    }
}

/// A play as Auto Sync reads it: when it happened, the clock and the score.
struct AutoSyncPlay: Sendable {
    let wallclock: Date
    /// The play's clock in seconds: time left in the period, or for soccer
    /// and hockey time gone.
    let clockSeconds: Double?
    let period: String
    let awayScore: Int
    let homeScore: Int
}

/// A verified live run of ESPN's own header clock between two fetches.
/// Because ESPN updates its header clock within seconds of live -- long before
/// play-by-play entries are posted -- matching a running on-screen clock
/// against observed header runs lets Auto Sync lock in seconds.
struct AutoSyncClockRun: Sendable, Equatable {
    /// Wall time at the end of the observed live run (adjusted for cache staleness).
    let endAt: Date
    /// Scoreboard-format clock seconds at `endAt` (remaining for football,
    /// basketball, and hockey; elapsed for soccer).
    let endClock: Int
    /// How many clock seconds ran continuously into `endClock`.
    let duration: Int
    let period: Int

    /// When ESPN's live clock passed `clockSeconds`, if covered by this run.
    func time(for clockSeconds: Int, countsUp: Bool) -> Date? {
        if countsUp {
            let start = endClock - duration
            guard clockSeconds >= start, clockSeconds <= endClock else { return nil }
            return endAt.addingTimeInterval(-Double(endClock - clockSeconds))
        } else {
            let start = endClock + duration
            guard clockSeconds >= endClock, clockSeconds <= start else { return nil }
            return endAt.addingTimeInterval(-Double(clockSeconds - endClock))
        }
    }
}

/// How a sport's clock on screen relates to ESPN's.
enum AutoSyncClock: Sendable {
    /// Counting down, as ESPN counts: basketball, football.
    case remaining
    /// Counting down on screen; ESPN counts up within the period: hockey.
    case remainingOfPeriods
    /// Counting up without stopping, as ESPN counts: soccer. Every reading
    /// is a moment, not just the ones a play lands on.
    case continuous
    /// No clock to read: baseball. The score alone.
    case none

    static func forSport(_ sport: String) -> AutoSyncClock {
        switch sport {
        case "basketball", "football": .remaining
        case "hockey": .remainingOfPeriods
        case "soccer": .continuous
        default: .none
        }
    }

    var maxMinutes: Int {
        switch self {
        case .remaining, .remainingOfPeriods: 20
        case .continuous: 130
        case .none: 0
        }
    }
}

/// Estimates how far the picture is behind ESPN from what its scoreboard
/// shows, frame by frame.
///
/// Three kinds of moment give an estimate:
/// 1. A running on-screen clock reaching a play's clock (`play.wallclock`).
/// 2. A running on-screen clock reaching a verified live run of ESPN's own
///    header clock (`AutoSyncClockRun`), which updates minutes before plays
///    are posted in sports like hockey and football.
/// 3. A score changing on screen to a score a play made.
///
/// Exact play-by-play estimates take precedence once enough agree; live header
/// clock runs provide a fast initial lock (with a conservative header-lag
/// buffer so stats never spoil early) until plays confirm or refine it.
struct AutoSyncTracker {
    let clock: AutoSyncClock
    /// Added to what the estimates agree on: the moment a feed calls a play
    /// is a little after the moment a clock shows its time.
    let margin: TimeInterval

    /// What the scoreboard showed, when, and the viewer's own pauses then.
    private struct Moment {
        let value: Int
        let at: Date
        let lag: TimeInterval
        let observation: Int
    }

    /// A score the scoreboard changed to, timed from its first sighting.
    private struct ScoreChange {
        let away: Int
        let home: Int
        let at: Date
        let lag: TimeInterval
    }

    /// The last counting-down clock read, to tell it running from the next.
    private var lastReading: (value: Int, at: Date)?
    private var lastRunning: (value: Int, at: Date)?
    private var observationCounter = 0
    private var moments: [Moment] = []
    private var shownScore: (away: Int, home: Int)?
    private var pendingScore: (away: Int, home: Int, since: Date)?
    private var scoreChanges: [ScoreChange] = []
    private var playEstimates: [(at: Date, delay: TimeInterval)] = []
    private var anchorEstimates: [(at: Date, delay: TimeInterval)] = []
    private(set) var estimates: [(at: Date, delay: TimeInterval)] = []

    init(clock: AutoSyncClock, margin: TimeInterval) {
        self.clock = clock
        self.margin = margin
    }

    static let range: ClosedRange<TimeInterval> = 0...600
    /// Two readings this far apart or less, with as many seconds gone on the
    /// clock as on the wall give or take this much, saw it running between.
    static let longestRun: TimeInterval = 30
    static let runTolerance: TimeInterval = 1.5
    /// How long a moment waits for its play: also how long an estimate
    /// counts, since a reconnected stream is a new delay.
    static let memory: TimeInterval = 600
    /// Agreement window for clustering independent delay estimates.
    static let clusterWidth: TimeInterval = 3.5
    /// Conservative offset added to ESPN live header clock estimates to
    /// account for ESPN's own few-second lag behind the physical field.
    static let headerClockBuffer: TimeInterval = 2.0

    /// One frame: what it showed, the moment it was on screen, and how far
    /// the viewer's own pauses had put the picture behind by then.
    mutating func observe(clocks: Set<Int>, score: (away: Int, home: Int)?, at time: Date,
                          playerLag: TimeInterval, plays: [AutoSyncPlay],
                          clockRuns: [AutoSyncClockRun] = [],
                          referenceClock: Int? = nil) {
        observationCounter += 1
        let obs = observationCounter
        let lag = max(0, playerLag)
        let chosen = pickClock(from: clocks, at: time, referenceClock: referenceClock)
        switch clock {
        case .remaining, .remainingOfPeriods:
            if let value = chosen {
                if let previous = lastReading {
                    let ran = previous.value - value
                    let elapsed = time.timeIntervalSince(previous.at)
                    if ran > 0, elapsed <= Self.longestRun, abs(elapsed - Double(ran)) <= Self.runTolerance {
                        for passed in value..<previous.value {
                            moments.append(Moment(value: passed,
                                                  at: previous.at.addingTimeInterval(Double(previous.value - passed)),
                                                  lag: lag, observation: obs))
                        }
                    }
                }
                lastReading = (value, time)
            } else if clocks.count > 1 {
                lastReading = nil
            }
        case .continuous:
            // Only a clock seen running: one held at 45:00 through stoppage
            // time, or through half time, is not the time on the field.
            let previous = lastRunning
            lastRunning = chosen.map { (value: $0, at: time) }
            if let value = chosen, let previous, value != previous.value,
               abs(Double(value - previous.value) - time.timeIntervalSince(previous.at)) <= 2 {
                moments.append(Moment(value: value, at: time, lag: lag, observation: obs))
            }
        case .none:
            break
        }
        noteScore(score, at: time, lag: lag)
        moments.removeAll { time.timeIntervalSince($0.at) > Self.memory }
        if moments.count > 1200 { moments.removeFirst(moments.count - 1200) }
        scoreChanges.removeAll { time.timeIntervalSince($0.at) > Self.memory }
        let matchedResult = matched(plays, clockRuns: clockRuns)
        playEstimates = matchedResult.plays
        anchorEstimates = matchedResult.anchors
        if let group = bestGroup(in: playEstimates), group.count >= needed {
            estimates = playEstimates
        } else {
            estimates = (playEstimates + anchorEstimates).sorted { $0.at < $1.at }
        }
    }

    /// Selects the game clock when multiple clocks appear on screen (e.g. shot
    /// clock, play clock, power-play penalty clock, or ticker) using ESPN's
    /// known live reference clock and running continuity. Without a reference
    /// clock, multiple clocks remain ambiguous and return nil.
    private func pickClock(from clocks: Set<Int>, at time: Date, referenceClock: Int?) -> Int? {
        guard !clocks.isEmpty else { return nil }
        if clocks.count == 1 { return clocks.first }
        guard let ref = referenceClock else { return nil }

        let countsUp = clock == .continuous
        let previous = countsUp ? lastRunning : lastReading
        let plausible: (Int) -> Bool = { value in
            if countsUp {
                return value <= ref + 15 && value >= max(0, ref - 360)
            } else {
                // Delayed countdown broadcast clock is at or ahead of ESPN's live clock.
                return value >= max(0, ref - 15) && value <= ref + 360
            }
        }

        // First prefer a single candidate that smoothly continues the running clock.
        if let previous {
            let elapsed = time.timeIntervalSince(previous.at)
            if elapsed > 0, elapsed <= Self.longestRun {
                let continuing = clocks.filter { candidate in
                    guard plausible(candidate) else { return false }
                    let ran = countsUp ? (candidate - previous.value) : (previous.value - candidate)
                    let tolerance = countsUp ? 2.0 : Self.runTolerance
                    return ran > 0 && abs(elapsed - Double(ran)) <= tolerance
                }
                if continuing.count == 1 { return continuing.first }
            }
        }

        // Filter out short shot/play clocks when the live game clock is over a minute.
        var candidates = clocks.filter(plausible)
        if !countsUp, ref > 60 {
            let withoutShort = candidates.filter { $0 > 45 }
            if !withoutShort.isEmpty { candidates = withoutShort }
        }
        if candidates.count == 1 { return candidates.first }
        guard candidates.count > 1 else { return nil }
        let ordered = candidates.sorted { abs($0 - ref) < abs($1 - ref) }
        if abs(ordered[1] - ref) - abs(ordered[0] - ref) >= 45 {
            return ordered[0]
        }
        return nil
    }

    /// Every moment kept, matched to the plays and live clock runs ESPN has
    /// posted so far.
    private func matched(_ plays: [AutoSyncPlay],
                         clockRuns: [AutoSyncClockRun]) -> (plays: [(at: Date, delay: TimeInterval)],
                                                            anchors: [(at: Date, delay: TimeInterval)]) {
        func measure(_ moment: Date, lag: TimeInterval, since happened: Date, extra: TimeInterval = 0) -> TimeInterval? {
            let delay = moment.timeIntervalSince(happened) - lag + extra
            return Self.range.contains(delay) ? delay : nil
        }
        func sameSoccerHalf(_ a: Double, _ b: Double) -> Bool {
            if a < 2700 && b < 2700 { return true }
            if a >= 2700 && a < 5400 && b >= 2700 && b < 5400 { return true }
            return false
        }

        var foundPlays: [(at: Date, delay: TimeInterval)] = []
        var foundAnchors: [(at: Date, delay: TimeInterval)] = []
        var anchorObservations = Set<Int>()

        switch clock {
        case .remaining, .remainingOfPeriods:
            // Each play under the time its scoreboard showed for it.
            var byClock: [Int: [Date]] = [:]
            for play in plays {
                guard let seconds = play.clockSeconds else { continue }
                let onScreen = clock == .remaining ? seconds : Double(play.period == "OT" ? 300 : 1200) - seconds
                byClock[Int(onScreen.rounded()), default: []].append(play.wallclock)
            }
            for moment in moments {
                let matching = (byClock[moment.value] ?? []).compactMap { measure(moment.at, lag: moment.lag, since: $0) }
                // Plays at one clock a minute or two apart -- a foul and its
                // free throws -- stand on one stopped clock, which reached
                // that time with the first of them. Plays farther apart are
                // the same time in different periods: no telling which.
                if let shortest = matching.min(), let longest = matching.max(), longest - shortest <= 120 {
                    foundPlays.append((at: moment.at, delay: longest))
                }
                // Match against verified live ESPN header clock runs, keeping
                // at most one estimate per observation frame so a single jump
                // cannot self-lock.
                if !clockRuns.isEmpty, !anchorObservations.contains(moment.observation) {
                    let runMatches = clockRuns.compactMap { run -> TimeInterval? in
                        guard let happened = run.time(for: moment.value, countsUp: false) else { return nil }
                        return measure(moment.at, lag: moment.lag, since: happened, extra: Self.headerClockBuffer)
                    }
                    if let shortest = runMatches.min(), let longest = runMatches.max(), longest - shortest <= 30 {
                        anchorObservations.insert(moment.observation)
                        foundAnchors.append((at: moment.at, delay: longest))
                    }
                }
            }
        case .continuous:
            // Soccer's clock never stops within a half, so any reading lands
            // cleanly relative to plays or live header runs in the same half.
            let timed = plays.compactMap { play in play.clockSeconds.map { (seconds: $0, at: play.wallclock) } }
            for moment in moments {
                let value = Double(moment.value)
                let near = timed.compactMap { play -> TimeInterval? in
                    let delta = abs(play.seconds - value)
                    guard delta <= 180 || (delta <= 600 && sameSoccerHalf(play.seconds, value)) else { return nil }
                    return measure(moment.at, lag: moment.lag, since: play.at.addingTimeInterval(value - play.seconds))
                }.sorted()
                if !near.isEmpty { foundPlays.append((at: moment.at, delay: near[near.count / 2])) }

                if !clockRuns.isEmpty, !anchorObservations.contains(moment.observation) {
                    let nearRuns = clockRuns.compactMap { run -> TimeInterval? in
                        let runSec = Double(run.endClock)
                        let delta = abs(runSec - value)
                        guard delta <= 180 || (delta <= 600 && sameSoccerHalf(runSec, value)) else { return nil }
                        let happened = run.endAt.addingTimeInterval(value - runSec)
                        return measure(moment.at, lag: moment.lag, since: happened, extra: Self.headerClockBuffer)
                    }.sorted()
                    if !nearRuns.isEmpty {
                        anchorObservations.insert(moment.observation)
                        foundAnchors.append((at: moment.at, delay: nearRuns[nearRuns.count / 2]))
                    }
                }
            }
        case .none:
            break
        }
        // The play that made each score: the first to have it, after one
        // that did not. ESPN stamps every play in a stoppage with the moment
        // it began -- a free throw with its foul, half a minute or more
        // before it went in -- so a score made by a play stamped with the
        // moment of the play before it says nothing of when it changed.
        for change in scoreChanges {
            var before: (away: Int, home: Int)?
            var previousStamp: Date?
            for play in plays {
                defer { before = (play.awayScore, play.homeScore); previousStamp = play.wallclock }
                guard play.awayScore == change.away, play.homeScore == change.home,
                      let made = before, made != (change.away, change.home) else { continue }
                let stamped = previousStamp.map { abs(play.wallclock.timeIntervalSince($0)) < 1 } ?? false
                if !stamped, let estimate = measure(change.at, lag: change.lag, since: play.wallclock) {
                    foundPlays.append((at: change.at, delay: estimate))
                }
                break
            }
        }
        return (foundPlays.sorted { $0.at < $1.at }, foundAnchors.sorted { $0.at < $1.at })
    }

    /// A score on screen changing: read twice in a row before it counts, so
    /// one misread digit is not a goal; timed from the first of the two.
    private mutating func noteScore(_ score: (away: Int, home: Int)?, at time: Date, lag: TimeInterval) {
        guard let score else { return }
        if let shown = shownScore, shown == score { pendingScore = nil; return }
        guard let pending = pendingScore, pending.away == score.away, pending.home == score.home else {
            pendingScore = (score.away, score.home, time)
            return
        }
        let previous = shownScore
        shownScore = score
        pendingScore = nil
        // The first reading only says where the game stands; a score that
        // went down or leapt was misread.
        guard let previous, score.away >= previous.away, score.home >= previous.home,
              score.away + score.home - previous.away - previous.home <= 8 else { return }
        scoreChanges.append(ScoreChange(away: score.away, home: score.home, at: pending.since, lag: lag))
    }

    /// How many estimates have to agree before the delay is the scoreboard's.
    var needed: Int { clock == .none ? 2 : 3 }

    /// How many agree so far: the largest group within `clusterWidth` seconds.
    var agreeing: Int { bestGroup(in: estimates)?.count ?? 0 }

    /// The delay most estimates agree on -- within `clusterWidth` seconds of
    /// one another -- once enough do, with the sport's margin added.
    var delay: TimeInterval? {
        if let playBest = bestGroup(in: playEstimates), playBest.count >= needed {
            return min(Self.range.upperBound, (playBest.median + margin).rounded())
        }
        guard let best = bestGroup(in: estimates), best.count >= needed else { return nil }
        return min(Self.range.upperBound, (best.median + margin).rounded())
    }

    private func bestGroup(in pool: [(at: Date, delay: TimeInterval)]) -> (count: Int, median: TimeInterval)? {
        let sorted = pool.map(\.delay).sorted()
        var best: (count: Int, median: TimeInterval)?
        var start = 0
        for end in sorted.indices {
            while sorted[end] - sorted[start] > Self.clusterWidth { start += 1 }
            let count = end - start + 1
            let median = sorted[(start + end) / 2]
            if best == nil || count > best!.count || (count == best!.count && median > best!.median) {
                best = (count, median)
            }
        }
        return best
    }
}
