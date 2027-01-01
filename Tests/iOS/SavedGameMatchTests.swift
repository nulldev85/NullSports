import XCTest
@testable import LineupiOS

/// Matching reads its text in bytes, and saved games outlive a refresh. The
/// fast readings must say what the plain ones say, and a kept channel must
/// still be one that shows the game.
@MainActor
final class SavedGameMatchTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func game(venue: String? = nil, broadcast: String = "ABC", start: TimeInterval = -600) -> SportsGame {
        SportsGame(id: "saved", league: .nba, start: now.addingTimeInterval(start),
            awayTeam: "Orlando Magic", homeTeam: "Miami Heat", awayAbbreviation: "ORL", homeAbbreviation: "MIA",
            awayLogo: "", homeLogo: "", awayScore: "1", homeScore: "2", awayColor: nil, homeColor: nil,
            awayRecord: nil, homeRecord: nil, venue: venue, location: venue, status: "Live", state: "in",
            broadcast: broadcast, eventName: nil)
    }

    private func program(_ title: String, start: TimeInterval = -1200, end: TimeInterval = 7200) -> CurrentProgram {
        .init(channelID: "abc", title: title, detail: "", start: now.addingTimeInterval(start), end: now.addingTimeInterval(end))
    }

    private let stream = XtreamStream(num: nil, name: "US: ABC Miami FHD", streamType: "live", streamID: 7,
        streamIcon: nil, epgChannelID: "abc", categoryID: "sports")
    private let categories = [XtreamCategory(categoryID: "sports", categoryName: "Sports")]

    private func saved(for game: SportsGame, _ program: CurrentProgram, identity: [String]? = nil) -> PreparedLiveMatch {
        let channels = SportsLibrary.matchingEventChannels(for: game, candidates: [stream],
            programs: ["abc": [program]], categories: categories, now: now)
        XCTAssertEqual(channels.map(\.id), [7])
        return .init(preparedAt: now.addingTimeInterval(-3600), eventStart: game.start,
            identity: identity ?? PreparedLiveMatch.identity(for: game), primary: stream, alternatives: channels,
            programs: ["abc": [program]], categoryNames: ["sports": "Sports"])
    }

    func testByteReadingNormalizesAsFoundationDoes() async {
        let samples = ["", "US: ESPN+ FHD", "Atlético Madrid vs. Bayern München", "ＦＯＸ １", "ᴴᴰ ★ NBA", "Straße – ŁKS",
                       "San José’s e\u{301}preuve", "UFC 299: O'Malley", "الجزيرة 1", "⚽️ Serie A", "İstanbul", "a+b ++ c"]
        for text in samples {
            for plus in [false, true] {
                XCTAssertEqual(SportsText.normalize(text, plusIsWord: plus),
                               SportsText.reference(text, plusIsWord: plus), text)
            }
        }
    }

    func testOneReadingNamesTheSameLeaguesAsAskingEachLeague() async {
        let samples = ["NBA: Magic at Heat", "Trail Blazers vs Warriors", "Bearsville news", "UFC 299 pay-per-view",
                       "Formula One: Monaco", "Roland-Garros", "Men's college basketball", "ACC Network", "SEC Network FHD",
                       "Toronto Blue Jays", "Atlético Madrid", "ATLÉTICO MADRID", "MONTRÉAL CANADIENS", "İSTANBUL NBA",
                       "ŁKS – Serie A", "The Hundred", "Cooking with Friends", "NHL Golden Knights"]
        for text in samples {
            for scannable in [true, false] {
                let plain = SportsMatchText(alreadyLowercased: text.lowercased(), scannable: scannable)
                XCTAssertEqual(SportsLeague.named(in: [text], scannable: scannable),
                               Set(SportsLeague.allCases.filter { $0.matches(plain) }), text)
            }
        }
        XCTAssertFalse(SportsLeague.named(in: ["Trail", "Blazers"]).isEmpty, "A name and its listing read as one text")
    }

    func testAVenueFilledInLaterKeepsTheSavedChannelButANewStartOrBroadcasterDoesNot() async {
        let identity = PreparedLiveMatch.identity(for: game())
        XCTAssertEqual(PreparedLiveMatch.identity(for: game(venue: "Kaseya Center")), identity)
        XCTAssertNotEqual(PreparedLiveMatch.identity(for: game(broadcast: "ESPN")), identity)
        XCTAssertNotEqual(PreparedLiveMatch.identity(for: game(start: 3600)), identity)
    }

    func testAGameSavedByTheLastVersionIsStillUsableAfterUpdating() async throws {
        let event = game(venue: "Kaseya Center")
        let old = saved(for: event, program("NBA Basketball: Orlando Magic at Miami Heat"),
                        identity: PreparedLiveMatch.previousPreparedIdentity(for: event))
        let restored = try XCTUnwrap(old.restored(for: event, now: now))
        XCTAssertEqual(restored.preparedAt, old.preparedAt, "Updating the app does not make a match newer")
        XCTAssertEqual(restored.playbackCandidates(for: event, now: now).map(\.id), [7])
    }

    private func refreshed(_ match: PreparedLiveMatch, game: SportsGame, guide: [CurrentProgram]) -> PreparedMatchReconciliation {
        let now = now, categories = categories, programs = ["abc": guide]
        return .init(matches: ["saved": match], streams: [stream], categories: categories,
                     programs: programs, checkGuide: true) { _, saved, candidates in
            SportsLibrary.recheck(saved, game: game, candidates: candidates, programs: programs,
                                  categories: categories, board: [], preparedAt: now, now: now)
        }
    }

    func testARewordedListingKeepsItsChannelWithTheNewEvidence() async throws {
        let event = game()
        let match = saved(for: event, program("NBA Basketball: Orlando Magic at Miami Heat"))
        let listing = program("NBA: Orlando Magic @ Miami Heat (Live)", start: -900, end: 9000)
        let result = refreshed(match, game: event, guide: [listing])
        let kept = try XCTUnwrap(result.matches["saved"])
        XCTAssertEqual(result.changedIDs, ["saved"], "It is still looked at again")
        XCTAssertEqual(kept.primary?.id, 7)
        XCTAssertEqual(kept.programs["abc"], [listing])
        XCTAssertTrue(kept.covers(event, now: now))
    }

    func testAChannelNowShowingAnotherGameIsStillRetired() async {
        let event = game()
        let match = saved(for: event, program("NBA Basketball: Orlando Magic at Miami Heat"))
        let result = refreshed(match, game: event, guide: [program("NBA Basketball: Boston Celtics at Chicago Bulls")])
        XCTAssertNil(result.matches["saved"])
        XCTAssertEqual(result.changedIDs, ["saved"])
    }
}
