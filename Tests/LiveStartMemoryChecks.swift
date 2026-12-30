import Foundation

@main
@MainActor
enum LiveStartMemoryChecks {
    static func main() {
        let suite = "LiveStartMemoryChecks"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        func pair(_ id: Int, host: String = "one.example.invalid") -> [URL] {
            ["m3u8", "ts"].map { URL(string: "https://\(host)/live/u/p/\(id).\($0)")! }
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func order(_ urls: [URL], engine: String = "vlc", at now: Date = start) -> [String] {
            LiveStartMemory.ordered(urls, engine: engine, defaults: defaults, now: now).map(LiveStartMemory.kind)
        }
        func opened(_ url: URL, _ seconds: Double, at now: Date = start) {
            LiveStartMemory.noteStart(url, engine: "vlc", seconds: seconds, defaults: defaults, now: now)
        }
        let one = pair(1)

        precondition(order(one) == ["m3u8", "ts"], "A new provider opens in its own order")
        opened(one[0], 5)
        precondition(order(one) == ["m3u8", "ts"], "One start is not enough to go by")
        opened(one[0], 6)
        precondition(order(one) == ["ts", "m3u8"], "With the first known, the second is tried")
        opened(one[1], 2); opened(one[1], 2.5)
        precondition(order(pair(2)) == ["ts", "m3u8"], "The quicker one goes first on every channel")
        precondition(order(one, engine: "aether") == ["m3u8", "ts"], "Each engine is learned by itself")
        precondition(order(pair(1, host: "two.example.invalid")) == ["m3u8", "ts"], "And each provider")
        precondition(order([one[1], one[0]]) == ["ts", "m3u8"], "A list already put in order is left alone")
        precondition(order([one[0]]) == ["m3u8"])
        precondition(order(one, at: start.addingTimeInterval(LiveStartRecord.life + 1)) == ["m3u8", "ts"], "Old starts are forgotten")
        opened(one[0], 2.6); opened(one[0], 2.6); opened(one[0], 2.6)
        precondition(order(one) == ["m3u8", "ts"], "A sliver quicker is no reason to leave the provider's order")

        // The first gives nothing and the second plays; later the second fails.
        let two = pair(9, host: "three.example.invalid")
        LiveStartMemory.passOver(two[0], engine: "vlc", defaults: defaults, now: start)
        precondition(order(two) == ["ts", "m3u8"], "An address that showed nothing is not opened first")
        LiveStartMemory.noteFirstFailed(two[1], other: two[0], engine: "vlc", defaults: defaults)
        precondition(order(two) == ["m3u8", "ts"], "Until the one put in its place fails too")
        LiveStartMemory.passOver(two[1], engine: "vlc", defaults: defaults, now: start)
        opened(two[0], 9); opened(two[0], 9)
        precondition(order(two) == ["m3u8", "ts"], "One that did worse is not tried again for being quicker")

        // Stalls soon after starting bring back the careful start.
        let three = pair(5, host: "four.example.invalid")
        opened(three[0], 5); opened(three[0], 5); opened(three[1], 1); opened(three[1], 1)
        LiveStartMemory.noteEarlyStall(three[1], engine: "vlc", defaults: defaults, now: start)
        precondition(!LiveStartMemory.needsSteadyStart(three[1], engine: "vlc", defaults: defaults, now: start), "One stall is a hiccup")
        LiveStartMemory.noteEarlyStall(three[1], engine: "vlc", defaults: defaults, now: start)
        precondition(LiveStartMemory.needsSteadyStart(three[0], engine: "vlc", defaults: defaults, now: start))
        precondition(order(three) == ["m3u8", "ts"], "A provider that stalls is opened the way it always was")
        let nextDay = start.addingTimeInterval(LiveStartRecord.stallWindow + 1)
        precondition(!LiveStartMemory.needsSteadyStart(three[0], engine: "vlc", defaults: defaults, now: nextDay))

        // What counts as a stall soon after starting.
        func watch(_ frames: [(Double, Int)]) -> LivePlaybackHealth {
            var health = LivePlaybackHealth(now: 0)
            for (second, count) in frames {
                _ = health.observe(now: second, playing: true, video: true, time: Int32(second * 1000), frames: count, failed: false)
            }
            return health
        }
        let smooth = watch([(0.2, 0), (1.4, 5), (2.4, 30), (3.4, 60)])
        precondition(abs(smooth.timeToPicture! - 1.4) < 0.001)
        precondition(!smooth.stalledEarly(within: 120))
        precondition(smooth.stalledEarly(within: 120, lostAt: 60), "A channel lost within two minutes counts")
        precondition(!smooth.stalledEarly(within: 120, lostAt: 300), "One lost later does not")
        precondition(watch([(1, 5), (2, 30), (3, 30), (4, 30), (5, 30)]).stalledEarly(within: 120), "Standing still counts")
        precondition(!watch([(1, 5), (2, 30), (3, 30), (4, 60)]).stalledEarly(within: 120), "A moment does not")
        precondition(!watch([(1, 5), (2, 30), (60, 30), (61, 60)]).stalledEarly(within: 120), "Nor does being paused")
        var waiting = LivePlaybackHealth(now: 0)
        for second in 1...5 {
            _ = waiting.observe(now: Double(second), playing: true, video: true, time: 0, frames: 0, failed: false)
        }
        precondition(waiting.timeToPicture == nil && !waiting.stalledEarly(within: 120, lostAt: 6), "No picture, no start to judge")

        // A first picture held still while the rest arrives has not stopped.
        func hold(until moving: Double, then clock: [Int32]) -> LivePlaybackHealth {
            var health = LivePlaybackHealth(now: 0)
            _ = health.observe(now: 1, playing: true, video: false, moving: false, time: 0, frames: nil, failed: false)
            // The clock leaps to where the channel is, and stays there.
            for second in 2..<Int(moving) {
                _ = health.observe(now: Double(second), playing: true, video: true, moving: false, time: 9_000, frames: nil, failed: false)
            }
            for (index, time) in clock.enumerated() {
                _ = health.observe(now: moving + Double(index), playing: true, video: true, moving: true, time: time, frames: nil, failed: false)
            }
            return health
        }
        let held = hold(until: 8, then: [10_000, 11_000, 12_000])
        precondition(held.timeToPicture == 2 && held.timeToMotion == 8)
        precondition(!held.stalledEarly(within: 120), "Held on its first picture is not a stall")
        precondition(held.stalledEarly(within: 120, lostAt: 20), "Being lost still is")
        precondition(hold(until: 8, then: [10_000, 11_000, 11_000, 11_000, 11_000]).stalledEarly(within: 120),
                     "And so is stopping once it has run")
        precondition(hold(until: 8, then: []).stalledEarly(within: 120, lostAt: 14), "A picture that never ran did badly")
        precondition(smooth.timeToMotion == smooth.timeToPicture, "Other engines show a picture only when it runs")
        print("Live start memory checks passed")
    }
}
