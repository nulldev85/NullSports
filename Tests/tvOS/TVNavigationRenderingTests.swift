import XCTest
import SwiftUI
import UIKit
@testable import Lineup

@MainActor
final class TVNavigationRenderingTests: XCTestCase {
    func testARaisedContinueWatchingCardClearsItsNeighbours() {
        let raised = ContinueWatchingCard.shelfWidth * LineupStyle.cardLift * LineupFocusLift.scale
        let reach = (raised - ContinueWatchingCard.shelfWidth) / 2
        XCTAssertLessThan(reach + 4, ContinueWatchingCard.shelfSpacing,
                          "The next card must not cover the focused one's edge")
        let still = MediaEpisodeCard.tvWidth
        let stillReach = still * (LineupStyle.cardLift * LineupFocusLift.artworkScale - 1) / 2
        XCTAssertLessThan(stillReach + 4, MediaEpisodeCard.tvSpacing)
    }

    func testBundledFacesReadFromTheCouchAndTakeNoMoreRoomThanTheSystems() throws {
        LineupFonts.registerBundledFonts()
        let styles: [(Font.TextStyle, UIFont.TextStyle)] = [
            (.title, .title1), (.title2, .title2), (.title3, .title3), (.headline, .headline),
            (.subheadline, .subheadline), (.callout, .callout), (.body, .body),
            (.caption, .caption1), (.caption2, .caption2)
        ]
        for (style, system) in styles {
            let size = LineupFontChoice.pointSize(for: style)
            XCTAssertGreaterThanOrEqual(size, 21, "\(style) is at a phone's size")
            let plex = try XCTUnwrap(UIFont(name: "IBMPlexMono-Regular", size: size))
            XCTAssertLessThanOrEqual(plex.lineHeight, UIFont.preferredFont(forTextStyle: system).lineHeight * 1.06,
                                     "\(style) is taller than the screens allow for")
        }
    }

    func testNoScreenIsBroughtUpBetweenTwoQuickPressesAlongTheTabs() {
        for press in [0.08, 0.12, 0.16, 0.2] {
            XCTAssertGreaterThan(TVTabSettle.milliseconds(sinceLastMove: press), Int(press * 1000))
        }
        XCTAssertEqual(TVTabSettle.milliseconds(sinceLastMove: 5), TVTabSettle.resting,
                       "A single move opens its tab sooner")
        XCTAssertLessThan(TVTabSettle.gap, TVTabSettle.resting)
    }

    func testFocusLightsAControlEvenlyAndLeavesArtworkAlone() throws {
        let width = 400, height = 120
        /// Brightness down the middle of a black card, top edge to bottom.
        func column(_ focused: Bool, over surface: LineupFocusSurface) throws -> [UInt8] {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            let renderer = ImageRenderer(content: Color.black
                .frame(width: CGFloat(width), height: CGFloat(height))
                .lineupFocusLight(focused, in: shape, over: surface))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return [0, 30, 60, 90, height - 1].map { pixels[($0 * width + width / 2) * 4] }
        }

        let control = try column(true, over: .control)
        XCTAssertGreaterThan(control[2], 25, "A focused control must be plainly lit")
        for value in control {
            XCTAssertEqual(Int(value), Int(control[2]), accuracy: 1, "The light has no bright edge and no fade")
        }
        XCTAssertEqual(try column(false, over: .control), [0, 0, 0, 0, 0])

        let artwork = try column(true, over: .artwork)
        XCTAssertEqual(Array(artwork[1...3]), [0, 0, 0], "Nothing is drawn over a poster")
        XCTAssertGreaterThan(artwork[0], 0)
        XCTAssertGreaterThan(artwork[4], 0)
    }

