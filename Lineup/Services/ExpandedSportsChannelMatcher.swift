import Foundation

enum ExpandedSportsChannelMatcher {
    static func soccer(_ game: SportsGame) -> ProfessionalChannelMatcher.PreparedGame {
        func aliases(_ name: String, _ abbreviation: String) -> [String] {
            let normalized = ProfessionalChannelMatcher.normalize(name)
            let trim: Set<String> = ["fc", "afc", "cf", "sc", "ac", "fk"]
            var words = normalized.split(separator: " ").map(String.init)
            while let first = words.first, trim.contains(first) { words.removeFirst() }
            while let last = words.last, trim.contains(last) { words.removeLast() }
            let clean = words.joined(separator: " ")
            let special: [String: [String]] = [
                "manchester united": ["man utd", "man united"], "manchester city": ["man city"],
                "newcastle united": ["newcastle"], "tottenham hotspur": ["tottenham", "spurs"],
                "paris saint germain": ["psg"], "internazionale": ["inter milan"],
                "bayern munich": ["bayern munchen", "bayern"], "atletico madrid": ["atletico de madrid"],
                "united states": ["usa"], "south korea": ["korea republic"], "czechia": ["czech republic"]
            ]
            let unsafe: Set<String> = ["united", "city", "real", "sporting", "athletic", "national", "racing", "inter"]
            let code = ProfessionalChannelMatcher.normalize(abbreviation)
            return Array(Set(([normalized, clean, code.count >= 3 ? code : ""] + (special[clean] ?? []))
                .filter { !$0.isEmpty && !unsafe.contains($0) })).map(ProfessionalChannelMatcher.pad)
        }
        return .init(away: aliases(game.awayTeam, game.awayAbbreviation),
                     home: aliases(game.homeTeam, game.homeAbbreviation), start: game.start, isLive: game.isLive)
    }

    private static let genericSoccerTitles: Set<String> = ["", "live", "soccer", "football", "live soccer", "live football", "mls", "nwsl",
        "premier league", "no program information", "no guide information", "tba"]

    static func soccerScore(channel: ProfessionalChannelMatcher.PreparedChannel,
                            prepared: ProfessionalChannelMatcher.PreparedGame, game: SportsGame, now: Date) -> Int? {
        guard channel.eligible, !prepared.away.isEmpty, !prepared.home.isEmpty else { return nil }
        // What the two are both called tells neither from the other.
        let away = prepared.away.filter { !prepared.home.contains($0) }, home = prepared.home.filter { !prepared.away.contains($0) }
        func identifies(_ text: String) -> Bool {
            guard away.contains(where: { SportsText.contains(text, $0) }), home.contains(where: { SportsText.contains(text, $0) }) else { return false }
            if [" u17 ", " u19 ", " u20 ", " u21 ", " u23 ", " under 17 ", " under 19 ", " under 20 ", " under 21 ", " under 23 "]
                .contains(where: { SportsText.contains(text, $0) }) { return false }
            // Identical national-team names need women's-competition evidence.
            let women = [" women ", " womens ", " wwc "].contains(where: { SportsText.contains(text, $0) })
            if game.competition?.id == "fifa.wwc" {
                return women
            }
            return game.competition?.id == "usa.nwsl" || !women
        }
        let point = game.isLive ? now : game.start
        let current = channel.listings.filter { $0.start <= point && point < $0.end }
        let confirms = current.contains {
            $0.start <= game.start.addingTimeInterval(1800) && $0.end > game.start
                && identifies($0.text) && !archive($0.text, at: game.start)
        }
        let silent = current.allSatisfy { $0.detail.isEmpty && genericSoccerTitles.contains($0.title) }
        if identifies(channel.padded), confirms || silent, !archive(channel.padded, at: game.start) { return 400 }
        return confirms ? 300 : nil
    }

    static func cricket(_ game: SportsGame) -> ProfessionalChannelMatcher.PreparedGame {
        func aliases(_ name: String, _ abbreviation: String) -> [String] {
            let normalized = ProfessionalChannelMatcher.normalize(name)
            let code = ProfessionalChannelMatcher.normalize(abbreviation)
            let unsafe: Set<String> = [
                "united", "city", "stars", "kings", "royals", "giants", "warriors",
                "blues", "reds", "region", "cricket", "club", "xi", "men", "women",
                "a", "u19", "under", "north", "south", "east", "west", "central"
            ]
            var terms: [String] = [normalized]
            if code.count >= 3 { terms.append(code) }
            // Include distinctive mascot/franchise words (e.g. "thunder", "strikers",
            // "scorchers", "sixers", "renegades", "hurricanes", "knight riders").
            let words = normalized.split(separator: " ").map(String.init)
            if let last = words.last, last.count >= 4, !unsafe.contains(last) {
                terms.append(last)
            }
            if words.count >= 2 {
                let firstTwo = words.prefix(2).joined(separator: " ")
                if !unsafe.contains(firstTwo) { terms.append(firstTwo) }
            }
            return Array(Set(terms.filter { !$0.isEmpty && !unsafe.contains($0) }))
                .map(ProfessionalChannelMatcher.pad)
        }
        return .init(away: aliases(game.awayTeam, game.awayAbbreviation),
                     home: aliases(game.homeTeam, game.homeAbbreviation), start: game.start, isLive: game.isLive)
    }

