import Foundation

/// A snapshot query: callers can filter/sort a large provider catalog away
/// from the UI actor and publish only the request that is still on screen.
enum GuideChannelList {
    struct Query: Hashable, Sendable {
        var categoryID: String? = nil
        var favoritesOnly = false
        var recentsOnly = false
        var text = ""
        var favorites: [Int] = []
        var recents: [Int] = []
        var hiddenCategories: Set<String> = []
        var gamePicker = false
        var recommendedID: Int? = nil
        /// One provider's channels only, where several are combined: their
        /// categories' IDs begin with it.
        var categoryPrefix: String? = nil
        /// One entry for a channel's HD, FHD and 4K copies: the first, in
        /// the list's order. Settings › Playback › Multiple Versions.
        var groupsSimilar = false
    }

    @MainActor
    static func load(_ streams: [XtreamStream], query: Query,
                     priority: TaskPriority = .userInitiated) async throws -> [XtreamStream] {
        try Task.checkCancellation()
        let worker = Task.detached(priority: priority) { try build(streams, query: query) }
        return try await withTaskCancellationHandler(operation: { try await worker.value },
            onCancel: { worker.cancel() })
    }

    static func build(_ streams: [XtreamStream], query: Query) throws -> [XtreamStream] {
        try Task.checkCancellation()
        let favorites = Set(query.favorites), recents = Set(query.recents)
        let personal = query.favoritesOnly || query.recentsOnly
        var filtered: [XtreamStream] = []
        for stream in streams {
            try Task.checkCancellation()
            let type = stream.streamType?.lowercased()
            guard type != "radio", type != "radio_streams",
                  !query.favoritesOnly || favorites.contains(stream.id),
                  !query.recentsOnly || recents.contains(stream.id),
                  query.categoryID == nil || stream.categoryID == query.categoryID,
                  query.categoryPrefix.map({ stream.categoryID?.hasPrefix($0) == true }) ?? true,
                  query.gamePicker || personal || !query.hiddenCategories.contains(stream.categoryID ?? ""),
                  query.text.isEmpty || stream.name.localizedCaseInsensitiveContains(query.text) else { continue }
            filtered.append(stream)
        }
        var result: [XtreamStream]
        if personal {
            let byID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            result = (query.favoritesOnly ? query.favorites : query.recents).compactMap { byID[$0] }
        } else {
            // Throwing comparators allow a superseded search to stop during
            // sorting as well as filtering, rather than consume another pass.
            result = try filtered.sorted {
                try Task.checkCancellation()
                if ($0.num ?? Int.max) != ($1.num ?? Int.max) { return ($0.num ?? Int.max) < ($1.num ?? Int.max) }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        if query.groupsSimilar, !personal, !query.gamePicker {
            // The same channel by name, once its quality and region tags are
            // set aside, and by guide: two channels both called ESPN with
            // different guides are different channels.
            var seen = Set<String>()
            result = try result.filter { stream in
                try Task.checkCancellation()
                let key = versionKey(for: stream.name)
                guard !key.isEmpty else { return true }
                let guide = stream.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                return seen.insert(key + "|" + guide).inserted
            }
        }
        if query.gamePicker, let recommended = query.recommendedID,
           let index = result.firstIndex(where: { $0.id == recommended }), index != 0 {
            result.insert(result.remove(at: index), at: 0)
        }
        try Task.checkCancellation()
        return result
    }

    /// A channel's name with its quality, codec and region tags set aside,
    /// so "US: ESPN FHD" and "ESPN 4K" are both "espn". Empty when nothing is
    /// left of it.
    static func versionKey(for rawName: String) -> String {
        var text = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Leading country/region prefixes like "US:", "USA |", "UK -", "EN |".
        if let range = text.range(of: #"^(?:[A-Z]{2,3}\s*[:|\-]\s*)+"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        let noiseTokens: Set<String> = [
            "4k", "8k", "uhd", "fhd", "fullhd", "hd", "sd", "hevc", "h265", "x265", "h264", "av1",
            "hdr", "hdr10", "dv", "raw", "vip", "backup", "low", "hq", "60fps", "50fps", "30fps",
            "60hz", "50hz", "2160p", "1080p", "720p", "480p", "2160p60", "1080p60", "720p60",
            "us", "usa", "uk", "ca", "en"
        ]
        return text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !noiseTokens.contains($0) }
            .joined(separator: " ")
    }
}
