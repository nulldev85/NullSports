import Foundation
import SwiftUI

// MARK: - Silo eBook Domain Models

/// A readable ebook file attached to a Silo ebook item (EPUB, PDF, or Kindle auto-converted to EPUB).
struct SiloEbookFile: Identifiable, Codable, Hashable, Sendable {
    let fileID: String
    let fileName: String?
    let container: String
    let fileSize: Int64

    var id: String { fileID }

    var normalizedFormat: String {
        let lower = container.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lower.isEmpty { return lower }
        if let ext = fileName.map({ URL(fileURLWithPath: $0).pathExtension.lowercased() }), !ext.isEmpty {
            return ext
        }
        return "epub"
    }

    var isPDF: Bool { normalizedFormat == "pdf" }

    var displayFormat: String {
        switch normalizedFormat {
        case "epub": "EPUB"
        case "pdf": "PDF"
        case "mobi", "azw", "azw3": "EPUB (Kindle)"
        case "cbz", "cbr": normalizedFormat.uppercased()
        case "fb2": "FB2"
        default: normalizedFormat.uppercased()
        }
    }

    var formattedSize: String? {
        guard fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

/// Companion format (e.g. linked Audiobook) returned in Silo's `work_formats`.
struct SiloEbookWorkFormat: Identifiable, Codable, Hashable, Sendable {
    let type: String
    let contentID: String
    let libraryID: String?

    var id: String { "\(type):\(contentID)" }
    var isAudiobook: Bool { type.lowercased() == "audiobook" }
}

/// Reading progress synced with `/api/v2/ebooks/{content_id}/progress`.
struct SiloEbookProgress: Codable, Hashable, Sendable {
    let contentID: String
    let fileID: String
    /// Client location string (e.g. `ch:3:0.42`, `pdf:42`, or EPUB CFI).
    let location: String
    /// Overall reading completion fraction `0.0...1.0`.
    let progress: Double
    let updatedAt: Date

    var clampedProgress: Double {
        guard progress.isFinite else { return 0 }
        return min(1, max(0, progress))
    }

    /// Parses our chapter-and-fraction location token `ch:<spineIndex>:<fraction>` (or legacy `pdf:<pageIndex>`).
    var parsedChapterLocation: (spineIndex: Int, fraction: Double)? {
        guard location.hasPrefix("ch:") else { return nil }
        let parts = location.split(separator: ":")
        guard parts.count >= 3,
              let idx = Int(parts[1]),
              let frac = Double(parts[2]),
              idx >= 0, frac.isFinite else { return nil }
        return (idx, min(1, max(0, frac)))
    }

    var parsedPDFPageIndex: Int? {
        guard location.hasPrefix("pdf:") else { return nil }
        let raw = location.dropFirst(4)
        guard let page = Int(raw), page >= 0 else { return nil }
        return page
    }

    static func chapterLocation(spineIndex: Int, fraction: Double) -> String {
        let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
        return String(format: "ch:%d:%.4f", max(0, spineIndex), clamped)
    }

    static func pdfLocation(pageIndex: Int) -> String {
        "pdf:\(max(0, pageIndex))"
    }
}

/// Complete metadata + files + progress for a Silo eBook detail screen and reader.
struct SiloEbookDetail: Codable, Hashable, Sendable {
    let contentID: String
    let title: String
    let overview: String?
    let year: Int?
    let genres: [String]
    let publisher: String?
    let posterURL: URL?
    let backdropURL: URL?
    let authors: [SiloAudiobookPerson]
    let series: SiloAudiobookSeries?
    let alsoByAuthor: [SiloAudiobookRelatedBook]
    let similar: [SiloAudiobookRelatedBook]
    let files: [SiloEbookFile]
    let workFormats: [SiloEbookWorkFormat]
    let progress: SiloEbookProgress?
    let isPlayed: Bool
    let isFavorite: Bool
    let inWatchlist: Bool

    var authorLine: String {
        authors.map(\.name).joined(separator: ", ")
    }

    var primaryFile: SiloEbookFile? {
        if let savedID = progress?.fileID,
           let match = files.first(where: { $0.fileID == savedID }) {
            return match
        }
        // Prefer native EPUB, then convertible Kindle/PDF, then first available file.
        if let epub = files.first(where: { $0.normalizedFormat == "epub" }) { return epub }
        if let pdf = files.first(where: { $0.normalizedFormat == "pdf" }) { return pdf }
        return files.first
    }

    var companionAudiobookID: String? {
        workFormats.first(where: \.isAudiobook)?.contentID
    }

    var completionFraction: Double {
        if let progress { return progress.clampedProgress }
        return isPlayed ? 1 : 0
    }
}

// MARK: - Annotations (Highlights, Notes & Bookmarks)

enum SiloEbookAnnotationKind: String, Codable, CaseIterable, Sendable {
    case highlight
    case note
    case bookmark
}

enum SiloEbookHighlightColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case yellow
    case blue
    case green
    case pink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yellow: "Gold"
        case .blue: "Ocean"
        case .green: "Mint"
        case .pink: "Rose"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .yellow: Color(red: 1.00, green: 0.82, blue: 0.28)
        case .blue: Color(red: 0.32, green: 0.68, blue: 1.00)
        case .green: Color(red: 0.30, green: 0.86, blue: 0.54)
        case .pink: Color(red: 1.00, green: 0.44, blue: 0.64)
        }
    }

    var cssRGBA: String {
        switch self {
        case .yellow: "rgba(255, 209, 71, 0.34)"
        case .blue: "rgba(82, 173, 255, 0.32)"
        case .green: "rgba(76, 219, 138, 0.30)"
        case .pink: "rgba(255, 112, 163, 0.32)"
        }
    }

    var cssUnderline: String {
        switch self {
        case .yellow: "rgba(255, 209, 71, 0.85)"
        case .blue: "rgba(82, 173, 255, 0.85)"
        case .green: "rgba(76, 219, 138, 0.85)"
        case .pink: "rgba(255, 112, 163, 0.85)"
        }
    }
}

