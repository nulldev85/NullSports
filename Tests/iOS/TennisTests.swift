import XCTest
@testable import LineupiOS

/// Tennis from ESPN's scoreboard to a card: which matches are kept, how the
/// score reads, when one is on, and when a channel is carrying it.
final class TennisTests: XCTestCase {
    // The scoreboard's own shape, trimmed: one tournament, its draws, and the
    // kinds of match a day of it holds.
    private let feed = """
    {"events": [{
      "id": "713-2026", "name": "Rolex Shanghai Masters",
      "groupings": [
        {"grouping": {"slug": "mens-singles"}, "competitions": [
          {"id": "1001", "date": "2026-10-13T08:00Z", "timeValid": true,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Quarterfinal"},
           "venue": {"court": "Stadium Court"}, "format": {"regulation": {"periods": 3}},
           "status": {"type": {"state": "in", "description": "In Progress", "shortDetail": "3rd"}},
           "broadcasts": [{"names": ["Tennis Channel"]}, {"names": ["Tennis Channel"]}],
           "competitors": [
             {"order": 2, "curatedRank": {"current": 4}, "linescores": [{"value": 4, "winner": false}, {"value": 7, "tiebreak": 7, "winner": true}, {"value": 5}],
              "athlete": {"displayName": "Alex de Minaur", "shortName": "A. de Minaur", "flag": {"href": "https://flags/aus.png", "alt": "Australia"}}},
             {"order": 1, "curatedRank": {"current": 1}, "linescores": [{"value": 6, "winner": true}, {"value": 6, "tiebreak": 5, "winner": false}, {"value": 3}],
              "athlete": {"displayName": "Jannik Sinner", "shortName": "J. Sinner", "flag": {"href": "https://flags/ita.png", "alt": "Italy"}}}
           ]},
          {"id": "1002", "date": "2026-10-13T11:00Z", "timeValid": true,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Quarterfinal"},
           "status": {"type": {"state": "pre", "shortDetail": "10/13 - 7:00 AM EDT"}},
           "competitors": [
             {"order": 1, "athlete": {"displayName": "Carlos Alcaraz", "shortName": "C. Alcaraz"}},
             {"order": 2, "athlete": {"displayName": "Taylor Fritz", "shortName": "T. Fritz"}}
           ]},
          {"id": "1003", "date": "2026-10-12T09:00Z", "timeValid": true,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Round of 16"},
           "status": {"type": {"state": "post", "shortDetail": "Final"}},
           "competitors": [
             {"order": 1, "linescores": [{"value": 6, "winner": true}, {"value": 6, "winner": true}], "athlete": {"displayName": "Holger Rune"}},
             {"order": 2, "linescores": [{"value": 2, "winner": false}, {"value": 3, "winner": false}], "athlete": {"displayName": "Ben Shelton"}}
           ]},
          {"id": "1004", "date": "2026-10-15T04:00Z", "timeValid": false,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Semifinal"},
           "status": {"type": {"state": "pre", "shortDetail": "TBD"}},
           "competitors": [
             {"order": 1, "athlete": {"displayName": "TBD"}}, {"order": 2, "athlete": {"displayName": "TBD"}}
           ]},
          {"id": "1005", "date": "2026-10-13T06:00Z", "timeValid": true,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Qualifying Final"},
           "status": {"type": {"state": "pre"}},
           "competitors": [
             {"order": 1, "athlete": {"displayName": "Qualifier One"}}, {"order": 2, "athlete": {"displayName": "Qualifier Two"}}
           ]},
          {"id": "1006", "date": "2026-10-13T12:00Z", "timeValid": false,
           "type": {"slug": "mens-singles"}, "round": {"displayName": "Quarterfinal"},
           "status": {"type": {"state": "pre", "shortDetail": "TBD"}},
           "competitors": [
             {"order": 1, "athlete": {"displayName": "Casper Ruud"}}, {"order": 2, "athlete": {"displayName": "Tommy Paul"}}
           ]},
          {"id": "broken"}
        ]},
        {"grouping": {"slug": "mens-doubles"}, "competitions": [
          {"id": "2001", "date": "2026-10-13T09:00Z", "timeValid": true,
           "type": {"slug": "mens-doubles"}, "round": {"displayName": "Quarterfinal"},
           "status": {"type": {"state": "in"}},
           "competitors": [
             {"order": 1, "roster": {"displayName": "A / B"}}, {"order": 2, "roster": {"displayName": "C / D"}}
           ]}
        ]}
      ]
    }]}
    """

