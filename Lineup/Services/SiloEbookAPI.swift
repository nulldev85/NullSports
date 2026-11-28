import Foundation

// MARK: - Silo v2 eBook API Wire Structs

private struct SiloEbookCatalogDetailWire: Decodable, Sendable {
    let content_id: String
    let title: String
    let overview: String?
    let year: Int?
    let genres: [String]?
    let poster_url: String?
    let backdrop_url: String?
    let user_state: UserState?
    let versions: [FileVersion]?
    let work_formats: [WorkFormat]?
    let ebook: Extension?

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

    struct Related: Decodable, Sendable {
        let also_by_author: [RelatedItem]?
        let similar: [RelatedItem]?
    }

    struct Extension: Decodable, Sendable {
        let authors: [Person]?
        let publisher: String?
        let series: SeriesGroup?
        let related: Related?
    }

    struct FileVersion: Decodable, Sendable {
        let file_id: String
        let file_name: String?
        let container: String?
        let file_size: Int64?
    }

    struct WorkFormat: Decodable, Sendable {
        let type: String
        let content_id: String
        let library_id: String?
    }
}

private struct SiloEbookWatchDetailWire: Decodable, Sendable {
    let content_id: String
    let versions: [Version]?

    struct Version: Decodable, Sendable {
        let file_id: String
        let file_name: String?
        let container: String?
        let file_size: Int64?
    }
}

private struct SiloEbookProgressWire: Decodable, Sendable {
    let content_id: String
    let file_id: String
    let location: String
    let progress: Double
    let updated_at: String
}

private struct SiloEbookProgressOutputWire: Decodable, Sendable {
    let progress: SiloEbookProgressWire?
}

private struct SiloEbookAnnotationWire: Decodable, Sendable {
    let id: String
    let content_id: String
    let kind: String?
    let cfi_range: String?
    let location: String?
    let selected_text: String?
    let note: String?
    let style: String?
    let color: String?
    let metadata: [String: String]?
    let created_at: String?
    let updated_at: String?
    let etag: String?
}

private struct SiloEbookAnnotationPageWire: Decodable, Sendable {
    let items: [SiloEbookAnnotationWire]
    let page: SiloPage<SiloEbookAnnotationWire>.Page?
}

// MARK: - SiloClient eBook Extensions

extension SiloClient {
    private static let ebookFractionalISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let ebookWholeISO = ISO8601DateFormatter()