/// Server-synced bookmark, highlight, or note from `/api/v2/ebooks/{content_id}/annotations`.
struct SiloEbookAnnotation: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let contentID: String
    var kind: SiloEbookAnnotationKind
    var cfiRange: String
    var location: String
    var selectedText: String
    var note: String
    var style: String
    var color: String
    var chapterTitle: String?
    var etag: String?
    let createdAt: Date
    var updatedAt: Date

    var highlightColor: SiloEbookHighlightColor {
        SiloEbookHighlightColor(rawValue: color.lowercased()) ?? .yellow
    }

    var parsedChapterLocation: (spineIndex: Int, fraction: Double)? {
        guard location.hasPrefix("ch:") else { return nil }
        let parts = location.split(separator: ":")
        guard parts.count >= 3,
              let idx = Int(parts[1]),
              let frac = Double(parts[2]),
              idx >= 0, frac.isFinite else { return nil }
        return (idx, min(1, max(0, frac)))
    }

    var parsedPDFPageIndex: Int? {
        guard location.hasPrefix("pdf:") else { return nil }
        guard let page = Int(location.dropFirst(4)), page >= 0 else { return nil }
        return page
    }
}

// MARK: - Reader Typography, Theme & Layout Preferences

enum SiloEbookTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case midnight
    case obsidian
    case dusk
    case sepia
    case paper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .midnight: "Midnight"
        case .obsidian: "Obsidian"
        case .dusk: "Dusk"
        case .sepia: "Sepia"
        case .paper: "Paper"
        }
    }

    var isDark: Bool {
        switch self {
        case .midnight, .obsidian, .dusk: true
        case .sepia, .paper: false
        }
    }

    var backgroundHex: String {
        switch self {
        case .midnight: "#07080B"
        case .obsidian: "#16171C"
        case .dusk: "#1C212B"
        case .sepia: "#F4ECD8"
        case .paper: "#FAF9F5"
        }
    }

    var textHex: String {
        switch self {
        case .midnight: "#E6E8EE"
        case .obsidian: "#E3E5EB"
        case .dusk: "#DCE3F0"
        case .sepia: "#3D3122"
        case .paper: "#1B1C1E"
        }
    }

    var mutedHex: String {
        switch self {
        case .midnight: "#8A909E"
        case .obsidian: "#8F95A3"
        case .dusk: "#8A96AD"
        case .sepia: "#7A6955"
        case .paper: "#666A73"
        }
    }

    var linkHex: String {
        switch self {
        case .midnight, .obsidian, .dusk: "#6CB4FF"
        case .sepia: "#8F4A1E"
        case .paper: "#1A66CC"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .midnight: Color(red: 0.027, green: 0.031, blue: 0.043)
        case .obsidian: Color(red: 0.086, green: 0.090, blue: 0.110)
        case .dusk: Color(red: 0.110, green: 0.129, blue: 0.169)
        case .sepia: Color(red: 0.957, green: 0.925, blue: 0.847)
        case .paper: Color(red: 0.980, green: 0.976, blue: 0.961)
        }
    }

    var foregroundColor: Color {
        switch self {
        case .midnight: Color(red: 0.902, green: 0.910, blue: 0.933)
        case .obsidian: Color(red: 0.890, green: 0.898, blue: 0.922)
        case .dusk: Color(red: 0.863, green: 0.890, blue: 0.941)
        case .sepia: Color(red: 0.239, green: 0.192, blue: 0.133)
        case .paper: Color(red: 0.106, green: 0.110, blue: 0.118)
        }
    }
}

