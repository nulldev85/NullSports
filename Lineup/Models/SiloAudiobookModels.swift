import Foundation

/// How a Silo audiobook library can be grouped for browsing.
enum SiloAudiobookGroupBy: String, CaseIterable, Identifiable, Hashable, Sendable {
    case author
    case narrator
    case series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .author: "Authors"
        case .narrator: "Narrators"
        case .series: "Series"
        }
    }

    var singularTitle: String {
        switch self {
        case .author: "Author"
        case .narrator: "Narrator"
        case .series: "Series"
        }
    }

    var symbol: String {
        switch self {
        case .author: "person.2"
        case .narrator: "mic"
        case .series: "books.vertical"
        }
    }
}

/// One author, narrator, or series card from `/api/v2/catalog/audiobook-groups`.
struct SiloAudiobookGroup: Identifiable, Hashable, Sendable {
    let groupBy: SiloAudiobookGroupBy
    let name: String
    let itemCount: Int
    let totalDurationSeconds: Double
    let inProgressCount: Int
    let finishedCount: Int
    let posterURLs: [URL]

    var id: String { "\(groupBy.rawValue):\(name)" }
}

/// An author or narrator credited on an audiobook.
struct SiloAudiobookPerson: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let photoURL: URL?
}

/// Another audiobook referenced from a book's series, author, or similar rail.
struct SiloAudiobookRelatedBook: Identifiable, Codable, Hashable, Sendable {
    let contentID: String
    let title: String
    let year: Int?
    let seriesIndex: Int?
    let posterURL: URL?

    var id: String { contentID }

    func mediaItem(serverID: UUID?) -> MediaItem {
        MediaItem(
            id: contentID,
            name: title,
            type: "Audiobook",
            overview: nil,
            productionYear: year,
            primaryImageAspectRatio: 1.0,
            childCount: nil,
            indexNumber: seriesIndex,
            posterURL: posterURL?.absoluteString,
            serverID: serverID
        )
    }
}

/// The series an audiobook belongs to, with its books in reading order.
struct SiloAudiobookSeries: Codable, Hashable, Sendable {
    let name: String
    let entries: [SiloAudiobookRelatedBook]
}

/// An alternate narration edition of the same audiobook work.
struct SiloAudiobookNarration: Identifiable, Codable, Hashable, Sendable {
    let contentID: String
    let title: String
    let narrators: [String]
    let year: Int?

    var id: String { contentID }

    func mediaItem(serverID: UUID?) -> MediaItem {
        MediaItem(
            id: contentID,
            name: title,
            type: "Audiobook",
            overview: nil,
            productionYear: year,
            primaryImageAspectRatio: 1.0,
            childCount: nil,
            serverID: serverID
        )
    }
}

/// One chapter mapped onto the audiobook's global (stitched) timeline.
struct SiloAudiobookChapter: Identifiable, Codable, Hashable, Sendable {
    let index: Int
    let title: String
    let startSeconds: Double
    let endSeconds: Double
    let source: String
    let partIndex: Int
    let fileID: String

    var id: String { "\(index):\(fileID):\(Int(startSeconds))" }
    var durationSeconds: Double { max(0, endSeconds - startSeconds) }
}

/// One playable audio file inside a single-file or multi-part audiobook.
struct SiloAudiobookPart: Identifiable, Codable, Hashable, Sendable {
    let index: Int
    let fileID: String
    let fileName: String?
    let container: String
    let codecAudio: String
    let bitrate: Int64
    let fileSize: Int64
    let durationSeconds: Double
    let startOffsetSeconds: Double
    let endOffsetSeconds: Double
    let rawChapters: [RawChapter]

    var id: String { "\(index):\(fileID)" }

    struct RawChapter: Codable, Hashable, Sendable {
        let index: Int
        let title: String
        let startSeconds: Double
        let endSeconds: Double
        let source: String
    }
}

/// Everything needed to display an audiobook's detail view and play it natively.
struct SiloAudiobookDetail: Codable, Hashable, Sendable {
    let contentID: String
    let title: String
    let overview: String?
    let year: Int?
    let genres: [String]
    let publisher: String?
    let posterURL: URL?
    let backdropURL: URL?
    let authors: [SiloAudiobookPerson]
    let narrators: [SiloAudiobookPerson]
    let series: SiloAudiobookSeries?
    let otherNarrations: [SiloAudiobookNarration]
    let alsoByAuthor: [SiloAudiobookRelatedBook]
    let similar: [SiloAudiobookRelatedBook]
    let parts: [SiloAudiobookPart]
    let chapters: [SiloAudiobookChapter]
    let totalDurationSeconds: Double
    let resumePositionSeconds: Double
    let isPlayed: Bool
    let isFavorite: Bool
    let inWatchlist: Bool

