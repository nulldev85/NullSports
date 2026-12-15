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
    case cricket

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
        case .cricket: "Cricket"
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
        case .cricket: "figure.cricket"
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
        case .cricket: [.cricket]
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

/// Custom shelf order for the Apple TV Sports tab. Stored as a comma-separated
/// list of shelf identifiers; any newly added shelves automatically append at
/// the end in their default order.
enum SportsShelfOrder {
    static let storageKey = "lineup.tv.sports.shelfOrder.v1"

    enum Item: String, CaseIterable, Identifiable, Hashable, Sendable {
        case liveNow
        case followed
        case nfl
        case nba
        case nhl
        case mlb
        case soccer
        case ncaaf
        case ncaab
        case ufc
        case f1
        case nascar
        case atp
        case wta
        case cricket
        case otherLeagues

        var id: String { rawValue }

        var title: String {
            switch self {
            case .liveNow: "Live Now"
            case .followed: "My Teams"
            case .nfl: "NFL"
            case .nba: "NBA"
            case .nhl: "NHL"
            case .mlb: "MLB"
            case .soccer: "Soccer"
            case .ncaaf: "College Football"
            case .ncaab: "College Basketball"
            case .ufc: "UFC"
            case .f1: "Formula 1"
            case .nascar: "NASCAR"
            case .atp: "ATP Tennis"
            case .wta: "WTA Tennis"
            case .cricket: "Cricket"
            case .otherLeagues: "Other Leagues"
            }
        }

        var symbol: String? {
            switch self {
            case .liveNow: "dot.radiowaves.left.and.right"
            case .followed: "star.fill"
            case .otherLeagues: "sportscourt.fill"
            default: nil
            }
        }

        var league: SportsLeague? {
            switch self {
            case .nfl: .nfl
            case .nba: .nba
            case .nhl: .nhl
            case .mlb: .mlb
            case .soccer: .soccer
            case .ncaaf: .ncaaf
            case .ncaab: .ncaab
            case .ufc: .ufc
            case .f1: .f1
            case .nascar: .nascar
            case .atp: .atp
            case .wta: .wta
            case .cricket: .cricket
            case .liveNow, .followed, .otherLeagues: nil
            }
        }

        static func forLeague(_ league: SportsLeague) -> Item {
            switch league {
            case .nfl: .nfl
            case .nba: .nba
            case .nhl: .nhl
            case .mlb: .mlb
            case .soccer: .soccer
            case .ncaaf: .ncaaf
            case .ncaab: .ncaab
            case .ufc: .ufc
            case .f1: .f1
            case .nascar: .nascar
            case .atp: .atp
            case .wta: .wta
            case .cricket: .cricket
            }
        }
    }

    static var defaultOrder: [Item] { Item.allCases }

    static func ordered(_ raw: String) -> [Item] {
        let parsed = raw.split(separator: ",").compactMap { Item(rawValue: String($0)) }
        var seen: Set<Item> = []
        var result: [Item] = []
        for item in parsed where seen.insert(item).inserted {
            result.append(item)
        }
        for item in defaultOrder where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    static func moving(_ item: Item, by delta: Int, in raw: String) -> String {
        var list = ordered(raw)
        guard let index = list.firstIndex(of: item) else { return raw }
        let target = max(0, min(list.count - 1, index + delta))
        guard target != index else { return raw }
        list.remove(at: index)
        list.insert(item, at: target)
        return list.map(\.rawValue).joined(separator: ",")
    }

    static func isCustomized(_ raw: String) -> Bool {
        !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ordered(raw) != defaultOrder
    }
}