enum SiloEbookFont: String, Codable, CaseIterable, Identifiable, Sendable {
    case iowan
    case georgia
    case palatino
    case newYork
    case systemSans
    case avenir

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iowan: "Iowan"
        case .georgia: "Georgia"
        case .palatino: "Palatino"
        case .newYork: "New York"
        case .systemSans: "San Francisco"
        case .avenir: "Avenir"
        }
    }

    var cssFamily: String {
        switch self {
        case .iowan: "'Iowan Old Style', Georgia, serif"
        case .georgia: "Georgia, serif"
        case .palatino: "Palatino, 'Palatino Linotype', serif"
        case .newYork: "ui-serif, 'New York', Georgia, serif"
        case .systemSans: "-apple-system, BlinkMacSystemFont, sans-serif"
        case .avenir: "'Avenir Next', -apple-system, sans-serif"
        }
    }
}

enum SiloEbookMargins: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case balanced
    case wide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .balanced: "Balanced"
        case .wide: "Wide"
        }
    }

    var horizontalPx: Int {
        switch self {
        case .compact: 18
        case .balanced: 28
        case .wide: 42
        }
    }
}

enum SiloEbookReadingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case paginated
    case scroll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paginated: "Pages"
        case .scroll: "Scroll"
        }
    }

    var symbol: String {
        switch self {
        case .paginated: "book.pages"
        case .scroll: "arrow.up.and.down.text.horizontal"
        }
    }
}

struct SiloEbookReaderSettings: Codable, Equatable, Sendable {
    var theme: SiloEbookTheme = .midnight
    var font: SiloEbookFont = .iowan
    var fontSize: Double = 19
    var lineSpacing: Double = 1.58
    var margins: SiloEbookMargins = .balanced
    var justified: Bool = true
    var readingMode: SiloEbookReadingMode = .paginated
    var keepScreenAwake: Bool = true

    static let storageKey = "Lineup.ebook.readerSettings.v1"

    static func load(defaults: UserDefaults = .standard) -> SiloEbookReaderSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SiloEbookReaderSettings.self, from: data) else {
            return SiloEbookReaderSettings()
        }
        return decoded
    }

    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Local eBook Progress Store (powers instant resume & Continue Reading)

struct SiloLocalEbookProgress: Codable, Identifiable, Hashable, Sendable {
    let profileID: UUID
    let contentID: String
    var fileID: String
    var title: String
    var posterURL: String?
    var location: String
    var progress: Double
    var completed: Bool
    var updatedAt: Date

