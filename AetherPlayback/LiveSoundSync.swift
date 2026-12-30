import Foundation

/// How far a live channel's sound has run ahead of its picture.
///
/// Apple's player plays a channel's sound as one unbroken run of samples and
/// doesn't look at its timestamps, so a scrap of sound the provider lost is
/// not left silent: everything after it plays that much early, and the losses
/// add up until something starts the sound over. AetherEngine fills those
/// holes for a film but not for a channel. This adds them up as the playhead
/// passes them, and says when the sound is worth putting back in step.
struct LiveSoundSync {
    /// Less than half a frame of sound: rounding, not a loss.
    static let smallestHole = 0.010
    /// Nothing this long is a hole. The channel's clock started over, and the
    /// player starts the sound over with it.
    static let clockChange = 9.0
    static let clockStepBack = 1.5
    /// Sound this early is noticed on a face that is talking.
    static let noticeable = 0.1
    /// How long a repair counts towards leaving the next one longer.
    static let remembers: TimeInterval = 600

    private struct Step { let at: Double; let from: Double; let amount: Double? }
    private var steps: [Step] = []
    private var heardTo: Double?
    private var playhead: Double?
    private var lastHoleAt: TimeInterval?
    private var earlySince: TimeInterval?
    private var realignments: [TimeInterval] = []
    /// Seconds the sound is ahead of the picture on screen.
    private(set) var lead = 0.0
    /// For the log: how long there was sound to compare, and the most it was
    /// ever ahead, over everything played since the channel was chosen.
    private(set) var checked: TimeInterval = 0
    private(set) var mostLead = 0.0
    private var lastLook: TimeInterval?

    /// A stretch of the channel's sound, in the order it plays. It arrives
    /// some seconds before it is played. `broken` is one that doesn't follow
    /// on from the last, though nothing says whether any sound was lost.
    mutating func heard(at start: Double, seconds: Double, broken: Bool) {
        guard start.isFinite, seconds.isFinite, seconds > 0 else { return }
        defer { heardTo = start + seconds }
        guard let heardTo else { return }
        let gap = start - heardTo
        if gap >= Self.clockChange || gap <= -Self.clockStepBack {
            steps.append(Step(at: start, from: heardTo, amount: nil))
        } else if gap >= Self.smallestHole {
            // Broken off behind the playhead, the sound was only not looked at.
            if broken, playhead.map({ $0 >= heardTo }) ?? true { return }
            steps.append(Step(at: start, from: heardTo, amount: gap))
        }
    }

    /// Where the picture has got to, which decides which holes have been heard.
    mutating func advance(to playhead: Double, now: TimeInterval) {
        guard playhead.isFinite else { return }
        self.playhead = playhead
        // Past the last sound read, there is nothing to say about it.
        if let heardTo, playhead <= heardTo + 1, let lastLook { checked += min(max(0, now - lastLook), 2) }
        lastLook = now
        while let step = steps.first {
            if let amount = step.amount {
                guard playhead >= step.at else { break }
                lead += amount
                mostLead = max(mostLead, lead)
                lastHoleAt = now
            } else {
                // The clock may have gone back, so being past the place is not
                // enough: the picture has to be nearer to it than to the old one.
                guard playhead >= step.at, abs(playhead - step.at) < abs(playhead - step.from) else { break }
                lead = 0
            }
            steps.removeFirst()
        }
        if lead >= Self.noticeable { earlySince = earlySince ?? now } else { earlySince = nil }
    }

    /// How early the sound is, when now is the time to put it back in step.
    /// Losses come in bursts: one is let finish, so it is put right once. A
    /// channel that keeps losing sound is put right less and less often,
    /// because each time costs a flicker.
    func realignmentDue(now: TimeInterval) -> Double? {
        guard let earlySince, let playhead else { return nil }
        if let last = realignments.last, now - last < spacing(now: now) { return nil }
        let moreComing = steps.first.map { $0.at - playhead < 1.5 } ?? false
        let settled = !moreComing && now - (lastHoleAt ?? 0) >= 1
        return settled || now - earlySince >= 8 ? lead : nil
    }

    private func spacing(now: TimeInterval) -> TimeInterval {
        switch realignments.filter({ now - $0 < Self.remembers }).count {
        case 0..<4: 12
        case 4..<8: 30
        default: 60
        }
    }

    /// The sound was started over at the picture.
    mutating func realigned(now: TimeInterval) {
        realignments = realignments.filter { now - $0 < Self.remembers } + [now]
        lead = 0
        earlySince = nil
    }

    /// The player started the sound over by itself.
    mutating func startedOver() {
        lead = 0
        earlySince = nil
    }

    /// The channel was opened again, which starts everything over but how
    /// often its sound has been put right.
    mutating func reopened() {
        let kept = (realignments, checked, mostLead)
        self = LiveSoundSync()
        (realignments, checked, mostLead) = kept
    }

    /// What to say of the sound when the channel is left. Nil for one only
    /// passed through.
    func summary(watchedFor watched: TimeInterval) -> String? {
        guard watched >= 15 else { return nil }
        guard checked >= 5 else { return "The sound couldn't be checked on this channel" }
        let seconds = Int(checked)
        let time = seconds >= 3_600
            ? String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        return "Sound checked for " + time + (mostLead >= Self.smallestHole
            ? String(format: ", never more than %.2f s off", mostLead) : ", in step the whole time")
    }
}

/// The breaks in a channel's clock that AetherEngine says it could not carry
/// its sound across. The wrong timing is then in the stream it hands the
/// player, so only opening the channel again puts it right.
///
/// These are read from the engine's own log lines, which can be reworded in
/// any release: read them again when its version changes.
struct LiveSoundBreaks {
    static let readForEngine = "7.87.0"
    /// The picture's clock normally follows the sound's within a few seconds.
    static let pictureFollowsWithin: TimeInterval = 8
    static let mostReopens = 3
    static let reopenSpacing: TimeInterval = 60

    private var soundAlone: TimeInterval?
    private var broken = false
    private var reopens: [TimeInterval] = []

    /// Whether a line is one `note` acts on, for the threads that log.
    static func matters(_ line: String) -> Bool {
        line.contains("HLSSegmentProducer") && line.contains("rebase")
    }

    mutating func note(_ line: String, now: TimeInterval) {
        if line.contains("A/V sync is lost from") || line.contains("shift override expired unapplied")
            || line.contains("audio rebase inherit re-anchored") {
            broken = true
        } else if line.contains("audio timeline rebase (live)") {
            // A jump forward is sound that never came. Unless the picture
            // makes the same jump, the sound is ahead by all of it.
            soundAlone = line.contains("(independent)") && !line.contains("jumpTicks=-") ? now : nil
        } else if line.contains("video timeline rebase (live)") || line.contains("audio rebase corrected") {
            soundAlone = nil
        }
    }

    func reopenDue(now: TimeInterval) -> Bool {
        guard broken || soundAlone.map({ now - $0 >= Self.pictureFollowsWithin }) == true,
              reopens.count < Self.mostReopens else { return false }
        return reopens.last.map { now - $0 >= Self.reopenSpacing } ?? true
    }

    mutating func reopened(now: TimeInterval) {
        reopens.append(now)
        broken = false
        soundAlone = nil
    }
}
