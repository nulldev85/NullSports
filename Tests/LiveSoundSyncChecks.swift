import Foundation

@main
enum LiveSoundSyncChecks {
    /// A channel played for `seconds`, with its sound read ten seconds ahead.
    /// Returns when the sound was put right, and by how much.
    static func play(_ seconds: Int, holes: [(at: Double, amount: Double)] = [],
                     sync: inout LiveSoundSync) -> [(at: Double, lead: Double)] {
        var fixes: [(at: Double, lead: Double)] = []
        var next = 0.0, left = holes
        for tick in 0..<(seconds * 2) {
            let now = Double(tick) / 2
            while next < now + 10 {
                if let hole = left.first, next >= hole.at { next += hole.amount; left.removeFirst() }
                sync.heard(at: next, seconds: 0.1, broken: false)
                next += 0.1
            }
            sync.advance(to: now, now: now)
            if let lead = sync.realignmentDue(now: now) {
                fixes.append((now, lead))
                sync.realigned(now: now)
            }
        }
        return fixes
    }

    static func main() {
        var sync = LiveSoundSync()
        precondition(play(3_600, sync: &sync).isEmpty, "A clean channel is never touched")

        sync = LiveSoundSync()
        precondition(play(600, holes: [(60, 0.0213), (200, 0.0213), (400, 0.0213)], sync: &sync).isEmpty,
                     "Too little to notice is left alone")

        sync = LiveSoundSync()
        var fixes = play(120, holes: [(30, 0.4)], sync: &sync)
        precondition(fixes.count == 1 && abs(fixes[0].lead - 0.4) < 0.001, "One loss is put right once")
        precondition(fixes[0].at >= 30.4 && fixes[0].at <= 34, "Only once it is heard, and soon after")

        // Losses each too small to notice add up.
        sync = LiveSoundSync()
        fixes = play(200, holes: (0..<6).map { (Double(20 + $0 * 20), 0.0213) }, sync: &sync)
        precondition(fixes.count == 1 && fixes[0].lead >= LiveSoundSync.noticeable, "Small losses add up")

        sync = LiveSoundSync()
        fixes = play(60, holes: [(20, 0.2), (21, 0.2), (22, 0.2)], sync: &sync)
        precondition(fixes.count == 1 && abs(fixes[0].lead - 0.6) < 0.001, "A burst is put right once, after it")

        // A channel that never stops losing sound is not made to flicker all day.
        sync = LiveSoundSync()
        fixes = play(3_600, holes: (1..<1_700).map { (Double($0 * 2), 0.15) }, sync: &sync)
        precondition(fixes.count >= 40 && fixes.count <= 75, "A bad channel settles to about once a minute")
        for (a, b) in zip(fixes, fixes.dropFirst()) { precondition(b.at - a.at >= 12) }

        // The channel's clock starting over is not a hole, forward or back.
        for restart in [5_000.0, 3.0] {
            sync = LiveSoundSync()
            sync.heard(at: 100, seconds: 10, broken: false)
            sync.heard(at: 110.05, seconds: 5, broken: false)
            sync.heard(at: restart, seconds: 10, broken: false)
            sync.advance(to: 112, now: 12)
            precondition(abs(sync.lead - 0.05) < 0.001, "The old clock is still on screen")
            sync.advance(to: restart + 1, now: 16)
            precondition(sync.lead == 0, "The new clock starts in step")
            precondition(sync.realignmentDue(now: 30) == nil)
        }

        // Sound that was skipped behind the playhead was not lost; a stretch
        // missing ahead of it was.
        sync = LiveSoundSync()
        sync.heard(at: 0, seconds: 10, broken: true)
        sync.advance(to: 12, now: 12)
        sync.heard(at: 14, seconds: 10, broken: true)
        sync.advance(to: 15, now: 15)
        precondition(sync.lead == 0, "Not looked at is not lost")
        sync.heard(at: 28, seconds: 10, broken: true)
        sync.advance(to: 29, now: 29)
        precondition(abs(sync.lead - 4) < 0.001, "A stretch with no sound in it was lost")
        sync.reopened()
        precondition(sync.lead == 0 && sync.realignmentDue(now: 60) == nil, "Opening again starts over")

        summaries()
        breaks()
        print("Live sound sync checks passed")
    }

