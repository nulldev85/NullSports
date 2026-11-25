import Foundation

// MARK: - Silo v2 Audiobook API decoding

private struct SiloAudiobookCatalogDetailWire: Decodable, Sendable {
    let content_id: String
    let title: String
    let overview: String?
    let year: Int?
    let genres: [String]?
    let duration_seconds: Double?
    let runtime: Int?
    let poster_url: String?
    let backdrop_url: String?
    let position_seconds: Double?
    let user_state: UserState?
    let audiobook: Extension?

    struct UserState: Decodable, Sendable {
        let played: Bool?
        let is_favorite: Bool?
        let in_watchlist: Bool?
    }

    struct Person: Decodable, Sendable {
        let name: String
        let person_id: String?
        let photo_url: String?
    }

    struct RelatedItem: Decodable, Sendable {
        let content_id: String
        let title: String
        let year: Int?
        let series_index: Int?
        let poster_url: String?
    }

    struct SeriesGroup: Decodable, Sendable {
        let name: String?
        let entries: [RelatedItem]?
    }

    struct Narration: Decodable, Sendable {
        let content_id: String
        let title: String
        let narrators: [String]?
        let year: Int?
    }

    struct Related: Decodable, Sendable {
        let also_by_author: [RelatedItem]?
        let similar: [RelatedItem]?
    }

    struct Extension: Decodable, Sendable {
        let authors: [Person]?
        let narrators: [Person]?
        let publisher: String?
        let total_duration_seconds: Double?
        let series: SeriesGroup?
        let other_narrations: [Narration]?
        let related: Related?
    }
}

private struct SiloAudiobookWatchDetailWire: Decodable, Sendable {
    let content_id: String
    let title: String
    let overview: String?
    let year: Int?
    let poster_url: String?
    let backdrop_url: String?
    let user_data: WatchUserData?
    let versions: [WatchVersion]?
    let playback_variants: [PlaybackVariant]?

    struct WatchUserData: Decodable, Sendable {
        let position_seconds: Double?
        let played: Bool?
    }

    struct WatchChapterWire: Decodable, Sendable {
        let index: Int?
        let title: String?
        let start_seconds: Double?
        let end_seconds: Double?
        let source: String?
    }

    struct WatchVersion: Decodable, Sendable {
        let file_id: String
        let file_name: String?
        let container: String?
        let codec_audio: String?
        let bitrate: Int64?
        let file_size: Int64?
        let duration_seconds: Double?
        let presentation_part_index: Int?
        let chapters: [WatchChapterWire]?
    }

    struct PlaybackVariantPart: Decodable, Sendable {
        let part_index: Int
        let default_file_id: String?
        let total_duration_seconds: Double?
        let versions: [WatchVersion]?
    }

    struct PlaybackVariant: Decodable, Sendable {
        let variant_id: String
        let part_count: Int?
        let total_duration_seconds: Double?
        let parts: [PlaybackVariantPart]?
    }
}

private struct SiloAudiobookGroupWire: Decodable, Sendable {
    let name: String
    let item_count: Int
    let total_duration_seconds: Double
    let in_progress_count: Int
    let finished_count: Int
    let poster_urls: [String]?
}

private struct SiloAudiobookGroupsPageWire: Decodable, Sendable {
    let items: [SiloAudiobookGroupWire]
}

