import Foundation
import UIKit

/// External video players supported by Lineup on iPhone and Apple TV.
enum LineupExternalPlayer: String, CaseIterable, Identifiable, Sendable {
    case builtIn
    case infuse
    case vlc
    case vidHub
    case senPlayer
    #if os(iOS)
    case outplayer
    #endif

    static let storageKey = "Lineup.playback.externalPlayer.v1"
    static let returnCallbackURL = "lineup://external-playback-return"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .builtIn: "Built-in (Lineup)"
        case .infuse: "Infuse"
        case .vlc: "VLC"
        case .vidHub: "VidHub"
        case .senPlayer: "SenPlayer"
        #if os(iOS)
        case .outplayer: "Outplayer"
        #endif
        }
    }

    var subtitle: String {
        switch self {
        case .builtIn: "Play inside Lineup with AetherEngine, MPVKit, or VLC."
        case .infuse: "Open streams in Infuse with automatic watch history pickup on return."
        case .vlc: "Open streams in VLC for Mobile / Apple TV."
        case .vidHub: "Open streams in VidHub."
        case .senPlayer: "Open streams in SenPlayer."
        #if os(iOS)
        case .outplayer: "Open streams in Outplayer."
        #endif
        }
    }

    var symbol: String {
        switch self {
        case .builtIn: "play.rectangle.fill"
        default: "arrow.up.forward.app.fill"
        }
    }

    static var current: LineupExternalPlayer {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let player = LineupExternalPlayer(rawValue: raw) else {
            return .builtIn
        }
        return player
    }

    @MainActor
    static func setCurrent(_ player: LineupExternalPlayer) {
        if player == .builtIn {
            UserDefaults.standard.removeObject(forKey: storageKey)
        } else {
            UserDefaults.standard.set(player.rawValue, forKey: storageKey)
        }
        CloudSettingsSync.shared.localSettingsChanged()
    }

    private var probeScheme: String? {
        switch self {
        case .builtIn: nil
        case .infuse: "infuse://"
        case .vlc: "vlc-x-callback://"
        case .vidHub: "open-vidhub://"
        case .senPlayer: "senplayer://"
        #if os(iOS)
        case .outplayer: "outplayer://"
        #endif
        }
    }

    @MainActor
    var isInstalled: Bool {
        guard let probeScheme, let url = URL(string: probeScheme) else { return true }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Builds the deep-link URL to play `streamURL` in this external player,
    /// including `x-success` so the player can return cleanly to Lineup.
    func launchURL(for streamURL: URL) -> URL? {
        let raw = streamURL.absoluteString
        switch self {
        case .builtIn:
            return nil
        case .infuse:
            var components = URLComponents(string: "infuse://x-callback-url/play")
            components?.queryItems = [
                URLQueryItem(name: "url", value: raw),
                URLQueryItem(name: "x-success", value: Self.returnCallbackURL),
                URLQueryItem(name: "x-source", value: "Lineup")
            ]
            return components?.url
        case .vlc:
            var components = URLComponents(string: "vlc-x-callback://x-callback-url/stream")
            components?.queryItems = [
                URLQueryItem(name: "url", value: raw),
                URLQueryItem(name: "x-success", value: Self.returnCallbackURL)
            ]
            return components?.url
        case .vidHub:
            var components = URLComponents(string: "open-vidhub://x-callback-url/open")
            components?.queryItems = [
                URLQueryItem(name: "url", value: raw),
                URLQueryItem(name: "x-success", value: Self.returnCallbackURL)
            ]
            return components?.url
        case .senPlayer:
            var components = URLComponents(string: "senplayer://x-callback-url/play")
            components?.queryItems = [
                URLQueryItem(name: "url", value: raw),
                URLQueryItem(name: "x-success", value: Self.returnCallbackURL)
            ]
            return components?.url
        #if os(iOS)
        case .outplayer:
            return URL(string: "outplayer://\(raw)")
        #endif
        }
    }
}

