#if os(iOS)
import Foundation
import Compression

// MARK: - Parsed EPUB Book Representation

/// A parsed EPUB book extracted to disk so WKWebView renders native XHTML, CSS,
/// embedded illustrations, cover art, and fonts instantaneously and offline.
struct MobileEPUBBook: Sendable {
    struct SpineItem: Identifiable, Hashable, Sendable {
        let index: Int
        let idRef: String
        let href: String
        let fileURL: URL
        let title: String
        let wordCount: Int

        var id: String { "\(index):\(idRef)" }
    }

    struct TOCEntry: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let href: String
        let fragment: String?
        let spineIndex: Int
        let depth: Int
    }

    struct SearchHit: Identifiable, Hashable, Sendable {
        let id: String
        let spineIndex: Int
        let chapterTitle: String
        let snippet: String
        let matchText: String
    }

    let title: String
    let author: String?
    let rootDirectory: URL
    let opfDirectory: URL
    let spine: [SpineItem]
    let toc: [TOCEntry]
    let totalWords: Int

    /// Maps a spine index + in-chapter fraction (0...1) to overall book progress (0...1)
    /// weighted by chapter word counts for accurate book percentages.
    func overallProgress(spineIndex: Int, chapterFraction: Double) -> Double {
        guard !spine.isEmpty else { return 0 }
        let idx = min(max(spineIndex, 0), spine.count - 1)
        let frac = min(1, max(0, chapterFraction.isFinite ? chapterFraction : 0))
        guard totalWords > 0 else {
            return (Double(idx) + frac) / Double(spine.count)
        }
        let wordsBefore = spine.prefix(idx).reduce(0) { $0 + max(1, $1.wordCount) }
        let currentWords = max(1, spine[idx].wordCount)
        let total = max(1, spine.reduce(0) { $0 + max(1, $1.wordCount) })
        return min(1, max(0, (Double(wordsBefore) + Double(currentWords) * frac) / Double(total)))
    }

    /// Maps an overall book progress (0...1) back to a spine index + in-chapter fraction.
    func chapterPosition(forOverallProgress progress: Double) -> (spineIndex: Int, fraction: Double) {
        guard !spine.isEmpty else { return (0, 0) }
        let clamped = min(1, max(0, progress.isFinite ? progress : 0))
        let total = max(1, spine.reduce(0) { $0 + max(1, $1.wordCount) })
        let targetWord = clamped * Double(total)
        var running: Double = 0
        for item in spine {
            let weight = Double(max(1, item.wordCount))
            if targetWord <= running + weight || item.index == spine.count - 1 {
                let local = min(1, max(0, (targetWord - running) / weight))
                return (item.index, local)
            }
            running += weight
        }
        return (spine.count - 1, 1)
    }

    /// Estimated reading minutes remaining in the current chapter at ~240 WPM.
    func estimatedMinutesLeftInChapter(spineIndex: Int, chapterFraction: Double) -> Int {
        guard spine.indices.contains(spineIndex) else { return 1 }
        let words = max(1, spine[spineIndex].wordCount)
        let remaining = Double(words) * max(0, 1 - min(1, chapterFraction))
        return max(1, Int((remaining / 240.0).rounded(.up)))
    }

    /// Estimated pages remaining in the entire book, dynamically calibrated to the
    /// user's current font size & screen dimensions via the live chapter page count.
    func estimatedPagesLeftInBook(spineIndex: Int, pageInChapter: Int, pagesInChapter: Int) -> Int {
        guard spine.indices.contains(spineIndex) else { return 0 }
        let safePages = max(1, pagesInChapter)
        let safePage = min(max(1, pageInChapter), safePages)
        let remainingInChapter = max(0, safePages - safePage)

        // Calibrate words-per-page from the active chapter when it spans multiple pages,
        // otherwise use a standard mobile paperback density (~250 words/page).
        let currentWords = Double(max(1, spine[spineIndex].wordCount))
        let wordsPerPage: Double
        if safePages >= 2 {
            wordsPerPage = min(450, max(110, currentWords / Double(safePages)))
        } else {
            wordsPerPage = 250
        }

        let remainingWordsLater = spine.dropFirst(spineIndex + 1).reduce(0) { $0 + max(1, $1.wordCount) }
        let remainingPagesLater = remainingWordsLater > 0
            ? Int((Double(remainingWordsLater) / wordsPerPage).rounded(.up))
            : 0
        return remainingInChapter + remainingPagesLater
    }

    /// Full-text search across every chapter of the EPUB.
    func search(_ rawQuery: String, limit: Int = 80) -> [SearchHit] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }
        var hits: [SearchHit] = []
        for item in spine {
            guard hits.count < limit,
                  let data = try? Data(contentsOf: item.fileURL),
                  let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                continue
            }
            let plain = MobileEPUBParser.stripHTML(html)
            var searchStart = plain.startIndex
            while hits.count < limit,
                  let range = plain.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<plain.endIndex) {
                let snippetStart = plain.index(range.lowerBound, offsetBy: -55, limitedBy: plain.startIndex) ?? plain.startIndex
                let snippetEnd = plain.index(range.upperBound, offsetBy: 85, limitedBy: plain.endIndex) ?? plain.endIndex
                let prefix = snippetStart > plain.startIndex ? "…" : ""
                let suffix = snippetEnd < plain.endIndex ? "…" : ""
                let snippet = prefix + String(plain[snippetStart..<snippetEnd]).replacingOccurrences(of: "\n", with: " ") + suffix
                let matchText = String(plain[range])
                hits.append(SearchHit(
                    id: "\(item.index):\(plain.distance(from: plain.startIndex, to: range.lowerBound))",
                    spineIndex: item.index,
                    chapterTitle: item.title,
                    snippet: snippet,
                    matchText: matchText
                ))
                searchStart = range.upperBound
            }
        }
        return hits
    }
}

// MARK: - Zero-Dependency Native EPUB & ZIP Parser

enum MobileEPUBError: LocalizedError {
    case invalidArchive
    case invalidArchiveDetail(String)
    case unsupportedFormat(String)
    case missingContainer
    case missingOPF
    case emptySpine

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "This book archive could not be unpacked."
        case .invalidArchiveDetail(let detail):
            return detail
        case .unsupportedFormat(let format):
            let upper = format.uppercased()
            if ["MOBI", "AZW", "AZW3"].contains(upper) {
                return "This book is a raw \(upper) file and your Silo server didn’t convert it to EPUB. Enable Kindle conversion on Silo or upload an EPUB/PDF copy."
            }
            if upper == "CBR" {
                return "RAR comic archives (CBR) aren’t supported natively yet. Convert to CBZ, EPUB, or PDF to read in Lineup."
            }
            return "\(upper) files aren’t supported natively yet. Supported formats: EPUB, PDF, CBZ, and FB2."
        case .missingContainer:
            return "This EPUB is missing its container manifest."
        case .missingOPF:
            return "This EPUB is missing its package metadata."
        case .emptySpine:
            return "No readable chapters were found in this book."
        }
    }
}

