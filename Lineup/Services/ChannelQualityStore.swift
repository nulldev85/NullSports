import Foundation
import CryptoKit
import Observation
import LineupAetherPlayback

/// Playback-verified technical specs for a live channel, captured strictly from
/// an actual decoded video/audio stream — never guessed from a channel name.
struct VerifiedChannelQuality: Codable, Equatable, Sendable {
    let width: Int
    let height: Int
    let frameRate: Double?
    let dynamicRange: String?
    let audioLayout: String?
    let updatedAt: Date

    var isValid: Bool { width > 0 && height > 0 && width <= 16384 && height <= 16384 }
    var shortEdge: Int { min(width, height) }
    var pixels: Int { isValid ? width * height : 0 }

    /// Crisp resolution + frame-rate label: "4K60", "4K", "1080p60", "1080p", "720p60".
    var resolutionBadge: String? {
        guard isValid else { return nil }
        let base: String
        if shortEdge >= 2100 || width >= 3800 {
            base = "4K"
        } else if shortEdge >= 1000 {
            base = "1080p"
        } else if shortEdge >= 680 {
            base = "720p"
        } else if shortEdge >= 460 {
            base = "480p"
        } else {
            base = "\(shortEdge)p"
        }
        if let fps = roundedHighFPS {
            return "\(base)\(fps)"
        }
        return base
    }

    /// Rounded frame rate only when high frame rate (>= 47 fps: 50/60/120).
    var roundedHighFPS: Int? {
        guard let rate = frameRate, rate.isFinite, rate >= 47, rate <= 240 else { return nil }
        if abs(rate - 60) <= 3 { return 60 }
        if abs(rate - 50) <= 3 { return 50 }
        if abs(rate - 120) <= 4 { return 120 }
        return Int(rate.rounded())
    }

    /// Concise dynamic-range tag when non-SDR: "DV", "HDR10+", "HDR10", "HLG", "HDR".
    var hdrBadge: String? {
        guard let raw = dynamicRange?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower == "sdr" { return nil }
        if lower.contains("dolby") || lower == "dv" { return "DV" }
        if lower.contains("hdr10+") { return "HDR10+" }
        if lower.contains("hdr10") { return "HDR10" }
        if lower.contains("hlg") { return "HLG" }
        if lower.contains("hdr") { return "HDR" }
        return nil
    }

    /// Confirmed surround layout only ("5.1", "7.1").
    var surroundBadge: String? {
        guard let layout = audioLayout?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if ["5.1", "5.1(side)", "5.1(back)"].contains(layout) { return "5.1" }
        if ["7.1", "7.1(wide)", "7.1(wide-side)"].contains(layout) { return "7.1" }
        return nil
    }

    /// Compact list of badges for tight channel rows (at most 2–3 micro-pills).
    func badges(limit: Int = 2) -> [String] {
        var result: [String] = []
        if let res = resolutionBadge { result.append(res) }
        if let hdr = hdrBadge { result.append(hdr) }
        if let surround = surroundBadge { result.append(surround) }
        return Array(result.prefix(max(1, limit)))
    }

    func outranks(_ other: Self) -> Bool {
        if pixels != other.pixels { return pixels > other.pixels }
        let left = frameRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        let right = other.frameRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        if abs(left - right) > 1 { return left > right }
        if (hdrBadge != nil) != (other.hdrBadge != nil) { return hdrBadge != nil }
        return updatedAt > other.updatedAt
    }

    var accessibilitySummary: String {
        var parts: [String] = []
        if let res = resolutionBadge { parts.append(res) }
        if let hdr = hdrBadge { parts.append(hdr) }
        if let surround = surroundBadge { parts.append(surround) }
        return "Verified " + parts.joined(separator: " ")
    }
}

/// Persists playback-verified channel quality keyed only by SHA256 hashes
/// (never storing credentials, hostnames, or raw URLs on disk).
@MainActor @Observable
final class ChannelQualityStore {
    static let shared = ChannelQualityStore()
    static let storageKey = "lineup.verified-channel-quality.v1"
    static let ttl: TimeInterval = 14 * 24 * 60 * 60
    static let maxEntries = 500

