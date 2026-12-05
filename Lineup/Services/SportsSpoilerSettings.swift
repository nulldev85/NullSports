import Foundation

/// Per-device score-hiding preferences for Sports.
///
/// When `hideAll` is enabled, scores are masked across the Sports tab, live
/// player drawer, and player overlays. Even when global No Spoilers is off,
/// viewers can protect individual teams so those teams' games hide their scores.
enum SportsSpoilerSettings {
    static let hideAllKey = "lineup.mobile.sports.noSpoilers.v1"
    static let teamsKey = "lineup.mobile.sports.noSpoilersByTeam.v1"

    static func teamKeys(from raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    static func isHidden(_ key: TeamChannelKey, in raw: String) -> Bool {
        guard key.isUsable else { return false }
        return teamKeys(from: raw).contains(key.storageKey)
    }

    static func toggling(_ key: TeamChannelKey, in raw: String) -> String {
        guard key.isUsable else { return raw }
        var keys = teamKeys(from: raw)
        if !keys.insert(key.storageKey).inserted {
            keys.remove(key.storageKey)
        }
        return keys.sorted().joined(separator: ",")
    }

    static func hidesScore(for game: SportsGame, hideAll: Bool, teamRaw: String) -> Bool {
        if hideAll { return true }
        let keys = teamKeys(from: teamRaw)
        guard !keys.isEmpty else { return false }
        if game.league.isTennis, let tour = game.league.seriesFollow, keys.contains(tour.key.storageKey) {
            return true
        }
        if let racing = game.racingFollow, keys.contains(racing.key.storageKey) {
            return true
        }
        let pref = SportsLibrary.preferenceGame(game)
        return keys.contains(pref.awayKey.storageKey) || keys.contains(pref.homeKey.storageKey)
    }

    static func hidesScore(for game: SportsGame, in defaults: UserDefaults = .standard) -> Bool {
        hidesScore(
            for: game,
            hideAll: defaults.bool(forKey: hideAllKey),
            teamRaw: defaults.string(forKey: teamsKey) ?? ""
        )
    }
}