enum MobileEPUBParser {
    /// Unpacks and parses an EPUB, MOBI/AZW, CBZ, or FB2 book into a unified `MobileEPUBBook`.
    static func parse(epubURL: URL, extractTo destination: URL, formatHint: String = "epub") throws -> MobileEPUBBook {
        let lowerFmt = formatHint.lowercased()
        if lowerFmt == "cbr" {
            throw MobileEPUBError.unsupportedFormat(lowerFmt)
        }
        if lowerFmt == "fb2" {
            return try parsePlainFB2(fileURL: epubURL, destination: destination)
        }
        if ["mobi", "azw", "azw3", "prc"].contains(lowerFmt) {
            return try parseMOBI(fileURL: epubURL, destination: destination)
        }

        let fm = FileManager.default
        let marker = destination.appendingPathComponent(".lineup_unpacked_v3")
        if !fm.fileExists(atPath: marker.path) {
            try? fm.removeItem(at: destination)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let data = try Data(contentsOf: epubURL)
            // Detect raw non-ZIP formats that slipped through with an epub extension
            if data.count >= 68 {
                let sig = data.subdata(in: 60..<68)
                if sig == Data("BOOKMOBI".utf8) || sig == Data("TEXtREAd".utf8) {
                    return try parseMOBI(fileURL: epubURL, destination: destination)
                }
            }
            if data.count >= 4,
               data[data.startIndex] == 0x52, data[data.startIndex + 1] == 0x61,
               data[data.startIndex + 2] == 0x72, data[data.startIndex + 3] == 0x21 {
                throw MobileEPUBError.unsupportedFormat("cbr")
            }
            if let head = String(data: data.prefix(512), encoding: .utf8)?.lowercased(),
               head.contains("<fictionbook") {
                return try parsePlainFB2(fileURL: epubURL, destination: destination)
            }
            let extractedCount = try ZIPExtractor.extract(data: data, to: destination)
            guard extractedCount > 0 else {
                throw MobileEPUBError.invalidArchiveDetail("This book archive contained no readable files.")
            }
            try Data("ok".utf8).write(to: marker, options: .atomic)
        }

        // Check if this archive is an FB2-in-ZIP or CBZ comic archive
        if lowerFmt == "fb2zip", let fb2URL = findFirstFile(withExtension: "fb2", under: destination) {
            return try parsePlainFB2(fileURL: fb2URL, destination: destination)
        }
        if lowerFmt == "cbz" {
            return try parseCBZDirectory(destination: destination, fallbackTitle: epubURL.deletingPathExtension().lastPathComponent)
        }

        // 1. Parse META-INF/container.xml to locate the OPF file (case-insensitive search fallback).
        let containerURL = destination.appendingPathComponent("META-INF/container.xml")
        let opfRelativePath: String?
        if let containerData = try? Data(contentsOf: containerURL),
           let parsed = ContainerXMLDelegate.parse(containerData) {
            opfRelativePath = parsed
        } else if let fallback = findFirstFile(withExtension: "opf", under: destination) {
            let base = destination.resolvingSymlinksInPath().standardizedFileURL.path
            let full = fallback.resolvingSymlinksInPath().standardizedFileURL.path
            opfRelativePath = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : fallback.lastPathComponent
        } else {
            opfRelativePath = nil
        }

        guard let opfRelativePath else {
            // Maybe it's a zipped FB2 or CBZ mislabeled as EPUB!
            if let fb2URL = findFirstFile(withExtension: "fb2", under: destination) {
                return try parsePlainFB2(fileURL: fb2URL, destination: destination)
            }
            if let cbz = try? parseCBZDirectory(destination: destination, fallbackTitle: epubURL.deletingPathExtension().lastPathComponent) {
                return cbz
            }
            if let htmlFallback = buildHTMLFallbackBook(destination: destination, title: epubURL.deletingPathExtension().lastPathComponent) {
                return htmlFallback
            }
            throw MobileEPUBError.missingContainer
        }

        let opfURL = destination.appendingPathComponent(opfRelativePath).standardizedFileURL
        guard let opfData = try? Data(contentsOf: opfURL),
              let opf = OPFXMLDelegate.parse(opfData) else {
            if let htmlFallback = buildHTMLFallbackBook(destination: destination, title: epubURL.deletingPathExtension().lastPathComponent) {
                return htmlFallback
            }
            throw MobileEPUBError.missingOPF
        }
        let opfDir = opfURL.deletingLastPathComponent()

        // 2. Build ordered spine items.
        var spineItems: [MobileEPUBBook.SpineItem] = []
        var spineIndexByPath: [String: Int] = [:]

        for (rawIdx, idRef) in opf.spineIDRefs.enumerated() {
            guard let manifestItem = opf.manifest[idRef] else { continue }
            let cleanHref = manifestItem.href.removingPercentEncoding ?? manifestItem.href
            let fileURL = opfDir.appendingPathComponent(cleanHref).standardizedFileURL
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            let idx = spineItems.count
            let normKey = normalizedRelativePath(fileURL, base: opfDir)
            spineIndexByPath[normKey] = idx
            spineIndexByPath[fileURL.lastPathComponent.lowercased()] = spineIndexByPath[fileURL.lastPathComponent.lowercased()] ?? idx

            let wordCount = estimateWordCount(fileURL: fileURL)
            spineItems.append(MobileEPUBBook.SpineItem(
                index: idx,
                idRef: idRef,
                href: cleanHref,
                fileURL: fileURL,
                title: "Chapter \(rawIdx + 1)",
                wordCount: wordCount
            ))
        }

        guard !spineItems.isEmpty else { throw MobileEPUBError.emptySpine }

        // 3. Parse Table of Contents (prefer EPUB 3 nav document, fall back to EPUB 2 NCX).
        var rawTOC: [(title: String, href: String, depth: Int)] = []
        if let navItem = opf.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navURL = opfDir.appendingPathComponent(navItem.href.removingPercentEncoding ?? navItem.href).standardizedFileURL
            if let navData = try? Data(contentsOf: navURL) {
                rawTOC = NavXHTMLDelegate.parse(navData, navBaseDir: navURL.deletingLastPathComponent(), opfDir: opfDir)
            }
        }
        if rawTOC.isEmpty,
           let ncxItem = (opf.tocID.flatMap { opf.manifest[$0] })
            ?? opf.manifest.values.first(where: { $0.mediaType.contains("ncx") || $0.href.lowercased().hasSuffix(".ncx") }) {
            let ncxURL = opfDir.appendingPathComponent(ncxItem.href.removingPercentEncoding ?? ncxItem.href).standardizedFileURL
            if let ncxData = try? Data(contentsOf: ncxURL) {
                rawTOC = NCXXMLDelegate.parse(ncxData, ncxBaseDir: ncxURL.deletingLastPathComponent(), opfDir: opfDir)
            }
        }

