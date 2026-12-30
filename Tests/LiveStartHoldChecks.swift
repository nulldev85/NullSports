import Foundation

@main
enum LiveStartHoldChecks {
    static func main() {
        func loaded(_ playhead: Double, _ ranges: [(Double, Double)]) -> Double {
            LiveStartHold.loaded(from: playhead, in: ranges.map { (start: $0.0, end: $0.1) })
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        precondition(loaded(10, []) == 0)
        precondition(near(loaded(10, [(8, 14)]), 4), "Only what is ahead counts")
        precondition(near(loaded(10, [(12, 14), (9, 12)]), 4), "Pieces that meet count together")
        precondition(near(loaded(10, [(9, 11), (13, 20)]), 1), "Nothing past a gap can be played yet")
        precondition(loaded(10, [(4, 9)]) == 0, "Nor what is already behind")
        precondition(loaded(10, [(14, 20)]) == 0)
        precondition(loaded(.nan, [(0, 20)]) == 0)
        precondition(near(loaded(10, [(.nan, 20), (9, 12)]), 2))
        precondition(LiveStartHold.note(heldFor: 0.3, loaded: 4, startedEarly: true) == nil)
        precondition(LiveStartHold.note(heldFor: 1.24, loaded: 2.6, startedEarly: true)
                     == "The first picture stood still for 1.2 s. Started it with 2.6 s loaded")
        precondition(LiveStartHold.note(heldFor: 5, loaded: 1.1, startedEarly: false)
                     == "The first picture stood still for 5.0 s. AetherEngine started it with 1.1 s loaded")
        print("Live start hold checks passed")
    }
}
