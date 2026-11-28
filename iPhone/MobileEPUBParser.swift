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
    case missingContainer
    case missingOPF
    case emptySpine

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "This book archive could not be unpacked."
        case .missingContainer: "This EPUB is missing its container manifest."
        case .missingOPF: "This EPUB is missing its package metadata."
        case .emptySpine: "No readable chapters were found in this EPUB."
        }
    }
}

enum MobileEPUBParser {
    /// Unpacks an EPUB archive into `destination` (skipping extraction if already unpacked)
    /// and parses its OPF manifest, spine, and NCX / EPUB3 Nav table of contents.
    static func parse(epubURL: URL, extractTo destination: URL) throws -> MobileEPUBBook {
        let fm = FileManager.default
        let marker = destination.appendingPathComponent(".lineup_unpacked")
        if !fm.fileExists(atPath: marker.path) {
            try? fm.removeItem(at: destination)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let data = try Data(contentsOf: epubURL)
            try ZIPExtractor.extract(data: data, to: destination)
            try Data("ok".utf8).write(to: marker, options: .atomic)
        }

        // 1. Parse META-INF/container.xml to locate the OPF file.
        let containerURL = destination.appendingPathComponent("META-INF/container.xml")
        let opfRelativePath: String
        if let containerData = try? Data(contentsOf: containerURL),
           let parsed = ContainerXMLDelegate.parse(containerData) {
            opfRelativePath = parsed
        } else if let fallback = findFirstFile(withExtension: "opf", under: destination) {
            opfRelativePath = fallback.path.replacingOccurrences(of: destination.path + "/", with: "")
        } else {
            throw MobileEPUBError.missingContainer
        }

        let opfURL = destination.appendingPathComponent(opfRelativePath).standardizedFileURL
        guard let opfData = try? Data(contentsOf: opfURL),
              let opf = OPFXMLDelegate.parse(opfData) else {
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
        for case let url as URL in enumerator where url.pathExtension.lowercased() == ext {
            return url
        }
        return nil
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

// MARK: - Native Pure-Swift ZIP Extractor (using system zlib)

enum ZIPExtractor {
    static func extract(data: Data, to destination: URL) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw MobileEPUBError.invalidArchive }

        // Locate End of Central Directory (EOCD) signature 0x06054b50 from the tail.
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

        let entryCount = Int(readUInt16(bytes, at: eocd + 10))
        let cdOffset = Int(readUInt32(bytes, at: eocd + 16))
        guard cdOffset >= 0, cdOffset < bytes.count else { throw MobileEPUBError.invalidArchive }

        let fm = FileManager.default
        let destStandardPath = destination.standardizedFileURL.path
        var cursor = cdOffset

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count else { break }
            guard bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
                  bytes[cursor + 2] == 0x01, bytes[cursor + 3] == 0x02 else { break }

            let method = readUInt16(bytes, at: cursor + 10)
            let compressedSize = Int(readUInt32(bytes, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16(bytes, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= bytes.count else { break }
            let nameBytes = bytes[nameStart..<(nameStart + nameLen)]
            cursor = nameStart + nameLen + extraLen + commentLen

            guard let entryName = String(bytes: nameBytes, encoding: .utf8),
                  !entryName.isEmpty,
                  !entryName.hasSuffix("/") else { continue }

            // Guard against path traversal (`../`) outside destination.
            let targetURL = destination.appendingPathComponent(entryName).standardizedFileURL
            guard targetURL.path.hasPrefix(destStandardPath + "/") else { continue }

            // Read local file header to locate compressed payload.
            guard localHeaderOffset + 30 <= bytes.count,
                  bytes[localHeaderOffset] == 0x50, bytes[localHeaderOffset + 1] == 0x4B,
                  bytes[localHeaderOffset + 2] == 0x03, bytes[localHeaderOffset + 3] == 0x04 else { continue }
            let localNameLen = Int(readUInt16(bytes, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(bytes, at: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataStart >= 0, dataEnd <= bytes.count else { continue }

            let payload: Data
            if method == 0 {
                payload = Data(bytes[dataStart..<dataEnd])
            } else if method == 8 {
                payload = try inflateRawDeflate(bytes: bytes, offset: dataStart, length: compressedSize, expectedSize: uncompressedSize)
            } else {
                continue
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: targetURL, options: .atomic)
        }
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

    private static func inflateRawDeflate(bytes: [UInt8], offset: Int, length: Int, expectedSize: Int) throws -> Data {
        guard length > 0 else { return Data() }
        // Apple's COMPRESSION_ZLIB implements raw RFC 1951 DEFLATE — the exact
        // format stored in ZIP method 8 entries — and auto-links with no extra flags.
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1),
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        let dummyDst = stream.dst_ptr
        defer { dummyDst.deallocate() }

        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else { throw MobileEPUBError.invalidArchive }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(max(expectedSize, length * 2))
        let chunkSize = 32_768
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }

        let finalStatus: compression_status = bytes.withUnsafeBufferPointer { srcPtr in
            guard let base = srcPtr.baseAddress else { return COMPRESSION_STATUS_ERROR }
            stream.src_ptr = base.advanced(by: offset)
            stream.src_size = length

            var status = COMPRESSION_STATUS_OK
            while status == COMPRESSION_STATUS_OK {
                stream.dst_ptr = buffer
                stream.dst_size = chunkSize
                status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
            }
            return status
        }

        guard finalStatus == COMPRESSION_STATUS_END else {
            throw MobileEPUBError.invalidArchive
        }
        return output
    }
}
#endif
