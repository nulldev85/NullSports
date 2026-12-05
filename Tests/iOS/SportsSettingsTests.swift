import XCTest
@testable import LineupiOS

final class SportsSettingsTests: XCTestCase {
    func testNoSpoilersGlobalAndPerTeam() {
        let sfKey = TeamChannelKey(league: "nfl", abbreviation: "SF", name: "San Francisco 49ers")
        let kcKey = TeamChannelKey(league: "nfl", abbreviation: "KC", name: "Kansas City Chiefs")
        let game = SportsGame(
            id: "nfl-1",
            league: .nfl,
            start: Date(),
            awayTeam: "San Francisco 49ers",
            homeTeam: "Seattle Seahawks",
            awayAbbreviation: "SF",
            homeAbbreviation: "SEA",
            awayLogo: "",
            homeLogo: "",
            awayScore: "24",
            homeScore: "17",
            awayColor: nil,
            homeColor: nil,
            awayRecord: nil,
            homeRecord: nil,
            venue: nil,
            location: nil,
            status: "Q3 08:12",
            state: "in",
            broadcast: "FOX",
            eventName: nil
        )

        XCTAssertFalse(SportsSpoilerSettings.hidesScore(for: game, hideAll: false, teamRaw: ""))
        XCTAssertTrue(SportsSpoilerSettings.hidesScore(for: game, hideAll: true, teamRaw: ""))

        let onlyKC = SportsSpoilerSettings.toggling(kcKey, in: "")
        XCTAssertFalse(SportsSpoilerSettings.hidesScore(for: game, hideAll: false, teamRaw: onlyKC))

        let withSF = SportsSpoilerSettings.toggling(sfKey, in: onlyKC)
        XCTAssertTrue(SportsSpoilerSettings.isHidden(sfKey, in: withSF))
        XCTAssertTrue(SportsSpoilerSettings.hidesScore(for: game, hideAll: false, teamRaw: withSF))

        let removedSF = SportsSpoilerSettings.toggling(sfKey, in: withSF)
        XCTAssertFalse(SportsSpoilerSettings.isHidden(sfKey, in: removedSF))
        XCTAssertFalse(SportsSpoilerSettings.hidesScore(for: game, hideAll: false, teamRaw: removedSF))
    }

    func testSportsCategoryVisibilityPreservesAtLeastOneLeague() {
        var raw = ""
        for category in SportsCategory.allCases.dropLast() {
            raw = SportsVisibility.setting(category.leagues, hidden: true, in: raw)
        }
        let last = SportsCategory.allCases.last!
        let beforeLast = raw
        raw = SportsVisibility.setting(last.leagues, hidden: true, in: raw)
        XCTAssertEqual(raw, beforeLast, "Hiding the final remaining sport category must be refused")
    }

    func testSoccerCompetitionVisibilityToggle() {
        let hidden = SportsCompetitionVisibility.setting("eng.1", hidden: true, in: "")
        XCTAssertTrue(SportsCompetitionVisibility.hidden(hidden).contains("eng.1"))
        let shown = SportsCompetitionVisibility.setting("eng.1", hidden: false, in: hidden)
        XCTAssertFalse(SportsCompetitionVisibility.hidden(shown).contains("eng.1"))
    }
}
