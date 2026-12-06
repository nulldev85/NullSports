import CoreGraphics
import Foundation
import Network

/// Shared local-network protocol for controlling Lineup on Apple TV from Lineup on iPhone.
enum TVRemoteProtocol {
    static let serviceType = "_lineup-remote._tcp"
    static let maxFrameBytes = 256 * 1024
    static let currentVersion = 2

    /// Only allow HTTP/HTTPS playback URLs from the local network remote.
    static func allowedStreamURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    static func tabTitle(for tag: Int) -> String {
        switch tag {
        case 0: "Sports"
        case 1: "TV Guide"
        case 2: "Library"
        case 4: "Search"
        case 3: "Settings"
        default: "Lineup"
        }
    }
}

struct TVRemoteEngineOption: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
}

/// Directional & button navigation inputs sent from the iPhone remote touchpad / controls.
enum TVRemoteNavAction: String, Codable, Equatable, Sendable, CaseIterable {
    case up
    case down
    case left
    case right
    case select
    case holdSelect
    case back
}

/// Pure focus-navigation geometry used on tvOS to pick the next focusable item
/// in a requested direction (mirrors Apple's directional cone + overlap weighting).
struct TVRemoteFocusBox: Equatable, Sendable {
    let id: Int
    let rect: CGRect
}

enum TVRemoteFocusGeometry {
    static func bestCandidate(
        from current: CGRect?,
        direction: TVRemoteNavAction,
        in candidates: [TVRemoteFocusBox]
    ) -> Int? {
        guard !candidates.isEmpty else { return nil }
        guard let current else {
            // Nothing focused yet: prefer top-left item on screen.
            return candidates.min { lhs, rhs in
                if abs(lhs.rect.minY - rhs.rect.minY) > 24 {
                    return lhs.rect.minY < rhs.rect.minY
                }
                return lhs.rect.minX < rhs.rect.minX
            }?.id
        }

        var bestID: Int?
        var bestScore = Double.greatestFiniteMagnitude

        for candidate in candidates {
            let r = candidate.rect
            guard r.width >= 2, r.height >= 2 else { continue }

            let primaryDelta: Double
            let primaryGap: Double
            let secondaryGap: Double
            let centerDelta: Double

            switch direction {
            case .up:
                primaryDelta = Double(current.midY - r.midY)
                guard primaryDelta > 4, r.midY < current.minY + 4, r.maxY < current.maxY - 12 else { continue }
                primaryGap = max(0, Double(current.minY - r.maxY))
                secondaryGap = intervalGap(aMin: current.minX, aMax: current.maxX, bMin: r.minX, bMax: r.maxX)
                centerDelta = abs(Double(r.midX - current.midX))

            case .down:
                primaryDelta = Double(r.midY - current.midY)
                guard primaryDelta > 4, r.midY > current.maxY - 4, r.minY > current.minY + 12 else { continue }
                primaryGap = max(0, Double(r.minY - current.maxY))
                secondaryGap = intervalGap(aMin: current.minX, aMax: current.maxX, bMin: r.minX, bMax: r.maxX)
                centerDelta = abs(Double(r.midX - current.midX))

            case .left:
                primaryDelta = Double(current.midX - r.midX)
                guard primaryDelta > 4, r.midX < current.minX + 4, r.maxX < current.maxX - 12 else { continue }
                primaryGap = max(0, Double(current.minX - r.maxX))
                secondaryGap = intervalGap(aMin: current.minY, aMax: current.maxY, bMin: r.minY, bMax: r.maxY)
                centerDelta = abs(Double(r.midY - current.midY))

            case .right:
                primaryDelta = Double(r.midX - current.midX)
                guard primaryDelta > 4, r.midX > current.maxX - 4, r.minX > current.minX + 12 else { continue }
                primaryGap = max(0, Double(r.minX - current.maxX))
                secondaryGap = intervalGap(aMin: current.minY, aMax: current.maxY, bMin: r.minY, bMax: r.maxY)
                centerDelta = abs(Double(r.midY - current.midY))

            case .select, .holdSelect, .back:
                return nil
            }

            // Strongly prefer items aligned with the current row/column (secondaryGap == 0),
            // breaking ties by nearest primary edge and center alignment.
            let score = primaryGap * 1.15 + primaryDelta * 0.25 + secondaryGap * 3.8 + centerDelta * 0.18
            if score < bestScore {
                bestScore = score
                bestID = candidate.id
            }
        }

        return bestID
    }

    private static func intervalGap(aMin: CGFloat, aMax: CGFloat, bMin: CGFloat, bMax: CGFloat) -> Double {
        if aMax < bMin { return Double(bMin - aMax) }
        if bMax < aMin { return Double(aMin - bMax) }
        return 0
    }
}

/// Live snapshot pushed from Apple TV to connected iPhone remotes.
struct TVRemoteState: Codable, Equatable, Sendable {
    var tvName: String
    var activeTab: Int
    var isPlayerOpen: Bool
    var isPlaying: Bool
    var isLive: Bool
    var isMuted: Bool
    var title: String?
    var subtitle: String?
    var artworkURL: String?
    var elapsed: Double
    var duration: Double
    var engine: String?
    var engineTitle: String?
    var availableEngines: [TVRemoteEngineOption]
    var statsAvailable: Bool
    var statsShown: Bool
    var lastChannelName: String?
    var searchQuery: String
    var protocolVersion: Int?