extension SiloClient {
    /// Fetches complete audiobook metadata, stitched multi-part files, flattened chapters,
    /// and the acting profile's current resume position directly from Silo v2.
    func audiobookDetail(itemID: String) async throws -> SiloAudiobookDetail {
        async let catalogTask: SiloAudiobookCatalogDetailWire = transport.get(
            ["catalog", "items", itemID],
            query: [.init(name: "image_size", value: "large")]
        )
        async let watchTask: SiloAudiobookWatchDetailWire? = try? transport.get(
            ["watch", itemID],
            query: [.init(name: "image_size", value: "large")]
        )

        let catalog = try await catalogTask
        let watch = await watchTask
        guard catalog.content_id == itemID else { throw MediaIntegrationError.invalidResponse }

        let inputFiles = Self.extractAudiobookFiles(from: watch)
        let fallbackDuration = catalog.audiobook?.total_duration_seconds
            ?? catalog.duration_seconds
            ?? catalog.runtime.map { Double($0) * 60 }
            ?? 0
        let timeline = SiloAudiobookTimeline.build(from: inputFiles, fallbackDurationSeconds: fallbackDuration)

        let ext = catalog.audiobook
        let authors = (ext?.authors ?? []).map { person in
            SiloAudiobookPerson(
                id: person.person_id ?? "author:\(person.name)",
                name: person.name,
                photoURL: http.resolvedURL(person.photo_url)
            )
        }
        let narrators = (ext?.narrators ?? []).map { person in
            SiloAudiobookPerson(
                id: person.person_id ?? "narrator:\(person.name)",
                name: person.name,
                photoURL: http.resolvedURL(person.photo_url)
            )
        }
        let series: SiloAudiobookSeries? = ext?.series.flatMap { group in
            let entries = (group.entries ?? []).map { entry in
                SiloAudiobookRelatedBook(
                    contentID: entry.content_id,
                    title: entry.title,
                    year: entry.year,
                    seriesIndex: entry.series_index,
                    posterURL: http.resolvedURL(entry.poster_url)
                )
            }
            let name = group.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty || !entries.isEmpty else { return nil }
            return SiloAudiobookSeries(name: name.isEmpty ? "Series" : name, entries: entries)
        }
        let otherNarrations = (ext?.other_narrations ?? []).map { item in
            SiloAudiobookNarration(
                contentID: item.content_id,
                title: item.title,
                narrators: item.narrators ?? [],
                year: item.year
            )
        }
        let alsoByAuthor = (ext?.related?.also_by_author ?? []).map { entry in
            SiloAudiobookRelatedBook(
                contentID: entry.content_id,
                title: entry.title,
                year: entry.year,
                seriesIndex: entry.series_index,
                posterURL: http.resolvedURL(entry.poster_url)
            )
        }
        let similar = (ext?.related?.similar ?? []).map { entry in
            SiloAudiobookRelatedBook(
                contentID: entry.content_id,
                title: entry.title,
                year: entry.year,
                seriesIndex: entry.series_index,
                posterURL: http.resolvedURL(entry.poster_url)
            )
        }

        let resume = watch?.user_data?.position_seconds ?? catalog.position_seconds ?? 0
        let safeResume = (resume.isFinite && resume >= 0) ? resume : 0
        let played = watch?.user_data?.played ?? catalog.user_state?.played ?? false

        return SiloAudiobookDetail(
            contentID: catalog.content_id,
            title: catalog.title,
            overview: catalog.overview ?? watch?.overview,
            year: catalog.year ?? watch?.year,
            genres: catalog.genres ?? [],
            publisher: ext?.publisher,
            posterURL: http.resolvedURL(catalog.poster_url ?? watch?.poster_url),
            backdropURL: http.resolvedURL(catalog.backdrop_url ?? watch?.backdrop_url),
            authors: authors,
            narrators: narrators,
            series: series,
            otherNarrations: otherNarrations,
            alsoByAuthor: alsoByAuthor,
            similar: similar,
            parts: timeline.parts,
            chapters: timeline.chapters,
            totalDurationSeconds: timeline.totalDurationSeconds,
            resumePositionSeconds: SiloAudiobookTimeline.clampedBookTime(safeResume, duration: timeline.totalDurationSeconds),
            isPlayed: played,
            isFavorite: catalog.user_state?.is_favorite ?? false,
            inWatchlist: catalog.user_state?.in_watchlist ?? false
        )
    }