    private(set) var revision = 0
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var entries: [String: VerifiedChannelQuality]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: VerifiedChannelQuality].self, from: data) {
            let now = Date()
            entries = decoded.filter { $0.value.isValid && now.timeIntervalSince($0.value.updatedAt) < Self.ttl }
        } else {
            entries = [:]
        }
    }

    /// Records a playback-confirmed quality measurement for a live stream URL.
    func record(url: URL?, width: Int, height: Int, mediaInfo: PlaybackMediaInfo, now: Date = Date()) {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let value = VerifiedChannelQuality(
            width: width,
            height: height,
            frameRate: mediaInfo.frameRate,
            dynamicRange: mediaInfo.dynamicRange,
            audioLayout: mediaInfo.audioLayout,
            updatedAt: now
        )
        guard value.isValid else { return }

        var keys = [Self.urlKey(url)]
        if let xtream = Self.xtreamKey(from: url) { keys.append(xtream) }

        var changed = false
        for key in keys {
            if let existing = entries[key],
               existing.width == value.width,
               existing.height == value.height,
               existing.roundedHighFPS == value.roundedHighFPS,
               existing.hdrBadge == value.hdrBadge,
               existing.surroundBadge == value.surroundBadge,
               now.timeIntervalSince(existing.updatedAt) < 3600 {
                continue
            }
            entries[key] = value
            changed = true
        }
        guard changed else { return }
        prune(now: now)
        persist()
        revision &+= 1
    }

    /// Looks up the best playback-verified quality for a channel from its
    /// playback URLs, direct URL, or Xtream host + stream ID.
    /// The size of the picture this exact address last gave, not the best of
    /// the channel's addresses.
    func measuredHeight(of url: URL, now: Date = Date()) -> Int? {
        validEntry(for: Self.urlKey(url), now: now)?.height
    }

    func quality(for stream: XtreamStream, serverURL: String? = nil, urls: [URL] = [], now: Date = Date()) -> VerifiedChannelQuality? {
        _ = revision
        var candidates: [VerifiedChannelQuality] = []
        for url in urls {
            if let hit = validEntry(for: Self.urlKey(url), now: now) { candidates.append(hit) }
            if let xtream = Self.xtreamKey(from: url), let hit = validEntry(for: xtream, now: now) {
                candidates.append(hit)
            }
        }
        if let host = Self.normalizedHost(from: serverURL),
           let hit = validEntry(for: Self.xtreamKey(host: host, streamID: stream.id), now: now) {
            candidates.append(hit)
        }
        return candidates.max { $1.outranks($0) }
    }

    private func validEntry(for key: String, now: Date) -> VerifiedChannelQuality? {
        guard let value = entries[key], value.isValid, now.timeIntervalSince(value.updatedAt) < Self.ttl else { return nil }
        return value
    }

    private func prune(now: Date) {
        entries = entries.filter { $0.value.isValid && now.timeIntervalSince($0.value.updatedAt) < Self.ttl }
        if entries.count > Self.maxEntries {
            let sorted = entries.sorted { $0.value.updatedAt > $1.value.updatedAt }
            entries = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxEntries).map { ($0.key, $0.value) })
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    static func urlKey(_ url: URL) -> String {
        hash("url|" + url.absoluteString)
    }

    static func xtreamKey(host: String, streamID: Int) -> String {
        hash("xtream|" + host.lowercased() + "|" + String(streamID))
    }

    /// Extracts `(host, streamID)` from standard Xtream live URLs such as
    /// `/live/<user>/<pass>/12345.ts` or `/<user>/<pass>/12345.m3u8`.
    static func xtreamKey(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3 else { return nil }
        let stem = (parts.last ?? "").split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        guard !stem.isEmpty, stem.allSatisfy(\.isNumber), let id = Int(stem) else { return nil }
        if parts.first?.lowercased() == "live" && parts.count == 4 {
            return xtreamKey(host: host, streamID: id)
        }
        if parts.count == 3 {
            return xtreamKey(host: host, streamID: id)
        }
        return nil
    }

    private static func normalizedHost(from serverURL: String?) -> String? {
        guard let raw = serverURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let host = URL(string: raw)?.host?.lowercased(), !host.isEmpty { return host }
        return URL(string: "http://" + raw)?.host?.lowercased()
    }

    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
