import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Every request Lineup sends over the internet from this device, counted by
/// the server it went to, since the app opened.
///
/// It is there so anyone can see for themselves how hard Lineup leans on
/// their IPTV provider and media servers: how many requests, how many in the
/// last minute and hour, the busiest minute so far, and how many failed. A
/// picture or page answered from the device's own cache never reached a
/// server and is not counted. Video streams are fetched by the player
/// engines themselves and are not counted either.
final class NetworkActivity: @unchecked Sendable {
    static let shared = NetworkActivity()

    struct Server: Identifiable, Equatable, Sendable {
        let host: String
        let total: Int
        let failed: Int
        let bytes: Int64
        let lastMinute: Int
        let lastHour: Int
        let busiestMinute: Int
        let last: Date?
        /// What failed last and how, in the same safe words as the feed.
        var lastFailure: String? = nil
        var id: String { host }
    }

    /// One request, for the live feed. Only the server and what kind of
    /// thing was asked for: an address can carry a provider's username and
    /// password or a service's key, and none of that is kept.
    struct Event: Identifiable, Equatable, Sendable {
        let id: Int
        let time: Date
        let host: String
        let what: String
        let status: Int?
        let failed: Bool
        let bytes: Int
    }

    struct Snapshot: Equatable, Sendable {
        let since: Date
        let servers: [Server]
        /// The newest requests, newest first.
        let events: [Event]
        /// Requests in each of the last sixty seconds, oldest first.
        let perSecond: [Int]
        var total: Int { servers.reduce(0) { $0 + $1.total } }
        var failed: Int { servers.reduce(0) { $0 + $1.failed } }
        var lastMinute: Int { servers.reduce(0) { $0 + $1.lastMinute } }
        var lastHour: Int { servers.reduce(0) { $0 + $1.lastHour } }
        var bytes: Int64 { servers.reduce(0) { $0 + $1.bytes } }
    }

    private struct Record {
        var total = 0
        var failed = 0
        var bytes: Int64 = 0
        /// When each request of the last hour went, oldest first.
        var recent: [TimeInterval] = []
        var busiestMinute = 0
        var last: Date?
        var lastFailure: String?
    }

    private let lock = NSLock()
    private var since = Date()
    private var records: [String: Record] = [:]
    private var events: [Event] = []
    private var nextEvent = 0
    private static let eventLimit = 60
    /// Enough for anything Lineup should ever send one server in an hour;
    /// past it the oldest are let go, and the totals still count them.
    private static let recentLimit = 20_000

    init() {}

    /// One request that reached `url`'s server, or tried to.
    func record(_ url: URL?, failed: Bool, status: Int? = nil, bytes: Int = 0, now: Date = Date(),
                uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let url, let host = url.host?.lowercased(), !host.isEmpty, Self.countsScheme(url.scheme) else { return }
        let what = Self.describe(url)
        lock.lock(); defer { lock.unlock() }
        events.insert(Event(id: nextEvent, time: now, host: host, what: what, status: status,
                            failed: failed, bytes: max(0, bytes)), at: 0)
        nextEvent += 1
        if events.count > Self.eventLimit { events.removeLast(events.count - Self.eventLimit) }
        var record = records[host] ?? Record()
        record.total += 1
        if failed {
            record.failed += 1
            record.lastFailure = what + " · " + (status.map { "Error \($0)" } ?? "No answer")
        }
        record.bytes += Int64(max(0, bytes))
        record.last = now
        record.recent.append(uptime)
        let hourAgo = uptime - 3600
        if let first = record.recent.firstIndex(where: { $0 >= hourAgo }), first > 0 {
            record.recent.removeFirst(first)
        }
        if record.recent.count > Self.recentLimit { record.recent.removeFirst(record.recent.count - Self.recentLimit) }
        record.busiestMinute = max(record.busiestMinute, Self.count(record.recent, after: uptime - 60))
        records[host] = record
    }

    func snapshot(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let servers = records.map { host, record in
            Server(host: host, total: record.total, failed: record.failed, bytes: record.bytes,
                   lastMinute: Self.count(record.recent, after: uptime - 60),
                   lastHour: Self.count(record.recent, after: uptime - 3600),
                   busiestMinute: record.busiestMinute, last: record.last, lastFailure: record.lastFailure)
        }.sorted { ($0.lastHour, $0.total, $1.host) > ($1.lastHour, $1.total, $0.host) }
        var perSecond = Array(repeating: 0, count: 60)
        let start = uptime - 60
        for record in records.values {
            for time in record.recent.reversed() {
                guard time >= start else { break }
                perSecond[min(59, max(0, Int(time - start)))] += 1
            }
        }
        return Snapshot(since: since, servers: servers, events: events, perSecond: perSecond)
    }