/// Tracks streams handed off to external players (like Infuse) and picks up
/// watch progress / completion when the user returns to Lineup:
/// 1. Refreshes connected server progress (Jellyfin / Emby / Silo) first so
///    exact progress reported by Infuse wins automatically.
/// 2. For direct/IPTV/AIOStreams URLs where the external player has no server
///    to report back to, records elapsed watch progress into Continue Watching
///    (and marks watched + advances Up Next at >= 80% of runtime).
@MainActor
final class ExternalPlaybackTracker {
    static let shared = ExternalPlaybackTracker()

    private struct PendingSession {
        let item: MediaItem
        let player: LineupExternalPlayer
        let sessionID: UUID
        let startedAt: Date
        let initialWatched: Bool
        let initialPosition: TimeInterval
    }

    private var pending: PendingSession?

    private init() {}

    var hasPendingSession: Bool { pending != nil }

    func launch(
        item: MediaItem,
        source: MediaPlaybackSource,
        player: LineupExternalPlayer,
        media: MediaLibrary,
        startsOver: Bool
    ) async -> Bool {
        guard player != .builtIn else { return false }

        var nativeSilo: SiloPlaybackSession?
        let streamURL: URL?
        if source.siloFileID != nil {
            if let silo = try? await media.prepareSiloPlayback(for: item, source: source, startsOver: startsOver),
               let url = silo.asset?.url {
                nativeSilo = silo
                streamURL = url
            } else {
                streamURL = media.playbackURL(for: item, source: source)
            }
        } else {
            streamURL = media.playbackURL(for: item, source: source)
        }

        guard let streamURL, let externalURL = player.launchURL(for: streamURL) else {
            if let nativeSilo { media.releaseUnpresentedSiloPlayback(nativeSilo) }
            return false
        }

        let sessionID = UUID()
        let initialWatched = media.isWatched(item)
        let initialPosition = startsOver ? 0 : (media.displayedPlaybackRecord(for: item)?.positionSeconds ?? 0)
        let opened = await UIApplication.shared.open(externalURL)
        guard opened else {
            if let nativeSilo { media.releaseUnpresentedSiloPlayback(nativeSilo) }
            return false
        }

        media.beginPlaybackSession(
            for: item,
            id: sessionID,
            startsOver: startsOver,
            nativeSilo: nativeSilo,
            mediaSourceID: source.selectionID,
            playedOn: source.serverID,
            serverItemID: source.itemID
        )
        pending = PendingSession(
            item: item,
            player: player,
            sessionID: sessionID,
            startedAt: Date(),
            initialWatched: initialWatched,
            initialPosition: initialPosition
        )
        return true
    }

    func handleReturn(media: MediaLibrary) async {
        guard let session = pending else { return }
        pending = nil

        let elapsed = Date().timeIntervalSince(session.startedAt)

        // 1. Pull fresh progress from Jellyfin / Emby / Silo first in case
        //    Infuse already reported exact playback progress back to the server.
        await media.refreshServerProgress()

        let nowWatched = media.isWatched(session.item)
        let nowPosition = media.displayedPlaybackRecord(for: session.item)?.positionSeconds ?? 0
        let serverRecordedUpdate = (nowWatched != session.initialWatched)
            || abs(nowPosition - session.initialPosition) >= 15

        // 2. If the server didn't report an update (e.g. IPTV VOD, AIOStreams,
        //    or standalone Infuse playback), record elapsed progress locally so
        //    Continue Watching, Up Next, and Simkl/MDBList tracking stay in sync.
        if !serverRecordedUpdate, elapsed >= 60 {
            let fallbackDuration: TimeInterval = session.item.type == "Episode" ? 2700 : 5400
            let runtimeSeconds = TimeInterval(session.item.runtimeMinutes ?? 0) * 60
            let duration = runtimeSeconds > 0 ? runtimeSeconds : fallbackDuration
            let estimatedPosition = session.initialPosition + elapsed

            if duration > 0 && estimatedPosition >= duration * 0.80 {
                media.completePlayback(of: session.item, sessionID: session.sessionID)
            } else {
                let clamped = min(estimatedPosition, max(duration - 60, elapsed))
                media.trackPlayback(
                    of: session.item,
                    position: clamped,
                    duration: duration,
                    sessionID: session.sessionID
                )
                media.flushLocalPlayback()
            }
        }

        media.endPlaybackSession(session.sessionID)
    }
}
