import Foundation
import CryptoKit

@MainActor
struct MobileProviderPlaybackSource {
    let library: SportsLibrary
    let stream: XtreamStream

    nonisolated init(library: SportsLibrary, stream: XtreamStream) {
        self.library = library
        self.stream = stream
    }
}

/// Numbered channel IDs are unique only inside the account that issued them.
struct MobileProviderChannel: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let providerID: UUID
        let streamID: Int
    }
    let profile: XtreamProfile
    let channel: LiveEventChannel
    var id: ID { ID(providerID: profile.id, streamID: channel.id) }
}

struct MobileProviderIssue: Identifiable {
    let id: UUID
    let message: String
}

struct MobileProviderSnapshot: Sendable {
    let categories: [XtreamCategory]
    let streams: [XtreamStream]
    let programs: [String: [CurrentProgram]]
    let fetchedAt: Date
    /// When the guide was read, where that was before the channels were.
    var guideFetchedAt: Date? = nil
    /// When any of it last changed, where that was before it was last checked:
    /// what is built from it is built again only for this.
    var changedAt: Date? = nil

    func matching(_ game: SportsGame, board: [[String]], now: Date = Date()) -> [LiveEventChannel] {
        SportsLibrary.matchingEventChannels(for: game, candidates: streams, programs: programs,
            categories: categories, board: board, now: now)
    }

    func verifiedStream(_ choice: MobileProviderChannel, game: SportsGame, board: [[String]]) -> XtreamStream? {
        guard game.isLive || game.isUpcoming, Date().timeIntervalSince(fetchedAt) < 120 else { return nil }
        return matching(game, board: board).first {
            $0.stream == choice.channel.stream
        }?.stream
    }
}

