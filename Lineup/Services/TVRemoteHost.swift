#if os(tvOS)
import Foundation
import Network
import Observation
import SwiftUI
import UIKit

/// Stream handoff or favorite tune requested by Lineup on iPhone.
struct TVRemoteHandoffRequest: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let urls: [URL]
    let isLive: Bool
    let initialPosition: TimeInterval?
    let channelID: Int?
    let channel: XtreamStream?
    var media: TVRemoteHandoffMedia? = nil
}

/// Snapshot of the currently open tvOS player reported to connected iPhone remotes.
struct TVRemotePlayerSnapshot: Equatable {
    let isPlaying: Bool
    let isLive: Bool
    let isMuted: Bool
    let title: String
    let subtitle: String?
    var artworkURL: String? = nil
    let elapsed: Double
    let duration: Double
    let engine: TVPlaybackEngine
    let statsAvailable: Bool
    let statsShown: Bool
    let lastChannelName: String?
}

/// Actions the active tvOS player exposes to the iPhone remote.
struct TVRemotePlayerBridge {
    let playPause: @MainActor () -> Void
    let seekBy: @MainActor (Double) -> Void
    let goLive: @MainActor () -> Void
    let toggleMute: @MainActor () -> Void
    let toggleStats: @MainActor () -> Void
    let switchEngine: @MainActor (TVPlaybackEngine) -> Void
    let lastChannel: @MainActor () -> Void
    let closePlayer: @MainActor () -> Void
    let back: @MainActor () -> Void
    let revealControls: @MainActor () -> Void
    let toggleOptions: @MainActor () -> Void
    let hasVisibleOverlay: @MainActor () -> Bool
    let navigateOverlay: @MainActor (MoveCommandDirection) -> Bool
}

/// Advertises this Apple TV over local Wi-Fi (`_lineup-remote._tcp`) while Lineup
/// is active so Lineup on iPhone can control playback, switch tabs, type into Search,
/// and hand off streams.
@MainActor @Observable
final class TVRemoteHost {
    static let shared = TVRemoteHost()

    private struct FocusedAction {
        let id: UUID
        let select: @MainActor () -> Void
        let hold: (@MainActor () -> Void)?
        let move: (@MainActor (MoveCommandDirection) -> Bool)?
    }

    private struct ModalNavigator {
        let id: UUID
        let move: @MainActor (MoveCommandDirection) -> Bool
        let select: @MainActor () -> Bool
    }

    var activeTab: Int = 0 {
        didSet { if activeTab != oldValue { broadcastState(force: true) } }
    }
    var searchQuery: String = "" {
        didSet { if searchQuery != oldValue { broadcastState(force: true) } }
    }

    @ObservationIgnored var onSelectTab: (@MainActor (Int) -> Void)?
    @ObservationIgnored var onBackToTabs: (@MainActor () -> Void)?
    @ObservationIgnored var onSearchQuery: (@MainActor (String) -> Void)?
    @ObservationIgnored var onHandoff: (@MainActor (TVRemoteHandoffRequest) -> Void)?
    @ObservationIgnored var onTuneFavorite: (@MainActor (Int, String, URL) -> Void)?

    @ObservationIgnored private let queue = DispatchQueue(label: "com.nulldev85.lineup.tvremote.host")
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections: [UUID: NWConnection] = [:]
    @ObservationIgnored private var activePlayerID: UUID?
    @ObservationIgnored private var playerBridge: TVRemotePlayerBridge?
    @ObservationIgnored private var playerSnapshot: TVRemotePlayerSnapshot?
    @ObservationIgnored private var focusedAction: FocusedAction?
    @ObservationIgnored private var modalNavigator: ModalNavigator?
    @ObservationIgnored private var lastBroadcastAt: TimeInterval = 0
    @ObservationIgnored private var lastBroadcastState: TVRemoteState?
    @ObservationIgnored private var pendingHandoffTask: Task<Void, Never>?

    private init() {}

    func registerFocusedAction(
        id: UUID,
        select: @escaping @MainActor () -> Void,
        hold: (@MainActor () -> Void)? = nil,
        move: (@MainActor (MoveCommandDirection) -> Bool)? = nil
    ) {
        focusedAction = FocusedAction(id: id, select: select, hold: hold, move: move)
    }

    func unregisterFocusedAction(id: UUID) {
        if focusedAction?.id == id {
            focusedAction = nil
        }
    }

    func registerModalNavigator(
        id: UUID,
        move: @escaping @MainActor (MoveCommandDirection) -> Bool,
        select: @escaping @MainActor () -> Bool
    ) {
        modalNavigator = ModalNavigator(id: id, move: move, select: select)
    }

