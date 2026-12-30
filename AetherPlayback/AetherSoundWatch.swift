import AVFoundation
import AetherEngine
import UIKit

/// What is known about one channel's sound, kept by the threads that read it
/// and log about it, and looked at from the main one.
final class LiveSoundMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var sync = LiveSoundSync()
    private var breaks = LiveSoundBreaks()

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func heard(_ sound: AudioTapBuffer) {
        let seconds = Double(sound.buffer.frameLength) / sound.buffer.format.sampleRate
        locked { sync.heard(at: sound.sourceTime, seconds: seconds, broken: sound.discontinuity) }
    }
    func note(_ line: String) { locked { breaks.note(line, now: Self.now) } }
    func advance(to playhead: Double) { locked { sync.advance(to: playhead, now: Self.now) } }
    var realignmentDue: Double? { locked { sync.realignmentDue(now: Self.now) } }
    var reopenDue: Bool { locked { breaks.reopenDue(now: Self.now) } }
    func realigned() { locked { sync.realigned(now: Self.now) } }
    /// The player started the sound over by itself.
    func startedOver() { locked { sync.startedOver() } }
    func soundEnded() { locked { sync.reopened() } }
    func summary(watchedFor watched: TimeInterval) -> String? { locked { sync.summary(watchedFor: watched) } }
    func reopened() { locked { sync.reopened(); breaks.reopened(now: Self.now) } }
}

/// AetherEngine has one log for every player it runs, and its lines don't say
/// which player they are about. They are passed on only while a single channel
/// is open, so split screen never has the wrong one opened again.
enum AetherSoundLog {
    private static let lock = NSLock()
    private static var meters: [ObjectIdentifier: LiveSoundMeter] = [:]
    private static var listening = false

    static func watch(_ id: ObjectIdentifier, _ meter: LiveSoundMeter) {
        lock.lock()
        meters[id] = meter
        let starts = !listening
        listening = true
        lock.unlock()
        guard starts else { return }
        EngineLog.structuredHandler = { line, category, _ in
            guard category == .session, LiveSoundBreaks.matters(line) else { return }
            AetherSoundLog.onlyMeter?.note(line)
        }
    }

    private static var onlyMeter: LiveSoundMeter? {
        lock.lock()
        defer { lock.unlock() }
        return meters.count == 1 ? meters.values.first : nil
    }

    static func leave(_ id: ObjectIdentifier) {
        lock.lock()
        meters[id] = nil
        lock.unlock()
    }
}

/// Keeps a live channel's sound with its picture. See `LiveSoundSync` for why
/// it drifts; seeking to where the picture already is starts the sound over
/// from its timestamps, which is all that pressing Live did for it.
@MainActor
final class AetherSoundWatch {
    enum Repair { case realign(Double), reopen }

    private let engine: AetherEngine
    private let meter = LiveSoundMeter()
    private var reader: Task<Void, Never>?
    private var readAgainAt: TimeInterval = 0
    private weak var item: AVPlayerItem?
    private var saidUncheckable = false
    private var timedByEngine = false
    private let startedAt = LiveSoundMeter.now

    init(engine: AetherEngine) {
        self.engine = engine
        AetherSoundLog.watch(ObjectIdentifier(self), meter)
    }

    deinit {
        reader?.cancel()
        AetherSoundLog.leave(ObjectIdentifier(self))
    }

    /// Looks at the sound now. `audible` is whether anyone would hear a
    /// repair's worth: until then the lead is only added up.
    func check(audible: Bool) -> Repair? {
        guard engine.isSessionReady else { return nil }
        // The engine's other routes time each piece of sound themselves.
        timedByEngine = engine.videoRoute != .loopback
        guard !timedByEngine else { return nil }
        if reader == nil, LiveSoundMeter.now >= readAgainAt { read() }
        if let current = engine.currentAVPlayerItem, current !== item {
            if item != nil { meter.startedOver() }
            item = current
        }
        meter.advance(to: engine.sourceTime)
        guard audible else { return nil }
        if meter.reopenDue { return .reopen }
        return meter.realignmentDue.map(Repair.realign)
    }

    /// Sound the engine converts as it plays comes out with its holes closed
    /// up, so there is nothing left to measure. Said once, for the log.
    func uncheckable() -> Bool {
        guard !saidUncheckable, engine.liveTelemetry?.audioBridgeBitrateMbps != nil else { return false }
        saidUncheckable = true
        return true
    }

    /// What to say of the sound as the channel is left, so that a log with no
    /// repairs in it still shows whether anything was looking.
    var summary: String? {
        guard !saidUncheckable else { return nil }
        let watched = LiveSoundMeter.now - startedAt
        if timedByEngine { return watched >= 15 ? "AetherEngine timed this channel's sound itself" : nil }
        return meter.summary(watchedFor: watched)
    }

    /// Puts the sound back at the picture. False if the player has no place
    /// to seek to yet.
    func realign() async -> Bool {
        guard let edge = engine.currentItemLiveEdgeTime else { return false }
        let behind = edge - engine.currentTime
        guard behind.isFinite else { return false }
        meter.realigned()
        // The clock is read ten times a second; a tenth on makes up for that,
        // so nothing is shown twice.
        await engine.seekToLiveEdge(offsetSeconds: max(0, behind - 0.1))
        return true
    }

    func reopen() async throws {
        meter.reopened()
        try await engine.reloadAtCurrentPosition()
    }

    private func read() {
        let stream = engine.installAudioTap()
        guard engine.audioTapHasDeliverySource else {
            readAgainAt = LiveSoundMeter.now + 5
            return
        }
        let meter = meter
        reader = Task.detached(priority: .utility) { [weak self] in
            for await sound in stream { meter.heard(sound) }
            // The engine rebuilt the channel, which started its sound over.
            meter.soundEnded()
            await self?.readerEnded()
        }
    }

    private func readerEnded() {
        reader = nil
        readAgainAt = LiveSoundMeter.now + 1
    }
}
