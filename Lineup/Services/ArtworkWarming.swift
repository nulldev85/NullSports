import Foundation

/// A picture at the size it is drawn: what the shared artwork cache keeps it by.
struct ArtRequest: Hashable, Codable, Sendable {
    let url: URL
    let pixels: Int

    init(url: URL, pixels: Int) {
        self.url = url
        self.pixels = pixels
    }

    /// Nothing for a card that has no picture to ask for.
    init?(_ url: URL?, pixels: Int) {
        guard let url, pixels > 0 else { return nil }
        self.init(url: url, pixels: pixels)
    }
}

/// How much memory decoded pictures may take, by what the device has.
///
/// One number for every device was too little for a phone with memory to
/// spare, which threw a tab's posters away to make room for the next tab's,
/// and too much for the oldest Apple TV.
enum ArtMemoryBudget {
    private static let megabyte = 1024 * 1024

    static func bytes(physicalMemory: UInt64, television: Bool) -> Int {
        // What a device calls 4 GB reports a little under it.
        let gigabytes = Double(physicalMemory) / 1_073_741_824
        if television { return (gigabytes < 2.5 ? 200 : 320) * megabyte }
        if gigabytes < 3.3 { return 144 * megabyte }
        return (gigabytes < 5 ? 192 : 288) * megabyte
    }

    /// The part of it pictures made ahead may fill. The rest is for what is on
    /// screen, so making the next tab ready never throws out the one open.
    static func warming(_ bytes: Int) -> Int { bytes / 20 * 11 }
}

/// The pictures drawn lately, newest first, so they can be made again before
/// they are asked for: at the next launch, and on coming back to the app,
/// whose pictures the system drops while it is away.
struct ArtRecents: Sendable {
    static let limit = 240
    /// Larger than a card is a full-screen picture, and one of those costs as
    /// much as a shelf of posters.
    static let largest = 1000

    private(set) var requests: [ArtRequest]

    init(_ requests: [ArtRequest] = []) {
        var seen: Set<ArtRequest> = []
        self.requests = Array(requests.filter { Self.isWorthKeeping($0) && seen.insert($0).inserted }.prefix(Self.limit))
    }

    /// - Returns: whether the list changed enough to be worth saving: a
    ///   picture that was not in it. One only moving to the front was.
    @discardableResult
    mutating func note(_ request: ArtRequest) -> Bool {
        guard Self.isWorthKeeping(request) else { return false }
        if let index = requests.firstIndex(of: request) {
            // Already among the newest: a row redrawn needs no shuffling.
            guard index > 40 else { return false }
            requests.remove(at: index)
            requests.insert(request, at: 0)
            return false
        }
        requests.insert(request, at: 0)
        if requests.count > Self.limit { requests.removeLast(requests.count - Self.limit) }
        return true
    }

