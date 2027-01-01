import Foundation

// Pure matching policy, shared with the standalone regression checks.
enum CollegeChannelMatcher {
    struct Listing: Sendable {
        let title: String
        let detail: String
        let start: Date
        let end: Date
        let text: String

        // No padded copy and no word set here, deliberately. Both were tried:
        // they turn a scan into a lookup, and on a real provider they also add
        // about a hundred and forty megabytes -- a hundred and sixty thousand
        // listings, each carrying a second copy of its text and a set of its
        // words. The app froze while playing a channel, which is exactly when
        // video buffers land on top. A matcher does not get to spend that.
        init(title: String, detail: String, start: Date, end: Date) {
            self.title = title
            self.detail = detail
            self.start = start
            self.end = end
            text = CollegeChannelMatcher.normalized(title + " " + detail)
        }
    }

    struct Matchup: Sendable {
        let broadcast: String
        let away: String
        let home: String
        let awayAbbreviation: String
        let homeAbbreviation: String
        let kickoff: Date
        let isLive: Bool
        let isDelayed: Bool
        let expectedNetworks: Set<String>
        let awayAliases: [String]
        let homeAliases: [String]
        /// Each alias padded once, rather than once per channel it is tried
        /// against.
        let awayAliasNeedles: [String]
        let homeAliasNeedles: [String]
        /// A basketball game rather than a football one: which guide titles
        /// say nothing more than the sport, and which say another sport.
        let basketball: Bool

        init(broadcast: String, away: String, home: String, awayAbbreviation: String,
             homeAbbreviation: String, kickoff: Date, isLive: Bool, status: String = "",
             basketball: Bool = false) {
            self.basketball = basketball
            self.broadcast = broadcast
            self.away = away
            self.home = home
            self.awayAbbreviation = awayAbbreviation
            self.homeAbbreviation = homeAbbreviation
            self.kickoff = kickoff
            self.isLive = isLive
            isDelayed = CollegeChannelMatcher.isDelayed(status: status)
            expectedNetworks = CollegeChannelMatcher.networks(broadcast)
            awayAliases = CollegeChannelMatcher.teamAliases(away, abbreviation: awayAbbreviation)
            homeAliases = CollegeChannelMatcher.teamAliases(home, abbreviation: homeAbbreviation)
            awayAliasNeedles = awayAliases.map { " " + $0 + " " }
            homeAliasNeedles = homeAliases.map { " " + $0 + " " }
        }
    }

    static func isDelayed(status: String) -> Bool {
        let status = normalized(status)
        return ["delay", "delayed", "suspended", "suspension", "power outage"].contains {
            contains(status, phrase: $0)
        } && !["postponed", "canceled", "cancelled", "final"].contains {
            contains(status, phrase: $0)
        }
    }

    static func allowsNetworkFallback(for game: Matchup, slate: [Matchup]) -> Bool {
        let expected = game.expectedNetworks
        return !slate.contains { other in
            guard other.away != game.away || other.home != game.home || other.kickoff != game.kickoff else { return false }
            let overlaps = ((game.isLive || game.isDelayed) && (other.isLive || other.isDelayed))
                || abs(other.kickoff.timeIntervalSince(game.kickoff)) < 3 * 60 * 60
            return overlaps && !other.expectedNetworks.isDisjoint(with: expected)
        }
    }

    struct Candidate: Sendable {
        let id: Int
        let name: String
        let listings: [Listing]
        let normalizedName: String
        let networkIDs: Set<String>
        /// Whether this channel is disqualified on its name alone -- radio, a
        /// replay, another sport.
        ///
        /// It depends on nothing but the name, and it was being worked out
        /// inside the score, which runs once per game. Twenty thousand
        /// candidates against twenty-eight college games is half a million
        /// times, each rebuilding the same nineteen-string list and padding
        /// the same name nineteen times over. That was sixteen seconds of
        /// every launch.
        let isBlocked: Bool
        /// Named for one sport, which rules it out for the other: a football
        /// feed for a basketball game, a basketball feed for a football one,
        /// a women's feed for a men's game.
        let namesFootball: Bool
        let namesBasketball: Bool
        let namesWomen: Bool