    var isMultiPart: Bool { parts.count > 1 }

    var authorLine: String {
        authors.map(\.name).joined(separator: ", ")
    }

    var narratorLine: String {
        narrators.map(\.name).joined(separator: ", ")
    }

    var formatSummary: String? {
        guard let first = parts.first else { return nil }
        let ext = first.container.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let codec = first.codecAudio.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let format = !ext.isEmpty ? ext : codec
        var pieces: [String] = []
        if !format.isEmpty { pieces.append(format) }
        if parts.count > 1 { pieces.append("\(parts.count) Parts") }
        if !chapters.isEmpty { pieces.append("\(chapters.count) Chapters") }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    var completionFraction: Double {
        guard totalDurationSeconds > 0 else { return 0 }
        if isPlayed && resumePositionSeconds <= 0 { return 1 }
        return min(1, max(0, resumePositionSeconds / totalDurationSeconds))
    }
}

/// A user-saved bookmark inside an audiobook, persisted locally per book.
struct SiloAudiobookBookmark: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let contentID: String
    let positionSeconds: Double
    let chapterTitle: String?
    var note: String
    let createdAt: Date

    init(id: UUID = UUID(), contentID: String, positionSeconds: Double,
         chapterTitle: String?, note: String = "", createdAt: Date = Date()) {
        self.id = id
        self.contentID = contentID
        self.positionSeconds = positionSeconds
        self.chapterTitle = chapterTitle
        self.note = note
        self.createdAt = createdAt
    }
}

/// Locally persisted audiobook listening progress per Silo server profile.
///
/// Silo's server enforces a default 5% `min_resume_threshold` on `/api/v2/sync/progress`
/// (which on a 15-hour audiobook discards the first 45 minutes of listening!).
/// Keeping a lightweight local progress table alongside Silo sync guarantees
/// every started audiobook is tracked from second 1 and stays in Continue Listening
/// simultaneously, while seamlessly merging with Silo's cross-device progress.
struct SiloLocalAudiobookProgress: Codable, Identifiable, Hashable, Sendable {
    let profileID: UUID
    let contentID: String
    var title: String
    var posterURL: String?
    var positionSeconds: Double
    var durationSeconds: Double
    var completed: Bool
    var updatedAt: Date

    var id: String { "\(profileID.uuidString)|\(contentID)" }