    func testScrollingPosterRowsReusesTrackingCredentialsAndSeesNewProgress() throws {
        let suite = "TVPosterProgress.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = MediaServerProfile(name: "Server", serverURL: "http://server.invalid", username: "viewer", userID: "viewer")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "NullSports.mediaServers")
        defaults.set(true, forKey: LibraryTrackingPreferences.mdbKey)
        var credentialReads = 0
        let media = MediaLibrary(defaults: defaults, metadataCredentials: .init(tmdb: "", tvdb: ""), trackingKey: {
            credentialReads += 1
            return nil
        })
        let movie = item("movie", name: "Movie", profile: profile.id)
        XCTAssertNil(media.cardPlayback(for: movie, asShow: false))
        for position: Double in [300, 900] {
            media.trackPlayback(of: movie, position: position, duration: 3_600)
            media.flushLocalPlayback()
            let before = credentialReads
            for _ in 0..<100 {
                let state = try XCTUnwrap(media.cardPlayback(for: movie, asShow: false))
                XCTAssertEqual(state.fraction, position / 3_600, accuracy: 0.0001)
            }
            XCTAssertEqual(credentialReads, before)
        }
    }

    func testLibraryFocusDoesNotRebuildHistoryAndInactiveSourcesRefreshOnReturn() async throws {
        let suite = "TVLibraryBrowseRows.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = MediaServerProfile(name: "Server", serverURL: "http://server.invalid", username: "viewer", userID: "viewer")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "NullSports.mediaServers")
        defaults.set(profile.id.uuidString, forKey: "NullSports.activeMediaServer")
        let media = MediaLibrary(defaults: defaults, metadataCredentials: .init(tmdb: "", tvdb: ""), trackingKey: { nil })
        let rows = TVLibraryBrowseRows()
        let movie = item("movie", name: "Movie", profile: profile.id)
        _ = rows.snapshot(in: media, active: true)
        for _ in 0..<200 { _ = rows.snapshot(in: media, active: true) }
        XCTAssertEqual(rows.preparationCount, 1, "Moving remote focus must reuse the history join")
        media.trackPlayback(of: movie, position: 300, duration: 3_600)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(rows.snapshot(in: media, active: true).continuing.first?.item.id, "movie")
        let count = rows.preparationCount
        _ = rows.snapshot(in: media, active: false)
        media.setLocalFavorite(true, for: movie)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(rows.snapshot(in: media, active: false).titles.isEmpty)
        XCTAssertEqual(rows.preparationCount, count, "An inactive Library must not rebuild its browse rows")
        XCTAssertEqual(rows.snapshot(in: media, active: true).titles.first?.id, "movie")
        XCTAssertEqual(rows.preparationCount, count + 1)
    }

    func testLargeShelfContentKeyChecksOnlyTheFocusedItemAndSmallContinueWatchingRow() {
        let profile = UUID()
        var items = (0..<30_000).map { item("\($0)", name: "Movie \($0)", profile: profile) }
        func key(_ id: String) -> TVLibraryContentsKey {
            TVLibraryContentsKey(shelf: TVLibraryShelf(id: id, title: "Shelf", label: nil,
                items: items, opensPages: false, catalog: nil), focus: .card(10))
        }
        let original = key("large")
        items[20_000] = item("20000", name: "Updated", profile: profile)
        XCTAssertEqual(key("large"), original, "Unfocused metadata must not invalidate the row's content observer")
        items[10] = item("10", name: "Focused Update", profile: profile)
        XCTAssertNotEqual(key("large"), original)
        XCTAssertTrue(key("large").continueIDs.isEmpty)
        XCTAssertEqual(key(LibraryShelfOrder.continueWatching).continueIDs.count, 20)
    }

    func testMovingFocusLeavesTheRowsOtherCardsAloneAndEveryRealChangeDrawsOne() throws {
        struct Row: View {
            let make: (FocusState<TVLibraryFocus?>.Binding) -> Void
            @FocusState var focus: TVLibraryFocus?
            var body: some View { let _ = make($focus); return Color.clear.frame(width: 1, height: 1) }
        }
        let profile = UUID(), actions = TVLibraryCardActions()
        var binding: FocusState<TVLibraryFocus?>.Binding?
        // Out of a window, nothing is drawn.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Row { binding = $0 })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        window.layoutIfNeeded()
        let deadline = Date().addingTimeInterval(3)
        while binding == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard let focus = binding else { return XCTFail("The row was not drawn") }
        func card(_ name: String = "Movie", slot: Int = 3, focused: Bool = false, deferred: Bool = false,
                  drawn: Bool = true, opensPages: Bool = false, watching: Bool = false) -> TVLibraryCard {
            TVLibraryCard(item: item("movie", name: name, profile: profile), slot: slot, shape: .poster,
                          watching: watching, opensPages: opensPages, focused: focused, deferred: deferred,
                          drawn: drawn, focus: focus, actions: actions)
        }
        XCTAssertEqual(card(), card())
        for changed in [card("Renamed"), card(slot: 4), card(focused: true), card(deferred: true),
                        card(drawn: false), card(opensPages: true), card(watching: true)] {
            XCTAssertNotEqual(card(), changed)
        }
    }