    /// Starts the count again from now, for someone checking one thing.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        records = [:]
        events = []
        since = Date()
    }

    /// What a request asked for, in a few words and nothing private. Some
    /// playlists carry the username and password in the path itself, and
    /// services carry keys in the query, so only two kinds of thing are
    /// shown: a file name with a known extension (`player_api.php`,
    /// `xmltv.php`, a poster's `.jpg`), or a word from a fixed list of API
    /// endpoints. An Xtream provider's `action` is added, being one of its
    /// fixed commands. Anything else is just "request".
    static func describe(_ url: URL) -> String {
        let parts = url.pathComponents.filter { $0 != "/" }
        var what = parts.reversed().first(where: isSafeToShow) ?? "request"
        if let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "action" })?.value,
           action.count <= 40, action.allSatisfy({ $0.isLetter || $0 == "_" }) {
            what += " · " + action
        }
        return what
    }

    private static let fileTypes: Set<String> = ["php", "json", "xml", "gz", "m3u", "m3u8", "jpg", "jpeg",
                                                 "png", "webp", "gif", "svg", "srt", "vtt", "zip", "txt"]
    private static let endpoints: Set<String> = [
        "items", "users", "shows", "episodes", "seasons", "nextup", "resume", "latest", "playing", "progress",
        "stopped", "sessions", "playbackinfo", "images", "primary", "backdrop", "logo", "thumb", "search",
        "views", "system", "info", "public", "authenticatebyname", "scoreboard", "summary", "teams", "team",
        "news", "roster", "schedule", "standings", "rankings", "games", "events", "athletes", "movie", "tv",
        "season", "episode", "find", "external_ids", "credits", "videos", "lists", "watched", "playback",
        "now-playing", "upnext", "scrobble", "start", "pause", "stop", "sync", "segments", "subtitles",
        "download", "poster", "catalog", "meta", "stream", "manifest.json", "ratings", "collection",
    ]

    private static func isSafeToShow(_ part: String) -> Bool {
        let lower = part.lowercased()
        if endpoints.contains(lower) { return true }
        let pieces = lower.split(separator: ".")
        guard pieces.count >= 2, let ext = pieces.last, fileTypes.contains(String(ext)), part.count <= 40 else { return false }
        // The name before the extension: a word, never a long run of
        // letters and digits that could be a token.
        let stem = pieces.dropLast().joined(separator: ".")
        return stem.count <= 24
    }

    /// Requests at or after `start`, in a list kept oldest first.
    private static func count(_ times: [TimeInterval], after start: TimeInterval) -> Int {
        var low = 0, high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < start { low = middle + 1 } else { high = middle }
        }
        return times.count - low
    }

    /// Only what goes over the network: not a file on the device, not a
    /// picture made from bytes already in memory.
    private static func countsScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// How busy one server may get in a minute before the screen calls it
    /// out. A Library page of posters can ask a server for a few dozen
    /// pictures at once, so the line sits well above that.
    static let busyMinute = 120
}

extension URLSession {
    /// `data(for:)`, counted in Network Activity.
    func countedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let cached = Self.answeredFromCache(request, in: self)
        do {
            let (data, response) = try await data(for: request)
            if !cached { NetworkActivity.record(request.url, response: response, bytes: data.count) }
            return (data, response)
        } catch {
            if !cached { NetworkActivity.record(request.url, error: error) }
            throw error
        }
    }

    /// `data(from:)`, counted in Network Activity. Kept as its own call so a
    /// session's own cache policy still applies to it.
    func countedData(from url: URL) async throws -> (Data, URLResponse) {
        let cached = Self.answeredFromCache(URLRequest(url: url), in: self)
        do {
            let (data, response) = try await data(from: url)
            if !cached { NetworkActivity.record(url, response: response, bytes: data.count) }
            return (data, response)
        } catch {
            if !cached { NetworkActivity.record(url, error: error) }
            throw error
        }
    }

    /// A session that prefers what it has kept answers from its cache
    /// without asking the server; that is not a request to count.
    private static func answeredFromCache(_ request: URLRequest, in session: URLSession) -> Bool {
        let policy = request.cachePolicy == .useProtocolCachePolicy
            ? session.configuration.requestCachePolicy : request.cachePolicy
        guard policy == .returnCacheDataElseLoad || policy == .returnCacheDataDontLoad,
              let cache = session.configuration.urlCache else { return false }
        return cache.cachedResponse(for: request) != nil
    }
}

extension NetworkActivity {
    static func record(_ url: URL?, response: URLResponse, bytes: Int) {
        let status = (response as? HTTPURLResponse)?.statusCode
        shared.record(response.url ?? url, failed: (status ?? 200) >= 400, status: status, bytes: bytes)
    }

    /// A request that never got an answer. One cancelled before it went --
    /// a screen closed, a newer search typed -- is not counted.
    static func record(_ url: URL?, error: Error) {
        if error is CancellationError { return }
        if let error = error as? URLError, error.code == .cancelled { return }
        shared.record(url, failed: true)
    }
}

/// What a server in Network Activity is, in words: one of the viewer's own
/// providers or media servers, a service Lineup uses, or just its address.
struct NetworkActivityLabel: Equatable, Sendable {
    let name: String
    let purpose: String
    /// The viewer's own IPTV provider or media server: the ones a flood of
    /// requests could get an account in trouble with.
    let isYours: Bool

