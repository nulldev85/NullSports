import AVFoundation
import AetherEngine

/// Starts a channel held on its first picture as soon as it can be. Once only,
/// and never after it has moved: from there the player's own waiting is right.
@MainActor
final class AetherLiveStart {
    private let engine: AetherEngine
    /// Whether the player's own wait is left to run its course.
    private let patient: Bool
    private var pictureAt: TimeInterval?
    private var loaded = 0.0
    private var startedEarly = false

    init(engine: AetherEngine, patient: Bool) {
        self.engine = engine
        self.patient = patient
    }

    /// Looks at the channel now. `ready` is whether it has been told to play.
    /// True once there is nothing left to look for.
    func look(ready: Bool) async -> Bool {
        if pictureAt == nil, engine.hasFirstFrameReadyForDisplay { pictureAt = LiveSoundMeter.now }
        if hasMoved { return true }
        guard ready, !startedEarly, let player = engine.currentAVPlayer, let item = player.currentItem,
              !player.isExternalPlaybackActive else { return false }
        let look = await PlayerLook.at(player, item)
        guard !Task.isCancelled, !hasMoved, player.currentItem === item else { return false }
        if look.playable { loaded = look.loaded }
        guard !patient, look.playable, look.holding, look.loaded >= LiveStartHold.enough,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return false }
        startedEarly = true
        player.playImmediately(atRate: 1)
        return false
    }

    var note: String? {
        guard hasMoved, let pictureAt else { return nil }
        return LiveStartHold.note(heldFor: LiveSoundMeter.now - pictureAt, loaded: loaded, startedEarly: startedEarly)
    }

    private var hasMoved: Bool { engine.playbackPhase == .playing || engine.playbackPhase == .rebuffering }
}

/// The player's own account of a wait. Read off the main thread: a player
/// short of data can take a long time to answer.
private struct PlayerLook: Sendable {
    let holding: Bool
    let playable: Bool
    let loaded: Double

    private struct Subject: @unchecked Sendable {
        let player: AVPlayer
        let item: AVPlayerItem
    }
    private static let queue = DispatchQueue(label: "Lineup.liveStart", qos: .userInitiated)

    static func at(_ player: AVPlayer, _ item: AVPlayerItem) async -> PlayerLook {
        let subject = Subject(player: player, item: item)
        return await withCheckedContinuation { answer in
            queue.async {
                let player = subject.player, item = subject.item
                let ranges = item.loadedTimeRanges.map { value -> (start: Double, end: Double) in
                    let range = value.timeRangeValue
                    return (range.start.seconds, (range.start + range.duration).seconds)
                }
                answer.resume(returning: PlayerLook(
                    holding: player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                        && player.reasonForWaitingToPlay == .toMinimizeStalls,
                    playable: item.status == .readyToPlay && !item.isPlaybackBufferEmpty,
                    loaded: LiveStartHold.loaded(from: item.currentTime().seconds, in: ranges)))
            }
        }
    }
}
