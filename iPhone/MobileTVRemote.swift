#if os(iOS)
import Foundation
import Network
import Observation
import UIKit

/// Currently active playback on iPhone, offered for one-tap handoff inside the Apple TV Remote sheet.
struct MobileActivePlaybackSession {
    let id: UUID
    let title: String
    let subtitle: String?
    let url: URL
    let isLive: Bool
    var media: TVRemoteHandoffMedia? = nil
    let position: @MainActor () -> Double
    let pause: @MainActor () -> Void
}

@MainActor @Observable
final class MobileActivePlayback {
    static let shared = MobileActivePlayback()

    private(set) var current: MobileActivePlaybackSession?
    private(set) var recent: MobileActivePlaybackSession?
    private(set) var recentAt: Date?

    private static let recentTTL: TimeInterval = 600

    private init() {}

    var isCurrentlyPlaying: Bool { current != nil }

    /// Active playback if a player is currently open on iPhone, or the most recent
    /// title watched within the last 10 minutes so "Send to TV" stays within reach.
    var availableForHandoff: MobileActivePlaybackSession? {
        if let current { return current }
        guard let recent, let recentAt, Date().timeIntervalSince(recentAt) <= Self.recentTTL else {
            return nil
        }
        return recent
    }

    func register(_ session: MobileActivePlaybackSession) {
        current = session
        recent = session
        recentAt = Date()
    }

    func updateURL(_ url: URL, for id: UUID) {
        if let existing = current, existing.id == id, existing.url != url {
            let updated = MobileActivePlaybackSession(
                id: existing.id,
                title: existing.title,
                subtitle: existing.subtitle,
                url: url,
                isLive: existing.isLive,
                media: existing.media,
                position: existing.position,
                pause: existing.pause
            )
            current = updated
            recent = updated
            recentAt = Date()
        }
    }

    func clear(id: UUID) {
        if let existing = current, existing.id == id {
            let capturedPos = existing.isLive ? 0 : max(0, existing.position())
            recent = MobileActivePlaybackSession(
                id: existing.id,
                title: existing.title,
                subtitle: existing.subtitle,
                url: existing.url,
                isLive: existing.isLive,
                media: existing.media,
                position: { capturedPos },
                pause: {}
            )
            recentAt = Date()
            current = nil
        }
    }
}

/// An Apple TV running Lineup discovered on local Wi-Fi via Bonjour.
struct DiscoveredAppleTV: Identifiable, Hashable {
    let id: String
    let name: String
    let endpoint: NWEndpoint

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(name)
    }
}

/// Discovers Apple TVs running Lineup on local Wi-Fi and manages the live remote control session.
@MainActor @Observable
final class MobileTVRemoteClient {
    static let shared = MobileTVRemoteClient()

    private(set) var discoveredTVs: [DiscoveredAppleTV] = []
    var selectedTVID: String?
    private(set) var tvState: TVRemoteState?
    private(set) var tvStateReceivedAt = Date()
    private(set) var isConnected = false
    private(set) var isConnecting = false
    private(set) var statusNote: String?