    func unregisterModalNavigator(id: UUID) {
        if modalNavigator?.id == id {
            modalNavigator = nil
        }
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = false
            let newListener = try NWListener(using: params)
            let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
            newListener.service = NWListener.Service(
                name: name.isEmpty ? "Apple TV" : name,
                type: TVRemoteProtocol.serviceType
            )
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.accept(connection)
                }
            }
            newListener.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor [weak self] in
                        self?.stop()
                    }
                }
            }
            newListener.start(queue: queue)
            listener = newListener
        } catch {
            listener = nil
        }
    }

    func stop() {
        pendingHandoffTask?.cancel()
        pendingHandoffTask = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
    }

    func attachPlayer(id: UUID, bridge: TVRemotePlayerBridge, snapshot: TVRemotePlayerSnapshot) {
        activePlayerID = id
        playerBridge = bridge
        playerSnapshot = snapshot
        broadcastState(force: true)
    }

    func updatePlayer(id: UUID, snapshot: TVRemotePlayerSnapshot) {
        guard activePlayerID == id else { return }
        let old = playerSnapshot
        playerSnapshot = snapshot
        let majorChanged = old == nil
            || old?.isPlaying != snapshot.isPlaying
            || old?.isLive != snapshot.isLive
            || old?.isMuted != snapshot.isMuted
            || old?.title != snapshot.title
            || old?.subtitle != snapshot.subtitle
            || old?.artworkURL != snapshot.artworkURL
            || old?.engine != snapshot.engine
            || old?.statsAvailable != snapshot.statsAvailable
            || old?.statsShown != snapshot.statsShown
            || old?.lastChannelName != snapshot.lastChannelName
        broadcastState(force: majorChanged)
    }

    func detachPlayer(id: UUID) {
        guard activePlayerID == id else { return }
        activePlayerID = nil
        playerBridge = nil
        playerSnapshot = nil
        broadcastState(force: true)
    }

    private func currentState() -> TVRemoteState {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let engines = TVPlaybackEngine.allCases.map {
            TVRemoteEngineOption(id: $0.rawValue, title: Self.shortEngineTitle($0))
        }
        if let snap = playerSnapshot {
            return TVRemoteState(
                tvName: name.isEmpty ? "Apple TV" : name,
                activeTab: activeTab,
                isPlayerOpen: true,
                isPlaying: snap.isPlaying,
                isLive: snap.isLive,
                isMuted: snap.isMuted,
                title: snap.title,
                subtitle: snap.subtitle,
                artworkURL: snap.artworkURL,
                elapsed: snap.elapsed,
                duration: snap.duration,
                engine: snap.engine.rawValue,
                engineTitle: Self.shortEngineTitle(snap.engine),
                availableEngines: engines,
                statsAvailable: snap.statsAvailable,
                statsShown: snap.statsShown,
                lastChannelName: snap.lastChannelName,
                searchQuery: searchQuery
            )
        }
        return TVRemoteState(
            tvName: name.isEmpty ? "Apple TV" : name,
            activeTab: activeTab,
            isPlayerOpen: false,
            availableEngines: engines,
            searchQuery: searchQuery
        )
    }

    private static func shortEngineTitle(_ engine: TVPlaybackEngine) -> String {
        switch engine {
        case .aether: "Aether"
        case .vlc: "VLC"
        case .mpv: "MPV"
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let snapshot = self.currentState()
                    TVRemoteWire.send(snapshot, on: connection)
                    self.receiveLoop(id: id, connection: connection)
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.connections.removeValue(forKey: id)
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(id: UUID, connection: NWConnection) {
        TVRemoteWire.receiveNext(TVRemoteCommand.self, on: connection) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.connections[id] != nil else { return }
                switch result {
                case .success(let command):
                    self.handle(command)
                    self.receiveLoop(id: id, connection: connection)
                case .failure(let error):
                    // Ignore unknown/unrecognized commands cleanly without killing a live session.
                    if let wireError = error as? TVRemoteWireError, wireError == .decodeFailed {
                        self.receiveLoop(id: id, connection: connection)
                        return
                    }
                    connection.cancel()
                    self.connections.removeValue(forKey: id)
                }
            }
        }
    }

    private func broadcastState(force: Bool) {
        guard !connections.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let state = currentState()
        if !force {
            if state == lastBroadcastState { return }
            if now - lastBroadcastAt < 1.0 { return }
        }
        lastBroadcastAt = now
        lastBroadcastState = state
        for connection in connections.values {
            TVRemoteWire.send(state, on: connection)
        }
    }

    private func handle(_ command: TVRemoteCommand) {
        switch command {
        case .playPause:
            playerBridge?.playPause()
        case .seekBy(let seconds):
            playerBridge?.seekBy(seconds)
        case .goLive:
            playerBridge?.goLive()
        case .toggleMute:
            playerBridge?.toggleMute()
        case .toggleStats:
            playerBridge?.toggleStats()
        case .switchEngine(let raw):
            if let engine = TVPlaybackEngine(rawValue: raw) {
                playerBridge?.switchEngine(engine)
            }
        case .lastChannel:
            playerBridge?.lastChannel()
        case .closePlayer:
            playerBridge?.closePlayer()
        case .selectTab(let tag):
            guard [0, 1, 2, 3, 4].contains(tag) else { return }
            if playerBridge != nil {
                playerBridge?.closePlayer()
            }
            onSelectTab?(tag)
        case .setSearchQuery(let query):
            if playerBridge != nil {
                playerBridge?.closePlayer()
            }
            searchQuery = query
            onSelectTab?(4)
            onSearchQuery?(query)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                TVRemoteNavigator.applySearchText(query)
            }
        case .tuneFavorite(let streamID, let name, let rawURL):
            guard let url = TVRemoteProtocol.allowedStreamURL(from: rawURL) else { return }
            scheduleLaunch { [weak self] in
                self?.onTuneFavorite?(streamID, name, url)
            }
        case .handoff(let title, let subtitle, let rawURL, let isLive, let position, let media):
            guard let url = TVRemoteProtocol.allowedStreamURL(from: rawURL) else { return }
            let request = TVRemoteHandoffRequest(
                title: title.isEmpty ? "Live TV" : title,
                subtitle: subtitle,
                urls: [url],
                isLive: isLive,
                initialPosition: !isLive && position > 1 ? position : nil,
                channelID: nil,
                channel: nil,
                media: media
            )
            scheduleLaunch { [weak self] in
                self?.onHandoff?(request)
            }
        case .navigate(let navAction):
            handleNavigation(navAction)
        }
    }

    private func handleNavigation(_ action: TVRemoteNavAction) {
        if let modal = modalNavigator {
            switch action {
            case .up, .down, .left, .right:
                if let dir = Self.moveDirection(for: action), modal.move(dir) {
                    return
                }
            case .select:
                if modal.select() { return }
            case .back, .holdSelect:
                break
            }
        }

        if let bridge = playerBridge {
            switch action {
            case .back:
                bridge.back()
                return
            case .left:
                if !bridge.hasVisibleOverlay() {
                    bridge.seekBy(-15)
                    return
                }
                if bridge.navigateOverlay(.left) { return }
            case .right:
                if !bridge.hasVisibleOverlay() {
                    bridge.seekBy(15)
                    return
                }
                if bridge.navigateOverlay(.right) { return }
            case .up:
                if !bridge.hasVisibleOverlay() {
                    bridge.revealControls()
                    return
                }
                if bridge.navigateOverlay(.up) { return }
            case .down:
                if !bridge.hasVisibleOverlay() {
                    bridge.revealControls()
                    return
                }
                if bridge.navigateOverlay(.down) { return }
            case .select:
                if !bridge.hasVisibleOverlay() {
                    bridge.revealControls()
                    return
                }
            case .holdSelect:
                bridge.toggleOptions()
                return
            }
        }

        switch action {
        case .up, .down, .left, .right:
            if let move = focusedAction?.move, let dir = Self.moveDirection(for: action), move(dir) {
                return
            }
            TVRemoteNavigator.moveFocus(action)
        case .select:
            TVRemoteNavigator.activateFocusedItem { [weak self] in
                guard let action = self?.focusedAction?.select else { return false }
                action()
                return true
            }
        case .holdSelect:
            focusedAction?.hold?()
        case .back:
            TVRemoteNavigator.performBack(onBackToTabs: onBackToTabs)
        }
    }

    private static func moveDirection(for action: TVRemoteNavAction) -> MoveCommandDirection? {
        switch action {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        default: nil
        }
    }

    /// Closes any currently presented player first so a remote handoff or favorite
    /// tune never collides with an existing full-screen cover.
    private func scheduleLaunch(_ action: @escaping @MainActor () -> Void) {
        pendingHandoffTask?.cancel()
        if let bridge = playerBridge {
            bridge.closePlayer()
            pendingHandoffTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                action()
            }
        } else {
            action()
        }
    }
}
#endif