        init(id: Int, name: String, listings: [Listing]) {
            self.id = id
            self.name = name
            self.listings = listings
            let normalized = CollegeChannelMatcher.normalized(name)
            normalizedName = normalized
            networkIDs = CollegeChannelMatcher.networks(normalized: normalized)
            let padded = " " + normalized + " "
            isBlocked = CollegeChannelMatcher.blockedPhrases.contains { SportsText.contains(padded, $0) }
            namesFootball = padded.contains(" football ")
            namesBasketball = padded.contains(" basketball ")
            namesWomen = CollegeChannelMatcher.womenPhrases.contains { SportsText.contains(padded, $0) }
        }

        /// The same channel with other listings. What its name says is kept:
        /// that is the same for every game, and is most of the work.
        init(_ channel: Candidate, listings: [Listing]) {
            id = channel.id
            name = channel.name
            self.listings = listings
            normalizedName = channel.normalizedName
            networkIDs = channel.networkIDs
            isBlocked = channel.isBlocked
            namesFootball = channel.namesFootball
            namesBasketball = channel.namesBasketball
            namesWomen = channel.namesWomen
        }
    }

    /// Padded once, because a word match is a search for " phrase " inside
    /// " text " and padding at the point of comparison allocates two strings
    /// every time it is asked.
    static let blockedPhrases = ["radio", "audio", "sirius", "podcast", "music", "nfhs", "news",
                                 "business", "high school", "baseball", "soccer",
                                 "volleyball", "softball", "lacrosse", "hockey", "tennis",
                                 "replay", "classic"].map { " " + $0 + " " }
    /// A women's game, which a men's basketball game shares its schools with.
    static let womenPhrases = ["women", "womens", "women s", "wbb", "ncaaw"].map { " " + $0 + " " }

    /// Rules a channel out by its name for the game's sport.
    ///
    /// "Basketball" was blocked for every college game while college meant
    /// football, and stayed blocked once basketball came: every channel or
    /// guide entry that said "Men's Basketball" was thrown out, and with it
    /// the one channel the TV Guide showed carrying the game.
    static func blocked(_ candidate: Candidate, for game: Matchup) -> Bool {
        if candidate.isBlocked { return true }
        return game.basketball ? candidate.namesFootball || candidate.namesWomen : candidate.namesBasketball
    }