    static func cricketScore(channel: ProfessionalChannelMatcher.PreparedChannel,
                             prepared: ProfessionalChannelMatcher.PreparedGame, game: SportsGame, now: Date) -> Int? {
        guard channel.eligible else { return nil }
        guard ![" replay ", " classic ", " highlights ", " radio ", " audio "]
            .contains(where: { channel.padded.contains($0) }) else { return nil }

        let shared = Set(prepared.away).intersection(prepared.home)
        let away = prepared.away.filter { !shared.contains($0) }
        let home = prepared.home.filter { !shared.contains($0) }

        func identifiesBoth(_ text: String) -> Bool {
            !away.isEmpty && !home.isEmpty
                && away.contains(where: { SportsText.contains(text, $0) })
                && home.contains(where: { SportsText.contains(text, $0) })
        }
        func identifiesOne(_ text: String) -> Bool {
            away.contains(where: { SportsText.contains(text, $0) }) || home.contains(where: { SportsText.contains(text, $0) })
        }

        // Series / competition name from ESPN (stored in `game.location`), e.g.
        // "Big Bash League", "BBL", "IPL", "The Ashes", "PSL", "SA20", "Quaid-e-Azam".
        let rawSeries = ProfessionalChannelMatcher.normalize(game.location ?? "")
        var seriesTokens: [String] = []
        if rawSeries.count >= 3 {
            seriesTokens.append(ProfessionalChannelMatcher.pad(rawSeries))
            let trimmed = rawSeries
                .replacingOccurrences(of: " 2025 26", with: "")
                .replacingOccurrences(of: " 2026 27", with: "")
                .replacingOccurrences(of: " 2026", with: "")
                .trimmingCharacters(in: .whitespaces)
            if trimmed.count >= 3, trimmed != rawSeries {
                seriesTokens.append(ProfessionalChannelMatcher.pad(trimmed))
            }
            if rawSeries.contains("big bash") { seriesTokens.append(" bbl ") }
            if rawSeries.contains("indian premier") { seriesTokens.append(" ipl ") }
            if rawSeries.contains("pakistan super") { seriesTokens.append(" psl ") }
            if rawSeries.contains("caribbean premier") { seriesTokens.append(" cpl ") }
        }
        func identifiesSeries(_ text: String) -> Bool {
            !seriesTokens.isEmpty && seriesTokens.contains(where: { SportsText.contains(text, $0) })
        }

        let cricketOnlyNetworks = [
            " willow ", " sky sports cricket ", " sky cricket ", " fox cricket ",
            " supersport cricket ", " astro cricket ", " criclife ", " cricket gold ",
            " cricket "
        ]
        let cricketBroadcasters = cricketOnlyNetworks + [
            " sky sport nz ", " sky sports nz ", " sky new zealand ", " sky nz ",
            " fox sports australia ", " fox sports au ", " fox sports 501 ",
            " star sports ", " ten sports ", " sony ten ", " ptv sports ", " a sports ",
            " tnt sports ", " tnt sport ", " geo super "
        ]
        let isCricketOnly = cricketOnlyNetworks.contains(where: { channel.padded.contains($0) })
        let isCricketBroadcaster = cricketBroadcasters.contains(where: { channel.padded.contains($0) })

        let point = game.isLive ? now : game.start
        let current = channel.listings.filter { $0.start <= point && point < $0.end }
        let generic: Set<String> = [
            "", "live", "cricket", "live cricket", "cricket live",
            "no program information", "no guide information", "tba"
        ]
        let silentOrGeneric = current.isEmpty || current.allSatisfy {
            generic.contains($0.title) && $0.detail.isEmpty
        }

        // 1. Direct event channel naming BOTH teams (e.g. "Cricket PPV 1: India vs Australia").
        let listingBoth = current.contains { !archive($0.text, at: game.start) && identifiesBoth($0.text) }
        if !archive(channel.padded, at: game.start), identifiesBoth(channel.padded) && (listingBoth || silentOrGeneric) {
            return 400
        }
        // 2. EPG listing explicitly names BOTH teams at match time.
        if listingBoth { return 320 }

        // 3. EPG listing (or channel name) confirms the exact series/tournament
        //    (e.g. Big Bash League / BBL, IPL, The Ashes, PSL, SA20, Super Smash)
        //    on a known cricket broadcaster. Never match blank EPGs on multi-sport channels.
        let listingSeries = current.contains {
            !archive($0.text, at: game.start) && identifiesSeries($0.text)
        }
        if isCricketBroadcaster && (listingSeries || (!archive(channel.padded, at: game.start) && identifiesSeries(channel.padded) && silentOrGeneric)) {
            return 260
        }

        // 4. On a strictly Cricket-only channel (Willow, Sky Cricket, Fox Cricket,
        //    SuperSport Cricket, Astro Cricket), EPG naming one of the two teams
        //    during match time confirms coverage.
        let listingOneTeam = current.contains {
            !archive($0.text, at: game.start) && identifiesOne($0.text)
        }
        if isCricketOnly && listingOneTeam {
            return 200
        }
        return nil
    }

