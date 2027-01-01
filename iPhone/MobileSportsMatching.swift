import Foundation

/// A conservative first pass, never evidence that a channel carries a game.
/// The college/professional policies still score every retained candidate.
/// A positive team match must contain a whole normalized alias, so a channel
/// missing any word of every alias cannot be one. Index only those words from
/// this slate, not a word set for every listing in the provider's guide. All
/// of an alias is asked for: "New Mexico" by its first word alone let through
/// every channel whose guide said "new".
///
/// Names and listings may be the provider's own text: the words are read the
/// way `ProfessionalChannelMatcher.normalize` would leave them, without a
/// normalized copy of a whole guide being made to find a few channels in it.
struct MobileSportsCandidateIndex: Sendable {
    struct Channel: Sendable {
        let id: Int
        let name: String
        let guideID: String
    }

    private let coveredWords: [String: Int]
    private var channelsByWord: [[Int]] = []
    private(set) var guideChannelsRead = 0

    init(channels: [Channel], aliases: [String], listings: (String) -> [String]) throws {
        let finder = Self.finder(for: aliases)
        let read = try (finder.covered.isEmpty ? [] : Self.guides(of: channels)).map { key in
            try Task.checkCancellation()
            return (key, Self.wordsFound(in: listings(key), by: finder.words))
        }
        try self.init(channels: channels, covered: finder.covered, finder: finder.words,
                      guideWords: Dictionary(read, uniquingKeysWith: { first, _ in first }))
    }

    /// The same index, with the guides read side by side.
    static func build(channels: [Channel], aliases: [String],
                      listings: @escaping @Sendable (String) -> [String]) async throws -> Self {
        let finder = finder(for: aliases), words = finder.words
        let guides = finder.covered.isEmpty ? [] : guides(of: channels)
        let read = try await ConcurrentWork.map(guides, atLeast: 50) { wordsFound(in: listings($0), by: words) }
        return try Self(channels: channels, covered: finder.covered, finder: words,
                        guideWords: Dictionary(zip(guides, read), uniquingKeysWith: { first, _ in first }))
    }

    private init(channels: [Channel], covered: [String], finder: SportsWordFinder, guideWords: [String: [Int]]) throws {
        coveredWords = Dictionary(covered.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        guard !covered.isEmpty else { return }
        channelsByWord = Array(repeating: [], count: covered.count)
        guideChannelsRead = guideWords.count
        var scratch: [UInt8] = []
        var found = [Bool](repeating: false, count: covered.count)
        for channel in channels {
            try Task.checkCancellation()
            for word in guideWords[channel.guideID] ?? [] { found[word] = true }
            finder.mark(channel.name, in: &found, scratch: &scratch)
            for word in found.indices where found[word] {
                channelsByWord[word].append(channel.id)
                found[word] = false
            }
        }
    }

    private static func finder(for aliases: [String]) -> (covered: [String], words: SportsWordFinder) {
        let covered = Set(aliases.flatMap(words)).sorted()
        return (covered, SportsWordFinder(covered))
    }

    private static func guides(of channels: [Channel]) -> [String] {
        var seen: Set<String> = []
        return channels.map(\.guideID).filter { seen.insert($0).inserted }
    }

    private static func wordsFound(in texts: [String], by finder: SportsWordFinder) -> [Int] {
        var scratch: [UInt8] = []
        var found = [Bool](repeating: false, count: finder.count)
        for text in texts { finder.mark(text, in: &found, scratch: &scratch) }
        return found.indices.filter { found[$0] }
    }

    /// nil means this index does not cover the query: inspect the full pool.
    /// Both teams are deliberately NOT required here. College's verified
    /// one-school/network evidence must also reach the original scorer.
    func candidates(for aliases: [String]) -> Set<Int>? {
        var result: Set<Int> = []
        for alias in Set(aliases) {
            var indexes: [Int] = []
            for word in Set(Self.words(alias)) {
                guard let index = coveredWords[word] else { return nil }
                indexes.append(index)
            }
            // Rarest first, so there is little left to compare with the rest.
            indexes.sort { channelsByWord[$0].count < channelsByWord[$1].count }
            guard let rarest = indexes.first else { continue }
            var channels = Set(channelsByWord[rarest])
            for index in indexes.dropFirst() where !channels.isEmpty {
                channels.formIntersection(channelsByWord[index])
            }
            result.formUnion(channels)
        }
        return result
    }

    private static func words(_ alias: String) -> [String] {
        alias.split(separator: " ").map(String.init)
    }
}

/// Replaced CPU work stops at its next cancellation check. New work begins
/// immediately; it is never queued behind a full obsolete matching pass.
@MainActor
final class MobileSportsWork {
    enum Lane: Hashable { case index, matching }
    private var jobs: [Lane: (id: UUID, cancel: @Sendable () -> Void)] = [:]

    func replace(_ lane: Lane, cancel: @escaping @Sendable () -> Void) -> UUID {
        jobs.removeValue(forKey: lane)?.cancel()
        if lane == .index { jobs.removeValue(forKey: .matching)?.cancel() }
        let id = UUID()
        jobs[lane] = (id, cancel)
        return id
    }

    func finish(_ lane: Lane, id: UUID) {
        guard jobs[lane]?.id == id else { return }
        jobs[lane] = nil
    }

    func cancel() {
        for job in jobs.values { job.cancel() }
        jobs = [:]
    }
}