        // 4. Resolve TOC entries to spine indices and enrich spine chapter titles.
        var tocEntries: [MobileEPUBBook.TOCEntry] = []
        var titleBySpine: [Int: String] = [:]

        for (i, entry) in rawTOC.enumerated() {
            let parts = entry.href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let pathPart = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let fragment = parts.count > 1 ? String(parts[1]) : nil
            let resolvedURL = opfDir.appendingPathComponent(pathPart).standardizedFileURL
            let normKey = normalizedRelativePath(resolvedURL, base: opfDir)
            let spineIdx = spineIndexByPath[normKey]
                ?? spineIndexByPath[resolvedURL.lastPathComponent.lowercased()]
                ?? 0
            let cleanTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            if titleBySpine[spineIdx] == nil { titleBySpine[spineIdx] = cleanTitle }
            tocEntries.append(MobileEPUBBook.TOCEntry(
                id: "\(i):\(spineIdx):\(cleanTitle)",
                title: cleanTitle,
                href: pathPart,
                fragment: fragment,
                spineIndex: spineIdx,
                depth: entry.depth
            ))
        }

        // Propagate chapter titles cleanly to spine items.
        var lastKnownTitle = opf.title ?? "Book"
        let titledSpine: [MobileEPUBBook.SpineItem] = spineItems.map { item in
            if let mapped = titleBySpine[item.index] {
                lastKnownTitle = mapped
                return MobileEPUBBook.SpineItem(
                    index: item.index, idRef: item.idRef, href: item.href,
                    fileURL: item.fileURL, title: mapped, wordCount: item.wordCount
                )
            }
            let heading = extractHeading(fileURL: item.fileURL)
            let chosen = heading ?? (tocEntries.isEmpty ? "Section \(item.index + 1)" : lastKnownTitle)
            return MobileEPUBBook.SpineItem(
                index: item.index, idRef: item.idRef, href: item.href,
                fileURL: item.fileURL, title: chosen, wordCount: item.wordCount
            )
        }

        if tocEntries.isEmpty {
            tocEntries = titledSpine.map {
                MobileEPUBBook.TOCEntry(
                    id: "spine:\($0.index)",
                    title: $0.title,
                    href: $0.href,
                    fragment: nil,
                    spineIndex: $0.index,
                    depth: 0
                )
            }
        }