    func mediaItem() -> MediaItem {
        let pct = SiloTitle.fraction(positionSeconds, duration: durationSeconds)
        return MediaItem(
            id: contentID,
            name: title,
            type: "Audiobook",
            overview: nil,
            productionYear: nil,
            primaryImageAspectRatio: 1.0,
            childCount: nil,
            runTimeTicks: SiloTitle.ticks(durationSeconds > 0 ? durationSeconds : nil),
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

/// Persists local audiobook listening progress in `UserDefaults` so multiple
/// audiobooks remain in Continue Listening even below Silo's 5% server floor.
final class SiloLocalAudiobookProgressStore: @unchecked Sendable {
    static let shared = SiloLocalAudiobookProgressStore()
    static let storageKey = "Lineup.audiobook.localProgress.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func allEntries() -> [SiloLocalAudiobookProgress] {
        lock.lock(); defer { lock.unlock() }
        return readLocked()
    }

    func entry(profileID: UUID, contentID: String) -> SiloLocalAudiobookProgress? {
        lock.lock(); defer { lock.unlock() }
        return readLocked().first { $0.profileID == profileID && $0.contentID == contentID }
    }

    func save(profileID: UUID,
              contentID: String,
              title: String,
              posterURL: String?,
              positionSeconds: Double,
              durationSeconds: Double,
              completed: Bool = false,
              now: Date = Date()) {
        let safePos = max(0, positionSeconds.isFinite ? positionSeconds : 0)
        let safeDur = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        lock.lock(); defer { lock.unlock() }
        var entries = readLocked()
        entries.removeAll { $0.profileID == profileID && $0.contentID == contentID }
        let record = SiloLocalAudiobookProgress(
            profileID: profileID,
            contentID: contentID,
            title: title,
            posterURL: posterURL,
            positionSeconds: completed ? 0 : safePos,
            durationSeconds: safeDur,
            completed: completed,
            updatedAt: now
        )
        entries.insert(record, at: 0)
        if entries.count > 120 { entries = Array(entries.prefix(120)) }
        writeLocked(entries)
    }

    func markCompleted(profileID: UUID, contentID: String, completed: Bool, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var entries = readLocked()
        if let idx = entries.firstIndex(where: { $0.profileID == profileID && $0.contentID == contentID }) {
            entries[idx].completed = completed
            if completed { entries[idx].positionSeconds = 0 }
            entries[idx].updatedAt = now
            writeLocked(entries)
        }
    }

    /// Resolves the best resume position between Silo's server progress and
    /// Lineup's local record (e.g. when Silo discarded sub-5% listening).
    func resolvedResumePosition(profileID: UUID,
                                contentID: String,
                                serverPosition: Double,
                                serverCompleted: Bool) -> Double {
        let safeServer = (serverPosition.isFinite && serverPosition > 0) ? serverPosition : 0
        guard let local = entry(profileID: profileID, contentID: contentID) else {
            return safeServer
        }
        if local.completed && safeServer <= 0 { return 0 }
        if serverCompleted && local.positionSeconds <= 0 { return 0 }
        // If Silo has no saved resume (below Silo's 5% floor), always restore our local position.
        if safeServer <= 0 { return local.positionSeconds }
        // If both exist, prefer local when recently updated on this device, otherwise the server's.
        if abs(local.updatedAt.timeIntervalSinceNow) < 3600 {
            return max(local.positionSeconds, safeServer)
        }
        return safeServer
    }

    /// All locally tracked in-progress audiobooks for `profileID`, newest first.
    func inProgressItems(for profileID: UUID) -> [MediaItem] {
        lock.lock(); defer { lock.unlock() }
        return readLocked()
            .filter { $0.profileID == profileID && !$0.completed && $0.positionSeconds > 0 }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { $0.mediaItem() }
    }

    /// Merges locally tracked in-progress audiobooks into a Silo audiobook library's
    /// Recommended rows so every started book appears in Continue Listening simultaneously.
    func mergeContinueListening(into rows: [ServerLibraryRow], profileID: UUID) -> [ServerLibraryRow] {
        let localItems = inProgressItems(for: profileID)
        guard !localItems.isEmpty else { return rows }
        var updatedRows = rows
        if let idx = updatedRows.firstIndex(where: {
            let lower = $0.title.lowercased()
            return lower.contains("listening")
        }) {
            var merged: [MediaItem] = []
            var seen: Set<String> = []
            // Local items are ordered newest-first; keep server metadata/poster if available.
            let serverByID = Dictionary(updatedRows[idx].items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for local in localItems where seen.insert(local.id).inserted {
                if let serverItem = serverByID[local.id] {
                    // Preserve server artwork/year while using the richer progress percentage.
                    let pct = max(local.userData?.playedPercentage ?? 0, serverItem.userData?.playedPercentage ?? 0)
                    let combined = MediaItem(
                        id: serverItem.id,
                        name: serverItem.name,
                        type: "Audiobook",
                        overview: serverItem.overview,
                        productionYear: serverItem.productionYear,
                        primaryImageAspectRatio: 1.0,
                        childCount: serverItem.childCount,
                        genres: serverItem.genres,
                        runTimeTicks: serverItem.runTimeTicks ?? local.runTimeTicks,
                        userData: MediaUserData(
                            played: false,
                            isFavorite: serverItem.userData?.isFavorite,
                            playedPercentage: pct > 0 ? pct : nil
                        ),
                        posterURL: serverItem.posterURL ?? local.posterURL,
                        backdropURL: serverItem.backdropURL,
                        logoArtworkURL: serverItem.logoArtworkURL,
                        serverID: profileID
                    )
                    merged.append(combined)
                } else {
                    merged.append(local)
                }
            }
            for item in updatedRows[idx].items where seen.insert(item.id).inserted {
                merged.append(item)
            }
            updatedRows[idx].items = merged
            updatedRows[idx].total = merged.count
        } else {
            let insertAt = updatedRows.firstIndex(where: { $0.title.lowercased().contains("continue watching") })
                .map { $0 + 1 } ?? 0
            updatedRows.insert(
                ServerLibraryRow(id: "audiobook-continue-listening", title: "Continue Listening",
                                 items: localItems, total: localItems.count),
                at: insertAt
            )
        }
        return updatedRows
    }

    private func readLocked() -> [SiloLocalAudiobookProgress] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([SiloLocalAudiobookProgress].self, from: data) else {
            return []
        }
        return decoded
    }

    private func writeLocked(_ entries: [SiloLocalAudiobookProgress]) {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Pure timeline math for single-file and multi-part audiobooks:
/// stitches per-file durations, flattens embedded chapters (or synthesizes
/// part chapters when files carry no embedded chapters), maps global book time
/// to local part offsets, and computes smart rewind on resume.
enum SiloAudiobookTimeline {
    struct InputFile: Sendable {
        let fileID: String
        let fileName: String?
        let container: String
        let codecAudio: String
        let bitrate: Int64
        let fileSize: Int64
        let durationSeconds: Double
        let partIndex: Int?
        let chapters: [SiloAudiobookPart.RawChapter]
    }

    struct Built: Sendable {
        let parts: [SiloAudiobookPart]
        let chapters: [SiloAudiobookChapter]
        let totalDurationSeconds: Double
    }

    static func build(from files: [InputFile], fallbackDurationSeconds: Double = 0) -> Built {
        let ordered = files.enumerated().sorted { lhs, rhs in
            let leftPart = lhs.element.partIndex ?? Int.max
            let rightPart = rhs.element.partIndex ?? Int.max
            if leftPart != rightPart { return leftPart < rightPart }
            return lhs.offset < rhs.offset
        }.map(\.element)

        var parts: [SiloAudiobookPart] = []
        var offset: Double = 0
        for (idx, file) in ordered.enumerated() {
            let safeDuration = (file.durationSeconds.isFinite && file.durationSeconds > 0) ? file.durationSeconds : 0
            let part = SiloAudiobookPart(
                index: idx,
                fileID: file.fileID,
                fileName: file.fileName,
                container: file.container,
                codecAudio: file.codecAudio,
                bitrate: file.bitrate,
                fileSize: file.fileSize,
                durationSeconds: safeDuration,
                startOffsetSeconds: offset,
                endOffsetSeconds: offset + safeDuration,
                rawChapters: file.chapters
            )
            parts.append(part)
            offset += safeDuration
        }

        let total = offset > 0 ? offset : max(0, fallbackDurationSeconds.isFinite ? fallbackDurationSeconds : 0)

        // Flatten embedded chapters with absolute book offsets.
        var chapters: [SiloAudiobookChapter] = []
        var nextIndex = 0
        for part in parts {
            let sortedRaw = part.rawChapters.sorted {
                if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
                return $0.index < $1.index
            }
            for (rawIdx, chapter) in sortedRaw.enumerated() {
                let start = part.startOffsetSeconds + max(0, chapter.startSeconds.isFinite ? chapter.startSeconds : 0)
                let rawEnd: Double
                if chapter.endSeconds.isFinite, chapter.endSeconds > chapter.startSeconds {
                    rawEnd = part.startOffsetSeconds + chapter.endSeconds
                } else if rawIdx + 1 < sortedRaw.count {
                    rawEnd = part.startOffsetSeconds + max(chapter.startSeconds, sortedRaw[rawIdx + 1].startSeconds)
                } else if part.endOffsetSeconds > start {
                    rawEnd = part.endOffsetSeconds
                } else {
                    rawEnd = start + 1
                }
                let cleanedTitle = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = cleanedTitle.isEmpty ? "Chapter \(nextIndex + 1)" : cleanedTitle
                chapters.append(SiloAudiobookChapter(
                    index: nextIndex,
                    title: title,
                    startSeconds: start,
                    endSeconds: max(start + 1, rawEnd),
                    source: chapter.source.isEmpty ? "embedded" : chapter.source,
                    partIndex: part.index,
                    fileID: part.fileID
                ))
                nextIndex += 1
            }
        }

        // If a multi-part audiobook has no embedded chapter markers, synthesize
        // clean chapter entries from each part file so navigation always works.
        if chapters.isEmpty, parts.count > 1 {
            for part in parts {
                let label = cleanPartTitle(fileName: part.fileName, partNumber: part.index + 1)
                let end = part.endOffsetSeconds > part.startOffsetSeconds
                    ? part.endOffsetSeconds
                    : part.startOffsetSeconds + 1
                chapters.append(SiloAudiobookChapter(
                    index: part.index,
                    title: label,
                    startSeconds: part.startOffsetSeconds,
                    endSeconds: end,
                    source: "part",
                    partIndex: part.index,
                    fileID: part.fileID
                ))
            }
        }

        return Built(parts: parts, chapters: chapters, totalDurationSeconds: total)
    }

    static func cleanPartTitle(fileName: String?, partNumber: Int) -> String {
        guard let fileName else { return "Part \(partNumber)" }
        let base = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? "Part \(partNumber)" : base
    }

    static func clampedBookTime(_ seconds: Double, duration: Double) -> Double {
        let safe = (seconds.isFinite && seconds >= 0) ? seconds : 0
        guard duration.isFinite, duration > 0 else { return safe }
        return min(safe, max(0, duration))
    }

    static func partIndex(in parts: [SiloAudiobookPart], at absoluteSeconds: Double) -> Int {
        guard !parts.isEmpty else { return -1 }
        let time = (absoluteSeconds.isFinite && absoluteSeconds >= 0) ? absoluteSeconds : 0
        if let idx = parts.firstIndex(where: { time >= $0.startOffsetSeconds && time < max($0.endOffsetSeconds, $0.startOffsetSeconds + 0.5) }) {
            return idx
        }
        if let last = parts.last, time >= last.endOffsetSeconds {
            return parts.count - 1
        }
        return 0
    }

    static func localTime(in part: SiloAudiobookPart, for absoluteSeconds: Double) -> Double {
        let safe = (absoluteSeconds.isFinite && absoluteSeconds >= 0) ? absoluteSeconds : 0
        let local = max(0, safe - part.startOffsetSeconds)
        guard part.durationSeconds > 0 else { return local }
        return min(local, max(0, part.durationSeconds - 0.5))
    }

    static func absoluteTime(part: SiloAudiobookPart, timelineOffsetSeconds: Double, playerSeconds: Double) -> Double {
        let offset = timelineOffsetSeconds.isFinite ? timelineOffsetSeconds : 0
        let player = (playerSeconds.isFinite && playerSeconds >= 0) ? playerSeconds : 0
        return max(0, part.startOffsetSeconds + offset + player)
    }

    static func chapter(in chapters: [SiloAudiobookChapter], at absoluteSeconds: Double) -> SiloAudiobookChapter? {
        guard !chapters.isEmpty else { return nil }
        let time = (absoluteSeconds.isFinite && absoluteSeconds >= 0) ? absoluteSeconds : 0
        for chapter in chapters.reversed() where time >= chapter.startSeconds - 0.15 {
            return chapter
        }
        return chapters.first
    }

    static func nextChapterStart(in chapters: [SiloAudiobookChapter], after current: SiloAudiobookChapter?) -> Double? {
        guard let current, current.index + 1 < chapters.count else { return nil }
        return chapters[current.index + 1].startSeconds
    }

    /// Standard audiobook "previous chapter" behavior:
    /// if more than `restartThreshold` seconds into the current chapter, restart it;
    /// otherwise jump to the start of the previous chapter.
    static func previousChapterStart(in chapters: [SiloAudiobookChapter],
                                     current: SiloAudiobookChapter?,
                                     currentTime: Double,
                                     restartThreshold: Double = 3.0) -> Double? {
        guard let current else { return nil }
        if currentTime - current.startSeconds > restartThreshold {
            return current.startSeconds
        }
        if current.index > 0 {
            return chapters[current.index - 1].startSeconds
        }
        return current.startSeconds
    }

    /// Gentle smart-rewind duration based on how long playback was paused.
    static func smartRewindSeconds(forPausedDuration pausedSeconds: TimeInterval) -> TimeInterval {
        guard pausedSeconds.isFinite, pausedSeconds >= 10 else { return 0 }
        if pausedSeconds < 60 { return 2 }
        if pausedSeconds < 300 { return 5 }
        if pausedSeconds < 1800 { return 10 }
        if pausedSeconds < 7200 { return 15 }
        return 20
    }

    /// Formats a timestamp like `4:12` or `1:04:12`.
    static func formatClock(_ seconds: Double) -> String {
        let clamped = max(0, Int((seconds.isFinite ? seconds : 0).rounded(.down)))
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Formats remaining listening time like `3h 42m left` or `18m left`.
    static func formatRemaining(_ seconds: Double, rate: Double = 1.0) -> String {
        let effectiveRate = (rate.isFinite && rate > 0.1) ? rate : 1.0
        let adjusted = max(0, (seconds.isFinite ? seconds : 0) / effectiveRate)
        let totalMinutes = Int(ceil(adjusted / 60))
        if totalMinutes <= 1 { return "1m left" }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes == 0 ? "\(hours)h left" : "\(hours)h \(minutes)m left"
        }
        return "\(minutes)m left"
    }

    /// Formats total duration like `14h 22m` or `48m`.
    static func formatDuration(_ seconds: Double) -> String {
        let safe = max(0, seconds.isFinite ? seconds : 0)
        let totalMinutes = max(1, Int((safe / 60).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }
}
