import XCTest
@testable import LineupiOS

/// Network Activity counts what reaches a server and shows nothing private.
final class NetworkActivityTests: XCTestCase {
    private let provider = URL(string: "http://provider.example:8080/player_api.php?username=viewer&password=s3cret&action=get_live_streams")!

    func testCountsRequestsByServerWithMinuteHourAndBusiestMinute() {
        let activity = NetworkActivity()
        for second in 0..<30 { activity.record(provider, failed: false, bytes: 100, uptime: 1000 + Double(second)) }
        activity.record(provider, failed: true, status: 513, uptime: 1100)
        activity.record(URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard")!,
                        failed: false, uptime: 1100)

        let snapshot = activity.snapshot(uptime: 1101)
        let server = try? XCTUnwrap(snapshot.servers.first { $0.host == "provider.example" })
        XCTAssertEqual(server?.total, 31)
        XCTAssertEqual(server?.failed, 1)
        XCTAssertEqual(server?.bytes, 3000)
        XCTAssertEqual(server?.lastMinute, 1, "Only the request at 1100 is within the last minute")
        XCTAssertEqual(server?.lastHour, 31)
        XCTAssertEqual(server?.busiestMinute, 30)
        XCTAssertEqual(server?.lastFailure, "player_api.php · get_live_streams · Error 513",
                       "A server's card says what failed last, in the same safe words as the feed")
        XCTAssertEqual(snapshot.total, 32)
        XCTAssertEqual(snapshot.perSecond.count, 60)
        XCTAssertEqual(snapshot.perSecond.reduce(0, +), 2)
        XCTAssertEqual(snapshot.events.first?.host, "site.api.espn.com", "The live feed is newest first")

        XCTAssertEqual(activity.snapshot(uptime: 1100 + 3601).servers.first { $0.host == "provider.example" }?.lastHour, 0)
        activity.reset()
        XCTAssertEqual(activity.snapshot().total, 0)
        XCTAssertTrue(activity.snapshot().events.isEmpty)
    }

    func testFilesOnTheDeviceAreNotCounted() {
        let activity = NetworkActivity()
        activity.record(URL(fileURLWithPath: "/tmp/poster.jpg"), failed: false)
        activity.record(URL(string: "data:image/png;base64,AAAA"), failed: false)
        XCTAssertEqual(activity.snapshot().total, 0)
    }

    /// Screenshots of this page get shared. No username, password, token or
    /// key in an address may reach it.
    func testTheLiveFeedNeverShowsCredentialsOrKeys() {
        let urls = [
            provider,
            URL(string: "http://provider.example/get.php?username=viewer&password=s3cret&type=m3u_plus")!,
            URL(string: "http://playlist.example/viewer/s3cret")!,
            URL(string: "http://playlist.example/live/viewer/s3cret/1234.ts")!,
            URL(string: "http://playlist.example/get/9f8e7d6c5b4a39281706f5e4d3c2b1a0")!,
            URL(string: "https://api.mdblist.com/sync/watched?apikey=abcdef123456")!,
            URL(string: "https://jelly.example/Users/0123456789abcdef/Items?api_key=deadbeef")!,
        ]
        for url in urls {
            let shown = NetworkActivity.describe(url)
            for secret in ["viewer", "s3cret", "9f8e7d6c5b4a", "abcdef123456", "deadbeef", "0123456789abcdef"] {
                XCTAssertFalse(shown.contains(secret), "\(url) showed \(shown)")
            }
        }
        XCTAssertEqual(NetworkActivity.describe(provider), "player_api.php · get_live_streams")
        XCTAssertEqual(NetworkActivity.describe(URL(string: "https://jelly.example/Users/0123456789abcdef/Items?api_key=x")!), "Items")
        XCTAssertEqual(NetworkActivity.describe(URL(string: "http://playlist.example/viewer/s3cret")!), "request")
    }

    func testYourServersAreNamedAndABusyMinuteIsCalledOut() {
        let yours = NetworkActivityLabel.yourServers(
            providers: [(name: "Ganja", address: "provider.example:8080", playlist: false)],
            mediaServers: [(name: "Home", address: "https://jelly.example", kind: "Jellyfin")])
        XCTAssertEqual(NetworkActivityLabel.label(for: "provider.example", yours: yours).purpose, "Your IPTV provider")
        XCTAssertEqual(NetworkActivityLabel.label(for: "jelly.example", yours: yours).name, "Home")
        XCTAssertEqual(NetworkActivityLabel.label(for: "site.api.espn.com", yours: yours).name, "ESPN")
        XCTAssertFalse(NetworkActivityLabel.label(for: "site.api.espn.com", yours: yours).isYours)

        let activity = NetworkActivity()
        activity.record(provider, failed: false, uptime: 10)
        var report = NetworkActivityReport(activity.snapshot(uptime: 11), yours: yours)
        XCTAssertFalse(report.isBusy)
        XCTAssertTrue(report.headline.hasPrefix("Looks normal"))

        for index in 0...NetworkActivity.busyMinute { activity.record(provider, failed: false, uptime: 20 + Double(index) / 10) }
        report = NetworkActivityReport(activity.snapshot(uptime: 40), yours: yours)
        XCTAssertTrue(report.isBusy)
        XCTAssertTrue(report.headline.hasPrefix("Ganja was asked"))
    }

    /// A provider that keeps failing is asked less and less often.
    func testBackgroundRefreshesBackOffAfterFailures() {
        XCTAssertEqual(SportsLibrary.backgroundRefreshWait(afterFailures: 0), 120)
        XCTAssertEqual(SportsLibrary.backgroundRefreshWait(afterFailures: 1), 240)
        XCTAssertEqual(SportsLibrary.backgroundRefreshWait(afterFailures: 3), 960)
        XCTAssertEqual(SportsLibrary.backgroundRefreshWait(afterFailures: 50), 3600)
    }

    /// A server's 404 is remembered only for looking up library items and
    /// shows, never for signing in or reporting playback, and the key leaves
    /// out the access token.
    func testOnlyLibraryLookupsRememberANotFound() {
        func request(_ path: String, _ method: String = "GET") -> URLRequest {
            var request = URLRequest(url: URL(string: "https://jelly.example" + path)!)
            request.httpMethod = method
            return request
        }
        let lookup = JellyfinClient.rememberedMissingKey(for: request("/Users/u1/Items/abc?Fields=x&api_key=secret"))
        XCTAssertEqual(lookup, "https://jelly.example/Users/u1/Items/abc?Fields=x")
        XCTAssertNotNil(JellyfinClient.rememberedMissingKey(for: request("/Shows/abc/Episodes?UserId=u1")))
        XCTAssertNil(JellyfinClient.rememberedMissingKey(for: request("/Users/AuthenticateByName", "POST")))
        XCTAssertNil(JellyfinClient.rememberedMissingKey(for: request("/QuickConnect/Connect?secret=s")))
        XCTAssertNil(JellyfinClient.rememberedMissingKey(for: request("/Sessions/Playing", "POST")))
    }
}