        let totalWords = titledSpine.reduce(0) { $0 + $1.wordCount }
        return MobileEPUBBook(
            title: opf.title ?? epubURL.deletingPathExtension().lastPathComponent,
            author: opf.author,
            rootDirectory: destination,
            opfDirectory: opfDir,
            spine: titledSpine,
            toc: tocEntries,
            totalWords: totalWords
        )
    }

    static func stripHTML(_ html: String) -> String {
        var result = ""
        result.reserveCapacity(html.count / 2)
        var inTag = false
        var inSkipBlock = false
        let lower = html.lowercased()
        var idx = html.startIndex

        while idx < html.endIndex {
            let ch = html[idx]
            if ch == "<" {
                inTag = true
                if lower[idx...].hasPrefix("<style") || lower[idx...].hasPrefix("<script") {
                    inSkipBlock = true
                } else if lower[idx...].hasPrefix("</style") || lower[idx...].hasPrefix("</script") {
                    inSkipBlock = false
                }
            } else if ch == ">" {
                inTag = false
                if !inSkipBlock { result.append(" ") }
            } else if !inTag && !inSkipBlock {
                result.append(ch)
            }
            idx = html.index(after: idx)
        }

        return result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func estimateWordCount(fileURL: URL) -> Int {
        guard let data = try? Data(contentsOf: fileURL),
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return 100
        }
        let plain = stripHTML(html)
        return max(10, plain.split(separator: " ").count)
    }

    private static func extractHeading(fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let pattern = #"<(h1|h2|title)[^>]*>(.*?)</\1>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: min(ns.length, 6000)))
        for match in matches where match.numberOfRanges >= 3 {
            let inner = stripHTML(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && inner.count <= 90 && inner.lowercased() != "unknown" {
                return inner
            }
        }
        return nil
    }

    private static func normalizedRelativePath(_ fileURL: URL, base: URL) -> String {
        let basePath = base.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(basePath + "/") {
            return String(filePath.dropFirst(basePath.count + 1)).lowercased()
        }
        return fileURL.lastPathComponent.lowercased()
    }

    private static func findFirstFile(withExtension ext: String, under directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == ext.lowercased() {
            return url
        }
        return nil
    }

    private static func buildHTMLFallbackBook(destination: URL, title: String) -> MobileEPUBBook? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: destination, includingPropertiesForKeys: nil) else { return nil }
        var pages: [URL] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ["xhtml", "html", "htm"].contains(ext), !url.lastPathComponent.hasPrefix(".") {
                pages.append(url)
            }
        }
        pages.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !pages.isEmpty else { return nil }
        let spine = pages.enumerated().map { idx, url in
            MobileEPUBBook.SpineItem(
                index: idx,
                idRef: "fallback-\(idx)",
                href: url.lastPathComponent,
                fileURL: url,
                title: extractHeading(fileURL: url) ?? "Section \(idx + 1)",
                wordCount: estimateWordCount(fileURL: url)
            )
        }
        let toc = spine.map {
            MobileEPUBBook.TOCEntry(id: "fb:\($0.index)", title: $0.title, href: $0.href, fragment: nil, spineIndex: $0.index, depth: 0)
        }
        return MobileEPUBBook(
            title: title,
            author: nil,
            rootDirectory: destination,
            opfDirectory: destination,
            spine: spine,
            toc: toc,
            totalWords: spine.reduce(0) { $0 + $1.wordCount }
        )
    }

    private static func parseCBZDirectory(destination: URL, fallbackTitle: String) throws -> MobileEPUBBook {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: destination, includingPropertiesForKeys: nil) else {
            throw MobileEPUBError.emptySpine
        }
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
        var images: [URL] = []
        for case let url as URL in enumerator {
            if imageExts.contains(url.pathExtension.lowercased()),
               !url.lastPathComponent.hasPrefix("."),
               !url.path.contains("__MACOSX") {
                images.append(url)
            }
        }
        images.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !images.isEmpty else { throw MobileEPUBError.emptySpine }

        let pagesDir = destination.appendingPathComponent("__cbz_pages", isDirectory: true)
        try fm.createDirectory(at: pagesDir, withIntermediateDirectories: true)
        let basePath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        var spine: [MobileEPUBBook.SpineItem] = []

        for (idx, imgURL) in images.enumerated() {
            let full = imgURL.resolvingSymlinksInPath().standardizedFileURL.path
            let rel = full.hasPrefix(basePath + "/") ? String(full.dropFirst(basePath.count + 1)) : imgURL.lastPathComponent
            let escaped = "../" + (rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rel)
            let html = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1.0,maximum-scale=1.0"></head>
            <body style="margin:0;padding:0;display:flex;align-items:center;justify-content:center;min-height:100vh;">
            <img src="\(escaped)" style="max-width:100%;max-height:94vh;object-fit:contain;display:block;margin:0 auto;" />
            </body></html>
            """
            let pageFile = pagesDir.appendingPathComponent(String(format: "page_%04d.html", idx + 1))
            try Data(html.utf8).write(to: pageFile, options: .atomic)
            spine.append(MobileEPUBBook.SpineItem(
                index: idx, idRef: "cbz-\(idx)", href: pageFile.lastPathComponent,
                fileURL: pageFile, title: "Page \(idx + 1)", wordCount: 80
            ))
        }
        let toc = spine.map {
            MobileEPUBBook.TOCEntry(id: "cbz:\($0.index)", title: $0.title, href: $0.href, fragment: nil, spineIndex: $0.index, depth: 0)
        }
        return MobileEPUBBook(
            title: fallbackTitle, author: nil, rootDirectory: destination, opfDirectory: pagesDir,
            spine: spine, toc: toc, totalWords: spine.count * 80
        )
    }

    private static func parsePlainFB2(fileURL: URL, destination: URL) throws -> MobileEPUBBook {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let raw = try Data(contentsOf: fileURL)
        let xml = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
        guard !xml.isEmpty else { throw MobileEPUBError.emptySpine }

        let titleMatch = xml.range(of: #"<book-title[^>]*>(.*?)</book-title>"#, options: [.regularExpression, .caseInsensitive])
            .map { stripHTML(String(xml[$0])) }
        let bookTitle = (titleMatch?.isEmpty == false) ? titleMatch! : fileURL.deletingPathExtension().lastPathComponent

        let bodyContent: String
        if let bodyRange = xml.range(of: #"<body[^>]*>([\s\S]*?)</body>"#, options: [.regularExpression, .caseInsensitive]) {
            bodyContent = String(xml[bodyRange])
                .replacingOccurrences(of: "<title>", with: "<h2>", options: .caseInsensitive)
                .replacingOccurrences(of: "</title>", with: "</h2>", options: .caseInsensitive)
                .replacingOccurrences(of: "<subtitle>", with: "<h3>", options: .caseInsensitive)
                .replacingOccurrences(of: "</subtitle>", with: "</h3>", options: .caseInsensitive)
                .replacingOccurrences(of: "<empty-line/>", with: "<br/>", options: .caseInsensitive)
                .replacingOccurrences(of: "<emphasis>", with: "<em>", options: .caseInsensitive)
                .replacingOccurrences(of: "</emphasis>", with: "</em>", options: .caseInsensitive)
        } else {
            bodyContent = "<p>\(stripHTML(xml))</p>"
        }

        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1.0,maximum-scale=1.0"><title>\(bookTitle)</title></head>
        <body>\(bodyContent)</body></html>
        """
        let outURL = destination.appendingPathComponent("book.html")
        try Data(html.utf8).write(to: outURL, options: .atomic)
        let words = max(100, stripHTML(bodyContent).split(separator: " ").count)
        let item = MobileEPUBBook.SpineItem(index: 0, idRef: "fb2-0", href: "book.html", fileURL: outURL, title: bookTitle, wordCount: words)
        let toc = [MobileEPUBBook.TOCEntry(id: "fb2:0", title: bookTitle, href: "book.html", fragment: nil, spineIndex: 0, depth: 0)]
        return MobileEPUBBook(title: bookTitle, author: nil, rootDirectory: destination, opfDirectory: destination, spine: [item], toc: toc, totalWords: words)
    }

    // MARK: - Native Pure-Swift MOBI / PalmDOC / AZW Parser

    private static func parseMOBI(fileURL: URL, destination: URL) throws -> MobileEPUBBook {
        let fm = FileManager.default
        let data = try Data(contentsOf: fileURL)
        let bytes = [UInt8](data)
        guard bytes.count >= 86 else {
            throw MobileEPUBError.invalidArchiveDetail("This MOBI file is truncated or incomplete.")
        }

        func be16(_ o: Int) -> UInt16 {
            guard o + 2 <= bytes.count else { return 0 }
            return (UInt16(bytes[o]) << 8) | UInt16(bytes[o + 1])
        }
        func be32(_ o: Int) -> UInt32 {
            guard o + 4 <= bytes.count else { return 0 }
            return (UInt32(bytes[o]) << 24) | (UInt32(bytes[o + 1]) << 16)
                | (UInt32(bytes[o + 2]) << 8) | UInt32(bytes[o + 3])
        }

        let numRecords = Int(be16(76))
        guard numRecords >= 2, 78 + numRecords * 8 <= bytes.count else {
            throw MobileEPUBError.invalidArchiveDetail("Could not read MOBI record table.")
        }

        var offsets: [Int] = []
        offsets.reserveCapacity(numRecords + 1)
        for i in 0..<numRecords {
            offsets.append(Int(be32(78 + i * 8)))
        }
        offsets.append(bytes.count)

        func recordRange(_ index: Int) -> Range<Int>? {
            guard index >= 0, index < numRecords else { return nil }
            let start = offsets[index]
            let end = min(bytes.count, max(start, offsets[index + 1]))
            guard start >= 0, start <= end, end <= bytes.count else { return nil }
            return start..<end
        }

        guard let rec0 = recordRange(0), rec0.count >= 16 else {
            throw MobileEPUBError.invalidArchiveDetail("MOBI header record is missing.")
        }

        let r0 = rec0.lowerBound
        let compression = be16(r0)
        let textRecordCount = Int(be16(r0 + 8))
        let encryptionType = be16(r0 + 12)

        if encryptionType != 0 {
            throw MobileEPUBError.invalidArchiveDetail("This Kindle/MOBI book is DRM-encrypted and cannot be opened.")
        }
        if compression != 1 && compression != 2 {
            throw MobileEPUBError.invalidArchiveDetail("This Kindle book uses Huff/CDIC compression (\(compression)) which isn’t supported natively. Convert to EPUB on Silo.")
        }

        // Parse optional MOBI header inside Record 0
        var textEncoding: UInt32 = 65001
        var firstImageIndex: Int = numRecords
        var extraDataFlags: UInt16 = 0
        var parsedTitle = String(bytes: bytes[0..<32].prefix(while: { $0 != 0 }), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if rec0.count >= 32,
           bytes[r0 + 16] == 0x4D, bytes[r0 + 17] == 0x4F,
           bytes[r0 + 18] == 0x42, bytes[r0 + 19] == 0x49 { // "MOBI"
            let mobiHeaderLen = Int(be32(r0 + 20))
            textEncoding = be32(r0 + 28)
            if rec0.count >= 92 {
                let nameOff = Int(be32(r0 + 84))
                let nameLen = Int(be32(r0 + 88))
                if nameOff > 0, nameLen > 0, r0 + nameOff + nameLen <= rec0.upperBound {
                    if let full = String(bytes: bytes[(r0 + nameOff)..<(r0 + nameOff + nameLen)], encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !full.isEmpty {
                        parsedTitle = full
                    }
                }
            }
            if rec0.count >= 112 {
                let imgIdx = Int(be32(r0 + 108))
                if imgIdx > 0 && imgIdx < numRecords { firstImageIndex = imgIdx }
            }
            if mobiHeaderLen >= 228, rec0.count >= 244 {
                extraDataFlags = be16(r0 + 242)
            }
        }
        if parsedTitle.isEmpty {
            parsedTitle = fileURL.deletingPathExtension().lastPathComponent
        }

        // Decompress text records (1 ... textRecordCount)
        let maxTextRec = min(textRecordCount, numRecords - 1)
        var rawText = Data()
        rawText.reserveCapacity(maxTextRec * 4096)

        for idx in 1...max(1, maxTextRec) {
            guard let range = recordRange(idx), !range.isEmpty else { continue }
            var end = range.upperBound

            // Strip trailing MOBI extra data bytes (multibyte overlap & trailing entries)
            if extraDataFlags != 0 {
                var flags = extraDataFlags >> 1
                while flags != 0 && end > range.lowerBound {
                    if (flags & 1) != 0 {
                        // Read backward-encoded variable-length integer
                        var size = 0
                        var shift = 0
                        var p = end - 1
                        while p >= range.lowerBound && shift < 28 {
                            let b = Int(bytes[p])
                            size |= (b & 0x7F) << shift
                            shift += 7
                            p -= 1
                            if (b & 0x80) != 0 { break }
                        }
                        if size > 0 && end - size >= range.lowerBound {
                            end -= size
                        }
                    }
                    flags >>= 1
                }
                if (extraDataFlags & 1) != 0 && end > range.lowerBound {
                    let overlap = Int(bytes[end - 1] & 0x03) + 1
                    if end - overlap >= range.lowerBound {
                        end -= overlap
                    }
                }
            }

            guard end > range.lowerBound else { continue }
            if compression == 1 {
                rawText.append(contentsOf: bytes[range.lowerBound..<end])
            } else {
                rawText.append(decompressPalmDOC(bytes: bytes, start: range.lowerBound, end: end))
            }
        }

        guard !rawText.isEmpty else {
            throw MobileEPUBError.emptySpine
        }

        var htmlString: String
        if textEncoding == 1252 {
            htmlString = String(data: rawText, encoding: .windowsCP1252)
                ?? String(data: rawText, encoding: .isoLatin1)
                ?? String(decoding: rawText, as: UTF8.self)
        } else {
            htmlString = String(data: rawText, encoding: .utf8)
                ?? String(data: rawText, encoding: .windowsCP1252)
                ?? String(decoding: rawText, as: UTF8.self)
        }

        try? fm.removeItem(at: destination)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        // Extract embedded images starting at firstImageIndex and rewrite recindex attributes
        let imagesDir = destination.appendingPathComponent("images", isDirectory: true)
        var imageNames: [Int: String] = [:]
        if firstImageIndex < numRecords {
            var imgNum = 1
            for recIdx in firstImageIndex..<numRecords {
                guard let r = recordRange(recIdx), r.count >= 12 else { imgNum += 1; continue }
                let ext: String?
                if bytes[r.lowerBound] == 0xFF && bytes[r.lowerBound + 1] == 0xD8 {
                    ext = "jpg"
                } else if bytes[r.lowerBound] == 0x89 && bytes[r.lowerBound + 1] == 0x50 {
                    ext = "png"
                } else if bytes[r.lowerBound] == 0x47 && bytes[r.lowerBound + 1] == 0x49 {
                    ext = "gif"
                } else {
                    ext = nil
                }
                if let ext {
                    try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
                    let name = String(format: "img_%04d.%@", imgNum, ext)
                    let imgData = Data(bytes[r])
                    try? imgData.write(to: imagesDir.appendingPathComponent(name), options: .atomic)
                    imageNames[imgNum] = "images/\(name)"
                }
                imgNum += 1
            }
        }

        if !imageNames.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"recindex\s*=\s*["']?0*(\d+)["']?"#, options: [.caseInsensitive]) {
            let ns = htmlString as NSString
            let matches = regex.matches(in: htmlString, range: NSRange(location: 0, length: ns.length))
            var mutable = htmlString
            for match in matches.reversed() where match.numberOfRanges >= 2 {
                if let idx = Int(ns.substring(with: match.range(at: 1))),
                   let relPath = imageNames[idx],
                   let swiftRange = Range(match.range, in: mutable) {
                    mutable.replaceSubrange(swiftRange, with: "src=\"\(relPath)\"")
                }
            }
            htmlString = mutable
        }

        // Strip outer <html>/<body> wrappers if present so we can cleanly split chapters
        let bodyInner: String
        if let bodyStart = htmlString.range(of: #"<body[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
           let bodyEnd = htmlString.range(of: #"</body>"#, options: [.regularExpression, .caseInsensitive, .backwards]),
           bodyStart.upperBound <= bodyEnd.lowerBound {
            bodyInner = String(htmlString[bodyStart.upperBound..<bodyEnd.lowerBound])
        } else {
            bodyInner = htmlString
        }

        // Split into chapters on <mbp:pagebreak/> markers so long MOBI books paginate crisply
        let rawSections = splitMOBISections(bodyInner)
        var spine: [MobileEPUBBook.SpineItem] = []
        for (idx, sectionHTML) in rawSections.enumerated() {
            let fileName = String(format: "chapter_%04d.html", idx + 1)
            let chapURL = destination.appendingPathComponent(fileName)
            let wrapped = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1.0,maximum-scale=1.0"></head>
            <body>\(sectionHTML)</body></html>
            """
            try Data(wrapped.utf8).write(to: chapURL, options: .atomic)
            let title = extractHeading(fileURL: chapURL) ?? (rawSections.count == 1 ? parsedTitle : "Section \(idx + 1)")
            let words = estimateWordCount(fileURL: chapURL)
            spine.append(MobileEPUBBook.SpineItem(
                index: idx, idRef: "mobi-\(idx)", href: fileName,
                fileURL: chapURL, title: title, wordCount: words
            ))
        }
        guard !spine.isEmpty else { throw MobileEPUBError.emptySpine }
        let toc = spine.map {
            MobileEPUBBook.TOCEntry(id: "mobi:\($0.index)", title: $0.title, href: $0.href, fragment: nil, spineIndex: $0.index, depth: 0)
        }
        return MobileEPUBBook(
            title: parsedTitle,
            author: nil,
            rootDirectory: destination,
            opfDirectory: destination,
            spine: spine,
            toc: toc,
            totalWords: spine.reduce(0) { $0 + $1.wordCount }
        )
    }

    private static func decompressPalmDOC(bytes: [UInt8], start: Int, end: Int) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity((end - start) * 2)
        var i = start
        while i < end {
            let b = bytes[i]
            i += 1
            if b == 0x00 || (b >= 0x09 && b <= 0x7F) {
                out.append(b)
            } else if b >= 0x01 && b <= 0x08 {
                let count = min(Int(b), end - i)
                for _ in 0..<count {
                    out.append(bytes[i])
                    i += 1
                }
            } else if b >= 0x80 && b <= 0xBF {
                guard i < end else { break }
                let next = bytes[i]
                i += 1
                let pair = ((Int(b) << 8) | Int(next)) & 0x3FFF
                let distance = pair >> 3
                let length = (pair & 0x07) + 3
                guard distance > 0, distance <= out.count else { continue }
                for _ in 0..<length {
                    let srcIdx = out.count - distance
                    if srcIdx >= 0 && srcIdx < out.count {
                        out.append(out[srcIdx])
                    }
                }
            } else {
                out.append(0x20)
                out.append(b ^ 0x80)
            }
        }
        return Data(out)
    }

    private static func splitMOBISections(_ html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<mbp:pagebreak\s*/?>|<div[^>]*page-break[^>]*>"#, options: [.caseInsensitive]) else {
            return [html]
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [html] }

        var sections: [String] = []
        var cursor = 0
        for m in matches {
            let chunk = ns.substring(with: NSRange(location: cursor, length: max(0, m.range.location - cursor)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripHTML(chunk).isEmpty || chunk.lowercased().contains("<img") {
                sections.append(chunk)
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripHTML(tail).isEmpty || tail.lowercased().contains("<img") {
                sections.append(tail)
            }
        }
        return sections.isEmpty ? [html] : sections
    }
}

// MARK: - XML Delegates (container.xml, OPF, NCX, EPUB3 Nav)

private final class ContainerXMLDelegate: NSObject, XMLParserDelegate {
    private var fullPath: String?

    static func parse(_ data: Data) -> String? {
        let delegate = ContainerXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.fullPath
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        if elementName.lowercased().hasSuffix("rootfile"), fullPath == nil,
           let path = attributeDict["full-path"], !path.isEmpty {
            fullPath = path
        }
    }
}

private final class OPFXMLDelegate: NSObject, XMLParserDelegate {
    struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    var title: String?
    var author: String?
    var tocID: String?
    var manifest: [String: ManifestItem] = [:]
    var spineIDRefs: [String] = []

    private var currentElement = ""
    private var buffer = ""

    static func parse(_ data: Data) -> OPFXMLDelegate? {
        let delegate = OPFXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() || !delegate.spineIDRefs.isEmpty else { return nil }
        return delegate
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        currentElement = local
        buffer = ""

        switch local {
        case "item":
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                manifest[id] = ManifestItem(
                    id: id,
                    href: href,
                    mediaType: (attributeDict["media-type"] ?? "").lowercased(),
                    properties: (attributeDict["properties"] ?? "").lowercased()
                )
            }
        case "spine":
            if let toc = attributeDict["toc"], !toc.isEmpty { tocID = toc }
        case "itemref":
            if let idref = attributeDict["idref"], !idref.isEmpty {
                let linear = (attributeDict["linear"] ?? "yes").lowercased()
                if linear != "no" { spineIDRefs.append(idref) }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement == "title" || currentElement == "creator" {
            buffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if local == "title", title == nil, !trimmed.isEmpty {
            title = trimmed
        } else if local == "creator", author == nil, !trimmed.isEmpty {
            author = trimmed
        }
        currentElement = ""
        buffer = ""
    }
}

private final class NCXXMLDelegate: NSObject, XMLParserDelegate {
    private var entries: [(title: String, href: String, depth: Int)] = []
    private var navPointDepth = 0
    private var inNavLabel = false
    private var inText = false
    private var pendingTitle = ""
    private let ncxBaseDir: URL
    private let opfDir: URL

    init(ncxBaseDir: URL, opfDir: URL) {
        self.ncxBaseDir = ncxBaseDir
        self.opfDir = opfDir
    }

    static func parse(_ data: Data, ncxBaseDir: URL, opfDir: URL) -> [(title: String, href: String, depth: Int)] {
        let delegate = NCXXMLDelegate(ncxBaseDir: ncxBaseDir, opfDir: opfDir)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if local == "navpoint" {
            navPointDepth += 1
            pendingTitle = ""
        } else if local == "navlabel" {
            inNavLabel = true
        } else if local == "text", inNavLabel {
            inText = true
        } else if local == "content", let src = attributeDict["src"], !src.isEmpty {
            let resolvedHref = rebaseHref(src, from: ncxBaseDir, to: opfDir)
            let clean = pendingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                entries.append((clean, resolvedHref, max(0, navPointDepth - 1)))
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { pendingTitle += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if local == "navpoint" { navPointDepth = max(0, navPointDepth - 1) }
        else if local == "navlabel" { inNavLabel = false }
        else if local == "text" { inText = false }
    }
}

private final class NavXHTMLDelegate: NSObject, XMLParserDelegate {
    private var entries: [(title: String, href: String, depth: Int)] = []
    private var inTOCNav = false
    private var listDepth = 0
    private var currentHref: String?
    private var currentLabel = ""
    private let navBaseDir: URL
    private let opfDir: URL

    init(navBaseDir: URL, opfDir: URL) {
        self.navBaseDir = navBaseDir
        self.opfDir = opfDir
    }

    static func parse(_ data: Data, navBaseDir: URL, opfDir: URL) -> [(title: String, href: String, depth: Int)] {
        let delegate = NavXHTMLDelegate(navBaseDir: navBaseDir, opfDir: opfDir)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if local == "nav" {
            let epubType = (attributeDict["epub:type"] ?? attributeDict["type"] ?? "").lowercased()
            if epubType.contains("toc") || entries.isEmpty {
                inTOCNav = true
                listDepth = 0
            }
        } else if inTOCNav && (local == "ol" || local == "ul") {
            listDepth += 1
        } else if inTOCNav && local == "a", let href = attributeDict["href"], !href.isEmpty {
            currentHref = rebaseHref(href, from: navBaseDir, to: opfDir)
            currentLabel = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentHref != nil { currentLabel += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if local == "nav" && inTOCNav {
            inTOCNav = false
        } else if inTOCNav && (local == "ol" || local == "ul") {
            listDepth = max(0, listDepth - 1)
        } else if inTOCNav && local == "a", let href = currentHref {
            let clean = currentLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                entries.append((clean, href, max(0, listDepth - 1)))
            }
            currentHref = nil
            currentLabel = ""
        }
    }
}

private func rebaseHref(_ href: String, from baseDir: URL, to targetDir: URL) -> String {
    let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let pathPart = String(parts[0]).removingPercentEncoding ?? String(parts[0])
    let fragment = parts.count > 1 ? "#" + String(parts[1]) : ""
    let resolved = baseDir.appendingPathComponent(pathPart).standardizedFileURL.path
    let targetPath = targetDir.standardizedFileURL.path
    if resolved.hasPrefix(targetPath + "/") {
        return String(resolved.dropFirst(targetPath.count + 1)) + fragment
    }
    return pathPart + fragment
}

// MARK: - Native Pure-Swift ZIP Extractor (Compression framework, ZIP64 + fallback scan)

enum ZIPExtractor {
    @discardableResult
    static func extract(data: Data, to destination: URL) throws -> Int {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else {
            throw MobileEPUBError.invalidArchiveDetail("Book file is too small or incomplete (\(bytes.count) bytes).")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let resolvedDest = destination.resolvingSymlinksInPath().standardizedFileURL
        let destPrefix = resolvedDest.path.hasSuffix("/") ? resolvedDest.path : (resolvedDest.path + "/")

        // Try Central Directory first (authoritative for data descriptors & ZIP64).
        if let extracted = try? extractViaCentralDirectory(bytes: bytes, resolvedDest: resolvedDest, destPrefix: destPrefix),
           extracted > 0 {
            return extracted
        }

        // Fallback: scan Local File Headers sequentially from byte 0 (handles truncated/non-standard EOCD).
        let fallbackExtracted = extractViaLocalHeaders(bytes: bytes, resolvedDest: resolvedDest, destPrefix: destPrefix)
        guard fallbackExtracted > 0 else {
            throw MobileEPUBError.invalidArchiveDetail("Could not unpack this book archive (unrecognized ZIP structure).")
        }
        return fallbackExtracted
    }

    private static func extractViaCentralDirectory(bytes: [UInt8], resolvedDest: URL, destPrefix: String) throws -> Int {
        let minSearch = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        var pos = bytes.count - 22
        while pos >= minSearch {
            if bytes[pos] == 0x50, bytes[pos + 1] == 0x4B, bytes[pos + 2] == 0x05, bytes[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else { throw MobileEPUBError.invalidArchive }

        var entryCount = UInt64(readUInt16(bytes, at: eocd + 10))
        var cdOffset = UInt64(readUInt32(bytes, at: eocd + 16))

        // Support ZIP64 EOCD Locator immediately preceding EOCD (signature 0x07064b50)
        if eocd >= 20,
           bytes[eocd - 20] == 0x50, bytes[eocd - 19] == 0x4B,
           bytes[eocd - 18] == 0x06, bytes[eocd - 17] == 0x07 {
            let z64Offset = Int(readUInt64(bytes, at: eocd - 12))
            if z64Offset >= 0, z64Offset + 56 <= bytes.count,
               bytes[z64Offset] == 0x50, bytes[z64Offset + 1] == 0x4B,
               bytes[z64Offset + 2] == 0x06, bytes[z64Offset + 3] == 0x06 {
                entryCount = readUInt64(bytes, at: z64Offset + 32)
                cdOffset = readUInt64(bytes, at: z64Offset + 48)
            }
        }

        guard cdOffset < UInt64(bytes.count) else { throw MobileEPUBError.invalidArchive }
        let fm = FileManager.default
        var cursor = Int(cdOffset)
        var extracted = 0
        let maxEntries = Int(min(entryCount, 50_000))

        for _ in 0..<maxEntries {
            guard cursor + 46 <= bytes.count else { break }
            guard bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
                  bytes[cursor + 2] == 0x01, bytes[cursor + 3] == 0x02 else { break }

            let method = readUInt16(bytes, at: cursor + 10)
            var compressedSize = UInt64(readUInt32(bytes, at: cursor + 20))
            var uncompressedSize = UInt64(readUInt32(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16(bytes, at: cursor + 32))
            var localHeaderOffset = UInt64(readUInt32(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextCursor = extraStart + extraLen + commentLen
            guard extraStart <= bytes.count, nextCursor <= bytes.count else { break }

            // Parse ZIP64 extra field (header ID 0x0001) if any 32-bit field overflowed.
            if compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF {
                parseZip64Extra(
                    bytes: bytes,
                    start: extraStart,
                    end: extraStart + extraLen,
                    uncompressedSize: &uncompressedSize,
                    compressedSize: &compressedSize,
                    localHeaderOffset: &localHeaderOffset
                )
            }

            let nameSlice = bytes[nameStart..<extraStart]
            cursor = nextCursor

            guard let cleanName = sanitizeEntryName(nameSlice) else { continue }
            let targetURL = resolvedDest.appendingPathComponent(cleanName).standardizedFileURL
            guard targetURL.path.hasPrefix(destPrefix) else { continue }

            let lh = Int(localHeaderOffset)
            guard lh >= 0, lh + 30 <= bytes.count,
                  bytes[lh] == 0x50, bytes[lh + 1] == 0x4B,
                  bytes[lh + 2] == 0x03, bytes[lh + 3] == 0x04 else { continue }
            let localNameLen = Int(readUInt16(bytes, at: lh + 26))
            let localExtraLen = Int(readUInt16(bytes, at: lh + 28))
            let dataStart = lh + 30 + localNameLen + localExtraLen
            let compInt = Int(min(compressedSize, UInt64(bytes.count)))
            let dataEnd = dataStart + compInt
            guard dataStart >= 0, dataEnd <= bytes.count else { continue }

            guard let payload = decodeEntry(
                bytes: bytes,
                method: method,
                offset: dataStart,
                compressedLength: compInt,
                expectedSize: Int(min(uncompressedSize, 128 * 1024 * 1024))
            ) else {
                // Skip unreadable/obfuscated individual assets instead of aborting the whole book.
                continue
            }

            try? fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? payload.write(to: targetURL, options: .atomic)) != nil {
                extracted += 1
            }
        }
        return extracted
    }

    private static func extractViaLocalHeaders(bytes: [UInt8], resolvedDest: URL, destPrefix: String) -> Int {
        let fm = FileManager.default
        var cursor = 0
        var extracted = 0
        while cursor + 30 <= bytes.count {
            guard bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
                  bytes[cursor + 2] == 0x03, bytes[cursor + 3] == 0x04 else {
                cursor += 1
                continue
            }
            let flags = readUInt16(bytes, at: cursor + 6)
            let method = readUInt16(bytes, at: cursor + 8)
            let compSize = Int(readUInt32(bytes, at: cursor + 18))
            let uncompSize = Int(readUInt32(bytes, at: cursor + 22))
            let nameLen = Int(readUInt16(bytes, at: cursor + 26))
            let extraLen = Int(readUInt16(bytes, at: cursor + 28))
            let nameStart = cursor + 30
            let dataStart = nameStart + nameLen + extraLen
            guard dataStart <= bytes.count else { break }

            // If bit 3 (data descriptor) is set and compSize == 0, locate next PK signature.
            let actualCompSize: Int
            if (flags & 0x0008) != 0 && compSize == 0 {
                var scan = dataStart
                while scan + 4 <= bytes.count {
                    if bytes[scan] == 0x50, bytes[scan + 1] == 0x4B,
                       ((bytes[scan + 2] == 0x07 && bytes[scan + 3] == 0x08) ||
                        (bytes[scan + 2] == 0x03 && bytes[scan + 3] == 0x04) ||
                        (bytes[scan + 2] == 0x01 && bytes[scan + 3] == 0x02)) {
                        break
                    }
                    scan += 1
                }
                actualCompSize = max(0, scan - dataStart)
            } else {
                actualCompSize = compSize
            }
            let dataEnd = dataStart + actualCompSize
            guard dataEnd <= bytes.count else { break }

            if let cleanName = sanitizeEntryName(bytes[nameStart..<(nameStart + nameLen)]) {
                let targetURL = resolvedDest.appendingPathComponent(cleanName).standardizedFileURL
                if targetURL.path.hasPrefix(destPrefix),
                   let payload = decodeEntry(bytes: bytes, method: method, offset: dataStart, compressedLength: actualCompSize, expectedSize: uncompSize) {
                    try? fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? payload.write(to: targetURL, options: .atomic)) != nil {
                        extracted += 1
                    }
                }
            }
            cursor = dataEnd
        }
        return extracted
    }

    private static func sanitizeEntryName(_ slice: ArraySlice<UInt8>) -> String? {
        guard var name = String(bytes: slice, encoding: .utf8)
            ?? String(bytes: slice, encoding: .isoLatin1)
            ?? String(bytes: slice, encoding: .macOSRoman) else { return nil }
        name = name.replacingOccurrences(of: "\\", with: "/")
        while name.hasPrefix("./") { name.removeFirst(2) }
        while name.hasPrefix("/") { name.removeFirst() }
        guard !name.isEmpty, !name.hasSuffix("/") else { return nil }
        if name.contains("../") || name == ".." { return nil }
        return name
    }

    private static func parseZip64Extra(
        bytes: [UInt8],
        start: Int,
        end: Int,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localHeaderOffset: inout UInt64
    ) {
        var pos = start
        while pos + 4 <= end {
            let headerID = readUInt16(bytes, at: pos)
            let size = Int(readUInt16(bytes, at: pos + 2))
            pos += 4
            guard pos + size <= end else { break }
            if headerID == 0x0001 {
                var fieldPos = pos
                if uncompressedSize == 0xFFFFFFFF && fieldPos + 8 <= pos + size {
                    uncompressedSize = readUInt64(bytes, at: fieldPos)
                    fieldPos += 8
                }
                if compressedSize == 0xFFFFFFFF && fieldPos + 8 <= pos + size {
                    compressedSize = readUInt64(bytes, at: fieldPos)
                    fieldPos += 8
                }
                if localHeaderOffset == 0xFFFFFFFF && fieldPos + 8 <= pos + size {
                    localHeaderOffset = readUInt64(bytes, at: fieldPos)
                }
                return
            }
            pos += size
        }
    }

    private static func decodeEntry(bytes: [UInt8], method: UInt16, offset: Int, compressedLength: Int, expectedSize: Int) -> Data? {
        if method == 0 {
            return Data(bytes[offset..<(offset + compressedLength)])
        }
        if method == 8 {
            if compressedLength == 0 || expectedSize == 0 && compressedLength <= 2 {
                return Data()
            }
            if let decoded = try? inflateRawDeflate(bytes: bytes, offset: offset, length: compressedLength, expectedSize: expectedSize) {
                return decoded
            }
            // Secondary fallback using Foundation's NSData decompression API
            let raw = Data(bytes[offset..<(offset + compressedLength)])
            if let nsDecoded = try? (raw as NSData).decompressed(using: .zlib) {
                return nsDecoded as Data
            }
        }
        return nil
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(readUInt32(bytes, at: offset)) | (UInt64(readUInt32(bytes, at: offset + 4)) << 32)
    }

    private static func inflateRawDeflate(bytes: [UInt8], offset: Int, length: Int, expectedSize: Int) throws -> Data {
        guard length > 0 else { return Data() }
        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyDst.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )

        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else { throw MobileEPUBError.invalidArchive }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(min(32 * 1024 * 1024, max(expectedSize, length * 2)))
        let chunkSize = 65_536
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }

        let finalStatus: compression_status = bytes.withUnsafeBufferPointer { srcPtr in
            guard let base = srcPtr.baseAddress else { return COMPRESSION_STATUS_ERROR }
            stream.src_ptr = base.advanced(by: offset)
            stream.src_size = length

            var status = COMPRESSION_STATUS_OK
            var iterations = 0
            while status == COMPRESSION_STATUS_OK && iterations < 10_000 {
                iterations += 1
                stream.dst_ptr = buffer
                stream.dst_size = chunkSize
                let flags: Int32 = stream.src_size == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                status = compression_stream_process(&stream, flags)
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if status == COMPRESSION_STATUS_OK && produced == 0 && stream.src_size == 0 && flags != 0 {
                    break
                }
            }
            return status
        }

        if finalStatus == COMPRESSION_STATUS_END || (!output.isEmpty && expectedSize > 0 && output.count == expectedSize) {
            return output
        }
        throw MobileEPUBError.invalidArchive
    }
}
#endif