    static func parseEbookDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return ebookFractionalISO.date(from: raw) ?? ebookWholeISO.date(from: raw)
    }

    static func formatEbookDate(_ date: Date) -> String {
        ebookFractionalISO.string(from: date)
    }

    /// Fetches complete eBook metadata, available files, companion formats, and
    /// the acting profile's saved reading position from Silo v2.
    func ebookDetail(itemID: String) async throws -> SiloEbookDetail {
        async let catalogTask: SiloEbookCatalogDetailWire = transport.get(
            ["catalog", "items", itemID],
            query: [.init(name: "image_size", value: "large")]
        )
        async let watchTask: SiloEbookWatchDetailWire? = try? transport.get(
            ["watch", itemID],
            query: [.init(name: "image_size", value: "large")]
        )
        async let progressTask: SiloEbookProgressOutputWire? = try? transport.get(
            ["ebooks", itemID, "progress"]
        )

        let catalog = try await catalogTask
        let watch = await watchTask
        let progressOut = await progressTask
        guard catalog.content_id == itemID else { throw MediaIntegrationError.invalidResponse }

        // Merge files from catalog.versions and watch.versions without duplicates.
        var files: [SiloEbookFile] = []
        var seenFileIDs: Set<String> = []
        for version in (catalog.versions ?? []) {
            if seenFileIDs.insert(version.file_id).inserted {
                files.append(SiloEbookFile(
                    fileID: version.file_id,
                    fileName: version.file_name,
                    container: version.container ?? "",
                    fileSize: version.file_size ?? 0
                ))
            }
        }
        for version in (watch?.versions ?? []) {
            if seenFileIDs.insert(version.file_id).inserted {
                files.append(SiloEbookFile(
                    fileID: version.file_id,
                    fileName: version.file_name,
                    container: version.container ?? "",
                    fileSize: version.file_size ?? 0
                ))
            }
        }

        let ext = catalog.ebook
        let authors = (ext?.authors ?? []).map { person in
            SiloAudiobookPerson(
                id: person.person_id ?? "author:\(person.name)",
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

        let workFormats = (catalog.work_formats ?? []).map {
            SiloEbookWorkFormat(type: $0.type, contentID: $0.content_id, libraryID: $0.library_id)
        }

        let progress: SiloEbookProgress? = progressOut?.progress.map { p in
            SiloEbookProgress(
                contentID: p.content_id,
                fileID: p.file_id,
                location: p.location,
                progress: p.progress,
                updatedAt: Self.parseEbookDate(p.updated_at) ?? Date()
            )
        }

        return SiloEbookDetail(
            contentID: catalog.content_id,
            title: catalog.title,
            overview: catalog.overview,
            year: catalog.year,
            genres: catalog.genres ?? [],
            publisher: ext?.publisher,
            posterURL: http.resolvedURL(catalog.poster_url),
            backdropURL: http.resolvedURL(catalog.backdrop_url),
            authors: authors,
            series: series,
            alsoByAuthor: alsoByAuthor,
            similar: similar,
            files: files,
            workFormats: workFormats,
            progress: progress,
            isPlayed: catalog.user_state?.played ?? false,
            isFavorite: catalog.user_state?.is_favorite ?? false,
            inWatchlist: catalog.user_state?.in_watchlist ?? false
        )
    }

    /// Downloads (or returns cached) eBook bytes from `/api/v2/ebooks/{content_id}/files/{file_id}/read`.
    /// Respects server-side Kindle→EPUB conversion via response `Content-Type` and magic-byte sniffing.
    func fetchOrCacheEbookFile(contentID: String, file: SiloEbookFile, forceRefresh: Bool = false) async throws -> (url: URL, format: String) {
        if forceRefresh {
            SiloEbookCache.invalidate(contentID: contentID, fileID: file.fileID)
        } else if let cached = SiloEbookCache.existingCachedFile(contentID: contentID, fileID: file.fileID) {
            return (cached.url, cached.ext)
        }

        let encodedContent = contentID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? contentID
        let encodedFile = file.fileID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.fileID
        let path = "/api/v2/ebooks/\(encodedContent)/files/\(encodedFile)/read"
        guard let url = http.resolvedURL(path) else { throw MediaIntegrationError.invalidResponse }

        let headers = try await transport.authorizedHeaders()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 120
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (data, response) = try await http.session.countedData(for: request)
        try Task.checkCancellation()
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MediaIntegrationError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw MediaIntegrationError.http(httpResponse.statusCode, retryAfter: nil)
        }
        guard !data.isEmpty else { throw MediaIntegrationError.invalidResponse }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let detectedFormat = Self.sniffEbookFormat(data: data, contentType: contentType, fallback: file.normalizedFormat)

        let targetURL = SiloEbookCache.cachedFileURL(contentID: contentID, fileID: file.fileID, ext: detectedFormat)
        try FileManager.default.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: targetURL, options: .atomic)
        return (targetURL, detectedFormat)
    }

    private static func sniffEbookFormat(data: Data, contentType: String, fallback: String) -> String {
        // Check magic bytes first so mislabeled Content-Type headers never fool the reader.
        let head = data.prefix(1024)
        if head.range(of: Data("%PDF-".utf8)) != nil { return "pdf" }
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]
            // PK ZIP header (PK\x03\x04 or PK\x05\x06)
            if b0 == 0x50 && b1 == 0x4B && ((b2 == 0x03 && b3 == 0x04) || (b2 == 0x05 && b3 == 0x06)) {
                if contentType.contains("comicbook") || fallback == "cbz" { return "cbz" }
                if contentType.contains("fb2") || fallback == "fb2" { return "fb2zip" }
                return "epub"
            }
            // RAR archive (Rar!)
            if b0 == 0x52 && b1 == 0x61 && b2 == 0x72 && b3 == 0x21 { return "cbr" }
        }
        // MOBI / PalmDOC signature ("BOOKMOBI" or "TEXtREAd" at byte offset 60)
        if data.count >= 68 {
            let sig = data.subdata(in: 60..<68)
            if sig == Data("BOOKMOBI".utf8) || sig == Data("TEXtREAd".utf8) { return "mobi" }
        }
        // Plain XML FictionBook (.fb2)
        if let prefixStr = String(data: head, encoding: .utf8)?.lowercased(),
           prefixStr.contains("<fictionbook") {
            return "fb2"
        }
        // Fall back to HTTP Content-Type
        if contentType.contains("application/pdf") { return "pdf" }
        if contentType.contains("epub") { return "epub" }
        if contentType.contains("comicbook+zip") { return "cbz" }
        if contentType.contains("comicbook-rar") { return "cbr" }
        if contentType.contains("fictionbook") { return "fb2" }
        if contentType.contains("mobipocket") || contentType.contains("amazon.ebook") || contentType.contains("mobi8") {
            return "mobi"
        }
        return fallback
    }

    /// Saves the profile's reading progress to `PUT /api/v2/ebooks/{content_id}/progress`.
    @discardableResult
    func saveEbookProgress(contentID: String,
                           fileID: String,
                           location: String,
                           progress: Double,
                           updatedAt: Date = Date()) async throws -> SiloEbookProgress? {
        let clamped = min(1, max(0, progress.isFinite ? progress : 0))
        let safeLoc = location.isEmpty ? "ch:0:0.0000" : String(location.prefix(4096))
        let body: [String: Any] = [
            "file_id": fileID,
            "location": safeLoc,
            "progress": clamped,
            "updated_at": Self.formatEbookDate(updatedAt)
        ]
        let out: SiloEbookProgressOutputWire = try await transport.get(
            ["ebooks", contentID, "progress"],
            method: "PUT",
            body: body
        )
        return out.progress.map {
            SiloEbookProgress(
                contentID: $0.content_id,
                fileID: $0.file_id,
                location: $0.location,
                progress: $0.progress,
                updatedAt: Self.parseEbookDate($0.updated_at) ?? updatedAt
            )
        }
    }

    /// Lists all bookmarks, highlights, and notes for an eBook.
    func ebookAnnotations(contentID: String) async throws -> [SiloEbookAnnotation] {
        var collected: [SiloEbookAnnotation] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        for _ in 0..<10 {
            var query = [URLQueryItem(name: "limit", value: "50")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let page: SiloEbookAnnotationPageWire = try await transport.get(
                ["ebooks", contentID, "annotations"],
                query: query
            )
            collected += page.items.map(Self.mapAnnotation)
            guard page.page?.has_more == true, let next = page.page?.next_cursor, !next.isEmpty,
                  seenCursors.insert(next).inserted else { break }
            cursor = next
        }
        return collected
    }

    /// Creates a new bookmark, highlight, or note on Silo.
    func createEbookAnnotation(contentID: String,
                               id: String = UUID().uuidString,
                               kind: SiloEbookAnnotationKind,
                               location: String,
                               cfiRange: String = "",
                               selectedText: String = "",
                               note: String = "",
                               color: SiloEbookHighlightColor = .yellow,
                               chapterTitle: String? = nil) async throws -> SiloEbookAnnotation {
        var body: [String: Any] = [
            "id": id,
            "kind": kind.rawValue,
            "location": location,
            "selected_text": selectedText,
            "note": note,
            "style": "highlight",
            "color": color.rawValue
        ]
        if !cfiRange.isEmpty { body["cfi_range"] = cfiRange }
        if let chapterTitle, !chapterTitle.isEmpty {
            body["metadata"] = ["chapter": chapterTitle]
        }
        let wire: SiloEbookAnnotationWire = try await transport.get(
            ["ebooks", contentID, "annotations"],
            method: "POST",
            body: body
        )
        return Self.mapAnnotation(wire)
    }

    /// Updates a highlight color or note text using its ETag validator (`If-Match`).
    func updateEbookAnnotation(contentID: String,
                               annotationID: String,
                               etag: String,
                               note: String? = nil,
                               color: SiloEbookHighlightColor? = nil) async throws -> SiloEbookAnnotation {
        var body: [String: Any] = [:]
        if let note { body["note"] = note }
        if let color { body["color"] = color.rawValue }
        let wire: SiloEbookAnnotationWire = try await transport.get(
            ["ebooks", contentID, "annotations", annotationID],
            method: "PATCH",
            body: body,
            extraHeaders: ["If-Match": etag]
        )
        return Self.mapAnnotation(wire)
    }

    /// Deletes an annotation using its ETag validator (`If-Match`).
    func deleteEbookAnnotation(contentID: String, annotationID: String, etag: String) async throws {
        try await transport.mutate(
            ["ebooks", contentID, "annotations", annotationID],
            method: "DELETE",
            extraHeaders: ["If-Match": etag]
        )
    }

    private static func mapAnnotation(_ wire: SiloEbookAnnotationWire) -> SiloEbookAnnotation {
        SiloEbookAnnotation(
            id: wire.id,
            contentID: wire.content_id,
            kind: SiloEbookAnnotationKind(rawValue: (wire.kind ?? "").lowercased()) ?? .bookmark,
            cfiRange: wire.cfi_range ?? "",
            location: wire.location ?? "",
            selectedText: wire.selected_text ?? "",
            note: wire.note ?? "",
            style: wire.style ?? "highlight",
            color: wire.color ?? "yellow",
            chapterTitle: wire.metadata?["chapter"],
            etag: wire.etag,
            createdAt: parseEbookDate(wire.created_at) ?? Date(),
            updatedAt: parseEbookDate(wire.updated_at) ?? Date()
        )
    }
}