    private var day: Date { ISO8601DateFormatter().date(from: "2026-10-13T00:00:00Z")! }

    private func matches() throws -> [SportsGame] {
        let envelope = try JSONDecoder().decode(TennisEnvelope.self, from: Data(feed.utf8))
        return envelope.events.flatMap {
            SportsScheduleClient.tennisMatches(in: $0, tour: .atp, from: day,
                                               to: day.addingTimeInterval(86_400))
        }
    }

    @MainActor
    func testATPandWTAToursCanBeFollowedIndependentlyAndPersistAlongsideExistingTeams() throws {
        let suite = "TennisTourFollows." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = XtreamProfile(name: "Fixture", serverURL: "https://example.invalid", username: "fixture")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "NullSports.profiles")
        defaults.set(profile.id.uuidString, forKey: "NullSports.activeProfile")
        let library = SportsLibrary(profileDefaults: defaults)
        let atp = try XCTUnwrap(matches().first)
        let women = try JSONDecoder().decode(TennisEnvelope.self, from: Data(feed.replacingOccurrences(of: "mens-", with: "womens-").utf8))
        let wta = try XCTUnwrap(women.events.flatMap {
            SportsScheduleClient.tennisMatches(in: $0, tour: .wta, from: day, to: day.addingTimeInterval(86_400))
        }.first)
        let existing = FollowedTeam(key: TeamChannelKey(league: "nfl", abbreviation: "KC", name: "Chiefs"),
            name: "Chiefs", abbreviation: "KC", logo: "")
        let men = try XCTUnwrap(SportsLeague.atp.seriesFollow), ladies = try XCTUnwrap(SportsLeague.wta.seriesFollow)
        library.toggleFollow(existing)
        library.toggleFollow(men)
        XCTAssertTrue(library.isFollowing(atp))
        XCTAssertFalse(library.isFollowing(wta))
        library.toggleFollow(ladies)
        let restored = SportsLibrary(profileDefaults: defaults)
        XCTAssertTrue(restored.isFollowing(atp))
        XCTAssertTrue(restored.isFollowing(wta))
        XCTAssertTrue(restored.isFollowing(existing.key))
        restored.toggleFollow(men)
        XCTAssertFalse(restored.isFollowing(atp))
        XCTAssertTrue(restored.isFollowing(wta))
        XCTAssertTrue(restored.isFollowing(existing.key))
    }

    func testOnlyMainDrawSinglesWithRealPlayersAndTimesAreKept() throws {
        let ids = Set(try matches().map(\.id))
        XCTAssertEqual(ids, ["tennis-1001", "tennis-1002"],
                       "doubles, qualifying, TBD rounds, unknown times and other days are left out")
    }

    // A major is on both scoreboards with both draws in it: the draw, not
    // the feed, says whose tour a match is.
    func testAMatchGoesUnderItsOwnTour() throws {
        let major = """
        {"events": [{"name": "US Open", "groupings": [
          {"grouping": {"slug": "womens-singles"}, "competitions": [
            {"id": "3001", "date": "2026-10-13T15:00Z", "timeValid": true, "type": {"slug": "womens-singles"},
             "round": {"displayName": "Final"}, "status": {"type": {"state": "pre"}},
             "competitors": [{"order": 1, "athlete": {"displayName": "Iga Swiatek"}},
                             {"order": 2, "athlete": {"displayName": "Coco Gauff"}}]}]},
          {"grouping": {"slug": "mens-singles"}, "competitions": [
            {"id": "3002", "date": "2026-10-13T19:00Z", "timeValid": true, "type": {"slug": "mens-singles"},
             "round": {"displayName": "Final"}, "status": {"type": {"state": "pre"}},
             "competitors": [{"order": 1, "athlete": {"displayName": "Jannik Sinner"}},
                             {"order": 2, "athlete": {"displayName": "Carlos Alcaraz"}}]}]}
        ]}]}
        """
        let envelope = try JSONDecoder().decode(TennisEnvelope.self, from: Data(major.utf8))
        let games = envelope.events.flatMap {
            SportsScheduleClient.tennisMatches(in: $0, tour: .atp, from: day, to: day.addingTimeInterval(86_400))
        }
        XCTAssertEqual(games.first { $0.id == "tennis-3001" }?.league, .wta)
        XCTAssertEqual(games.first { $0.id == "tennis-3002" }?.league, .atp)
    }

    // From ESPN's live Wuhan feed: the second set is over on its games, 7-6
    // with the tiebreak played, but neither side is marked as its winner yet.
    func testASetTheGamesHaveSettledCountsAsOverBeforeESPNMarksIt() throws {
        let live = """
        {"events": [{"name": "Dongfeng Voyah Wuhan Open", "groupings": [
          {"grouping": {"slug": "womens-singles"}, "competitions": [
            {"id": "185335", "date": "2026-10-13T03:00Z", "timeValid": true, "broadcast": "", "broadcasts": [],
             "type": {"slug": "womens-singles"}, "round": {"displayName": "Round 1"},
             "venue": {"fullName": "Wuhan, China PR", "court": "Court 2"}, "format": {"regulation": {"periods": 3}},
             "status": {"type": {"state": "in", "description": "In Progress", "shortDetail": "2nd"}},
             "competitors": [
               {"order": 2, "linescores": [{"value": 6.0, "tiebreak": 1, "winner": false}, {"value": 7.0, "tiebreak": 7}],
                "athlete": {"displayName": "Katie Volynets", "shortName": "K. Volynets"}},
               {"order": 1, "linescores": [{"value": 7.0, "tiebreak": 7, "winner": true}, {"value": 6.0, "tiebreak": 3}],
                "athlete": {"displayName": "Kimberly Birrell", "shortName": "K. Birrell"}}
             ]}]}
        ]}]}
        """
        let envelope = try JSONDecoder().decode(TennisEnvelope.self, from: Data(live.utf8))
        let match = try XCTUnwrap(envelope.events.flatMap {
            SportsScheduleClient.tennisMatches(in: $0, tour: .wta, from: day, to: day.addingTimeInterval(86_400))
        }.first)
        XCTAssertEqual(match.awayScore, "1")
        XCTAssertEqual(match.homeScore, "1")
        XCTAssertEqual(match.status, "Between sets")
        XCTAssertEqual(match.tennis?.line, "7-6(1) 6-7(3)")
        XCTAssertEqual(SportsScheduleClient.settled(6, 4), true)
        XCTAssertEqual(SportsScheduleClient.settled(7, 5), true)
        XCTAssertEqual(SportsScheduleClient.settled(5, 7), false)
        XCTAssertNil(SportsScheduleClient.settled(6, 5))
        XCTAssertNil(SportsScheduleClient.settled(6, 6))
    }

    func testALiveMatchReadsAsAScoreboardDoes() throws {
        let match = try XCTUnwrap(try matches().first { $0.id == "tennis-1001" })
        // The draw's order, not ESPN's home and away.
        XCTAssertEqual(match.awayTeam, "Jannik Sinner")
        XCTAssertEqual(match.homeTeam, "Alex de Minaur")
        XCTAssertEqual(match.awayAbbreviation, "SINNER")
        XCTAssertEqual(match.homeAbbreviation, "DE MINAUR")
        XCTAssertEqual(match.awayLogo, "https://flags/ita.png")
        XCTAssertEqual(match.awayRecord, "Italy")
        XCTAssertEqual(match.awayRank, 1)
        XCTAssertEqual(match.homeRank, 4)
        XCTAssertEqual(match.awayScore, "1")
        XCTAssertEqual(match.homeScore, "1")
        XCTAssertEqual(match.status, "Set 3 \u{00B7} 3-5")
        XCTAssertEqual(match.broadcast, "Tennis Channel")
        XCTAssertEqual(match.placeLine, "Rolex Shanghai Masters \u{00B7} Quarterfinal \u{00B7} Stadium Court")
        XCTAssertEqual(match.matchupLine, "Jannik Sinner vs Alex de Minaur")
        XCTAssertTrue(match.isLive)
        let score = try XCTUnwrap(match.tennis)
        XCTAssertEqual(score.line, "6-4 6-7(5) 3-5")
        XCTAssertTrue(score.isDecidingSet)
    }

    func testAFinishedMatchCarriesItsScoreLine() throws {
        let envelope = try JSONDecoder().decode(TennisEnvelope.self, from: Data(feed.utf8))
        let yesterday = day.addingTimeInterval(-86_400)
        let finished = envelope.events.flatMap {
            SportsScheduleClient.tennisMatches(in: $0, tour: .atp, from: yesterday, to: day)
        }
        let match = try XCTUnwrap(finished.first { $0.id == "tennis-1003" })
        XCTAssertEqual(match.status, "Final \u{00B7} 6-2 6-3")
        XCTAssertEqual(match.awayScore, "2")
        XCTAssertEqual(match.homeScore, "0")
        // The match in play is kept whatever day is asked for.
        XCTAssertTrue(finished.contains { $0.id == "tennis-1001" })
    }

    // A court's later matches are listed at its opening time. Past that time
    // a match not yet begun is still to come, not on.
    func testAMatchWaitingForItsCourtIsUpcomingNotLive() {
        let waiting = SportsGame(
            id: "t", league: .atp, start: Date().addingTimeInterval(-2 * 3600),
            awayTeam: "Carlos Alcaraz", homeTeam: "Taylor Fritz", awayAbbreviation: "ALCARAZ",
            homeAbbreviation: "FRITZ", awayLogo: "", homeLogo: "", awayScore: "", homeScore: "",
            awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil, venue: nil,
            location: nil, status: "", state: "pre", broadcast: "", eventName: nil)
        XCTAssertFalse(waiting.isLive)
        XCTAssertTrue(waiting.isUpcoming)
    }

    func testVerifiedLiveStatsResolutionKeepsTennisTournamentContextUnambiguous() throws {
        let matches = try matches().filter { $0.statsSource != nil }
        let first = try XCTUnwrap(matches.first { $0.id == "tennis-1001" })
        let second = try XCTUnwrap(matches.first { $0.id == "tennis-1002" })
        let tournament = SportsGame(
            id: "tennis-event-713-2026-atp", league: .atp, start: day,
            awayTeam: "", homeTeam: "", awayAbbreviation: "", homeAbbreviation: "",
            awayLogo: "", homeLogo: "", awayScore: "", homeScore: "",
            awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil,
            venue: nil, location: "Shanghai", status: "Matches in progress", state: "in",
            broadcast: "", eventName: "Rolex Shanghai Masters")

        XCTAssertEqual(LiveStatsGameSelection.uniqueVerifiedGame(from: [first]), first)
        XCTAssertNil(LiveStatsGameSelection.uniqueVerifiedGame(from: [first, second]),
                     "A channel carrying multiple court matches must not attach stats to a guessed match")
        XCTAssertEqual(LiveStatsGameSelection.uniqueVerifiedGame(from: [first, tournament]), tournament,
                       "A verified tournament card represents the channel's tennis coverage")
    }

    func testTheDecidingSetDependsOnTheLength() {
        typealias Set = TennisScore.SetGames
        let oneAll = [Set(away: 6, home: 4, awayWon: true), Set(away: 3, home: 6, awayWon: false), Set(away: 1, home: 1)]
        XCTAssertTrue(TennisScore(sets: oneAll, bestOf: 3).isDecidingSet)
        XCTAssertFalse(TennisScore(sets: oneAll, bestOf: 5).isDecidingSet)
        let twoAll = [Set(away: 6, home: 4, awayWon: true), Set(away: 3, home: 6, awayWon: false),
                      Set(away: 6, home: 4, awayWon: true), Set(away: 3, home: 6, awayWon: false), Set(away: 0, home: 0)]
        XCTAssertTrue(TennisScore(sets: twoAll, bestOf: 5).isDecidingSet)
        // Over is over.
        XCTAssertFalse(TennisScore(sets: Array(oneAll.prefix(2)) + [Set(away: 6, home: 2, awayWon: true)], bestOf: 3).isDecidingSet)
    }

    private func live(_ sets: [TennisScore.SetGames], bestOf: Int = 3,
                      venue: String? = "Rolex Shanghai Masters \u{00B7} Round 4") -> SportsGame {
        let score = TennisScore(sets: sets, bestOf: bestOf)
        return SportsGame(
            id: "t", league: .atp, start: Date().addingTimeInterval(-3600),
            awayTeam: "Jannik Sinner", homeTeam: "Carlos Alcaraz", awayAbbreviation: "SINNER",
            homeAbbreviation: "ALCARAZ", awayLogo: "", homeLogo: "",
            awayScore: String(score.awaySets), homeScore: String(score.homeSets),
            awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil, venue: venue,
            location: nil, status: "Set \(sets.count)", state: "in", broadcast: "", eventName: nil,
            tennis: score)
    }

    func testAlertsSpeakTennis() {
        typealias Set = TennisScore.SetGames
        let first = [Set(away: 6, home: 4, awayWon: true), Set(away: 3, home: 6, awayWon: false)]
        let secondSet = live([Set(away: 6, home: 4, awayWon: true), Set(away: 3, home: 2)])
        let decider = live(first + [Set(away: 2, home: 1)])
        let tiebreak = live(first + [Set(away: 6, home: 6)])
        XCTAssertFalse(GameAlertRules.isCloseLate(secondSet))
        XCTAssertEqual(GameAlertRules.alerts(from: secondSet, to: decider), [.closeLate])
        XCTAssertEqual(GameAlert(game: decider, kind: .closeLate).headline, "Deciding set")
        XCTAssertEqual(GameAlertRules.alerts(from: decider, to: tiebreak), [.overtime])
        XCTAssertEqual(GameAlert(game: tiebreak, kind: .overtime).headline, "Final-set tiebreak")
    }

    private func program(_ title: String, _ detail: String = "") -> CurrentProgram {
        CurrentProgram(channelID: "c", title: title, detail: detail,
                       start: Date().addingTimeInterval(-1800), end: Date().addingTimeInterval(1800))
    }

    func testAChannelNamingThePlayersComesFirst() {
        let match = live([TennisScore.SetGames(away: 2, home: 1)])
        let now = Date()
        // A provider's feed named for the match, with nothing in its guide.
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "ESPN+ 07: Sinner vs. Alcaraz (Shanghai)",
                                                 listings: [], game: match, now: now), 400)
        // The listing on now names them.
        XCTAssertEqual(SportsLibrary.tennisScore(
            channel: "US| TENNIS CHANNEL HD",
            listings: [program("ATP Tennis", "Shanghai Masters quarterfinal: Jannik Sinner vs. Carlos Alcaraz")],
            game: match, now: now), 300)
        // A replay of a match between the same two is not this one.
        XCTAssertNil(SportsLibrary.tennisScore(channel: "Tennis Replay: Sinner v Alcaraz",
                                               listings: [], game: match, now: now))
        // One surname is not a match.
        XCTAssertNil(SportsLibrary.tennisScore(channel: "Sinner Cam", listings: [], game: match, now: now))
    }

    private func tournamentCard(_ name: String, league: SportsLeague = .atp, city: String? = nil) -> SportsGame {
        SportsGame(
            id: "tennis-event-\(name)", league: league, start: Date().addingTimeInterval(-3600),
            awayTeam: "", homeTeam: "", awayAbbreviation: "", homeAbbreviation: "",
            awayLogo: "", homeLogo: "", awayScore: "", homeScore: "",
            awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil, venue: "Round 1",
            location: city, status: "2 matches live", state: "in", broadcast: "", eventName: name)
    }

    private var thisSeason: Int { Calendar.current.component(.year, from: Date().addingTimeInterval(-3600)) }

    /// A season that is over. In January last year's may still be finishing.
    private var pastSeason: Int {
        thisSeason - (Calendar.current.component(.month, from: Date().addingTimeInterval(-3600)) == 1 ? 2 : 1)
    }

    // The guide as a provider writes it, from a real Apple TV: a tennis
    // broadcast follows the tournament, so the tournament's card plays it.
    func testATournamentPlaysTheChannelShowingIt() {
        let now = Date()
        let shanghai = tournamentCard("Rolex Shanghai Masters")
        let wuhan = tournamentCard("Dongfeng Voyah Wuhan Open", league: .wta)
        let centerCourt = [program("Center Court Live", "Shanghai-ATP Round of 16; Wuhan-WTA First Round")]
        let sky = [program("Live Tennis", "ATP Shanghai Masters & WTA Wuhan Open")]
        let wuhanOnly = [program("\(thisSeason) Dongfeng Voyah Wuhan Open Tennis", "Early First Round")]
        // Both tours' coverage, sharing the channel.
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "US: Tennis Channel", listings: centerCourt,
                                                 game: shanghai, now: now), 190)
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "Sky Sports Tennis FHD", listings: sky,
                                                 game: wuhan, now: now), 190)
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "Eurosport 1", listings: [program("Tennis", "ATP Shanghai Masters")],
                                                 game: shanghai, now: now), 200)
        // A channel given over to the tournament, saying so in its title,
        // comes ahead of one that names it in passing.
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "Amazon US: Tennis Channel 2", listings: wuhanOnly,
                                                 game: wuhan, now: now), 220)
        XCTAssertNil(SportsLibrary.tennisScore(channel: "Amazon US: Tennis Channel 2", listings: wuhanOnly,
                                               game: shanghai, now: now))
        // The city in a newscast is not the tennis.
        XCTAssertNil(SportsLibrary.tennisScore(channel: "CA | Fresno | NBC KSEE",
                                               listings: [program("News", "Typhoon nears Shanghai")],
                                               game: shanghai, now: now))
        // One match is not on the channel because its tournament is: it
        // takes a channel naming the players.
        let match = live([TennisScore.SetGames(away: 2, home: 1)])
        XCTAssertNil(SportsLibrary.tennisScore(channel: "US: Tennis Channel", listings: centerCourt,
                                               game: match, now: now))
        XCTAssertEqual(SportsLibrary.tennisScore(
            channel: "US: Tennis Channel",
            listings: [program("Center Court Live", "Shanghai: Jannik Sinner vs. Carlos Alcaraz")],
            game: match, now: now), 300)
    }

    // The archive names the same tournaments and the same players. None of
    // it is the tennis being played.
    func testTheArchiveIsNeverTheMatch() {
        let now = Date()
        let shanghai = tournamentCard("Rolex Shanghai Masters")
        let match = live([TennisScore.SetGames(away: 2, home: 1)])
        for listing in [program("Classic Matches", "Shanghai Masters Final: Medvedev vs. Zverev"),
                        program("Tennis Channel Live", "\(pastSeason) Shanghai Masters Final replay"),
                        program("Live Tennis", "\(pastSeason) Rolex Shanghai Masters Final"),
                        program("ATP Tennis Highlights", "Shanghai Masters")] {
            XCTAssertNil(SportsLibrary.tennisScore(channel: "US: Tennis Channel", listings: [listing],
                                                   game: shanghai, now: now), listing.detail)
        }
        XCTAssertNil(SportsLibrary.tennisScore(
            channel: "US: Tennis Channel",
            listings: [program("Classic Matches", "Shanghai: Jannik Sinner vs. Carlos Alcaraz")],
            game: match, now: now))
        // This season's name in the listing is the tennis on now.
        XCTAssertEqual(SportsLibrary.tennisScore(
            channel: "US: Tennis Channel",
            listings: [program("Live Tennis", "\(thisSeason) Rolex Shanghai Masters Round 4")],
            game: shanghai, now: now), 200)
    }

    // Around New Year a tournament can carry the neighbouring season's name.
    func testTheSeasonBesideThisOneIsCurrentOnlyAtNewYear() throws {
        func isArchive(_ year: Int, in month: Int) throws -> Bool {
            let day = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: month, day: 15)))
            let listing = ProfessionalChannelMatcher.PreparedListing(
                title: "", detail: "", text: " live tennis \(year) shanghai masters final ", start: day, end: day)
            return SportsLibrary.isArchive(listing, season: 2026, start: day)
        }
        XCTAssertFalse(try isArchive(2026, in: 10))
        XCTAssertTrue(try isArchive(2025, in: 10))
        XCTAssertFalse(try isArchive(2025, in: 1))
        XCTAssertTrue(try isArchive(2024, in: 1))
        XCTAssertFalse(try isArchive(2027, in: 12))
        XCTAssertTrue(try isArchive(2025, in: 12))
    }

    // A guide calls some tournaments by their city, not ESPN's name for them.
    func testATournamentIsFoundByItsCityToo() {
        let rome = tournamentCard("Internazionali BNL d'Italia", city: "Rome, Italy")
        XCTAssertEqual(rome.tennisCity, "Rome")
        XCTAssertEqual(SportsLibrary.tennisScore(channel: "Sky Sports Tennis HD",
                                                 listings: [program("Live Tennis", "ATP Rome: Round 2")],
                                                 game: rome, now: Date()), 200)
    }

    // From a real iPhone: Tennis Channel's whip-around named five
    // tournaments, and the Lyon card's picture was Almaty's match. A
    // channel on a tournament alone comes first, and a shared one says
    // what it is showing.
    func testAChannelTournamentsShareSaysSo() {
        let now = Date()
        let lyon = tournamentCard("Grand Prix Auvergne-Rh\u{00F4}ne-Alpes", city: "Lyon, France")
        let almaty = tournamentCard("Almaty Open", city: "Almaty, Kazakhstan")
        let ningbo = tournamentCard("Ningbo Open", league: .wta, city: "Ningbo, China")
        let board = SportsLibrary.tournamentBoard([lyon, almaty, ningbo])
        let centerCourt = [program("Center Court Live : Brussels-ATP, Lyon-ATP, Almaty-ATP, Osaka-WTA & Ningbo-WTA Early Rounds")]
        // Still the tournament's channel: shared is less sure, not wrong.
        XCTAssertNotNil(SportsLibrary.tennisScore(channel: "US: Tennis Channel", listings: centerCourt,
                                                  game: lyon, now: now))
        XCTAssertEqual(SportsLibrary.sharedCoverageTitle(channel: "US: Tennis Channel", listings: centerCourt,
                                                         game: lyon, board: board, now: now),
                       "Center Court Live \u{00B7} 5 tournaments")
        // Three tours' tags are shared coverage, whatever is on the board.
        XCTAssertEqual(SportsLibrary.sharedCoverageTitle(channel: "US: Tennis Channel", listings: centerCourt,
                                                         game: lyon, board: [], now: now),
                       "Center Court Live \u{00B7} 5 tournaments")
        // Another tournament on the board, named in the detail.
        XCTAssertEqual(SportsLibrary.sharedCoverageTitle(
            channel: "Sky Sports Tennis HD", listings: [program("Live Tennis", "ATP Almaty Open & WTA Ningbo Open")],
            game: almaty, board: board, now: now), "Live Tennis \u{00B7} 2 tournaments")
        // A title that names them is used as it stands.
        XCTAssertEqual(SportsLibrary.sharedCoverageTitle(
            channel: "Sky Sports Tennis HD", listings: [program("ATP Almaty & WTA Ningbo", "Early rounds")],
            game: almaty, board: board, now: now), "ATP Almaty & WTA Ningbo")
        // A channel on one tournament is labeled as before.
        XCTAssertNil(SportsLibrary.sharedCoverageTitle(
            channel: "beIN Sports 1", listings: [program("ATP Tennis", "Almaty Open: Round 1")],
            game: almaty, board: board, now: now))
        // A major's other tour is the same tournament, not another one.
        let men = tournamentCard("US Open", city: "New York, NY")
        let women = tournamentCard("US Open", league: .wta, city: "New York, NY")
        let major = SportsLibrary.tournamentBoard([men, women])
        XCTAssertEqual(major.count, 1)
        XCTAssertNil(SportsLibrary.sharedCoverageTitle(
            channel: "ESPN", listings: [program("US Open Tennis", "Men's and women's second round")],
            game: men, board: major, now: now))
        // The channel on the tournament alone is offered first, whatever
        // either's picture; language still comes before it.
        let fullHD: [Int: LiveChannelQuality] = [1: .init(height: 1080, frameRate: 60)]
        XCTAssertTrue(SportsLibrary.ranksAhead((2, 220), of: (1, 210), foreign: [], qualities: fullHD, shared: [1]))
        XCTAssertFalse(SportsLibrary.ranksAhead((1, 210), of: (2, 220), foreign: [], qualities: fullHD, shared: [1]))
        XCTAssertTrue(SportsLibrary.ranksAhead((1, 210), of: (2, 220), foreign: [2], shared: [1]))
    }

    // A tournament is one card a tour, live while any match is -- however
    // many days and time zones its matches cross.
    func testATournamentIsOneCard() throws {
        let envelope = try JSONDecoder().decode(TennisEnvelope.self, from: Data(feed.utf8))
        let event = try XCTUnwrap(envelope.events.first)
        let games = try self.matches()
        // Tomorrow's match too: still the same tournament, still one card.
        let tomorrow = SportsGame(
            id: "tennis-9", league: .atp, start: day.addingTimeInterval(30 * 3600),
            awayTeam: "Taylor Fritz", homeTeam: "Ben Shelton", awayAbbreviation: "FRITZ",
            homeAbbreviation: "SHELTON", awayLogo: "", homeLogo: "", awayScore: "", homeScore: "",
            awayColor: nil, homeColor: nil, awayRecord: nil, homeRecord: nil,
            venue: "Rolex Shanghai Masters \u{00B7} Semifinal", location: nil, status: "",
            state: "pre", broadcast: "", eventName: nil)
        let cards = SportsScheduleClient.tennisEventCards(for: event, matches: games + [tomorrow])
        XCTAssertEqual(cards.count, 1)
        let card = try XCTUnwrap(cards.first)
        XCTAssertEqual(card.id, "tennis-event-713-2026-atp")
        XCTAssertEqual(card.league, .atp)
        XCTAssertTrue(card.isEvent)
        XCTAssertEqual(card.eventName, "Rolex Shanghai Masters")
        XCTAssertEqual(card.matchupLine, "Rolex Shanghai Masters")
        XCTAssertEqual(card.venue, "Quarterfinal & Semifinal")
        XCTAssertEqual(card.status, "1 match live")
        XCTAssertTrue(card.isLive)
        XCTAssertEqual(card.start, ISO8601DateFormatter().date(from: "2026-10-13T08:00:00Z"))
        XCTAssertEqual(card.tennisTournament, "Rolex Shanghai Masters")
        // A match's tournament is the first part of its venue.
        XCTAssertEqual(games.first?.tennisTournament, "Rolex Shanghai Masters")
    }

    func testATournamentIsLookedForByItsOwnWord() {
        XCTAssertEqual(SportsLibrary.tournamentWords("Rolex Shanghai Masters \u{00B7} Quarterfinal"), ["shanghai"])
        XCTAssertEqual(SportsLibrary.tournamentWords("US Open \u{00B7} Final"), ["us open"])
        XCTAssertEqual(SportsLibrary.tournamentWords(nil), [])
        XCTAssertEqual(SportsLibrary.tournamentWords(
            "Vanda Pharmaceuticals Mallorca Women's Championships presented by Ecotrans Group \u{00B7} Round 1"),
            ["vanda", "pharmaceuticals", "mallorca"])
    }

    func testTheLeagueIsFoundOnTennisChannels() {
        for tour in [SportsLeague.atp, .wta] {
            XCTAssertTrue(tour.matches("US| TENNIS CHANNEL HD"))
            XCTAssertTrue(tour.matches("beIN 4 | WTA Wuhan Open"))
            XCTAssertTrue(tour.matches("Wimbledon 2026: Centre Court"))
            XCTAssertFalse(tour.matches("US| NFL NETWORK HD"))
        }
    }
}
