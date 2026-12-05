import Foundation

/// The sports the viewer has turned off, kept on this device by league. A
/// hidden league leaves the list of games, the list of leagues and the live
/// scores; nothing else about it changes, and teams followed in it stay
/// followed. The iPhone and Apple TV keep it under the same key.
enum SportsVisibility {
    static let storageKey = "lineup.mobile.sports.hiddenLeagues.v1"

    static func hidden(_ raw: String) -> Set<SportsLeague> {
        Set(raw.split(separator: ",").compactMap { SportsLeague(rawValue: String($0)) })
    }

    /// The stored list with one league turned on or off. One league always
    /// stays on: a Sports screen with nothing in it is no use to anybody.
    static func setting(_ league: SportsLeague, hidden isHidden: Bool, in raw: String) -> String {
        var leagues = hidden(raw)
        if isHidden { leagues.insert(league) } else { leagues.remove(league) }
        guard leagues.count < SportsLeague.allCases.count else { return raw }
        return SportsLeague.allCases.filter(leagues.contains).map(\.rawValue).joined(separator: ",")
    }

    /// Turn an entire sport category on or off while preserving at least one
    /// visible league across the app.
    static func setting(_ leaguesToChange: [SportsLeague], hidden isHidden: Bool, in raw: String) -> String {
        var leagues = hidden(raw)
        for league in leaguesToChange {
            if isHidden { leagues.insert(league) } else { leagues.remove(league) }
        }
        guard leagues.count < SportsLeague.allCases.count else { return raw }
        return SportsLeague.allCases.filter(leagues.contains).map(\.rawValue).joined(separator: ",")
    }
}

/// Top-level sport categories for the Sports and Leagues settings screens.
enum SportsCategory: String, CaseIterable, Identifiable, Sendable {
    case soccer
    case basketball
    case motorsport
    case football
    case hockey
    case baseball
    case mma
    case tennis

    var id: String { rawValue }

    var title: String {
        switch self {
        case .soccer: "Soccer"
        case .basketball: "Basketball"
        case .motorsport: "Motorsport"
        case .football: "American football"
        case .hockey: "Ice hockey"
        case .baseball: "Baseball"
        case .mma: "MMA"
        case .tennis: "Tennis"
        }
    }

    var symbol: String {
        switch self {
        case .soccer: "soccerball"
        case .basketball: "basketball.fill"
        case .motorsport: "flag.checkered"
        case .football: "football.fill"
        case .hockey: "hockey.puck.fill"
        case .baseball: "baseball.fill"
        case .mma: "figure.boxing"
        case .tennis: "tennis.racket"
        }
    }

    var leagues: [SportsLeague] {
        switch self {
        case .soccer: [.soccer]
        case .basketball: [.nba, .ncaab]
        case .motorsport: [.f1, .nascar]
        case .football: [.nfl, .ncaaf]
        case .hockey: [.nhl]
        case .baseball: [.mlb]
        case .mma: [.ufc]
        case .tennis: [.atp, .wta]
        }
    }
}

/// Soccer competition IDs turned off inside the Leagues picker. Stored as a
/// comma-separated list of competition IDs (e.g. `eng.1,uefa.champions`).
enum SportsCompetitionVisibility {
    static let storageKey = "lineup.mobile.sports.hiddenSoccerCompetitions.v1"

    static func hidden(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    static func setting(_ competitionID: String, hidden isHidden: Bool, in raw: String) -> String {
        var ids = hidden(raw)
        if isHidden { ids.insert(competitionID) } else { ids.remove(competitionID) }
        return ids.sorted().joined(separator: ",")
    }
}