    static func isWorthKeeping(_ request: ArtRequest) -> Bool {
        guard request.pixels <= largest, let scheme = request.url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    /// What may be written to a file. An address that carries a sign-in -- a
    /// media server's token, a signed link -- stays in memory only.
    var storable: [ArtRequest] { requests.filter { !Self.carriesCredentials($0.url) } }

    static func carriesCredentials(_ url: URL) -> Bool {
        if url.user != nil || url.password != nil || url.absoluteString.utf8.count > 600 { return true }
        guard let query = url.query?.lowercased(), !query.isEmpty else { return false }
        return query.split(separator: "&").contains { part in
            let name = part.prefix { $0 != "=" }
            return ["token", "key", "sig", "auth", "pass", "user", "secret", "credential", "expires", "policy"]
                .contains { name.contains($0) }
        }
    }
}

/// Pictures nobody is drawing yet, made ready a few at a time.
///
/// Every picture fetched ahead used to start at once. They shared their
/// server's connections with the pictures on screen, so a shelf two rows down
/// held up the one being looked at, and with no limit on how many, they could
/// push each other out of memory before anybody saw one.
///
/// Each tab has its own list here, most wanted first. Asking again replaces
/// that tab's list, so a row that has changed is not fetched for. Once the
/// pictures made ahead fill their share of memory, the rest are only brought
/// onto the device: a tab then opens from the disk, not from the network.
actor ArtWarmQueue {
    /// In the order they are worked through.
    enum Group: Int, CaseIterable, Sendable {
        /// Beside what is on screen: the next title in a carousel, the next
        /// cards in a row. Does not wait for the screen to finish loading.
        case nearby
        /// What was drawn last time.
        case recents
        case sports, library, guide, search, settings

        /// How much of the memory for pictures made ahead this may take, so
        /// the first list asked for does not leave nothing for the next.
        var share: Double {
            switch self {
            case .nearby: 1
            case .recents: 0.35
            case .library: 0.6
            case .sports, .guide, .search: 0.25
            case .settings: 0.05
            }
        }
    }

    enum Effort: Sendable { case decoded, kept }

    static let nearbyLimit = 96

    private let limit: Int
    private let quietLimit: Int
    private let budget: Int
    private let patience: Duration
    private let isScreenBusy: @Sendable () -> Bool
    /// A video is playing, which the network and the processor belong to.
    private let isWatching: @Sendable () async -> Bool
    /// Makes one picture, and says what it takes in memory: nothing when it
    /// was only kept on the device, or could not be had.
    private let make: @Sendable (ArtRequest, Effort) async -> Int

    /// Each tab's list as it was last asked for.
    private var asked: [Group: [ArtRequest]] = [:]
    /// What is left of it.
    private var waiting: [Group: [ArtRequest]] = [:]
    /// What each list's pictures take. The pictures a list still names keep
    /// their place in it when the list is replaced.
    private var made: [Group: [ArtRequest: Int]] = [:]
    private var running: [ArtRequest: Group] = [:]
    private var resting = false
    private var pausedUntil: ContinuousClock.Instant?
    private var restTask: Task<Void, Never>?

    init(limit: Int = 6, quietLimit: Int = 3, budget: Int, patience: Duration = .milliseconds(1500),
         isScreenBusy: @escaping @Sendable () -> Bool = { false },
         isWatching: @escaping @Sendable () async -> Bool = { false },
         make: @escaping @Sendable (ArtRequest, Effort) async -> Int) {
        self.limit = limit
        self.quietLimit = quietLimit
        self.budget = budget
        self.patience = patience
        self.isScreenBusy = isScreenBusy
        self.isWatching = isWatching
        self.make = make
    }

    /// The pictures a tab wants ready, most wanted first, in place of
    /// whatever it asked for before.
    func want(_ requests: [ArtRequest], for group: Group) {
        var seen: Set<ArtRequest> = []
        let wanted = requests.filter { seen.insert($0).inserted }
        let known = (made[group] ?? [:]).filter { seen.contains($0.key) }
        made[group] = known
        asked[group] = wanted
        waiting[group] = wanted.filter { known[$0] == nil && running[$0] == nil }
        pump()
    }

    /// One picture that is about to be needed, ahead of every tab's list.
    /// With a great many asked for, the oldest are let go: they were for
    /// cards already scrolled past.
    func wantNext(_ request: ArtRequest) {
        guard running[request] == nil else { return }
        var list = waiting[.nearby] ?? []
        guard !list.contains(request) else { return }
        list.append(request)
        if list.count > Self.nearbyLimit { list.removeFirst(list.count - Self.nearbyLimit) }
        waiting[.nearby] = list
        pump()
    }

    /// Everything asked for is looked at again: what the system dropped while
    /// the app was away is made once more, and what is still held costs nothing.
    func renew() {
        for (group, wanted) in asked { waiting[group] = wanted.filter { running[$0] == nil } }
        made = [:]
        pausedUntil = nil
        pump()
    }

    /// The app has left the screen: what has started finishes, and no other
    /// tab's pictures begin until `setResting(false)`.
    func setResting(_ rest: Bool) {
        guard resting != rest else { return }
        resting = rest
        pump()
    }

    /// The system is short of memory and every picture held has been let go.
    /// Nothing is made ahead for a while, and then what was wanted is not all
    /// made again: only what is asked for from here on.
    func standDown(for time: Duration) {
        asked = [:]
        waiting = [:]
        made = [:]
        pausedUntil = .now + time
        restTask?.cancel()
        restTask = Task { [weak self] in
            do { try await Task.sleep(for: time) } catch { return }
            await self?.resume()
        }
    }

    private func resume() {
        pausedUntil = nil
        pump()
    }

    var isIdle: Bool { running.isEmpty && waiting.values.allSatisfy(\.isEmpty) }

    private func spent(_ group: Group) -> Int { made[group]?.values.reduce(0, +) ?? 0 }

    private func effort(for group: Group) -> Effort {
        // Beside the screen is about to be on it, and has to be made.
        if group == .nearby { return .decoded }
        let total = Group.allCases.reduce(0) { $0 + ($1 == .nearby ? 0 : spent($1)) }
        guard total < budget, Double(spent(group)) < Double(budget) * group.share else { return .kept }
        return .decoded
    }

    private func next() -> (Group, ArtRequest)? {
        if let request = waiting[.nearby]?.first {
            waiting[.nearby]?.removeFirst()
            return (.nearby, request)
        }
        guard !resting, pausedUntil.map({ $0 <= .now }) ?? true,
              running.values.filter({ $0 != .nearby }).count < quietLimit else { return nil }
        for group in Group.allCases where group != .nearby {
            while let request = waiting[group]?.first {
                waiting[group]?.removeFirst()
                if running[request] == nil { return (group, request) }
            }
        }
        return nil
    }

    private func pump() {
        while running.count < limit, let (group, request) = next() {
            running[request] = group
            let effort = effort(for: group)
            Task(priority: .low) { [weak self] in
                guard let self else { return }
                if group != .nearby { await self.waitForScreen() }
                let cost = await self.make(request, effort)
                await self.finished(request, group: group, cost: cost)
            }
        }
    }

    /// Lets the pictures on screen have the network first, but not for ever:
    /// one server that never answers must not keep every other tab waiting.
    private func waitForScreen() async {
        while await isWatching() {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
        let end = ContinuousClock.now + patience
        while isScreenBusy(), ContinuousClock.now < end {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
    }

    private func finished(_ request: ArtRequest, group: Group, cost: Int) {
        running[request] = nil
        if group != .nearby { made[group, default: [:]][request] = cost }
        pump()
    }
}

/// Keeping pictures on the device between launches.
enum ArtStorage {
    /// The headers to keep a picture under when the ones it came with would
    /// not let it be kept, or nil when they already do.
    ///
    /// Plenty of IPTV panels send `no-store` or `no-cache` with everything,
    /// channel logos included, so those were downloaded again at every launch.
    /// A logo is a logo: it is kept here as any other picture is.
    static func keepableHeaders(_ headers: [AnyHashable: Any]) -> [String: String]? {
        var kept: [String: String] = [:]
        for (name, value) in headers {
            guard let name = name as? String else { continue }
            kept[name] = value as? String ?? "\(value)"
        }
        func header(_ name: String) -> String {
            kept.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value.lowercased() ?? ""
        }
        let control = header("Cache-Control")
        let refuses = control.contains("no-store") || control.contains("no-cache")
            || header("Pragma").contains("no-cache") || header("Vary").trimmingCharacters(in: .whitespaces) == "*"
        guard refuses else { return nil }
        // The body is stored as it was read, so what described how it was
        // sent no longer describes it.
        let dropped: Set<String> = ["cache-control", "pragma", "vary", "expires", "age", "set-cookie",
                                    "content-encoding", "content-length", "transfer-encoding"]
        kept = kept.filter { !dropped.contains($0.key.lowercased()) }
        kept["Cache-Control"] = "max-age=604800"
        return kept
    }
}
