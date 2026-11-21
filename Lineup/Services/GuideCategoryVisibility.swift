import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// The TV Guide's hidden categories, on the iPhone and the Apple TV alike.
/// The name is from when only the phone could hide one.
///
/// Saved with the provider's native ID, so combined Guide display IDs and
/// switching between providers cannot hide another service's categories.
struct MobileGuideCategoryVisibility {
    static let storageKey = "lineup.mobile.guide.hiddenCategories.v1"
    private var hidden: [String: Set<String>]

    init(_ raw: String) {
        hidden = raw.data(using: .utf8).flatMap { try? JSONDecoder().decode([String: Set<String>].self, from: $0) } ?? [:]
    }
    /// One provider's hidden categories, by the provider's own IDs for them.
    func hiddenIDs(provider: UUID?) -> Set<String> {
        guard let provider else { return [] }
        return hidden[provider.uuidString] ?? []
    }
    func isHidden(_ category: String, provider: UUID?) -> Bool {
        guard let provider else { return false }
        return hidden[provider.uuidString]?.contains(category) == true
    }
    func hiddenDisplayIDs(in categories: [XtreamCategory], source: (String) -> (profileID: UUID?, categoryID: String)) -> Set<String> {
        Set(categories.compactMap { category in
            let origin = source(category.id)
            return isHidden(origin.categoryID, provider: origin.profileID) ? category.id : nil
        })
    }
    static func filtered(_ streams: [XtreamStream], hidden: Set<String>, personalList: Bool, gamePicker: Bool) -> [XtreamStream] {
        guard !gamePicker, !personalList, !hidden.isEmpty else { return streams }
        return streams.filter { !hidden.contains($0.categoryID ?? "") }
    }
    func setting(_ hide: Bool, category: String, provider: UUID?) -> String? {
        guard let provider, !category.isEmpty else { return nil }
        var copy = hidden
        if hide { copy[provider.uuidString, default: []].insert(category) }
        else { copy[provider.uuidString]?.remove(category) }
        if copy[provider.uuidString]?.isEmpty == true { copy[provider.uuidString] = nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(copy) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func settingAll(_ hide: Bool, categories: [String], provider: UUID?) -> String? {
        guard let provider else { return nil }
        var copy = hidden
        if hide {
            let valid = categories.filter { !$0.isEmpty }
            if !valid.isEmpty { copy[provider.uuidString, default: []].formUnion(valid) }
        } else {
            copy[provider.uuidString]?.subtract(categories)
            if copy[provider.uuidString]?.isEmpty == true { copy[provider.uuidString] = nil }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(copy) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

#if canImport(SwiftUI)
/// Keyword-based visual styling for IPTV guide categories so sports, news,
/// movies, locals, kids, and 4K categories scan at a glance across iPhone
/// and Apple TV instead of looking like identical folders.
enum GuideCategoryStyle {
    struct Appearance {
        let symbol: String
        let tint: Color
    }

    static func symbol(for categoryName: String) -> String {
        appearance(for: categoryName).symbol
    }

    static func appearance(for categoryName: String) -> Appearance {
        let lower = categoryName.lowercased()
        if matchesAny(lower, ["sport", "nfl", "nba", "mlb", "nhl", "ncaa", "soccer", "futbol", "football",
                              "ufc", "mma", "boxing", "ppv", "espn", "f1", "racing", "nascar", "golf",
                              "tennis", "cricket", "rugby", "bally", "fan duel", "fanduel", "rsn"]) {
            return Appearance(symbol: "sportscourt.fill", tint: Color(red: 0.16, green: 0.78, blue: 0.45))
        }
        if matchesAny(lower, ["4k", "uhd", "hevc", "60fps", "vip", "raw", "ultra"]) {
            return Appearance(symbol: "sparkles.tv.fill", tint: Color(red: 0.98, green: 0.75, blue: 0.22))
        }
        if matchesAny(lower, ["movie", "cinema", "film", "hbo", "showtime", "starz", "cinemax", "box office"]) {
            return Appearance(symbol: "film.fill", tint: Color(red: 0.95, green: 0.34, blue: 0.38))
        }
        if matchesAny(lower, ["news", "weather", "business", "cnn", "fox news", "msnbc", "cnbc", "bbc"]) {
            return Appearance(symbol: "newspaper.fill", tint: Color(red: 0.28, green: 0.64, blue: 0.98))
        }
        if matchesAny(lower, ["local", "broadcast", "abc", "cbs", "nbc", "fox", "pbs", "cw ", "regional"]) {
            return Appearance(symbol: "antenna.radiowaves.left.and.right", tint: Color(red: 0.20, green: 0.76, blue: 0.80))
        }
        if matchesAny(lower, ["kid", "family", "cartoon", "disney", "nick", "anime", "junior"]) {
            return Appearance(symbol: "sparkles", tint: Color(red: 1.0, green: 0.66, blue: 0.22))
        }
        if matchesAny(lower, ["24/7", "24-7", "24x7", "always on"]) {
            return Appearance(symbol: "play.circle.fill", tint: Color(red: 0.98, green: 0.50, blue: 0.22))
        }
        if matchesAny(lower, ["music", "concert", "radio", "mtv", "vevo"]) {
            return Appearance(symbol: "music.note", tint: Color(red: 0.94, green: 0.36, blue: 0.68))
        }
        if matchesAny(lower, ["docu", "nature", "science", "history", "discovery", "nat geo", "animal"]) {
            return Appearance(symbol: "globe.americas.fill", tint: Color(red: 0.24, green: 0.74, blue: 0.92))
        }
        if matchesAny(lower, ["entertain", "drama", "comedy", "series", "show", "lifestyle", "reality"]) {
            return Appearance(symbol: "tv.fill", tint: Color(red: 0.54, green: 0.46, blue: 0.96))
        }
        return Appearance(symbol: "rectangle.stack.fill", tint: Color(red: 0.58, green: 0.62, blue: 0.72))
    }

    private static func matchesAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
#endif
