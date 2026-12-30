import Foundation

/// A channel's first picture, held still.
///
/// The player shows a channel's first frame and then waits, for sound and
/// picture together, until it judges that enough has arrived to keep going.
/// AetherEngine cuts that wait short, but only looks once, as it begins. When
/// too little was in by then the picture stood frozen for seconds, long after
/// plenty had arrived. This is what decides it on every later look.
enum LiveStartHold {
    /// Seconds of sound and picture that are enough to start on.
    static let enough = 2.5
    /// A picture still for less than this is not worth a line in the log.
    static let worthNoting = 0.5

    /// What is loaded from the playhead on, without a gap.
    static func loaded(from playhead: Double, in ranges: [(start: Double, end: Double)]) -> Double {
        guard playhead.isFinite else { return 0 }
        var end = playhead
        for range in ranges.sorted(by: { $0.start < $1.start })
        where range.start.isFinite && range.end.isFinite && range.start <= end + 0.1 {
            end = max(end, range.end)
        }
        return end - playhead
    }

    static func note(heldFor held: Double, loaded: Double, startedEarly: Bool) -> String? {
        guard held >= worthNoting else { return nil }
        return String(format: "The first picture stood still for %.1f s. ", held)
            + (startedEarly ? "Started it" : "AetherEngine started it")
            + String(format: " with %.1f s loaded", loaded)
    }
}