    var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            if isPresented {
                connectIfNeeded()
            } else if pendingHandoff == nil {
                disconnect()
            }
        }
    }

    var isAvailable: Bool { !discoveredTVs.isEmpty }

    var selectedTV: DiscoveredAppleTV? {
        if let id = selectedTVID, let match = discoveredTVs.first(where: { $0.id == id }) {
            return match
        }
        return discoveredTVs.first
    }

    @ObservationIgnored private let queue = DispatchQueue(label: "com.nulldev85.lineup.tvremote.client")
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var connectionID = UUID()
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var presentTask: Task<Void, Never>?
    @ObservationIgnored private var pendingHandoff: MobileActivePlaybackSession?
    @ObservationIgnored private var isSheetVisible = false
    @ObservationIgnored private var isForeground = false

    private init() {}

    /// Safely presents the Remote sheet, recovering automatically if a prior
    /// presentation was swallowed during a full-screen player dismissal.
    func present() {
        presentTask?.cancel()
        presentTask = nil
        if isPresented && !isSheetVisible {
            isPresented = false
            presentTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !Task.isCancelled else { return }
                self.isPresented = true
                self.armPresentationWatchdog()
            }
        } else {
            isPresented = true
            armPresentationWatchdog()
        }
    }

    func markSheetVisible() {
        isSheetVisible = true
        presentTask?.cancel()
        presentTask = nil
        connectIfNeeded()
    }

    func markSheetDismissed() {
        isSheetVisible = false
        if isPresented {
            isPresented = false
        }
    }

    private func armPresentationWatchdog() {
        presentTask?.cancel()
        presentTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self, !Task.isCancelled else { return }
            if self.isPresented && !self.isSheetVisible {
                self.isPresented = false
            }
        }
    }

    func setSceneActive(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        if active {
            startBrowsing()
            if isPresented { connectIfNeeded() }
        } else {
            disconnect()
            stopBrowsing()
        }
    }

    func selectTV(_ tv: DiscoveredAppleTV) {
        guard selectedTVID != tv.id || !isConnected else { return }
        selectedTVID = tv.id
        disconnect()
        if isPresented { connectIfNeeded() }
    }

    func send(_ command: TVRemoteCommand, haptic: UIImpactFeedbackGenerator.FeedbackStyle? = .light) {
        guard let connection, isConnected else {
            connectIfNeeded()
            return
        }
        if let haptic {
            UIImpactFeedbackGenerator(style: haptic).impactOccurred()
        }
        TVRemoteWire.send(command, on: connection) { [weak self] error in
            if error != nil {
                Task { @MainActor [weak self] in
                    self?.handleDisconnect()
                }
            }
        }
    }

    private var handoffDispatchTask: Task<Void, Never>?
    private var handoffReleaseReadyAt: Date?

    func sendHandoff(_ session: MobileActivePlaybackSession) {
        let pos = session.isLive ? 0 : max(0, session.position())
        let frozen = MobileActivePlaybackSession(
            id: session.id,
            title: session.title,
            subtitle: session.subtitle,
            url: session.url,
            isLive: session.isLive,
            media: session.media,
            position: { pos },
            pause: {}
        )
        // Tear down iPhone's active stream socket immediately and wait briefly
        // so single-connection IPTV / media servers release the slot before
        // Apple TV opens the handed-off stream.
        session.pause()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let readyAt = Date().addingTimeInterval(1.00)
        handoffReleaseReadyAt = readyAt
        guard isConnected else {
            pendingHandoff = frozen
            connectIfNeeded()
            return
        }
        dispatchHandoffWhenReleased(frozen, readyAt: readyAt)
    }

    private func dispatchHandoffWhenReleased(_ frozen: MobileActivePlaybackSession, readyAt: Date) {
        handoffDispatchTask?.cancel()
        let remaining = readyAt.timeIntervalSinceNow
        if remaining <= 0.02 {
            transmitHandoff(frozen)
            return
        }
        handoffDispatchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((remaining * 1000).rounded())))
            guard let self, !Task.isCancelled else { return }
            self.transmitHandoff(frozen)
        }
    }

    private func transmitHandoff(_ frozen: MobileActivePlaybackSession) {
        guard isConnected else {
            pendingHandoff = frozen
            connectIfNeeded()
            return
        }
        send(.handoff(
            title: frozen.title,
            subtitle: frozen.subtitle,
            url: frozen.url.absoluteString,
            isLive: frozen.isLive,
            position: frozen.position(),
            media: frozen.media
        ), haptic: nil)
    }

    /// Sends active iPhone playback directly from the video player to Apple TV,
    /// connecting immediately and opening the Remote sheet once the player closes.
    func handoffFromPlayer(_ session: MobileActivePlaybackSession, presentAfterDismiss: Bool = true) {
        sendHandoff(session)
        presentTask?.cancel()
        if presentAfterDismiss {
            presentTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(620))
                guard let self, !Task.isCancelled else { return }
                self.present()
            }
        } else {
            present()
        }
    }

    private func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(
            for: .bonjour(type: TVRemoteProtocol.serviceType, domain: nil),
            using: params
        )
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let devices: [DiscoveredAppleTV] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredAppleTV(id: name, name: name, endpoint: result.endpoint)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            Task { @MainActor [weak self] in
                self?.applyDiscovered(devices)
            }
        }
        newBrowser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    self?.stopBrowsing()
                }
            }
        }
        newBrowser.start(queue: queue)
        browser = newBrowser
    }

    private func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func applyDiscovered(_ devices: [DiscoveredAppleTV]) {
        discoveredTVs = devices
        if let id = selectedTVID, !devices.contains(where: { $0.id == id }) {
            selectedTVID = devices.first?.id
        } else if selectedTVID == nil {
            selectedTVID = devices.first?.id
        }
        if isPresented && !isConnected && !isConnecting && !devices.isEmpty {
            connectIfNeeded()
        }
        if devices.isEmpty {
            disconnect()
        }
    }

    func connectIfNeeded() {
        guard isForeground, (isPresented || pendingHandoff != nil), let tv = selectedTV else { return }
        guard connection == nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        isConnecting = true
        statusNote = "Connecting to \(tv.name)…"

        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let conn = NWConnection(to: tv.endpoint, using: params)
        let id = UUID()
        connectionID = id
        connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.connectionID == id else { return }
                switch state {
                case .ready:
                    self.isConnecting = false
                    self.isConnected = true
                    self.statusNote = nil
                    if let pending = self.pendingHandoff {
                        self.pendingHandoff = nil
                        let readyAt = self.handoffReleaseReadyAt ?? Date()
                        self.dispatchHandoffWhenReleased(pending, readyAt: readyAt)
                    }
                    self.receiveLoop(id: id, connection: conn)
                case .failed:
                    self.handleDisconnect()
                case .waiting:
                    self.isConnecting = true
                    self.statusNote = "Waiting for \(tv.name)…"
                case .cancelled:
                    self.isConnecting = false
                    self.isConnected = false
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func receiveLoop(id: UUID, connection: NWConnection) {
        TVRemoteWire.receiveNext(TVRemoteState.self, on: connection) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.connectionID == id else { return }
                switch result {
                case .success(let state):
                    self.tvState = state
                    self.tvStateReceivedAt = Date()
                    self.receiveLoop(id: id, connection: connection)
                case .failure(let error):
                    if let wireError = error as? TVRemoteWireError, wireError == .decodeFailed {
                        self.receiveLoop(id: id, connection: connection)
                        return
                    }
                    self.handleDisconnect()
                }
            }
        }
    }

    private func handleDisconnect() {
        connection?.cancel()
        connection = nil
        isConnected = false
        isConnecting = false
        if isPresented && isForeground && selectedTV != nil {
            statusNote = "Reconnecting…"
            reconnectTask?.cancel()
            reconnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.connectIfNeeded()
            }
        }
    }

    func disconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionID = UUID()
        connection?.cancel()
        connection = nil
        isConnected = false
        isConnecting = false
        statusNote = nil
    }
}
#endif
