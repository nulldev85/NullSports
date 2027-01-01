import Network
import SwiftUI
import UIKit

/// Gets every tab ready before it is opened.
///
/// A tab is built when it is first opened, and its cards only then looked
/// their titles up, found out which poster they wanted, and went to fetch it:
/// so the viewer watched each one arrive. The same work is done here, from
/// launch, for the cards each tab opens on -- the lookup as well as the
/// picture -- and the card finds its poster already made and draws it in its
/// first frame.
///
/// What is asked for, and the sizes, are the views' own (`MediaItemCard.art`
/// and the like), so what is made is exactly what is drawn. Everything goes
/// through `ArtWarmQueue`, which lets the screen go first, keeps within a
/// share of memory, and stops while a video plays.
@MainActor
final class TabWarmup {
    static let shared = TabWarmup()

    private weak var library: SportsLibrary?
    private weak var media: MediaLibrary?
    private var started = false
    private var wasAway = false
    private var libraryWork: Task<Void, Never>?
    private var guideWork: Task<Void, Never>?
    private var sportsWork: Task<Void, Never>?
    private var settle: [Watched: Task<Void, Never>] = [:]
    private var libraryPlan: LibraryPlan?
    private var guidePlan: GuidePlan?
    private var observers: [NSObjectProtocol] = []
    private let network = NWPathMonitor()

    private enum Watched: Hashable { case library, sports, guide, search }

    #if os(tvOS)
    private static let cardsPerRow = 7
    private static let rows = 10
    private static let heroes = 2
    #else
    private static let cardsPerRow = 4
    private static let rows = 9
    private static let heroes = 3
    #endif

