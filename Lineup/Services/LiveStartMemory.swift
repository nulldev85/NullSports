import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// What one provider has shown about how its channels start on one engine.
///
/// Most providers serve a channel two ways, as an HLS playlist and as a plain
/// transport stream, and which gives a picture sooner differs from one to the
/// next. It is measured on the channels the viewer opens, never by opening
/// anything extra, and the provider's own order stands unless the other is
/// clearly quicker.
struct LiveStartRecord: Codable, Equatable {
    struct Sample: Codable, Equatable {
        let seconds: Double
        let at: Date
    }

    static let samplesWanted = 2
    static let samplesKept = 5
    /// How much sooner the second address has to be to go first.
    static let margin: Double = 0.4
    static let life: TimeInterval = 14 * 24 * 60 * 60
    static let stallWindow: TimeInterval = 24 * 60 * 60
    static let stallsAllowed = 2

    private(set) var samples: [String: [Sample]] = [:]
    /// Addresses not to open first, and until when.
    private(set) var passedOver: [String: Date] = [:]
    private(set) var earlyStalls: [Date] = []

    /// A provider whose channels stall soon after starting is opened the
    /// careful way: the full buffer, in the provider's own order.
    func needsSteadyStart(now: Date) -> Bool {
        earlyStalls.filter { now.timeIntervalSince($0) < Self.stallWindow }.count >= Self.stallsAllowed
    }

    func isPassedOver(_ kind: String, now: Date) -> Bool { passedOver[kind].map { $0 > now } ?? false }

    /// Whether the second address should be opened before the first.
    func opensSecondFirst(_ first: String, _ second: String, now: Date) -> Bool {
        if isPassedOver(second, now: now) { return false }
        if isPassedOver(first, now: now) { return true }
        if needsSteadyStart(now: now) { return false }
        guard let usual = typical(first, now: now) else { return false }
        // The first is known by now: the second is tried until it is too.
        guard let other = typical(second, now: now) else { return true }
        return other + Self.margin < usual
    }

    private func typical(_ kind: String, now: Date) -> Double? {
        let recent = (samples[kind] ?? []).filter { now.timeIntervalSince($0.at) < Self.life }.map(\.seconds).sorted()
        guard recent.count >= Self.samplesWanted else { return nil }
        return (recent[(recent.count - 1) / 2] + recent[recent.count / 2]) / 2
    }

    mutating func noteStart(_ kind: String, seconds: Double, now: Date) {
        guard seconds.isFinite, seconds > 0 else { return }
        samples[kind] = Array(((samples[kind] ?? []) + [Sample(seconds: seconds, at: now)]).suffix(Self.samplesKept))
    }

    /// The first address gave no picture and the other one did.
    mutating func passOver(_ kind: String, now: Date) { passedOver[kind] = now.addingTimeInterval(Self.life) }
    mutating func reconsider(_ kind: String) { passedOver[kind] = nil }

    mutating func noteEarlyStall(now: Date) {
        earlyStalls = earlyStalls.filter { now.timeIntervalSince($0) < Self.stallWindow } + [now]
    }
}

/// `LiveStartRecord` for every provider, kept on the device. A provider is
/// known by a hash of its host; no address or account is written down.
@MainActor
enum LiveStartMemory {
    /// The first version is not read: it took a first picture held still for a
    /// stall, and had good providers down as bad ones.
    static let storageKey = "Lineup.liveStart.v2"
    /// How long after its first picture a stall still counts against the way
    /// a channel was started, rather than against the channel.
    static let earlyStallWindow: TimeInterval = 120

    static func ordered(_ urls: [URL], engine: String, defaults: UserDefaults = .standard, now: Date = Date()) -> [URL] {
        // Only the provider's own pair. A list led by anything else has been
        // put in order already, by a measured picture or by the viewer.
        guard urls.count == 2, kind(urls[0]) == "m3u8", kind(urls[1]) == "ts",
              let record = record(for: urls[0], engine: engine, defaults: defaults),
              record.opensSecondFirst("m3u8", "ts", now: now) else { return urls }
        return [urls[1], urls[0]]
    }

    static func needsSteadyStart(_ url: URL, engine: String, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        record(for: url, engine: engine, defaults: defaults)?.needsSteadyStart(now: now) ?? false
    }

    static func noteStart(_ url: URL, engine: String, seconds: Double, defaults: UserDefaults = .standard, now: Date = Date()) {
        update(url, engine: engine, defaults: defaults) { $0.noteStart(kind(url), seconds: seconds, now: now) }
    }

    static func noteEarlyStall(_ url: URL, engine: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        update(url, engine: engine, defaults: defaults) { $0.noteEarlyStall(now: now) }
    }

    /// `failed` was opened first and gave no picture: `other` is no longer
    /// passed over, or the two would take turns failing.
    static func noteFirstFailed(_ failed: URL, other: URL, engine: String, defaults: UserDefaults = .standard) {
        update(failed, engine: engine, defaults: defaults) { $0.reconsider(kind(other)) }
    }

    /// Opened first, this address does worse than the channel's other one: it
    /// gave no picture where the other did, or gave a smaller one.
    static func passOver(_ url: URL, engine: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard record(for: url, engine: engine, defaults: defaults)?.isPassedOver(kind(url), now: now) != true else { return }
        update(url, engine: engine, defaults: defaults) { $0.passOver(kind(url), now: now) }
    }

    static func reset(defaults: UserDefaults = .standard) { defaults.removeObject(forKey: storageKey) }

    static func kind(_ url: URL) -> String { url.pathExtension.lowercased() }

    private static func record(for url: URL, engine: String, defaults: UserDefaults) -> LiveStartRecord? {
        key(url, engine).flatMap { read(defaults)[$0] }
    }

    private static func update(_ url: URL, engine: String, defaults: UserDefaults, _ change: (inout LiveStartRecord) -> Void) {
        guard let key = key(url, engine) else { return }
        var all = read(defaults)
        change(&all[key, default: LiveStartRecord()])
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: storageKey) }
    }

    private static func read(_ defaults: UserDefaults) -> [String: LiveStartRecord] {
        defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode([String: LiveStartRecord].self, from: $0) } ?? [:]
    }

    private static func key(_ url: URL, _ engine: String) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let name = engine + "|" + host
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        return name
        #endif
    }
}
