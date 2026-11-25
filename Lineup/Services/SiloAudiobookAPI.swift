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

private struct SiloProgressEntryWire: Decodable, Sendable {
    let media_item_id: String
    let position_seconds: Double
    let duration_seconds: Double
    let completed: Bool
    let updated_at: String?
}

private struct SiloPeopleSearchItemWire: Decodable, Sendable {
    let id: String
    let name: String
    let photo_url: String?
}

struct SiloSearchPerson: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let photoURL: URL?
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
    /// Sends `force_overwrite: true` (matching Silo's own web player) so every
    /// started audiobook is persisted immediately regardless of min-resume percentage.
    func syncAudiobookProgress(contentID: String, positionSeconds: Double, durationSeconds: Double) async throws {
        let safePos = max(0, positionSeconds.isFinite ? positionSeconds : 0)
        let safeDur = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        let posMs = Int64((safePos * 1000).rounded())
        let durMs = Int64((safeDur * 1000).rounded())
        let item: [String: Any] = [
            "media_item_id": contentID,
            "position_ms": posMs,
            "duration_ms": durMs,
            "force_overwrite": true
        ]
        try await transport.mutate(["sync", "progress"], method: "POST", body: ["items": [item]])
    }

    /// Fetches all in-progress audiobooks in a Silo audiobook library via
    /// `GET /api/v2/progress?status=in_progress&library_id=...`, hydrating full
    /// item cards so Continue Listening tracks every active audiobook, not only
    /// Silo's single featured "Now Listening" hero entry.
    func inProgressAudiobooks(libraryID: String, existing: [String: MediaItem] = [:]) async -> [MediaItem] {
        guard let page: SiloPage<SiloProgressEntryWire> = try? await transport.get(
            ["progress"],
            query: [
                .init(name: "status", value: "in_progress"),
                .init(name: "library_id", value: libraryID),
                .init(name: "limit", value: "20")
            ]
        ) else {
            return []
        }

        let entries = page.items.filter { !$0.completed && $0.position_seconds > 0 }
        guard !entries.isEmpty else { return [] }

        // Resolve any in-progress items not already returned by the sections endpoint.
        let missing = entries.filter { existing[$0.media_item_id] == nil }
        var fetched: [String: MediaItem] = [:]
        if !missing.isEmpty {
            fetched = await withTaskGroup(of: (String, MediaItem?).self) { group in
                for entry in missing.prefix(15) {
                    let id = entry.media_item_id
                    group.addTask {
                        let title: SiloTitle? = try? await self.transport.get(
                            ["catalog", "items", id],
                            query: [.init(name: "poster_width", value: "500")]
                        )
                        return (id, title?.media(http: self.http))
                    }
                }
                var map: [String: MediaItem] = [:]
                for await (id, item) in group {
                    if let item { map[id] = item }
                }
                return map
            }
        }

        var result: [MediaItem] = []
        var seen: Set<String> = []
        for entry in entries where seen.insert(entry.media_item_id).inserted {
            guard let base = existing[entry.media_item_id] ?? fetched[entry.media_item_id] else { continue }
            let duration = entry.duration_seconds > 0
                ? entry.duration_seconds
                : (base.runTimeTicks.map { Double($0) / 10_000_000 } ?? 0)
            let pct = SiloTitle.fraction(entry.position_seconds, duration: duration)
            let updated = MediaItem(
                id: base.id,
                name: base.name,
                type: base.isAudiobook ? "Audiobook" : base.type,
                overview: base.overview,
                productionYear: base.productionYear,
                primaryImageAspectRatio: base.isAudiobook ? 1.0 : base.primaryImageAspectRatio,
                childCount: base.childCount,
                genres: base.genres,
                officialRating: base.officialRating,
                communityRating: base.communityRating,
                criticRating: base.criticRating,
                runTimeTicks: base.runTimeTicks ?? SiloTitle.ticks(duration),
                premiereDate: base.premiereDate,
                indexNumber: base.indexNumber,
                parentIndexNumber: base.parentIndexNumber,
                seriesName: base.seriesName,
                seriesID: base.seriesID,
                userData: MediaUserData(
                    played: false,
                    isFavorite: base.userData?.isFavorite,
                    playedPercentage: pct ?? base.userData?.playedPercentage
                ),
                posterURL: base.posterURL,
                backdropURL: base.backdropURL,
                logoArtworkURL: base.logoArtworkURL,
                serverID: base.serverID
            )
            result.append(updated)
        }
        return result
    }

    /// Searches people (actors, directors, authors, narrators) on this Silo server.
    func searchPeople(query: String, limit: Int = 20) async -> [SiloSearchPerson] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        guard let page: SiloPage<SiloPeopleSearchItemWire> = try? await transport.get(
            ["catalog", "people"],
            query: [
                .init(name: "q", value: term),
                .init(name: "limit", value: String(min(50, max(1, limit)))),
                .init(name: "photo_width", value: "300")
            ]
        ) else {
            return []
        }
        return page.items.map {
            SiloSearchPerson(id: $0.id, name: $0.name, photoURL: http.resolvedURL($0.photo_url))
        }
    }
}
