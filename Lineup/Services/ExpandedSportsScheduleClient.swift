import Foundation

/// Shared per-URL cache, in-flight coalescing, and 403/429 circuit-breaker for
/// direct `site.api.espn.com` scoreboard fetches so Lineup never fires request
/// bursts (e.g. off-season leagues or repeated retries into a 403) that trip
/// Akamai rate limiting on a user's home IP.
actor ESPNScoreboardCache {
    static let shared = ESPNScoreboardCache()

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    enum CacheError: Error {
        case httpStatus(Int)
        case emptyResponse
    }

    private struct Entry {
        let games: [SportsGame]
        let freshUntil: Date
    }

    private var entries: [URL: Entry] = [:]
    private var pending: [URL: Task<[SportsGame], Error>] = [:]
    private var rateLimitedUntil: Date?
    private var consecutiveBlocks = 0
    private var inFlight = 0
    private let maxConcurrent = 3
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func isCoolingDown(now: Date = Date()) -> Bool {
        guard let until = rateLimitedUntil else { return false }
        if now < until { return true }
        rateLimitedUntil = nil
        return false
    }

    func recordHTTPStatus(_ status: Int, now: Date = Date()) {
        if status == 403 || status == 429 {
            consecutiveBlocks = min(consecutiveBlocks + 1, 4)
            // Require two consecutive blocks before engaging a global cooldown
            // so one stray off-season/tomorrow 403 doesn't stall live leagues.
            if consecutiveBlocks >= 2 {
                let step = consecutiveBlocks - 1 // 1, 2, 3
                let backoffSeconds: TimeInterval = step == 1 ? 60 : (step == 2 ? 180 : 300)
                rateLimitedUntil = now.addingTimeInterval(backoffSeconds)
            }
        } else if (200..<300).contains(status) {
            consecutiveBlocks = 0
            rateLimitedUntil = nil
        }
    }

    func cachedGames(for url: URL) -> [SportsGame]? {
        entries[url]?.games
    }

    private func acquireSlot() async {
        if inFlight < maxConcurrent {
            inFlight += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            inFlight = max(0, inFlight - 1)
        }
    }

    /// Executes a single ESPN GET request under the shared max-3 concurrency
    /// cap with standard headers so cold launches never fire 25-request bursts.
    func fetchData(url: URL) async throws -> (Data, Int) {
        await acquireSlot()
        defer { releaseSlot() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.countedData(for: request)
        guard let http = response as? HTTPURLResponse else { throw CacheError.emptyResponse }
        return (data, http.statusCode)
    }

    func loadGames(
        url: URL,
        isFutureDay: Bool,
        fetch: @escaping @Sendable (URL) async throws -> (Data, Int),
        parse: @escaping @Sendable (Data) throws -> [SportsGame]
    ) async throws -> [SportsGame] {
        let now = Date()
        if let saved = entries[url], now < saved.freshUntil {
            return saved.games
        }
        if isCoolingDown(now: now) {
            if let saved = entries[url] { return saved.games }
            throw CacheError.httpStatus(403)
        }
        if let task = pending[url] {
            return try await task.value
        }

        let task = Task<[SportsGame], Error> {
            let (data, status) = try await fetch(url)
            await self.recordHTTPStatus(status)
            guard status == 200 else { throw CacheError.httpStatus(status) }
            guard !data.isEmpty else { throw CacheError.emptyResponse }
            return try parse(data)
        }
        pending[url] = task
        defer { pending[url] = nil }

        do {
            let games = try await task.value
            let done = Date()
            let ttl = Self.cacheLifetime(for: games, isFutureDay: isFutureDay, now: done)
            entries[url] = Entry(games: games, freshUntil: done.addingTimeInterval(ttl))
            if entries.count > 64 {
                entries = entries.filter { $0.value.freshUntil > done.addingTimeInterval(-3600) }
            }
            return games
        } catch {
            if let saved = entries[url], isCoolingDown() {
                return saved.games
            }
            throw error
        }
    }

    private static func cacheLifetime(for games: [SportsGame], isFutureDay: Bool, now: Date) -> TimeInterval {
        if isFutureDay { return 3600 } // 60 min for tomorrow's slate
        if games.isEmpty { return 1800 } // 30 min for off-season / empty days
        let hasActiveOrImminent = games.contains {
            $0.state == "in" || ($0.state == "pre" && $0.start < now.addingTimeInterval(900)
                && $0.start > now.addingTimeInterval(-12 * 3600))
        }
        return hasActiveOrImminent ? 45 : 600 // 45s while live/starting soon, 10m when idle
    }
}

/// Soccer's all-competition feed, college basketball's and racing weekends
/// are shared across every
/// screen. Coalescing + short live/long idle caches avoid a request per club,
/// competition, card, or preview. A failed sport never replaces its good slate.
actor ExpandedSportsScheduleClient {
    static let shared = ExpandedSportsScheduleClient()
    typealias Transport = @Sendable (URL) async throws -> Data
    private struct Feed: Sendable { let games: [SportsGame]; let count: Int }
    private struct Cached { let feed: Feed; let until: Date }
    private let competitions: [SportsCompetition]
    private let transport: Transport
    private let now: @Sendable () -> Date
    private var cache: [URL: Cached] = [:]
    private var pending: [URL: Task<Feed, Error>] = [:]

    init(competitions: [SportsCompetition] = SportsCompetitionCatalog.bundled.competitions,
         now: @escaping @Sendable () -> Date = { Date() },
         transport: @escaping Transport = { url in
             if await ESPNScoreboardCache.shared.isCoolingDown() {
                 throw ExpandedSportsError.invalidResponse
             }
             let (data, status) = try await ESPNScoreboardCache.shared.fetchData(url: url)
             await ESPNScoreboardCache.shared.recordHTTPStatus(status)
             guard status == 200 else {
                 throw ExpandedSportsError.invalidResponse
             }
             return data
         }) {
        self.competitions = competitions
        self.transport = transport
        self.now = now
    }

    func games(from start: Date, to end: Date, racingTo: Date? = nil) async -> SportsScheduleClient.Snapshot {
        guard start < end else { return .init(games: [:], loadedLeagues: [], errorMessage: "Invalid sports date range.") }
        // ESPN's daily feed boundaries are US Eastern, as verified against its
        // event timestamps. Convert the requested local interval to feed days,
        // then filter actual UTC timestamps; overseas and midnight games survive.
        let lookback = start.addingTimeInterval(-12 * 60 * 60)
        let dates = Self.feedDates(from: lookback, to: end)
        return await withTaskGroup(of: (SportsLeague, Result<[SportsGame], Error>).self) { group in
            for league in [SportsLeague.soccer, .f1, .nascar, .ncaab, .cricket] {
                group.addTask {
                    do {
                        let sportEnd = league.isRacing ? max(end, racingTo ?? end) : end
                        var games: [SportsGame] = []
                        if league == .soccer {
                            games = try await withThrowingTaskGroup(of: [SportsGame].self) { days in
                                for day in dates { days.addTask { try await self.soccer(day: day) } }
                                var combined: [SportsGame] = []
                                for try await slate in days { combined += slate }
                                return combined
                            }
                        } else if league == .ncaab {
                            // Division I, one ESPN day at a time, as soccer.
                            games = try await withThrowingTaskGroup(of: [SportsGame].self) { days in
                                for day in dates {
                                    days.addTask {
                                        try await self.feed(path: "basketball/mens-college-basketball", day: day,
                                                            league: .ncaab).games
                                    }
                                }
                                var combined: [SportsGame] = []
                                for try await slate in days { combined += slate }
                                return combined
                            }
                        } else if league == .cricket {
                            games = try await self.cricket()
                        } else {
                            // A weekend is keyed by its first practice. Asking
                            // only for Sunday can miss its race; load the whole
                            // surrounding weekend, then cut out the local window.
                            let path = league == .f1 ? "f1" : "nascar-premier"
                            let range = Self.feedDates(from: start.addingTimeInterval(-7 * 86_400), to: sportEnd)
                            guard let first = range.first, let last = range.last else { throw URLError(.badURL) }
                            let query = "\(first)-\(last)"
                            games = try await self.feed(path: "racing/\(path)", day: query, league: league).games
                        }
                        let unique = Dictionary(grouping: games.filter {
                            if league == .cricket && $0.state == "in" { return true }
                            return $0.start < sportEnd && ($0.start >= start || ($0.state == "in" && $0.start >= lookback))
                        }, by: \.id)
                            .values.compactMap(\.first).sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
                        return (league, .success(unique))
                    } catch { return (league, .failure(error)) }
                }
            }
            var games: [SportsLeague: [SportsGame]] = [:]
            var loaded: Set<SportsLeague> = []
            var failed: [String] = []
            for await (league, result) in group {
                switch result {
                case .success(let slate): games[league] = slate; loaded.insert(league)
                case .failure: failed.append(league.shortName)
                }
            }
            return .init(games: games, loadedLeagues: loaded,
                         errorMessage: failed.isEmpty ? nil : "Schedule unavailable: \(failed.sorted().joined(separator: ", ")).")
        }
    }

    static func feedDates(from start: Date, to end: Date) -> [String] {
        guard start < end else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyyMMdd"
        var day = calendar.startOfDay(for: start)
        var result: [String] = []
        while day < end {
            result.append(formatter.string(from: day))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        return result
    }

    private func soccer(day: String) async throws -> [SportsGame] {
        guard !competitions.isEmpty else { throw ExpandedSportsError.invalidResponse }
        let all = try await feed(path: "soccer/all", day: day, league: .soccer)
        guard all.count >= 1_000 else { return all.games }
        // Never silently truncate a busy Saturday. If the global page reaches
        // its cap, request each supported competition, four at a time.
        var result: [SportsGame] = []
        for first in stride(from: 0, to: competitions.count, by: 4) {
            let batch = Array(competitions[first..<min(first + 4, competitions.count)])
            result += try await withThrowingTaskGroup(of: [SportsGame].self) { group in
                for competition in batch {
                    group.addTask {
                        let feed = try await self.feed(path: "soccer/\(competition.id)", day: day, league: .soccer,
                                                       competition: competition)
                        guard feed.count < 1_000 else { throw ExpandedSportsError.incompleteCoverage }
                        return feed.games
                    }
                }
                var games: [SportsGame] = []
                for try await slate in group { games += slate }
                return games
            }
        }
        return result
    }

    /// Fetches all active international & domestic cricket series/matches in one
    /// request from ESPN's unified cricket scoreboard header feed.
    private func cricket() async throws -> [SportsGame] {
        guard let url = URL(string: "https://site.web.api.espn.com/apis/v2/scoreboard/header?sport=cricket&region=us&lang=en&contentorigin=espn") else {
            throw ExpandedSportsError.invalidResponse
        }
        if let saved = cache[url], now() < saved.until { return saved.feed.games }
        if let work = pending[url] { return try await work.value.games }
        let transport = self.transport
        let work = Task<Feed, Error> {
            let data = try await transport(url)
            let games = try Self.cricketGames(data: data)
            return Feed(games: games, count: games.count)
        }
        pending[url] = work
        defer { pending[url] = nil }
        let result = try await work.value
        let time = now()
        let hasLive = result.games.contains { $0.state == "in" }
        let ttl: TimeInterval = hasLive ? 45 : 300
        cache[url] = Cached(feed: result, until: time.addingTimeInterval(ttl))
        cache = cache.filter { $0.value.until > time.addingTimeInterval(-86_400) }
        return result.games
    }

    static func cricketGames(data: Data) throws -> [SportsGame] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sports = root["sports"] as? [[String: Any]],
              let cricketSport = sports.first,
              let leagues = cricketSport["leagues"] as? [[String: Any]] else {
            throw ExpandedSportsError.invalidResponse
        }
        var games: [SportsGame] = []
        for leagueObj in leagues {
            let leagueFullName = text(leagueObj["name"])
            let leagueName = text(leagueObj["shortName"]).isEmpty ? leagueFullName : text(leagueObj["shortName"])
            let events = leagueObj["events"] as? [[String: Any]] ?? []
            for event in events {
                let eventID = text(event["id"])
                guard !eventID.isEmpty,
                      let start = SportsScheduleClient.parseDate(text(event["date"])),
                      let sides = event["competitors"] as? [[String: Any]],
                      sides.count >= 2 else { continue }
                let away = sides.first(where: { text($0["homeAway"]) == "away" }) ?? sides[0]
                let home = sides.first(where: { text($0["homeAway"]) == "home" }) ?? sides[1]
                let awayName = text(away["displayName"]).isEmpty ? text(away["name"]) : text(away["displayName"])
                let homeName = text(home["displayName"]).isEmpty ? text(home["name"]) : text(home["displayName"])
                guard !awayName.isEmpty, !homeName.isEmpty,
                      awayName.uppercased() != "TBD", homeName.uppercased() != "TBD" else { continue }
                guard isTelevisedCricketMatch(
                    leagueName: leagueName,
                    leagueFullName: leagueFullName,
                    event: event,
                    awayName: awayName,
                    homeName: homeName
                ) else { continue }

                let fullStatus = event["fullStatus"] as? [String: Any] ?? [:]
                let statusType = fullStatus["type"] as? [String: Any] ?? [:]
                let rawState = text(statusType["state"]).isEmpty ? text(event["status"]) : text(statusType["state"])
                let state: String
                switch rawState.lowercased() {
                case "in", "live": state = "in"
                case "post", "final", "result": state = "post"
                case "pre", "scheduled": state = "pre"
                default: state = "unavailable"
                }

                let eventType = text(event["eventType"])
                let statusSummary = text(fullStatus["summary"]).isEmpty ? text(statusType["shortDetail"]) : text(fullStatus["summary"])
                let statusLabel: String
                if state == "in" {
                    statusLabel = statusSummary.isEmpty ? (eventType.isEmpty ? "Live" : "Live · \(eventType)") : statusSummary
                } else if state == "post" {
                    statusLabel = statusSummary.isEmpty ? "Final" : statusSummary
                } else {
                    statusLabel = [leagueName, eventType].filter { !$0.isEmpty }.joined(separator: " · ")
                }

                let awayScore = compactCricketScore(text(away["score"]))
                let homeScore = compactCricketScore(text(home["score"]))
                let awayColor = optionalText(away["color"])?.replacingOccurrences(of: "#", with: "")
                let homeColor = optionalText(home["color"])?.replacingOccurrences(of: "#", with: "")

                var game = SportsGame(
                    id: "cricket-\(eventID)",
                    league: .cricket,
                    start: start,
                    awayTeam: awayName,
                    homeTeam: homeName,
                    awayAbbreviation: text(away["abbreviation"]).isEmpty ? String(awayName.prefix(3)).uppercased() : text(away["abbreviation"]),
                    homeAbbreviation: text(home["abbreviation"]).isEmpty ? String(homeName.prefix(3)).uppercased() : text(home["abbreviation"]),
                    awayLogo: text(away["logo"]),
                    homeLogo: text(home["logo"]),
                    awayScore: awayScore,
                    homeScore: homeScore,
                    awayColor: awayColor,
                    homeColor: homeColor,
                    awayRecord: optionalText(away["record"]),
                    homeRecord: optionalText(home["record"]),
                    venue: optionalText(event["location"]),
                    location: optionalText(leagueName),
                    status: statusLabel,
                    state: state,
                    broadcast: "",
                    eventName: nil
                )
                game.awayTeamID = text(away["id"])
                game.homeTeamID = text(home["id"])
                games.append(game)
            }
        }
        return games
    }

    /// Curates ESPN's all-cricket feed down to major televised international
    /// series (ICC Full Members) and top franchise leagues so unbroadcast
    /// regional/club/associate matches don't clutter the Sports tab.
    private static func isTelevisedCricketMatch(
        leagueName: String,
        leagueFullName: String,
        event: [String: Any],
        awayName: String,
        homeName: String
    ) -> Bool {
        let leagueText = " " + ProfessionalChannelMatcher.normalize(leagueFullName + " " + leagueName) + " "
        let majorLeagues = [
            " indian premier league ", " ipl ", " women s premier league ", " womens premier league ", " wpl ",
            " big bash ", " bbl ", " wbbl ",
            " pakistan super league ", " psl ",
            " sa20 ",
            " caribbean premier league ", " cpl ",
            " the hundred ",
            " international league t20 ", " ilt20 ",
            " major league cricket ", " mlc ",
            " super smash ",
            " vitality blast ", " t20 blast ",
            " bangladesh premier league ", " bpl ",
            " lanka premier league ", " lpl ",
            " world cup ", " champions trophy ", " world test championship ",
            " asia cup ", " ashes ", " border gavaskar "
        ]
        if majorLeagues.contains(where: leagueText.contains) {
            return true
        }

        // International matches (Test / ODI / T20I) involving at least one ICC Full Member nation.
        let matchClass = event["class"] as? [String: Any] ?? [:]
        let intlID = text(matchClass["internationalClassId"])
        let eventType = text(event["eventType"]).lowercased()
        let isInternational = ["1", "2", "3"].contains(intlID)
            || ["test", "odi", "t20i"].contains(eventType)
        guard isInternational else { return false }

        // Exclude U19 / A-team / developmental sides from the international fast-pass.
        let combinedTeams = " " + ProfessionalChannelMatcher.normalize(awayName + " " + homeName) + " "
        if [" u19 ", " under 19 ", " a ", " xi ", " lions ", " emerging "].contains(where: combinedTeams.contains) {
            return false
        }

        let fullMembers = [
            "india", "australia", "england", "new zealand", "south africa",
            "pakistan", "west indies", "sri lanka", "bangladesh",
            "afghanistan", "ireland", "zimbabwe"
        ]
        let awayNorm = ProfessionalChannelMatcher.normalize(awayName)
        let homeNorm = ProfessionalChannelMatcher.normalize(homeName)
        func isFullMember(_ name: String) -> Bool {
            fullMembers.contains { member in
                name == member || name == "\(member) women" || name == "\(member) w"
            }
        }
        return isFullMember(awayNorm) || isFullMember(homeNorm)
    }

    /// Trims verbose multi-innings parenthetical notes (e.g. "115 & 217 (46.3 ov, target 340)")
    /// down to the concise headline score ("217" or "155/7") so cards stay crisp.
    private static func compactCricketScore(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let noParens = raw.components(separatedBy: "(").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? raw
        if let latestInnings = noParens.components(separatedBy: "&").last?.trimmingCharacters(in: .whitespacesAndNewlines),
           !latestInnings.isEmpty {
            return latestInnings
        }
        return noParens
    }

    private func feed(path: String, day: String, league: SportsLeague,
                      competition: SportsCompetition? = nil) async throws -> Feed {
        // Group 50 is every Division I game; without it ESPN lists only its
        // featured ones.
        let groups = league == .ncaab ? "&groups=50" : ""
        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard?dates=\(day)&limit=1000\(groups)") else {
            throw ExpandedSportsError.invalidResponse
        }
        if let saved = cache[url], now() < saved.until { return saved.feed }
        if let work = pending[url] { return try await work.value }
        let transport = self.transport, catalog = self.competitions
        let work = Task<Feed, Error> {
            let data = try await transport(url)
            let root = try Self.events(in: data)
            let games = league == .soccer
                ? Self.soccerGames(events: root, competitions: catalog, competition: competition)
                : league == .ncaab ? Self.collegeBasketballGames(events: root)
                : Self.racingGames(events: root, league: league)
            return Feed(games: games, count: root.count)
        }
        pending[url] = work
        defer { pending[url] = nil }
        let result = try await work.value
        let time = now()
        let changesSoon = result.games.contains {
            $0.state == "in" || ($0.state == "pre" && $0.start < time.addingTimeInterval(900)
                && $0.start > time.addingTimeInterval(-12 * 3600))
        }
        let ttl: TimeInterval = result.games.isEmpty ? 1800 : (changesSoon ? 45 : 600)
        cache[url] = Cached(feed: result, until: time.addingTimeInterval(ttl))
        cache = cache.filter { $0.value.until > time.addingTimeInterval(-86_400) }
        return result
    }

    private static func events(in data: Data) throws -> [[String: Any]] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = root["events"] as? [Any] else { throw ExpandedSportsError.invalidResponse }
        return events.compactMap { $0 as? [String: Any] }
    }

    static func soccerGames(data: Data, competitions: [SportsCompetition]) throws -> [SportsGame] {
        soccerGames(events: try events(in: data), competitions: competitions)
    }

    private static func soccerGames(events: [[String: Any]], competitions: [SportsCompetition],
                                     competition: SportsCompetition? = nil) -> [SportsGame] {
        let catalog = Dictionary(competitions.map { ($0.feedID, $0) }, uniquingKeysWith: { first, _ in first })
        return events.compactMap { event in
            let uid = text(event["uid"])
            let feedID = uid.components(separatedBy: "~l:").dropFirst().first?.components(separatedBy: "~").first
            guard let source = competition ?? feedID.flatMap({ catalog[$0] }),
                  feedID == nil || feedID == source.feedID,
                  let contest = (event["competitions"] as? [[String: Any]])?.first,
                  contest["timeValid"] as? Bool != false,
                  let start = SportsScheduleClient.parseDate(text(contest["date"] ?? event["date"])),
                  !text(event["id"]).isEmpty,
                  let sides = contest["competitors"] as? [[String: Any]],
                  let away = sides.first(where: { text($0["homeAway"]) == "away" }),
                  let home = sides.first(where: { text($0["homeAway"]) == "home" }),
                  let awayTeam = away["team"] as? [String: Any], let homeTeam = home["team"] as? [String: Any],
                  knownTeam(awayTeam), knownTeam(homeTeam) else { return nil }
            let status = Self.status(contest["status"] ?? event["status"])
            let venue = contest["venue"] as? [String: Any] ?? [:]
            var game = SportsGame(id: "soccer-\(text(event["id"]))", league: .soccer, start: start,
                awayTeam: text(awayTeam["displayName"]), homeTeam: text(homeTeam["displayName"]),
                awayAbbreviation: text(awayTeam["abbreviation"]), homeAbbreviation: text(homeTeam["abbreviation"]),
                awayLogo: text(awayTeam["logo"]), homeLogo: text(homeTeam["logo"]),
                awayScore: text(away["score"]), homeScore: text(home["score"]),
                awayColor: optionalText(awayTeam["color"]), homeColor: optionalText(homeTeam["color"]),
                awayRecord: record(away), homeRecord: record(home), venue: optionalText(venue["fullName"]),
                location: address(venue["address"]), status: status.label, state: status.state,
                broadcast: broadcasts(contest), eventName: nil)
            game.competition = source
            game.awayTeamID = text(awayTeam["id"]); game.homeTeamID = text(homeTeam["id"])
            let clock = (contest["status"] ?? event["status"]) as? [String: Any] ?? [:]
            game.soccer = SoccerScore(awayPenalties: optionalText(away["shootoutScore"]),
                homePenalties: optionalText(home["shootoutScore"]), awayAggregate: optionalText(away["aggregateScore"]),
                homeAggregate: optionalText(home["aggregateScore"]), period: clock["period"] as? Int,
                clockSeconds: clock["clock"] as? Double)
            return game
        }
    }

    static func collegeBasketballGames(data: Data) throws -> [SportsGame] {
        try teamGames(data: data, league: .ncaab)
    }

    /// Standard ESPN team-sport scoreboard parser shared across pro and college
    /// leagues (NFL, NCAAF, NBA, NHL, MLB, NCAAB).
    static func teamGames(data: Data, league: SportsLeague) throws -> [SportsGame] {
        teamGames(events: try events(in: data), league: league)
    }

    private static func collegeBasketballGames(events: [[String: Any]]) -> [SportsGame] {
        teamGames(events: events, league: .ncaab)
    }

    private static func teamGames(events: [[String: Any]], league: SportsLeague) -> [SportsGame] {
        events.compactMap { event in
            guard let contest = (event["competitions"] as? [[String: Any]])?.first,
                  contest["timeValid"] as? Bool != false,
                  let start = SportsScheduleClient.parseDate(text(contest["date"] ?? event["date"])),
                  !text(event["id"]).isEmpty,
                  let sides = contest["competitors"] as? [[String: Any]],
                  let away = sides.first(where: { text($0["homeAway"]) == "away" }),
                  let home = sides.first(where: { text($0["homeAway"]) == "home" }),
                  let awayTeam = away["team"] as? [String: Any], let homeTeam = home["team"] as? [String: Any],
                  knownTeam(awayTeam), knownTeam(homeTeam) else { return nil }
            let status = Self.status(contest["status"] ?? event["status"])
            let venue = contest["venue"] as? [String: Any] ?? [:]
            var game = SportsGame(id: "\(league.rawValue)-\(text(event["id"]))", league: league, start: start,
                awayTeam: text(awayTeam["displayName"]), homeTeam: text(homeTeam["displayName"]),
                awayAbbreviation: text(awayTeam["abbreviation"]), homeAbbreviation: text(homeTeam["abbreviation"]),
                awayLogo: text(awayTeam["logo"]), homeLogo: text(homeTeam["logo"]),
                awayScore: text(away["score"]), homeScore: text(home["score"]),
                awayColor: optionalText(awayTeam["color"]), homeColor: optionalText(homeTeam["color"]),
                awayRecord: record(away), homeRecord: record(home), venue: optionalText(venue["fullName"]),
                location: address(venue["address"]), status: status.label, state: status.state,
                broadcast: broadcasts(contest), eventName: nil)
            game.awayTeamID = text(awayTeam["id"]); game.homeTeamID = text(homeTeam["id"])
            game.awayRank = rank(away); game.homeRank = rank(home)
            return game
        }
    }

    /// A side's place in the Top 25; ESPN gives the unranked 99.
    private static func rank(_ side: [String: Any]) -> Int? {
        let value = (side["curatedRank"] as? [String: Any])?["current"]
        guard let current = (value as? Int) ?? (value as? NSNumber)?.intValue,
              (1...25).contains(current) else { return nil }
        return current
    }

    static func racingGames(data: Data, league: SportsLeague) throws -> [SportsGame] {
        racingGames(events: try events(in: data), league: league)
    }

    private static func racingGames(events: [[String: Any]], league: SportsLeague) -> [SportsGame] {
        guard league.isRacing else { return [] }
        return events.flatMap { event -> [SportsGame] in
            let eventID = text(event["id"]), name = text(event["name"])
            guard !eventID.isEmpty, !name.isEmpty else { return [] }
            let circuit = event["circuit"] as? [String: Any] ?? [:]
            return (event["competitions"] as? [[String: Any]] ?? []).compactMap { contest in
                guard contest["timeValid"] as? Bool != false,
                      let start = SportsScheduleClient.parseDate(text(contest["date"] ?? event["date"])) else { return nil }
                let kind = text((contest["type"] as? [String: Any])?["abbreviation"])
                let session = sessionTitle(kind, league: league)
                let id = text(contest["id"])
                guard !id.isEmpty else { return nil }
                let current = status(contest["status"] ?? event["status"])
                let entrants: [RacingSession.Entrant] = (contest["competitors"] as? [[String: Any]] ?? []).compactMap { entry in
                    guard let athlete = entry["athlete"] as? [String: Any], !text(entry["id"]).isEmpty,
                          !text(athlete["displayName"]).isEmpty else { return nil }
                    return .init(id: text(entry["id"]), name: text(athlete["displayName"]),
                        flag: optionalText((athlete["flag"] as? [String: Any])?["href"]),
                        position: current.state == "post" ? entry["order"] as? Int : nil)
                }
                var game = SportsGame(id: "\(league.rawValue)-\(eventID)-\(id)", league: league, start: start,
                    awayTeam: "", homeTeam: "", awayAbbreviation: "", homeAbbreviation: "", awayLogo: "", homeLogo: "",
                    awayScore: "", homeScore: "", awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil,
                    venue: optionalText(circuit["fullName"]), location: address(circuit["address"]),
                    status: current.label, state: current.state, broadcast: broadcasts(contest), eventName: name)
                game.race = RacingSession(eventID: eventID, kind: kind.isEmpty ? "Race" : kind, title: session,
                    circuit: optionalText(circuit["fullName"]), entrants: entrants)
                return game
            }
        }
    }

    static func sessionTitle(_ code: String, league: SportsLeague) -> String {
        switch code.lowercased() {
        case "fp1", "p1": "Practice 1"
        case "fp2", "p2": "Practice 2"
        case "fp3", "p3": "Practice 3"
        case "qual", "q", "qualifying": "Qualifying"
        case "sq", "ss", "sprint qual", "sprint qualifying", "sprint shootout": "Sprint Qualifying"
        case "sprint", "s": "Sprint"
        case "race", "r": "Race"
        case "": league == .nascar ? "Cup Series Race" : "Race"
        default: code
        }
    }

    private static func text(_ value: Any?) -> String {
        if let string = value as? String { return string.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
    private static func optionalText(_ value: Any?) -> String? { let value = text(value); return value.isEmpty ? nil : value }
    private static func knownTeam(_ team: [String: Any]) -> Bool {
        let name = text(team["displayName"]).uppercased()
        return !text(team["id"]).isEmpty && !name.isEmpty && !["TBD", "TBA", "WINNER", "LOSER"].contains(name)
    }
    private static func status(_ value: Any?) -> (label: String, state: String) {
        let record = value as? [String: Any] ?? [:], type = record["type"] as? [String: Any] ?? [:]
        let name = text(type["name"]).uppercased()
        let blocked = ["POSTPONED", "CANCELED", "CANCELLED", "ABANDONED", "SUSPENDED", "DELAYED"]
        let state = blocked.contains(where: name.contains) ? "unavailable" : text(type["state"])
        return (text(type["shortDetail"] ?? type["description"]), state)
    }
    private static func record(_ side: [String: Any]) -> String? {
        let records = side["records"] as? [[String: Any]] ?? []
        return optionalText((records.first { text($0["type"]) == "total" } ?? records.first)?["summary"])
    }
    private static func address(_ value: Any?) -> String? {
        guard let place = value as? [String: Any] else { return nil }
        let words = ["city", "state", "country"].compactMap { optionalText(place[$0]) }
        return words.isEmpty ? nil : Array(NSOrderedSet(array: words)).compactMap { $0 as? String }.joined(separator: ", ")
    }
    private static func broadcasts(_ contest: [String: Any]) -> String {
        var names: [String] = (contest["broadcasts"] as? [[String: Any]] ?? []).flatMap { $0["names"] as? [String] ?? [] }
        if names.isEmpty {
            names = (contest["geoBroadcasts"] as? [[String: Any]] ?? []).compactMap { optionalText(($0["media"] as? [String: Any])?["shortName"]) }
        }
        if names.isEmpty, let name = optionalText(contest["broadcast"]) { names = [name] }
        var seen: Set<String> = []
        return names.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ")
    }
}

private enum ExpandedSportsError: Error { case invalidResponse, incompleteCoverage }