    func testAnEpisodesRecordIsFoundByItsPlaceAfterItsServerRenumbersIt() throws {
        let suite = "TVEpisodePlace.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = MediaServerProfile(name: "Server", serverURL: "http://server.invalid", username: "viewer", userID: "viewer")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "NullSports.mediaServers")
        let media = MediaLibrary(defaults: defaults, metadataCredentials: .init(tmdb: "", tvdb: ""), trackingKey: { nil })
        func episode(_ id: String, _ number: Int, series: String = "show") -> MediaItem {
            MediaItem(id: id, name: "Episode \(number)", type: "Episode", overview: nil, productionYear: nil,
                primaryImageAspectRatio: nil, childCount: nil, indexNumber: number, parentIndexNumber: 1,
                seriesName: "Show", seriesID: series, serverID: profile.id)
        }
        for number in 1...3 {
            media.trackPlayback(of: episode("old-\(number)", number), position: Double(number) * 100, duration: 3_600)
            media.flushLocalPlayback()
        }
        XCTAssertEqual(media.localPlaybackRecord(for: episode("old-2", 2))?.position, 200)
        XCTAssertEqual(media.localPlaybackRecord(for: episode("new-2", 2))?.position, 200)
        XCTAssertNil(media.localPlaybackRecord(for: episode("new-9", 9)))
        XCTAssertNil(media.localPlaybackRecord(for: episode("new-2", 2, series: "another")))
    }

    func testSuspendedFocusedPreviewCanFinishItsDetailsAfterReturning() async throws {
        let preview = TVMediaPreviewState(), profile = UUID()
        let plain = item("movie", name: "Plain", profile: profile)
        let rich = item("movie", name: "Rich", profile: profile)
        let entered = expectation(description: "First details request started")
        var release: CheckedContinuation<Void, Never>?
        defer { preview.suspend(); release?.resume() }
        var loads = 0
        func load(_ item: MediaItem) async -> MediaItem? {
            loads += 1
            if loads == 1 {
                await withCheckedContinuation { release = $0; entered.fulfill() }
            }
            return rich
        }
        preview.focus(plain, focused: true, load: load)
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(preview.item?.name, "Plain")
        preview.suspend()
        release?.resume(); release = nil
        await Task.yield()
        XCTAssertEqual(preview.item?.name, "Plain", "An old response must not publish after suspension")
        preview.focus(plain, focused: true, load: load)
        let deadline = Date().addingTimeInterval(2)
        while preview.item?.name != "Rich", Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(preview.item?.name, "Rich")
        XCTAssertEqual(loads, 2)
        preview.focus(plain, focused: true, load: load)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(loads, 2, "Completed details must stay cached on return")
        preview.suspend()
    }

    private func item(_ id: String, name: String, profile: UUID) -> MediaItem {
        MediaItem(id: id, name: name, type: "Movie", overview: nil, productionYear: nil,
            primaryImageAspectRatio: nil, childCount: nil, serverID: profile)
    }

    private func game(_ id: String, score: String) -> SportsGame {
        SportsGame(id: id, league: .nhl, start: Date(), awayTeam: "New Jersey", homeTeam: "Colorado",
            awayAbbreviation: "NJ", homeAbbreviation: "COL", awayLogo: "", homeLogo: "", awayScore: score,
            homeScore: "2", awayColor: "FF0000", homeColor: "0000FF", awayRecord: nil, homeRecord: nil,
            venue: nil, location: nil, status: "Live", state: "in", broadcast: "ESPN", eventName: nil)
    }
}