    static func summaries() {
        var sync = LiveSoundSync()
        _ = play(212, sync: &sync)
        precondition(sync.summary(watchedFor: 212) == "Sound checked for 3:31, in step the whole time")
        precondition(sync.summary(watchedFor: 9) == nil, "A channel passed through says nothing")
        sync = LiveSoundSync()
        _ = play(4_000, holes: [(100, 0.0213), (900, 0.34)], sync: &sync)
        sync.reopened()
        precondition(sync.summary(watchedFor: 4_000) == "Sound checked for 1:06:39, never more than 0.36 s off",
                     "Kept through a repair and through opening again")
        sync = LiveSoundSync()
        for tick in 0..<100 { sync.advance(to: Double(tick), now: Double(tick)) }
        precondition(sync.summary(watchedFor: 100) == "The sound couldn't be checked on this channel")
        // Sound that stops being read stops counting as checked.
        sync.heard(at: 100, seconds: 10, broken: true)
        for tick in 100..<400 { sync.advance(to: Double(tick), now: Double(tick)) }
        precondition(sync.checked >= 9 && sync.checked <= 13)
    }

    static func breaks() {
        let picture = "[HLSSegmentProducer] video timeline rebase (live): jumpTicks=990000 srcDts=1"
        func sound(_ jump: Int, _ how: String) -> String {
            "[HLSSegmentProducer] audio timeline rebase (live): jumpTicks=\(jump) srcDts=1 (\(how))"
        }
        let corrected = "[HLSSegmentProducer] audio rebase corrected to video-derived shift: old=1 new=2"
        for line in [picture, sound(5, "independent"), corrected] { precondition(LiveSoundBreaks.matters(line)) }
        precondition(!LiveSoundBreaks.matters("[AudioTap] seg4 evicted, skipping"))

        var breaks = LiveSoundBreaks()
        breaks.note(picture, now: 0)
        breaks.note(sound(990_000, "video-derived"), now: 1)
        precondition(!breaks.reopenDue(now: 60), "Both clocks moving together is an ordinary ad break")
        breaks.note(sound(990_000, "independent"), now: 70)
        breaks.note(picture, now: 72)
        breaks.note(corrected, now: 72)
        precondition(!breaks.reopenDue(now: 100), "The picture following a moment later is ordinary too")
        breaks.note(sound(-990_000, "independent"), now: 110)
        precondition(!breaks.reopenDue(now: 130), "A clock set back lost no sound")
        breaks.note(sound(990_000, "independent"), now: 140)
        precondition(!breaks.reopenDue(now: 147))
        precondition(breaks.reopenDue(now: 148), "Sound that jumped alone never comes back by itself")
        breaks.reopened(now: 148)
        precondition(!breaks.reopenDue(now: 400))

        for line in ["[HLSSegmentProducer] WARNING: live video rebase with a packed-audio synth clock active; A/V sync is lost from this boundary on",
                     "[HLSSegmentProducer] audio rebase: shift override expired unapplied",
                     "[HLSSegmentProducer] audio rebase inherit re-anchored: candidate=1"] {
            precondition(LiveSoundBreaks.matters(line))
            breaks = LiveSoundBreaks()
            for round in 0..<6 {
                let now = Double(round) * 100
                breaks.note(line, now: now)
                precondition(breaks.reopenDue(now: now) == (round < 3), "Opened again at most three times")
                if round < 3 { breaks.reopened(now: now) }
            }
        }
        breaks = LiveSoundBreaks()
        breaks.reopened(now: 0)
        breaks.note("[HLSSegmentProducer] audio rebase: shift override expired unapplied", now: 5)
        precondition(!breaks.reopenDue(now: 30) && breaks.reopenDue(now: 60), "Never twice in a minute")
    }
}