    static func racingScore(channel: ProfessionalChannelMatcher.PreparedChannel, game: SportsGame, now: Date) -> Int? {
        guard channel.eligible, let race = game.race else { return nil }
        let name = ProfessionalChannelMatcher.normalize(game.eventName ?? "")
        let city = ProfessionalChannelMatcher.normalize(game.location?.components(separatedBy: ",").first ?? "")
        let circuit = ProfessionalChannelMatcher.normalize(race.circuit ?? "")
        var venues = [circuit, city].filter { $0.count >= 4 }
        // Names from the current event, never a broadcaster name or "GP" alone.
        for place in ["united states", "australian", "australia", "chinese", "china", "japanese", "japan", "miami",
                      "canadian", "canada", "monaco", "barcelona", "austrian", "austria", "british", "great britain",
                      "belgian", "belgium", "hungarian", "hungary", "dutch", "netherlands", "italian", "italy",
                      "madrid", "spanish", "azerbaijan", "bahrain", "singapore", "mexico", "brazil", "sao paulo",
                      "las vegas", "qatar", "abu dhabi", "saudi arabian", "saudi arabia"] {
            if ProfessionalChannelMatcher.pad(name).contains(ProfessionalChannelMatcher.pad(place)) { venues.append(place) }
        }
        if game.league == .nascar, let track = name.components(separatedBy: " at ").last, track != name {
            venues.append(track)
        }
        let venueAliases = Set(venues.map(ProfessionalChannelMatcher.pad))
        guard !venueAliases.isEmpty else { return nil }
        func identifies(_ text: String) -> Bool {
            let series = game.league == .f1
                ? [" f1 ", " formula 1 ", " formula one "].contains(where: { SportsText.contains(text, $0) })
                : text.contains(" nascar ") || text.contains(" cup series ")
            guard series, venueAliases.contains(where: { SportsText.contains(text, $0) }), !archive(text, at: game.start) else { return false }
            if game.league == .nascar,
               [" xfinity ", " truck ", " trucks ", " arca ", " o reilly "].contains(where: { SportsText.contains(text, $0) }) { return false }
            if [" pre race ", " prerace ", " countdown ", " post race ", " paddock ", " highlights "].contains(where: { SportsText.contains(text, $0) }) { return false }
            let sprint = text.contains(" sprint ")
            let qualifying = text.contains(" qualifying ") || text.contains(" qualification ") || text.contains(" qual ")
            let practice = text.contains(" practice ") || [" fp1 ", " fp2 ", " fp3 "].contains(where: { SportsText.contains(text, $0) })
            switch race.title {
            case "Practice 1", "Practice 2", "Practice 3":
                let number = String(race.title.suffix(1))
                let word = ["1": "first", "2": "second", "3": "third"][number]!
                return !qualifying && !sprint && [" fp\(number) ", " practice \(number) ", " \(word) practice "].contains(where: { SportsText.contains(text, $0) })
            case "Qualifying": return qualifying && !sprint && !practice
            case "Sprint Qualifying": return sprint && qualifying && !practice
            case "Sprint": return sprint && !qualifying && !practice
            case "Race", "Cup Series Race": return !practice && !qualifying && !sprint
            default: return text.contains(ProfessionalChannelMatcher.pad(ProfessionalChannelMatcher.normalize(race.title)))
            }
        }
        let point = game.isLive ? now : game.start
        let current = channel.listings.filter { $0.start <= point && point < $0.end }
        let confirms = current.contains {
            $0.start <= game.start.addingTimeInterval(1800) && $0.end > game.start && identifies($0.text)
        }
        let generic: Set<String> = ["", "live", "f1", "formula 1", "formula one", "nascar", "motorsport", "motor racing", "no program information", "tba"]
        let silent = current.allSatisfy { generic.contains($0.title) && $0.detail.isEmpty }
        if identifies(channel.padded) && (confirms || silent) { return 400 }
        return confirms ? 300 : nil
    }

    private static func archive(_ text: String, at date: Date) -> Bool {
        if [" replay ", " classic ", " classics ", " highlights ", " preview ", " review ", " recap ", " documentary ", " encore "]
            .contains(where: { SportsText.contains(text, $0) }) { return true }
        // Few listings hold a year, and asking for the calendar costs more than
        // reading one: every thread asking waits its turn for the same lock.
        guard text.utf8.contains(where: { (0x30...0x39).contains($0) }) else { return false }
        let years = text.split(separator: " ").compactMap { Int($0) }.filter { (1968...2100).contains($0) }
        guard !years.isEmpty else { return false }
        let year = Calendar.current.component(.year, from: date)
        return years.contains { $0 != year }
    }
}