/// On-demand metadata only; this never opens/probes a playback stream. At most
/// two providers load together. A failed provider cannot discard another's feeds.
///
/// A provider is asked again once its answer is two minutes old, and that used
/// to mean its whole guide downloaded and read again behind each game opened:
/// a hundred megabytes, usually to learn nothing had changed. What was held is
/// now what the provider is asked about. See `download`.
actor MobileProviderCatalog {
    static let shared = MobileProviderCatalog()
    typealias Loader = @Sendable (XtreamProfile, String) async throws -> MobileProviderSnapshot
    /// What a provider said, and the digests that ask whether it still does.
    struct Held: Sendable {
        let snapshot: MobileProviderSnapshot
        var categoriesDigest: String? = nil
        var streamsDigest: String? = nil
        var guideDigest: String? = nil
        var checkedAt = Date()
    }
    private typealias HeldLoader = @Sendable (XtreamProfile, String, Bool, Held?) async throws -> Held
    /// How long an answer stands before the provider is asked again.
    private static let lifetime: TimeInterval = 120
    /// How old a guide may be and still be read beside a newer channel list:
    /// the hour `checkProviderOnce` allows the provider being watched.
    private static let guideLifetime: TimeInterval = 60 * 60
    private let loader: HeldLoader
    private var held: [String: Held] = [:]
    private var pending: [String: Task<Held, Error>] = [:]
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func invalidate() { held.removeAll() }

    init() {
        self.loader = { profile, secret, keepDuplicates, held in
            try await MobileProviderCatalog.download(profile, secret: secret, keepDuplicates: keepDuplicates, held: held)
        }
    }

    init(loader: @escaping Loader) {
        self.loader = { profile, secret, _, _ in Held(snapshot: try await loader(profile, secret)) }
    }

    private static func key(_ profile: XtreamProfile, secret: String, keepDuplicates: Bool) -> String {
        // Renaming is harmless; changing any connection input or duplicate preference retires its cache.
        let data = (try? JSONEncoder().encode([profile.id.uuidString, profile.serverURL,
            profile.username, profile.connectionKind ?? "", secret, keepDuplicates ? "dup" : "dedup"])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func snapshot(for profile: XtreamProfile, secret: String, keepDuplicates: Bool? = nil) async throws -> MobileProviderSnapshot {
        let keep = keepDuplicates ?? SportsLibrary.showsDuplicateChannels(in: .standard)
        let key = Self.key(profile, secret: secret, keepDuplicates: keep)
        try Task.checkCancellation()
        held = held.filter { Date().timeIntervalSince($0.value.checkedAt) < Self.guideLifetime }
        if let value = current(key) { return value }
        // Coalesce reopening/reloading the sheet; the bounded request can finish
        // for another observer, while canceled callers never publish its result.
        if let task = pending[key] { return try await task.value.snapshot }
        while pending.count >= 2 {
            try await waitForSlot()
            try Task.checkCancellation()
            if let value = current(key) { return value }
            if let task = pending[key] { return try await task.value.snapshot }
        }
        let load = loader, previous = held[key]
        let task = Task { try await load(profile, secret, keep, previous) }
        pending[key] = task
        defer {
            pending[key] = nil
            let ready = Array(waiters.values)
            waiters.removeAll()
            for waiter in ready { waiter.resume() }
        }
        let result = try await task.value
        if held[key] == nil, held.count >= 3,
           let oldest = held.min(by: { $0.value.checkedAt < $1.value.checkedAt })?.key {
            held[oldest] = nil
        }
        held[key] = result
        return result.snapshot
    }

    private func current(_ key: String) -> MobileProviderSnapshot? {
        guard let found = held[key], Date().timeIntervalSince(found.checkedAt) < Self.lifetime else { return nil }
        return found.snapshot
    }

    private func waitForSlot() async throws {
        let id = UUID()
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters[id] = continuation
            }
        }, onCancel: { Task { await self.cancelWaiter(id) } })
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    /// The channel list every time: it is small, and an event channel is often
    /// named for its game only shortly before it starts. The guide is left
    /// alone while it is today's, under an hour old and covers the channels now
    /// listed; past the hour it is asked for with what is held, so one that has
    /// not changed is not read again. A new day reads it afresh, and nothing is
    /// ever kept in place of an empty one.
    nonisolated static func download(_ profile: XtreamProfile, secret: String, keepDuplicates: Bool = false,
                                     held: Held? = nil, session: URLSession = .shared) async throws -> Held {
        let client = XtreamClient(profile: profile, password: secret, session: session)
        let categoriesDigest = LibraryCachePolicy.digest(held?.categoriesDigest, whenHolding: held?.snapshot.categories.isEmpty == false)
        let streamsDigest = LibraryCachePolicy.digest(held?.streamsDigest, whenHolding: held?.snapshot.streams.isEmpty == false)
        async let categories = client.categories(ifChangedFrom: categoriesDigest, keepDuplicates: keepDuplicates)
        async let streams = client.streams(ifChangedFrom: streamsDigest, keepDuplicates: keepDuplicates)
        let guideReadAt = held.map { $0.snapshot.guideFetchedAt ?? $0.snapshot.fetchedAt }
        let holdsGuide = held?.snapshot.programs.isEmpty == false
            && guideReadAt.map { Calendar.current.isDate($0, inSameDayAs: Date()) } == true
        let guideDigest = LibraryCachePolicy.digest(held?.guideDigest, whenHolding: holdsGuide)
        let guide: XtreamAnswer<[String: [CurrentProgram]]>?
        if let held, holdsGuide, let guideReadAt, Date().timeIntervalSince(guideReadAt) < guideLifetime {
            let listed = try await streams.payload?.value ?? held.snapshot.streams
            guide = covers(held.snapshot, listed) ? nil : try await client.programsToday(ifChangedFrom: guideDigest)
        } else {
            guide = try await client.programsToday(ifChangedFrom: guideDigest)
        }
        let result = try await (categories, streams)
        let now = Date()
        guard let groups = result.0.payload?.value ?? held?.snapshot.categories,
              let channels = result.1.payload?.value ?? held?.snapshot.streams,
              let programs = guide?.payload?.value ?? held?.snapshot.programs else {
            throw XtreamClient.XtreamError.invalidResponse
        }
        let unchanged = result.0.payload == nil && result.1.payload == nil && guide?.payload == nil
        let changedAt = unchanged ? held.map { $0.snapshot.changedAt ?? $0.snapshot.fetchedAt } : nil
        return Held(snapshot: MobileProviderSnapshot(categories: groups, streams: channels, programs: programs, fetchedAt: now,
                                                     guideFetchedAt: guide == nil ? guideReadAt : now, changedAt: changedAt ?? now),
                    categoriesDigest: result.0.payload?.digest ?? held?.categoriesDigest,
                    streamsDigest: result.1.payload?.digest ?? held?.streamsDigest,
                    guideDigest: guide?.payload?.digest ?? held?.guideDigest, checkedAt: now)
    }

    /// Whether the guide held was read for every guide channel now asked for.
    nonisolated static func covers(_ held: MobileProviderSnapshot, _ streams: [XtreamStream]) -> Bool {
        let known = Set(held.streams.compactMap(\.epgChannelID))
        return streams.allSatisfy { stream in stream.epgChannelID.map(known.contains) ?? true }
    }
}

#if os(iOS)
struct MobileProviderChannelSection: Identifiable {
    let height: Int
    let channels: [MobileProviderChannel]
    var id: Int { height }
    var title: String { MobileEventChannelSection(height: height, channels: []).title }
    static func grouped(_ channels: [MobileProviderChannel]) -> [Self] {
        let groups = Dictionary(grouping: channels, by: { $0.channel.quality.height })
        return groups.keys.sorted(by: >).map { Self(height: $0, channels: groups[$0] ?? []) }
    }
}
#endif