    // Evidence outranks provider ordering. Multiple valid feeds are alternatives,
    // even when the provider gives each quality or affiliate a different EPG ID.
    static func select(_ candidates: [Candidate], game: Matchup, now: Date, allowNetworkFallback: Bool = true) -> Int? {
        candidates.compactMap { candidate -> (id: Int, score: Int)? in
            score(candidate: candidate, game: game, now: now, allowNetworkFallback: allowNetworkFallback)
                .map { (candidate.id, $0) }
        }.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }.first?.id
    }

    static func score(channel: String, listings: [Listing], game: Matchup, now: Date, allowNetworkFallback: Bool = true) -> Int? {
        score(candidate: Candidate(id: 0, name: channel, listings: listings), game: game, now: now, allowNetworkFallback: allowNetworkFallback)
    }

    static func score(candidate: Candidate, game: Matchup, now: Date, allowNetworkFallback: Bool) -> Int? {
        let name = candidate.normalizedName
        let listings = candidate.listings
        // Settled when the candidate was built, not here.
        guard !blocked(candidate, for: game) else { return nil }
        let markers = nonGameMarkers(game)
        let expected = game.expectedNetworks
        let actual = candidate.networkIDs
        let networkMatch = actual.count == 1 && actual.isSubset(of: expected)
        if !actual.isEmpty && !expected.isEmpty && !networkMatch { return nil }
        // Delayed games can remain pregame or live. The guide still follows its
        // original clock; an explicit delay keeps same-day game evidence usable.
        let delayActive = game.isDelayed && game.kickoff <= now
            && now.timeIntervalSince(game.kickoff) < 12 * 60 * 60
        if game.isDelayed && now.timeIntervalSince(game.kickoff) >= 12 * 60 * 60 { return nil }
        func teams(_ listing: Listing) -> Bool {
            titleMatches(padded: " " + listing.text + " ", game: game)
        }
        func teamsInName() -> Bool { titleMatches(padded: " " + name + " ", game: game) }
        let point = (game.isLive || delayActive) ? now : game.kickoff
        let current = listings.filter { $0.start <= point && point < $0.end }
        if delayActive && current.contains(where: { listing in
            !teams(listing) && ["vs", "versus", "at"].contains(where: { contains(listing.text, phrase: $0) })
        }) { return nil }
        let relevant = listings.filter {
            $0.end > $0.start && $0.start <= game.kickoff.addingTimeInterval(1800)
                && $0.end > game.kickoff
                && (!(game.isLive || delayActive) || ($0.start <= now &&
                    (now < $0.end.addingTimeInterval(90 * 60) || (delayActive && networkMatch))))
        }
        if relevant.contains(where: { listing in
            let text = listing.text
            return teams(listing) && !markers.contains(where: { contains(text, phrase: $0) })
        }) { return networkMatch ? 400 : 300 }

        // Generic or absent listings are common. An explicit different program
        // must not be overridden by the channel's event name or network label.
        let generic = game.basketball ? genericBasketballTitles : genericFootballTitles
        let notGeneric = game.basketball ? basketballElsewhere : footballElsewhere
        let genericGuide = current.allSatisfy({
            // Few titles get as far as their description, which is long.
            guard generic.contains(normalized($0.title)) else { return false }
            let detail = " " + normalized($0.detail) + " "
            return !notGeneric.contains { SportsText.contains(detail, $0) }
        })
        // Only known interruption/studio coverage may stand in for a delayed
        // game. Another named game still requires manual selection.
        let delayCoverage = delayActive && current.allSatisfy {
            let title = normalized($0.title)
            let placeholder = ["sportscenter", "game delay", "weather delay", "rain delay", "power outage", "coverage will resume"].contains {
                contains(title, phrase: $0)
            }
            return (generic.contains(title) || placeholder)
                && !["vs", "versus", "at", "replay", "classic"].contains(where: { contains(title, phrase: $0) })
        }
        // A guide title we cannot fully parse must not veto the advertised network.
        // One confirmed school is decisive because a team plays one game at a time,
        // and the exact advertised network keeps an unrelated feed from qualifying.
        let partialGuide = networkMatch && !current.isEmpty && current.allSatisfy { listing in
            let text = listing.text
            guard !markers.contains(where: { contains(text, phrase: $0) }) else { return false }
            return sideMatches(text, names: game.awayAliases) != sideMatches(text, names: game.homeAliases)
        }
        guard genericGuide || delayCoverage || partialGuide else { return nil }

        // A specifically named event feed can work without XMLTV metadata.
        if genericGuide && teamsInName() { return networkMatch ? 250 : 200 }

        // One identified school outranks a blind network match but never a feed
        // that names the matchup outright.
        if partialGuide { return 150 }

        // Only linear national sports networks are safe without team evidence.
        // Affiliates, regional feeds and multiplex services still need a matchup.
        let national: Set<String> = ["espn", "espn2", "espnu", "fs1", "fs2", "cbssn", "accn", "secn"]
        guard allowNetworkFallback, networkMatch, actual.isSubset(of: national),
              !["uk", "au", "australia", "ca", "can", "canada", "caribbean", "deportes", "extra", "alternate", "alt", "ncaa", "ncaaf", "ncaab", "cfb", "cbb", "vs", "versus", "at", "event"].contains(where: { contains(name, phrase: $0) }),
              !candidate.name.contains("@") else { return nil }
        // Numbered event slots (ESPN 01, SEC Network 3, etc.) are not the
        // main linear channel. Only ESPN 2 / Fox Sports 1 / Fox Sports 2 use digits.
        let networkName = name.replacingOccurrences(of: "espn 2", with: "espn2")
            .replacingOccurrences(of: "fox sports 1", with: "fs1")
            .replacingOccurrences(of: "fox sports 2", with: "fs2")
        guard !networkName.split(separator: " ").contains(where: { Int($0) != nil }) else { return nil }
        return current.isEmpty ? 100 : 120
    }

    /// Words that say a generic title's listing is something in particular.
    private static let basketballElsewhere = ["vs", "versus", "at", "replay", "highlights", "football"].map { " " + $0 + " " }
    private static let footballElsewhere = ["vs", "versus", "at", "replay", "highlights", "basketball"].map { " " + $0 + " " }

    private static let genericBasketballTitles: Set<String> = ["", "college basketball", "ncaa basketball", "mens college basketball", "men s college basketball", "ncaab", "cbb", "basketball", "live", "no information", "no program information", "to be announced", "tba"]
    private static let genericFootballTitles: Set<String> = ["", "college football", "ncaa football", "ncaaf", "cfb", "football", "live", "no information", "no program information", "to be announced", "tba"]

    // Programming that is about a game without being the game itself, or that is
    // plainly another sport. Shared by the evidence and partial-evidence checks.
    static let sharedNonGameMarkers: [String] = ["replay", "classic", "highlights", "sportscenter", "gameday", "preview", "baseball", "soccer", "volleyball", "softball", "lacrosse", "hockey", "tennis"]
    static let footballNonGameMarkers = sharedNonGameMarkers + ["basketball"]
    static let basketballNonGameMarkers = sharedNonGameMarkers + ["football", "women", "womens", "women s", "wbb", "ncaaw"]

    /// A basketball listing says "basketball", and a football one says
    /// "football": each is only the other sport's mark.
    static func nonGameMarkers(_ game: Matchup) -> [String] {
        game.basketball ? basketballNonGameMarkers : footballNonGameMarkers
    }

    static let mascots: [String] = ["crimson tide", "fighting irish", "yellow jackets", "golden bears", "golden gophers", "red raiders", "blue devils", "tar heels", "nittany lions", "sun devils", "horned frogs", "demon deacons", "fighting illini", "mountaineers", "seminoles", "mustangs", "cougars", "huskies", "bulldogs", "tigers", "wildcats", "cardinals", "owls", "longhorns", "sooners", "buckeyes", "wolverines", "ducks", "beavers", "gators", "volunteers", "razorbacks", "rebels", "aggies", "spartans", "trojans", "bruins", "badgers", "hawkeyes", "cyclones", "jayhawks", "cowboys", "bears", "buffaloes", "utes", "hoosiers", "boilermakers", "terrapins", "scarlet knights", "panthers", "eagles", "hokies", "cavaliers", "orange", "wolfpack", "commodores", "gamecocks", "hurricanes", "knights", "golden knights", "black knights", "midshipmen", "green wave", "golden eagles", "golden flashes", "golden hurricane", "thundering herd", "mean green", "blue raiders", "red wolves", "redhawks", "red hawks", "bobcats", "rockets", "falcons", "zips", "bulls", "broncos", "chippewas", "minutemen", "monarchs", "flames", "hilltoppers", "bearkats", "bearcats", "roadrunners", "miners", "lobos", "wolf pack", "aztecs", "rainbow warriors", "warriors", "rams", "ragin cajuns", "warhawks", "jaguars", "chanticleers", "dukes", "pirates", "blazers", "49ers", "leopards", "bison", "jackrabbits"].sorted { $0.count > $1.count }

    // Tokens that carry school identity. Trimming one turns a school into a
    // different school: Ohio State into Ohio, New Mexico into New.
    static let identityTokens: Set<String> = ["state", "st", "tech", "a", "m", "am", "oh", "ohio", "fl", "florida", "southern", "northern", "eastern", "western", "central", "north", "south", "east", "west", "new", "atlantic", "international", "christian", "college", "university", "poly", "valley", "sam", "saint", "holy", "old", "bay", "carolina", "dakota", "michigan", "illinois", "kentucky"]
    // A school name that is only a direction or qualifier cannot stand alone.
    // "southern" is the exception: Southern University is named exactly that, so
    // it stays and the qualifier guards below keep it out of Southern Miss,
    // Georgia Southern, Southern Illinois and the rest.
    static let genericSchools: Set<String> = ["northern", "eastern", "western", "central", "north", "south", "east", "west", "new", "state", "saint", "holy", "old", "big", "the"]
    // First word of a two-word mascot: Blue Hens, Big Red, Golden Lions.
    static let mascotModifiers: Set<String> = ["blue", "big", "black", "red", "golden", "fighting", "green", "mountain", "runnin", "rainbow", "scarlet", "crimson", "thundering", "demon", "horned", "nittany", "sun", "tar", "yellow", "wolf", "ragin", "delta", "white", "purple", "flying", "screaming", "mean", "war", "great", "sea", "night", "fightin"]
    static let synonyms: [[String]] = [
        ["smu", "southern methodist"], ["florida state", "fsu"],
        ["ole miss", "mississippi"], ["uconn", "connecticut"],
        ["umass", "massachusetts"], ["ucf", "central florida"],
        ["usf", "south florida"], ["lsu", "louisiana state"],
        ["tcu", "texas christian"], ["byu", "brigham young"],
        ["utsa", "texas san antonio"], ["utep", "texas el paso"],
        ["miami oh", "miami ohio"], ["miami", "miami fl", "miami florida"],
        ["southern miss", "southern mississippi"], ["pitt", "pittsburgh"],
        ["app state", "appalachian state"], ["hawai i", "hawaii"]]
    // A following token that continues a longer school name, or a preceding token
    // that starts one: Florida is not Florida State, Virginia is not West Virginia.
    static let trailingQualifiers: [String] = ["state", "st", "tech", "a m", "atlantic", "international", "oh", "ohio", "southern", "valley", "monroe", "peay", "pine", "christian", "poly", "dominion", "cross", "brook", "force", "wesleyan", "central", "illinois", "utah", "carolina", "methodist", "miss", "mississippi", "houston", "jaguars", "california"]
    static let leadingQualifiers: [String] = ["west", "east", "north", "south", "western", "eastern", "northern", "southern", "central", "southeastern", "northeastern", "southwestern", "northwestern", "middle", "sam", "prairie", "abilene", "stephen", "f", "houston", "texas", "charleston", "gardner", "holy", "saint", "old", "georgia"]

    static func normalized(_ value: String) -> String {
        SportsText.normalize(value, plusIsWord: true)
    }

    static func contains(_ text: String, phrase: String) -> Bool {
        SportsText.contains(" " + text + " ", " " + phrase + " ")
    }

    /// The words a network's name starts with. A channel with none of them, as
    /// most of a provider's have, names no network and needs no further reading.
    private static let networkWords: Set<String> = ["usa", "espn", "espnplus", "espnews", "espn2", "espnu", "fs1", "fs2",
        "fox", "cbssn", "cbs", "nbc", "abc", "btn", "big", "acc", "accnx", "accn", "secn", "sec", "cw", "peacock"]
    private static let qualitySuffixes = ["hd", "sd", "uhd", "fhd"]
    private static let suffixedNetworks: Set<String> = ["espn2", "espnu", "espn", "fs1", "fs2", "cbssn", "accn", "secn"]

    static func networks(_ value: String) -> Set<String> {
        networks(normalized: normalized(value))
    }

    private static func networks(normalized value: String) -> Set<String> {
        var words = value.split(separator: " ").map(String.init)
        // "ESPN2HD" is ESPN2, and "ESPNUHD" is ESPNU rather than ESPN in UHD.
        for index in words.indices {
            for suffix in qualitySuffixes where words[index].hasSuffix(suffix) {
                let base = String(words[index].dropLast(suffix.count))
                if suffixedNetworks.contains(base) { words[index] = base; break }
            }
        }
        guard words.contains(where: networkWords.contains) else { return [] }
        let text = words.joined(separator: " ")
        guard !contains(text, phrase: "news"), !contains(text, phrase: "business") else { return [] }
        let aliases: [(String, [String])] = [
            // Only the full name: providers prefix channels "USA:" by country.
            ("usa", ["usa network"]),
            ("espnplus", ["espn plus", "espnplus"]), ("espnnews", ["espnews", "espn news"]),
            ("espn2", ["espn2", "espn 2"]),
            ("espnu", ["espnu", "espn u"]), ("espn", ["espn"]),
            ("fs1", ["fs1", "fox sports 1"]), ("fs2", ["fs2", "fox sports 2"]),
            ("fox", ["fox"]), ("cbssn", ["cbssn", "cbs sports network"]),
            ("cbs", ["cbs"]), ("nbc", ["nbc"]), ("abc", ["abc"]),
            ("btn", ["btn", "big ten network"]), ("accplus", ["acc network extra", "accnx", "accn plus"]),
            ("accn", ["accn", "acc network"]), ("secplus", ["sec network plus", "secn plus"]),
            ("secn", ["secn", "sec network"]), ("cw", ["cw"]),
            ("peacock", ["peacock"])
        ]
        // Consume specific names first so ESPN2/ESPN+ cannot also become ESPN.
        var remaining = " " + text + " "
        var result: Set<String> = []
        for (network, names) in aliases {
            for name in names where remaining.contains(" " + name + " ") {
                result.insert(network)
                remaining = remaining.replacingOccurrences(of: " " + name + " ", with: " ")
            }
        }
        return result
    }

    static func teamAliases(_ team: String, abbreviation: String) -> [String] {
        let full = normalized(team)
        // A mascot list can never cover every program, and an unknown mascot used
        // to leave the school name unrecoverable, which rejected the one channel
        // carrying the game. Trim a known mascot when there is one, then also offer
        // the name minus a one- or two-word trailing mascot, never trimming a token
        // that carries school identity.
        let suffix = mascots.first { full.hasSuffix(" " + $0) }
        let school = suffix.map { String(full.dropLast($0.count + 1)) } ?? full
        var result: Set<String> = [full]
        func offer(_ name: String) {
            guard !name.isEmpty, !genericSchools.contains(name),
                  !synonyms.contains(where: { $0.contains(name) && !$0.contains(school) }) else { return }
            result.insert(name)
        }
        offer(school)
        let tokens = full.split(separator: " ").map(String.init)
        if tokens.count > 1, let last = tokens.last, !identityTokens.contains(last) {
            offer(tokens.dropLast().joined(separator: " "))
            let modifier = tokens[tokens.count - 2]
            if tokens.count > 2, mascotModifiers.contains(modifier), !identityTokens.contains(modifier) {
                offer(tokens.dropLast(2).joined(separator: " "))
            }
        }
        for group in synonyms where group.contains(school) { result.formUnion(group) }
        for name in Array(result) {
            if name.contains(" state") { result.insert(name.replacingOccurrences(of: " state", with: " st")) }
            if name.contains(" a m") { result.insert(name.replacingOccurrences(of: " a m", with: " am")) }
        }
        let short = normalized(abbreviation)
        if short.count >= 2 { result.insert(short) }
        return result.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    }

    static func titleMatches(_ title: String, away: String, home: String,
                             awayAbbreviation: String = "", homeAbbreviation: String = "") -> Bool {
        let text = normalized(title)
        let game = Matchup(broadcast: "", away: away, home: home,
                           awayAbbreviation: awayAbbreviation, homeAbbreviation: homeAbbreviation,
                           kickoff: .distantPast, isLive: false)
        return titleMatches(padded: " " + text + " ", game: game)
    }

    // The first occurrence of `phrase` that names the school itself rather than
    // part of a longer school name. Later occurrences still count, so "Washington"
    // is found in "Washington State at Washington".
    /// A leading qualifier keeps the separator in front of it, so "etexas"
    /// is not "e texas".
    private static let trailingQualifierBytes = trailingQualifiers.map { Array($0.utf8) }
    private static let leadingQualifierBytes = leadingQualifiers.map { Array((" " + $0).utf8) }

    private static func schoolRange(_ padded: String, phrase: String) -> Range<String.Index>? {
        schoolRange(padded, needle: " " + phrase + " ")
    }

    /// The needle is padded by the caller where it can be, because an alias is
    /// the same alias for every channel it is tried against.
    ///
    /// The text either side of a hit is read as a slice rather than copied.
    /// Copying it made two new strings of most of the title, every time, to
    /// answer whether the word before or after disqualifies the match.
    private static func schoolRange(_ padded: String, needle: String) -> Range<String.Index>? {
        guard let offset = schoolOffset(padded, needle: needle) else { return nil }
        let lower = padded.utf8.index(padded.startIndex, offsetBy: offset)
        return lower..<padded.utf8.index(lower, offsetBy: needle.utf8.count)
    }

    /// Normalized text, so a school is its bytes. The needle starts with a
    /// space, which is a whole character wherever it is found.
    private static func schoolOffset(_ padded: String, needle: String) -> Int? {
        var padded = padded, needle = needle
        return padded.withUTF8 { text in
            needle.withUTF8 { wanted in
                var start = 0
                while let found = SportsText.offset(of: wanted, in: text, from: start) {
                    let end = found + wanted.count, left = text.count - end
                    let follows = trailingQualifierBytes.contains { word in
                        (left == word.count || (left > word.count && text[end + word.count] == 0x20))
                            && SportsText.matches(word, in: text, at: end)
                    }
                    if !follows, !leadingQualifierBytes.contains(where: { word in
                        found >= word.count && SportsText.matches(word, in: text, at: found - word.count)
                    }) { return found }
                    start = found + 1
                }
                return nil
            }
        }
    }

    // One side of a matchup, for guide text that names a school we can identify
    // alongside one we cannot. Callers supply normalized text.
    static func sideMatches(_ text: String, names: [String]) -> Bool {
        sideMatches(padded: " " + text + " ", names: names, needles: nil)
    }

    /// The aliases are padded once for the game rather than once for every
    /// channel they are tried against; the text is padded once by the caller.
    static func sideMatches(padded: String, names: [String], needles: [String]?) -> Bool {
        for (index, name) in names.enumerated() {
            let needle = needles.flatMap { index < $0.count ? $0[index] : nil } ?? " " + name + " "
            if schoolRange(padded, needle: needle) != nil { return true }
        }
        return false
    }

    private static func titleMatches(padded: String, game: Matchup) -> Bool {
        let awayNames = game.awayAliases
        let homeNames = game.homeAliases
        guard sideMatches(padded: padded, names: awayNames, needles: game.awayAliasNeedles),
              sideMatches(padded: padded, names: homeNames, needles: game.homeAliasNeedles)
        else { return false }
        let text = String(padded.dropFirst().dropLast())
        // Consume the longer occurrence first so Washington State cannot also
        // supply Washington, and no shared mascot can establish a match.
        for first in awayNames {
            for second in homeNames where first != second {
                let ordered = [first, second].sorted { $0.count > $1.count }
                var remaining = " " + text + " "
                var matched = true
                for phrase in ordered {
                    guard let range = schoolRange(remaining, phrase: phrase) else { matched = false; break }
                    remaining.replaceSubrange(range, with: " ")
                }
                if matched { return true }
            }
        }
        return false
    }

}