    /// Begins once, after the first screen is up.
    func start(library: SportsLibrary, media: MediaLibrary) {
        guard !started else { return }
        started = true
        self.library = library
        self.media = media
        network.start(queue: DispatchQueue(label: "Lineup.warmup.network", qos: .utility))
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
                LineupArt.memoryWarning()
            })
        // What was on screen last time first: it needs no looking up, so it
        // is there before anything else could be.
        Task(priority: .utility) { await LineupArt.warmRecents() }
        follow(.sports)
        follow(.library)
        follow(.guide)
        follow(.search)
    }

    /// Away from the app the system takes back every picture held, so a tab
    /// was empty again on coming back. They are made again on the way in,
    /// from the files kept on the device.
    func scenePhaseChanged(_ phase: ScenePhase) {
        guard started else { return }
        switch phase {
        case .background:
            wasAway = true
            LineupArt.saveRecents()
            Task { await LineupArt.warming.setResting(true) }
        case .active:
            let returned = wasAway
            wasAway = false
            Task(priority: .utility) {
                await LineupArt.warming.setResting(false)
                guard returned else { return }
                await LineupArt.warming.renew()
                await LineupArt.warmRecents()
            }
            if returned { media?.warmContinueWatchingArtwork(force: true) }
        default:
            break
        }
    }

    // MARK: - Following what the tabs show

    /// Plans a tab, and plans it again once what it shows has changed and
    /// settled. Rows arrive a few at a time while a server answers, and the
    /// scores change every few seconds.
    private func follow(_ tab: Watched) {
        withObservationTracking {
            plan(tab)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.changed(tab) }
        }
    }

    private func changed(_ tab: Watched) {
        guard settle[tab] == nil else { return }
        settle[tab] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(tab == .sports ? 15_000 : 1200))
            self?.settle[tab] = nil
            self?.follow(tab)
        }
    }

    private func plan(_ tab: Watched) {
        switch tab {
        case .sports: planSports()
        case .library: planLibrary()
        case .guide: planGuide()
        case .search: planSearch()
        }
    }

    /// Low Data Mode: what is on the device already is made ahead, and
    /// nothing is fetched for a tab that may never be opened.
    private var savesData: Bool { network.currentPath.isConstrained }

    private func want(_ requests: [ArtRequest], for group: ArtWarmQueue.Group) {
        Task(priority: .utility) { await LineupArt.warming.want(requests, for: group) }
    }

    // MARK: - Sports, and the followed teams in Settings

    private func planSports() {
        guard let library else { return }
        let hidden = SportsVisibility.hidden(UserDefaults.standard.string(forKey: SportsVisibility.storageKey) ?? "")
        let games = library.games(forDay: .now, hiddenLeagues: hidden).prefix(30)
        let teams = library.followedTeams.teams.prefix(8)
        #if os(tvOS)
        let large: [CGFloat] = [144], small: [CGFloat] = [32], mark: CGFloat = 36, clusters: [CGFloat] = [42]
        #else
        let large: [CGFloat] = [112, 56], small: [CGFloat] = [46], mark: CGFloat = 22, clusters: [CGFloat] = [24]
        #endif
        func logos(_ game: SportsGame, _ sizes: [CGFloat]) -> [ArtRequest] {
            sizes.flatMap { size in
                [game.awayLogo, game.homeLogo].compactMap {
                    ArtRequest(URL(string: $0), pixels: LineupArt.pixels(for: size))
                }
            }
        }
        let marks = games.compactMap { game in
            game.competition.flatMap { ArtRequest(URL(string: $0.logo), pixels: LineupArt.pixels(for: mark)) }
        }
        want(games.prefix(6).flatMap { logos($0, large) } + games.flatMap { logos($0, small) } + marks, for: .sports)
        want(clusters.flatMap { size in
            teams.compactMap { ArtRequest(URL(string: $0.logo), pixels: LineupArt.pixels(for: size)) }
        }, for: .settings)
    }

    // MARK: - Library

    private struct LibraryRow: Equatable {
        let id: String
        let items: [MediaItem]
        let shape: MediaArtShape

        static func == (one: Self, other: Self) -> Bool {
            one.id == other.id && one.shape == other.shape
                && one.items.map(\.libraryKey) == other.items.map(\.libraryKey)
        }
    }

    private struct LibraryPlan: Equatable {
        let hero: [String]
        let rows: [LibraryRow]
        let source: LibraryMetadataSource
        let rated: String?
        let serverPosters: Bool
    }

    private func planLibrary() {
        guard let media else { return }
        let hero = media.heroCatalog.map {
            Array(MediaHeroCatalogSelection.featuredItems(in: $0)
                .filter { media.shouldShowInLibrary(media.displayItem($0)) }.prefix(Self.heroes))
        } ?? []
        let plan = LibraryPlan(hero: hero.map(\.libraryKey), rows: libraryRows(media), source: media.metadataSource,
                               rated: media.betterPostersEnabled ? media.betterPostersTemplate : nil,
                               serverPosters: media.serverPostersEnabled)
        guard plan != libraryPlan, !savesData else { return }
        libraryPlan = plan
        libraryWork?.cancel()
        libraryWork = Task(priority: .utility) { [weak self] in
            await self?.prepareLibrary(hero: hero, rows: plan.rows, media: media)
        }
    }

    /// The Library's rows from the top, in the viewer's own order, as its
    /// screen lists them. Continue Watching and Up Next draw their own cards
    /// and have their own (`warmContinueWatchingArtwork`).
    private func libraryRows(_ media: MediaLibrary) -> [LibraryRow] {
        var rows: [(id: String, items: [MediaItem])] = [(LibraryShelfOrder.continueWatching, []),
                                                       (LibraryShelfOrder.upNext, [])]
        rows += media.builtInShelves.map { ($0.id, $0.items) }
        rows.append((LibraryShelfOrder.watchlist, media.watchlistMedia))
        let favorites = media.favoriteMedia
        rows.append((LibraryShelfOrder.favorites, favorites.filter { $0.type != "Episode" }))
        rows.append((LibraryShelfOrder.favoriteEpisodes, favorites.filter { $0.type == "Episode" }))
        rows += media.shelves.map { ($0.id, $0.items) }
        let landscape = media.landscapePosters
        return media.arrangedShelves(rows.filter { !$0.items.isEmpty && !media.isShelfHidden($0.id) }, id: \.id)
            .prefix(Self.rows)
            .map { LibraryRow(id: $0.id, items: Array($0.items.prefix(Self.cardsPerRow)),
                              // The shape is the whole row's to decide.
                              shape: MediaArtShape.forItems($0.items, shelfID: $0.id, landscape: landscape)) }
    }

    private func prepareLibrary(hero: [MediaItem], rows: [LibraryRow], media: MediaLibrary) async {
        var wanted = await heroArt(hero, media: media)
        guard !Task.isCancelled else { return }
        want(wanted, for: .library)
        var backups: [ArtRequest] = []
        for row in rows {
            let items = row.items.filter { StreamingService.service(for: $0) == nil }
            await lookUp(items, media: media)
            guard !Task.isCancelled else { return }
            for item in items {
                let shown = media.displayItem(item)
                let art = MediaItemCard.art(for: shown, shape: row.shape, in: media)
                let ordinary = ArtRequest(art.url, pixels: art.pixels)
                // The rated poster is the one shown, where that is chosen.
                // The ordinary one stands in for a title that has none, so it
                // is made only once every row has the one it shows.
                if row.shape.isPoster, let rated = ArtRequest(media.betterPosterURL(for: shown), pixels: art.pixels) {
                    wanted.append(rated)
                    if let ordinary { backups.append(ordinary) }
                } else if let ordinary {
                    wanted.append(ordinary)
                }
            }
            want(wanted + backups, for: .library)
        }
        // The lettering over wide art, and over the hero.
        let wide = rows.flatMap { row in
            row.items.filter { MediaItemCard.drawsLandscapeLogo(media.displayItem($0), shape: row.shape, in: media) }
        }
        for item in hero + wide.prefix(16) {
            guard !Task.isCancelled else { return }
            await LineupTitleArtwork.prefetch(for: item, in: media)
        }
    }

    /// A card's poster comes from what its title is matched to, so the match
    /// comes first. Kept on the device for a week, it is usually at hand.
    private func lookUp(_ items: [MediaItem], media: MediaLibrary) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items where !item.isAudiobook && !item.isEbook {
                group.addTask { @MainActor in
                    await media.resolveMetadata(for: item)
                    await media.resolveBetterPosterIdentity(for: item)
                }
            }
        }
    }

    private func heroArt(_ items: [MediaItem], media: MediaLibrary) async -> [ArtRequest] {
        await lookUp(items, media: media)
        var art: [ArtRequest] = []
        for item in items {
            guard !Task.isCancelled else { return art }
            let shown = media.displayItem(item)
            #if os(tvOS)
            let url = media.backdropURL(for: shown, width: 1920) ?? media.imageURL(for: shown, width: 1920)
            let pixels = LineupArt.pixels(for: 1920)
            #else
            let poster = await media.textlessPoster(for: shown)
            // Only one that was found: a lookup that failed at launch, before
            // the network was up, is made again by the hero itself.
            if let poster { MediaLibraryHero.remember(poster, for: shown) }
            let url = MediaLibraryHero.picture(for: shown, poster: poster, in: media)
            let pixels = MediaLibraryHero.pixels
            #endif
            if let request = ArtRequest(url, pixels: pixels) { art.append(request) }
            #if os(iOS)
            // The page opens in the first title's colour.
            if item.libraryKey == items.first?.libraryKey, MobileArtworkTint.known(title: shown.libraryKey) == nil {
                MobileArtworkTint.remember(await MobileArtworkTint.tint(url), title: shown.libraryKey)
            }
            #endif
        }
        return art
    }

    // MARK: - TV Guide

    private struct GuidePlan: Equatable {
        let library: ObjectIdentifier
        let revision: Int
        let query: GuideChannelList.Query
    }

    /// The logos of the channels the guide opens on: favorites where there
    /// are any, and on the phone the category chosen to open with.
    private func planGuide() {
        guard let library, !library.streams.isEmpty else { return }
        var query = GuideChannelList.Query(favoritesOnly: !library.favoriteStreamOrder.isEmpty,
                                           favorites: library.favoriteStreamOrder)
        let defaults = UserDefaults.standard
        let hidden = MobileGuideCategoryVisibility(defaults.string(forKey: MobileGuideCategoryVisibility.storageKey) ?? "{}")
        #if os(tvOS)
        query.hiddenCategories = hidden.hiddenIDs(provider: library.activeProfile?.id)
        let widths: [CGFloat] = [120]
        let tint: CGFloat = 150
        #else
        let categories = library.categories
        query.hiddenCategories = hidden.hiddenDisplayIDs(in: categories, source: { library.categorySource(for: $0) })
        query.groupsSimilar = defaults.object(forKey: PlaybackSettingsStore.channelsGroupSimilarKey) as? Bool ?? true
        let filter = MobileGuideDefaultCategory.initialFilter(
            for: library.activeProfile?.id,
            in: defaults.string(forKey: MobileGuideDefaultCategory.storageKey) ?? "{}",
            categoryIDs: categories.map(\.id).filter { !query.hiddenCategories.contains($0) },
            hasFavorites: !library.favoriteStreamOrder.isEmpty)
        if let category = filter.categoryID {
            query.categoryID = category
            query.favoritesOnly = false
            query.favorites = []
        }
        let lists = defaults.string(forKey: MobileGuideViewMode.storageKey) == MobileGuideViewMode.list.rawValue
        let width = lists ? 112 : MobileGuideLayoutMetrics.channelLogoRailWidth(for: UIScreen.main.bounds.width)
        let widths = [width]
        let tint = width
        #endif
        let plan = GuidePlan(library: ObjectIdentifier(library), revision: library.streamsRevision, query: query)
        guard plan != guidePlan, !savesData else { return }
        guidePlan = plan
        let streams = library.streams
        guideWork?.cancel()
        guideWork = Task(priority: .utility) { [weak self] in
            // The first screen, and the matching of today's games, go first.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled,
                  let channels = try? await GuideChannelList.load(streams, query: query, priority: .utility) else { return }
            let logos = channels.prefix(16).compactMap { LineupArt.resolvedURL($0.streamIcon) }
            self?.want(widths.flatMap { width in
                logos.compactMap { ArtRequest($0, pixels: LineupArt.pixels(for: width)) }
            }, for: .guide)
            // The colour behind each logo, once the logos have had time to come.
            try? await Task.sleep(for: .seconds(4))
            for logo in logos.prefix(12) {
                guard !Task.isCancelled else { return }
                #if os(tvOS)
                await LineupChannelArtworkTint.prepare(logo, width: tint)
                #else
                await MobileChannelLogoTint.prepare(logo, width: tint)
                #endif
            }
        }
    }

    // MARK: - Search

    private func planSearch() {
        let store = AppSearchGenreArtworkStore.shared
        let pixels = LineupArt.pixels(for: AppSearchGenreArtworkStore.posterDecodeWidth)
        let posters = AppSearchGenre.alphabetical.flatMap { store.posters(for: $0) }
        guard !posters.isEmpty, !savesData else { return }
        want(posters.map { ArtRequest(url: $0, pixels: pixels) }, for: .search)
    }
}