    var id: String { "\(profileID.uuidString)|\(contentID)" }

    func mediaItem() -> MediaItem {
        let pct = min(100, max(0, progress * 100))
        return MediaItem(
            id: contentID,
            name: title,
            type: "Ebook",
            overview: nil,
            productionYear: nil,
            primaryImageAspectRatio: 2 / 3,
            childCount: nil,
            userData: MediaUserData(
                played: completed,
                isFavorite: nil,
                playedPercentage: completed ? 100 : pct
            ),
            posterURL: posterURL,
            serverID: profileID
        )
    }
}

final class SiloLocalEbookProgressStore: @unchecked Sendable {
    static let shared = SiloLocalEbookProgressStore()
    static let storageKey = "Lineup.ebook.localProgress.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func allEntries() -> [SiloLocalEbookProgress] {
        lock.lock(); defer { lock.unlock() }
        return readLocked()
    }

    func entry(profileID: UUID, contentID: String) -> SiloLocalEbookProgress? {
        lock.lock(); defer { lock.unlock() }
        return readLocked().first { $0.profileID == profileID && $0.contentID == contentID }
    }

    func inProgress(profileID: UUID) -> [SiloLocalEbookProgress] {
        lock.lock(); defer { lock.unlock() }
        return readLocked()
            .filter { $0.profileID == profileID && !$0.completed }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(profileID: UUID,
              contentID: String,
              fileID: String,
              title: String,
              posterURL: String?,
              location: String,
              progress: Double,
              completed: Bool = false,
              now: Date = Date()) {
        let clamped = min(1, max(0, progress.isFinite ? progress : 0))
        let isDone = completed || clamped >= 0.995
        lock.lock(); defer { lock.unlock() }
        var entries = readLocked()
        entries.removeAll { $0.profileID == profileID && $0.contentID == contentID }
        let record = SiloLocalEbookProgress(
            profileID: profileID,
            contentID: contentID,
            fileID: fileID,
            title: title,
            posterURL: posterURL,
            location: location,
            progress: isDone ? 1 : clamped,
            completed: isDone,
            updatedAt: now
        )
        entries.insert(record, at: 0)
        if entries.count > 120 { entries = Array(entries.prefix(120)) }
        writeLocked(entries)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .lineupEbookProgressDidSync, object: contentID)
        }
    }

    /// Merges every opened, unfinished eBook into Silo's rows.
    /// When `placeBelowContinueListening` is true (Silo Home), inserts the
    /// "Continue Reading" shelf right underneath "Continue Listening" (or
    /// "Continue Watching" if no audiobooks are active).
    func mergeContinueReading(into rows: [ServerLibraryRow],
                              profileID: UUID,
                              placeBelowContinueListening: Bool = false) -> [ServerLibraryRow] {
        let local = inProgress(profileID: profileID)
        guard !local.isEmpty else { return rows }
        var result = rows
        var existingByID: [String: MediaItem] = [:]
        for row in rows {
            for item in row.items where existingByID[item.id] == nil {
                existingByID[item.id] = item
            }
        }
        let localItems: [MediaItem] = local.map { entry in
            let pct = min(100, max(0, entry.progress * 100))
            if let match = existingByID[entry.contentID] {
                return MediaItem(
                    id: match.id,
                    name: match.name,
                    type: match.type,
                    overview: match.overview,
                    productionYear: match.productionYear,
                    primaryImageAspectRatio: match.primaryImageAspectRatio,
                    childCount: match.childCount,
                    genres: match.genres,
                    userData: MediaUserData(
                        played: entry.completed,
                        isFavorite: match.userData?.isFavorite,
                        playedPercentage: entry.completed ? 100 : max(1, pct)
                    ),
                    posterURL: match.posterURL ?? entry.posterURL,
                    backdropURL: match.backdropURL,
                    serverID: match.serverID ?? profileID
                )
            }
            return entry.mediaItem()
        }
        if let idx = result.firstIndex(where: { row in
            let lower = row.title.lowercased()
            return lower.contains("continue reading")
                || lower.contains("currently reading")
                || lower.contains("reading now")
                || (row.id.lowercased().contains("ebook") && lower.contains("continue"))
        }) {
            var merged = localItems
            let seen = Set(merged.map(\.id))
            merged += result[idx].items.filter { !seen.contains($0.id) }
            result[idx].items = merged
            result[idx].total = merged.count
        } else {
            let newRow = ServerLibraryRow(
                id: "ebook-continue-reading",
                title: "Continue Reading",
                items: localItems,
                total: localItems.count
            )
            if placeBelowContinueListening {
                if let listenIdx = result.firstIndex(where: {
                    let lower = $0.title.lowercased()
                    return lower.contains("continue listening") || lower.contains("now listening")
                }) {
                    result.insert(newRow, at: listenIdx + 1)
                } else if let watchIdx = result.firstIndex(where: {
                    let lower = $0.title.lowercased()
                    return lower.contains("continue watching") || lower.contains("next up")
                }) {
                    result.insert(newRow, at: watchIdx + 1)
                } else {
                    result.insert(newRow, at: 0)
                }
            } else {
                result.insert(newRow, at: 0)
            }
        }
        return result
    }

    func resolvedProgress(profileID: UUID, contentID: String, server: SiloEbookProgress?) -> SiloEbookProgress? {
        let local = entry(profileID: profileID, contentID: contentID)
        switch (local, server) {
        case (nil, nil): return nil
        case (nil, let s?): return s
        case (let l?, nil):
            return SiloEbookProgress(
                contentID: l.contentID,
                fileID: l.fileID,
                location: l.location,
                progress: l.progress,
                updatedAt: l.updatedAt
            )
        case (let l?, let s?):
            if l.updatedAt >= s.updatedAt {
                return SiloEbookProgress(
                    contentID: l.contentID,
                    fileID: l.fileID,
                    location: l.location,
                    progress: l.progress,
                    updatedAt: l.updatedAt
                )
            }
            return s
        }
    }

    private func readLocked() -> [SiloLocalEbookProgress] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([SiloLocalEbookProgress].self, from: data) else {
            return []
        }
        return decoded
    }

    private func writeLocked(_ entries: [SiloLocalEbookProgress]) {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Local eBook File Cache

enum SiloEbookCache {
    static var rootDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SiloEbooks", isDirectory: true)
    }

    static func safeKey(contentID: String, fileID: String) -> String {
        let raw = "\(contentID)_\(fileID)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    static func cachedFileURL(contentID: String, fileID: String, ext: String) -> URL {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
        let finalExt = cleanExt.isEmpty ? "epub" : cleanExt
        return rootDirectory
            .appendingPathComponent("files", isDirectory: true)
            .appendingPathComponent("\(safeKey(contentID: contentID, fileID: fileID)).\(finalExt)")
    }

    static func existingCachedFile(contentID: String, fileID: String) -> (url: URL, ext: String)? {
        let dir = rootDirectory.appendingPathComponent("files", isDirectory: true)
        let prefix = safeKey(contentID: contentID, fileID: fileID) + "."
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        for name in names where name.hasPrefix(prefix) {
            let url = dir.appendingPathComponent(name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 64 {
                return (url, url.pathExtension.lowercased())
            }
        }
        return nil
    }

    static func extractedEPUBDirectory(contentID: String, fileID: String) -> URL {
        rootDirectory
            .appendingPathComponent("extracted", isDirectory: true)
            .appendingPathComponent(safeKey(contentID: contentID, fileID: fileID), isDirectory: true)
    }

    static func invalidate(contentID: String, fileID: String) {
        let fm = FileManager.default
        if let existing = existingCachedFile(contentID: contentID, fileID: fileID) {
            try? fm.removeItem(at: existing.url)
        }
        let extracted = extractedEPUBDirectory(contentID: contentID, fileID: fileID)
        try? fm.removeItem(at: extracted)
    }
}

extension Notification.Name {
    static let lineupEbookProgressDidSync = Notification.Name("Lineup.ebookProgressDidSync")
}
