import XCTest
@testable import LineupiOS

final class GameStatsRedesignTests: XCTestCase {

    func testParserExtractsLinescoresRecordsLeaderHeadshotsAndPlayerBoxes() throws {
        let json = """
        {
          "header": {
            "competitions": [
              {
                "competitors": [
                  {
                    "homeAway": "away",
                    "score": "58",
                    "linescores": [{"displayValue": "28"}, {"displayValue": "30"}],
                    "record": [{"displayValue": "14-5"}],
                    "team": {"id": "13", "abbreviation": "LAL", "displayName": "Los Angeles Lakers", "color": "552583"}
                  },
                  {
                    "homeAway": "home",
                    "score": "55",
                    "linescores": [{"displayValue": "26"}, {"displayValue": "29"}],
                    "record": [{"displayValue": "15-4"}],
                    "team": {"id": "2", "abbreviation": "BOS", "displayName": "Boston Celtics", "color": "007A33"}
                  }
                ],
                "status": {
                  "period": 2,
                  "displayClock": "0:00",
                  "type": {"state": "in", "shortDetail": "Halftime"}
                }
              }
            ]
          },
          "boxscore": {
            "teams": [
              {"team": {"id": "13"}, "statistics": [{"label": "FG%", "displayValue": "51.2%"}]},
              {"team": {"id": "2"}, "statistics": [{"label": "FG%", "displayValue": "46.8%"}]}
            ],
            "players": [
              {
                "team": {"id": "13"},
                "statistics": [
                  {
                    "labels": ["MIN", "FG", "3PT", "FT", "REB", "AST", "PTS"],
                    "athletes": [
                      {
                        "starter": true,
                        "athlete": {
                          "id": "1966",
                          "shortName": "L. James",
                          "jersey": "23",
                          "position": {"abbreviation": "SF"},
                          "headshot": {"href": "https://example.com/lbj.png"}
                        },
                        "stats": ["18", "7-11", "2-4", "2-2", "5", "6", "18"]
                      }
                    ]
                  }
                ]
              }
            ]
          },
          "leaders": [
            {
              "team": {"id": "13"},
              "leaders": [
                {
                  "displayName": "Points",
                  "leaders": [
                    {
                      "displayValue": "18 PTS, 5 REB, 6 AST",
                      "athlete": {
                        "shortName": "L. James",
                        "jersey": "23",
                        "position": {"abbreviation": "SF"},
                        "headshot": {"href": "https://example.com/lbj.png"}
                      }
                    }
                  ]
                }
              ]
            }
          ],
          "plays": []
        }
        """

        let now = Date()
        let report = try XCTUnwrap(GameStatsParser.parse(Data(json.utf8), sport: "basketball", receivedAt: now))
        XCTAssertEqual(report.snapshot.awayLinescores, ["28", "30"])
        XCTAssertEqual(report.snapshot.homeLinescores, ["26", "29"])
        XCTAssertEqual(report.snapshot.awayRecord, "14-5")
        XCTAssertEqual(report.snapshot.homeRecord, "15-4")

        XCTAssertEqual(report.snapshot.leaders.count, 1)
        XCTAssertEqual(report.snapshot.leaders[0].headshot, "https://example.com/lbj.png")
        XCTAssertEqual(report.snapshot.leaders[0].position, "SF")
        XCTAssertEqual(report.snapshot.leaders[0].jersey, "23")

        XCTAssertEqual(report.snapshot.playerBoxes.count, 1)
        let group = try XCTUnwrap(report.snapshot.playerBoxes.first?.groups.first)
        XCTAssertEqual(group.columns, ["PTS", "REB", "AST", "FG", "MIN"])
        XCTAssertEqual(group.players.first?.name, "L. James")
        XCTAssertEqual(group.players.first?.stats, ["18", "5", "6", "7-11", "18"])

        var timeline = GameStatsTimeline()
        timeline.ingest(report)
        let reveal = try XCTUnwrap(timeline.reveal(at: now))
        XCTAssertEqual(reveal.awayLinescores, ["28", "30"])
        XCTAssertEqual(reveal.playerBoxes.count, 1)
    }

    func testComparisonNumericValueParsing() {
        XCTAssertEqual(GameStatsComparisonRow.numericValue("51.2%") ?? 0, 51.2, accuracy: 0.01)
        XCTAssertEqual(GameStatsComparisonRow.numericValue("342") ?? 0, 342, accuracy: 0.01)
        XCTAssertEqual(GameStatsComparisonRow.numericValue("18-36") ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(GameStatsComparisonRow.numericValue("31:30") ?? 0, 1890, accuracy: 0.01)
    }
}