    /// The viewer's own servers by host, with what each one is.
    static func yourServers(providers: [(name: String, address: String, playlist: Bool)],
                            mediaServers: [(name: String, address: String, kind: String)]) -> [String: NetworkActivityLabel] {
        var result: [String: NetworkActivityLabel] = [:]
        for provider in providers {
            guard let host = host(of: provider.address) else { continue }
            result[host] = NetworkActivityLabel(name: provider.name,
                purpose: provider.playlist ? "Your playlist" : "Your IPTV provider", isYours: true)
        }
        for server in mediaServers {
            guard let host = host(of: server.address) else { continue }
            result[host] = NetworkActivityLabel(name: server.name, purpose: "Your \(server.kind) server", isYours: true)
        }
        return result
    }

    static func label(for host: String, yours: [String: NetworkActivityLabel]) -> NetworkActivityLabel {
        if let own = yours[host] { return own }
        for (suffix, name, purpose) in known where host == suffix || host.hasSuffix("." + suffix) {
            return NetworkActivityLabel(name: name, purpose: purpose, isYours: false)
        }
        return NetworkActivityLabel(name: host, purpose: "Other", isYours: false)
    }

    private static let known: [(String, String, String)] = [
        ("espn.com", "ESPN", "Scores, schedules and live stats"),
        ("espncdn.com", "ESPN", "Team logos and headshots"),
        ("mateomedia.link", "Lineup schedules", "Extra sports schedules"),
        ("nascar.com", "NASCAR", "Race schedules"),
        ("themoviedb.org", "TMDB", "Movie and show details"),
        ("tmdb.org", "TMDB", "Posters and backdrops"),
        ("thetvdb.com", "TVDB", "Show details"),
        ("tvmaze.com", "TVMaze", "Upcoming episodes"),
        ("mdblist.com", "MDBList", "Ratings, lists and watch tracking"),
        ("fanart.tv", "Fanart.tv", "Title logos and artwork"),
        ("btttr.cc", "BetterPosters", "Posters"),
        ("opensubtitles.com", "OpenSubtitles", "Subtitles"),
        ("introdb.app", "IntroDB", "Skip Intro times"),
        ("youtube.com", "YouTube", "Trailer thumbnails"),
    ]

    /// A saved address's host. Providers are often saved without a scheme.
    static func host(of address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let full = trimmed.contains("://") ? trimmed : "http://" + trimmed
        return URL(string: full)?.host?.lowercased()
    }
}

/// Network Activity as the screen reads it: the viewer's own servers first,
/// then everything else, and one line that says whether anything is off.
struct NetworkActivityReport: Equatable {
    struct Row: Identifiable, Equatable {
        let server: NetworkActivity.Server
        let label: NetworkActivityLabel
        var id: String { server.host }
        /// Asked more in one minute than Lineup should ever need.
        var wasBusy: Bool { label.isYours && server.busiestMinute > NetworkActivity.busyMinute }
    }

    let snapshot: NetworkActivity.Snapshot
    let yours: [Row]
    let others: [Row]

    init(_ snapshot: NetworkActivity.Snapshot, yours servers: [String: NetworkActivityLabel]) {
        self.snapshot = snapshot
        let rows = snapshot.servers.map { Row(server: $0, label: NetworkActivityLabel.label(for: $0.host, yours: servers)) }
        yours = rows.filter(\.label.isYours)
        others = rows.filter { !$0.label.isYours }
    }

    var isBusy: Bool { yours.contains(where: \.wasBusy) }

    var headline: String {
        if let busy = yours.first(where: \.wasBusy) {
            return "\(busy.label.name) was asked \(busy.server.busiestMinute) times in one minute. That is more than Lineup should need, so please send a screenshot of this page to the developer."
        }
        if snapshot.total == 0 { return "Nothing has been sent yet." }
        let own = yours.reduce(0) { $0 + $1.server.lastMinute }
        return own == 0
            ? "All quiet. Your providers and servers have not been asked for anything in the last minute."
            : "Looks normal. Your providers and servers were asked \(own) \(own == 1 ? "time" : "times") in the last minute."
    }

    static let footnote = "Every request Lineup has sent from this device since it opened, by the server it went to. Pictures already saved on the device are not counted, because they never reach a server. Live and on-demand video is fetched by the player itself and is not counted here."

    static func count(_ value: Int) -> String { value.formatted() }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        return "\(seconds / 3600)h ago"
    }
}

extension NetworkActivityReport {
    /// The busiest second of the last minute, for scaling the live graph.
    var peakPerSecond: Int { snapshot.perSecond.max() ?? 0 }
    var lastSecond: Int { snapshot.perSecond.last ?? 0 }

    func label(for event: NetworkActivity.Event) -> NetworkActivityLabel {
        (yours + others).first { $0.server.host == event.host }?.label
            ?? NetworkActivityLabel(name: event.host, purpose: "Other", isYours: false)
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    static func outcome(_ event: NetworkActivity.Event) -> String {
        if let status = event.status { return event.failed ? "Error \(status)" : "OK" }
        return event.failed ? "No answer" : "OK"
    }
}