    private static func extractAudiobookFiles(from watch: SiloAudiobookWatchDetailWire?) -> [SiloAudiobookTimeline.InputFile] {
        guard let watch else { return [] }

        // Prefer Silo's ordered `playback_variants` when provided (handles multi-part editions cleanly).
        if let variant = watch.playback_variants?.first(where: { !($0.parts ?? []).isEmpty }),
           let variantParts = variant.parts, !variantParts.isEmpty {
            let sortedParts = variantParts.sorted { $0.part_index < $1.part_index }
            var files: [SiloAudiobookTimeline.InputFile] = []
            for part in sortedParts {
                let versions = part.versions ?? []
                guard let chosen = versions.first(where: { $0.file_id == part.default_file_id }) ?? versions.first else {
                    continue
                }
                let duration = chosen.duration_seconds ?? part.total_duration_seconds ?? 0
                files.append(makeInputFile(chosen, overrideDuration: duration, overridePartIndex: part.part_index))
            }
            if !files.isEmpty { return files }
        }

        // Fall back to `watch.versions`, preserving Silo's part index order.
        return (watch.versions ?? []).map { version in
            makeInputFile(version, overrideDuration: version.duration_seconds ?? 0, overridePartIndex: version.presentation_part_index)
        }
    }

    private static func makeInputFile(_ version: SiloAudiobookWatchDetailWire.WatchVersion,
                                      overrideDuration: Double,
                                      overridePartIndex: Int?) -> SiloAudiobookTimeline.InputFile {
        let rawChapters = (version.chapters ?? []).enumerated().map { idx, ch in
            SiloAudiobookPart.RawChapter(
                index: ch.index ?? idx,
                title: ch.title ?? "",
                startSeconds: ch.start_seconds ?? 0,
                endSeconds: ch.end_seconds ?? 0,
                source: ch.source ?? "embedded"
            )
        }
        return SiloAudiobookTimeline.InputFile(
            fileID: version.file_id,
            fileName: version.file_name,
            container: version.container ?? "",
            codecAudio: version.codec_audio ?? "",
            bitrate: version.bitrate ?? 0,
            fileSize: version.file_size ?? 0,
            durationSeconds: overrideDuration,
            partIndex: overridePartIndex,
            chapters: rawChapters
        )
    }

    /// Lists Authors, Narrators, or Series inside a Silo audiobook library.
    func audiobookGroups(libraryID: String,
                         groupBy: SiloAudiobookGroupBy,
                         sort: String = "name",
                         query: String? = nil) async throws -> [SiloAudiobookGroup] {
        var params: [URLQueryItem] = [
            .init(name: "library_id", value: libraryID),
            .init(name: "group_by", value: groupBy.rawValue),
            .init(name: "sort", value: sort),
            .init(name: "limit", value: "200"),
            .init(name: "poster_width", value: "400")
        ]
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            params.append(.init(name: "q", value: q))
        }
        let page: SiloAudiobookGroupsPageWire = try await transport.get(["catalog", "audiobook-groups"], query: params)
        return page.items.map { item in
            SiloAudiobookGroup(
                groupBy: groupBy,
                name: item.name,
                itemCount: item.item_count,
                totalDurationSeconds: item.total_duration_seconds,
                inProgressCount: item.in_progress_count,
                finishedCount: item.finished_count,
                posterURLs: (item.poster_urls ?? []).compactMap { http.resolvedURL($0) }
            )
        }
    }

    /// Lists audiobooks belonging to a specific Author, Narrator, or Series in a library.
    func audiobooksInGroup(libraryID: String,
                           groupBy: SiloAudiobookGroupBy,
                           name: String) async throws -> [MediaItem] {
        let sort = groupBy == .series ? "series_index" : "title"
        let answer = try await page([
            .init(name: "library_id", value: libraryID),
            .init(name: "type", value: "audiobook"),
            .init(name: groupBy.rawValue, value: name),
            .init(name: "sort", value: sort)
        ], cursor: nil)
        return answer.items
    }

    /// Syncs the client-owned global audiobook timeline back to Silo via `/api/v2/sync/progress`.
    /// Required for multi-part audiobooks (and works cleanly for single-file audiobooks too).
    func syncAudiobookProgress(contentID: String, positionSeconds: Double, durationSeconds: Double) async throws {
        let safePos = max(0, positionSeconds.isFinite ? positionSeconds : 0)
        let safeDur = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        let posMs = Int64((safePos * 1000).rounded())
        let durMs = Int64((safeDur * 1000).rounded())
        let item: [String: Any] = [
            "media_item_id": contentID,
            "position_ms": posMs,
            "duration_ms": durMs
        ]
        try await transport.mutate(["sync", "progress"], method: "POST", body: ["items": [item]])
    }
}