    init(
        tvName: String = "Apple TV",
        activeTab: Int = 0,
        isPlayerOpen: Bool = false,
        isPlaying: Bool = false,
        isLive: Bool = true,
        isMuted: Bool = false,
        title: String? = nil,
        subtitle: String? = nil,
        artworkURL: String? = nil,
        elapsed: Double = 0,
        duration: Double = 0,
        engine: String? = nil,
        engineTitle: String? = nil,
        availableEngines: [TVRemoteEngineOption] = [],
        statsAvailable: Bool = false,
        statsShown: Bool = false,
        lastChannelName: String? = nil,
        searchQuery: String = "",
        protocolVersion: Int? = TVRemoteProtocol.currentVersion
    ) {
        self.tvName = tvName
        self.activeTab = activeTab
        self.isPlayerOpen = isPlayerOpen
        self.isPlaying = isPlaying
        self.isLive = isLive
        self.isMuted = isMuted
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.elapsed = elapsed
        self.duration = duration
        self.engine = engine
        self.engineTitle = engineTitle
        self.availableEngines = availableEngines
        self.statsAvailable = statsAvailable
        self.statsShown = statsShown
        self.lastChannelName = lastChannelName
        self.searchQuery = searchQuery
        self.protocolVersion = protocolVersion
    }
}

/// Optional server/item context carried with a playback handoff so Apple TV
/// can resolve its own fresh playback session (e.g. a new AIOStreams/Jellyfin
/// PlaySessionId or a fresh Silo lease) instead of reusing iPhone's expired URL.
struct TVRemoteHandoffMedia: Codable, Equatable, Sendable {
    var serverURL: String?
    var serverBrand: String?
    var itemID: String?
    var mediaSourceID: String?
    var siloFileID: String?
    var expectedDuration: Double?
}

/// Commands sent from iPhone Remote sheet to Apple TV.
enum TVRemoteCommand: Codable, Equatable, Sendable {
    case playPause
    case seekBy(Double)
    case goLive
    case toggleMute
    case toggleStats
    case switchEngine(String)
    case lastChannel
    case closePlayer
    case selectTab(Int)
    case setSearchQuery(String)
    case tuneFavorite(streamID: Int, name: String, url: String)
    case handoff(title: String, subtitle: String?, url: String, isLive: Bool, position: Double, media: TVRemoteHandoffMedia? = nil)
    case navigate(TVRemoteNavAction)
}

enum TVRemoteWireError: Error, Equatable {
    case frameTooLarge
    case closed
    case malformedHeader
    case decodeFailed
}

/// Length-prefixed (4-byte big-endian UInt32) JSON framing over a local TCP NWConnection.
enum TVRemoteWire {
    static func encodeFrame(_ payload: Data) throws -> Data {
        guard payload.count <= TVRemoteProtocol.maxFrameBytes else {
            throw TVRemoteWireError.frameTooLarge
        }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    static func decodeFrameLength(_ header: Data) throws -> Int {
        guard header.count == 4 else { throw TVRemoteWireError.malformedHeader }
        var raw: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &raw) { header.copyBytes(to: $0) }
        let count = Int(UInt32(bigEndian: raw))
        guard count > 0, count <= TVRemoteProtocol.maxFrameBytes else {
            throw TVRemoteWireError.frameTooLarge
        }
        return count
    }

    static func send<T: Encodable>(
        _ value: T,
        on connection: NWConnection,
        completion: (@Sendable (Error?) -> Void)? = nil
    ) {
        do {
            let payload = try JSONEncoder().encode(value)
            let frame = try encodeFrame(payload)
            connection.send(content: frame, completion: .contentProcessed { error in
                completion?(error)
            })
        } catch {
            completion?(error)
        }
    }

    static func receiveNext<T: Decodable & Sendable>(
        _ type: T.Type,
        on connection: NWConnection,
        handler: @escaping @Sendable (Result<T, Error>) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, isComplete, error in
            if let error {
                handler(.failure(error))
                return
            }
            guard let data, data.count == 4 else {
                handler(.failure(isComplete ? TVRemoteWireError.closed : TVRemoteWireError.malformedHeader))
                return
            }
            let length: Int
            do {
                length = try decodeFrameLength(data)
            } catch {
                handler(.failure(error))
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, bodyComplete, bodyError in
                if let bodyError {
                    handler(.failure(bodyError))
                    return
                }
                guard let body, body.count == length else {
                    handler(.failure(bodyComplete ? TVRemoteWireError.closed : TVRemoteWireError.malformedHeader))
                    return
                }
                do {
                    let decoded = try JSONDecoder().decode(T.self, from: body)
                    handler(.success(decoded))
                } catch {
                    handler(.failure(TVRemoteWireError.decodeFailed))
                }
            }
        }
    }
}
