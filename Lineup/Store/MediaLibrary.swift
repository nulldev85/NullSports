import Foundation
import UIKit
import Observation

/// What one connected server has put in the Library, and how its last load
/// went. Every server keeps its own, so one that is slow or offline costs the
/// Library that server's shelves and never another's.
struct MediaServerState {
    /// The server's own libraries, as `/views` reports them.
    var roots: [MediaItem] = []
    /// Collections, which on a Nullfin server is where an enabled addon catalog
    /// lands. Kept apart from `roots` only so the shelf picker can say which is
    /// which; a shelf made from either behaves the same way.
    var collections: [MediaItem] = []
    /// Collections named by the addons themselves, resolved one id at a time.
    ///
    /// The list of every collection is a broad query with a lot of assumptions
    /// in it. An addon says outright which catalogs it has switched on and what
    /// each one's collection is, and asking for one item by its id is the
    /// narrowest question there is. Where the two disagree this one is right,
    /// so both are merged and this one is the reason a catalog appears at all
    /// when the broad query comes back short.
    var importedCatalogs: [MediaItem] = []
    /// This server's shelves, in the order they were added.
    var catalogs: [MediaCatalog] = []
    var counts: MediaLibraryCounts?
    var refreshedAt: Date?
    var isConnected = false
    var isLoading = false
    /// Set when the last attempt ended without shelves, so the tab can say so
    /// and offer to try again instead of claiming there is nothing to show.
    var loadFailed = false
    /// The shelves on screen are this launch's answer from the server, rather
    /// than the snapshot put up before it was asked.
    var isLoaded = false
    /// Catalogs each addon offers that the server is not importing yet. Loaded
    /// on demand, because the routes behind it are administrator-only and a
    /// server may refuse them.
    var addonGroups: [MediaLibrary.AddonCatalogGroup] = []
    /// Set when the server will not discuss addons with this account, so the
    /// screen can say why rather than showing an empty list.
    var addonsUnavailable = false
}

@MainActor
@Observable
final class MediaLibrary {
    /// Every connected server, in the order they were added.
    ///
    /// All of them feed the Library at once: shelves, search and the streams
    /// for a title are drawn from each. Everything a server hands back is
    /// marked with the server it came from (`MediaItem.serverID`), so whatever
    /// is done with it later -- its page, its artwork, playing it -- goes back
    /// to that server.
    private(set) var savedProfiles: [MediaServerProfile] = []
    private let preferredAccountsKey = "Lineup.preferredJellyfinAccounts.v1"
    @ObservationIgnored private var householdAccountIDs: Set<UUID> = []
    private(set) var profiles: [MediaServerProfile] = []
    private(set) var servers: [UUID: MediaServerState] = [:]
    private(set) var isRestoringCache = false
    /// MDBList shelves belong to the Library rather than to any one server:
    /// each list is matched against every server's titles together.
    private(set) var mdbListShelves: [MediaCatalog] = []
    /// Shelves of the IPTV provider's categories, as chosen.
    private(set) var providerShelves: [MediaCatalog] = []
    /// What each streaming service has on that the viewer can play, by the
    /// service's id. Built once a day; see `refreshStreamingServicesIfNeeded`.
    private(set) var streamingServices: [String: StreamingServiceTitles] = [:] {
        didSet { streamingVersion &+= 1 }
    }
    /// Whether the Streaming Services row is in the Library.
    private(set) var showsStreamingServices = true
    /// The phone's Collections row: the viewer's own collections and their
    /// servers'. A viewer whose collections come as shelves of their own --
    /// an AIOStreams server's -- can take it away.
    private(set) var showsCollectionsRow = true
    /// The trending rows' titles that play, by row id; built with the
    /// Streaming Services row.
    private(set) var trendingTitles: [String: [MediaItem]] = [:] {
        didSet { streamingVersion &+= 1 }
    }
    /// What the built-in rows hold before anything can play from them: each
    /// chart's titles as TMDB cards, by service and by row. Phone only; see
    /// `showsCatalogRows`.
    private(set) var catalogServices: [String: StreamingServiceTitles] = [:] {
        didSet { streamingVersion &+= 1 }
    }
    private(set) var catalogTrending: [String: [MediaItem]] = [:] {
        didSet { streamingVersion &+= 1 }
    }
    /// Trending rows the viewer has taken away.
    private(set) var hiddenTrendingRows: Set<String> = []
    /// The Library's rows in the order the viewer arranged them, by row id;
    /// see `LibraryShelfOrder`. Empty until they first move one.
    private(set) var shelfOrder: [String] = []
    /// Names the viewer gave rows, by row id, in place of their own.
    private(set) var shelfNames: [String: String] = [:]
    /// The shelf driving the large Library feature card.
    private(set) var selectedHeroCatalogID: String? = nil
    #if os(iOS)
    private(set) var heroPreferences = LibraryHeroPreferences()
    private var heroShuffleSeed = Int.random(in: 0..<Int.max)
    private var selectedHeroLists: [String: (catalog: MediaCatalog, revision: Int, owners: Set<UUID>)] = [:]
    private var heroMixRefresh = 0
    private var mixedHeroRevision = 0
    @ObservationIgnored private var mixedHeroCache: (catalog: MediaCatalog?, revision: Int)?
    #endif
    /// The hero's own list, when what was chosen for it is not a shelf.
    private(set) var heroListCatalog: MediaCatalog?
    /// The list being read for the hero, while it is.
    private(set) var loadingHeroSource: String?
    /// Catalogs switched on and waiting for their server to finish importing,
    /// by server and catalog.
    private(set) var importing: Set<String> = []
    private(set) var isAddingServer = false
    @ObservationIgnored private var importTasks: [String: Task<Void, Never>] = [:]

    /// MDBList is an account-level discovery integration. Lists are offered in
    /// Add Shelf, then matched to titles that the connected media servers can
    /// actually play.
    private(set) var mdbListAccount: MDBListAccount?
    private(set) var mdbListCatalogs: [MDBListCatalog] = []
    private(set) var isMDBListConnected = false
    private(set) var isMDBListLoading = false
    @ObservationIgnored private var hasLoadedMDBListIntegration = false
    @ObservationIgnored private var mdbListLoad: Task<Void, Never>?

    var errorMessage: String?

    private(set) var metadataSource: LibraryMetadataSource = .tmdb
    private(set) var episodeDataSource: LibraryMetadataSource = .tvdb
    // IntroDB's prompts play on both: Skip Intro, Skip Recap, Next Episode at
    // the credits and the post-credits notice.
    var introDBEnabled = true {
        didSet { defaults.set(introDBEnabled, forKey: "Lineup.library.introDB.v1") }
    }
    var recapSkippingEnabled = true {
        didSet { defaults.set(recapSkippingEnabled, forKey: "Lineup.library.skipRecaps.v1") }
    }
    var creditsPromptEnabled = true {
        didSet { defaults.set(creditsPromptEnabled, forKey: "Lineup.library.creditsPrompt.v1") }
    }
    var postCreditsNoticeEnabled = true {
        didSet { defaults.set(postCreditsNoticeEnabled, forKey: "Lineup.library.postCreditsNotice.v1") }
    }
    // Observed by hand: each says when it is read and when it changes, as
    // the rest do. Both apps keep these now; they were the phone's alone.
    @ObservationIgnored private var _fanartEnabled: Bool = true
    var fanartEnabled: Bool {
        get { access(keyPath: \.fanartEnabled); return _fanartEnabled }
        set {
            withMutation(keyPath: \.fanartEnabled) { _fanartEnabled = newValue }
            defaults.set(newValue, forKey: "Lineup.library.fanart.v1")
        }
    }
    @ObservationIgnored private var _betterPostersEnabled: Bool = false
    var betterPostersEnabled: Bool {
        get { access(keyPath: \.betterPostersEnabled); return _betterPostersEnabled }
        set {
            withMutation(keyPath: \.betterPostersEnabled) { _betterPostersEnabled = newValue }
            defaults.set(newValue, forKey: "Lineup.library.betterPosters.v1")
        }
    }
    /// The poster a server hands back, kept in place of the metadata
    /// source's. A server's own artwork is often chosen with care -- a poster
    /// service on Jellyfin or AIOStreams -- and the metadata source's would
    /// otherwise quietly replace it.
    @ObservationIgnored private var _serverPostersEnabled: Bool = true
    var serverPostersEnabled: Bool {
        get { access(keyPath: \.serverPostersEnabled); return _serverPostersEnabled }
        set {
            withMutation(keyPath: \.serverPostersEnabled) { _serverPostersEnabled = newValue }
            defaults.set(newValue, forKey: Self.serverPostersKey)
        }
    }
    static let serverPostersKey = "Lineup.library.serverPosters.v1"
    /// The Library's shelves of films and shows drawn as wide landscape cards
    /// -- each title's landscape art, else its backdrop under its logo --
    /// instead of portrait posters.
    @ObservationIgnored private var _landscapePosters: Bool = false
    var landscapePosters: Bool {
        get { access(keyPath: \.landscapePosters); return _landscapePosters }
        set {
            withMutation(keyPath: \.landscapePosters) { _landscapePosters = newValue }
            defaults.set(newValue, forKey: "Lineup.library.landscapePosters.v1")
        }
    }
    @ObservationIgnored private var _betterPostersTemplate: String = MobileBetterPosters.defaultTemplate
    var betterPostersTemplate: String {
        get { access(keyPath: \.betterPostersTemplate); return _betterPostersTemplate }
        set {
            withMutation(keyPath: \.betterPostersTemplate) { _betterPostersTemplate = newValue }
            defaults.set(newValue, forKey: "Lineup.library.betterPostersTemplate.v1")
        }
    }
    @ObservationIgnored private var _personalCollections: [MobileLibraryCollection] = []
    var personalCollections: [MobileLibraryCollection] {
        get { access(keyPath: \.personalCollections); return _personalCollections }
        set {
            withMutation(keyPath: \.personalCollections) { _personalCollections = newValue }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "Lineup.library.personalCollections.v1")
            }
        }
    }
    @ObservationIgnored private var _creatingCollection: Bool = false
    var creatingCollection: Bool {
        get { access(keyPath: \.creatingCollection); return _creatingCollection }
        set {
            withMutation(keyPath: \.creatingCollection) { _creatingCollection = newValue }
        }
    }
    @ObservationIgnored private var _collectionSelectionItem: MediaItem? = nil
    var collectionSelectionItem: MediaItem? {
        get { access(keyPath: \.collectionSelectionItem); return _collectionSelectionItem }
        set {
            withMutation(keyPath: \.collectionSelectionItem) { _collectionSelectionItem = newValue }
        }
    }
    /// Whether the Apple TV's Collections screen is up. It presents the
    /// collection picker itself, so the Library tab's own stands down.
    @ObservationIgnored private var _collectionsScreenShown: Bool = false
    var collectionsScreenShown: Bool {
        get { access(keyPath: \.collectionsScreenShown); return _collectionsScreenShown }
        set {
            withMutation(keyPath: \.collectionsScreenShown) { _collectionsScreenShown = newValue }
        }
    }
    @ObservationIgnored private var _betterPosterIDs: [String: String] = [:]
    var betterPosterIDs: [String: String] {
        get { access(keyPath: \.betterPosterIDs); return _betterPosterIDs }
        set {
            withMutation(keyPath: \.betterPosterIDs) { _betterPosterIDs = newValue }
        }
    }
    @ObservationIgnored var collectionCreationItem: MediaItem?
    /// Each title's answer from the metadata source, watched on its own.
    ///
    /// They were one dictionary, and every card reads its title's answer as
    /// it draws: an answer for any title redrew every card that had been
    /// made, on every shelf, four times a second for as long as a Library's
    /// details were coming in. A card watches its own title's now and is
    /// drawn again when that one arrives.
    @Observable final class MetadataSlot {
        var value: LibraryMetadata?
    }
    @ObservationIgnored private var metadataSlots: [String: MetadataSlot] = [:]
    private func metadataSlot(_ key: String) -> MetadataSlot {
        if let slot = metadataSlots[key] { return slot }
        let slot = MetadataSlot()
        metadataSlots[key] = slot
        return slot
    }
    /// Answers waiting to be published together, a moment after the first
    /// of them arrives.
    @ObservationIgnored private var pendingMetadata: [String: LibraryMetadata] = [:]
    @ObservationIgnored private var metadataFlush: Task<Void, Never>?
    /// The provider's list lives in `ProviderVOD`, which nothing observes:
    /// this moves each time it comes in, so what is drawn from it -- the
    /// shelf picker's categories, an episode's show cover -- is drawn again.
    private var providerCatalogRevision = 0 {
        didSet { if !localTrackingEnabled, mdbListTrackingEnabled { importMDBTracking(mdbListTracking.records) } }
    }
    private let metadataResolver: LibraryMetadataResolver
    private let metadataCredentials: LibraryMetadataCredentials
    @ObservationIgnored private var metadataParentLoads: [String: Task<MediaItem?, Never>] = [:]

    /// Playback state owned by this device. It deliberately does not travel
    /// through CloudSettingsSync: "local" means a shared Apple TV and a phone
    /// can keep separate places without surprising one another.
    private(set) var localPlayback: [LocalMediaPlayback] = [] {
        didSet { playbackRowsRevision &+= 1 }
    }
    private var playbackRowsRevision = 0 {
        didSet {
            Task { @MainActor [weak self] in self?.warmContinueWatchingArtwork() }
        }
    }
    /// Kept keys and names, which nothing drawn depends on by themselves.
    @ObservationIgnored private let metadataKeys = LibraryMetadataKeyMemo()
    @ObservationIgnored private let titleNames = MediaTitleNameMemo()

    /// One episode's place in one show on one source.
    private struct EpisodePlace: Hashable {
        let show: String
        let season: Int
        let number: Int
    }

    private struct PlaybackRows {
        let revision: Int
        let connected: Set<UUID>
        let usesMDB: Bool
        let playing: Set<String>
        let records: [LocalMediaPlayback]
        let positions: [String: Int]
        let episodesBySeriesID: [String: [Int]]
        let episodesBySeriesName: [String: [Int]]
        /// The same episodes by their own id, and by their place in the show:
        /// one episode's records without reading the whole show's.
        let episodesByID: [String: [Int]]
        let episodesByPlace: [EpisodePlace: [Int]]
    }
    @ObservationIgnored private var cachedPlaybackRows: PlaybackRows?
    @ObservationIgnored private var batchingPlaybackWrites = false
    @ObservationIgnored private var playbackWritePending = false
    @ObservationIgnored private var playbackPersistGeneration = 0
    @ObservationIgnored private var playbackPersistTask: Task<Void, Never>?
    private(set) var localTrackingEnabled = true
    /// Progress shared with the viewer's Jellyfin, Emby and AIOStreams
    /// servers: Lineup tells the server what is playing and where, as every
    /// Jellyfin app does, and takes in what was watched elsewhere.
    private(set) var serverTrackingEnabled = true
    /// What each playback session has told its server so far.
    @ObservationIgnored private var serverReports: [UUID: ServerPlaybackReport] = [:]
    @ObservationIgnored private var caughtUpHolds: Set<String> = []
    #if os(iOS)
    private struct AIOResumeShelf: Codable {
        let requestedAt: Date
        // Dates are for display only. Preserve the server's newest-first order
        // even when it omits a watch date or several items share one.
        let orderedDates: [String: Date]

        init(items: [MediaItem], requestedAt: Date) {
            self.requestedAt = requestedAt
            var dates: [String: Date] = [:]
            var previous = Date.distantPast
            for item in items.reversed() {
                let date = max(item.userData?.lastPlayed ?? .distantPast, previous.addingTimeInterval(0.001))
                dates[item.id] = date
                if let alias = Self.episodeKey(item) { dates[alias] = date }
                previous = date
            }
            orderedDates = dates
        }

        func date(for item: MediaItem) -> Date? {
            orderedDates[item.id] ?? Self.episodeKey(item).flatMap { orderedDates[$0] }
        }

        // Equivalent AIO episode IDs can use different provider spellings.
        private static func episodeKey(_ item: MediaItem) -> String? {
            guard item.type == "Episode", let series = item.seriesID, !series.isEmpty,
                  let season = item.parentIndexNumber, season >= 0,
                  let episode = item.indexNumber, episode > 0 else { return nil }
            return "episode|\(series)|\(season)|\(episode)"
        }
    }

    private static let aioResumeKey = "Lineup.iOS.aioResumeShelves.v1"
    private var aioResumeShelves: [UUID: AIOResumeShelf] = [:]
    @ObservationIgnored private var progressRequests: [UUID: UUID] = [:]

    private func saveAIOResumeShelves() {
        if let data = try? JSONEncoder().encode(aioResumeShelves) {
            defaults.set(data, forKey: Self.aioResumeKey)
        }
    }
    #endif
    @ObservationIgnored private var lastServerImport: [UUID: Date] = [:]
    @ObservationIgnored private var warmedStreams: [String: (started: Date, task: Task<[MediaPlaybackSource], Error>)] = [:]
    private(set) var mdbListTrackingEnabled = false
    let mdbListTracking: MDBListTrackingService
    @ObservationIgnored private let trackingKey: () -> String?
    @ObservationIgnored private var trackingRevision = UUID()
    @ObservationIgnored private var trackingContext: String?
    @ObservationIgnored private var trackingImport: Task<Void, Never>?
    @ObservationIgnored private var trackingRefresh: Task<Void, Never>?
    private var remoteMDBPlayback: [LocalMediaPlayback] = [] {
        didSet { playbackRowsRevision &+= 1 }
    }
    private var remoteMDBAccount: Int?
    private var remoteSimklPlayback: [LocalMediaPlayback] = [] {
        didSet { playbackRowsRevision &+= 1 }
    }
    @ObservationIgnored private var simklImportTask: Task<Void, Never>?
    private struct MDBPlaybackSession {
        let item: MediaItem
        var sample: LibraryPlaybackSample?
        var lastSent: Date?
        var pending: (MDBListTrackingWrite.Action, Double, Date)?
        var target: MDBListTrackingTarget?
        var closed = false
        var completed = false
        var presentationEnded = false
        var resolving: Task<Void, Never>?
    }
    @ObservationIgnored private var mdbPlaybackSessions: [UUID: MDBPlaybackSession] = [:]
    private var continueWatchingDismissals: [LocalContinueWatchingDismissal] = []
    /// Only an actual new viewing session can restore a hidden title. A
    /// closing player's final samples and server Up Next refreshes cannot.
    private struct PlaybackSession {
        let profileID: UUID
        let item: MediaItem
        let initialPosition: TimeInterval
        let dismissalIDs: Set<UUID>
        var hasAdvanced = false
    }
    @ObservationIgnored private var playbackSessions: [UUID: PlaybackSession] = [:]
    /// Where each episode falls in its show, counted through every season,
    /// keyed by server and show: what "8 of 16" on a poster is read from.
    private(set) var episodeOrders: [String: SeriesEpisodeOrder] = [:]
    @ObservationIgnored private var episodeOrderLoads: Set<String> = []
    /// Keep the complete episode metadata, not only ordinal numbers, so
    /// watched changes can immediately replace Up Next and its artwork.
    private var seriesEpisodes: [String: [MediaItem]] = [:]
    @ObservationIgnored private var playbackGeneration = UUID()
    /// The title playing now, as it last reported. Held here rather than in
    /// the published list, which redrew the whole Library behind the player
    /// every five seconds and wrote every record to disk as often; it joins
    /// the list on a change that matters, every half minute, and when the
    /// player closes or the app leaves the screen.
    @ObservationIgnored private var heldPlayback: LocalMediaPlayback?
    @ObservationIgnored private var lastPlaybackCommit = Date.distantPast
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
    private(set) var localFavorites: [LocalMediaFavorite] = []

    private let defaults: UserDefaults
    // Named for the app's old name on purpose: this is where existing installs
    // already keep their data, and renaming the key would hide it from them.
    private let profilesKey = "NullSports.mediaServers"
    private let activeKey = "NullSports.activeMediaServer"
    private let deviceKey = "NullSports.mediaDeviceID"
    private let shelvesKey = "NullSports.mediaShelves"
    private let localPlaybackKey = "Lineup.localMediaPlayback.v1"
    private let continueWatchingDismissalsKey = "Lineup.continueWatchingDismissals.v1"
    private let localFavoritesKey = "Lineup.localMediaFavorites.v1"
    private let mdbListShelvesKey = "Lineup.mdbListShelves.v1"
    private let providerShelvesKey = "Lineup.providerShelves.v1"
    private let streamingHiddenKey = "Lineup.streamingServices.hidden"
    private let trendingHiddenKey = "Lineup.trendingRows.hidden"
    private let collectionsRowHiddenKey = "Lineup.collectionsRow.hidden"
    private let hiddenLibraryShelvesKey = "Lineup.hiddenLibraryShelves.v1"
    private(set) var hiddenLibraryShelves: Set<String> = []
    private let hideUnavailablePlaylistTitlesKey = "Lineup.hideUnavailablePlaylistTitles.v1"
    private(set) var hideUnavailablePlaylistTitles: Bool = false
    /// Incremented when IPTV VOD catalogs finish loading so playlist-filtered
    /// shelves and hero items re-evaluate automatically.
    private(set) var playlistCatalogRevision: Int = 0
    /// In-memory memo for `knownPlaylistAvailability` keyed by provider signature
    /// + revision so filtering large Library shelves stays O(1) during scrolling.
    @ObservationIgnored private var playlistAvailabilityMemo: (signature: String, results: [String: PlaylistAvailability]) = ("", [:])
    /// Shared live availability results (from actual Play-path server/VOD checks)
    /// so the Library Hero and Movie/Show Detail pages always agree 100%.
    private(set) var liveAvailabilityCache: [String: PlaylistAvailability] = [:]
    @ObservationIgnored private var liveAvailabilityStampedAt: [String: Date] = [:]
    /// Fast O(1) lookup index built lazily from `inventoryMemo` for connected
    /// Jellyfin, Emby, and Silo servers.
    @ObservationIgnored private var serverInventoryIndex: (
        sources: [UUID],
        at: Date,
        byTMDB: [String: [UUID]],
        byName: [String: [(year: Int?, isSeries: Bool, serverID: UUID)]]
    )?
    private let shelfOrderKey = "Lineup.libraryShelfOrder.v1"
    private let shelfNamesKey = "Lineup.libraryShelfNames.v1"
    private let heroCatalogKey = "Lineup.mediaHeroCatalog.v1"
    private let heroSourceKey = "Lineup.mediaHeroSource.v1"
    /// The entry, in the stores that used to keep one per server, for a choice
    /// that is now the whole Library's.
    private static let libraryWide = "library"
    // Written by a version that could install media sources the app talked to
    // directly. That feature is gone, so the state it left behind is cleared
    // on the next launch rather than sitting in defaults forever.
    private static let retiredKeys = ["Lineup.stremioAddons", "Lineup.stremioShelves"]
    /// The newest load of each server. An older one that finishes late leaves
    /// the newer one's answer alone.
    @ObservationIgnored private var loadIDs: [UUID: UUID] = [:]
    /// The load the Library asked for. It belongs to the store rather than to
    /// the tab: a load owned by a view's task is cancelled the moment the
    /// viewer looks at another tab, which is most of a slow one.
    @ObservationIgnored private var libraryLoad: Task<Void, Never>?
    @ObservationIgnored private var heroListRefresh: Task<Void, Never>?
    /// The Streaming Services row's build, when one is running.
    @ObservationIgnored private var streamingLoad: Task<Void, Never>?
    @ObservationIgnored private var streamingBuiltAt: Date?
    @ObservationIgnored private var streamingSources: [String] = []
    /// When the last build came back with nothing, so a Library opened again
    /// a minute later does not ask every list again.
    @ObservationIgnored private var streamingFailedAt: Date?
    /// The last build, read from the device at launch off the main thread.
    @ObservationIgnored private var streamingRestore: Task<StreamingServicesSnapshot?, Never>?
    /// Counts changes to the built-in rows' titles, for the memos below.
    ///
    /// Observed, because the memos are what the Library reads: a redraw
    /// answered from a memo touches none of the titles, so with this
    /// ignored the screen stopped listening for them. After a fresh install
    /// the rows arrived and the Library went on saying they would appear in
    /// a moment.
    private var streamingVersion = 0
    /// The charts' own build for the built-in rows, when one is running.
    @ObservationIgnored private var catalogLoad: Task<Void, Never>?
    @ObservationIgnored private var catalogBuiltAt: Date?
    /// The row and each service's titles as last worked out, so a redraw --
    /// and on the television every move of the remote redraws the shelves --
    /// costs a comparison rather than a pass over every title.
    @ObservationIgnored private var streamingShelfMemo: (key: String, shelf: MediaCatalog?)?
    @ObservationIgnored private var trendingShelvesMemo: (key: String, shelves: [MediaCatalog])?
    @ObservationIgnored private var streamingTitlesMemo: (key: String, titles: [String: StreamingServiceTitles]) = ("", [:])
    /// Every server's films and shows, as last fetched, so the MDBList
    /// shelves, the trending rows, the hero list and tracking share one fetch.
    @ObservationIgnored private var inventoryMemo: (sources: [UUID], at: Date, items: [MediaItem])?
    /// Set by Refresh Library: the next inventory is fetched, not read from
    /// the copy kept on the device.
    @ObservationIgnored private var inventoryMustRefetch = false
    /// How long the kept inventory stands. Fetching it walks every server's
    /// whole catalog -- a large Silo library is 125 requests -- and it was
    /// fetched again at every launch.
    nonisolated static let inventoryLifetime: TimeInterval = 6 * 60 * 60

    private struct KeptInventory: Codable {
        let sources: [UUID]
        let at: Date
        let items: [MediaItem]
    }

    /// Version 2 keeps only what a card needs. Version 1 kept every title's
    /// cast and crew; it is removed unread, since reading a large one could
    /// take more memory than Apple TV allows.
    nonisolated private static var inventoryURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lineup-title-inventory-v2.json")
    }
    nonisolated private static var formerInventoryURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lineup-title-inventory.json")
    }
    /// The saved copy being read, shared by everything that asks at once, as
    /// a download is: at launch, tracking imports and the hero all ask.
    @ObservationIgnored private var keptInventoryRead: Task<KeptInventory?, Never>?
    @ObservationIgnored private var inventoryLoad: (id: UUID, profiles: [MediaServerProfile], task: Task<(items: [MediaItem], failure: Error?), Never>)?
    @ObservationIgnored private var inventoryGeneration = UUID()
    @ObservationIgnored private let serverClientFactory: ((MediaServerProfile) throws -> any MediaServerClient)?
    let seerr: SeerrStore
    @ObservationIgnored private var reconciledSeriesServers: Set<UUID> = []
    @ObservationIgnored private var seriesReconcileTasks: [UUID: Task<Void, Never>] = [:]
    /// One client per server. Making one reads its token from the Keychain,
    /// and every poster on screen asks for one.
    @ObservationIgnored private var clients: [UUID: any MediaServerClient] = [:] {
        // A server's own Library goes with the connection it was read over:
        // a new sign-in or a removed server starts it afresh.
        didSet {
            serverLibraryModels = serverLibraryModels.filter { clients[$0.key] != nil }
            siloPagesModels = siloPagesModels.filter { clients[$0.key] != nil }
        }
    }
    /// Each server's own Library as it was last shown, kept so going back to
    /// it is instant rather than a new load.
    @ObservationIgnored private var serverLibraryModels: [UUID: ServerLibraryModel] = [:]
    /// Each Silo server's Home, For You and Calendar, kept as its Library is.
    @ObservationIgnored private var siloPagesModels: [UUID: SiloPagesModel] = [:]
    /// A successful Library is restored before the network is touched on the
    /// next launch. The refresh still runs, but it replaces a useful screen
    /// instead of a spinner.
    struct LibrarySnapshot: Codable, Sendable {
        let roots: [MediaItem]
        let collections: [MediaItem]
        let importedCatalogs: [MediaItem]
        let catalogs: [MediaCatalog]
        let counts: MediaLibraryCounts?
        let refreshedAt: Date
        let siloPlayback: [LocalMediaPlayback]?
        let siloFavorites: [MediaItem]?
        var siloWatchlist: [MediaItem]? = nil

        nonisolated func scoped(to profile: MediaServerProfile) -> Self {
            func mark(_ items: [MediaItem]) -> [MediaItem] {
                items.map { $0.serverID == nil ? $0.servedBy(profile.id) : $0 }
            }
            return Self(roots: mark(roots), collections: mark(collections), importedCatalogs: mark(importedCatalogs),
                catalogs: catalogs.map { MediaCatalog(root: $0.root, items: mark($0.items)) },
                counts: counts, refreshedAt: refreshedAt,
                siloPlayback: siloPlayback?.filter { $0.profileID == profile.id },
                siloFavorites: siloFavorites?.map { $0.servedBy(profile.id) },
                siloWatchlist: siloWatchlist?.map { $0.servedBy(profile.id) })
        }
    }
    private var nativeSiloRecords: [UUID: [LocalMediaPlayback]] = [:] {
        didSet { playbackRowsRevision &+= 1 }
    }
    private var nativeSiloFavorites: [UUID: [MediaItem]] = [:]
    private var nativeSiloWatchlist: [UUID: [MediaItem]] = [:]
    private struct LibraryWrite: Sendable {
        let snapshot: LibrarySnapshot
        let url: URL
    }
    @ObservationIgnored private var snapshotWrites = LatestSnapshotQueue<UUID, LibraryWrite>()
    @ObservationIgnored private var cacheRestoreTask: Task<Void, Never>?
    private struct CachedDetail {
        let item: MediaItem
        let storedAt: Date
    }
    @ObservationIgnored private var detailCache: [String: CachedDetail] = [:]
    @ObservationIgnored private var detailLoads: [String: (id: UUID, task: Task<MediaItem, Error>)] = [:]
    @ObservationIgnored private var siloPlaybackSessions: [UUID: SiloPlaybackSession] = [:]
    private struct CachedCounterpart {
        let item: MediaItem?
        let storedAt: Date
    }
    /// Each title's copy on each other server, once found, so playing it
    /// again does not search again.
    private var counterparts: [String: CachedCounterpart] = [:]
    /// A title's ratings and when they were found, kept across launches so
    /// the hero has its scores from its first frame and MDBList is not asked
    /// twice about one title. Nil until first read from disk.
    private struct StoredRatings: Codable, Sendable {
        let ratings: MediaRatings
        let foundAt: Date
    }
    @ObservationIgnored private var ratingsCache: [String: StoredRatings]?
    @ObservationIgnored private var ratingsLookups: [String: Task<MediaRatings, Never>] = [:]
    @ObservationIgnored private var ratingsSave: Task<Void, Never>?
    /// Which kind of server each one is, as it said when first asked.
    private var serverKinds: [UUID: MediaServerKind] = [:]
    private var serverExtensions: [UUID: MediaServerPublicInfo.Extensions] = [:]
    /// The IPTV provider's films and shows: one more place a title's streams
    /// can come from.
    let providerVOD: ProviderVOD

    init(defaults: UserDefaults = .standard,
         metadataCredentials: LibraryMetadataCredentials = .bundled,
         metadataResolver: LibraryMetadataResolver? = nil,
         trackingSession: URLSession = .shared,
         trackingKey: @escaping () -> String? = { MDBListKeychainStore.apiKey() },
         serverClientFactory: ((MediaServerProfile) throws -> any MediaServerClient)? = nil) {
        self.defaults = defaults
        seerr = SeerrStore(defaults: defaults)
        self.serverClientFactory = serverClientFactory
        self.trackingKey = trackingKey
        mdbListTracking = MDBListTrackingService(defaults: defaults, session: trackingSession)
        localTrackingEnabled = defaults.object(forKey: LibraryTrackingPreferences.localKey) as? Bool ?? true
        serverTrackingEnabled = defaults.object(forKey: LibraryTrackingPreferences.serverKey) as? Bool ?? true
        mdbListTrackingEnabled = defaults.bool(forKey: LibraryTrackingPreferences.mdbKey)
        self.metadataCredentials = metadataCredentials
        self.metadataResolver = metadataResolver ?? LibraryMetadataResolver(credentials: metadataCredentials)
        metadataSource = LibraryMetadataSource(rawValue: defaults.string(forKey: LibraryMetadataSource.metadataKey) ?? "") ?? .tmdb
        episodeDataSource = LibraryMetadataSource(rawValue: defaults.string(forKey: LibraryMetadataSource.episodesKey) ?? "") ?? .tvdb
        introDBEnabled = defaults.object(forKey: "Lineup.library.introDB.v1") as? Bool ?? true
        recapSkippingEnabled = defaults.object(forKey: "Lineup.library.skipRecaps.v1") as? Bool ?? true
        creditsPromptEnabled = defaults.object(forKey: "Lineup.library.creditsPrompt.v1") as? Bool ?? true
        postCreditsNoticeEnabled = defaults.object(forKey: "Lineup.library.postCreditsNotice.v1") as? Bool ?? true
        _fanartEnabled = defaults.object(forKey: "Lineup.library.fanart.v1") as? Bool ?? true
        _betterPostersEnabled = defaults.bool(forKey: "Lineup.library.betterPosters.v1")
        _serverPostersEnabled = defaults.object(forKey: Self.serverPostersKey) as? Bool ?? true
        _landscapePosters = defaults.bool(forKey: "Lineup.library.landscapePosters.v1")
        if let template = defaults.string(forKey: "Lineup.library.betterPostersTemplate.v1"), MobileBetterPosters.validTemplate(template) {
            _betterPostersTemplate = template
        }
        if let data = defaults.data(forKey: "Lineup.library.personalCollections.v1"),
           let saved = try? JSONDecoder().decode([MobileLibraryCollection].self, from: data) {
            _personalCollections = saved
        }
        providerVOD = ProviderVOD(defaults: defaults)
        isMDBListConnected = trackingKey() != nil
        if let data = defaults.data(forKey: profilesKey),
           let saved = MediaServerProfile.saved(from: data) {
            savedProfiles = saved
            updateActiveAccounts()
        }
        #if os(iOS)
        if let data = defaults.data(forKey: Self.aioResumeKey),
           let shelves = try? JSONDecoder().decode([UUID: AIOResumeShelf].self, from: data) {
            aioResumeShelves = shelves
        }
        #endif
        if localTrackingEnabled, let data = defaults.unpackedData(forKey: localPlaybackKey),
           let saved = try? JSONDecoder().decode([LocalMediaPlayback].self, from: data) {
            localPlayback = saved.map { Self.marked($0) }
        }
        if let data = defaults.data(forKey: continueWatchingDismissalsKey),
           let saved = try? JSONDecoder().decode([LocalContinueWatchingDismissal].self, from: data) {
            continueWatchingDismissals = saved
        }
        if let data = defaults.data(forKey: localFavoritesKey),
           let saved = try? JSONDecoder().decode([LocalMediaFavorite].self, from: data) {
            localFavorites = saved.map { Self.marked($0) }
        }
        showsStreamingServices = !defaults.bool(forKey: streamingHiddenKey)
        showsCollectionsRow = !defaults.bool(forKey: collectionsRowHiddenKey)
        hiddenLibraryShelves = Set(defaults.stringArray(forKey: hiddenLibraryShelvesKey) ?? [])
        if !showsCollectionsRow { hiddenLibraryShelves.insert(LibraryShelfOrder.collections) }
        hideUnavailablePlaylistTitles = defaults.bool(forKey: hideUnavailablePlaylistTitlesKey)
        hiddenTrendingRows = Set(defaults.stringArray(forKey: trendingHiddenKey) ?? [])
        shelfOrder = defaults.stringArray(forKey: shelfOrderKey) ?? []
        shelfNames = defaults.dictionary(forKey: shelfNamesKey) as? [String: String] ?? [:]
        restoreStreamingSnapshot()
        restoreCatalogSnapshot()
        migrateLibraryChoices()
        selectedHeroCatalogID = savedHeroCatalogs()[Self.libraryWide]
        #if os(iOS)
        if let data = defaults.data(forKey: LibraryHeroPreferences.key),
           let saved = try? JSONDecoder().decode(LibraryHeroPreferences.self, from: data) {
            heroPreferences = saved
        }
        #endif
        for key in Self.retiredKeys where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            lifecycleObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushLocalPlayback() }
            })
        }
        mdbListTracking.onSnapshot = { [weak self] records in self?.importMDBTracking(records) }
        configureMDBTracking()
        SimklTrackingStore.shared.onRecordsUpdated = { [weak self] records in self?.importSimklTracking(records) }
        if SimklTrackingStore.shared.isLinked {
            if !SimklTrackingStore.shared.records.isEmpty {
                importSimklTracking(SimklTrackingStore.shared.records)
            }
            Task { await SimklTrackingStore.shared.syncNow() }
        }
        if !localTrackingEnabled { restoreTrackingBackend() }
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTracking() }
            })
        if let data = defaults.data(forKey: Self.seriesLandscapesKey),
           let saved = try? JSONDecoder().decode([String: Bool].self, from: data) {
            seriesLandscapes = saved
        }
        startRestoringCaches()
        Task { @MainActor [weak self] in
            self?.warmContinueWatchingArtwork()
        }
    }

    var hasProfile: Bool { !profiles.isEmpty }

    /// Whether there is anything to show at all.
    var hasAnySource: Bool { !profiles.isEmpty }

    // MARK: - The Library across every server

    var roots: [MediaItem] { profiles.flatMap { servers[$0.id]?.roots ?? [] } }
    var collections: [MediaItem] { profiles.flatMap { servers[$0.id]?.collections ?? [] } }
    var importedCatalogs: [MediaItem] { profiles.flatMap { servers[$0.id]?.importedCatalogs ?? [] } }

    /// Every shelf: each server's, servers in the order they were added, then
    /// the MDBList shelves that draw on all of them.
    private var sourceCatalogs: [MediaCatalog] {
        let raw = profiles.flatMap { servers[$0.id]?.catalogs ?? [] } + mdbListShelves + providerShelves
        guard hideUnavailablePlaylistTitles, hasCheckableSources else { return raw }
        _ = playlistCatalogRevision
        return raw.map(filteredForPlaylist)
    }

    #if os(iOS)
    /// Cards resolve their own metadata. Remapping every title on every image,
    /// metadata or playback publication needlessly replaces the row's data.
    var mobileShelfCatalogs: [MediaCatalog] { sourceCatalogs }
    #endif

    var catalogs: [MediaCatalog] {
        let originals = sourceCatalogs
        guard metadataSource != .provider || episodeDataSource != .provider else { return originals }
        return originals.map { MediaCatalog(root: $0.root, items: $0.items.map { displayItem($0) }) }
    }

    var addonGroups: [AddonCatalogGroup] { profiles.flatMap { servers[$0.id]?.addonGroups ?? [] } }

    var addonsUnavailable: Bool {
        !profiles.isEmpty && profiles.allSatisfy { servers[$0.id]?.addonsUnavailable == true }
    }

    /// Every server's counts together. A server that has not reported yet is
    /// left out rather than counted as empty, and nothing reported is nil.
    var libraryCounts: MediaLibraryCounts? {
        let known = profiles.compactMap { servers[$0.id]?.counts }
        guard !known.isEmpty else { return nil }
        return MediaLibraryCounts(movies: known.map(\.movies).reduce(0, +),
                                  shows: known.map(\.shows).reduce(0, +),
                                  episodes: known.map(\.episodes).reduce(0, +))
    }

    var lastRefreshedAt: Date? { profiles.compactMap { servers[$0.id]?.refreshedAt }.max() }
    var isConnected: Bool { profiles.contains { servers[$0.id]?.isConnected == true } }
    var isLoading: Bool { isRestoringCache || isAddingServer || profiles.contains { servers[$0.id]?.isLoading == true } }

    /// Every server's last attempt failed: there is nothing fresh to show.
    var loadFailed: Bool {
        !profiles.isEmpty && profiles.allSatisfy { servers[$0.id]?.loadFailed == true }
    }

    func state(of profile: MediaServerProfile) -> MediaServerState {
        servers[profile.id] ?? MediaServerState()
    }

    /// A server's name, for showing beside what it offers -- but only when
    /// there is more than one server to tell apart.
    func serverName(of serverID: UUID?) -> String? {
        guard let serverID else { return nil }
        // The provider's shelves are always named: they sit among the servers'.
        if let provider = providerVOD.profile(serverID) { return provider.name }
        guard profiles.count > 1 else { return nil }
        return profiles.first { $0.id == serverID }?.name
    }

    func serverName(for catalog: MediaCatalog) -> String? { serverName(of: catalog.root.serverID) }

    /// The software a media server runs, for its logo beside its name. Nil
    /// for the IPTV provider, which is not a media server, and for anything
    /// whose server is gone.
    func serverBrand(of serverID: UUID?) -> MediaServerBrand? {
        guard let serverID, let profile = profiles.first(where: { $0.id == serverID }) else { return nil }
        return MediaServerBrand.of(profile)
    }

    /// The logo for the server a shelf comes from -- wherever its name is shown.
    func serverBrand(for catalog: MediaCatalog) -> MediaServerBrand? {
        serverName(for: catalog) == nil ? nil : serverBrand(of: catalog.root.serverID)
    }

    /// A shelf's name where a list of every shelf shows it: with more than one
    /// server, two of them can each have a "Movies".
    func shelfName(_ catalog: MediaCatalog) -> String {
        let title = shelfTitle(catalog)
        return serverName(for: catalog).map { title + " · " + $0 } ?? title
    }

    /// In-progress titles, newest first. A completed title belongs in History,
    /// not in Continue Watching, even if its final saved position is shy of the
    /// exact file duration.
    /// Continue Watching as its own row shows it: what has been started and
    /// not finished. The next episode of a show, not yet started, is in
    /// `upNext` instead.
    var inProgress: [LocalMediaPlayback] {
        continueWatching.filter { !Self.isUpNextOnly($0) }
    }

    /// Single-pass split of `continueWatching` into in-progress and Up Next so
    /// Library shelves never walk watch history twice.
    var watchingSplit: (inProgress: [LocalMediaPlayback], upNext: [LocalMediaPlayback]) {
        let all = continueWatching
        var started: [LocalMediaPlayback] = []
        var next: [LocalMediaPlayback] = []
        started.reserveCapacity(all.count)
        next.reserveCapacity(all.count)
        for record in all {
            if Self.isUpNextOnly(record) {
                next.append(record)
            } else {
                started.append(record)
            }
        }
        return (started, next)
    }

    /// Up Next: the next episode of each show being watched, waiting to be
    /// started, newest first.
    var upNext: [LocalMediaPlayback] {
        continueWatching.filter(Self.isUpNextOnly)
    }

    /// A record that is the next episode Lineup worked out, with nothing of
    /// it played yet.
    nonisolated static func isUpNextOnly(_ record: LocalMediaPlayback) -> Bool {
        record.isUpNext == true && record.position < 5 && record.item.type == "Episode"
    }

    var continueWatching: [LocalMediaPlayback] {
        let candidates = playbackForConnectedServers.filter {
            !isHiddenFromContinueWatching($0.item, profileID: $0.profileID)
                && !$0.completed && usableQueuedPosition($0) && ($0.isUpNext == true
                || ($0.explicitlyUnwatched != true && $0.position >= 5))
        }
        // One show should occupy one place in Continue Watching. A genuine
        // resume point is the current episode and must not be displaced by a
        // newer generated Up Next record from the same series.
        var selected: [String: LocalMediaPlayback] = [:]
        #if os(iOS)
        // Shows with an episode finished on this phone. An AIOStreams
        // server's Resume shelf lists what is part way through, never the
        // episode after one finished, so the next episode Lineup queues for
        // such a show is kept as the phone's own: held to the shelf, Up Next
        // never showed for anything played from AIOStreams.
        let finishedHere: Set<String> = aioResumeShelves.isEmpty ? [] : Set(playbackForConnectedServers.compactMap {
            $0.completed && $0.nativeDuration != nil && $0.item.type == "Episode"
                ? $0.profileID.uuidString + "|" + Self.seriesKey(for: $0.item) : nil
        })
        #endif
        for var record in candidates {
            var listedByServer = false
            #if os(iOS)
            if serverTrackingEnabled, localTrackingEnabled, let shelf = aioResumeShelves[record.profileID] {
                // Playback on this phone can advance while the request is in
                // flight or offline. History imported by another tracker cannot.
                let localEdit = record.updatedAt >= shelf.requestedAt
                    && (record.nativeDuration != nil || record.explicitlyUnwatched == true)
                let queuedHere = record.isUpNext == true && record.position < 5
                    && finishedHere.contains(record.profileID.uuidString + "|" + Self.seriesKey(for: record.item))
                if let date = shelf.date(for: record.item) {
                    listedByServer = true
                    if !localEdit { record.updatedAt = date }
                } else if !localEdit && !queuedHere { continue }
            }
            #endif
            if !listedByServer, let series = series(of: record.item), let key = episodeOrderKey(for: record.item),
               seriesEpisodes[key] != nil, let target = seriesPlayTarget(in: series),
               !Self.samePlaybackItem(target, record.item) {
                continue
            }
            let key = record.profileID.uuidString + "|" + (record.item.type == "Episode"
                ? "series:" + (series(of: record.item)?.id ?? Self.seriesKey(for: record.item))
                : "item:" + record.item.id)
            if let existing = selected[key] {
                if Self.prefersForDisplay(record, over: existing) { selected[key] = record }
            } else {
                selected[key] = record
            }
        }
        // One place for a title however many servers have it: two servers
        // with the same catalog, each told of what was watched, would
        // otherwise each put it in the row. The latest wins.
        // Only copies on different servers are one title: two records on
        // the same server are two titles that happen to look alike.
        var byTitle: [String: LocalMediaPlayback] = [:]
        var rest: [LocalMediaPlayback] = []
        for record in selected.values.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            guard let title = Self.crossServerKey(record.item) else { rest.append(record); continue }
            if let newer = byTitle[title] {
                if newer.profileID == record.profileID { rest.append(record) }
                continue
            }
            byTitle[title] = record
        }
        return (Array(byTitle.values) + rest).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The same film, or the same show, on any server: by its IMDb or TMDB
    /// id where it has one, else its name and year (none without a year);
    /// a show by its name.
    nonisolated static func crossServerKey(_ item: MediaItem) -> String? {
        switch item.type {
        case "Episode":
            guard let series = item.seriesName.map(MediaTitleMatch.normalized), !series.isEmpty else { return nil }
            return "show|" + series
        case "Movie":
            let ids = Dictionary((item.providerIDs ?? [:]).map { ($0.key.lowercased(), $0.value) },
                                 uniquingKeysWith: { first, _ in first })
            if let imdb = ids["imdb"], !imdb.isEmpty { return "movie|imdb|" + imdb.lowercased() }
            if let tmdb = ids["tmdb"], !tmdb.isEmpty { return "movie|tmdb|" + tmdb }
            // A name alone is not enough: two films share one often. With
            // its year it is.
            let name = MediaTitleMatch.normalized(item.name)
            guard !name.isEmpty, let year = item.productionYear else { return nil }
            return "movie|" + name + "|" + String(year)
        default:
            return nil
        }
    }

    var hasWatchHistory: Bool { playbackForConnectedServers.contains(where: \.completed) }

    /// Bound the visible history without deleting durable watched state.
    var watchHistory: [LocalMediaPlayback] {
        Array(playbackForConnectedServers.filter(\.completed).sorted { $0.updatedAt > $1.updatedAt }.prefix(200))
    }

    var favoriteMedia: [MediaItem] {
        let connected = recordSources
        var items = localFavorites.filter { connected.contains($0.profileID) }
            .sorted { $0.addedAt > $1.addedAt }.map(\.item)
        var known = Set(items.map(\.libraryKey))
        for profile in profiles {
            items += (nativeSiloFavorites[profile.id] ?? []).filter { known.insert($0.libraryKey).inserted }
        }
        return items
    }

    var watchlistMedia: [MediaItem] {
        var items: [MediaItem] = []
        var known: Set<String> = []
        for profile in profiles {
            items += (nativeSiloWatchlist[profile.id] ?? []).filter { known.insert($0.libraryKey).inserted }
        }
        return items
    }

    /// Every row on the Media Servers tab.
    var shelves: [MediaCatalog] { sourceCatalogs }

    /// The shelves a viewer can take away: every one, and the Streaming
    /// Services row while it is up.
    var removableShelves: [MediaCatalog] { builtInShelves + sourceCatalogs }

    /// A missing or removed choice falls back to the first populated shelf.
    /// That keeps the hub useful immediately while leaving the actual saved
    /// choice untouched until the viewer deliberately picks one.
    var heroCatalog: MediaCatalog? {
        #if os(iOS)
        if heroPreferences.mode != .single { return mixedHeroCatalog }
        #endif
        let sources = sourceCatalogs
        if let list = heroListCatalog, list.id == selectedHeroCatalogID, !list.items.isEmpty,
           !sources.contains(where: { $0.id == list.id && !$0.items.isEmpty }) {
            return filteredForPlaylist(list)
        }
        // The hero draws ten titles. Return its source unchanged so rendering
        // a slide/Settings choice never remaps a 30,000-title shelf first.
        // Hero views resolve metadata after selecting their bounded items.
        return MediaHeroCatalogSelection.resolve(sources, selectedID: selectedHeroCatalogID)
            ?? trendingShelves.first
    }

    /// Settings needs the shelf name, not metadata copies of every film and
    /// episode across the Library. Shelf roots are not metadata-remapped.
    var heroCatalogTitle: String? {
        #if os(iOS)
        if heroPreferences.mode != .single { return heroPreferences.mode.rawValue }
        #endif
        let sources = sourceCatalogs
        if let list = heroListCatalog, list.id == selectedHeroCatalogID, !list.items.isEmpty,
           !sources.contains(where: { $0.id == list.id && !$0.items.isEmpty }) { return list.title }
        return MediaHeroCatalogSelection.resolve(sources, selectedID: selectedHeroCatalogID)?.title
            ?? trendingShelves.first?.title
    }

    /// Settings lists shelf names/counts and keeps the original choice.
    /// Rendering that list does not need metadata for any of its titles.
    var heroCatalogChoices: [MediaCatalog] { sourceCatalogs }

    func selectHeroCatalog(_ catalog: MediaCatalog) {
        guard sourceCatalogs.contains(where: { $0.id == catalog.id }) else { return }
        selectedHeroCatalogID = catalog.id
        saveHeroCatalogID(catalog.id)
        forgetHeroList()
    }

    /// Returns single-source Library Hero to the automatic default catalog.
    func clearHeroSelection() {
        guard loadingHeroSource == nil else { return }
        selectedHeroCatalogID = nil
        saveHeroCatalogID(nil)
        forgetHeroList()
    }

    // MARK: - Servers

    /// A Jellyfin or Emby server, signed in to with a user name and password.
    func addServer(name: String, serverURL: String, username: String, password: String,
                   software: MediaServerBrand = .jellyfin) async -> Bool {
        guard !isAddingServer else { return false }
        let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the user name is required. A Jellyfin-compatible server may have
        // no password set on the account, and the server itself is the right
        // judge of whether the credentials it was handed are good enough.
        guard !cleanUsername.isEmpty else {
            errorMessage = "Enter your media server user name."
            return false
        }
        isAddingServer = true
        errorMessage = nil
        defer { isAddingServer = false }
        do {
            let client = try JellyfinClient(serverURL: serverURL, deviceID: deviceID, software: software)
            let authentication = try await client.authenticate(username: cleanUsername, password: password)
            try await saveAuthentication(authentication, client: client, name: name)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func signInClient(address: String) throws -> JellyfinClient {
        try JellyfinClient(serverURL: address, deviceID: deviceID)
    }

    func finishQuickConnect(_ authentication: JellyfinAuthenticationResponse,
                            client: JellyfinClient, name: String) async throws {
        guard !isAddingServer else { throw MediaIntegrationError.unavailable("Another sign-in is in progress.") }
        isAddingServer = true
        defer { isAddingServer = false }
        try await saveAuthentication(authentication, client: client, name: name)
    }

    private func saveAuthentication(_ authentication: JellyfinAuthenticationResponse,
                                    client: JellyfinClient, name: String) async throws {
        try Task.checkCancellation()
        guard !authentication.user.id.isEmpty, !authentication.accessToken.isEmpty else { throw JellyfinError.invalidResponse }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = client.serverURL.absoluteString
        let serverID = authentication.serverID.flatMap { $0.isEmpty ? nil : $0 }
        let existing = savedProfiles.firstIndex {
            guard $0.brand == client.software, $0.userID == authentication.user.id else { return false }
            return $0.serverURL == address || (client.software == .jellyfin && serverID != nil &&
                serverID == $0.jellyfinServerID && client.serverURL.host == URL(string: $0.serverURL)?.host)
        }
        let old = existing.map { savedProfiles[$0] }
        var profile = MediaServerProfile(id: old?.id ?? UUID(),
            name: typed.isEmpty ? (old?.name ?? client.software.name) : typed,
            serverURL: address, username: authentication.user.name, userID: authentication.user.id, software: client.software)
        if client.software == .jellyfin {
            profile.jellyfinServerID = serverID ?? old?.jellyfinServerID
            profile.primaryImageTag = authentication.user.primaryImageTag
        }
        try await adopt(profile, token: authentication.accessToken, replacing: existing)
    }

    /// Older saved sessions know only their endpoint. Use the server ID when available
    /// so different picker addresses on the same Jellyfin server share an account choice.
    private func activeAccounts() -> (profiles: [MediaServerProfile], household: Set<UUID>) {
        let preferred = defaults.stringArray(forKey: preferredAccountsKey) ?? []
        var knownIDs: [String: String] = [:]
        for account in savedProfiles where account.brand == .jellyfin {
            if let id = account.jellyfinServerID { knownIDs[account.jellyfinAccountEndpoint] = id }
        }
        var positions: [String: Int] = [:]
        var active: [MediaServerProfile] = []
        var household: Set<UUID> = []
        for account in savedProfiles {
            guard account.brand == .jellyfin else {
                active.append(account)
                continue
            }
            let endpoint = account.jellyfinAccountEndpoint
            let group = (account.jellyfinServerID ?? knownIDs[endpoint]).map { "server:" + $0 } ?? endpoint
            if let index = positions[group] {
                household.insert(active[index].id)
                household.insert(account.id)
                let rank = preferred.firstIndex(of: account.id.uuidString) ?? Int.max
                if rank < (preferred.firstIndex(of: active[index].id.uuidString) ?? Int.max) { active[index] = account }
            } else {
                positions[group] = active.count
                active.append(account)
            }
        }
        return (active, household)
    }

    private func preferAccount(_ profile: MediaServerProfile) {
        guard profile.brand == .jellyfin else { return }
        let savedIDs = Set(savedProfiles.map { $0.id.uuidString })
        let prior = defaults.stringArray(forKey: preferredAccountsKey) ?? []
        defaults.set([profile.id.uuidString] + prior.filter { $0 != profile.id.uuidString && savedIDs.contains($0) },
                     forKey: preferredAccountsKey)
    }

    private func updateActiveAccounts() {
        let (next, household) = activeAccounts()
        householdAccountIDs = household
        let leaving = Set(profiles.map(\.id)).subtracting(next.map(\.id))
        if !leaving.isEmpty {
            flushLocalPlayback()
            playbackGeneration = UUID()
            for (id, session) in playbackSessions where leaving.contains(session.profileID) {
                endPlaybackSession(id)
                playbackSessions[id] = nil
                serverReports[id] = nil
                mdbPlaybackSessions[id] = nil
            }
            for id in leaving { loadIDs[id] = nil }
            inventoryMemo = nil
            counterparts.removeAll()
            warmedStreams.removeAll()
            heroListRefresh?.cancel()
            heroListRefresh = nil
            heroListCatalog = nil
            #if os(iOS)
            selectedHeroLists.removeAll()
            #endif
            mdbListShelves = mdbListShelves.map { shelf in
                MediaCatalog(root: shelf.root, items: shelf.items.filter { item in
                    item.serverID.map { !leaving.contains($0) } ?? false
                })
            }
        }
        profiles = next
    }

    func selectJellyfinAccount(_ account: MediaServerProfile) {
        guard account.brand == .jellyfin, savedProfiles.contains(account), !profiles.contains(account) else { return }
        preferAccount(account)
        updateActiveAccounts()
        Task { await reload(servers: [account]) }
    }

    enum ProfileAccess {
        case household(JellyfinClient.HouseholdUser.Secret?)
        case saved(MediaServerProfile)
        case signIn(needsPassword: Bool)
    }

    struct ProfileChoice: Identifiable {
        let id: String
        let name: String
        var avatarURL: URL? = nil
        let access: ProfileAccess
    }

    func profileChoices(on source: MediaServerProfile) async throws -> [ProfileChoice] {
        guard contains(source), source.brand == .jellyfin, let client = try self.client(for: source) as? JellyfinClient
        else { throw MediaIntegrationError.disconnected }
        let info = try await client.publicInfo()
        if info.aiostreams?.supports("users") == true {
            return try await client.householdUsers().map {
                ProfileChoice(id: $0.id, name: $0.user.name,
                    avatarURL: client.profileImageURL(userID: $0.id, tag: $0.user.primaryImageTag, info: info),
                    access: .household($0.needs))
            }
        }
        let saved = savedProfiles.filter {
            $0.brand == .jellyfin && ($0.jellyfinAccountEndpoint == source.jellyfinAccountEndpoint ||
                (source.jellyfinServerID != nil && $0.jellyfinServerID == source.jellyfinServerID))
        }
        let users: [JellyfinAuthenticationResponse.User]
        do { users = try await client.publicUsers() }
        catch JellyfinError.server(404) { users = [] }
        catch JellyfinError.server(405) { users = [] }
        var choices = saved.map { account in
            let listed = users.first { $0.id.caseInsensitiveCompare(account.userID) == .orderedSame }
            // A listed user with no tag removed their photo. An unlisted saved user
            // may predate stored image tags; try their own user image in that case.
            let tag = listed.map { $0.primaryImageTag } ?? account.primaryImageTag
            return ProfileChoice(id: account.userID, name: account.username,
                avatarURL: client.profileImageURL(userID: account.userID, tag: tag, info: info, tryUnlistedUser: listed == nil),
                access: .saved(account))
        }
        let known = Set(saved.map { $0.userID.lowercased() })
        choices += users.filter { !known.contains($0.id.lowercased()) }.map {
            ProfileChoice(id: $0.id, name: $0.name,
                avatarURL: client.profileImageURL(userID: $0.id, tag: $0.primaryImageTag, info: info),
                access: .signIn(needsPassword: $0.hasPassword ?? true))
        }
        return choices
    }

    func useProfile(_ choice: ProfileChoice, from source: MediaServerProfile, secret: String) async throws {
        guard !isAddingServer, contains(source), let client = try self.client(for: source) as? JellyfinClient
        else { throw MediaIntegrationError.disconnected }
        isAddingServer = true
        defer { isAddingServer = false }
        let result: JellyfinAuthenticationResponse
        switch choice.access {
        case .household:
            result = try await client.switchHouseholdUser(id: choice.id, secret: secret)
        case .saved(let account):
            selectJellyfinAccount(account)
            return
        case .signIn:
            let login = try signInClient(address: source.serverURL)
            result = try await login.authenticate(username: choice.name, password: secret)
        }
        try Task.checkCancellation()
        guard contains(source), result.user.id.caseInsensitiveCompare(choice.id) == .orderedSame else {
            throw MediaIntegrationError.unavailable("The signed-in profile changed. Open the profile picker again.")
        }
        try await saveAuthentication(result, client: client, name: "")
    }

    /// This device's id, as a server that counts devices is told it.
    var serverDeviceID: String { deviceID }

    func addSiloServer(_ client: SiloClient, account: SiloAccount, household: SiloProfile, name: String) async -> Bool {
        guard !isAddingServer else { return false }
        isAddingServer = true; errorMessage = nil
        defer { isAddingServer = false }
        do {
            // Validate the selected profile's access before saving a connection.
            _ = try await client.views(userID: account.id)
            try Task.checkCancellation()
            let address = client.http.base.absoluteString
            let existing = savedProfiles.firstIndex { $0.brand == .silo && $0.serverURL == address && $0.userID == account.id && $0.siloProfileID == household.id }
            let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = MediaServerProfile(id: existing.map { savedProfiles[$0].id } ?? UUID(),
                name: typed.isEmpty ? (existing.map { savedProfiles[$0].name } ?? "Silo · " + household.name) : typed, serverURL: address,
                username: account.username + " · " + household.name, userID: account.id, software: .silo, siloProfileID: household.id)
            let data = try JSONEncoder().encode(await client.credential())
            guard let secret = String(data: data, encoding: .utf8) else { throw MediaIntegrationError.invalidResponse }
            try await adopt(profile, token: secret, replacing: existing)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// A server signed in to: its token kept, it joins the list, and its
    /// shelves load before the sheet closes so the Library already has them.
    /// What spans every server follows behind.
    private func adopt(_ profile: MediaServerProfile, token: String, replacing existing: Int?) async throws {
        try MediaKeychainStore.save(token: token, profileID: profile.id)
        clients[profile.id] = nil
        serverKinds[profile.id] = nil
        serverExtensions[profile.id] = nil
        if let existing {
            savedProfiles[existing] = profile
        } else {
            savedProfiles.append(profile)
            servers[profile.id] = MediaServerState()
        }
        preferAccount(profile)
        updateActiveAccounts()
        persist()
        await loadServer(profile)
        Task { [weak self] in
            await self?.loadMDBListShelves()
            await self?.loadAddonCatalogs(on: [profile])
        }
    }

    func remove(_ profile: MediaServerProfile) {
        #if os(iOS)
        progressRequests[profile.id] = nil
        if aioResumeShelves.removeValue(forKey: profile.id) != nil { saveAIOResumeShelves() }
        #endif
        nativeSiloRecords[profile.id] = nil
        nativeSiloFavorites[profile.id] = nil
        nativeSiloWatchlist[profile.id] = nil
        for (id, session) in siloPlaybackSessions where session.sourceProfileID == profile.id {
            Task { await session.stop() }
            siloPlaybackSessions[id] = nil
        }
        loadIDs[profile.id] = nil
        inventoryLoad?.task.cancel()
        inventoryLoad = nil
        keptInventoryRead = nil
        inventoryGeneration = UUID()
        inventoryMemo = nil
        for (key, load) in detailLoads where key.hasPrefix(profile.id.uuidString + "|") {
            load.task.cancel()
            detailLoads[key] = nil
        }
        seriesReconcileTasks[profile.id]?.cancel()
        seriesReconcileTasks[profile.id] = nil
        reconciledSeriesServers.remove(profile.id)
        for (key, task) in importTasks where key.hasPrefix(profile.id.uuidString) { task.cancel() }
        MediaKeychainStore.delete(profileID: profile.id)
        clients[profile.id] = nil
        serverKinds[profile.id] = nil
        serverExtensions[profile.id] = nil
        savedProfiles.removeAll { $0.id == profile.id }
        updateActiveAccounts()
        servers[profile.id] = nil
        if heldPlayback?.profileID == profile.id { heldPlayback = nil }
        localPlayback.removeAll { $0.profileID == profile.id }
        persistLocalPlayback()
        playbackSessions = playbackSessions.filter { $0.value.profileID != profile.id }
        continueWatchingDismissals.removeAll { $0.profileID == profile.id }
        persistContinueWatchingDismissals()
        localFavorites.removeAll { $0.profileID == profile.id }
        persistLocalFavorites()
        var shelfChoices = savedShelves()
        if shelfChoices.removeValue(forKey: profile.id.uuidString) != nil {
            defaults.set(try? JSONEncoder().encode(shelfChoices), forKey: shelvesKey)
        }
        let pendingSnapshot = snapshotWrites.discard(key: profile.id)
        let snapshotFile = Self.snapshotURL(profileID: profile.id)
        Task.detached {
            await pendingSnapshot?.value
            try? FileManager.default.removeItem(at: snapshotFile)
        }
        // Its titles leave the MDBList shelves with it; the lists stay.
        mdbListShelves = mdbListShelves.map { shelf in
            MediaCatalog(root: shelf.root, items: shelf.items.filter { $0.serverID != profile.id })
        }
        persistMDBListSnapshot()
        #if os(iOS)
        heroPreferences.sources.removeAll { $0.root?.serverID == profile.id }
        saveHeroPreferences()
        #endif
        if selectedHeroCatalogID?.hasPrefix(profile.id.uuidString + "|") == true {
            selectedHeroCatalogID = nil
            saveHeroCatalogID(nil)
        }
        detailCache = detailCache.filter { !$0.key.hasPrefix(profile.id.uuidString) }
        counterparts = counterparts.filter { !$0.key.contains(profile.id.uuidString) }
        persist()
    }

    /// What the Media Servers tab asks for when it appears.
    ///
    /// Not `await`ed from the tab, and deliberately: the load is several
    /// requests deep and a viewer who switches tabs while it runs used to
    /// cancel it, come back, and find the work neither finished nor running.
    /// The store holds the task instead, so looking away costs nothing and
    /// looking back finds it done.
    ///
    /// It starts nothing for a server whose shelves are already loaded, and
    /// starts again for one whose attempt failed, which is the retry a viewer
    /// would otherwise have to find in a menu.
    func loadShelvesIfNeeded() {
        guard !profiles.isEmpty else { return }
        for profile in profiles { reconcileSeriesPositionsIfNeeded(for: profile) }
        // A load already running builds the Streaming Services row when it
        // is done.
        guard libraryLoad == nil else { return }
        let due = profiles.filter { profile in
            let current = self.state(of: profile)
            return MediaShelfLoad.shouldStart(profile: profile.id,
                                              loaded: current.isLoaded ? profile.id : nil,
                                              alreadyRunning: false,
                                              lastAttemptFailed: current.loadFailed)
        }
        guard !due.isEmpty else {
            refreshStreamingServicesIfNeeded()
            return
        }
        libraryLoad = Task { [weak self] in
            await self?.reload(servers: due)
            self?.libraryLoad = nil
        }
    }

    func reload() async {
        // Refresh Library is a fresh look at everything, the title list
        // behind the MDBList and trending rows included.
        inventoryMustRefetch = true
        await reload(servers: profiles)
        refreshStreamingServicesIfNeeded(force: true)
    }

    /// Fresh shelves from each of `targets` at once, then the shelves and
    /// catalogs that are drawn from them.
    private func reload(servers targets: [MediaServerProfile]) async {
        await restoreCachedLibrary()
        let currentTargets = targets.filter { contains($0) }
        guard !Task.isCancelled, !currentTargets.isEmpty else { return }
        // A reload is a fresh look at every server's titles; within it, the
        // MDBList shelves and the Streaming Services row share one fetch.
        inventoryMemo = nil
        inventoryLoad?.task.cancel()
        inventoryLoad = nil
        keptInventoryRead = nil
        inventoryGeneration = UUID()
        await withTaskGroup(of: Void.self) { group in
            for profile in currentTargets {
                group.addTask { await self.loadServer(profile) }
            }
        }
        // After the libraries, not before: MDBList is a request per list over
        // every server's titles, and the addon catalogs a request per enabled
        // catalog. The shelves should not wait behind either.
        await loadMDBListShelves()
        await loadAddonCatalogs(on: currentTargets)
        #if os(iOS)
        heroMixRefresh &+= 1
        #endif
        refreshHeroList()
        // The servers have just answered: a build that came back empty
        // while they were still loading is tried again now, not in fifteen
        // minutes.
        streamingFailedAt = nil
        refreshStreamingServicesIfNeeded()
    }

    /// One server's libraries and shelves.
    ///
    /// Its failure is its own: every other server's shelves stay up, and this
    /// one keeps whatever it showed last.
    private func loadServer(_ profile: MediaServerProfile) async {
        let requestID = UUID()
        loadIDs[profile.id] = requestID
        let isCurrent = { [unowned self] in
            self.loadIDs[profile.id] == requestID && self.contains(profile)
        }
        update(profile) { $0.isLoading = true }
        do {
            let source = try client(for: profile)
            let loaded = try await source.views(userID: profile.userID).map { $0.servedBy(profile.id) }
            // A server with no collections answers with an empty list, and one
            // too old to know the route answers an error. Neither is worth
            // costing the viewer the libraries that did load.
            // The BoxSet filter matches on the server's own kind, not on the
            // type it reports, so a promoted collection comes back here as well
            // as in the views above. Whatever a library already offers is the
            // library's.
            let known = Set(loaded.map(\.id))
            let oldState = state(of: profile)
            // Asking an AIOStreams server for every collection at once is asking
            // it for every catalog. Its collections are in libraries of their
            // own, so it is asked for those libraries' first pages only, and a
            // collection's titles wait until it is opened.
            let crawlable = await crawls(profile)
            let gathered: [MediaItem]?
            if crawlable {
                gathered = try? await source.allCollections(
                    userID: profile.userID, pageSize: MediaServerQuery.collectionPage,
                    maxPages: MediaServerQuery.collectionPages)
            } else {
                gathered = await collectionsByLibrary(on: source, userID: profile.userID)
            }
            let loadedCollections = (gathered ?? oldState.collections)
                .filter { !known.contains($0.id) }
                .map { $0.servedBy(profile.id) }
            // An AIOStreams server's libraries are the catalogs its viewer
            // arranged for it, in their order: they are its Library from the
            // start, as any Jellyfin app shows them, rather than shelves to
            // find one by one in Add Shelf.
            let selectedRoots = selectedShelfRoots(from: loaded + loadedCollections, profileID: profile.id,
                                                   starting: crawlable ? [] : loaded.filter { $0.type == "CollectionFolder" })
            let coldStart = state(of: profile).catalogs.isEmpty
            let oldCatalogs = Dictionary(oldState.catalogs.map { ($0.root.id, $0) }, uniquingKeysWith: { first, _ in first })
            var shelfFailure: Error?
            let loadShelf: @Sendable (Int) async -> (Int, Result<MediaCatalog, Error>) = { index in
                let root = selectedRoots[index]
                do {
                    let items = try await source.items(userID: profile.userID, parent: root,
                                                       sortBy: MediaServerQuery.shelfSort,
                                                       limit: MediaServerQuery.shelfLimit)
                    return (index, .success(MediaCatalog(root: root, items: items.map { $0.servedBy(profile.id) })))
                } catch { return (index, .failure(error)) }
            }
            let loadedCatalogs = await withTaskGroup(of: (Int, Result<MediaCatalog, Error>).self) { group in
                var next = min(4, selectedRoots.count)
                for index in 0..<next { group.addTask { await loadShelf(index) } }
                var result: [Int: MediaCatalog] = [:]
                for await (index, answer) in group {
                    if next < selectedRoots.count, !Task.isCancelled {
                        let index = next
                        group.addTask { await loadShelf(index) }
                        next += 1
                    }
                    let catalog: MediaCatalog
                    switch answer {
                    case .success(let loaded): catalog = loaded
                    case .failure(let error):
                        if shelfFailure == nil { shelfFailure = error }
                        guard let previous = oldCatalogs[selectedRoots[index].id] else { continue }
                        catalog = previous
                    }
                    result[index] = catalog
                    // On a device with no snapshot yet, reveal the first real
                    // shelf as soon as it arrives. Later results are committed
                    // together so a normal refresh does not repeatedly rebuild
                    // the screen.
                    if coldStart, isCurrent(), state(of: profile).catalogs.isEmpty, !catalog.items.isEmpty {
                        update(profile) { state in
                            state.roots = loaded
                            state.collections = loadedCollections
                            state.catalogs = [catalog]
                        }
                    }
                }
                return result.keys.sorted().compactMap { result[$0] }
            }
            guard isCurrent() else { return }
            update(profile) { state in
                state.roots = loaded
                state.collections = loadedCollections
                state.catalogs = loadedCatalogs
                state.isConnected = true
                state.isLoading = false
                state.loadFailed = shelfFailure != nil
                state.isLoaded = true
                state.refreshedAt = Date()
            }
            if let shelfFailure, !Self.isCancellation(shelfFailure) { report(shelfFailure, from: profile) }
            persistLibrarySnapshot(for: profile)
            // What was watched in other apps, into Continue Watching.
            Task { [weak self] in await self?.importServerProgress(for: profile) }
            // Counting what an AIOStreams server holds is fetching all of it.
            if crawlable {
                Task { [weak self] in
                    let counts = try? await source.libraryCounts(userID: profile.userID)
                    guard let self, self.loadIDs[profile.id] == requestID, self.contains(profile) else { return }
                    self.update(profile) { $0.counts = counts }
                    self.persistLibrarySnapshot(for: profile)
                }
            }
            if profile.brand == .silo {
                Task { [weak self] in await self?.refreshNativeSiloState(for: profile, requestID: requestID) }
            }
        } catch {
            guard isCurrent() else { return }
            // A cancelled load is the app's own bookkeeping, not a fault: a
            // second refresh replaces the first, and leaving a tab cancels what
            // it started. Reporting it put an alert reading "cancelled" in
            // front of a viewer who had simply opened the tab, and marked a
            // server offline that was never asked.
            //
            // It is still a load that stopped, though, and returning here
            // without saying so left the flag raised with nothing running
            // behind it -- the tab reading "Loading libraries…" for the rest
            // of the session, and every later attempt declining to start
            // because one was apparently already under way.
            let cancelled = Self.isCancellation(error)
            if !cancelled { report(error, from: profile) }
            update(profile) { state in
                if !cancelled { state.isConnected = false }
                state.loadFailed = true
                state.isLoading = false
            }
        }
    }

    // MARK: - Titles

    func refreshNativeSiloState(for profile: MediaServerProfile, requestID: UUID? = nil) async {
        guard contains(profile), profile.brand == .silo, let source = try? client(for: profile) as? SiloClient else { return }
        let expected = requestID ?? loadIDs[profile.id]
        async let history = source.recentPlayback()
        async let favorites = source.favorites()
        async let watchlist = source.watchlist()
        let loadedHistory = try? await history
        let loadedFavorites = try? await favorites
        let loadedWatchlist = try? await watchlist
        guard !Task.isCancelled, contains(profile), loadIDs[profile.id] == expected else { return }
        if let loadedHistory {
            var records = loadedHistory.map {
                LocalMediaPlayback(profileID: profile.id, item: $0.item.servedBy(profile.id), position: $0.position,
                    duration: $0.duration, updatedAt: $0.updatedAt, completed: $0.completed)
            }
            // History can omit a just-unwatched item. Keep the acknowledged
            // server action until newer server progress replaces it.
            for mark in nativeSiloRecords[profile.id] ?? [] where mark.explicitlyUnwatched == true {
                guard !records.contains(where: { $0.id == mark.id && $0.updatedAt > mark.updatedAt }) else { continue }
                records.removeAll { $0.id == mark.id }; records.append(mark)
            }
            nativeSiloRecords[profile.id] = records
        }
        if let loadedFavorites { nativeSiloFavorites[profile.id] = loadedFavorites.map { $0.servedBy(profile.id) } }
        if let loadedWatchlist { nativeSiloWatchlist[profile.id] = loadedWatchlist.map { $0.servedBy(profile.id) } }
        persistLibrarySnapshot(for: profile)
    }

    func setSiloWatchlist(_ item: MediaItem, on: Bool, profileID: UUID) {
        guard let profile = profiles.first(where: { $0.id == profileID && $0.brand == .silo }) else { return }
        var current = nativeSiloWatchlist[profileID] ?? []
        current.removeAll { $0.id == item.id }
        if on { current.insert(item.servedBy(profileID), at: 0) }
        nativeSiloWatchlist[profileID] = current
        persistLibrarySnapshot(for: profile)
    }

    func setMetadataSource(_ source: LibraryMetadataSource, episodes: Bool = false) {
        if episodes { episodeDataSource = source }
        else { metadataSource = source }
        defaults.set(source.rawValue, forKey: episodes ? LibraryMetadataSource.episodesKey : LibraryMetadataSource.metadataKey)
    }

    func metadataAvailable(_ source: LibraryMetadataSource) -> Bool { metadataCredentials.contains(source) }

    func tmdbBrowseGenres() async throws -> TMDBCatalogGenres {
        try await metadataResolver.browseGenres()
    }

    func tmdbDiscover(genreID: Int, kind: TMDBCatalogMediaKind, page: Int) async throws -> TMDBCatalogPage {
        try await metadataResolver.discover(genreID: genreID, kind: kind, page: page)
    }

    func tmdbWelcomePosters() async -> [TMDBWelcomePoster] {
        await metadataResolver.welcomePosters()
    }

    func tmdbWelcomePosters(for kind: TMDBCatalogMediaKind) async -> [TMDBWelcomePoster] {
        await metadataResolver.welcomePosters(for: kind)
    }

    func tmdbTitleLogo(for item: MediaItem) async -> URL? {
        await metadataResolver.titleLogo(for: displayItem(item))
    }

    /// The title's key art without words, for the iPhone Library's hero.
    func textlessPoster(for item: MediaItem) async -> URL? {
        await metadataResolver.textlessPoster(for: displayItem(item))
    }

    func castCredits(for item: MediaItem) async -> [LibraryCastMember] {
        await metadataResolver.cast(for: item)
    }

    func similarCatalogTitles(for item: MediaItem) async -> [MediaItem] {
        await metadataResolver.similar(for: displayItem(item))
    }

    /// Resolve a selected discovery result through the same source lookup as
    /// genre browsing. Recommendations themselves remain TMDB-only.
    func libraryCopy(of item: MediaItem) async -> MediaItem? {
        let vod = await searchProviderVOD(item.name)
        guard !Task.isCancelled else { return nil }
        if let match = vod.first(where: { MediaTitleMatch.isSame(item, $0.item) }) { return match.item }
        let servers = await searchServers(item.name)
        guard !Task.isCancelled else { return nil }
        return servers.groups.lazy.flatMap(\.items).first { MediaTitleMatch.isSame(item, $0) }
    }

    /// A chart title has no server to describe it, so it is always TMDB's,
    /// whatever source the Library's own titles use.
    private func metadataSourceUsed(for item: MediaItem) -> LibraryMetadataSource {
        if isCatalogOnly(item) { return .tmdb }
        return item.type == "Episode" ? episodeDataSource : metadataSource
    }

    func metadataRequestKey(for item: MediaItem) -> String {
        let source = metadataSourceUsed(for: item)
        if source == .provider { return "provider|" + item.libraryKey }
        return metadataKeys.key(for: item, source: source)
    }

    func displayItem(_ item: MediaItem) -> MediaItem {
        let source = metadataSourceUsed(for: item)
        guard source != .provider else { return item.withMetadata(nil) }
        return item.withMetadata(metadataSlot(metadataRequestKey(for: item)).value)
    }

    /// Called by visible cards and pages, never from a SwiftUI body. Library
    /// rendering stays synchronous and fetching cannot block focus or scrolling.
    func resolveMetadata(for item: MediaItem) async {
        let source = metadataSourceUsed(for: item)
        guard source != .provider, metadataAvailable(source),
              ["Movie", "Series", "Episode"].contains(item.type) else { return }
        let key = metadataRequestKey(for: item)
        guard metadataSlots[key]?.value == nil, pendingMetadata[key] == nil else { return }
        let raw = item.withMetadata(nil)
        var parent: MediaItem?
        if raw.type == "Episode" { parent = await metadataParent(for: raw) }
        guard let value = await metadataResolver.resolve(raw, source: source, parent: parent) else { return }
        // Results are keyed by source and original identity. A late response
        // cannot overwrite a new source choice or another server's title.
        await publishMetadata(value, for: key)
    }

    /// Joins an answer to the ones arriving with it and publishes them all in
    /// one write, a moment later. Returns once this one is published, so a
    /// caller that awaited it finds it there.
    private func publishMetadata(_ value: LibraryMetadata, for key: String) async {
        pendingMetadata[key] = value
        if metadataFlush == nil {
            metadataFlush = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let batch = self.pendingMetadata
                self.pendingMetadata = [:]
                self.metadataFlush = nil
                for (key, value) in batch { self.metadataSlot(key).value = value }
            }
        }
        await metadataFlush?.value
    }

    func metadataParent(for episode: MediaItem) async -> MediaItem? {
        if let packed = LibraryMetadataIdentity.packed(episode),
           let id = AIOStreamsItemID.make(.series, provider: packed.provider, value: packed.value) {
            return MediaItem(id: id, name: episode.seriesName ?? packed.value, type: "Series", overview: nil,
                productionYear: nil, primaryImageAspectRatio: nil, childCount: nil,
                providerIDs: [packed.provider: packed.value], serverID: episode.serverID)
        }
        guard let parent = series(of: episode) else { return nil }
        if let cached = detailCache[parent.libraryKey], Date().timeIntervalSince(cached.storedAt) < 600 {
            return cached.item.withMetadata(nil)
        }
        if let task = metadataParentLoads[parent.libraryKey] { return await task.value }
        let task = Task<MediaItem?, Never> { [weak self] in
            guard let self else { return nil }
            if parent.isProviderTitle { return await self.providerDetails(of: parent) }
            return try? await self.details(of: parent)
        }
        metadataParentLoads[parent.libraryKey] = task
        let result = await task.value
        metadataParentLoads[parent.libraryKey] = nil
        return result
    }

    func libraryExternalIdentity(_ item: MediaItem, requiring provider: String = "imdb") async -> MediaItem {
        guard ["imdb", "tmdb", "tvdb"].contains(provider) else { return item }
        let shown = displayItem(item)
        if LibraryMetadataIdentity.ids(shown)[provider] != nil { return shown }
        for source in [LibraryMetadataSource.tmdb, .tvdb] where metadataAvailable(source) {
            if let value = await metadataResolver.resolve(item, source: source, parent: nil) {
                let matched = item.withMetadata(value)
                if LibraryMetadataIdentity.ids(matched)[provider] != nil { return matched }
            }
        }
        return item
    }

    func items(in parent: MediaItem, filter: CatalogMediaFilter = .all) async throws -> [MediaItem] {
        if let place = ProviderItem(id: parent.id), let provider = parent.serverID {
            return filter.apply(to: try await providerChildren(of: place, provider: provider))
        }
        if Self.isMDBListShelfID(parent.id) {
            return filter.apply(to: catalogs.first { $0.id == parent.id }?.items ?? [])
        }
        guard let profile = profile(for: parent) else { return [] }
        return try await client(for: profile).items(userID: profile.userID, parent: parent,
                                                    sortBy: MediaServerQuery.shelfSort,
                                                    limit: MediaServerQuery.shelfLimit, filter: filter)
            .map { $0.servedBy(profile.id) }
    }

    // Seasons and episodes are numbered, not named: "Season 10" sorts before
    // "Season 2" by name. A season can also run long past the shelf's limit.
    func numberedChildren(of parent: MediaItem) async throws -> [MediaItem] {
        if let place = ProviderItem(id: parent.id), let provider = parent.serverID {
            return try await providerChildren(of: place, provider: provider)
        }
        guard let profile = profile(for: parent) else { return [] }
        return try await client(for: profile).items(userID: profile.userID,
            parent: parent, sortBy: "IndexNumber", limit: 500)
            .map { $0.servedBy(profile.id) }
    }

    /// The full record for an item. A shelf card carries only what a shelf needs.
    func details(of item: MediaItem) async throws -> MediaItem {
        if ProviderItem(id: item.id) != nil { return await providerDetails(of: item) }
        guard let profile = profile(for: item) else { return item }
        let key = profile.id.uuidString + "|" + item.id
        if let cached = detailCache[key], Date().timeIntervalSince(cached.storedAt) < 600 {
            return cached.item
        }
        let load: (id: UUID, task: Task<MediaItem, Error>)
        if let existing = detailLoads[key] { load = existing }
        else {
            let source = try client(for: profile)
            load = (UUID(), Task { try await source.item(userID: profile.userID, itemID: item.id).servedBy(profile.id) })
            detailLoads[key] = load
        }
        do {
            let detailed = try await load.task.value
            guard contains(profile), !load.task.isCancelled else { throw CancellationError() }
            if detailLoads[key]?.id == load.id {
                detailLoads[key] = nil
                cacheDetail(detailed, key: key)
            }
            try Task.checkCancellation()
            return detailed
        } catch {
            if detailLoads[key]?.id == load.id { detailLoads[key] = nil }
            throw error
        }
    }

    private func cacheDetail(_ item: MediaItem, key: String) {
        let cutoff = Date().addingTimeInterval(-600)
        detailCache = detailCache.filter { $0.value.storedAt > cutoff }
        if detailCache.count >= 256, let oldest = detailCache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            detailCache[oldest] = nil
        }
        detailCache[key] = CachedDetail(item: item, storedAt: Date())
    }

    func related(to item: MediaItem) async -> [MediaItem] {
        let genres = Set((item.genres ?? []).map { $0.lowercased() })
        let local = shelves.flatMap(\.items).filter { candidate in
            candidate.hasDetailPage && candidate.type == item.type
                && candidate.libraryKey != item.libraryKey
                && !genres.isEmpty
                && !genres.isDisjoint(with: Set((candidate.genres ?? []).map { $0.lowercased() }))
        }.sorted { left, right in
            let leftMatch = genres.intersection(Set((left.genres ?? []).map { $0.lowercased() })).count
            let rightMatch = genres.intersection(Set((right.genres ?? []).map { $0.lowercased() })).count
            return leftMatch > rightMatch
        }
        var remote: [MediaItem] = []
        if let profile = profile(for: item) {
            remote = (try? await client(for: profile)
                .similarItems(userID: profile.userID, itemID: item.id))?
                .filter { $0.id != item.id && $0.hasDetailPage }
                .map { $0.servedBy(profile.id) } ?? []
        }
        // Server recommendations can be empty or unavailable. Shelved movies
        // of matching genres keep the Related row useful on either platform.
        var seen: Set<String> = []
        return (remote + local).filter { candidate in
            let key = "\(candidate.name.lowercased())|\(candidate.productionYear ?? 0)"
            return seen.insert(key).inserted
        }.prefix(16).map { $0 }
    }

    /// A cast member's portrait, from the server that described them.
    func personImageURL(for person: MediaPerson, of item: MediaItem, width: Int = 300) -> URL? {
        guard person.primaryImageTag != nil, let personID = person.personID,
              let profile = profile(for: item) else { return nil }
        return try? client(for: profile)
            .imageURL(itemID: personID, type: "primary", maxWidth: width)
    }

    func nextUp(in series: MediaItem) async -> MediaItem? {
        guard let profile = profile(for: series) else { return nil }
        let next = try? await client(for: profile)
            .nextUp(userID: profile.userID, seriesID: series.id).first
        return next?.servedBy(profile.id)
    }

    /// Per-source scores, when the server keeps them. A Jellyfin server does
    /// not, so a failure here means "show what the item itself carries".
    func metrics(for item: MediaItem) async -> [MediaMetric] {
        guard let profile = profile(for: item) else { return [] }
        return (try? await client(for: profile).itemMetrics(itemID: item.id)) ?? []
    }

    // MARK: - Ratings

    /// IMDb, TMDB, Rotten Tomatoes, Metacritic and Letterboxd for a film or
    /// show. The server's own per-source scores come first, where it keeps
    /// them; MDBList fills in what they leave out when the viewer has
    /// connected it; what the title carries itself fills in the rest.
    func ratings(for item: MediaItem) async -> MediaRatings {
        let key = item.libraryKey
        if let stored = storedRatings[key],
           Date().timeIntervalSince(stored.foundAt) < Self.ratingsLifetime(of: stored.ratings) {
            return stored.ratings
        }
        if let running = ratingsLookups[key] { return await running.value }
        let lookup = Task { await self.lookUpRatings(for: item) }
        ratingsLookups[key] = lookup
        let found = await lookup.value
        ratingsLookups[key] = nil
        storedRatings[key] = StoredRatings(ratings: found, foundAt: Date())
        saveRatingsSoon()
        return found
    }

    /// The ratings already known for a title, without asking anyone: what a
    /// hero draws in its first frame.
    func knownRatings(for item: MediaItem) -> MediaRatings? {
        storedRatings[item.libraryKey]?.ratings
    }

    private func lookUpRatings(for item: MediaItem) async -> MediaRatings {
        var found = item.isProviderTitle ? MediaRatings() : MediaRatings(metrics: await metrics(for: item))
        // MDBList knows films and shows, not seasons or episodes. It is asked
        // even when the server has the first three: Metacritic and
        // Letterboxd come from nowhere else.
        if !found.isComplete || found.lacksListScores, item.type == "Movie" || item.type == "Series",
           let apiKey = MDBListKeychainStore.apiKey() {
            let ids = MediaTitleMatch.providerIDs(of: item)
            if let listed = try? await MDBListClient(apiKey: apiKey)
                .ratings(imdbID: ids["imdb"], tmdbID: ids["tmdb"], isShow: item.type == "Series") {
                found = found.filling(from: listed)
            }
        }
        return found.filling(from: MediaRatings(item: item))
    }

    /// A full set holds for days. One with a gap is asked about again sooner,
    /// in case the gap was a source that did not answer.
    private static func ratingsLifetime(of ratings: MediaRatings) -> TimeInterval {
        ratings.isComplete ? 3 * 24 * 60 * 60 : 12 * 60 * 60
    }

    private var storedRatings: [String: StoredRatings] {
        get {
            if let ratingsCache { return ratingsCache }
            let read = (try? Data(contentsOf: Self.ratingsURL))
                .flatMap { try? JSONDecoder().decode([String: StoredRatings].self, from: $0) } ?? [:]
            try? FileManager.default.removeItem(at: Self.ratingsURL.deletingLastPathComponent()
                .appendingPathComponent("Lineup-ratings.json"))
            ratingsCache = read
            return read
        }
        set { ratingsCache = newValue }
    }

    /// Written a moment after a lookup rather than at once, so a hero finding
    /// ten titles' ratings writes the file once.
    private func saveRatingsSoon() {
        guard ratingsSave == nil else { return }
        ratingsSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self else { return }
            self.ratingsSave = nil
            let monthAgo = Date().addingTimeInterval(-30 * 24 * 60 * 60)
            let kept = self.storedRatings.filter { $0.value.foundAt > monthAgo }
            let url = Self.ratingsURL
            Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(kept) else { return }
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// The second file: the first was written before Metacritic and
    /// Letterboxd were asked for, and a title it holds would go days without
    /// them.
    nonisolated private static var ratingsURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-ratings-v2.json")
    }

    func setFavorite(_ isFavorite: Bool, for item: MediaItem) async {
        guard let profile = profile(for: item) else { return }
        do {
            try await client(for: profile)
                .setFavorite(userID: profile.userID, itemID: item.id, isFavorite: isFavorite)
        } catch {
            report(error, from: profile)
        }
    }

    func setPlayed(_ isPlayed: Bool, for item: MediaItem) async {
        guard let profile = profile(for: item) else { return }
        do {
            try await client(for: profile)
                .setPlayed(userID: profile.userID, itemID: item.id, isPlayed: isPlayed)
            if contains(profile), profile.brand == .silo {
                let key = profile.id.uuidString + "|" + item.id
                let targets = item.isSeries ? (seriesEpisodes[key] ?? []) + [item] : [item]
                var records = nativeSiloRecords[profile.id] ?? []
                for target in targets {
                    let previous = records.first { $0.item.id == target.id }
                    let duration = target.runTimeTicks.map { max(1, Double($0) / 10_000_000) } ?? previous?.duration ?? 1
                    records.removeAll { $0.item.id == target.id }
                    records.append(LocalMediaPlayback(profileID: profile.id, item: target.servedBy(profile.id),
                        position: isPlayed ? duration : 0, duration: duration, updatedAt: Date(),
                        completed: isPlayed, explicitlyUnwatched: isPlayed ? nil : true))
                    detailCache[target.libraryKey] = nil
                }
                nativeSiloRecords[profile.id] = records
                persistLibrarySnapshot(for: profile)
            }
        } catch {
            report(error, from: profile)
        }
    }

    // MARK: - MDBList integration

    func connectMDBList(apiKey: String) async -> Bool {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            errorMessage = MDBListError.missingAPIKey.localizedDescription
            return false
        }
        isMDBListLoading = true
        defer { isMDBListLoading = false }
        do {
            let source = MDBListClient(apiKey: cleanKey)
            async let account = source.account()
            async let lists = source.catalogChoices()
            let loadedAccount = try await account
            let loadedLists = try await lists
            try MDBListKeychainStore.save(apiKey: cleanKey)
            mdbListAccount = loadedAccount
            rememberMDBTrackingAccount(loadedAccount, apiKey: cleanKey)
            mdbListCatalogs = loadedLists
            isMDBListConnected = true
            configureMDBTracking()
            mdbListTracking.credentialsValidated()
            hasLoadedMDBListIntegration = true
            errorMessage = nil
            if !savedMDBListShelfIDs().isEmpty { await loadMDBListShelves() }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func loadMDBListIntegration() async {
        guard let apiKey = MDBListKeychainStore.apiKey() else {
            isMDBListConnected = false
            mdbListAccount = nil
            mdbListCatalogs = []
            return
        }
        guard !isMDBListLoading else { return }
        isMDBListLoading = true
        defer { isMDBListLoading = false }
        do {
            let source = MDBListClient(apiKey: apiKey)
            async let account = source.account()
            async let lists = source.catalogChoices()
            mdbListAccount = try await account
            if let account = mdbListAccount { rememberMDBTrackingAccount(account, apiKey: apiKey) }
            mdbListCatalogs = try await lists
            isMDBListConnected = true
            configureMDBTracking()
            mdbListTracking.credentialsValidated()
        } catch {
            // A saved key still represents a configured integration. Keep it
            // connected during a temporary outage and surface the refresh
            // failure without throwing away the account.
            isMDBListConnected = true
            errorMessage = error.localizedDescription
        }
    }

    /// Account screens can appear repeatedly as the viewer changes tabs. The
    /// integration belongs to the store, so load it once per launch and let an
    /// explicit Refresh action handle later updates instead of issuing two
    /// network requests on every visit.
    func loadMDBListIntegrationIfNeeded() {
        guard isMDBListConnected, !hasLoadedMDBListIntegration,
              mdbListLoad == nil else { return }
        mdbListLoad = Task { [weak self] in
            guard let self else { return }
            await self.loadMDBListIntegration()
            self.hasLoadedMDBListIntegration = true
            self.mdbListLoad = nil
        }
    }

    func disconnectMDBList() {
        setMDBListTrackingEnabled(false)
        defaults.removeObject(forKey: LibraryTrackingPreferences.accountKey)
        mdbListLoad?.cancel()
        mdbListLoad = nil
        hasLoadedMDBListIntegration = false
        MDBListKeychainStore.delete()
        mdbListAccount = nil
        mdbListCatalogs = []
        isMDBListConnected = false
        errorMessage = nil
        mdbListShelves = []
        defaults.removeObject(forKey: mdbListShelvesKey)
        persistMDBListSnapshot()
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    var availableMDBListCatalogs: [MDBListCatalog] {
        mdbListCatalogs.filter { list in !mdbListShelves.contains(where: { $0.id == list.shelfID }) }
    }

    func addMDBListShelf(_ list: MDBListCatalog) async {
        guard !profiles.isEmpty, let apiKey = MDBListKeychainStore.apiKey(),
              !mdbListShelves.contains(where: { $0.id == list.shelfID }) else { return }
        do {
            async let entries = MDBListClient(apiKey: apiKey).items(in: list.id)
            async let titles = combinedInventory()
            let inventory = await titles
            if inventory.items.isEmpty, let failure = inventory.failure { throw failure }
            let matched = MDBListCatalogMatcher.match(try await entries, to: inventory.items)
            guard !mdbListShelves.contains(where: { $0.id == list.shelfID }) else { return }
            mdbListShelves.append(Self.mdbListShelf(list, items: matched))
            var ids = savedMDBListShelfIDs()
            if !ids.contains(list.id) { ids.append(list.id) }
            saveMDBListShelfIDs(ids)
            errorMessage = nil
            persistMDBListSnapshot()
        } catch {
            if !Self.isCancellation(error) { errorMessage = error.localizedDescription }
        }
    }

    /// The saved lists, each matched against every connected server's titles
    /// at once. A list that does not answer keeps the shelf it had.
    private func loadMDBListShelves() async {
        await restoreCachedLibrary()
        let selected = savedMDBListShelfIDs()
        guard !selected.isEmpty, let apiKey = MDBListKeychainStore.apiKey() else {
            if !mdbListShelves.isEmpty {
                mdbListShelves = []
                persistMDBListSnapshot()
            }
            return
        }
        guard !profiles.isEmpty else { return }
        do {
            let mdb = MDBListClient(apiKey: apiKey)
            let lists = try await mdb.catalogChoices()
            mdbListCatalogs = lists
            isMDBListConnected = true
            let inventory = await combinedInventory()
            if inventory.items.isEmpty, let failure = inventory.failure { throw failure }
            let titles = inventory.items
            let selectedLists = selected.compactMap { id in lists.first { $0.id == id } }
            let loaded = await withTaskGroup(of: MediaCatalog?.self) { group in
                for list in selectedLists {
                    group.addTask {
                        guard let entries = try? await mdb.items(in: list.id) else { return nil }
                        return Self.mdbListShelf(list, items: MDBListCatalogMatcher.match(entries, to: titles))
                    }
                }
                var shelves: [String: MediaCatalog] = [:]
                for await shelf in group {
                    if let shelf { shelves[shelf.id] = shelf }
                }
                return shelves
            }
            let previous = Dictionary(mdbListShelves.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            mdbListShelves = selectedLists.compactMap { loaded[$0.shelfID] ?? previous[$0.shelfID] }
            persistMDBListSnapshot()
        } catch {
            // MDBList being unavailable must never take the connected media
            // servers or their own shelves down with it.
        }
    }

    /// Every connected server's films and shows, servers in the order they
    /// were added, with the first failure for when none of them answered.
    func combinedInventory() async -> (items: [MediaItem], failure: Error?) {
        let sources = profiles.map(\.id)
        if let memo = inventoryMemo, memo.sources == sources, Date().timeIntervalSince(memo.at) < Self.inventoryLifetime {
            return (memo.items, nil)
        }
        // The copy kept on the device, for the real app only: tests run on a
        // store of their own and must not see one another's.
        if !inventoryMustRefetch, defaults === UserDefaults.standard {
            let read = keptInventoryRead ?? Task.detached(priority: .utility) { () -> KeptInventory? in
                try? FileManager.default.removeItem(at: Self.formerInventoryURL)
                guard let data = try? Data(contentsOf: Self.inventoryURL) else { return nil }
                return try? JSONDecoder().decode(KeptInventory.self, from: data)
            }
            keptInventoryRead = read
            let kept = await read.value
            if keptInventoryRead == read { keptInventoryRead = nil }
            if let memo = inventoryMemo, memo.sources == sources,
               Date().timeIntervalSince(memo.at) < Self.inventoryLifetime {
                return (memo.items, nil)
            }
            if let kept, kept.sources == sources, profiles.map(\.id) == sources,
               Date().timeIntervalSince(kept.at) < Self.inventoryLifetime, kept.at <= Date() {
                inventoryMemo = (sources, kept.at, kept.items)
                return (kept.items, nil)
            }
        }
        let requested = profiles
        let generation = inventoryGeneration
        let load: (id: UUID, profiles: [MediaServerProfile], task: Task<(items: [MediaItem], failure: Error?), Never>)
        if let existing = inventoryLoad, existing.profiles == requested { load = existing }
        else {
            inventoryLoad?.task.cancel()
            load = (UUID(), requested, Task { await self.fetchInventory() })
            inventoryLoad = load
        }
        let fetched = await load.task.value
        guard profiles == requested, inventoryGeneration == generation, !load.task.isCancelled else {
            return ([], CancellationError())
        }
        if inventoryLoad?.id == load.id { inventoryLoad = nil }
        if fetched.failure == nil {
            let at = Date()
            inventoryMemo = (sources, at, fetched.items)
            inventoryMustRefetch = false
            if defaults === UserDefaults.standard {
                let kept = KeptInventory(sources: sources, at: at, items: fetched.items)
                Task.detached(priority: .utility) {
                    guard let data = try? JSONEncoder().encode(kept) else { return }
                    try? data.write(to: Self.inventoryURL, options: .atomic)
                }
            }
        }
        return fetched
    }

    private func fetchInventory() async -> (items: [MediaItem], failure: Error?) {
        // A server's kind is learned as its shelves load, which is always
        // first; asking for it again here would cost every server a request.
        let targets = profiles.filter { serverKinds[$0.id] != .aiostreams }
            .map { ($0, try? client(for: $0)) }
        let answers = await withTaskGroup(of: (Int, Result<[MediaItem], Error>).self) { group in
            for (index, (profile, source)) in targets.enumerated() {
                group.addTask {
                    guard let source else { return (index, .failure(JellyfinError.authenticationFailed)) }
                    do {
                        let titles = try await source.allTitles(userID: profile.userID,
                                                                pageSize: MediaServerQuery.titlePage,
                                                                maxPages: MediaServerQuery.titlePages)
                        return (index, .success(titles.map { $0.servedBy(profile.id).cardOnly }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var answers: [Int: Result<[MediaItem], Error>] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
        var items: [MediaItem] = []
        var failure: Error?
        for index in targets.indices {
            switch answers[index] {
            case .success(let titles)?: items += titles
            case .failure(let error)?: if failure == nil { failure = error }
            case nil: break
            }
        }
        return (items, failure)
    }

    // MARK: - Local playback tracking

    /// A refreshed episode listing can change item IDs without changing the
    /// episode. Match only explicit coordinates inside the same identified
    /// series; callers separately require the same connected source profile.
    nonisolated private static func samePlaybackItem(_ left: MediaItem, _ right: MediaItem) -> Bool {
        if left.id == right.id { return true }
        guard left.type == "Episode", right.type == "Episode",
              let series = left.seriesID, !series.isEmpty, series == right.seriesID,
              let season = left.parentIndexNumber, season >= 0, season == right.parentIndexNumber,
              let number = left.indexNumber, number > 0, number == right.indexNumber else { return false }
        return true
    }

    func localPlaybackRecord(for item: MediaItem) -> LocalMediaPlayback? {
        guard let profileID = serverID(of: item) else { return nil }
        let rows = playbackRows
        let prefix = profileID.uuidString + "|"
        if item.type != "Episode" {
            if let held = heldPlayback, held.profileID == profileID, held.item.id == item.id { return held }
            return rows.positions[prefix + item.id].map { rows.records[$0] }
        }
        var candidateIndices: [Int] = []
        var seen: Set<Int> = []
        if let exact = rows.positions[prefix + item.id], seen.insert(exact).inserted {
            candidateIndices.append(exact)
        }
        // Straight to the records `samePlaybackItem` can accept, in the order
        // the show's own list has them. Reading the whole list for each
        // episode made a long show's card cost its history many times over.
        let sameID = rows.episodesByID[prefix + item.id] ?? []
        if let seriesID = item.seriesID, !seriesID.isEmpty {
            var matches = Set(sameID.filter { rows.records[$0].item.seriesID == seriesID })
            if let season = item.parentIndexNumber, let number = item.indexNumber {
                matches.formUnion(rows.episodesByPlace[EpisodePlace(show: prefix + seriesID, season: season,
                                                                    number: number)] ?? [])
            }
            for idx in matches.sorted() where seen.insert(idx).inserted { candidateIndices.append(idx) }
        }
        if sameID.contains(where: { !seen.contains($0) }),
           let seriesName = item.seriesName.map({ titleNames.normalized($0) }), !seriesName.isEmpty {
            for idx in sameID where rows.records[idx].item.seriesName.map({ titleNames.normalized($0) }) == seriesName
                && seen.insert(idx).inserted { candidateIndices.append(idx) }
        }
        var records: [LocalMediaPlayback] = []
        for idx in candidateIndices {
            let record = rows.records[idx]
            if Self.samePlaybackItem(record.item, item) { records.append(record) }
        }
        if let held = heldPlayback, held.profileID == profileID, Self.samePlaybackItem(held.item, item) {
            records.removeAll { $0.id == held.id }
            records.append(held)
        }
        return records.max { left, right in
            let leftQueued = left.isUpNext == true && left.explicitlyUnwatched != true
            let rightQueued = right.isUpNext == true && right.explicitlyUnwatched != true
            if leftQueued != rightQueued { return leftQueued }
            return left.updatedAt < right.updatedAt
        }
    }

    /// The progress a card should present. Films and episodes match directly;
    /// a series poster represents the active episode being watched in that
    /// show. Restored and genuine resume points outrank generated Up Next and
    /// completed history so the card always describes the viewer's real place.
    func displayedPlaybackRecord(for item: MediaItem) -> LocalMediaPlayback? {
        if let exact = localPlaybackRecord(for: item), !item.isSeries || isWatched(item) {
            if exact.explicitlyUnwatched != true || exact.isUpNext == true { return exact }
            if !item.isSeries { return nil }
        }
        guard item.isSeries else { return nil }
        guard let profileID = serverID(of: item) else { return nil }
        if seriesEpisodes[profileID.uuidString + "|" + item.id] != nil,
           let target = seriesPlayTarget(in: item), let record = localPlaybackRecord(for: target) {
            return record
        }
        let rows = playbackRows
        let prefix = profileID.uuidString + "|"
        var candidateIndices = rows.episodesBySeriesID[prefix + item.id] ?? []
        let normalizedName = titleNames.normalized(item.name)
        let byName = normalizedName.isEmpty ? [] : (rows.episodesBySeriesName[prefix + normalizedName] ?? [])
        if !byName.isEmpty {
            if candidateIndices.isEmpty {
                candidateIndices = byName
            } else {
                var seen = Set(candidateIndices)
                for idx in byName where seen.insert(idx).inserted { candidateIndices.append(idx) }
            }
        }
        var best: LocalMediaPlayback?
        for idx in candidateIndices {
            let record = rows.records[idx]
            guard record.explicitlyUnwatched != true || record.isUpNext == true else { continue }
            let belongsToSeries: Bool
            if let seriesID = record.item.seriesID { belongsToSeries = seriesID == item.id }
            else { belongsToSeries = record.item.seriesName?
                .localizedCaseInsensitiveCompare(item.name) == .orderedSame }
            guard belongsToSeries, usableQueuedPosition(record) else { continue }
            if let existing = best {
                if Self.prefersForDisplay(record, over: existing) { best = record }
            } else {
                best = record
            }
        }
        return best
    }

    nonisolated private static func displayPriority(_ record: LocalMediaPlayback) -> Int {
        if record.explicitlyUnwatched == true && record.isUpNext == true { return 0 }
        if !record.completed && record.isUpNext != true && record.position >= 5 { return 1 }
        if !record.completed && record.isUpNext == true { return 2 }
        if record.completed { return 3 }
        return 4
    }

    /// A legacy generated marker several episodes ahead is not a resume
    /// point. Hide it until the full order can repair it, including offline.
    private func usableQueuedPosition(_ record: LocalMediaPlayback) -> Bool {
        guard record.isUpNext == true, record.explicitlyUnwatched != true,
              let series = series(of: record.item), let key = episodeOrderKey(for: record.item),
              seriesEpisodes[key] == nil else { return true }
        return !SeriesResumePolicy.needsCheck(seriesRecords(of: series, profileID: record.profileID),
            isWatched: { [unowned self] in self.isWatched($0) })
    }

    nonisolated private static func prefersForDisplay(_ candidate: LocalMediaPlayback,
                                                       over existing: LocalMediaPlayback) -> Bool {
        let candidatePriority = displayPriority(candidate)
        let existingPriority = displayPriority(existing)
        if candidatePriority != existingPriority { return candidatePriority < existingPriority }
        return candidate.updatedAt > existing.updatedAt
    }

    /// One consistent line under artwork throughout the Library.
    func playbackStatus(for item: MediaItem) -> String? {
        playbackStatus(for: item, record: displayedPlaybackRecord(for: item))
    }

    /// What a card shows of where the viewer is: a play mark, a bar and a
    /// few words on the art, and for a show the episode under way along the
    /// card's bottom edge. A show -- its poster, or an episode standing in
    /// for it -- counts episodes ("8 of 16"); a film or an episode's own
    /// still counts time.
    func cardPlayback(for item: MediaItem, asShow: Bool) -> MediaCardPlayback? {
        let record = displayedPlaybackRecord(for: item)
        guard let record else {
            guard isWatched(item) else { return nil }
            return MediaCardPlayback(fraction: 1, label: "Watched", watched: true, episodeFraction: nil,
                                     spoken: (item.episodeCode.map { $0 + ", " } ?? "") + "watched")
        }
        let tracked = record.item
        let showLike = asShow && tracked.type == "Episode"
        if showLike {
            let place = episodePlace(of: tracked)
            let code = Self.shortCode(tracked)
            let label = place.map { "\($0.number) of \($0.total)" } ?? code ?? "Next"
            if record.completed {
                // Finished the last episode: the show is done.
                if let place, place.number < place.total {
                    return MediaCardPlayback(fraction: Double(place.number) / Double(place.total), label: label,
                                             watched: false, episodeFraction: nil,
                                             spoken: "Episode \(label), watched")
                }
                return MediaCardPlayback(fraction: 1, label: "Watched", watched: true, episodeFraction: nil,
                                         spoken: "Watched")
            }
            if record.isUpNext == true {
                let done = place.map { Double($0.number - 1) / Double($0.total) } ?? 0
                return MediaCardPlayback(fraction: done, label: label, watched: false, episodeFraction: nil,
                                         spoken: "Up next, episode \(label)")
            }
            let episode = record.fraction
            let through = place.map { (Double($0.number - 1) + episode) / Double($0.total) } ?? episode
            return MediaCardPlayback(fraction: through, label: label, watched: false,
                                     episodeFraction: place == nil ? nil : episode,
                                     spoken: "Episode \(label), " + Self.timeLeft(record, long: true))
        }
        if record.completed || (record.explicitlyUnwatched != true && isWatched(item) && record.fraction == 0) {
            return MediaCardPlayback(fraction: 1, label: "Watched", watched: true, episodeFraction: nil,
                                     spoken: "Watched")
        }
        if record.isUpNext == true {
            return MediaCardPlayback(fraction: 0, label: "Up next", watched: false, episodeFraction: nil,
                                     spoken: "Up next")
        }
        guard record.fraction > 0 else { return nil }
        return MediaCardPlayback(fraction: record.fraction, label: Self.timeLeft(record, long: false),
                                 watched: false, episodeFraction: nil, spoken: Self.timeLeft(record, long: true))
    }

    /// "S1 · E8", short enough to sit beside a bar.
    nonisolated private static func shortCode(_ episode: MediaItem) -> String? {
        guard let number = episode.indexNumber else { return nil }
        return "S\(episode.parentIndexNumber ?? 1) · E\(number)"
    }

    /// "42m left", "1h 12m left" -- or, said aloud, in words.
    nonisolated private static func timeLeft(_ record: LocalMediaPlayback, long: Bool) -> String {
        let minutes = max(1, Int(ceil(max(0, record.duration - record.position) / 60)))
        if long { return minutes == 1 ? "1 minute left" : "\(minutes) minutes left" }
        guard minutes >= 60 else { return "\(minutes)m left" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)h left" : "\(minutes / 60)h \(rest)m left"
    }

    /// Where an episode falls in its show, counted through every season and
    /// leaving specials out -- or nil until the show's episodes are known,
    /// which this asks for the first time it is wanted.
    func episodePlace(of episode: MediaItem) -> (number: Int, total: Int)? {
        guard episode.type == "Episode", let key = episodeOrderKey(for: episode) else { return nil }
        if let order = episodeOrders[key] {
            if let number = order.positions[episode.id] { return (number, order.total) }
            let currentID = seriesEpisodes[key]?.first { Self.samePlaybackItem($0, episode) }?.id
            guard let number = currentID.flatMap({ order.positions[$0] }) else { return nil }
            return (number, order.total)
        }
        requestEpisodeOrder(key: key, for: episode)
        return nil
    }

    private func episodeOrderKey(for episode: MediaItem) -> String? {
        guard let profileID = serverID(of: episode), let seriesID = episode.seriesID ?? series(of: episode)?.id, !seriesID.isEmpty
        else { return nil }
        return profileID.uuidString + "|" + seriesID
    }

    /// One fetch per show per session, made after the card asking has been
    /// drawn: a card asks while it is being drawn, and the answer must not
    /// change the Library under it in the same pass.
    private func requestEpisodeOrder(key: String, for episode: MediaItem) {
        guard !episodeOrderLoads.contains(key), ProviderItem(id: episode.id) == nil,
              let profile = profile(for: episode), let seriesID = episode.seriesID,
              let client = try? client(for: profile) else { return }
        episodeOrderLoads.insert(key)
        Task { [weak self] in
            guard let episodes = try? await client.episodes(userID: profile.userID, seriesID: seriesID),
                  let self, self.contains(profile) else { return }
            self.learnEpisodeOrder(episodes.map { $0.servedBy(profile.id) })
        }
    }

    /// A show's episodes, as where each one falls. Internal for tests.
    func learnEpisodeOrder(_ episodes: [MediaItem]) {
        let all = SeriesResumePolicy.ordered(episodes)
        if let first = all.first, let key = episodeOrderKey(for: first) { seriesEpisodes[key] = all }
        let ordered = LocalEpisodeProgressionPolicy.ordered(episodes).filter { ($0.parentIndexNumber ?? 1) > 0 }
        guard let first = ordered.first, let key = episodeOrderKey(for: first) else { return }
        var positions: [String: Int] = [:]
        for (index, value) in ordered.enumerated() { positions[value.id] = index + 1 }
        episodeOrders[key] = SeriesEpisodeOrder(total: ordered.count, positions: positions)
        if let series = series(of: first), let profileID = serverID(of: first),
           !seriesRecords(of: series, profileID: profileID).isEmpty { reconcileCachedSeries(for: first) }
    }

    private func playbackStatus(for item: MediaItem, record: LocalMediaPlayback?) -> String? {
        guard let record else {
            // A server-supplied watched flag may predate local tracking. It
            // still deserves the same visible treatment as a locally watched
            // title instead of leaving the checkmark to carry the state alone.
            guard isWatched(item) else { return nil }
            return item.episodeCode.map { $0 + " · Watched" } ?? "Watched"
        }
        let trackedItem = record.item
        let episodePrefix: String? = trackedItem.type == "Episode"
            ? (trackedItem.episodeCode ?? "S01E01")
            : nil
        if record.completed {
            return episodePrefix.map { $0 + " · Watched" } ?? "Watched"
        }
        if record.isUpNext == true {
            return episodePrefix.map { $0 + " · Next Ep." } ?? "Next Ep."
        }
        let remaining = max(0, record.duration - record.position)
        let minutes = max(1, Int(ceil(remaining / 60)))
        let time: String
        if trackedItem.type == "Episode" {
            time = minutes == 1 ? "1 minute left" : "\(minutes) minutes left"
        } else if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            time = rest == 0 ? "\(hours)h remaining" : "\(hours)h \(rest)m remaining"
        } else {
            time = "\(minutes)m remaining"
        }
        return episodePrefix.map { $0 + " · " + time } ?? time
    }

    func resumePosition(for item: MediaItem) -> TimeInterval? {
        if let record = localPlaybackRecord(for: item) { return LocalMediaTrackingPolicy.resumePosition(for: record) }
        guard profile(for: item)?.brand == .silo, !item.isPlayed,
              let percent = item.userData?.playedPercentage, percent.isFinite, percent > 0, percent < 100,
              let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        return Double(ticks) / 10_000_000 * percent / 100
    }

    func beginPlaybackSession(for item: MediaItem, id: UUID, startsOver: Bool = false,
                              nativeSilo: SiloPlaybackSession? = nil, mediaSourceID: String? = nil,
                              playedOn server: UUID? = nil, serverItemID: String? = nil) {
        // A Silo session is held, so closing the player stops it, whatever
        // server the title itself is from: one left open keeps a stream slot.
        if let nativeSilo {
            siloPlaybackSessions[id] = nativeSilo
            nativeSilo.retryAllowed = { [weak self, weak nativeSilo] in
                guard let self, let nativeSilo, let profileID = nativeSilo.sourceProfileID else { return false }
                return self.siloPlaybackSessions[id] === nativeSilo && self.profiles.contains { $0.id == profileID }
            }
        }
        guard let owner = serverID(of: item), recordSources.contains(owner) else { return }
        if nativeSilo == nil {
            beginServerReport(for: item, id: id, mediaSourceID: mediaSourceID,
                              playedOn: server.map { ($0, serverItemID ?? item.id) })
        }
        guard playbackSessions[id] == nil, let profileID = serverID(of: item) else { return }
        playbackSessions[id] = PlaybackSession(profileID: profileID, item: item.servedBy(profileID),
            initialPosition: startsOver ? 0 : (resumePosition(for: item) ?? 0),
            dismissalIDs: Set(continueWatchingDismissals.filter {
                $0.matches(item, profileID: profileID)
            }.map(\.id)))
        mdbPlaybackSessions[id] = MDBPlaybackSession(item: item.servedBy(profileID))
    }

    func endPlaybackSession(_ id: UUID) {
        flushLocalPlayback()
        if mdbPlaybackSessions[id]?.sample?.pictureInPicture == true {
            mdbPlaybackSessions[id]?.presentationEnded = true
            return
        }
        finishServerReport(id)
        finishMDBPlayback(id)
        playbackSessions[id] = nil
        endSiloPlayback(id)
    }

    private func endSiloPlayback(_ id: UUID) {
        guard let session = siloPlaybackSessions.removeValue(forKey: id) else { return }
        Task { [weak self] in
            await session.stop()
            guard let self, let profile = self.profiles.first(where: { $0.id == session.sourceProfileID }) else { return }
            await self.refreshNativeSiloState(for: profile)
        }
    }

    func releaseUnpresentedSiloPlayback(_ session: SiloPlaybackSession) {
        guard !siloPlaybackSessions.values.contains(where: { $0 === session }) else { return }
        Task { await session.stop() }
    }

    private func acceptsPlayback(of item: MediaItem, profileID: UUID, sessionID: UUID?) -> Bool {
        guard let sessionID else { return true }
        guard let session = playbackSessions[sessionID] else { return false }
        return session.profileID == profileID && Self.samePlaybackItem(session.item, item)
    }

    func trackPlayback(of item: MediaItem, position: TimeInterval, duration: TimeInterval,
                       sessionID: UUID? = nil) {
        if let sessionID, siloPlaybackSessions[sessionID]?.isReplanning == true { return }
        guard let profileID = serverID(of: item), recordSources.contains(profileID), position.isFinite, duration.isFinite,
              position >= 0, duration > 0,
              acceptsPlayback(of: item, profileID: profileID, sessionID: sessionID) else { return }
        if let sessionID { siloPlaybackSessions[sessionID]?.finalPosition(position) }
        if let sessionID, let prior = mdbPlaybackSessions[sessionID]?.sample {
            // The player's forced closing report can be newer than the
            // throttled transport sample; retain that final native clock.
            mdbPlaybackSessions[sessionID]?.sample = LibraryPlaybackSample(playing: prior.playing,
                pictureInPicture: prior.pictureInPicture, position: position, duration: duration)
        }
        guard localTrackingEnabled || mdbListTrackingEnabled else { return }

        let safePosition = min(position, duration)
        // A title only becomes history after somebody has genuinely started it.
        // This also prevents opening and immediately closing a stream from
        // displacing something the viewer was actually watching.
        guard safePosition >= 5 else { return }
        var startedPlaying = false
        if let sessionID, let session = playbackSessions[sessionID],
           !session.hasAdvanced, abs(safePosition - session.initialPosition) >= 5 {
            playbackSessions[sessionID]?.hasAdvanced = true
            startedPlaying = true
            let previousCount = continueWatchingDismissals.count
            continueWatchingDismissals.removeAll { session.dismissalIDs.contains($0.id) }
            if continueWatchingDismissals.count != previousCount { persistContinueWatchingDismissals() }
            // The episode the viewer actually chose supersedes an older
            // generated or manually queued next episode, without changing
            // that older episode's watched/unwatched state or resume point.
            if item.type == "Episode" {
                let scope = LocalContinueWatchingDismissal(item: item, profileID: profileID)
                for index in localPlayback.indices where localPlayback[index].item.id != item.id
                    && localPlayback[index].isUpNext == true
                    && scope.matches(localPlayback[index].item, profileID: localPlayback[index].profileID) {
                    localPlayback[index].isUpNext = nil
                }
            }
        }
        let completed: Bool
        if localTrackingEnabled {
            completed = LocalMediaTrackingPolicy.isComplete(position: safePosition, duration: duration)
        } else {
            // MDBList records a watch on pause/stop at 80%, rather than the
            // device tracker's 92%/last-two-minutes rule.
            completed = localPlaybackRecord(for: item)?.completed == true
                || (sessionID.flatMap { mdbPlaybackSessions[$0]?.sample?.playing } == false && safePosition / duration >= 0.8)
        }
        let resolvedMovieIDs = sessionID.flatMap { mdbPlaybackSessions[$0]?.target }
            .flatMap { $0.kind == .movie ? $0.ids : nil } ?? localPlaybackRecord(for: item)?.mdbMovieIDs
        let record = LocalMediaPlayback(profileID: profileID, item: item.servedBy(profileID),
            position: safePosition, duration: duration, updatedAt: Date(), completed: completed,
            nativeDuration: duration, mdbMovieIDs: resolvedMovieIDs)
        // Another title's progress is never held over this one's.
        if let held = heldPlayback, held.id != record.id { commitHeldPlayback() }
        let stored = localPlayback.first { $0.id == record.id }
        // A first record, a finish, or a change from Up Next or unwatched is
        // a change the Library should show at once; the minute-by-minute
        // creep of a position is not.
        let changesState = startedPlaying || stored == nil || stored?.completed != completed
            || stored?.isUpNext == true || stored?.explicitlyUnwatched == true
        heldPlayback = record
        if changesState || Date().timeIntervalSince(lastPlaybackCommit) >= 30 {
            commitHeldPlayback()
        }
    }

    /// The title playing now, into the Library and onto disk. The player
    /// calls this as it closes; the app does as it leaves the screen.
    func flushLocalPlayback() {
        commitHeldPlayback()
    }

    private func commitHeldPlayback() {
        guard let record = heldPlayback else { return }
        heldPlayback = nil
        lastPlaybackCommit = Date()
        let profileID = record.profileID
        let item = record.item
        let completed = record.completed
        let wasCompleted = localPlaybackRecord(for: item)?.completed == true
        localPlayback.removeAll {
            $0.profileID == profileID && $0.id != record.id && Self.samePlaybackItem($0.item, item)
        }
        if let index = localPlayback.firstIndex(where: { $0.id == record.id }) {
            localPlayback[index] = record
        } else {
            localPlayback.append(record)
        }
        // Bound recent progress, but never evict watched/unwatched truth or
        // hidden resume points just because more titles have been played.
        let retained = Dictionary(grouping: localPlayback, by: \.profileID).values.flatMap { records in
            records.sorted { $0.updatedAt > $1.updatedAt }.enumerated().compactMap { index, record -> LocalMediaPlayback? in
                let keepHiddenProgress = !record.completed
                    && isHiddenFromContinueWatching(record.item, profileID: record.profileID)
                return index < 200 || keepHiddenProgress || record.completed || record.isUpNext == true
                    || record.explicitlyUnwatched == true ? record : nil
            }
        }
        localPlayback = Array(retained)
        if completed {
            playbackSessions = playbackSessions.filter {
                $0.value.profileID != profileID || !Self.samePlaybackItem($0.value.item, item)
            }
        }
        if item.type == "Episode", completed, !wasCompleted { reconcileCachedSeries(for: item) }
        persistLocalPlayback()
        if item.type == "Episode", completed, !wasCompleted {
            Task { [weak self] in
                await self?.advanceAfterCompletedPlayback(item, profileID: profileID)
            }
        }
    }

    func clearLocalPlayback() {
        #if os(iOS)
        for id in recordSources { aioResumeShelves[id] = nil }
        saveAIOResumeShelves()
        #endif
        if !localTrackingEnabled {
            if let data = defaults.unpackedData(forKey: localPlaybackKey),
               let saved = try? JSONDecoder().decode([LocalMediaPlayback].self, from: data),
               let remaining = Self.encodedPlayback(saved.filter { !recordSources.contains($0.profileID) }) {
                defaults.set(remaining, forKey: localPlaybackKey)
            }
            return
        }
        playbackGeneration = UUID()
        let connected = recordSources
        if let held = heldPlayback, connected.contains(held.profileID) { heldPlayback = nil }
        localPlayback.removeAll { connected.contains($0.profileID) }
        persistLocalPlayback()
        playbackSessions = playbackSessions.filter { !connected.contains($0.value.profileID) }
        continueWatchingDismissals.removeAll { connected.contains($0.profileID) }
        persistContinueWatchingDismissals()
    }

    func isInContinueWatching(_ item: MediaItem) -> Bool {
        guard let profileID = serverID(of: item) else { return false }
        let scope = LocalContinueWatchingDismissal(item: item, profileID: profileID)
        return continueWatching.contains { scope.matches($0.item, profileID: $0.profileID) }
    }

    private func isHiddenFromContinueWatching(_ item: MediaItem, profileID: UUID) -> Bool {
        continueWatchingDismissals.contains { $0.matches(item, profileID: profileID) }
    }

    /// Hide a movie or the whole show while retaining progress and watched
    /// history. Only genuine playback in a later session restores its card.
    func removeFromContinueWatching(_ item: MediaItem) {
        guard let profileID = serverID(of: item) else { return }
        continueWatchingDismissals.removeAll { $0.matches(item, profileID: profileID) }
        continueWatchingDismissals.append(LocalContinueWatchingDismissal(item: item, profileID: profileID))
        persistContinueWatchingDismissals()
        // Preserve the freshest sample too, even if the usual 30-second
        // write interval has not elapsed yet.
        flushLocalPlayback()
    }

    func isLocalFavorite(_ item: MediaItem) -> Bool {
        guard let profileID = serverID(of: item) else { return false }
        return favoriteMedia.contains { $0.serverID == profileID && $0.id == item.id }
    }

    func setLocalFavorite(_ favorite: Bool, for item: MediaItem) {
        guard let profileID = serverID(of: item) else { return }
        if let profile = profiles.first(where: { $0.id == profileID && $0.brand == .silo }) {
            nativeSiloFavorites[profileID]?.removeAll { $0.id == item.id }
            persistLibrarySnapshot(for: profile)
        }
        localFavorites.removeAll { $0.profileID == profileID && $0.item.id == item.id }
        if favorite {
            localFavorites.append(LocalMediaFavorite(profileID: profileID,
                item: item.servedBy(profileID), addedAt: Date()))
        }
        persistLocalFavorites()
    }

    func setLocallyPlayed(_ played: Bool, for item: MediaItem, reportMDBList: Bool = true) {
        if reportMDBList {
            queueMDBMark(played, for: item)
            queueSimklMark(played, for: item)
        }
        guard localTrackingEnabled || mdbListTrackingEnabled else { return }
        guard let profileID = serverID(of: item) else { return }
        let key = profileID.uuidString + "|" + item.id
        let targets = item.isSeries ? (seriesEpisodes[key] ?? []) + [item] : [item]
        for target in targets { storePlayedMark(played, for: target, profileID: profileID) }
        if item.type == "Episode" {
            retireUpNext(for: item, profileID: profileID)
            if !played, item.seriesID != nil || item.seriesName != nil {
                queueAsUpNext(item, explicitlyUnwatched: true)
            }
            reconcileCachedSeries(for: item)
        } else if item.isSeries, let episode = seriesEpisodes[key]?.first {
            retireUpNext(for: episode, profileID: profileID)
            reconcileCachedSeries(for: episode)
        }
        persistLocalPlayback()
    }

    private func storePlayedMark(_ played: Bool, for item: MediaItem, profileID: UUID) {
        let previousDuration = localPlaybackRecord(for: item)?.duration
        let previousNativeDuration = localPlaybackRecord(for: item)?.nativeDuration
        // A queued progress sample must not undo an explicit watched change
        // when the player or app later flushes its pending write.
        if let held = heldPlayback, held.profileID == profileID, Self.samePlaybackItem(held.item, item) { heldPlayback = nil }
        playbackSessions = playbackSessions.filter {
            $0.value.profileID != profileID || !Self.samePlaybackItem($0.value.item, item)
        }
        localPlayback.removeAll { $0.profileID == profileID && Self.samePlaybackItem($0.item, item) }
        let duration = item.runTimeTicks.map { max(1, Double($0) / 10_000_000) }
            ?? previousDuration.map { max(1, $0) } ?? 1
        // Finished here, it stays a title played on this device.
        localPlayback.append(LocalMediaPlayback(profileID: profileID, item: item.servedBy(profileID),
            position: played ? duration : 0, duration: duration, updatedAt: Date(),
            completed: played, explicitlyUnwatched: played ? nil : true,
            nativeDuration: played ? previousNativeDuration : nil))
    }

    /// A real end-of-file is authoritative even when a stream reported no
    /// duration. Persist before the player closes or opens the next episode.
    func completePlayback(of item: MediaItem, sessionID: UUID? = nil) {
        guard let profileID = serverID(of: item) else { return }
        let acceptsLocal = acceptsPlayback(of: item, profileID: profileID, sessionID: sessionID)
        let acceptsMDB = mdbListTrackingEnabled && sessionID.flatMap({ mdbPlaybackSessions[$0] }).map({
            !$0.closed && $0.item.serverID == profileID && Self.samePlaybackItem($0.item, item)
        }) == true
        if let sessionID { finishServerReport(sessionID, completed: true) }
        let simklLinked = SimklTrackingStore.shared.isLinked
        guard acceptsLocal || acceptsMDB || simklLinked else { return }
        if let sessionID { finishMDBPlayback(sessionID, completed: true) }
        if simklLinked { queueSimklMark(true, for: item) }
        // A remote session may outlive the local completion threshold or a
        // cleared device history. Its final stop must not revive a retired
        // local session or overwrite an explicit watched/unwatched decision.
        guard acceptsLocal, localTrackingEnabled || mdbListTrackingEnabled else { return }
        let alreadyCompleted = localPlaybackRecord(for: item)?.completed == true
        setLocallyPlayed(true, for: item, reportMDBList: false)
        if item.type == "Episode", !alreadyCompleted {
            Task { [weak self] in await self?.advanceAfterCompletedPlayback(item, profileID: profileID) }
        }
    }

    /// Update an episode and keep Continue Watching pointed at the episode a
    /// viewer should play next. Generated Up Next records are distinct from
    /// genuine resume points, so rolling back never destroys real progress.
    func setEpisodePlayedAndAdvance(_ played: Bool, for episode: MediaItem) async {
        // The local mark is immediate and survives a server that is offline.
        applyLocalEpisodeProgression(played, for: episode, following: nil)
        let revision = localPlaybackRecord(for: episode)?.updatedAt
        let generation = playbackGeneration
        if !localTrackingEnabled, !mdbListTrackingEnabled, profile(for: episode)?.brand == .silo {
            await setPlayed(played, for: episode)
            return
        }
        if ProviderItem(id: episode.id) != nil {
            if played, let profileID = serverID(of: episode) {
                await advanceProviderEpisode(after: episode, profileID: profileID)
            }
            return
        }
        if episode.isSeries, let profile = profile(for: episode) {
            if let episodes = try? await client(for: profile).episodes(userID: profile.userID, seriesID: episode.id),
               generation == playbackGeneration, contains(profile),
               localPlaybackRecord(for: episode)?.updatedAt == revision {
                learnEpisodeOrder(episodes.map { $0.servedBy(profile.id) })
                setLocallyPlayed(played, for: episode, reportMDBList: false)
            }
            guard generation == playbackGeneration, contains(profile), isWatched(episode) == played else { return }
            await setPlayed(played, for: episode)
            return
        }
        guard episode.type == "Episode", let profile = profile(for: episode) else {
            await setPlayed(played, for: episode)
            return
        }

        let trackedEpisode: MediaItem
        if episode.seriesID == nil, let detailed = try? await details(of: episode) {
            trackedEpisode = detailed
        } else {
            trackedEpisode = episode
        }
        guard generation == playbackGeneration, contains(profile) else { return }
        if let index = localPlayback.firstIndex(where: { $0.profileID == profile.id && $0.item.id == episode.id }),
           localPlayback[index].updatedAt == revision {
            localPlayback[index].item = trackedEpisode.servedBy(profile.id)
            if !played { queueAsUpNext(trackedEpisode, explicitlyUnwatched: false) }
            persistLocalPlayback()
        }

        if let seriesID = trackedEpisode.seriesID,
           let episodes = try? await client(for: profile).episodes(userID: profile.userID, seriesID: seriesID),
           generation == playbackGeneration, contains(profile) {
            learnEpisodeOrder(episodes.map { $0.servedBy(profile.id) })
            // Reconcile CURRENT state, including edits to other episodes
            // made while this request was in flight. Never mark twice.
            reconcileCachedSeries(for: trackedEpisode)
        }
        guard generation == playbackGeneration, contains(profile),
              localPlaybackRecord(for: episode)?.updatedAt == revision else { return }
        await setPlayed(played, for: episode)
    }

    /// Internal for regression tests as well as the async server-backed path.
    func applyLocalEpisodeProgression(_ played: Bool, for episode: MediaItem,
                                      following: MediaItem?) {
        guard serverID(of: episode) != nil else { return }
        setLocallyPlayed(played, for: episode)
        guard episode.type == "Episode" else { return }
        if played, episodeOrderKey(for: episode).flatMap({ seriesEpisodes[$0] }) == nil {
            if let following { queueAsUpNext(following, explicitlyUnwatched: false) }
        }
        persistLocalPlayback()
    }

    /// A detail page gets the server's authoritative next episode while it is
    /// already loading. Remember it so every poster for that series shows the
    /// same useful position when the viewer returns to Library.
    /// The show an episode belongs to, as an item its page can be opened
    /// from. Nil when the episode does not say which show.
    func series(of episode: MediaItem) -> MediaItem? {
        guard episode.type == "Episode" else { return nil }
        var identified = episode.seriesID
        if identified == nil, let profileID = serverID(of: episode), episode.seriesName != nil {
            let scope = LocalContinueWatchingDismissal(item: episode, profileID: profileID)
            let matches = seriesEpisodes.values.compactMap { $0.first }.filter {
                scope.matches($0, profileID: serverID(of: $0) ?? profileID)
            }
            let ids = Set(matches.compactMap(\.seriesID))
            if ids.count == 1 { identified = ids.first }
        }
        guard let seriesID = identified, !seriesID.isEmpty else { return nil }
        let base = MediaItem(id: seriesID, name: episode.seriesName ?? episode.name, type: "Series", overview: nil,
                             productionYear: episode.productionYear, primaryImageAspectRatio: nil, childCount: nil,
                             providerIDs: episode.providerIDs, logoArtworkURL: episode.logoArtworkURL,
                             serverID: serverID(of: episode))
        return displayItem(base)
    }

    /// The show's saved position also remains available when its Continue
    /// Watching card is hidden or its server is offline.
    func continueWatchingEpisode(in series: MediaItem) -> MediaItem? {
        guard let server = serverID(of: series) else { return nil }
        if let episodes = seriesEpisodes[server.uuidString + "|" + series.id], !episodes.isEmpty {
            guard let target = seriesPlayTarget(in: series), !isWatched(target) else { return nil }
            return target
        }
        return seriesRecords(of: series, profileID: server).filter {
            !$0.completed && usableQueuedPosition($0) && ($0.isUpNext == true
                || ($0.explicitlyUnwatched != true && $0.position >= 5))
        }.sorted { Self.prefersForDisplay($0, over: $1) }.first?.item
    }

    /// Where a show picks up -- see `SeriesResumePolicy` -- with the show's
    /// posters brought into line with it.
    ///
    /// The show's own episodes are asked for, with their watched state, along
    /// with the server's next-up. Taken alone, that next-up used to be stored
    /// as the show's place, and for an episode played from another server or
    /// the IPTV provider it is out of date: the page then offered an episode
    /// already watched.
    func resumeEpisode(in series: MediaItem) async -> MediaItem? {
        guard series.isSeries else { return nil }
        guard ProviderItem(id: series.id) == nil, let profile = profile(for: series),
              let source = try? client(for: profile) else {
            return continueWatchingEpisode(in: series)
        }
        let generation = playbackGeneration
        async let asked = source.nextUp(userID: profile.userID, seriesID: series.id)
        async let listed = source.episodes(userID: profile.userID, seriesID: series.id)
        let serverNext = (try? await asked)?.first?.servedBy(profile.id)
        let episodes = (try? await listed)?.map { $0.servedBy(profile.id) }
        guard generation == playbackGeneration, contains(profile) else { return continueWatchingEpisode(in: series) }
        guard let episodes, !episodes.isEmpty else {
            return seriesPlayTarget(in: series, serverNext: serverNext)
        }
        return reconcileSeriesPlayback(in: series, episodes: episodes, serverNext: serverNext)
    }

    /// Pure read for every show Play button. It recomputes from published
    /// local records instead of retaining a page's stale Next Up answer.
    func seriesPlayTarget(in series: MediaItem, fallbackEpisodes: [MediaItem] = [],
                          serverNext: MediaItem? = nil) -> MediaItem? {
        guard let profileID = serverID(of: series) else { return nil }
        var episodes = seriesEpisodes[profileID.uuidString + "|" + series.id] ?? fallbackEpisodes
        let records = seriesRecords(of: series, profileID: profileID)
        let upcoming = records.filter { $0.isUpNext == true && $0.item.isUpcomingPlaceholder }.map(\.item).filter { upcoming in
            !episodes.contains { $0.parentIndexNumber == upcoming.parentIndexNumber && $0.indexNumber == upcoming.indexNumber }
        }
        episodes.append(contentsOf: upcoming)
        guard !episodes.isEmpty else {
            let saved = continueWatchingEpisode(in: series)
            return records.contains { $0.completed || $0.explicitlyUnwatched == true } ? saved : (saved ?? serverNext)
        }
        return SeriesResumePolicy.target(episodes: episodes, records: records,
            serverNext: serverNext, stillAiring: Self.isStillAiring(displayItem(series), episodes: episodes),
            isWatched: { [unowned self] in self.isWatched($0) })
    }

    /// Whether a show has more to come: its server or metadata says it is
    /// continuing, or, saying neither, its newest episode aired in the last
    /// four months. An ended show is not airing whatever its dates say.
    nonisolated static func isStillAiring(_ series: MediaItem, episodes: [MediaItem],
                                          now: Date = Date()) -> Bool {
        switch series.status?.lowercased() {
        case "continuing", "returning series", "in production": return true
        case "ended", "canceled", "cancelled": return false
        default:
            let newest = episodes.filter { ($0.parentIndexNumber ?? 0) > 0 }
                .compactMap(\.premiereDay).filter { $0 <= now }.max()
            guard let newest else { return false }
            return now.timeIntervalSince(newest) < 120 * 24 * 60 * 60
        }
    }

    /// The season of the episode last finished here, for a show page with
    /// nothing up next to open on: a show caught up with opens where the
    /// viewer was, not on its first season or its specials.
    func lastFinishedSeason(of series: MediaItem) -> Int? {
        guard let profileID = serverID(of: series) else { return nil }
        return seriesRecords(of: series, profileID: profileID).filter(\.completed)
            .max { $0.updatedAt < $1.updatedAt }?.item.parentIndexNumber
    }

    /// All server responses reconcile against live records on the main actor.
    /// Also used by regression tests to deliver out-of-order server snapshots.
    @discardableResult
    func reconcileSeriesPlayback(in series: MediaItem, episodes: [MediaItem],
                                 serverNext: MediaItem? = nil) -> MediaItem? {
        learnEpisodeOrder(episodes)
        let target = seriesPlayTarget(in: series, fallbackEpisodes: episodes, serverNext: serverNext)
        if let target { settleUpNext(target) } else { retireCaughtUpQueue(in: series) }
        return target
    }

    private func reconcileCachedSeries(for episode: MediaItem) {
        guard let series = series(of: episode), let key = episodeOrderKey(for: episode),
              let episodes = seriesEpisodes[key], !episodes.isEmpty else { return }
        if let target = seriesPlayTarget(in: series) { settleUpNext(target) } else { retireCaughtUpQueue(in: series) }
    }

    /// A show with episodes and nothing to play next is one caught up with
    /// while it is still airing. Whatever was queued for it then -- a special,
    /// or its first episode, which is where finishing the newest episode used
    /// to send it -- goes, so Continue Watching does not offer it. The next
    /// episode's placeholder, from its schedule, stays, and so does any
    /// episode with real progress in it.
    private func retireCaughtUpQueue(in series: MediaItem) {
        guard let profileID = serverID(of: series) else { return }
        let scope = LocalContinueWatchingDismissal(item: series, profileID: profileID)
        let before = localPlayback
        localPlayback = localPlayback.compactMap { record in
            guard record.profileID == profileID, record.isUpNext == true, record.item.type == "Episode",
                  !record.item.isUpcomingPlaceholder, record.explicitlyUnwatched != true,
                  scope.matches(record.item, profileID: record.profileID) else { return record }
            guard record.position >= 5 else { return nil }
            var kept = record
            kept.isUpNext = nil
            return kept
        }
        if before != localPlayback { persistLocalPlayback() }
        holdCaughtUpShow(series)
    }

    /// Keeps a show caught up with in Continue Watching, where it would
    /// otherwise vanish until its next episode reaches the server: by the
    /// next episode the show's schedule names, with the day it airs, or,
    /// when none is named yet, by a card saying more is coming. Asked once
    /// a session for each show.
    private func holdCaughtUpShow(_ series: MediaItem) {
        guard let profileID = serverID(of: series),
              let profile = profiles.first(where: { $0.id == profileID }) else { return }
        let records = seriesRecords(of: series, profileID: profileID)
        let held = records.filter { $0.isUpNext == true && $0.item.isUpcomingPlaceholder }
        // A scheduled episode already holds it.
        guard !held.contains(where: { $0.item.indexNumber != nil }),
              let finished = records.filter(\.completed).max(by: { $0.updatedAt < $1.updatedAt }),
              finished.item.parentIndexNumber != 0,
              caughtUpHolds.insert(profileID.uuidString + "|" + series.id).inserted else { return }
        let generation = playbackGeneration
        Task { [weak self] in
            guard let self else { return }
            let scheduled = await self.upcomingEpisode(after: finished.item, profile: profile)
            guard generation == self.playbackGeneration, self.contains(profile),
                  self.seriesPlayTarget(in: series) == nil else { return }
            let placeholder: MediaItem
            if let scheduled {
                placeholder = scheduled
                let generic = Set(held.map(\.item.id))
                self.localPlayback.removeAll { $0.profileID == profileID && generic.contains($0.item.id) }
            } else if held.isEmpty {
                placeholder = MediaItem(id: MediaItem.upcomingPrefix + "more|" + (finished.item.seriesID ?? series.id),
                    name: finished.item.seriesName ?? series.name, type: "Episode", overview: nil, productionYear: nil,
                    primaryImageAspectRatio: 16.0 / 9, childCount: nil, premiereDate: nil, indexNumber: nil,
                    // Kept with the specials, so nothing plays it or counts
                    // it as the next episode.
                    parentIndexNumber: 0, seriesName: finished.item.seriesName ?? series.name,
                    seriesID: finished.item.seriesID ?? series.id,
                    posterURL: self.showArtwork(seriesID: finished.item.seriesID ?? series.id, profile: profile),
                    serverID: profileID)
            } else {
                return
            }
            self.queueAsUpNext(placeholder, explicitlyUnwatched: false)
            // Where the show was in the row, not first because it was asked.
            if let index = self.localPlayback.firstIndex(where: {
                $0.profileID == profileID && $0.item.id == placeholder.id
            }) {
                self.localPlayback[index].updatedAt = finished.updatedAt
            }
            self.persistLocalPlayback()
        }
    }

    /// A show's wide artwork from its server, for a card standing in for an
    /// episode it does not have yet.
    private func showArtwork(seriesID: String, profile: MediaServerProfile) -> String? {
        guard let source = try? client(for: profile) else { return nil }
        return (source.imageURL(itemID: seriesID, type: "backdrop", maxWidth: 1280)
            ?? source.imageURL(itemID: seriesID, type: "primary", maxWidth: 1280))?.absoluteString
    }

    /// This device's records of a show's episodes.
    private func seriesRecords(of series: MediaItem, profileID: UUID) -> [LocalMediaPlayback] {
        let scope = LocalContinueWatchingDismissal(item: series, profileID: profileID)
        let rows = playbackRows
        let prefix = profileID.uuidString + "|"
        var indices = rows.episodesBySeriesID[prefix + series.id] ?? []
        let normalizedName = titleNames.normalized(series.name)
        let byName = normalizedName.isEmpty ? [] : (rows.episodesBySeriesName[prefix + normalizedName] ?? [])
        if !byName.isEmpty {
            if indices.isEmpty {
                indices = byName
            } else {
                var seen = Set(indices)
                for idx in byName where seen.insert(idx).inserted { indices.append(idx) }
            }
        }
        var records: [LocalMediaPlayback] = []
        records.reserveCapacity(indices.count + 1)
        for idx in indices {
            let record = rows.records[idx]
            if scope.matches(record.item, profileID: record.profileID) {
                records.append(record)
            }
        }
        if let held = heldPlayback, held.item.type == "Episode",
           scope.matches(held.item, profileID: held.profileID) {
            records.removeAll { $0.id == held.id }
            records.append(held)
        }
        return records
    }

    /// Makes the show's Up Next the episode it picks up at, so its posters say
    /// what its page does. An episode under way is already its own place,
    /// one the viewer marked unwatched is already queued, and one already
    /// watched -- a finished show starting again -- is not made unwatched.
    private func settleUpNext(_ target: MediaItem) {
        guard let profileID = serverID(of: target) else { return }
        let before = localPlayback
        let records = series(of: target).map { seriesRecords(of: $0, profileID: profileID) } ?? []
        let alreadyThere = records.contains { record in
            Self.samePlaybackItem(record.item, target) && (record.isUpNext == true
                || (!record.completed && record.explicitlyUnwatched != true && record.position >= 5))
        }
        let watched = isWatched(target)
        retireUpNext(for: target, profileID: profileID, keeping: watched ? nil : target.id)
        if !alreadyThere && !watched { queueAsUpNext(target, explicitlyUnwatched: false) }
        if before != localPlayback { persistLocalPlayback() }
    }

    func rememberNextUp(_ episode: MediaItem) {
        guard episode.type == "Episode", let profileID = serverID(of: episode) else { return }
        let key = Self.seriesKey(for: episode)
        let hasRealProgress = localPlayback.contains { record in
            record.profileID == profileID && Self.seriesKey(for: record.item) == key
                && !record.completed && record.isUpNext != true && record.position >= 5
                && record.explicitlyUnwatched != true
        }
        let records = series(of: episode).map { seriesRecords(of: $0, profileID: profileID) } ?? []
        guard !hasRealProgress, !records.contains(where: {
            $0.completed || $0.explicitlyUnwatched == true || $0.position >= 5
        }) else {
            // The server's next episode straight after the last one finished
            // here -- finished here, or on another device the server told us
            // of -- is the show's place, without waiting for its episode list.
            if !hasRealProgress,
               let finished = records.filter(\.completed).max(by: { $0.updatedAt < $1.updatedAt }),
               Self.comesNext(episode, after: finished.item),
               !records.contains(where: { $0.isUpNext == true && $0.explicitlyUnwatched == true }) {
                settleUpNext(episode)
                return
            }
            reconcileCachedSeries(for: episode)
            return
        }
        retireUpNext(for: episode, profileID: profileID)
        queueAsUpNext(episode, explicitlyUnwatched: false)
        persistLocalPlayback()
    }

    /// The episode straight after another: the next in its season, or the
    /// first of the next season.
    nonisolated static func comesNext(_ episode: MediaItem, after previous: MediaItem) -> Bool {
        guard let season = episode.parentIndexNumber, let number = episode.indexNumber,
              let lastSeason = previous.parentIndexNumber, let lastNumber = previous.indexNumber,
              season > 0, lastSeason > 0 else { return false }
        return (season == lastSeason && number == lastNumber + 1) || (season == lastSeason + 1 && number == 1)
    }

    func isWatched(_ item: MediaItem) -> Bool {
        if item.isSeries, let profileID = serverID(of: item),
           let episodes = seriesEpisodes[profileID.uuidString + "|" + item.id], !episodes.isEmpty {
            let main = episodes.filter { $0.parentIndexNumber != 0 }
            return (main.isEmpty ? episodes : main).allSatisfy { isWatched($0) }
        }
        if let local = localPlaybackRecord(for: item) {
            if local.explicitlyUnwatched == true { return false }
            if local.completed { return true }
            if local.position >= 5 || local.isUpNext == true { return false }
        }
        if item.type == "Episode", let series = series(of: item), let profileID = serverID(of: item),
           let season = item.parentIndexNumber, let number = item.indexNumber,
           let latest = seriesRecords(of: series, profileID: profileID).filter({
               $0.completed || $0.explicitlyUnwatched == true || $0.position >= 5
           }).max(by: { $0.updatedAt < $1.updatedAt }),
           let localSeason = latest.item.parentIndexNumber, let localNumber = latest.item.indexNumber,
           (season, number) > (localSeason, localNumber) {
            // Playback from another device/server is not proof that this
            // viewer has seen the later episodes. Explicit local marks above
            // still win, including manually watched episodes further ahead.
            return false
        }
        return item.isPlayed
    }

    private func followingUnwatchedEpisode(after episode: MediaItem,
                                           profile: MediaServerProfile) async -> MediaItem? {
        guard let seriesID = episode.seriesID else { return nil }
        guard let episodes = try? await client(for: profile)
            .episodes(userID: profile.userID, seriesID: seriesID) else { return nil }
        let marked = episodes.map { $0.servedBy(profile.id) }
        learnEpisodeOrder(marked)
        return LocalEpisodeProgressionPolicy.nextEpisode(after: episode,
            in: marked,
            isWatched: { [weak self] in self?.isWatched($0) == true })
    }

    /// Nothing comes after this episode on its server, specials aside.
    private func isLastEpisodeOnServer(_ episode: MediaItem, profile: MediaServerProfile) async -> Bool {
        guard let seriesID = episode.seriesID,
              let episodes = try? await client(for: profile).episodes(userID: profile.userID, seriesID: seriesID)
        else { return false }
        let numbered = SeriesResumePolicy.ordered(episodes).filter { ($0.parentIndexNumber ?? 0) > 0 }
        return numbered.last?.id == episode.id
    }

    /// The episode after this one when its server does not have it yet: the
    /// next one the show's schedule lists, as a placeholder Continue Watching
    /// can hold the show by. Its still, or the show's backdrop when the
    /// schedule has none, is the card's picture.
    private func upcomingEpisode(after episode: MediaItem, profile: MediaServerProfile) async -> MediaItem? {
        guard let season = episode.parentIndexNumber, season > 0, let number = episode.indexNumber,
              let seriesID = episode.seriesID, let show = series(of: episode) else { return nil }
        let detailed = (try? await details(of: show)) ?? show
        guard let ids = detailed.providerIDs, !ids.isEmpty,
              let next = await TVMazeSchedule.nextEpisode(afterSeason: season, number: number, providerIDs: ids)
        else { return nil }
        let still = next.image?.original ?? next.image?.medium
            ?? backdropURL(for: detailed, width: 1280)?.absoluteString
        return MediaItem(id: MediaItem.upcomingPrefix + String(next.id),
                         name: next.name ?? "Episode \(next.number ?? 0)", type: "Episode",
                         overview: next.summary.map(TVMazeSchedule.plainText),
                         productionYear: nil, primaryImageAspectRatio: 16.0 / 9, childCount: nil,
                         premiereDate: next.airstamp, indexNumber: next.number,
                         parentIndexNumber: next.season, seriesName: episode.seriesName, seriesID: seriesID,
                         posterURL: still, serverID: profile.id)
    }

    /// The episode after this one, in watching order, when there is one to
    /// play: for the player's Next Episode, and for where an episode's end
    /// leads. Nil for a film, for the last episode, and for one not aired.
    func episodeAfter(_ episode: MediaItem) async -> MediaItem? {
        guard episode.type == "Episode", !episode.isUpcomingPlaceholder else { return nil }
        if ProviderItem(id: episode.id) != nil { return nil }
        guard let profileID = serverID(of: episode),
              let profile = profiles.first(where: { $0.id == profileID }) else { return nil }
        let tracked = episode.seriesID == nil ? ((try? await details(of: episode)) ?? episode) : episode
        guard let seriesID = tracked.seriesID,
              let episodes = try? await client(for: profile).episodes(userID: profile.userID, seriesID: seriesID)
        else { return nil }
        let ordered = SeriesResumePolicy.ordered(episodes.map { $0.servedBy(profile.id) })
        guard let index = ordered.firstIndex(where: { $0.id == tracked.id }), index + 1 < ordered.count else {
            return nil
        }
        let next = ordered[index + 1]
        return next.isUnaired ? nil : next
    }

    /// The episodes of an episode's season, in order, for the player's
    /// Episodes row: a server's from its show's list, the IPTV provider's
    /// from its catalog. Ones not yet on the air are left out, having
    /// nothing to play.
    func seasonEpisodes(of episode: MediaItem) async -> [MediaItem] {
        guard episode.type == "Episode", !episode.isUpcomingPlaceholder else { return [] }
        let all: [MediaItem]
        var season = episode.parentIndexNumber
        if case .episode(let seriesID, _)? = ProviderItem(id: episode.id) {
            guard let profileID = providerVOD.profile(episode.serverID)?.id,
                  let loaded = try? await providerVOD.catalog(profileID),
                  let show = loaded.index.show(seriesID: seriesID, in: loaded.catalog),
                  let episodes = try? await providerVOD.episodes(of: show, provider: profileID) else { return [] }
            all = episodes.map { ProviderVOD.item(for: $0, of: show, provider: profileID) }
        } else {
            guard let profileID = serverID(of: episode),
                  let profile = profiles.first(where: { $0.id == profileID }) else { return [] }
            let tracked = episode.seriesID == nil ? ((try? await details(of: episode)) ?? episode) : episode
            season = tracked.parentIndexNumber
            guard let seriesID = tracked.seriesID,
                  let episodes = try? await client(for: profile).episodes(userID: profile.userID, seriesID: seriesID)
            else { return [] }
            all = episodes.map { $0.servedBy(profile.id) }
        }
        return LocalEpisodeProgressionPolicy.ordered(all)
            .filter { $0.parentIndexNumber == season && !$0.isUnaired }
    }

    private func advanceAfterCompletedPlayback(_ episode: MediaItem, profileID: UUID) async {
        let generation = playbackGeneration
        if ProviderItem(id: episode.id) != nil {
            await advanceProviderEpisode(after: episode, profileID: profileID)
            return
        }
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return }
        let tracked = episode.seriesID == nil
            ? ((try? await details(of: episode)) ?? episode)
            : episode
        guard generation == playbackGeneration, contains(profile) else { return }
        if let index = localPlayback.firstIndex(where: { $0.profileID == profileID && $0.item.id == episode.id }) {
            localPlayback[index].item = tracked.servedBy(profileID)
        }
        var following = await followingUnwatchedEpisode(after: tracked, profile: profile)
        // The last episode the server has, of a show still airing: the next
        // one, from the show's schedule, holds its place in Continue Watching
        // until it arrives, rather than the show leaving the row.
        if following == nil, await isLastEpisodeOnServer(tracked, profile: profile) {
            following = await upcomingEpisode(after: tracked, profile: profile)
        }
        guard generation == playbackGeneration, contains(profile),
              localPlaybackRecord(for: episode)?.completed == true else { return }
        reconcileCachedSeries(for: tracked)
        if let following, following.isUpcomingPlaceholder, let series = series(of: tracked) {
            let records = seriesRecords(of: series, profileID: profileID)
            let latest = records.filter { $0.completed }.max { $0.updatedAt < $1.updatedAt }
            if latest?.item.id == episode.id, continueWatchingEpisode(in: series) == nil {
                queueAsUpNext(following, explicitlyUnwatched: false)
                persistLocalPlayback()
            }
        }
    }

    /// Repair records written before automatic playback completion advanced a
    /// series. It runs once per server, off the visible Library path.
    private func reconcileSeriesPositionsIfNeeded(for profile: MediaServerProfile) {
        guard !reconciledSeriesServers.contains(profile.id),
              seriesReconcileTasks[profile.id] == nil else { return }
        seriesReconcileTasks[profile.id] = Task { [weak self] in
            guard let self else { return }
            await self.reconcileSeriesPositions(for: profile)
            guard !Task.isCancelled, self.contains(profile) else { return }
            self.reconciledSeriesServers.insert(profile.id)
            self.seriesReconcileTasks[profile.id] = nil
        }
    }

    private func reconcileSeriesPositions(for profile: MediaServerProfile) async {
        let generation = playbackGeneration
        let sources = sourceCatalogs, history = localPlayback
        let records: [(seriesID: String, record: LocalMediaPlayback)] = await Task.detached(priority: .utility) {
            // Legacy history keeps the provider's series name. This lookup
            // needs its original titles/IDs, not metadata for every shelf.
            let series = sources.flatMap(\.items).filter { $0.isSeries && $0.serverID == profile.id }
            return history.compactMap { record -> (seriesID: String, record: LocalMediaPlayback)? in
                guard record.profileID == profile.id, record.item.type == "Episode" else { return nil }
                if let seriesID = record.item.seriesID { return (seriesID, record) }
                guard let name = record.item.seriesName,
                      let matched = series.first(where: {
                          $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
                      }) else { return nil }
                return (matched.id, record)
            }
        }.value
        guard !Task.isCancelled, generation == playbackGeneration, contains(profile) else { return }
        let grouped = Dictionary(grouping: records) { $0.seriesID }
        guard let source = try? client(for: profile) else { return }
        for (seriesID, entries) in grouped {
            let values = entries.map { $0.record }
            guard !Task.isCancelled, contains(profile) else { return }
            guard SeriesResumePolicy.needsCheck(values, isWatched: { [unowned self] in self.isWatched($0) }) else {
                continue
            }
            async let asked = source.nextUp(userID: profile.userID, seriesID: seriesID)
            async let listed = source.episodes(userID: profile.userID, seriesID: seriesID)
            let serverNext = (try? await asked)?.first?.servedBy(profile.id)
            guard let episodes = (try? await listed)?.map({ $0.servedBy(profile.id) }),
                  !episodes.isEmpty, contains(profile), generation == playbackGeneration else { continue }
            let show = MediaItem(id: seriesID, name: episodes.first?.seriesName ?? "", type: "Series",
                overview: nil, productionYear: nil, primaryImageAspectRatio: nil, childCount: nil, serverID: profile.id)
            guard !seriesRecords(of: show, profileID: profile.id).isEmpty else { continue }
            reconcileSeriesPlayback(in: show, episodes: episodes, serverNext: serverNext)
        }
    }


    /// Retiring a queue entry must not delete the user's watched-state override.
    private func retireUpNext(for episode: MediaItem, profileID: UUID, keeping itemID: String? = nil) {
        let scope = LocalContinueWatchingDismissal(item: episode, profileID: profileID)
        localPlayback = localPlayback.compactMap { record in
            guard record.profileID == profileID, record.isUpNext == true, record.item.id != itemID,
                  scope.matches(record.item, profileID: record.profileID) else { return record }
            guard record.explicitlyUnwatched == true else { return nil }
            var saved = record
            saved.isUpNext = nil
            return saved
        }
    }

    private func queueAsUpNext(_ episode: MediaItem, explicitlyUnwatched: Bool) {
        guard localTrackingEnabled || mdbListTrackingEnabled else { return }
        guard let profileID = serverID(of: episode), !isWatched(episode) else { return }
        if !explicitlyUnwatched, let index = localPlayback.firstIndex(where: {
            $0.profileID == profileID && Self.samePlaybackItem($0.item, episode) && $0.explicitlyUnwatched == true
        }) {
            localPlayback[index].isUpNext = true
            return
        }
        if let progress = localPlaybackRecord(for: episode), progress.position >= 5, !progress.completed,
           progress.explicitlyUnwatched != true,
           let index = localPlayback.firstIndex(where: { $0.id == progress.id }) {
            localPlayback[index].updatedAt = Date()
            return
        }
        localPlayback.removeAll { $0.profileID == profileID && Self.samePlaybackItem($0.item, episode) }
        let duration = episode.runTimeTicks.map { max(1, Double($0) / 10_000_000) } ?? 1
        localPlayback.append(LocalMediaPlayback(profileID: profileID, item: episode.servedBy(profileID),
            position: 0, duration: duration, updatedAt: Date(), completed: false,
            explicitlyUnwatched: explicitlyUnwatched, isUpNext: true))
    }

    nonisolated private static func seriesKey(for episode: MediaItem) -> String {
        if let seriesID = episode.seriesID, !seriesID.isEmpty { return "id:" + seriesID }
        if let name = episode.seriesName, !name.isEmpty {
            return "name:" + name.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        return "episode:" + episode.id
    }

    /// Where a local record can belong: every connected server, and the IPTV
    /// provider, whose titles are played and remembered the same way.
    private var recordSources: Set<UUID> {
        var sources = Set(profiles.map(\.id))
        // Every provider signed in, not only the ones shown: a show watched
        // from one keeps its place while another is chosen.
        sources.formUnion(providerVOD.profiles.map(\.id))
        return sources
    }

    private var playbackForConnectedServers: [LocalMediaPlayback] { playbackRows.records }

    /// All visible cards share the same account-scoped history. Resolve the
    /// merge once and keep its item index for exact progress lookups.
    private var playbackRows: PlaybackRows {
        let connected = recordSources
        let usesMDB = localTrackingEnabled && mdbListTrackingEnabled && remoteMDBAccount != nil
            && remoteMDBAccount == mdbListTracking.account
        let active = Set(playbackSessions.values.filter(\.hasAdvanced).map { $0.profileID.uuidString + "|" + $0.item.id })
        if let cached = cachedPlaybackRows, cached.revision == playbackRowsRevision,
           cached.connected == connected, cached.usesMDB == usesMDB, cached.playing == active {
            return cached
        }
        var records = localPlayback.filter { connected.contains($0.profileID) }
        let mdb = usesMDB ? remoteMDBPlayback : []
        let simkl = SimklTrackingStore.shared.isLinked ? remoteSimklPlayback : []
        let remoteRecords = mdb + simkl + nativeSiloRecords.values.flatMap({ $0 })
        var positions = Dictionary(records.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for remote in remoteRecords where connected.contains(remote.profileID) {
            if let position = positions[remote.id] {
                if active.contains(remote.id) || records[position].updatedAt >= remote.updatedAt { continue }
                records[position] = remote
            } else {
                positions[remote.id] = records.count
                records.append(remote)
            }
        }
        var episodesBySeriesID: [String: [Int]] = [:]
        var episodesBySeriesName: [String: [Int]] = [:]
        var episodesByID: [String: [Int]] = [:]
        var episodesByPlace: [EpisodePlace: [Int]] = [:]
        for (idx, record) in records.enumerated() where record.item.type == "Episode" {
            let prefix = record.profileID.uuidString + "|"
            episodesByID[prefix + record.item.id, default: []].append(idx)
            if let seriesID = record.item.seriesID, !seriesID.isEmpty {
                episodesBySeriesID[prefix + seriesID, default: []].append(idx)
                if let season = record.item.parentIndexNumber, let number = record.item.indexNumber {
                    episodesByPlace[EpisodePlace(show: prefix + seriesID, season: season, number: number),
                                    default: []].append(idx)
                }
            }
            if let seriesName = record.item.seriesName.map({ titleNames.normalized($0) }), !seriesName.isEmpty {
                episodesBySeriesName[prefix + seriesName, default: []].append(idx)
            }
        }
        let rows = PlaybackRows(revision: playbackRowsRevision, connected: connected, usesMDB: usesMDB,
                                playing: active, records: records, positions: positions,
                                episodesBySeriesID: episodesBySeriesID,
                                episodesBySeriesName: episodesBySeriesName,
                                episodesByID: episodesByID, episodesByPlace: episodesByPlace)
        cachedPlaybackRows = rows
        return rows
    }

    /// A record saved before items carried their server gets it from the
    /// record, which has always said which server it belongs to.
    nonisolated private static func marked(_ record: LocalMediaPlayback) -> LocalMediaPlayback {
        guard record.item.serverID == nil else { return record }
        var marked = record
        marked.item = record.item.servedBy(record.profileID)
        return marked
    }

    nonisolated private static func marked(_ favorite: LocalMediaFavorite) -> LocalMediaFavorite {
        guard favorite.item.serverID == nil else { return favorite }
        var marked = favorite
        marked.item = favorite.item.servedBy(favorite.profileID)
        return marked
    }

    /// Watch history as it is written to the device. Every watched title is
    /// kept, and Apple TV allows an app only about 500 KB of settings, so each
    /// record holds only what resume, watched state and a card need, and a
    /// long history is packed (`PackedPreference`).
    nonisolated private static func encodedPlayback(_ records: [LocalMediaPlayback]) -> Data? {
        (try? JSONEncoder().encode(records.map(\.kept))).map { PackedPreference.pack($0) }
    }

    private func persistLocalPlayback() {
        if batchingPlaybackWrites {
            playbackWritePending = true
            return
        }
        guard let key = activeTrackingCacheKey else { return }
        playbackPersistGeneration &+= 1
        let generation = playbackPersistGeneration
        playbackPersistTask?.cancel()
        if localPlayback.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        // Keep test UserDefaults suites synchronous for deterministic tests;
        // offload production JSON encoding off the main thread to avoid scroll/tap hitches.
        if defaults !== UserDefaults.standard {
            if let data = Self.encodedPlayback(localPlayback) {
                defaults.set(data, forKey: key)
            }
            return
        }
        let snapshot = localPlayback
        playbackPersistTask = Task.detached(priority: .utility) { [weak self] in
            let data = Self.encodedPlayback(snapshot)
            await MainActor.run {
                guard let self, self.playbackPersistGeneration == generation, let data else { return }
                self.defaults.set(data, forKey: key)
            }
        }
    }

    private func persistLocalFavorites() {
        if localFavorites.isEmpty {
            defaults.removeObject(forKey: localFavoritesKey)
        } else if let data = try? JSONEncoder().encode(localFavorites.map { favorite in
            var kept = favorite
            kept.item = favorite.item.historyCopy
            return kept
        }) {
            defaults.set(data, forKey: localFavoritesKey)
        }
    }

    private func persistContinueWatchingDismissals() {
        if continueWatchingDismissals.isEmpty {
            defaults.removeObject(forKey: continueWatchingDismissalsKey)
        } else if let data = try? JSONEncoder().encode(continueWatchingDismissals) {
            defaults.set(data, forKey: continueWatchingDismissalsKey)
        }
    }

    /// The TV's own copies of servers the phone has too go by the phone's ids,
    /// from Set Up with iPhone. Where two copies held the same title, it
    /// shows once, at the further place of the two.
    func adoptProfileIDs(_ renamed: [String: String]) {
        guard !renamed.isEmpty else { return }
        flushLocalPlayback()
        playbackGeneration = UUID()
        func swapped<T: Codable>(_ value: T) -> T? {
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(T.self, from: DeviceSetup.replacingIDs(in: data, renamed))
        }
        let old = Set(renamed.keys.map { $0.uppercased() })
        let moving = localPlayback.filter { old.contains($0.profileID.uuidString) }
        if !moving.isEmpty, let moved = swapped(moving) {
            let staying = localPlayback.filter { !old.contains($0.profileID.uuidString) }
            localPlayback = Self.mergedHistory(staying, adding: moved)
            persistLocalPlayback()
        }
        if let favorites = swapped(localFavorites) {
            var seen: Set<String> = []
            localFavorites = favorites.filter { seen.insert($0.id).inserted }
            persistLocalFavorites()
        }
        if let dismissals = swapped(continueWatchingDismissals) {
            var seen: Set<String> = []
            continueWatchingDismissals = dismissals.filter {
                seen.insert("\($0.profileID)|\($0.itemID)|\($0.isShow)").inserted
            }
            persistContinueWatchingDismissals()
        }
        if let collections = swapped(personalCollections), collections != personalCollections {
            personalCollections = collections
        }
    }

    /// The titles taken out of Continue Watching here, for Set Up with iPhone.
    var hiddenFromContinueWatching: [LocalContinueWatchingDismissal] { continueWatchingDismissals }

    /// Another device's watch history, from Set Up with iPhone. Every title
    /// either device has played stays, and where both have the same one, the
    /// further place wins -- see `mergedHistory`. Its favorites and the titles
    /// it took out of Continue Watching join this device's.
    func adoptPlaybackHistory(_ records: [LocalMediaPlayback], favorites: [LocalMediaFavorite],
                              dismissals: [LocalContinueWatchingDismissal]) {
        if localTrackingEnabled, !records.isEmpty {
            flushLocalPlayback()
            playbackGeneration = UUID()
            localPlayback = Self.mergedHistory(localPlayback, adding: records.map { Self.marked($0) })
            persistLocalPlayback()
        }
        let favorited = Set(localFavorites.map(\.id))
        let newFavorites = favorites.filter { !favorited.contains($0.id) }.map { Self.marked($0) }
        if !newFavorites.isEmpty {
            localFavorites += newFavorites
            persistLocalFavorites()
        }
        let newDismissals = dismissals.filter { incoming in
            !continueWatchingDismissals.contains {
                $0.profileID == incoming.profileID && $0.itemID == incoming.itemID && $0.isShow == incoming.isShow
            }
        }
        if !newDismissals.isEmpty {
            continueWatchingDismissals += newDismissals
            persistContinueWatchingDismissals()
        }
    }

    /// Two devices' watch history as one. Where one device is further into a
    /// show, the show picks up where that device is: the other's unfinished
    /// episodes of it stay behind, and its finished ones come only to count
    /// as watched, dated no later than the leading device's own place. An
    /// earlier episode played more recently never takes the show back.
    /// A title both have keeps the further of its two records.
    nonisolated static func mergedHistory(_ mine: [LocalMediaPlayback],
                                          adding theirs: [LocalMediaPlayback]) -> [LocalMediaPlayback] {
        let mineShows = showProgress(in: mine), theirShows = showProgress(in: theirs)
        func carried(_ record: LocalMediaPlayback, own: [String: (place: Int, newest: Date)],
                     other: [String: (place: Int, newest: Date)]) -> LocalMediaPlayback? {
            guard let show = showKey(record), let lead = other[show],
                  own[show].map({ $0.place < lead.place }) ?? true else { return record }
            guard record.completed else { return nil }
            var finished = record
            finished.updatedAt = min(record.updatedAt, lead.newest.addingTimeInterval(-1))
            return finished
        }
        var merged = mine.compactMap { carried($0, own: mineShows, other: theirShows) }
        for record in theirs.compactMap({ carried($0, own: theirShows, other: mineShows) }) {
            if let index = merged.firstIndex(where: {
                $0.profileID == record.profileID && samePlaybackItem($0.item, record.item)
            }) {
                if further(record, than: merged[index]) { merged[index] = record }
            } else {
                merged.append(record)
            }
        }
        return merged
    }

    /// A show's episodes go together by server and show.
    nonisolated private static func showKey(_ record: LocalMediaPlayback) -> String? {
        guard record.item.type == "Episode" else { return nil }
        return record.profileID.uuidString + "|" + seriesKey(for: record.item)
    }

    /// How far each show has got -- its latest episode finished or under
    /// way, by season and number -- and when it was last played. Specials and
    /// a queued Up Next don't move a show along.
    nonisolated private static func showProgress(
        in records: [LocalMediaPlayback]) -> [String: (place: Int, newest: Date)] {
        var shows: [String: (place: Int, newest: Date)] = [:]
        for record in records where record.isUpNext != true && record.explicitlyUnwatched != true
            && (record.completed || record.position >= 5) {
            guard let show = showKey(record), let season = record.item.parentIndexNumber, season > 0,
                  let number = record.item.indexNumber, number > 0 else { continue }
            let place = season * 100_000 + number
            let known = shows[show]
            shows[show] = (max(known?.place ?? 0, place), max(known?.newest ?? .distantPast, record.updatedAt))
        }
        return shows
    }

    /// Whether one record of a title is further along than another. A title
    /// marked unwatched against one finished goes by which came later.
    /// Otherwise finished beats under way, which beats a queued Up Next, and
    /// of two under way the further position wins.
    nonisolated private static func further(_ candidate: LocalMediaPlayback,
                                            than existing: LocalMediaPlayback) -> Bool {
        if candidate.explicitlyUnwatched == true || existing.explicitlyUnwatched == true {
            return candidate.updatedAt > existing.updatedAt
        }
        if candidate.completed != existing.completed { return candidate.completed }
        if candidate.completed { return candidate.updatedAt > existing.updatedAt }
        let candidateQueued = candidate.isUpNext == true, existingQueued = existing.isUpNext == true
        if candidateQueued != existingQueued { return existingQueued }
        if candidate.position != existing.position { return candidate.position > existing.position }
        return candidate.updatedAt > existing.updatedAt
    }

    // MARK: - Snapshots

    /// Save only the last complete answer. A half-loaded refresh never
    /// replaces the screen that is known to work.
    private func persistLibrarySnapshot(for profile: MediaServerProfile) {
        guard contains(profile), let state = servers[profile.id] else { return }
        let snapshot = LibrarySnapshot(roots: state.roots, collections: state.collections,
            importedCatalogs: state.importedCatalogs, catalogs: state.catalogs,
            counts: state.counts, refreshedAt: state.refreshedAt ?? Date(),
            siloPlayback: nativeSiloRecords[profile.id], siloFavorites: nativeSiloFavorites[profile.id],
            siloWatchlist: nativeSiloWatchlist[profile.id])
        let url = Self.snapshotURL(profileID: profile.id)
        _ = snapshotWrites.submit(key: profile.id, value: LibraryWrite(snapshot: snapshot, url: url)) { request in
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(request.snapshot) else { return }
                try? data.write(to: request.url, options: .atomic)
            }.value
        }
    }

    /// Disk decoding is dramatically cheaper than repeating several server
    /// requests, and it happens once per server at launch.
    private func installLibrarySnapshot(_ snapshot: LibrarySnapshot, for profile: MediaServerProfile, adoptingLists: Bool) {
        guard contains(profile), state(of: profile).refreshedAt == nil,
              !state(of: profile).isLoaded else { return }
        var state = servers[profile.id] ?? MediaServerState()
        defer { servers[profile.id] = state }
        // Item scoping/migration was already done with decoding off the UI
        // actor. Only the small shelf-root list needs its legacy IDs here.
        state.roots = snapshot.roots
        state.collections = snapshot.collections
        state.importedCatalogs = snapshot.importedCatalogs
        state.catalogs = snapshot.catalogs.filter { !Self.isMDBListShelfID($0.root.id) }.map { shelf in
            MediaCatalog(root: shelf.root.serverID == nil ? shelf.root.servedBy(profile.id) : shelf.root,
                         items: shelf.items)
        }
        state.counts = snapshot.counts
        state.refreshedAt = snapshot.refreshedAt
        if profile.brand == .silo {
            nativeSiloRecords[profile.id] = snapshot.siloPlayback
            nativeSiloFavorites[profile.id] = snapshot.siloFavorites
            nativeSiloWatchlist[profile.id] = snapshot.siloWatchlist
        }
        state.loadFailed = false
        // MDBList shelves used to be saved with the server that was active,
        // when a list was matched against one server's titles. They are the
        // Library's own now and kept apart, in their own snapshot.
        if adoptingLists {
            let lists = snapshot.catalogs.filter { Self.isMDBListShelfID($0.root.id) }
            if !lists.isEmpty {
                mdbListShelves = lists
                persistMDBListSnapshot()
            }
        }
    }

    nonisolated private static func snapshotURL(profileID: UUID) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-media-library-\(profileID.uuidString).json")
    }

    nonisolated private static var mdbListSnapshotURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-media-library-mdblist.json")
    }

    private func persistMDBListSnapshot() {
        let shelves = mdbListShelves
        let url = Self.mdbListSnapshotURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(shelves) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Restore the large disk snapshots without holding up the app's root
    /// initializer. Network reloads join this task before publishing fresh data.
    private func startRestoringCaches() {
        let savedProfiles = profiles, formerActive = formerActiveServer()
        isRestoringCache = !savedProfiles.isEmpty
        let savedLists = savedMDBListShelves(), savedHeroSource = defaults.data(forKey: heroSourceKey)
        let hasHero = defaults.object(forKey: heroSourceKey) != nil
        let worker = Task.detached(priority: .userInitiated) {
            let decoder = JSONDecoder()
            let lists = (try? Data(contentsOf: Self.mdbListSnapshotURL))
                .flatMap { try? decoder.decode([MediaCatalog].self, from: $0) }
            let servers = savedProfiles.compactMap { profile -> (MediaServerProfile, LibrarySnapshot)? in
                guard let data = try? Data(contentsOf: Self.snapshotURL(profileID: profile.id)),
                      let snapshot = try? decoder.decode(LibrarySnapshot.self, from: data) else { return nil }
                return (profile, snapshot.scoped(to: profile))
            }
            let hero = hasHero ? (try? Data(contentsOf: Self.heroListURL))
                .flatMap { try? decoder.decode(MediaCatalog.self, from: $0) } : nil
            return (lists, servers, hero)
        }
        cacheRestoreTask = Task { [weak self] in
            let (lists, servers, hero) = await worker.value
            guard let self else { return }
            let canRestoreLists = self.savedMDBListShelves() == savedLists && self.mdbListShelves.isEmpty
            if canRestoreLists, let lists {
                let available = Set(self.profiles.map(\.id))
                self.mdbListShelves = lists.map { shelf in
                    MediaCatalog(root: shelf.root, items: shelf.items.filter {
                        $0.serverID == nil || available.contains($0.serverID!)
                    })
                }
            }
            for (profile, snapshot) in servers {
                self.installLibrarySnapshot(snapshot, for: profile,
                    adoptingLists: canRestoreLists && lists == nil && profile.id == formerActive)
            }
            if self.defaults.data(forKey: self.heroSourceKey) == savedHeroSource, self.heroListCatalog == nil {
                self.heroListCatalog = hero
            }
            self.cacheRestoreTask = nil
            self.isRestoringCache = false
        }
    }

    func restoreCachedLibrary() async {
        await cacheRestoreTask?.value
    }

    // MARK: - Search

    /// What one server found for a search.
    struct SearchGroup: Identifiable {
        let serverID: UUID
        let serverName: String
        let items: [MediaItem]
        var id: UUID { serverID }
    }

    /// Search every connected server at once, each server's results kept
    /// together, servers in the order they were added.
    ///
    /// Kept apart rather than merged into one list: merged, a title both
    /// servers hold showed only the first server's copy, and the second
    /// server's results queued behind every one of the first's, which read as
    /// the second server not being searched at all. A loaded shelf stays
    /// searchable too, so a server that fails still answers from what is on
    /// screen. Only an empty result raises the error.
    func search(_ query: String) async throws -> [SearchGroup] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let servers = await searchServers(term)
        var groups = servers.groups
        // The IPTV provider's films and shows, after every server's.
        groups += await providerSearchGroups(term)
        if groups.isEmpty, let error = servers.error { throw error }
        return groups
    }

    /// The media servers' answers alone, each server's kept together, with
    /// the first error a server gave -- which matters only when none of them
    /// found anything.
    func searchServers(_ query: String) async -> (groups: [SearchGroup], error: Error?) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return ([], nil) }
        let shelved = shelves.flatMap(\.items).filter {
            $0.hasDetailPage && $0.name.localizedStandardContains(term)
        }
        let targets = profiles.map { ($0, try? client(for: $0)) }
        let answers = await withTaskGroup(of: (Int, Result<[MediaItem], Error>).self) { group in
            for (index, (profile, source)) in targets.enumerated() {
                group.addTask {
                    guard let source else { return (index, .failure(JellyfinError.authenticationFailed)) }
                    do {
                        let found = try await source.search(userID: profile.userID, query: term,
                                                            types: MediaServerQuery.searchTypes)
                        return (index, .success(found.map { $0.servedBy(profile.id) }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var answers: [Int: Result<[MediaItem], Error>] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
        var groups: [SearchGroup] = []
        var serverError: Error?
        for (index, (profile, _)) in targets.enumerated() {
            var found: [MediaItem] = []
            switch answers[index] {
            case .success(let items)?: found = items
            case .failure(let error)?: if serverError == nil { serverError = error }
            case nil: break
            }
            // Within a server a title is listed once, whichever of its search
            // and its shelves found it.
            var seen: Set<String> = []
            let items = (found + shelved.filter { $0.serverID == profile.id }).filter { item in
                let keys = [item.libraryKey] + MediaTitleMatch.keys(of: item)
                guard !keys.contains(where: seen.contains) else { return false }
                seen.formUnion(keys)
                return true
            }
            if !items.isEmpty {
                groups.append(SearchGroup(serverID: profile.id, serverName: profile.name, items: items))
            }
        }
        return (groups, serverError)
    }

    /// Searches connected Silo servers for audiobooks matching `query`.
    func searchSiloAudiobooks(_ query: String) async -> [SearchGroup] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let targets = profiles.compactMap { profile -> (MediaServerProfile, SiloClient)? in
            guard profile.brand == .silo, let silo = siloClient(for: profile) else { return nil }
            return (profile, silo)
        }
        guard !targets.isEmpty else { return [] }
        let answers = await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (index, (profile, silo)) in targets.enumerated() {
                group.addTask {
                    let found = (try? await silo.search(userID: profile.userID, query: term, types: ["Audiobook"])) ?? []
                    return (index, found.map { $0.servedBy(profile.id) })
                }
            }
            var map: [Int: [MediaItem]] = [:]
            for await (index, items) in group { map[index] = items }
            return map
        }
        return targets.enumerated().compactMap { index, entry in
            guard let items = answers[index], !items.isEmpty else { return nil }
            return SearchGroup(serverID: entry.0.id, serverName: entry.0.name, items: items)
        }
    }

    // MARK: - Shelves

    /// Add a shelf for a library or collection, on the server it belongs to.
    ///
    /// A shelf whose contents will not load is still added, empty. It was
    /// asked for by name, and a row with a title and nothing under it can be
    /// seen, understood and removed; a choice that quietly does nothing cannot.
    func addShelf(_ root: MediaItem) async {
        if ProviderItem(id: root.id) != nil { await addProviderShelf(root); return }
        guard let profile = profile(for: root) else { return }
        let shelfRoot = root.servedBy(profile.id)
        let shelfID = MediaCatalog.id(for: shelfRoot)
        guard !sourceCatalogs.contains(where: { $0.id == shelfID }) else { return }
        var loaded: [MediaItem] = []
        do {
            loaded = try await client(for: profile).items(userID: profile.userID, parent: root,
                                                          sortBy: MediaServerQuery.shelfSort,
                                                          limit: MediaServerQuery.shelfLimit)
                .map { $0.servedBy(profile.id) }
        } catch {
            if !Self.isCancellation(error) { report(error, from: profile) }
        }
        guard !sourceCatalogs.contains(where: { $0.id == shelfID }) else { return }
        update(profile) { $0.catalogs.append(MediaCatalog(root: shelfRoot, items: loaded)) }
        saveShelfIDs(for: profile)
        persistLibrarySnapshot(for: profile)
    }

    func removeShelf(_ catalog: MediaCatalog) {
        if catalog.id == StreamingService.rowID {
            setShowsStreamingServices(false)
        } else if LibraryTrendingRow.row(id: catalog.id) != nil {
            setShowsTrendingRow(catalog.id, false)
        } else if ProviderItem(id: catalog.root.id) != nil, let provider = catalog.root.serverID {
            providerShelves.removeAll { $0.id == catalog.id }
            saveProviderShelfIDs(savedProviderShelfIDs(for: provider).filter { $0 != catalog.root.id },
                                 for: provider)
        } else if Self.isMDBListShelfID(catalog.id) {
            mdbListShelves.removeAll { $0.id == catalog.id }
            saveMDBListShelfIDs(savedMDBListShelfIDs().filter { "mdblist:\($0)" != catalog.id })
            persistMDBListSnapshot()
        } else if let profile = profile(for: catalog.root) {
            update(profile) { state in state.catalogs.removeAll { $0.id == catalog.id } }
            saveShelfIDs(for: profile)
            persistLibrarySnapshot(for: profile)
        }
        if selectedHeroCatalogID == catalog.id {
            selectedHeroCatalogID = nil
            saveHeroCatalogID(nil)
        }
    }

    /// The servers' own libraries that are not already a shelf.
    var availableLibraries: [MediaItem] { profiles.flatMap { availableLibraries(on: $0) } }

    /// The imported catalogs, and any hand-made collection, that are not
    /// already a shelf. On a Nullfin server this is the list the viewer came for.
    var availableCatalogs: [MediaItem] { profiles.flatMap { availableCatalogs(on: $0) } }

    func availableLibraries(on profile: MediaServerProfile) -> [MediaItem] {
        unshelved(state(of: profile).roots)
    }

    func availableCatalogs(on profile: MediaServerProfile) -> [MediaItem] {
        let held = state(of: profile)
        var seen: Set<String> = []
        return unshelved(held.importedCatalogs + held.collections)
            .filter { seen.insert($0.libraryKey).inserted }
    }

    private func unshelved(_ items: [MediaItem]) -> [MediaItem] {
        let shelved = Set(sourceCatalogs.map(\.id))
        return items.filter { !shelved.contains(MediaCatalog.id(for: $0)) }
    }

    // MARK: - Addon catalogs

    /// What each addon offers that its server is not importing yet, on every
    /// server.
    ///
    /// A catalog arrives switched off, and the server only imports the ones
    /// switched on -- so adding an addon puts nothing in the library by
    /// itself, which is why a newly added addon appeared to do nothing here.
    /// Already-enabled catalogs are left out: those are collections, and the
    /// shelf list above already offers them.
    func loadAddonCatalogs() async {
        await loadAddonCatalogs(on: profiles)
    }

    private func loadAddonCatalogs(on targets: [MediaServerProfile]) async {
        await withTaskGroup(of: Void.self) { group in
            for profile in targets {
                group.addTask { await self.loadAddonCatalogs(of: profile) }
            }
        }
    }

    private func loadAddonCatalogs(of profile: MediaServerProfile) async {
        guard let source = try? client(for: profile) else { return }
        do {
            let addons = try await source.addons().filter(\.enabled)
            var groups: [AddonCatalogGroup] = []
            var imported: [MediaItem] = []
            for addon in addons {
                let offered = (try? await source.addonCatalogs(addonID: addon.id)) ?? []
                let available = offered.filter { !$0.enabled }
                if !available.isEmpty {
                    groups.append(AddonCatalogGroup(serverID: profile.id, addonID: addon.id,
                                                    name: addon.name, catalogs: available))
                }
                // A catalog already switched on has a collection waiting, and
                // the addon has just named it. Ask for that one item rather
                // than hoping it turns up in a list of everything.
                for enabled in offered where enabled.enabled {
                    guard let id = enabled.collectionId else { continue }
                    guard let item = try? await source.item(userID: profile.userID, itemID: id) else { continue }
                    imported.append(item.servedBy(profile.id))
                }
            }
            update(profile) { state in
                state.addonGroups = groups
                state.importedCatalogs = imported
                state.addonsUnavailable = false
            }
        } catch {
            // Anything but a refusal is worth reporting; a refusal is the
            // ordinary answer from a plain Jellyfin server or a member account.
            let refused = isRefusal(error)
            update(profile) { state in
                state.addonGroups = []
                state.importedCatalogs = []
                state.addonsUnavailable = refused
            }
            if !refused, !Self.isCancellation(error) { report(error, from: profile) }
        }
    }

    /// Which catalog, on which server, an import is for.
    private func importKey(_ catalog: NullfinCatalog, in group: AddonCatalogGroup) -> String {
        group.serverID.uuidString + "|" + catalog.catalogId
    }

    func isImporting(_ catalog: NullfinCatalog, in group: AddonCatalogGroup) -> Bool {
        importing.contains(importKey(catalog, in: group))
    }

    /// Switch a catalog on and put it on screen as a shelf.
    ///
    /// Three steps, because the server needs all three: record the choice, ask
    /// it to import, then wait for the collection to exist. Nothing is
    /// browsable in between, and the import is the server walking a catalog,
    /// so this is minutes rather than seconds.
    ///
    /// The catalog stays in the list it was chosen from for as long as this
    /// runs. It used to be taken out the moment the server accepted the
    /// switch, on the reasoning that it was enabled now whatever happened
    /// next -- but what happened next could be a wait nobody sat through, and
    /// then the catalog was gone from the list without ever becoming a shelf.
    /// Vanishing is the worst of the answers. It leaves when it becomes a
    /// shelf, and not before.
    ///
    /// The waiting is owned here rather than by the screen that started it, so
    /// it survives the screen closing -- and so a second press can call it off.
    func enableCatalog(_ catalog: NullfinCatalog, in group: AddonCatalogGroup) {
        let key = importKey(catalog, in: group)
        guard let profile = profiles.first(where: { $0.id == group.serverID }),
              importTasks[key] == nil else { return }
        importing.insert(key)
        importTasks[key] = Task { @MainActor [weak self] in
            await self?.runImport(of: catalog, addonID: group.addonID, on: profile)
            self?.importTasks[key] = nil
            self?.importing.remove(key)
        }
    }

    /// Stop waiting on an import. The server keeps going: this only gives up
    /// watching for it, which is the difference between a screen that can be
    /// left and one that holds someone there.
    func stopWaiting(for catalog: NullfinCatalog, in group: AddonCatalogGroup) {
        importTasks[importKey(catalog, in: group)]?.cancel()
    }

    private func runImport(of catalog: NullfinCatalog, addonID: String,
                           on profile: MediaServerProfile) async {
        guard let source = try? client(for: profile) else { return }
        do {
            try await source.setCatalog(addonID: addonID, catalogID: catalog.catalogId, enabled: true)
        } catch {
            report(error, from: profile)
            return
        }
        // Read the switch back before waiting ten minutes on it. A server that
        // accepted the request but did not record the choice is a different
        // problem from a slow import, and it is worth a second to tell them
        // apart rather than showing the same spinner for both.
        let confirmed = (try? await source.addonCatalogs(addonID: addonID))?
            .first { $0.catalogId == catalog.catalogId }
        if let confirmed, !confirmed.enabled {
            errorMessage = catalog.name + " could not be switched on: the server accepted the request but still reports the catalog as off. Check that this account is allowed to change catalogs on the server."
            return
        }
        do { try await source.refreshLibrary() } catch {
            report(error, from: profile)
            return
        }
        await waitForImport(of: catalog, addonID: addonID, on: profile)
    }

    private func drop(_ catalog: NullfinCatalog, from profile: MediaServerProfile) {
        update(profile) { state in
            state.addonGroups = state.addonGroups.compactMap { group in
                let rest = group.catalogs.filter { $0.catalogId != catalog.catalogId }
                return rest.isEmpty ? nil : AddonCatalogGroup(serverID: group.serverID,
                    addonID: group.addonID, name: group.name, catalogs: rest)
            }
        }
    }

    /// Poll until the catalog's collection turns up, then shelve it.
    ///
    /// The server gives no signal when one catalog is done, so the collection
    /// appearing is the signal. It gives up after a few minutes rather than
    /// waiting forever; the shelf can still be added by hand once the import
    /// finishes.
    private func waitForImport(of catalog: NullfinCatalog, addonID: String,
                               on profile: MediaServerProfile) async {
        guard let source = try? client(for: profile) else { return }
        // A full library refresh re-imports every enabled catalog, not just
        // this one, so on a server with several addons it is minutes of work.
        // Ten of them. The first look happens before any waiting, because a
        // catalog the server already holds should not cost ten seconds.
        for attempt in 0..<61 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
            guard contains(profile) else { return }
            guard let found = await importedCollection(for: catalog, addonID: addonID,
                                                       source: source, profile: profile)
            else { continue }
            await addShelf(found)
            drop(catalog, from: profile)
            await reload(servers: [profile])
            return
        }
        guard !Task.isCancelled else { return }
        // Say what was actually observed. "Still importing" read the same
        // whether the server was working on it or had never started, and those
        // want different things done about them.
        let latest = (try? await source.addonCatalogs(addonID: addonID))?
            .first { $0.catalogId == catalog.catalogId }
        let collectionCount = ((try? await source.allCollections(
            userID: profile.userID, pageSize: MediaServerQuery.collectionPage,
            maxPages: MediaServerQuery.collectionPages)) ?? []).count
        let state = latest?.enabled == true ? "switched on" : "switched off"
        let named = latest?.collectionId.map { "names collection " + $0 + " for it" }
            ?? "has not named a collection for it"
        errorMessage = catalog.name + " did not finish importing in ten minutes. The server reports it as "
            + state + " and " + named + ", with " + String(collectionCount)
            + " collections visible to this account. If it is not in the server's own library either, the server has not imported it and nothing here can add it yet."
        await reload(servers: [profile])
    }

    /// The collection a catalog became, asked for three ways.
    ///
    /// The id the catalog carried when it was chosen is the obvious one and
    /// the one this used to rely on alone -- but a catalog the server has
    /// never imported carries no id at all until the server resolves one, and
    /// it only resolves one once the import has run. So for exactly the case
    /// that matters, a freshly switched-on catalog, that id is nil or stale,
    /// and watching it alone is watching for something that will never arrive.
    /// Hence asking the server what the id is *now*, on every pass, and
    /// falling back to the collection that carries the catalog's name for a
    /// server that imports it without ever naming it back.
    private func importedCollection(for catalog: NullfinCatalog, addonID: String,
                                    source: any MediaServerClient,
                                    profile: MediaServerProfile) async -> MediaItem? {
        if let id = catalog.collectionId,
           let item = try? await source.item(userID: profile.userID, itemID: id) {
            return item.servedBy(profile.id)
        }
        let current = (try? await source.addonCatalogs(addonID: addonID))?
            .first { $0.catalogId == catalog.catalogId }
        if let id = current?.collectionId, id != catalog.collectionId,
           let item = try? await source.item(userID: profile.userID, itemID: id) {
            return item.servedBy(profile.id)
        }
        return (try? await source.allCollections(userID: profile.userID,
                                                 pageSize: MediaServerQuery.collectionPage,
                                                 maxPages: MediaServerQuery.collectionPages))?
            .first { $0.name.caseInsensitiveCompare(catalog.name) == .orderedSame }?
            .servedBy(profile.id)
    }

    /// Whether a request was called off rather than refused. URLSession reports
    /// this as an error whose whole description is "cancelled", which is exactly
    /// what a viewer should never be shown.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError { return url.code == .cancelled }
        return (error as NSError).code == NSURLErrorCancelled
    }

    /// A server that will not answer, as opposed to one that answered badly.
    /// A plain Jellyfin server does not have these routes and a member account
    /// is not allowed them; neither is worth putting in front of the viewer as
    /// an error.
    private func isRefusal(_ error: Error) -> Bool {
        guard let error = error as? JellyfinError else { return false }
        switch error {
        case .authenticationFailed: return true
        case .server(let status): return status == 403 || status == 404
        default: return false
        }
    }

    /// A failure, named for its server when there is more than one it could
    /// have come from.
    private func report(_ error: Error, from profile: MediaServerProfile) {
        errorMessage = profiles.count > 1
            ? profile.name + ": " + error.localizedDescription
            : error.localizedDescription
    }

    // MARK: - Artwork

    func imageURL(for item: MediaItem, width: Int = 600) -> URL? {
        let item = displayItem(item)
        // The server's own poster, when it has one, before the metadata
        // source's.
        if serverPostersEnabled, item.metadata?.poster != nil, item.imageTags?["Primary"] != nil,
           let profile = profile(for: item),
           let own = try? client(for: profile).artworkURL(for: item, type: "primary", maxWidth: width) {
            return own
        }
        // A source that names its artwork outright is asked for that address
        // directly, and the server is never reached at all.
        if let poster = item.posterURL { return LineupArt.resolvedURL(poster) }
        guard let profile = profile(for: item) else { return nil }
        return try? client(for: profile).artworkURL(for: item, type: "primary", maxWidth: width)
    }

    /// Secondary poster URL used when a server's own `/Images/Primary` endpoint
    /// 404s or fails while a TMDB/metadata poster is already known for the item.
    func fallbackPosterURL(for item: MediaItem) -> URL? {
        let item = displayItem(item)
        if let poster = LineupArt.resolvedURL(item.posterURL) { return poster }
        if item.type == "Episode", let series = series(of: item),
           let seriesPoster = LineupArt.resolvedURL(displayItem(series).posterURL) {
            return seriesPoster
        }
        return nil
    }

    /// Episode primary art is normally a 16:9 still. A mixed Continue Watching
    /// row uses portrait cards to stay aligned with movies, so use the parent
    /// show's poster there instead of stretching and cropping the still.
    func seriesPosterURL(for episode: MediaItem, width: Int = 600) -> URL? {
        // A provider's episode gets its show's cover, from the list in hand.
        if case .episode(let seriesID, _)? = ProviderItem(id: episode.id) {
            _ = providerCatalogRevision
            guard let ready = providerVOD.ready(episode.serverID),
                  let cover = ready.index.show(seriesID: seriesID, in: ready.catalog)?.cover else { return nil }
            return LineupArt.resolvedURL(cover)
        }
        guard episode.type == "Episode", episode.seriesID != nil,
              let profile = profile(for: episode) else { return nil }
        return try? client(for: profile).seriesPosterURL(for: episode, maxWidth: width)
    }

    // Asking for art the server did not report leaves a request to 404 behind
    // every hero, so each of these answers nil unless the item claims one.
    func backdropURL(for item: MediaItem, width: Int = 1280) -> URL? {
        let item = displayItem(item)
        if let backdrop = item.backdropURL { return LineupArt.resolvedURL(backdrop) }
        guard item.hasBackdrop, let profile = profile(for: item) else { return nil }
        return try? client(for: profile).artworkURL(for: item, type: "backdrop", maxWidth: width)
    }

    /// A title's landscape art: the server's Thumb image, custom key art that
    /// usually carries the title on it -- for an episode, its show's. Nil when
    /// the server has none, and the backdrop serves instead.
    func landscapeURL(for item: MediaItem, width: Int = 1280) -> URL? {
        let item = displayItem(item)
        guard let profile = profile(for: item), Self.hasLandscapeArt(profile) else { return nil }
        if item.type == "Episode" {
            guard let series = series(of: item) else { return nil }
            guard item.seriesThumbImageTag != nil
                || series.imageTags?["Thumb"] != nil
                || seriesLandscapes[series.libraryKey] == true else { return nil }
            return try? client(for: profile).artworkURL(for: series, type: "thumb", maxWidth: width)
        }
        guard item.imageTags?["Thumb"] != nil else { return nil }
        return try? client(for: profile).artworkURL(for: item, type: "thumb", maxWidth: width)
    }

    /// Whether an episode's show has landscape art, asked of the server once
    /// for an episode that didn't say -- an Up Next entry saved before Lineup
    /// read landscape art, which a resume list's fresh entry always says.
    /// Absent until known.
    private static let seriesLandscapesKey = "Lineup.library.seriesLandscapes.v1"
    private(set) var seriesLandscapes: [String: Bool] = [:]
    @ObservationIgnored private var seriesLandscapeLookups: Set<String> = []
    /// Shows whose landscape art couldn't be found out this session; their
    /// cards stop waiting and use the backdrop.
    private(set) var seriesLandscapesGivenUp: Set<String> = []
    @ObservationIgnored private var warmedContinueWatchingKeys: [String] = []
    @ObservationIgnored private var continueWatchingWarmTask: Task<Void, Never>?

    private func persistSeriesLandscapes() {
        let trimmed: [String: Bool] = seriesLandscapes.count > 400
            ? Dictionary(uniqueKeysWithValues: Array(seriesLandscapes.prefix(400)))
            : seriesLandscapes
        if let data = try? JSONEncoder().encode(trimmed) {
            defaults.set(data, forKey: Self.seriesLandscapesKey)
        }
    }

    /// Pre-resolves landscape metadata and decodes Continue Watching & Up Next
    /// artwork at high priority on both iOS and tvOS so cards appear instantly
    /// on Frame 1 with zero pop-in.
    func warmContinueWatchingArtwork(force: Bool = false) {
        let items = Array(continueWatching.prefix(16).map(\.item))
        let keys = items.map(\.libraryKey)
        guard !items.isEmpty else { return }
        if !force && keys == warmedContinueWatchingKeys { return }
        warmedContinueWatchingKeys = keys

        let cardWidth = ContinueWatchingCard.shelfWidth
        let cardPixels = LineupArt.pixels(for: cardWidth)
        let logoPixels = LineupArt.pixels(for: cardWidth * 0.56)

        continueWatchingWarmTask?.cancel()
        continueWatchingWarmTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for item in items {
                guard !Task.isCancelled else { return }
                let shown = self.displayItem(item)
                if !self.knowsLandscape(for: shown) {
                    await self.resolveLandscape(for: shown)
                }
                let picture = ContinueWatchingCard.picture(for: item, width: cardWidth, in: self)
                if let url = picture.url {
                    LineupArt.prefetchPriority(url, pixels: cardPixels)
                }
                if !picture.landscape {
                    let subject = shown.type == "Episode" ? (self.series(of: shown) ?? shown) : shown
                    if let logo = self.logoURL(for: subject) {
                        LineupArt.prefetchPriority(logo, pixels: logoPixels)
                    }
                }
            }
        }
    }

    /// Thumb art is Jellyfin's and Emby's. Silo has none, so its cards never
    /// wait on a lookup that can only say no -- one that failed left the card
    /// blank for the rest of the session.
    private static func hasLandscapeArt(_ profile: MediaServerProfile) -> Bool {
        profile.brand != .silo
    }

    /// Nil while it isn't known yet whether the episode's show has landscape
    /// art, so a card can wait rather than show one picture and then another.
    func knowsLandscape(for episode: MediaItem) -> Bool {
        let episode = displayItem(episode)
        guard episode.type == "Episode", episode.seriesThumbImageTag == nil,
              let profile = profile(for: episode), Self.hasLandscapeArt(profile),
              let series = series(of: episode) else { return true }
        if series.imageTags?["Thumb"] != nil { return true }
        return seriesLandscapes[series.libraryKey] != nil || seriesLandscapesGivenUp.contains(series.libraryKey)
    }

    func resolveLandscape(for episode: MediaItem) async {
        let episode = displayItem(episode)
        guard episode.type == "Episode", episode.seriesThumbImageTag == nil,
              let profile = profile(for: episode), Self.hasLandscapeArt(profile),
              let series = series(of: episode) else { return }
        if series.imageTags?["Thumb"] != nil {
            seriesLandscapes[series.libraryKey] = true
            persistSeriesLandscapes()
            return
        }
        let key = series.libraryKey
        guard seriesLandscapes[key] == nil, !seriesLandscapesGivenUp.contains(key),
              seriesLandscapeLookups.insert(key).inserted else { return }
        // A card waits a few seconds at most: a server slow to answer, or
        // one that fails, leaves it drawing the show's backdrop instead of
        // nothing. The answer, if it comes, is still kept for next time.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.seriesLandscapes[key] == nil else { return }
            self.seriesLandscapesGivenUp.insert(key)
        }
        // Run detached from SwiftUI's view `.task` lifecycle so scrolling away
        // from a Continue Watching / Up Next card on tvOS never cancels the
        // lookup mid-flight and leaves the card blank.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.seriesLandscapeLookups.remove(key) }
            // Only record a result when the server actually answers; never
            // poison the cache with `false` on a transient network error.
            guard let whole = try? await self.details(of: series) else {
                self.seriesLandscapesGivenUp.insert(key)
                return
            }
            self.seriesLandscapes[key] = whole.imageTags?["Thumb"] != nil
            self.persistSeriesLandscapes()
        }
        await task.value
    }

    func logoURL(for item: MediaItem, width: Int = 800) -> URL? {
        if let logo = item.logoArtworkURL { return URL(string: logo) }
        guard item.hasLogo, let profile = profile(for: item) else { return nil }
        return try? client(for: profile).artworkURL(for: item, type: "logo", maxWidth: width)
    }

    // MARK: - Playback

    func prepareSiloPlayback(for item: MediaItem, source: MediaPlaybackSource, startsOver: Bool) async throws -> SiloPlaybackSession {
        guard let file = source.siloFileID, let id = source.serverID,
              let profile = profiles.first(where: { $0.id == id && $0.brand == .silo }),
              let client = try client(for: profile) as? SiloClient else { throw MediaIntegrationError.disconnected }
        let session = SiloPlaybackSession()
        session.sourceProfileID = profile.id
        do {
            _ = try await session.open(client: client, fileID: file, position: startsOver ? 0 : resumePosition(for: item) ?? 0)
            guard contains(profile), !Task.isCancelled else { await session.stop(); throw CancellationError() }
            return session
        } catch { await session.stop(); throw error }
    }

    func playbackURL(for item: MediaItem) -> URL? {
        guard let profile = profile(for: item) else { return nil }
        return try? client(for: profile).playbackURL(itemID: item.id, mediaSourceID: nil)
    }

    /// The servers to ask for a title's streams: its own first, then every
    /// other connected server, each about its own copy of the title.
    ///
    /// Only a film or an episode goes looking elsewhere. Those are what another
    /// server can be asked about by name; anything else is its own server's.
    /// Whether two servers find their streams the same way -- two
    /// AIOStreams, say -- so that the same release from both is one stream.
    /// Unknown counts as different: a stream is never hidden on a guess.
    func sameStreamBackend(_ first: UUID?, _ second: UUID?) -> Bool {
        guard let first, let second, let a = serverKinds[first], let b = serverKinds[second] else { return false }
        return a == b
    }

    func streamServers(for item: MediaItem) -> [MediaServerProfile] {
        // A provider's title has no server of its own; each is asked about its
        // own copy, the way it is for another server's title.
        if ProviderItem(id: item.id) != nil {
            return item.type == "Movie" || item.type == "Episode" ? profiles : []
        }
        guard let home = profile(for: item) else { return [] }
        guard item.type == "Movie" || item.type == "Episode" else { return [home] }
        return [home] + profiles.filter { $0.id != home.id }
    }

    /// Why another server added nothing to a title's streams.
    enum StreamLookupError: LocalizedError {
        /// It holds no copy of the title. Carries how the copy was looked
        /// for, so the line that says so can say what was tried.
        case notOnServer(tried: String)

        var errorDescription: String? { "Doesn't have this title" }

        var tried: String {
            switch self {
            case .notOnServer(let tried): tried
            }
        }
    }

    /// One server's streams for a title, each marked with the server and the
    /// item it plays from. The title's own server is asked about the item
    /// itself; another server about its own copy, and it throws
    /// `StreamLookupError.notOnServer` when it holds none.
    func playbackSources(for item: MediaItem, on profile: MediaServerProfile, refresh: Bool = false) async throws -> [MediaPlaybackSource] {
        let target: MediaItem
        if serverID(of: item) == profile.id {
            target = item
        } else {
            var lookup = CounterpartLookup()
            guard let copy = try await counterpart(of: item, on: profile, lookup: &lookup) else {
                throw StreamLookupError.notOnServer(tried: lookup.summary)
            }
            target = copy
        }
        // The list asked for when the title's page opened, if it is recent:
        // waited on if it is still coming, and asked again if it failed.
        if !refresh, let warm = warmedStreams[Self.warmKey(target.id, on: profile)],
           Date().timeIntervalSince(warm.started) < Self.warmStreamsWindow,
           let sources = try? await warm.task.value {
            return sources
        }
        return try await fetchPlaybackSources(of: target, on: profile, refresh: refresh)
    }

    /// Asks an AIOStreams server for a film's or an episode's streams as its
    /// page opens, the way a Jellyfin app's item page does, so the addons
    /// have answered -- or are well on the way -- by the time Play is
    /// pressed. Only a title's own server, and only AIOStreams: elsewhere
    /// streams are already to hand, or asking costs more than it saves.
    func warmStreams(for item: MediaItem) {
        guard ["Movie", "Episode"].contains(item.type), !item.isProviderTitle,
              let profile = profile(for: item), serverKinds[profile.id] == .aiostreams else { return }
        let now = Date()
        warmedStreams = warmedStreams.filter { now.timeIntervalSince($0.value.started) < Self.warmStreamsWindow }
        let key = Self.warmKey(item.id, on: profile)
        guard warmedStreams[key] == nil else { return }
        let task = Task { [weak self] () throws -> [MediaPlaybackSource] in
            guard let self else { throw CancellationError() }
            return try await self.fetchPlaybackSources(of: item, on: profile, refresh: false)
        }
        warmedStreams[key] = (now, task)
    }

    /// Shorter than the three minutes AIOStreams keeps a list by default, so
    /// a list taken from here is never one the server has already let go.
    static let warmStreamsWindow: TimeInterval = 120

    private static func warmKey(_ itemID: String, on profile: MediaServerProfile) -> String {
        profile.id.uuidString + "|" + itemID
    }

    private func fetchPlaybackSources(of target: MediaItem, on profile: MediaServerProfile,
                                      refresh: Bool) async throws -> [MediaPlaybackSource] {
        _ = await serverKind(of: profile)
        let features = serverExtensions[profile.id]
        let options = MediaPlaybackRequest(fresh: features?.supports("versions") == true,
            refresh: refresh && features?.supports("refreshVersions") == true)
        let info = try await client(for: profile).playbackInfo(itemID: target.id, options: options)
        return info.mediaSources
            .filter { !$0.isPlaceholder && $0.path != "/videos/no-streams" && $0.name != "No streams found" }
            .map { source in
                var source = source
                source.serverID = profile.id
                source.serverName = profile.name
                source.itemID = target.id
                source.playSessionID = info.playSessionID
                return source
            }
    }

    /// Where a stream plays from: the server that offered it, as its copy of
    /// the title, or the provider's own address for one of its films.
    func playbackURL(for item: MediaItem, source: MediaPlaybackSource) -> URL? {
        if let direct = source.directURL { return direct }
        // Retain the direct-path fallback for older compatibility servers.
        // Documented stable versions go through the server with their source
        // and session IDs, so an old list can never select a different release.
        if source.aiostreams?.id == nil, let own = Self.ownAddress(of: source) { return own }
        let offering = source.serverID.flatMap { id in profiles.first { $0.id == id } }
        guard let profile = offering ?? profile(for: item) else { return nil }
        return try? client(for: profile).playbackURL(itemID: source.itemID ?? item.id,
            mediaSourceID: source.selectionID, playSessionID: source.playSessionID)
    }

    func handoffMedia(for item: MediaItem, source: MediaPlaybackSource,
                      nativeSilo: SiloPlaybackSession? = nil) -> TVRemoteHandoffMedia {
        let offering = source.serverID.flatMap { id in profiles.first { $0.id == id } }
        let matchedProfile = offering ?? profile(for: item)
        return TVRemoteHandoffMedia(
            serverURL: matchedProfile?.serverURL,
            serverBrand: matchedProfile?.brand.rawValue,
            itemID: item.isProviderTitle ? nil : (source.itemID ?? item.id),
            mediaSourceID: source.selectionID,
            siloFileID: source.siloFileID,
            expectedDuration: nativeSilo?.asset?.duration ?? item.runTimeTicks.map { Double($0) / 10_000_000 }
        )
    }

    #if os(tvOS)
    struct ResolvedTVHandoff {
        let urls: [URL]
        let expectedDuration: TimeInterval?
        let nativeSilo: SiloPlaybackSession?
        let note: String
    }

    /// Resolves a handed-off non-live stream on Apple TV using Apple TV's own
    /// media server credentials and a fresh playback session so expired iPhone
    /// AIOStreams/Jellyfin `PlaySessionId`s and revoked Silo leases never fail.
    func resolveHandoffPlayback(url: URL, media: TVRemoteHandoffMedia?,
                                position: TimeInterval?) async -> ResolvedTVHandoff {
        // 1. Silo: iPhone revokes its own playback lease on dismiss, so Apple TV
        // must open a fresh lease for the same file ID.
        if let fileID = media?.siloFileID, !fileID.isEmpty,
           let profile = matchingHandoffProfile(serverURL: media?.serverURL, fallbackURL: url, brands: [.silo]),
           let siloClient = try? client(for: profile) as? SiloClient {
            let session = SiloPlaybackSession()
            session.sourceProfileID = profile.id
            do {
                _ = try await session.open(client: siloClient, fileID: fileID, position: max(0, position ?? 0))
                if contains(profile), !Task.isCancelled, let asset = session.asset {
                    return ResolvedTVHandoff(
                        urls: [asset.url],
                        expectedDuration: asset.duration ?? media?.expectedDuration,
                        nativeSilo: session,
                        note: "Handoff from iPhone: opened fresh Silo session on \(profile.name)"
                    )
                }
                await session.stop()
            } catch {
                await session.stop()
            }
        }

        // 2. Jellyfin / Emby / AIOStreams: resolve a fresh PlaySessionId on Apple TV
        // (AIOStreams drops sessions after ~3 minutes and iPhone may have closed its slot).
        let parsed = Self.parseJellyfinStreamURL(url)
        let resolvedItemID = (media?.itemID?.isEmpty == false ? media?.itemID : nil) ?? parsed?.itemID
        let resolvedSourceID = (media?.mediaSourceID?.isEmpty == false ? media?.mediaSourceID : nil) ?? parsed?.mediaSourceID
        if let itemID = resolvedItemID,
           let profile = matchingHandoffProfile(serverURL: media?.serverURL, fallbackURL: url, brands: [.jellyfin, .emby]),
           let serverClient = try? client(for: profile) {
            var candidates: [URL] = []
            var note = "Handoff from iPhone: refreshed stream on \(profile.name)"
            _ = await serverKind(of: profile)
            let features = serverExtensions[profile.id]
            let options = MediaPlaybackRequest(
                fresh: features?.supports("versions") == true,
                refresh: false
            )
            if let info = try? await serverClient.playbackInfo(itemID: itemID, options: options) {
                let playable = info.mediaSources.filter {
                    !$0.isPlaceholder && $0.path != "/videos/no-streams" && $0.name != "No streams found"
                }
                let chosen = resolvedSourceID.flatMap { wanted in
                    playable.first { $0.selectionID == wanted || $0.sourceID == wanted }
                } ?? playable.first
                if let chosen {
                    var freshURL: URL?
                    if let direct = chosen.directURL {
                        freshURL = direct
                    } else if chosen.aiostreams?.id == nil, let own = Self.ownAddress(of: chosen) {
                        freshURL = own
                    } else {
                        freshURL = serverClient.playbackURL(
                            itemID: itemID,
                            mediaSourceID: chosen.selectionID,
                            playSessionID: info.playSessionID
                        )
                    }
                    if let freshURL {
                        candidates.append(freshURL)
                        note = "Handoff from iPhone: resolved fresh session on \(profile.name)"
                    }
                }
            }
            // Session-free Apple TV authenticated fallback (drops iPhone's stale PlaySessionId).
            if let sessionless = serverClient.playbackURL(
                itemID: itemID,
                mediaSourceID: resolvedSourceID,
                playSessionID: nil
            ), !candidates.contains(sessionless) {
                candidates.append(sessionless)
            }
            if !candidates.contains(url) {
                candidates.append(url)
            }
            if !candidates.isEmpty {
                return ResolvedTVHandoff(
                    urls: candidates,
                    expectedDuration: media?.expectedDuration,
                    nativeSilo: nil,
                    note: note
                )
            }
        }

        return ResolvedTVHandoff(
            urls: [url],
            expectedDuration: media?.expectedDuration,
            nativeSilo: nil,
            note: "Handoff from iPhone: opening direct stream"
        )
    }

    private func matchingHandoffProfile(serverURL: String?, fallbackURL: URL,
                                        brands: Set<MediaServerBrand>) -> MediaServerProfile? {
        let eligible = profiles.filter { brands.contains($0.brand) }
        guard !eligible.isEmpty else { return nil }
        let wantedHosts = [serverURL.flatMap(URL.init(string:))?.host?.lowercased(),
                           fallbackURL.host?.lowercased()].compactMap { $0 }
        for host in wantedHosts {
            if let exact = eligible.first(where: { URL(string: $0.serverURL)?.host?.lowercased() == host }) {
                return exact
            }
        }
        return eligible.count == 1 ? eligible.first : nil
    }

    private static func parseJellyfinStreamURL(_ url: URL) -> (itemID: String, mediaSourceID: String?)? {
        let parts = url.pathComponents
        guard let videosIndex = parts.firstIndex(where: { $0.caseInsensitiveCompare("videos") == .orderedSame }),
              parts.indices.contains(videosIndex + 2),
              parts[videosIndex + 2].caseInsensitiveCompare("stream") == .orderedSame else {
            return nil
        }
        let itemID = parts[videosIndex + 1]
        guard !itemID.isEmpty else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let sourceID = items.first { $0.name.caseInsensitiveCompare("MediaSourceId") == .orderedSame }?.value
        return (itemID, sourceID)
    }
    #endif

    /// Optional server images for exactly the copy selected in the stream list.
    /// No addon resolution, video inspection, or change to playback startup.
    func seekPreview(for item: MediaItem, source: MediaPlaybackSource) async -> MobileSeekPreviewSource? {
        guard !item.isProviderTitle,
              let profile = source.serverID.flatMap({ id in self.profiles.first { $0.id == id } }) ?? self.profile(for: item),
              profile.brand == .jellyfin, let client = try? self.client(for: profile) else { return nil }
        let preview = try? await client.seekPreview(userID: profile.userID,
            itemID: source.itemID ?? item.id, mediaSourceID: source.selectionID)
        guard !Task.isCancelled, contains(profile) else { return nil }
        return preview
    }

    /// An AIOStreams stream's own address: its path, when that is a web
    /// address. A path on any other server is the server's own business --
    /// a file on its disk, or a route of its own.
    nonisolated static func ownAddress(of source: MediaPlaybackSource) -> URL? {
        guard source.aiostreams != nil, let path = source.path, let url = URL(string: path),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }

    /// The collections in a server's Collections libraries, a page of each,
    /// for a server that cannot be asked for all of them at once. Nil when
    /// none of it answered, so the row keeps what it had.
    private func collectionsByLibrary(on source: any MediaServerClient, userID: String) async -> [MediaItem]? {
        guard let jellyfin = source as? JellyfinClient,
              let libraries = try? await jellyfin.collectionLibraryIDs(userID: userID) else { return nil }
        guard !libraries.isEmpty else { return [] }
        var collections: [MediaItem] = []
        var seen: Set<String> = []
        var answered = false
        for library in libraries {
            guard let page = try? await source.items(userID: userID, parentID: library, sortBy: "SortName",
                                                     limit: MediaServerQuery.libraryCollectionPage) else { continue }
            answered = true
            for item in page where seen.insert(item.id).inserted { collections.append(item) }
        }
        return answered ? collections : nil
    }

    /// Whether a server can be asked for everything it holds at once.
    ///
    /// A Jellyfin or Emby server answers that from its own database. An
    /// AIOStreams server holds nothing: it fetches every catalog from every
    /// addon behind it to answer, which is the long wait its collections exist
    /// to avoid. Lineup asks it only for what is on screen -- a shelf, a
    /// library, a collection when it is opened -- and finds a title on it by
    /// its ids.
    func crawls(_ profile: MediaServerProfile) async -> Bool {
        await serverKind(of: profile) != .aiostreams
    }

    /// Which kind of server a profile is, asked of the server once a session.
    /// A server that does not answer is taken for plain Jellyfin this time
    /// and asked again next time.
    func serverKind(of profile: MediaServerProfile) async -> MediaServerKind {
        if let known = serverKinds[profile.id] { return known }
        guard let info = try? await client(for: profile).publicInfo() else { return .jellyfin }
        serverKinds[profile.id] = info.kind
        serverExtensions[profile.id] = info.aiostreams
        return info.kind
    }

    /// How a title was looked for on another server, for the line that says
    /// it was not found there: the ids asked about, the names searched for,
    /// what came back, and the nearest of it.
    struct CounterpartLookup: Sendable {
        var askedIDs: [String] = []
        var idFailure: String?
        var searchedNames: [String] = []
        var results = 0
        var nearest: String?
        /// Set when the show was found and the episode was not in it.
        var missingEpisode: String?

        var summary: String {
            var parts: [String] = []
            if !askedIDs.isEmpty {
                parts.append("Asked for " + askedIDs.joined(separator: ", ")
                             + (idFailure.map { " (\($0))" } ?? ""))
            }
            if !searchedNames.isEmpty {
                let names = searchedNames.map { "“\($0)”" }.joined(separator: ", ")
                let found = results == 0 ? "no results"
                    : (results == 1 ? "1 result" : "\(results) results")
                        + (nearest.map { ", nearest \($0)" } ?? "")
                parts.append((parts.isEmpty ? "Searched " : "searched ") + names + ": " + found)
            }
            if let missingEpisode { parts.append(missingEpisode) }
            return parts.isEmpty ? "Nothing to look it up by" : parts.joined(separator: " · ")
        }
    }

    /// The same title on another server, or nil when that server has none.
    ///
    /// Asked by id first wherever the server can be: AIOStreams for the item
    /// the title's ids pack into, Remux for the item holding them. That is
    /// exact, and needs no search to have found the title. Then by name, the
    /// way any server can be asked, keeping the result that is the same title
    /// by its IMDb, TMDB or TVDB id, or by its name and year. An episode is
    /// the same season and number in the same show.
    func counterpart(of item: MediaItem, on profile: MediaServerProfile,
                     lookup: inout CounterpartLookup) async throws -> MediaItem? {
        let key = (serverID(of: item)?.uuidString ?? "") + "|" + item.id + ">" + profile.id.uuidString
        if let cached = counterparts[key], Date().timeIntervalSince(cached.storedAt) < 600,
           let copy = cached.item {
            return copy
        }
        let found: MediaItem?
        if item.type == "Episode" {
            found = try await counterpartEpisode(of: item, on: profile, lookup: &lookup)
        } else {
            found = try await counterpartTitle(of: item, on: profile, lookup: &lookup)
        }
        // Only a copy found is remembered. A miss is asked again next time:
        // a server that builds items on demand may simply not have finished.
        if let found { counterparts[key] = CachedCounterpart(item: found, storedAt: Date()) }
        return found
    }

    /// A film or a show on another server.
    private func counterpartTitle(of title: MediaItem, on profile: MediaServerProfile,
                                  lookup: inout CounterpartLookup) async throws -> MediaItem? {
        let source = try client(for: profile)
        let kind = await serverKind(of: profile)
        if let found = await counterpartByID(of: title, on: profile, kind: kind, lookup: &lookup) {
            return found
        }
        for term in MediaTitleMatch.searchTerms(for: title.name) {
            lookup.searchedNames.append(term)
            let found = try await source.search(userID: profile.userID, query: term, types: [title.type])
            lookup.results += found.count
            if let match = found.first(where: { MediaTitleMatch.isSame(title, $0) }) {
                return await opened(match, on: profile, kind: kind)
            }
            if lookup.nearest == nil, let first = found.first { lookup.nearest = Self.described(first) }
        }
        return nil
    }

    /// A title asked for by its IMDb, TMDB and TVDB ids, on a server that can
    /// be asked that way. A failure here is no answer rather than an error:
    /// the search by name is still to come.
    private func counterpartByID(of title: MediaItem, on profile: MediaServerProfile,
                                 kind: MediaServerKind, lookup: inout CounterpartLookup) async -> MediaItem? {
        let ids = MediaTitleMatch.providerIDs(of: title)
        guard !ids.isEmpty, kind != .jellyfin, let source = try? client(for: profile) else { return nil }
        let found: [MediaItem]
        do {
            switch kind {
            case .aiostreams:
                let packed = Self.aiostreamsIDs(of: ids, as: title.type == "Series" ? .series : .movie)
                guard !packed.isEmpty else { return nil }
                lookup.askedIDs += packed.map { $0.label }
                found = try await source.items(userID: profile.userID, ids: packed.map { $0.id })
            case .remux:
                lookup.askedIDs += Self.providerOrder.compactMap { provider in
                    ids[provider].map { Self.providerLabel(provider) + " " + $0 }
                }
                found = try await source.items(userID: profile.userID, providerIDs: ids, types: [title.type])
            case .jellyfin:
                return nil
            }
        } catch {
            if !Self.isCancellation(error) { lookup.idFailure = error.localizedDescription }
            return nil
        }
        // A server that ignored the filter answered with whatever came first,
        // so only what is the same title by its ids counts.
        guard let match = found.first(where: { candidate in
            let shared = MediaTitleMatch.providerIDs(of: candidate)
            return ids.contains { shared[$0.key] == $0.value } && MediaTitleMatch.isSame(title, candidate)
        }) else { return nil }
        return match.servedBy(profile.id)
    }

    /// A match opened on its server before it is used, where opening means
    /// something. Gelato answers a search with results that only become
    /// library items -- with an id its other routes accept -- once an item
    /// route is called with them, and the opened item's id is the one to use
    /// from then on. AIOStreams' ids are the titles themselves, with nothing
    /// to open, and its item route goes looking for streams.
    private func opened(_ match: MediaItem, on profile: MediaServerProfile,
                        kind: MediaServerKind) async -> MediaItem {
        guard kind != .aiostreams, let source = try? client(for: profile) else {
            return match.servedBy(profile.id)
        }
        let opened = (try? await source.item(userID: profile.userID, itemID: match.id)) ?? match
        return opened.servedBy(profile.id)
    }

    private func counterpartEpisode(of episode: MediaItem, on profile: MediaServerProfile,
                                    lookup: inout CounterpartLookup) async throws -> MediaItem? {
        guard let season = episode.parentIndexNumber, let number = episode.indexNumber,
              let showName = episode.seriesName, !showName.isEmpty else {
            lookup.missingEpisode = "Its own server gives it no season and number"
            return nil
        }
        // The show as its own server describes it: its ids are what find it on
        // another server. A server that will not say still leaves its name.
        var show = MediaItem(id: episode.seriesID ?? "", name: showName, type: "Series",
                             overview: nil, productionYear: nil, primaryImageAspectRatio: nil,
                             childCount: nil, serverID: episode.serverID)
        if episode.seriesID != nil, let described = try? await details(of: show) { show = described }
        let source = try client(for: profile)
        let place = episode.episodeCode ?? "S\(season)E\(number)"
        // AIOStreams packs an episode's id from its show's, so the episode is
        // asked for directly.
        if await serverKind(of: profile) == .aiostreams {
            let packed = Self.aiostreamsIDs(of: MediaTitleMatch.providerIDs(of: show), as: .episode,
                                            season: season, episode: number)
            if !packed.isEmpty {
                lookup.askedIDs += packed.map { $0.label + " " + place }
                do {
                    let found = try await source.items(userID: profile.userID, ids: packed.map { $0.id })
                    if let match = found.first(where: {
                        $0.type == "Episode" && $0.parentIndexNumber == season && $0.indexNumber == number
                    }) {
                        return match.servedBy(profile.id)
                    }
                    // No episode back means its metadata addon could not
                    // describe the show, not that there are no streams: it
                    // still answers a show it cannot describe, with a stand-in
                    // that has no episodes. Its streams need only the id,
                    // which is the episode itself, so that is what is asked.
                    if let direct = packed.first {
                        return MediaItem(id: direct.id, name: episode.name, type: "Episode", overview: nil,
                                         productionYear: nil, primaryImageAspectRatio: nil, childCount: nil,
                                         indexNumber: number, parentIndexNumber: season,
                                         seriesName: showName, serverID: profile.id)
                    }
                } catch {
                    if !Self.isCancellation(error) { lookup.idFailure = error.localizedDescription }
                }
            }
        }
        guard let match = try await counterpartTitle(of: show, on: profile, lookup: &lookup) else { return nil }
        let silo = source as? SiloClient
        // A show a server has only just built from a search can be missing
        // its episodes for a moment while the server fetches them, so an
        // empty answer is asked again before it is believed.
        for attempt in 0..<(silo == nil ? 3 : 1) {
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt) * 1.5)) }
            let episodes: [MediaItem]
            if let silo {
                do { episodes = try await silo.episodes(series: match, seasonNumber: season) }
                catch MediaIntegrationError.http(404, _) { break }
            } else {
                episodes = try await source.episodes(userID: profile.userID, seriesID: match.id)
            }
            if let found = episodes.first(where: { $0.parentIndexNumber == season && $0.indexNumber == number }) {
                return found.servedBy(profile.id)
            }
            if !episodes.isEmpty { break }
        }
        lookup.missingEpisode = "Has the show, not \(place)"
        return nil
    }

    // MARK: - The IPTV provider's films and shows

    /// The IPTV provider, as one more place to look for a film's or an
    /// episode's streams, when one is signed in.
    func streamProvider(for item: MediaItem) -> (id: UUID, name: String)? {
        streamProviders(for: item).first
    }

    /// Every IPTV provider to look in for a title's streams: the one a
    /// provider's own title came from, or every provider shown.
    func streamProviders(for item: MediaItem) -> [(id: UUID, name: String)] {
        guard item.type == "Movie" || item.type == "Episode" else { return [] }
        // A provider's own title is asked of that provider first, then of
        // every other provider shown, each for its own copy: a film from
        // Blue's list can be on Meteor's too.
        var providers = providerVOD.shown
        if ProviderItem(id: item.id) != nil, let own = providerVOD.profile(item.serverID) {
            providers.removeAll { $0.id == own.id }
            providers.insert(own, at: 0)
        }
        return providers.map { ($0.id, $0.name) }
    }

    /// Whether a Library title has playable results in the user's connected
    /// indexed sources (IPTV VOD playlists and/or Jellyfin, Emby, Silo servers).
    /// `.hidden` is returned when no indexed source is connected, a source is
    /// still loading or failed to load, or an on-demand addon (AIOStreams) could
    /// still resolve streams — so the UI never misleads the user.
    enum PlaylistAvailability: Equatable, Sendable {
        case checking
        case available(sources: [String], isCheckingMore: Bool)
        case unavailable
        case hidden

        var availableLabel: String? {
            guard case .available(let sources, _) = self else { return nil }
            let clean = sources.filter { !$0.isEmpty }
            guard !clean.isEmpty else { return "Available in Playlist" }
            return "Available in " + clean.joined(separator: " · ")
        }
    }

    /// Whether at least one IPTV VOD provider is currently signed in and shown.
    var hasPlaylistVOD: Bool { !providerVOD.shown.isEmpty }
    /// Whether at least one indexed Media Server (Jellyfin, Emby, Silo) is connected.
    var hasIndexedMediaServers: Bool { profiles.contains { serverKinds[$0.id] != .aiostreams } }
    /// Whether an on-demand streaming addon (AIOStreams) is connected.
    var hasAIOStreams: Bool { profiles.contains { serverKinds[$0.id] == .aiostreams } }
    /// Whether any indexed source (IPTV VOD or Media Server) can be checked for availability.
    var hasCheckableSources: Bool { hasPlaylistVOD || hasIndexedMediaServers }
    /// Honest negative label matching the user's connected indexed sources.
    var unavailableSourceLabel: String {
        hasIndexedMediaServers ? "Not in Your Sources" : "Not in Playlist"
    }

    func setHideUnavailablePlaylistTitles(_ hide: Bool) {
        guard hideUnavailablePlaylistTitles != hide else { return }
        hideUnavailablePlaylistTitles = hide
        if hide {
            defaults.set(true, forKey: hideUnavailablePlaylistTitlesKey)
            Task { await warmPlaylistAvailabilityCatalogs() }
        } else {
            defaults.removeObject(forKey: hideUnavailablePlaylistTitlesKey)
        }
        trendingShelvesMemo = nil
        #if os(iOS)
        mixedHeroRevision &+= 1
        #endif
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// Ensures connected IPTV VOD catalogs and Media Server inventories are loaded
    /// into memory so availability checks and filtering have authoritative results.
    func warmPlaylistAvailabilityCatalogs() async {
        var updated = false
        if hasPlaylistVOD {
            let needsVOD = providerVOD.shown.contains { providerVOD.ready($0.id) == nil }
            if needsVOD {
                let loaded = await providerVOD.catalogs()
                if !loaded.isEmpty { updated = true }
            }
        }
        if hasIndexedMediaServers {
            let sources = profiles.map(\.id)
            if inventoryMemo?.sources != sources {
                let inv = await combinedInventory()
                if inv.failure == nil { updated = true }
            }
        }
        guard updated else { return }
        playlistCatalogRevision &+= 1
        trendingShelvesMemo = nil
        #if os(iOS)
        mixedHeroRevision &+= 1
        #endif
    }

    /// Returns `false` only when "Hide Titles Not in Playlist" is enabled, all
    /// connected indexed sources have finished loading, no on-demand AIOStreams
    /// addon is connected, and this movie/show has no match anywhere.
    func shouldShowInLibrary(_ item: MediaItem) -> Bool {
        guard hideUnavailablePlaylistTitles, hasCheckableSources else { return true }
        guard item.type == "Movie" || item.isSeries || item.type == "Episode" else { return true }
        _ = playlistCatalogRevision
        return knownPlaylistAvailability(for: item) != .unavailable
    }

    private func filteredForPlaylist(_ catalog: MediaCatalog) -> MediaCatalog {
        guard hideUnavailablePlaylistTitles, hasCheckableSources else { return catalog }
        _ = playlistCatalogRevision
        let kept = catalog.items.filter { shouldShowInLibrary($0) }
        guard kept.count != catalog.items.count else { return catalog }
        return MediaCatalog(root: catalog.root, items: kept)
    }

    /// Fast synchronous lookup using already-loaded IPTV VOD and Media Server
    /// indexes. Returns `nil` when any connected indexed source still needs to
    /// finish loading before a negative result can be trusted.
    func knownPlaylistAvailability(for item: MediaItem) -> PlaylistAvailability? {
        guard hasCheckableSources else { return .hidden }
        let shown = providerVOD.shown
        let currentSources = profiles.map(\.id)
        let invLoaded = !hasIndexedMediaServers || inventoryMemo?.sources == currentSources
        let invStamp = inventoryMemo.map { Int($0.at.timeIntervalSince1970) } ?? 0
        let signature = "\(playlistCatalogRevision)|\(invStamp)|"
            + shown.map { "\($0.id.uuidString):\(providerVOD.ready($0.id) != nil ? 1 : 0)" }.joined(separator: ",")
        if playlistAvailabilityMemo.signature != signature {
            playlistAvailabilityMemo = (signature, [:])
        }
        let cacheKey = item.libraryKey
        if let cached = playlistAvailabilityMemo.results[cacheKey] {
            return cached
        }
        let resolved = displayItem(item)
        var matched: [String] = []
        func appendSource(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? "Playlist" : trimmed
            if !matched.contains(label) { matched.append(label) }
        }

        // 0. Item's own server or provider (always available immediately).
        if let sid = item.serverID,
           let server = profiles.first(where: { $0.id == sid && serverKinds[$0.id] != .aiostreams }) {
            appendSource(server.name)
        }
        if ProviderItem(id: item.id) != nil, let own = providerVOD.profile(item.serverID) {
            appendSource(own.name)
        }

        // 1. Check all loaded Jellyfin / Emby / Silo servers.
        if hasIndexedMediaServers, invLoaded {
            for name in matchAllInLoadedServerInventory(resolved) {
                appendSource(name)
            }
        }

        // 2. Check all loaded IPTV VOD catalogs.
        var allVODLoaded = true
        for profile in shown {
            guard let ready = providerVOD.ready(profile.id) else {
                allVODLoaded = false
                continue
            }
            if Self.matchesProviderCatalog(resolved, catalog: ready.catalog, index: ready.index) {
                appendSource(profile.name)
            }
        }

        if allVODLoaded && invLoaded {
            let result: PlaylistAvailability = matched.isEmpty ? .unavailable : .available(sources: matched, isCheckingMore: false)
            playlistAvailabilityMemo.results[cacheKey] = result
            return result
        }
        if !matched.isEmpty {
            return .available(sources: matched, isCheckingMore: true)
        }
        return nil
    }

    /// Streams progressive availability updates as each source group (Silo /
    /// Jellyfin / Emby / IPTV VOD) finishes loading, so faster sources appear
    /// immediately alongside the mini Lineup loader while slower ones finish.
    func observePlaylistAvailability(
        for item: MediaItem,
        onUpdate: @MainActor (PlaylistAvailability) -> Void
    ) async {
        let resolved = displayItem(item)
        guard hasCheckableSources else {
            onUpdate(.hidden)
            return
        }

        var matched: [String] = []
        func appendSource(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? "Playlist" : trimmed
            if !matched.contains(label) { matched.append(label) }
        }

        if let sid = resolved.serverID,
           let server = profiles.first(where: { $0.id == sid && serverKinds[$0.id] != .aiostreams }) {
            appendSource(server.name)
        }
        if ProviderItem(id: resolved.id) != nil, let own = providerVOD.profile(resolved.serverID) {
            appendSource(own.name)
        }

        let currentSources = profiles.map(\.id)
        let shown = providerVOD.shown
        var vodDone = !hasPlaylistVOD || shown.allSatisfy { providerVOD.ready($0.id) != nil }
        var serversDone = !hasIndexedMediaServers || inventoryMemo?.sources == currentSources

        if vodDone {
            for profile in shown {
                if let ready = providerVOD.ready(profile.id),
                   Self.matchesProviderCatalog(resolved, catalog: ready.catalog, index: ready.index) {
                    appendSource(profile.name)
                }
            }
        }
        if serversDone && hasIndexedMediaServers {
            for name in matchAllInLoadedServerInventory(resolved) {
                appendSource(name)
            }
        }

        if vodDone && serversDone {
            onUpdate(matched.isEmpty ? .unavailable : .available(sources: matched, isCheckingMore: false))
            return
        }

        // Emit immediate partial result (e.g. Silo) + mini loader while remaining sources load.
        onUpdate(matched.isEmpty ? .checking : .available(sources: matched, isCheckingMore: true))

        var vodOK = vodDone
        var serversOK = serversDone

        if !serversDone {
            let inv = await combinedInventory()
            guard !Task.isCancelled else { return }
            serversDone = true
            if inv.failure == nil {
                serversOK = true
                for name in matchAllInLoadedServerInventory(resolved) {
                    appendSource(name)
                }
            }
            if !vodDone {
                onUpdate(matched.isEmpty ? .checking : .available(sources: matched, isCheckingMore: true))
            }
        }

        if !vodDone {
            let catalogs = await providerVOD.catalogs()
            guard !Task.isCancelled else { return }
            vodDone = true
            if !catalogs.isEmpty {
                vodOK = true
                for entry in catalogs {
                    if Self.matchesProviderCatalog(resolved, catalog: entry.catalog, index: entry.index) {
                        appendSource(entry.profile.name)
                    }
                }
            }
        }

        playlistCatalogRevision &+= 1
        if !matched.isEmpty {
            onUpdate(.available(sources: matched, isCheckingMore: false))
        } else if vodOK && serversOK {
            onUpdate(hasAIOStreams ? .hidden : .unavailable)
        } else {
            onUpdate(.hidden)
        }
    }

    /// Authoritative live availability check shared by both the Library Hero and
    /// Movie/Show detail pages: queries every connected Media Server (Silo,
    /// Jellyfin, Emby, AIOStreams) and IPTV VOD provider in parallel using the
    /// exact same stream-lookup path as Play, caching results for 10 minutes.
    func observeLiveSourceAvailability(
        for item: MediaItem,
        sampleEpisode: MediaItem? = nil,
        onUpdate: @MainActor (PlaylistAvailability) -> Void
    ) async {
        let resolved = displayItem(item)
        let servers = profiles
        let vods = providerVOD.shown
        guard !servers.isEmpty || !vods.isEmpty else {
            onUpdate(.hidden)
            return
        }

        let cacheKey = resolved.libraryKey
        if let cached = liveAvailabilityCache[cacheKey],
           let stamped = liveAvailabilityStampedAt[cacheKey],
           Date().timeIntervalSince(stamped) < 600,
           sampleEpisode == nil || cached != .unavailable {
            onUpdate(cached)
            return
        }

        // For a Series without a loaded episode yet, check indexed sources first;
        // if AIOStreams is connected and nothing matched locally, keep hidden
        // until the detail page loads the first episode for a live check.
        if resolved.isSeries && sampleEpisode == nil {
            await observePlaylistAvailability(for: resolved) { status in
                onUpdate(status)
            }
            return
        }

        let target = sampleEpisode ?? resolved
        var matched: [String] = []
        func appendSource(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? "Playlist" : trimmed
            if !matched.contains(label) { matched.append(label) }
        }

        let totalChecks = servers.count + vods.count
        var remaining = totalChecks
        onUpdate(.checking)

        await withTaskGroup(of: (String, Bool).self) { group in
            for server in servers {
                group.addTask {
                    let streams = (try? await self.playbackSources(for: target, on: server)) ?? []
                    return (server.name, !streams.isEmpty)
                }
            }
            for provider in vods {
                group.addTask {
                    let streams = (try? await self.providerSources(for: target, provider: provider.id)) ?? []
                    return (provider.name, !streams.isEmpty)
                }
            }
            for await (name, found) in group {
                guard !Task.isCancelled else { return }
                remaining -= 1
                if found { appendSource(name) }
                if remaining > 0 {
                    onUpdate(matched.isEmpty ? .checking : .available(sources: matched, isCheckingMore: true))
                } else {
                    let final: PlaylistAvailability = matched.isEmpty
                        ? .unavailable
                        : .available(sources: matched, isCheckingMore: false)
                    liveAvailabilityCache[cacheKey] = final
                    liveAvailabilityStampedAt[cacheKey] = Date()
                    onUpdate(final)
                }
            }
        }
    }

    /// Reliable async check against every connected IPTV VOD provider AND every
    /// connected Jellyfin / Emby / Silo server, returning all matching sources.
    func playlistAvailability(for item: MediaItem) async -> PlaylistAvailability {
        var final: PlaylistAvailability = .hidden
        await observePlaylistAvailability(for: item) { status in
            final = status
        }
        return final
    }

    private func matchAllInLoadedServerInventory(_ item: MediaItem) -> [String] {
        guard let memo = inventoryMemo, memo.sources == profiles.map(\.id) else { return [] }
        let idx: (sources: [UUID], at: Date, byTMDB: [String: [UUID]], byName: [String: [(year: Int?, isSeries: Bool, serverID: UUID)]])
        if let existing = serverInventoryIndex, existing.sources == memo.sources, existing.at == memo.at {
            idx = existing
        } else {
            var byTMDB: [String: [UUID]] = [:]
            var byName: [String: [(year: Int?, isSeries: Bool, serverID: UUID)]] = [:]
            for entry in memo.items {
                guard let sid = entry.serverID, serverKinds[sid] != .aiostreams else { continue }
                let entryIsSeries = entry.isSeries || entry.type == "Episode"
                if let tmdb = MediaTitleMatch.providerIDs(of: entry)["tmdb"] {
                    let key = (entryIsSeries ? "tv:" : "movie:") + tmdb
                    if !(byTMDB[key]?.contains(sid) ?? false) {
                        byTMDB[key, default: []].append(sid)
                    }
                }
                let norm = MediaTitleMatch.normalized(entry.name)
                if !norm.isEmpty {
                    byName[norm, default: []].append((entry.productionYear, entryIsSeries, sid))
                }
            }
            idx = (memo.sources, memo.at, byTMDB, byName)
            serverInventoryIndex = idx
        }

        let wantedIsSeries = item.isSeries || item.type == "Episode"
        let targetName = (item.type == "Episode" ? item.seriesName : nil) ?? item.name
        var serverIDs: [UUID] = []
        if let tmdb = MediaTitleMatch.providerIDs(of: item)["tmdb"] {
            let key = (wantedIsSeries ? "tv:" : "movie:") + tmdb
            for sid in idx.byTMDB[key] ?? [] where !serverIDs.contains(sid) {
                serverIDs.append(sid)
            }
        }
        let norm = MediaTitleMatch.normalized(targetName)
        if !norm.isEmpty, let candidates = idx.byName[norm] {
            for candidate in candidates where candidate.isSeries == wantedIsSeries {
                if let wantedYear = item.productionYear, let year = candidate.year, abs(wantedYear - year) > 1 {
                    continue
                }
                if !serverIDs.contains(candidate.serverID) {
                    serverIDs.append(candidate.serverID)
                }
            }
        }
        return serverIDs.compactMap { sid in
            profiles.first(where: { $0.id == sid })?.name
        }
    }

    private static func matchesProviderCatalog(_ item: MediaItem, catalog: ProviderVOD.Catalog,
                                               index: ProviderVOD.Index) -> Bool {
        if item.isSeries {
            return !index.shows(for: item, in: catalog).isEmpty
        }
        if item.type == "Episode" {
            guard let showName = item.seriesName, !showName.isEmpty else { return false }
            let show = MediaItem(id: item.seriesID ?? "", name: showName, type: "Series",
                                 overview: nil, productionYear: item.productionYear,
                                 primaryImageAspectRatio: nil, childCount: nil,
                                 serverID: item.serverID)
            return !index.shows(for: show, in: catalog).isEmpty
        }
        return !index.films(for: item, in: catalog).isEmpty
    }

    /// One provider's streams for a title.
    func providerSources(for item: MediaItem, provider id: UUID) async throws -> [MediaPlaybackSource] {
        guard let provider = providerVOD.provider(id) else {
            throw StreamLookupError.notOnServer(tried: "That provider isn't signed in")
        }
        let (catalog, index) = try await providerVOD.catalog(id)
        // Its own provider plays it as listed; any other looks for its copy
        // by name, year and TMDB id, as for a server's title.
        if let place = ProviderItem(id: item.id), item.serverID == id {
            return try await providerSources(for: place, item: item, catalog: catalog, index: index, provider: provider)
        }
        return try await providerSources(lookingFor: item, catalog: catalog, index: index, provider: provider)
    }

    /// The provider's streams for a title: each of its films that is this
    /// film, or this episode in each of its shows that is this show, played
    /// from the provider directly.
    func providerSources(for item: MediaItem) async throws -> [MediaPlaybackSource] {
        // A provider's own film or episode plays from that provider: it is
        // numbered by it, and another provider's same numbers are other titles.
        if let place = ProviderItem(id: item.id) {
            guard let provider = providerVOD.provider(item.serverID) else {
                throw StreamLookupError.notOnServer(tried: "It came from a provider you are no longer signed in to")
            }
            let (catalog, index) = try await providerVOD.catalog(provider.profile.id)
            return try await providerSources(for: place, item: item, catalog: catalog, index: index,
                                             provider: provider)
        }
        // Anything else is looked for in every provider shown, each one's
        // copies listed under its own name.
        let shown = providerVOD.shown
        guard !shown.isEmpty else {
            throw StreamLookupError.notOnServer(tried: "No IPTV provider is signed in")
        }
        var sources: [MediaPlaybackSource] = []
        var misses: [String] = []
        for profile in shown {
            guard let provider = providerVOD.provider(profile.id) else { continue }
            do {
                let (catalog, index) = try await providerVOD.catalog(profile.id)
                sources += try await providerSources(lookingFor: item, catalog: catalog, index: index, provider: provider)
            } catch {
                misses.append((shown.count > 1 ? profile.name + ": " : "") + error.localizedDescription)
            }
        }
        guard !sources.isEmpty else {
            throw StreamLookupError.notOnServer(tried: misses.joined(separator: "\n"))
        }
        return sources
    }

    /// One provider's copies of a server's film or episode.
    private func providerSources(lookingFor item: MediaItem, catalog: ProviderVOD.Catalog, index: ProviderVOD.Index,
                                 provider: (profile: XtreamProfile, client: XtreamClient))
        async throws -> [MediaPlaybackSource] {
        if item.type == "Episode" {
            guard let season = item.parentIndexNumber, let number = item.indexNumber,
                  let showName = item.seriesName, !showName.isEmpty else {
                throw StreamLookupError.notOnServer(tried: "Its own server gives it no season and number")
            }
            // The show as its own server describes it, for its TMDB id.
            var show = MediaItem(id: item.seriesID ?? "", name: showName, type: "Series",
                                 overview: nil, productionYear: nil, primaryImageAspectRatio: nil,
                                 childCount: nil, serverID: item.serverID)
            if item.seriesID != nil, let described = try? await details(of: show) { show = described }
            let shows = index.shows(for: show, in: catalog)
            guard !shows.isEmpty else {
                throw StreamLookupError.notOnServer(tried: Self.providerMiss(for: show, among: catalog.shows.count,
                                                                             kind: "shows"))
            }
            // Each show's episodes are a round trip to the panel, so every
            // match is asked at once rather than one after another.
            let matched = Array(shows.prefix(4))
            let vod = providerVOD
            let providerID = provider.profile.id
            let lists = await withTaskGroup(of: (Int, [XtreamEpisode]).self) { group -> [Int: [XtreamEpisode]] in
                for (position, series) in matched.enumerated() {
                    group.addTask { (position, (try? await vod.episodes(of: series, provider: providerID)) ?? []) }
                }
                var lists: [Int: [XtreamEpisode]] = [:]
                for await (position, episodes) in group { lists[position] = episodes }
                return lists
            }
            var sources: [MediaPlaybackSource] = []
            for (position, series) in matched.enumerated() {
                for episode in lists[position] ?? [] where episode.season == season && episode.episodeNumber == number {
                    guard let url = provider.client.episodeURL(for: episode) else { continue }
                    sources.append(Self.providerSource(id: "series-\(series.seriesID)-\(episode.id)",
                        title: series.name + " · " + episode.title, container: episode.containerExtension,
                        url: url, provider: provider.profile))
                }
            }
            guard !sources.isEmpty else {
                throw StreamLookupError.notOnServer(tried: "Has the show, not "
                    + (item.episodeCode ?? "S\(season)E\(number)"))
            }
            return sources
        }
        let films = index.films(for: item, in: catalog)
        let sources = films.compactMap { film -> MediaPlaybackSource? in
            guard let url = provider.client.movieURL(for: film) else { return nil }
            return Self.providerSource(id: "movie-\(film.streamID)", title: film.name,
                                       container: film.containerExtension, url: url, provider: provider.profile)
        }
        guard !sources.isEmpty else {
            throw StreamLookupError.notOnServer(tried: Self.providerMiss(for: item, among: catalog.films.count,
                                                                         kind: "films"))
        }
        return sources
    }

    /// The streams of one of the provider's own titles: the title itself, and
    /// for a film, every other copy the provider lists of it.
    private func providerSources(for place: ProviderItem, item: MediaItem, catalog: ProviderVOD.Catalog,
                                 index: ProviderVOD.Index,
                                 provider: (profile: XtreamProfile, client: XtreamClient))
        async throws -> [MediaPlaybackSource] {
        switch place {
        case .film(let streamID):
            guard let film = index.film(streamID: streamID, in: catalog) else {
                throw StreamLookupError.notOnServer(tried: "The provider no longer lists it")
            }
            let copies = [film] + index.films(for: item, in: catalog).filter { $0.streamID != streamID }
            return copies.compactMap { copy -> MediaPlaybackSource? in
                guard let url = provider.client.movieURL(for: copy) else { return nil }
                return Self.providerSource(id: "movie-\(copy.streamID)", title: copy.name,
                                           container: copy.containerExtension, url: url, provider: provider.profile)
            }
        case .episode(let seriesID, let episodeID):
            guard let show = index.show(seriesID: seriesID, in: catalog),
                  let episode = try await providerVOD.episodes(of: show, provider: provider.profile.id)
                      .first(where: { $0.id == episodeID }),
                  let url = provider.client.episodeURL(for: episode) else {
                throw StreamLookupError.notOnServer(tried: "The provider no longer lists it")
            }
            return [Self.providerSource(id: "series-\(seriesID)-\(episode.id)",
                                        title: show.name + " · " + episode.title,
                                        container: episode.containerExtension, url: url,
                                        provider: provider.profile)]
        default:
            return []
        }
    }

    /// A provider's film or episode as a stream in the list: its own name as
    /// the release, "IPTV" as where it comes from, the provider as its server.
    private static func providerSource(id: String, title: String, container: String?, url: URL,
                                       provider: XtreamProfile) -> MediaPlaybackSource {
        var source = MediaPlaybackSource(
            sourceID: id, name: title, path: nil, container: container, size: nil, bitrate: nil,
            remux: MediaPlaybackSource.RemuxInfo(providerInfo: MediaPlaybackSource.ProviderInfo(
                source: "IPTV", filename: title, description: nil)))
        source.serverID = provider.id
        source.serverName = provider.name
        source.directURL = url
        return source
    }

    /// What the provider's list was searched for, for the line that says it
    /// has nothing: "Searched 41,203 films for TMDB 693134 and “Dune: Part Two”".
    private static func providerMiss(for title: MediaItem, among count: Int, kind: String) -> String {
        var wanted: [String] = []
        if let tmdb = MediaTitleMatch.providerIDs(of: title)["tmdb"] { wanted.append("TMDB " + tmdb) }
        wanted.append("“\(title.name)”" + (title.productionYear.map { " (\($0))" } ?? ""))
        return "Searched \(count.formatted()) \(kind) for " + wanted.joined(separator: " and ")
    }

    // MARK: - The IPTV provider's titles in the Library

    /// What is under one of the provider's places: a category's films or
    /// shows, a show's seasons, a season's episodes.
    private func providerChildren(of place: ProviderItem, provider: UUID) async throws -> [MediaItem] {
        guard providerVOD.profile(provider) != nil else { return [] }
        let (catalog, index) = try await providerVOD.catalog(provider)
        switch place {
        case .filmCategory(let category):
            return index.films(inCategory: category, in: catalog).map { ProviderVOD.item(for: $0, provider: provider) }
        case .seriesCategory(let category):
            return index.shows(inCategory: category, in: catalog).map { ProviderVOD.item(for: $0, provider: provider) }
        case .series(let seriesID):
            guard let show = index.show(seriesID: seriesID, in: catalog) else { return [] }
            let episodes = try await providerVOD.episodes(of: show, provider: provider)
            learnEpisodeOrder(episodes.map { ProviderVOD.item(for: $0, of: show, provider: provider) })
            return ProviderVOD.seasons(of: show, episodes: episodes, provider: provider)
        case .season(let seriesID, let number):
            guard let show = index.show(seriesID: seriesID, in: catalog) else { return [] }
            return try await providerVOD.episodes(of: show, provider: provider).filter { $0.season == number }
                .map { ProviderVOD.item(for: $0, of: show, provider: provider) }
        case .film, .episode:
            return []
        }
    }

    /// A provider's title in full. A film is asked about (get_vod_info) for
    /// what its list entry leaves out; a show's list entry already says it
    /// all. Kept for ten minutes, like a server's: a focused poster asks.
    private func providerDetails(of item: MediaItem) async -> MediaItem {
        guard let provider = providerVOD.profile(item.serverID)?.id,
              let place = ProviderItem(id: item.id) else { return item }
        let key = provider.uuidString + "|" + item.id
        if let cached = detailCache[key], Date().timeIntervalSince(cached.storedAt) < 600 { return cached.item }
        guard let loaded = try? await providerVOD.catalog(provider) else { return item }
        let (catalog, index) = loaded
        var detailed = item
        switch place {
        case .film(let streamID):
            guard let film = index.film(streamID: streamID, in: catalog) else { return item }
            let base = ProviderVOD.item(for: film, provider: provider)
            let info = try? await providerVOD.provider(provider)?.client.vodInfo(streamID: streamID)
            let cast: [String] = info?.cast.map(ProviderVOD.list(in:)) ?? []
            var people: [MediaPerson] = cast.prefix(12).map {
                MediaPerson(personID: nil, name: $0, role: nil, type: "Actor", primaryImageTag: nil)
            }
            if let director = info?.director {
                people.append(MediaPerson(personID: nil, name: director, role: nil, type: "Director",
                                          primaryImageTag: nil))
            }
            detailed = MediaItem(id: base.id, name: base.name, type: base.type, overview: info?.plot,
                                 productionYear: base.productionYear ?? XtreamVOD.year(in: info?.releaseDate),
                                 primaryImageAspectRatio: nil, childCount: nil,
                                 genres: info?.genre.map(ProviderVOD.list(in:)),
                                 communityRating: base.communityRating,
                                 runTimeTicks: info?.durationSeconds.map { Int64($0) * 10_000_000 },
                                 people: people.isEmpty ? nil : people,
                                 providerIDs: (film.tmdbID ?? info?.tmdbID).map { ["Tmdb": $0] },
                                 posterURL: base.posterURL, backdropURL: info?.backdrop, serverID: provider)
        case .series(let seriesID):
            guard let show = index.show(seriesID: seriesID, in: catalog) else { return item }
            detailed = ProviderVOD.item(for: show, provider: provider)
        default:
            return item
        }
        guard providerVOD.profile(provider) != nil else { return item }
        cacheDetail(detailed, key: key)
        return detailed
    }

    /// Have the IPTV provider's film and show list in memory from launch, so
    /// a title's VOD copies are the first streams it lists rather than the
    /// last. Read off the main thread as soon as the app opens; downloaded
    /// when the device has no copy, once the Library has a server to look
    /// titles up on.
    func prepareProviderVOD() async {
        providerVOD.prefetch(onlyFromDevice: profiles.isEmpty)
    }

    /// Get the provider ready to answer for a title whose page is open, so
    /// choosing to play it finds the VOD copies waiting: its list read, and
    /// for a show, the episodes of each of the provider's shows that are it.
    func prepareProviderLookup(for item: MediaItem) {
        guard providerVOD.profile != nil, !item.isProviderTitle,
              item.type == "Movie" || item.type == "Series" else { return }
        let vod = providerVOD
        Task {
            let lists = await vod.catalogs()
            guard item.type == "Series" else { return }
            await withTaskGroup(of: Void.self) { group in
                for list in lists {
                    let id = list.profile.id
                    for show in list.index.shows(for: item, in: list.catalog).prefix(4) {
                        group.addTask { _ = try? await vod.episodes(of: show, provider: id) }
                    }
                }
            }
        }
    }

    /// The provider's chosen categories as shelves, once its list is in hand.
    func loadProviderShelves() async {
        let shown = providerVOD.shown
        guard !shown.isEmpty else { providerShelves = []; return }
        // A provider not shown takes its shelves with it at once.
        let shownIDs = Set(shown.map(\.id))
        providerShelves.removeAll { !($0.root.serverID.map(shownIDs.contains) ?? false) }
        // Each provider's list is read even with nothing chosen from it, so
        // what is drawn from the list -- an episode's show cover -- is drawn
        // again once it is in hand.
        let lists = await providerVOD.catalogs()
        guard !lists.isEmpty else { return }
        providerCatalogRevision &+= 1
        providerShelves = lists.flatMap { list in
            savedProviderShelfIDs(for: list.profile.id).compactMap { id in
                providerShelf(id, catalog: list.catalog, index: list.index, provider: list.profile.id)
            }
        }
    }

    /// Which provider's films and shows the Library shows: one, or all of
    /// them with nil. Their shelves and search follow at once.
    var providerVODSelection: UUID? {
        _ = providerCatalogRevision
        return providerVOD.selection
    }

    /// The providers there are to choose between, by the names they were
    /// given: empty with fewer than two.
    var providerVODChoices: [XtreamProfile] {
        _ = providerCatalogRevision
        let all = providerVOD.profiles
        return all.count > 1 ? all : []
    }

    /// The Library row that holds a folder for each provider's films and
    /// shows, by the id its place is kept under.
    nonisolated static let vodRowID = "builtin:iptv-vod"

    /// Every Xtream provider with films and shows to browse, each a folder
    /// in the Library.
    var providerVODAccounts: [XtreamProfile] {
        _ = providerCatalogRevision
        return providerVOD.profiles
    }

    /// One provider's categories, films and shows apart, each with how many
    /// titles it holds; empty ones left out. Read from its list, fetched if
    /// it isn't in hand.
    func providerVODCategories(_ id: UUID) async -> (films: [MediaItem], shows: [MediaItem])? {
        guard let list = try? await providerVOD.catalog(id) else { return nil }
        let catalog = list.catalog, index = list.index
        let films = catalog.filmCategories.map { group in
            ProviderVOD.shelfRoot(for: group, films: true,
                                  count: index.films(inCategory: group.categoryID, in: catalog).count, provider: id)
        }
        let shows = catalog.showCategories.map { group in
            ProviderVOD.shelfRoot(for: group, films: false,
                                  count: index.shows(inCategory: group.categoryID, in: catalog).count, provider: id)
        }
        return (films.filter { ($0.childCount ?? 0) > 0 }, shows.filter { ($0.childCount ?? 0) > 0 })
    }

    func selectProviderVOD(_ id: UUID?) async {
        providerVOD.selection = id
        providerCatalogRevision &+= 1
        await loadProviderShelves()
    }

    /// The first forty of a category, in the provider's own order. See All
    /// opens the rest.
    private func providerShelf(_ rootID: String, catalog: ProviderVOD.Catalog, index: ProviderVOD.Index,
                               provider: UUID) -> MediaCatalog? {
        switch ProviderItem(id: rootID) {
        case .filmCategory(let category)?:
            guard let group = catalog.filmCategories.first(where: { $0.categoryID == category }) else { return nil }
            let films = index.films(inCategory: category, in: catalog)
            return MediaCatalog(root: ProviderVOD.shelfRoot(for: group, films: true, count: films.count,
                                                            provider: provider),
                                items: films.prefix(40).map { ProviderVOD.item(for: $0, provider: provider) })
        case .seriesCategory(let category)?:
            guard let group = catalog.showCategories.first(where: { $0.categoryID == category }) else { return nil }
            let shows = index.shows(inCategory: category, in: catalog)
            return MediaCatalog(root: ProviderVOD.shelfRoot(for: group, films: false, count: shows.count,
                                                            provider: provider),
                                items: shows.prefix(40).map { ProviderVOD.item(for: $0, provider: provider) })
        default:
            return nil
        }
    }

    /// The provider's categories not yet on a shelf, films first, each with
    /// how many titles it holds. Empty until the provider's list is in hand.
    var availableProviderShelves: (films: [MediaItem], shows: [MediaItem]) {
        _ = providerCatalogRevision
        // A shelf is the same category id whichever provider it is from, so
        // what is already shelved is told apart by provider as well.
        let shelved = Set(providerShelves.map { ($0.root.serverID?.uuidString ?? "") + "|" + $0.root.id })
        var films: [MediaItem] = []
        var shows: [MediaItem] = []
        for profile in providerVOD.shown {
            guard let list = providerVOD.ready(profile.id) else { continue }
            let catalog = list.catalog, index = list.index
            func open(_ root: MediaItem) -> Bool {
                !shelved.contains(profile.id.uuidString + "|" + root.id) && (root.childCount ?? 0) > 0
            }
            films += catalog.filmCategories.map { group in
                ProviderVOD.shelfRoot(for: group, films: true,
                                      count: index.films(inCategory: group.categoryID, in: catalog).count,
                                      provider: profile.id)
            }.filter(open)
            shows += catalog.showCategories.map { group in
                ProviderVOD.shelfRoot(for: group, films: false,
                                      count: index.shows(inCategory: group.categoryID, in: catalog).count,
                                      provider: profile.id)
            }.filter(open)
        }
        return (films, shows)
    }

    /// Read the providers' lists for the shelf picker, and redraw it once read.
    func loadProviderCatalog() async {
        guard providerVOD.shown.contains(where: { providerVOD.ready($0.id) == nil }) else { return }
        _ = await providerVOD.catalogs()
        providerCatalogRevision &+= 1
    }

    func addProviderShelf(_ root: MediaItem) async {
        guard let provider = root.serverID, ProviderItem(id: root.id) != nil else { return }
        var chosen = savedProviderShelfIDs(for: provider)
        guard !chosen.contains(root.id) else { return }
        chosen.append(root.id)
        saveProviderShelfIDs(chosen, for: provider)
        await loadProviderShelves()
    }

    /// The provider's shelves, chosen per provider: another provider's
    /// categories are numbered differently.
    private func savedProviderShelfIDs(for provider: UUID) -> [String] {
        guard let data = defaults.data(forKey: providerShelvesKey),
              let saved = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
        return saved[provider.uuidString] ?? []
    }

    private func saveProviderShelfIDs(_ ids: [String], for provider: UUID) {
        var saved = (defaults.data(forKey: providerShelvesKey))
            .flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
        saved[provider.uuidString] = ids.isEmpty ? nil : ids
        defaults.set(try? JSONEncoder().encode(saved), forKey: providerShelvesKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// The provider's films and shows whose names hold a search, films first,
    /// each with the category the provider files it under -- which is where
    /// it is on the provider's shelves.
    func searchProviderVOD(_ term: String) async -> [(item: MediaItem, group: String?)] {
        let lists = await providerVOD.catalogs()
        var films: [(item: MediaItem, group: String?)] = []
        var shows: [(item: MediaItem, group: String?)] = []
        for list in lists {
            let catalog = list.catalog
            let found = list.index.search(term, in: catalog)
            // With more than one provider, each result says which it is from.
            let from = lists.count > 1 ? list.profile.name : nil
            func label(_ group: String?) -> String? {
                guard let from else { return group }
                return group.map { from + " · " + $0 } ?? from
            }
            let filmGroups = Dictionary(catalog.filmCategories.map { ($0.categoryID, $0.categoryName) },
                                        uniquingKeysWith: { first, _ in first })
            let showGroups = Dictionary(catalog.showCategories.map { ($0.categoryID, $0.categoryName) },
                                        uniquingKeysWith: { first, _ in first })
            films += found.films.map { film in
                (item: ProviderVOD.item(for: film, provider: list.profile.id),
                 group: label(film.categoryID.flatMap { filmGroups[$0] }))
            }
            shows += found.shows.map { show in
                (item: ProviderVOD.item(for: show, provider: list.profile.id),
                 group: label(show.categoryID.flatMap { showGroups[$0] }))
            }
        }
        return films + shows
    }

    /// The providers' films and shows whose names hold a search, a group for
    /// each provider.
    private func providerSearchGroups(_ term: String) async -> [SearchGroup] {
        await providerVOD.catalogs().compactMap { list in
            let found = list.index.search(term, in: list.catalog)
            let items = found.films.map { ProviderVOD.item(for: $0, provider: list.profile.id) }
                + found.shows.map { ProviderVOD.item(for: $0, provider: list.profile.id) }
            return items.isEmpty ? nil : SearchGroup(serverID: list.profile.id, serverName: list.profile.name, items: items)
        }
    }

    /// When a provider's episode is watched, the next one in its show is up
    /// next, as it is for a server's.
    private func advanceProviderEpisode(after episode: MediaItem, profileID: UUID) async {
        let generation = playbackGeneration
        guard case .episode(let seriesID, _)? = ProviderItem(id: episode.id),
              providerVOD.profile(profileID) != nil,
              let loaded = try? await providerVOD.catalog(profileID),
              let show = loaded.index.show(seriesID: seriesID, in: loaded.catalog),
              let episodes = try? await providerVOD.episodes(of: show, provider: profileID),
              generation == playbackGeneration, providerVOD.profile(profileID) != nil else { return }
        learnEpisodeOrder(episodes.map { ProviderVOD.item(for: $0, of: show, provider: profileID) })
        reconcileCachedSeries(for: episode)
    }

    private static let providerOrder = ["imdb", "tmdb", "tvdb"]

    private static func providerLabel(_ provider: String) -> String {
        switch provider {
        case "imdb": "IMDb"
        case "tmdb": "TMDB"
        default: "TVDB"
        }
    }

    /// The AIOStreams ids a title's provider ids pack into, IMDb's first:
    /// every stream addon answers for an IMDb id, and not every one for the
    /// others.
    private static func aiostreamsIDs(of ids: [String: String], as kind: AIOStreamsItemID.Kind,
                                      season: Int? = nil, episode: Int? = nil) -> [(id: String, label: String)] {
        providerOrder.compactMap { provider -> (id: String, label: String)? in
            guard let value = ids[provider],
                  let id = AIOStreamsItemID.make(kind, provider: provider, value: value,
                                                 season: season, episode: episode) else { return nil }
            return (id, providerLabel(provider) + " " + value)
        }
    }

    /// A result as the line about a title not found names it: "“Dune” (2021)".
    private static func described(_ item: MediaItem) -> String {
        "“\(item.name)”" + (item.productionYear.map { " (\($0))" } ?? "")
    }

    // MARK: - Plumbing

    private var deviceID: String {
        if let existing = defaults.string(forKey: deviceKey) { return existing }
        let value = UUID().uuidString
        defaults.set(value, forKey: deviceKey)
        return value
    }

    /// The client for a server, in the software's own terms: Silo its own
    /// way, Jellyfin and Emby through the API they share.
    // MARK: - Each server's own Library

    /// The servers whose Library can be shown the way their own app shows it,
    /// in the order they were added.
    var serverLibraryProfiles: [MediaServerProfile] {
        // Every kind Lineup connects to has one: Jellyfin, Emby and Silo.
        profiles
    }

    /// One server's own Library, to browse.
    func serverLibraryBrowser(for profile: MediaServerProfile) -> (any ServerLibraryBrowsing)? {
        guard profiles.contains(where: { $0.id == profile.id }) else { return nil }
        return (try? client(for: profile)) as? any ServerLibraryBrowsing
    }

    /// One server's own Library: the one already shown if there is one, so
    /// it comes back as it was left, or a new one.
    func serverLibraryModel(for profile: MediaServerProfile) -> ServerLibraryModel? {
        if let kept = serverLibraryModels[profile.id], kept.profile == profile { return kept }
        guard let browser = serverLibraryBrowser(for: profile) else { return nil }
        let made = ServerLibraryModel(profile: profile, browser: browser, defaults: defaults)
        serverLibraryModels[profile.id] = made
        return made
    }

    /// Which Library the tab shows: Lineup's own, or one server's.
    nonisolated static let serverLibraryKey = "Lineup.serverLibrary.v1"

    /// A Silo server's own client, for what only Silo offers.
    func siloClient(for profile: MediaServerProfile) -> SiloClient? {
        guard profiles.contains(where: { $0.id == profile.id }) else { return nil }
        return (try? client(for: profile)) as? SiloClient
    }

    /// The Silo server a title is from, when it is from one.
    func siloServer(of item: MediaItem) -> (profile: MediaServerProfile, client: SiloClient)? {
        guard let profile = profile(for: item), let client = siloClient(for: profile) else { return nil }
        return (profile, client)
    }

    /// A Silo server's Home, For You and Calendar: the one already shown if
    /// there is one, or a new one. Nil for any other kind of server.
    func siloPagesModel(for profile: MediaServerProfile) -> SiloPagesModel? {
        if let kept = siloPagesModels[profile.id], kept.profile == profile { return kept }
        guard let client = siloClient(for: profile) else { return nil }
        let made = SiloPagesModel(profile: profile, client: client)
        siloPagesModels[profile.id] = made
        return made
    }

    private func client(for profile: MediaServerProfile) throws -> any MediaServerClient {
        if let made = clients[profile.id] { return made }
        if let serverClientFactory {
            let made = try serverClientFactory(profile)
            clients[profile.id] = made
            return made
        }
        guard let token = MediaKeychainStore.token(profileID: profile.id) else {
            throw JellyfinError.authenticationFailed
        }
        let made: any MediaServerClient
        switch profile.brand {
        case .silo:
            guard let data = token.data(using: .utf8), let credential = try? JSONDecoder().decode(SiloCredential.self, from: data) else {
                throw MediaIntegrationError.disconnected
            }
            made = try SiloClient(address: profile.serverURL, credential: credential, profileID: profile.siloProfileID,
                deviceID: deviceID, persist: { [weak self] value in
                    await MainActor.run { [weak self] in
                        guard let self, self.contains(profile), let data = try? JSONEncoder().encode(value),
                              let secret = String(data: data, encoding: .utf8) else { return }
                        do { try MediaKeychainStore.save(token: secret, profileID: profile.id) }
                        catch { self.errorMessage = "Silo refreshed your sign-in, but it could not be saved. Reconnect before closing the app." }
                    }
                })
        case .jellyfin, .emby:
            made = try JellyfinClient(serverURL: profile.serverURL, accessToken: token, deviceID: deviceID,
                                      software: profile.brand, userID: profile.userID)
        }
        clients[profile.id] = made
        return made
    }

    /// The server an item came from. An item that carries none was made here
    /// rather than handed over by a server, or saved before items carried one,
    /// and the first server answers for it.
    private func serverID(of item: MediaItem) -> UUID? {
        item.serverID ?? profiles.first?.id
    }

    private func profile(for item: MediaItem) -> MediaServerProfile? {
        guard let id = serverID(of: item) else { return nil }
        return profiles.first { $0.id == id }
    }

    /// Whether a server is still one of the Library's: a load can outlive
    /// the server it was for.
    private func contains(_ profile: MediaServerProfile) -> Bool {
        profiles.contains(profile)
    }

    /// Change one server's state, and only while it is still connected: a
    /// load that finishes after its server was removed has nowhere to land.
    private func update(_ profile: MediaServerProfile, _ change: (inout MediaServerState) -> Void) {
        guard contains(profile) else { return }
        var state = servers[profile.id] ?? MediaServerState()
        change(&state)
        servers[profile.id] = state
    }

    /// One addon on one server, and the catalogs it offers that are not
    /// switched on yet.
    struct AddonCatalogGroup: Identifiable, Hashable, Sendable {
        let serverID: UUID
        let addonID: String
        let name: String
        let catalogs: [NullfinCatalog]
        var id: String { serverID.uuidString + "|" + addonID }
    }

    nonisolated private static func mdbListShelf(_ list: MDBListCatalog,
                                                 items: [MediaItem]) -> MediaCatalog {
        let root = MediaItem(id: list.shelfID, name: list.name, type: "Folder",
            overview: "MDBList catalog", productionYear: nil,
            primaryImageAspectRatio: nil, childCount: items.count)
        return MediaCatalog(root: root, items: items)
    }

    nonisolated static func isMDBListShelfID(_ id: String) -> Bool {
        id.hasPrefix("mdblist:")
    }

    private func savedMDBListShelves() -> [String: [Int]] {
        guard let data = defaults.data(forKey: mdbListShelvesKey),
              let value = try? JSONDecoder().decode([String: [Int]].self, from: data) else { return [:] }
        return value
    }

    private func savedMDBListShelfIDs() -> [Int] {
        savedMDBListShelves()[Self.libraryWide] ?? []
    }

    private func saveMDBListShelfIDs(_ ids: [Int]) {
        if ids.isEmpty { defaults.removeObject(forKey: mdbListShelvesKey) }
        else { defaults.set(try? JSONEncoder().encode([Self.libraryWide: ids]), forKey: mdbListShelvesKey) }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    private func selectedShelfRoots(from roots: [MediaItem], profileID: UUID,
                                    starting: [MediaItem] = []) -> [MediaItem] {
        let selections = savedShelves()
        guard let saved = selections[profileID.uuidString] else {
            // A server adds no shelves of its own: the Library opens on its
            // own rows, and the viewer adds a server's from Add Shelf. An
            // empty choice is kept as a choice, so it is never filled in.
            // The exception is a server whose libraries are themselves the
            // viewer's arrangement (`starting`): it brings them, once, and
            // from then on they are the viewer's to change.
            let first = Array(starting.prefix(Self.startingShelfLimit))
            saveShelfIDs(first.map(\.id), profileID: profileID)
            if !first.isEmpty {
                // Never mistaken for the old automatic picks below.
                var retired = Set(defaults.stringArray(forKey: Self.autoShelvesRetiredKey) ?? [])
                retired.insert(profileID.uuidString)
                defaults.set(retired.sorted(), forKey: Self.autoShelvesRetiredKey)
            }
            return first
        }
        // Once: shelves that are still exactly what was once picked for a
        // server on its own -- its trending libraries, or its first two --
        // were never the viewer's choice, and go.
        var retired = Set(defaults.stringArray(forKey: Self.autoShelvesRetiredKey) ?? [])
        if !retired.contains(profileID.uuidString), !saved.isEmpty {
            retired.insert(profileID.uuidString)
            defaults.set(retired.sorted(), forKey: Self.autoShelvesRetiredKey)
            if saved == Self.formerAutomaticShelfIDs(in: roots) {
                saveShelfIDs([], profileID: profileID)
                return []
            }
        }
        return saved.compactMap { id in roots.first { $0.id == id } }
    }

    private static let autoShelvesRetiredKey = "Lineup.automaticServerShelvesRetired.v1"
    /// How many of a new AIOStreams server's libraries it starts with.
    static let startingShelfLimit = 12

    /// What used to be chosen for a server when nobody had chosen.
    nonisolated static func formerAutomaticShelfIDs(in roots: [MediaItem]) -> [String] {
        let movie = roots.first { root in
            let name = root.name.lowercased()
            return name.contains("trending") && name.contains("movie")
        }
        let series = roots.first { root in
            let name = root.name.lowercased()
            return name.contains("trending") && (name.contains("series") || name.contains("show") || name.contains("tv"))
        }
        let picked = [movie, series].compactMap { $0 }
        return (picked.isEmpty ? Array(roots.prefix(2)) : picked).map(\.id)
    }

    private func savedShelves() -> [String: [String]] {
        guard let data = defaults.data(forKey: shelvesKey),
              let value = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return value
    }

    /// A server's shelves are saved by its own ids for them.
    private func saveShelfIDs(for profile: MediaServerProfile) {
        // These calls follow an explicit Add/Remove Shelf action. A real
        // choice must never later be mistaken for the retired automatic list.
        var retired = Set(defaults.stringArray(forKey: Self.autoShelvesRetiredKey) ?? [])
        retired.insert(profile.id.uuidString)
        defaults.set(retired.sorted(), forKey: Self.autoShelvesRetiredKey)
        saveShelfIDs(state(of: profile).catalogs.map(\.root.id), profileID: profile.id)
    }

    private func saveShelfIDs(_ ids: [String], profileID: UUID) {
        var value = savedShelves()
        value[profileID.uuidString] = ids
        defaults.set(try? JSONEncoder().encode(value), forKey: shelvesKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    private func savedHeroCatalogs() -> [String: String] {
        guard let data = defaults.data(forKey: heroCatalogKey),
              let value = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return value
    }

    private func saveHeroCatalogID(_ id: String?) {
        if let id { defaults.set(try? JSONEncoder().encode([Self.libraryWide: id]), forKey: heroCatalogKey) }
        else { defaults.removeObject(forKey: heroCatalogKey) }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// The server that was "active" before every server was used at once, or
    /// the first server when that one is gone.
    private func formerActiveServer() -> UUID? {
        let saved = defaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
        return profiles.first { $0.id == saved }?.id ?? profiles.first?.id
    }

    /// The hero shelf and the MDBList shelves used to be chosen per server,
    /// and only the active server's applied. They are the whole Library's now:
    /// the active server's hero carries over, and every list any server had.
    /// Written straight back, so the answer cannot shift as servers come and go.
    private func migrateLibraryChoices() {
        let lists = savedMDBListShelves()
        if lists[Self.libraryWide] == nil, !lists.isEmpty {
            let order = [formerActiveServer()].compactMap { $0 } + profiles.map(\.id)
            var ids: [Int] = []
            for server in order {
                for id in lists[server.uuidString] ?? [] where !ids.contains(id) { ids.append(id) }
            }
            if ids.isEmpty { defaults.removeObject(forKey: mdbListShelvesKey) }
            else { defaults.set(try? JSONEncoder().encode([Self.libraryWide: ids]), forKey: mdbListShelvesKey) }
        }
        let heroes = savedHeroCatalogs()
        if heroes[Self.libraryWide] == nil, !heroes.isEmpty {
            if let server = formerActiveServer(), let old = heroes[server.uuidString] {
                let id = Self.isMDBListShelfID(old) ? old : server.uuidString + "|" + old
                defaults.set(try? JSONEncoder().encode([Self.libraryWide: id]), forKey: heroCatalogKey)
            } else {
                defaults.removeObject(forKey: heroCatalogKey)
            }
        }
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(savedProfiles), forKey: profilesKey)
        // Still written for builds from before every server was used at once,
        // which read it to choose the one server they show.
        defaults.set(profiles.first?.id.uuidString, forKey: activeKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    func restoreCloudSettings() async {
        await restoreCachedLibrary()
        isMDBListConnected = MDBListKeychainStore.apiKey() != nil
        guard let data = defaults.data(forKey: profilesKey),
              let saved = MediaServerProfile.saved(from: data) else { return }
        let known = Set(profiles.map(\.id))
        let kept = Set(saved.map(\.id))
        for gone in profiles where !kept.contains(gone.id) {
            servers[gone.id] = nil
            clients[gone.id] = nil
        }
        savedProfiles = saved
        updateActiveAccounts()
        let arriving = profiles.filter { !known.contains($0.id) }
        for profile in arriving {
            let snapshot = await Task.detached(priority: .userInitiated) { () -> LibrarySnapshot? in
                guard let data = try? Data(contentsOf: Self.snapshotURL(profileID: profile.id)) else { return nil }
                return try? JSONDecoder().decode(LibrarySnapshot.self, from: data).scoped(to: profile)
            }.value
            if let snapshot { installLibrarySnapshot(snapshot, for: profile, adoptingLists: false) }
        }
        migrateLibraryChoices()
        selectedHeroCatalogID = savedHeroCatalogs()[Self.libraryWide]
        shelfOrder = defaults.stringArray(forKey: shelfOrderKey) ?? []
        shelfNames = defaults.dictionary(forKey: shelfNamesKey) as? [String: String] ?? [:]
        hiddenTrendingRows = Set(defaults.stringArray(forKey: trendingHiddenKey) ?? [])
        if heroListCatalog?.id != selectedHeroCatalogID { refreshHeroList() }
        if !arriving.isEmpty { await reload(servers: arriving) }
    }

    /// After a setup from the phone, once its choices are taken: everything
    /// the Library saved read again, as it is at launch, then every server
    /// loaded, the TV's own as well -- one it already had may have come with
    /// a new sign-in, and its old connection would go on using the old one.
    /// This is the Library's one load: opening the Library meanwhile waits on
    /// it rather than starting a second.
    func reloadAfterSetup() async {
        if let running = libraryLoad { await running.value }
        await restoreCachedLibrary()
        isMDBListConnected = MDBListKeychainStore.apiKey() != nil
        showsStreamingServices = !defaults.bool(forKey: streamingHiddenKey)
        showsCollectionsRow = !defaults.bool(forKey: collectionsRowHiddenKey)
        hiddenLibraryShelves = Set(defaults.stringArray(forKey: hiddenLibraryShelvesKey) ?? [])
        if !showsCollectionsRow { hiddenLibraryShelves.insert(LibraryShelfOrder.collections) }
        hideUnavailablePlaylistTitles = defaults.bool(forKey: hideUnavailablePlaylistTitlesKey)
        hiddenTrendingRows = Set(defaults.stringArray(forKey: trendingHiddenKey) ?? [])
        shelfOrder = defaults.stringArray(forKey: shelfOrderKey) ?? []
        shelfNames = defaults.dictionary(forKey: shelfNamesKey) as? [String: String] ?? [:]
        guard let data = defaults.data(forKey: profilesKey),
              let saved = MediaServerProfile.saved(from: data) else { return }
        let known = Set(profiles.map(\.id))
        let kept = Set(saved.map(\.id))
        for gone in profiles where !kept.contains(gone.id) { servers[gone.id] = nil }
        // Each connection holds the sign-in it was made with.
        clients = [:]
        // From here to the load's start nothing waits, so no view can start
        // a load of its own in between.
        savedProfiles = saved
        updateActiveAccounts()
        migrateLibraryChoices()
        selectedHeroCatalogID = savedHeroCatalogs()[Self.libraryWide]
        let arriving = profiles.filter { !known.contains($0.id) }
        let load = Task { [weak self] in
            guard let self else { return }
            for profile in arriving {
                let snapshot = await Task.detached(priority: .userInitiated) { () -> LibrarySnapshot? in
                    guard let data = try? Data(contentsOf: Self.snapshotURL(profileID: profile.id)) else { return nil }
                    return try? JSONDecoder().decode(LibrarySnapshot.self, from: data).scoped(to: profile)
                }.value
                if let snapshot { self.installLibrarySnapshot(snapshot, for: profile, adoptingLists: false) }
            }
            if self.heroListCatalog?.id != self.selectedHeroCatalogID { self.refreshHeroList() }
            await self.reload()
        }
        libraryLoad = load
        await load.value
        if libraryLoad == load { libraryLoad = nil }
    }
}

/// Whether opening the Media Servers tab should start a load for a server.
///
/// Four pieces of state decide it, and getting the combination wrong is not a
/// crash -- it is a tab that shows a spinner forever, or one that reloads the
/// whole library every time it is looked at. Both have happened, so the rule
/// lives somewhere a test can reach rather than inside the view.
enum MediaShelfLoad {
    static func shouldStart(profile: UUID, loaded: UUID?, alreadyRunning: Bool,
                            lastAttemptFailed: Bool) -> Bool {
        if alreadyRunning { return false }
        // A different provider than the one on screen always loads, whatever
        // happened to the last one.
        if loaded != profile { return true }
        // Same provider, already loaded: only worth doing again if the last
        // attempt did not finish. This is the retry, and it is why a viewer who
        // was on another network when the tab first opened gets their library
        // by returning to it rather than by relaunching the app.
        return lastAttemptFailed
    }
}

// MARK: - Streaming Services

extension MediaLibrary {
    var trackingSummary: String {
        switch (localTrackingEnabled, mdbListTrackingEnabled) {
        case (true, true): "Local + MDBList"
        case (true, false): "Local"
        case (false, true): "MDBList"
        case (false, false): "Off"
        }
    }
    /// The row's own shelf root: "See All" on it opens every service.
    static let streamingRow = MediaItem(id: StreamingService.rowID, name: StreamingService.rowTitle,
                                        type: "StreamingServices", overview: nil, productionYear: nil,
                                        primaryImageAspectRatio: nil, childCount: nil)

    /// The Streaming Services row: a poster for each service with anything on
    /// that the viewer can play, in the row's own order. Nil while it is
    /// hidden, or before there is anything to show.
    var streamingShelf: MediaCatalog? {
        guard showsStreamingServices else { return nil }
        let key = streamingMemoKey
        if let memo = streamingShelfMemo, memo.key == key { return memo.shelf }
        let items = StreamingService.all.compactMap { service -> MediaItem? in
            let titles = streamingTitles(for: service)
            return titles.isEmpty ? nil : service.item(titles: titles.count)
        }
        let shelf = items.isEmpty ? nil : MediaCatalog(root: Self.streamingRow, items: items)
        streamingShelfMemo = (key, shelf)
        return shelf
    }

    /// The trending rows the Library shows, in their order, each with the
    /// titles the connected sources can play.
    var trendingShelves: [MediaCatalog] {
        let playlistKey = (hideUnavailablePlaylistTitles && hasCheckableSources)
            ? "1:\(playlistCatalogRevision)"
            : "0"
        let key = streamingMemoKey + "|" + hiddenTrendingRows.sorted().joined(separator: ",") + "|" + playlistKey
        if let memo = trendingShelvesMemo, memo.key == key { return memo.shelves }
        let sources = recordSources
        let charts = showsCatalogRows
        let shelves = LibraryTrendingRow.all.compactMap { row -> MediaCatalog? in
            guard !hiddenTrendingRows.contains(row.id) else { return nil }
            var items = (trendingTitles[row.id] ?? []).filter { item in item.serverID.map { sources.contains($0) } ?? false }
            if items.isEmpty, charts { items = catalogTrending[row.id] ?? [] }
            if hideUnavailablePlaylistTitles, hasCheckableSources {
                items = items.filter { shouldShowInLibrary($0) }
            }
            return items.isEmpty ? nil : MediaCatalog(root: row.root, items: items)
        }
        trendingShelvesMemo = (key, shelves)
        return shelves
    }

    /// The rows the Library comes with, in their default order: what is
    /// trending, then the streaming services.
    var builtInShelves: [MediaCatalog] { trendingShelves + (streamingShelf.map { [$0] } ?? []) }

    /// The built-in rows the viewer has taken away, for Add Shelf to offer.
    var hiddenBuiltInRows: [BuiltInRow] {
        var rows = LibraryTrendingRow.all.filter { hiddenTrendingRows.contains($0.id) }
            .map { BuiltInRow(id: $0.id, title: $0.title, detail: "What is trending now that you can play") }
        if !showsStreamingServices {
            rows.append(BuiltInRow(id: StreamingService.rowID, title: StreamingService.rowTitle,
                                   detail: "What each service has on that you can play"))
        }
        #if !os(tvOS)
        if !showsCollectionsRow {
            rows.append(BuiltInRow(id: LibraryShelfOrder.collections, title: "Collections",
                                   detail: "Your own collections, and your servers'"))
        }
        if !providerVODAccounts.isEmpty && isShelfHidden(Self.vodRowID) {
            rows.append(BuiltInRow(id: Self.vodRowID, title: "VOD",
                                   detail: "Films and shows from your IPTV provider"))
        }
        #endif
        if isShelfHidden(LibraryShelfOrder.continueWatching) {
            rows.append(BuiltInRow(id: LibraryShelfOrder.continueWatching, title: "Continue Watching",
                                   detail: "Pick up where you left off"))
        }
        if isShelfHidden(LibraryShelfOrder.upNext) {
            rows.append(BuiltInRow(id: LibraryShelfOrder.upNext, title: "Up Next",
                                   detail: "The next episode of shows you are watching"))
        }
        if isShelfHidden(LibraryShelfOrder.watchlist) {
            rows.append(BuiltInRow(id: LibraryShelfOrder.watchlist, title: "Watchlist",
                                   detail: "Titles saved to watch later"))
        }
        if isShelfHidden(LibraryShelfOrder.favorites) {
            rows.append(BuiltInRow(id: LibraryShelfOrder.favorites, title: "Favorites",
                                   detail: "Movies and shows you favorited"))
        }
        if isShelfHidden(LibraryShelfOrder.favoriteEpisodes) {
            rows.append(BuiltInRow(id: LibraryShelfOrder.favoriteEpisodes, title: "Favorite Episodes",
                                   detail: "Episodes you favorited"))
        }
        return rows
    }

    struct BuiltInRow: Identifiable, Hashable {
        let id: String
        let title: String
        let detail: String
    }

    /// Whether any Library shelf (VOD, Continue Watching, Collections, Trending,
    /// server shelves, etc.) has been hidden by the viewer.
    func isShelfHidden(_ id: String) -> Bool {
        if id == LibraryShelfOrder.collections {
            return !showsCollectionsRow || hiddenLibraryShelves.contains(id)
        }
        if id == StreamingService.rowID {
            return !showsStreamingServices || hiddenLibraryShelves.contains(id)
        }
        if LibraryTrendingRow.all.contains(where: { $0.id == id }) {
            return hiddenTrendingRows.contains(id) || hiddenLibraryShelves.contains(id)
        }
        return hiddenLibraryShelves.contains(id)
    }

    /// Hides or shows any Library shelf by ID and syncs the choice across devices.
    func setShelfHidden(_ id: String, _ hidden: Bool) {
        if hidden {
            hiddenLibraryShelves.insert(id)
        } else {
            hiddenLibraryShelves.remove(id)
        }
        if hiddenLibraryShelves.isEmpty {
            defaults.removeObject(forKey: hiddenLibraryShelvesKey)
        } else {
            defaults.set(hiddenLibraryShelves.sorted(), forKey: hiddenLibraryShelvesKey)
        }
        if id == LibraryShelfOrder.collections {
            showsCollectionsRow = !hidden
            if hidden { defaults.set(true, forKey: collectionsRowHiddenKey) }
            else { defaults.removeObject(forKey: collectionsRowHiddenKey) }
        }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// Puts a built-in row back, or takes it away.
    func setShowsBuiltInRow(_ id: String, _ shown: Bool) {
        if id == StreamingService.rowID {
            setShowsStreamingServices(shown)
            setShelfHidden(id, !shown)
        } else if id == LibraryShelfOrder.collections {
            setShowsCollectionsRow(shown)
        } else if LibraryTrendingRow.all.contains(where: { $0.id == id }) {
            setShowsTrendingRow(id, shown)
            setShelfHidden(id, !shown)
        } else {
            setShelfHidden(id, !shown)
        }
    }

    func setShowsCollectionsRow(_ shown: Bool) {
        showsCollectionsRow = shown
        if shown {
            hiddenLibraryShelves.remove(LibraryShelfOrder.collections)
            defaults.removeObject(forKey: collectionsRowHiddenKey)
        } else {
            hiddenLibraryShelves.insert(LibraryShelfOrder.collections)
            defaults.set(true, forKey: collectionsRowHiddenKey)
        }
        if hiddenLibraryShelves.isEmpty {
            defaults.removeObject(forKey: hiddenLibraryShelvesKey)
        } else {
            defaults.set(hiddenLibraryShelves.sorted(), forKey: hiddenLibraryShelvesKey)
        }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    func setShowsTrendingRow(_ id: String, _ shown: Bool) {
        if shown { hiddenTrendingRows.remove(id) } else { hiddenTrendingRows.insert(id) }
        defaults.set(hiddenTrendingRows.sorted(), forKey: trendingHiddenKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
        if shown { refreshStreamingServicesIfNeeded() }
    }

    /// What one service has on that the connected sources can play.
    func streamingTitles(for service: StreamingService) -> StreamingServiceTitles {
        let key = streamingMemoKey
        if streamingTitlesMemo.key != key { streamingTitlesMemo = (key, [:]) }
        if let held = streamingTitlesMemo.titles[service.id] { return held }
        var held = streamingServices[service.id]?.held(by: recordSources) ?? StreamingServiceTitles()
        if held.isEmpty, showsCatalogRows, let charts = catalogServices[service.id] { held = charts }
        streamingTitlesMemo.titles[service.id] = held
        return held
    }

    /// What the row's memos depend on: the titles, and the sources connected.
    /// Also what a service's screen keys its own ordering by.
    var streamingMemoKey: String {
        "\(streamingVersion)|\(showsCatalogRows)|" + recordSources.map(\.uuidString).sorted().joined(separator: ",")
    }

    /// When the row was last built, for the line that says how fresh it is.
    var streamingUpdatedAt: Date? { streamingBuiltAt }

    func setShowsStreamingServices(_ shown: Bool) {
        showsStreamingServices = shown
        if shown {
            defaults.removeObject(forKey: streamingHiddenKey)
            refreshStreamingServicesIfNeeded()
        } else {
            defaults.set(true, forKey: streamingHiddenKey)
        }
    }

    /// Builds the row again when it was last built on another day, or from
    /// other sources. The lists' curators refresh them daily, so once a day
    /// is as fresh as they are; a forced build is the viewer's Refresh.
    ///
    /// None of it holds anything up. It starts after the Library's own
    /// shelves have loaded, waits a moment more so their posters are fetched
    /// first, and does its matching off the main thread.
    func refreshStreamingServicesIfNeeded(force: Bool = false) {
        refreshCatalogRowsIfNeeded()
        let wanted = showsStreamingServices || LibraryTrendingRow.all.contains { !hiddenTrendingRows.contains($0.id) }
        guard wanted, streamingLoad == nil else { return }
        let sources = recordSources.map(\.uuidString).sorted()
        guard !sources.isEmpty else { return }
        streamingLoad = Task(priority: .utility) { [weak self] in
            await self?.refreshStreaming(force: force, sources: sources)
            self?.streamingLoad = nil
        }
    }

    private func refreshStreaming(force: Bool, sources: [String]) async {
        // Whatever the device kept from last time is in place first: it may
        // already be today's.
        await adoptRestoredStreaming()
        if !force {
            if let built = streamingBuiltAt, Calendar.current.isDateInToday(built),
               sources == streamingSources, Self.holdsTitles(streamingServices, trendingTitles) { return }
            if let failed = streamingFailedAt, Date().timeIntervalSince(failed) < 15 * 60 { return }
            // With nothing yet to show, there are no posters to let go first.
            if !streamingServices.isEmpty || !trendingTitles.isEmpty {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        await buildStreamingServices(sources: sources)
    }

    /// Every service's lists, each entry looked for among what the viewer can
    /// play: the servers' own titles first, then the IPTV provider's films and
    /// shows, then whatever an AIOStreams server answers for by the title's
    /// ids. An entry found nowhere is left off, so every poster plays.
    private func buildStreamingServices(sources: [String]) async {
        let paths = Array(Set(StreamingService.all.flatMap { $0.lists.map(\.path) }
                              + LibraryTrendingRow.all.flatMap(\.lists))).sorted()
        let lists = await Self.fetchStreamingLists(paths)
        guard !Task.isCancelled else { return }
        guard !lists.isEmpty else { streamingFailedAt = Date(); return }

        func listEntries(_ service: StreamingService, _ kind: StreamingTitle.Kind,
                         _ chart: StreamingTitle.Chart) -> [MDBListCatalogItem] {
            guard let list = service.lists.first(where: { $0.kind == kind && $0.chart == chart }),
                  let entries = lists[list.path] else { return [] }
            return StreamingCatalogBuilder.entries(of: entries, chart: chart, kind: kind)
        }
        var wanted: [String: MDBListCatalogItem] = [:]
        for service in StreamingService.all {
            for kind in [StreamingTitle.Kind.movie, .show] {
                for chart in [StreamingTitle.Chart.popular, .latest] {
                    for entry in listEntries(service, kind, chart) {
                        let key = StreamingCatalogBuilder.key(of: entry)
                        if wanted[key] == nil { wanted[key] = entry }
                    }
                }
            }
        }
        // Each trending row's chart, from the first of its lists to answer.
        let charts = Dictionary(uniqueKeysWithValues: LibraryTrendingRow.all.compactMap { row in
            row.lists.lazy.compactMap { lists[$0] }.first.map { (row.id, $0) }
        })
        for row in LibraryTrendingRow.all {
            for entry in (charts[row.id] ?? []).prefix(LibraryTrendingRow.depth) {
                let key = StreamingCatalogBuilder.key(of: entry)
                if wanted[key] == nil { wanted[key] = entry }
            }
        }
        let entries = Array(wanted.values)

        let library = await combinedInventory().items
        // Every provider shown, in order: the first that has a title plays it.
        let vods = await providerVOD.catalogs().map { (catalog: $0.catalog, index: $0.index) }
        guard !Task.isCancelled else { return }
        // Off the main thread: thousands of titles are filed and looked up
        // here, and none of it should cost the screen a frame.
        var resolved = await Task.detached(priority: .utility) { () -> [String: MediaItem] in
            let index = MDBListCatalogMatcher.Index(library)
            var found: [String: MediaItem] = [:]
            for entry in entries {
                let key = StreamingCatalogBuilder.key(of: entry)
                if let item = index.match(entry) { found[key] = item.cardOnly; continue }
                let probe = StreamingCatalogBuilder.probe(for: entry)
                for vod in vods {
                    let provider = vod.catalog.profileID
                    if entry.mediaType == "show" {
                        if let show = vod.index.shows(for: probe, in: vod.catalog).first {
                            found[key] = ProviderVOD.item(for: show, provider: provider); break
                        }
                    } else if let film = vod.index.films(for: probe, in: vod.catalog).first {
                        found[key] = ProviderVOD.item(for: film, provider: provider); break
                    }
                }
            }
            return found
        }.value
        let missing = entries.filter { resolved[StreamingCatalogBuilder.key(of: $0)] == nil }
        if !missing.isEmpty {
            for (key, item) in await aiostreamsStreamingTitles(missing) where resolved[key] == nil {
                resolved[key] = item
            }
        }
        guard !Task.isCancelled else { return }

        let found = resolved
        let resolve = { (entry: MDBListCatalogItem) in found[StreamingCatalogBuilder.key(of: entry)] }
        var built: [String: StreamingServiceTitles] = [:]
        for service in StreamingService.all {
            // A service none of whose lists answered keeps what it had.
            guard service.lists.contains(where: { lists[$0.path] != nil }) else {
                if let previous = streamingServices[service.id] { built[service.id] = previous }
                continue
            }
            built[service.id] = StreamingServiceTitles(
                movies: StreamingCatalogBuilder.titles(popular: listEntries(service, .movie, .popular),
                                                       latest: listEntries(service, .movie, .latest),
                                                       resolve: resolve),
                shows: StreamingCatalogBuilder.titles(popular: listEntries(service, .show, .popular),
                                                      latest: listEntries(service, .show, .latest),
                                                      resolve: resolve))
        }
        var trending: [String: [MediaItem]] = [:]
        for row in LibraryTrendingRow.all {
            // A row whose lists did not answer keeps what it had.
            guard let chart = charts[row.id] else {
                if let previous = trendingTitles[row.id] { trending[row.id] = previous }
                continue
            }
            trending[row.id] = LibraryTrendingRow.titles(from: chart, kind: row.kind, resolve: resolve)
        }
        // Nothing playable anywhere is never kept as the day's rows. It was
        // kept the first time, when there was nothing before it: after a
        // fresh install the build ran before the servers had answered, came
        // back empty, and was taken as today's -- no rows, and not built
        // again until tomorrow. Whatever was on hand stays instead, the
        // charts when that is nothing, and the build is tried again shortly.
        if !Self.holdsTitles(built, trending) {
            streamingFailedAt = Date()
            return
        }
        streamingServices = built
        trendingTitles = trending
        streamingBuiltAt = Date()
        streamingSources = sources
        streamingFailedAt = nil
        persistStreamingSnapshot()
    }

    /// Entries none of the libraries hold, asked of each AIOStreams server by
    /// their ids. It keeps no library: it answers for any title its addons
    /// know, which is a title it can find streams for.
    private func aiostreamsStreamingTitles(_ entries: [MDBListCatalogItem]) async -> [String: MediaItem] {
        var found: [String: MediaItem] = [:]
        for profile in profiles {
            guard await serverKind(of: profile) == .aiostreams, let source = try? client(for: profile) else { continue }
            var keyByID: [String: String] = [:]
            var keyByIMDb: [String: String] = [:]
            for entry in entries {
                let key = StreamingCatalogBuilder.key(of: entry)
                guard found[key] == nil else { continue }
                let ids = MediaTitleMatch.providerIDs(of: StreamingCatalogBuilder.probe(for: entry))
                guard let packed = Self.aiostreamsIDs(of: ids, as: entry.mediaType == "show" ? .series : .movie)
                    .first else { continue }
                keyByID[packed.id] = key
                if let imdb = ids["imdb"] { keyByIMDb[entry.mediaType + "|" + imdb] = key }
            }
            let ids = keyByID.keys.sorted()
            let batches = stride(from: 0, to: ids.count, by: 40).map { Array(ids[$0..<min($0 + 40, ids.count)]) }
            let userID = profile.userID
            var answered: [MediaItem] = []
            // A few requests at a time: each id is a lookup on the addons' side.
            for start in stride(from: 0, to: batches.count, by: 3) {
                let wave = batches[start..<min(start + 3, batches.count)]
                answered += await withTaskGroup(of: [MediaItem].self) { group in
                    for batch in wave {
                        group.addTask { (try? await source.items(userID: userID, ids: batch)) ?? [] }
                    }
                    var items: [MediaItem] = []
                    for await part in group { items += part }
                    return items
                }
            }
            for item in answered where item.type == "Movie" || item.type == "Series" {
                let kind = item.type == "Series" ? "show" : "movie"
                let compact = item.id.lowercased().replacingOccurrences(of: "-", with: "")
                let key = keyByID[compact]
                    ?? MediaTitleMatch.providerIDs(of: item)["imdb"].flatMap { keyByIMDb[kind + "|" + $0] }
                if let key, found[key] == nil { found[key] = item.cardOnly.servedBy(profile.id) }
            }
        }
        return found
    }

    /// Each list by its path, a few at a time. A list that does not answer
    /// is simply missing.
    nonisolated private static func fetchStreamingLists(_ paths: [String]) async -> [String: [MDBListCatalogItem]] {
        var lists: [String: [MDBListCatalogItem]] = [:]
        for start in stride(from: 0, to: paths.count, by: 4) {
            let wave = Array(paths[start..<min(start + 4, paths.count)])
            let answers = await withTaskGroup(of: (String, [MDBListCatalogItem]?).self) { group in
                for path in wave {
                    group.addTask { (path, try? await MDBListPublicList.items(path)) }
                }
                var answers: [(String, [MDBListCatalogItem]?)] = []
                for await answer in group { answers.append(answer) }
                return answers
            }
            for (path, items) in answers {
                if let items { lists[path] = items }
            }
        }
        return lists
    }

    nonisolated private static var streamingSnapshotURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-streaming-services.json")
    }

    private func persistStreamingSnapshot() {
        guard let builtAt = streamingBuiltAt else { return }
        let snapshot = StreamingServicesSnapshot(builtAt: builtAt, sources: streamingSources,
                                                 services: streamingServices, trending: trendingTitles)
        let url = Self.streamingSnapshotURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Yesterday's row is on screen as soon as it is read; today's replaces
    /// it when built. Read and decoded off the main thread, so launch never
    /// waits on it.
    func restoreStreamingSnapshot() {
        let url = Self.streamingSnapshotURL
        streamingRestore = Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(StreamingServicesSnapshot.self, from: data)
        }
        Task { [weak self] in await self?.adoptRestoredStreaming() }
    }

    /// Whether a build has any title in it at all.
    nonisolated static func holdsTitles(_ services: [String: StreamingServiceTitles],
                                        _ trending: [String: [MediaItem]]) -> Bool {
        services.values.contains { !$0.isEmpty } || trending.values.contains { !$0.isEmpty }
    }

    /// The snapshot read at launch, taken unless a build has already
    /// replaced it.
    private func adoptRestoredStreaming() async {
        // An empty one is a build that found nothing: earlier versions kept
        // those, and taking one would stand for today's rows.
        guard let restore = streamingRestore, let snapshot = await restore.value,
              streamingBuiltAt == nil, Self.holdsTitles(snapshot.services, snapshot.trending ?? [:]) else { return }
        streamingServices = snapshot.services
        trendingTitles = snapshot.trending ?? [:]
        streamingBuiltAt = snapshot.builtAt
        streamingSources = snapshot.sources
    }
}

// MARK: - The built-in rows before anything plays

extension MediaLibrary {
    /// A chart title no source has yet: its TMDB identity and nothing else.
    /// The card finds its poster through TMDB like any other title.
    static let catalogItemPrefix = "catalog|"

    static func catalogItem(_ entry: MDBListCatalogItem) -> MediaItem? {
        guard let tmdb = entry.tmdbID else { return nil }
        let series = entry.mediaType == "show"
        var ids = ["tmdb": tmdb]
        if let imdb = entry.imdbID { ids["imdb"] = imdb }
        if let tvdb = entry.tvdbID { ids["tvdb"] = tvdb }
        return MediaItem(id: catalogItemPrefix + (series ? "series|" : "movie|") + tmdb, name: entry.title,
                         type: series ? "Series" : "Movie", overview: nil, productionYear: entry.releaseYear,
                         primaryImageAspectRatio: nil, childCount: nil, providerIDs: ids)
    }

    /// A card from the charts rather than from anything that can play it.
    func isCatalogOnly(_ item: MediaItem) -> Bool { item.id.hasPrefix(Self.catalogItemPrefix) }

    /// Whether any media server or the IPTV provider's films and shows are
    /// connected, so a chart title can be looked for somewhere.
    var canPlayAnything: Bool { !recordSources.isEmpty }

    /// The built-in rows stand on the charts alone until the sources can play
    /// from them: with nothing connected, and with a source just added whose
    /// own build has not finished. The television keeps its playable rows only.
    var showsCatalogRows: Bool {
        #if os(iOS)
        let sources = recordSources.map(\.uuidString).sorted()
        return sources.isEmpty || streamingBuiltAt == nil || streamingSources != sources
        #else
        false
        #endif
    }

    /// Reads the charts for the built-in rows when they will be shown and the
    /// last read is more than a few hours old. Needs no source at all.
    func refreshCatalogRowsIfNeeded() {
        guard showsCatalogRows, catalogLoad == nil else { return }
        let wanted = showsStreamingServices || LibraryTrendingRow.all.contains { !hiddenTrendingRows.contains($0.id) }
        guard wanted else { return }
        if let built = catalogBuiltAt, Date().timeIntervalSince(built) < 6 * 3600,
           !catalogTrending.isEmpty || !catalogServices.isEmpty { return }
        catalogLoad = Task(priority: .userInitiated) { [weak self] in
            await self?.buildCatalogRows()
            self?.catalogLoad = nil
        }
    }

    private func buildCatalogRows() async {
        let paths = Array(Set(StreamingService.all.flatMap { $0.lists.map(\.path) }
                              + LibraryTrendingRow.all.flatMap(\.lists))).sorted()
        let lists = await Self.fetchStreamingLists(paths)
        guard !Task.isCancelled, !lists.isEmpty else { return }
        let resolve = { (entry: MDBListCatalogItem) in Self.catalogItem(entry) }
        func entries(_ service: StreamingService, _ kind: StreamingTitle.Kind,
                     _ chart: StreamingTitle.Chart) -> [MDBListCatalogItem] {
            guard let list = service.lists.first(where: { $0.kind == kind && $0.chart == chart }),
                  let found = lists[list.path] else { return [] }
            return StreamingCatalogBuilder.entries(of: found, chart: chart, kind: kind)
        }
        var services = catalogServices
        for service in StreamingService.all where service.lists.contains(where: { lists[$0.path] != nil }) {
            services[service.id] = StreamingServiceTitles(
                movies: StreamingCatalogBuilder.titles(popular: entries(service, .movie, .popular),
                                                       latest: entries(service, .movie, .latest), resolve: resolve),
                shows: StreamingCatalogBuilder.titles(popular: entries(service, .show, .popular),
                                                      latest: entries(service, .show, .latest), resolve: resolve))
        }
        var trending = catalogTrending
        for row in LibraryTrendingRow.all {
            guard let chart = row.lists.lazy.compactMap({ lists[$0] }).first else { continue }
            trending[row.id] = LibraryTrendingRow.titles(from: chart, kind: row.kind, resolve: resolve)
        }
        catalogServices = services
        catalogTrending = trending
        catalogBuiltAt = Date()
        let snapshot = CatalogRowsSnapshot(builtAt: Date(), services: services, trending: trending)
        let url = Self.catalogSnapshotURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private struct CatalogRowsSnapshot: Codable {
        let builtAt: Date
        let services: [String: StreamingServiceTitles]
        let trending: [String: [MediaItem]]
    }

    nonisolated private static var catalogSnapshotURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-library-charts.json")
    }

    /// The charts as last read, so a Library opened with nothing connected
    /// has its rows on its first frame after the first launch.
    func restoreCatalogSnapshot() {
        #if os(iOS)
        let url = Self.catalogSnapshotURL
        let restore = Task.detached(priority: .userInitiated) { () -> CatalogRowsSnapshot? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(CatalogRowsSnapshot.self, from: data)
        }
        Task { [weak self] in
            guard let snapshot = await restore.value, let self, self.catalogBuiltAt == nil else { return }
            self.catalogServices = snapshot.services
            self.catalogTrending = snapshot.trending
            self.catalogBuiltAt = snapshot.builtAt
        }
        #endif
    }
}

// MARK: - The order of the rows

extension MediaLibrary {
    /// One of the Library's rows, as the screen that reorders them lists it.
    struct LibraryRow: Identifiable, Hashable {
        let id: String
        let title: String
        /// Where it comes from: a server's name, or this device.
        let detail: String?
        let symbol: String
        let brand: MediaServerBrand?
        /// The row's own name, whatever the viewer has called it.
        var originalTitle: String? = nil
    }

    /// Every row the Library has on it now, in the viewer's order.
    var libraryRows: [LibraryRow] {
        var rows: [LibraryRow] = []
        #if !os(tvOS)
        if showsCollectionsRow {
            rows.append(LibraryRow(id: LibraryShelfOrder.collections, title: "Collections",
                                   detail: nil, symbol: "folder.fill", brand: nil))
        }
        // The VOD row, moved like any other.
        if !providerVODAccounts.isEmpty {
            rows.append(LibraryRow(id: Self.vodRowID, title: "VOD", detail: nil, symbol: "film.stack", brand: nil))
        }
        #endif
        let watching = continueWatching
        if watching.contains(where: { !Self.isUpNextOnly($0) }) {
            rows.append(LibraryRow(id: LibraryShelfOrder.continueWatching, title: "Continue Watching",
                                   detail: nil, symbol: "play.circle", brand: nil))
        }
        if watching.contains(where: Self.isUpNextOnly) {
            rows.append(LibraryRow(id: LibraryShelfOrder.upNext, title: "Up Next",
                                   detail: nil, symbol: "forward.end", brand: nil))
        }
        rows += trendingShelves.map { shelf in
            LibraryRow(id: shelf.id, title: shelf.title, detail: "Trending now",
                       symbol: "chart.line.uptrend.xyaxis", brand: nil)
        }
        if let streaming = streamingShelf {
            rows.append(LibraryRow(id: streaming.id, title: streaming.title,
                                   detail: "\(streaming.items.count) services", symbol: "play.tv", brand: nil))
        }
        let favorites = favoriteMedia
        if favorites.contains(where: { $0.type != "Episode" }) {
            rows.append(LibraryRow(id: LibraryShelfOrder.favorites, title: "Favorites",
                                   detail: nil, symbol: "heart", brand: nil))
        }
        if favorites.contains(where: { $0.type == "Episode" }) {
            rows.append(LibraryRow(id: LibraryShelfOrder.favoriteEpisodes, title: "Favorite Episodes",
                                   detail: nil, symbol: "heart.text.square", brand: nil))
        }
        for catalog in sourceCatalogs {
            let symbol: String
            if Self.isMDBListShelfID(catalog.id) { symbol = "list.star" }
            else if ProviderItem(id: catalog.root.id) != nil { symbol = "tv" }
            else { symbol = "rectangle.stack" }
            rows.append(LibraryRow(id: catalog.id, title: catalog.title,
                                   detail: serverName(of: catalog.root.serverID)
                                       ?? (Self.isMDBListShelfID(catalog.id) ? "MDBList" : nil),
                                   symbol: symbol, brand: serverBrand(for: catalog)))
        }
        return arrangedShelves(rows, id: \.id).map { row in
            LibraryRow(id: row.id, title: shelfTitle(id: row.id, default: row.title), detail: row.detail,
                       symbol: row.symbol, brand: row.brand, originalTitle: row.title)
        }
    }

    /// A row's name: the viewer's, if they gave it one.
    func shelfTitle(id: String, default title: String) -> String {
        shelfNames[id] ?? title
    }

    func shelfTitle(_ catalog: MediaCatalog) -> String {
        shelfTitle(id: catalog.id, default: catalog.title)
    }

    /// Names a row, or with an empty name gives it its own back.
    func renameShelf(id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { shelfNames[id] = nil } else { shelfNames[id] = String(trimmed.prefix(40)) }
        if shelfNames.isEmpty { defaults.removeObject(forKey: shelfNamesKey) }
        else { defaults.set(shelfNames, forKey: shelfNamesKey) }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// Rows of any kind, in the viewer's order.
    func arrangedShelves<Row>(_ rows: [Row], id: KeyPath<Row, String>) -> [Row] {
        LibraryShelfOrder.arranged(rows, id: { $0[keyPath: id] }, by: shelfOrder)
    }

    /// Keeps the order of the rows as the viewer has just left them.
    func saveShelfOrder(_ shown: [String]) {
        let order = LibraryShelfOrder.saving(shown, over: shelfOrder)
        guard order != shelfOrder else { return }
        shelfOrder = order
        defaults.set(order, forKey: shelfOrderKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    /// Back to the order the rows come in: the device's own rows, the
    /// Streaming Services row, then every shelf in the order it was added.
    func resetShelfOrder() {
        guard !shelfOrder.isEmpty else { return }
        shelfOrder = []
        defaults.removeObject(forKey: shelfOrderKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }
}

// MARK: - The hero from any list

#if os(iOS)
extension MediaLibrary {
    func setHeroMode(_ mode: LibraryHeroMode) {
        guard heroPreferences.mode != mode else { return }
        if mode == .selected, heroPreferences.sources.isEmpty, heroPreferences.mode == .single,
           let id = selectedHeroCatalogID, let catalog = heroCatalog, catalog.id == id {
            heroPreferences.sources = [savedHeroSource().flatMap { $0.id == id ? $0 : nil }
                ?? mixSource(for: catalog)]
        }
        heroPreferences.mode = mode
        saveHeroPreferences()
        if mode == .single { refreshHeroList() }
    }

    func mixSource(for catalog: MediaCatalog) -> LibraryHeroSource {
        if Self.isMDBListShelfID(catalog.id), let listID = Int(catalog.id.dropFirst("mdblist:".count)) {
            return LibraryHeroSource(mdbListID: listID, name: catalog.title)
        }
        return LibraryHeroSource(root: catalog.root, name: shelfTitle(catalog))
    }

    func toggleHeroSource(_ source: LibraryHeroSource) {
        if let index = heroPreferences.sources.firstIndex(where: { $0.id == source.id }) {
            heroPreferences.sources.remove(at: index)
            selectedHeroLists[source.id] = nil
        } else if heroPreferences.sources.count < LibraryHeroPreferences.limit {
            heroPreferences.sources.append(source)
        }
        saveHeroPreferences()
    }

    private func saveHeroPreferences() {
        if let data = try? JSONEncoder().encode(heroPreferences) {
            defaults.set(data, forKey: LibraryHeroPreferences.key)
        }
    }

    func shuffleHero() { heroShuffleSeed = Int.random(in: 0..<Int.max) }

    /// Shelves already have their titles. Only explicitly chosen off-shelf
    /// sources need a request, using the same small page as a single source.
    var heroMixRequest: [String] {
        guard heroPreferences.mode == .selected else { return [] }
        let shelves = Set(sourceCatalogs.map(\.id))
        return [String(heroMixRefresh)] + recordSources.map(\.uuidString).sorted()
            + heroPreferences.sources.map(\.id).filter { !shelves.contains($0) }
    }

    func loadHeroMixSources() async {
        guard heroPreferences.mode == .selected else { return }
        let request = heroMixRequest
        let shelves = Set(sourceCatalogs.map(\.id))
        let owners = recordSources
        for source in heroPreferences.sources where !shelves.contains(source.id) {
            guard !Task.isCancelled, request == heroMixRequest else { return }
            if let id = source.root?.serverID, !owners.contains(id) { continue }
            if let cached = selectedHeroLists[source.id], cached.revision == heroMixRefresh,
               cached.owners == owners { continue }
            let catalog = await heroList(for: source)
            guard !Task.isCancelled, request == heroMixRequest else { return }
            if let catalog { selectedHeroLists[source.id] = (catalog, heroMixRefresh, owners) }
        }
    }

    private var mixedHeroCatalog: MediaCatalog? {
        if let cache = mixedHeroCache, cache.revision == mixedHeroRevision { return cache.catalog }
        let revision = mixedHeroRevision
        let catalog = withObservationTracking {
            let sources: [MediaCatalog]
            if heroPreferences.mode == .shuffle {
                sources = sourceCatalogs + trendingShelves
            } else {
                let shelves = sourceCatalogs
                let connected = recordSources
                sources = heroPreferences.sources.compactMap { source -> MediaCatalog? in
                    if let id = source.root?.serverID, !connected.contains(id) { return nil }
                    if let shelf = shelves.first(where: { $0.id == source.id }) { return shelf }
                    guard let list = selectedHeroLists[source.id]?.catalog else { return nil }
                    if source.mdbListID != nil {
                        guard isMDBListConnected else { return nil }
                        return MediaCatalog(root: list.root, items: list.items.filter {
                            $0.serverID.map(connected.contains) == true
                        })
                    }
                    return list
                }
            }
            let items = MediaHeroCatalogSelection.mix(sources, seed: heroPreferences.mode == .shuffle ? heroShuffleSeed : nil)
            guard !items.isEmpty else { return nil as MediaCatalog? }
            let mode = heroPreferences.mode.rawValue
            let root = MediaItem(id: "lineup:hero:" + mode, name: mode, type: "Folder",
                overview: nil, productionYear: nil, primaryImageAspectRatio: nil, childCount: items.count)
            return MediaCatalog(root: root, items: items)
        } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.mixedHeroRevision &+= 1 }
        }
        mixedHeroCache = (catalog, revision)
        return catalog
    }
}
#endif

extension MediaLibrary {
    /// Features a list that is not a shelf. Its titles are read now; the
    /// hero changes once they are in, and stays as it was if the list has
    /// nothing to feature.
    func selectHeroSource(_ source: LibraryHeroSource) async {
        guard loadingHeroSource == nil else { return }
        loadingHeroSource = source.id
        defer { loadingHeroSource = nil }
        guard let catalog = await heroList(for: source), !catalog.items.isEmpty else {
            errorMessage = "“\(source.name)” has nothing to feature right now."
            return
        }
        heroListCatalog = catalog
        selectedHeroCatalogID = catalog.id
        saveHeroCatalogID(catalog.id)
        if let data = try? JSONEncoder().encode(source) { defaults.set(data, forKey: heroSourceKey) }
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
        persistHeroList()
    }

    /// The hero's own list read again, as the Library is: its titles change
    /// as the list does. What was shown stays up until the new ones are in.
    func refreshHeroList() {
        #if os(iOS)
        guard heroPreferences.mode == .single else { return }
        #endif
        guard heroListRefresh == nil, let source = savedHeroSource(),
              source.id == selectedHeroCatalogID else { return }
        heroListRefresh = Task { [weak self] in
            guard let self else { return }
            if let catalog = await self.heroList(for: source), !catalog.items.isEmpty,
               self.selectedHeroCatalogID == catalog.id {
                self.heroListCatalog = catalog
                self.persistHeroList()
            }
            self.heroListRefresh = nil
        }
    }

    /// A list's titles, the first of them, as a catalog with the id it would
    /// have as a shelf.
    private func heroList(for source: LibraryHeroSource) async -> MediaCatalog? {
        let limit = 20
        if let listID = source.mdbListID {
            guard let apiKey = MDBListKeychainStore.apiKey(),
                  let entries = try? await MDBListClient(apiKey: apiKey).items(in: listID, limit: 60) else { return nil }
            let titles = await combinedInventory().items
            let root = MediaItem(id: source.id, name: source.name, type: "Folder", overview: "MDBList catalog",
                                 productionYear: nil, primaryImageAspectRatio: nil, childCount: nil)
            let matched = MDBListCatalogMatcher.match(entries, to: titles)
            return MediaCatalog(root: root, items: matched.prefix(limit).map(\.cardOnly))
        }
        guard let root = source.root else { return nil }
        if ProviderItem(id: root.id) != nil {
            guard let provider = providerVOD.profile(root.serverID)?.id,
                  let loaded = try? await providerVOD.catalog(provider),
                  let shelf = providerShelf(root.id, catalog: loaded.catalog, index: loaded.index,
                                            provider: provider) else { return nil }
            return MediaCatalog(root: shelf.root, items: Array(shelf.items.prefix(limit)))
        }
        guard let profile = profile(for: root), let server = try? client(for: profile),
              let items = try? await server.items(userID: profile.userID, parent: root,
                                                  sortBy: MediaServerQuery.shelfSort, limit: limit) else { return nil }
        return MediaCatalog(root: root.servedBy(profile.id), items: items.map { $0.servedBy(profile.id).cardOnly })
    }

    private func savedHeroSource() -> LibraryHeroSource? {
        defaults.data(forKey: heroSourceKey).flatMap { try? JSONDecoder().decode(LibraryHeroSource.self, from: $0) }
    }

    /// A shelf chosen for the hero has no list of its own to keep.
    private func forgetHeroList() {
        heroListRefresh?.cancel()
        heroListRefresh = nil
        guard heroListCatalog != nil || defaults.object(forKey: heroSourceKey) != nil else { return }
        heroListCatalog = nil
        defaults.removeObject(forKey: heroSourceKey)
        if defaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
        try? FileManager.default.removeItem(at: Self.heroListURL)
    }

    nonisolated private static var heroListURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lineup-media-hero-list.json")
    }

    private func persistHeroList() {
        guard let catalog = heroListCatalog else { return }
        let url = Self.heroListURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(catalog) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Twenty titles, read at launch so the hero is up in its first frame.
    func restoreHeroList() -> MediaCatalog? {
        guard defaults.object(forKey: heroSourceKey) != nil,
              let data = try? Data(contentsOf: Self.heroListURL) else { return nil }
        return try? JSONDecoder().decode(MediaCatalog.self, from: data)
    }
}

extension MediaLibrary {
    var trackingAccountID: Int? {
        guard let key = trackingKey(),
              let data = defaults.data(forKey: LibraryTrackingPreferences.accountKey),
              let scope = try? JSONDecoder().decode(MDBListTrackingAccount.self, from: data),
              scope.keyDigest == MDBListTrackingAccount.digest(key) else { return nil }
        return scope.userID
    }
    private var activeTrackingCacheKey: String? {
        if localTrackingEnabled { return localPlaybackKey }
        if mdbListTrackingEnabled, let id = trackingAccountID { return LibraryTrackingPreferences.cacheKey(id) }
        return nil
    }
    func setServerTrackingEnabled(_ enabled: Bool) {
        guard serverTrackingEnabled != enabled else { return }
        serverTrackingEnabled = enabled
        defaults.set(enabled, forKey: LibraryTrackingPreferences.serverKey)
        if enabled {
            for profile in profiles { Task { [weak self] in await self?.importServerProgress(for: profile) } }
        } else {
            for id in Array(serverReports.keys) { finishServerReport(id) }
        }
    }

    func setLocalTrackingEnabled(_ enabled: Bool) {
        guard localTrackingEnabled != enabled else { return }
        flushLocalPlayback()
        localTrackingEnabled = enabled
        defaults.set(enabled, forKey: LibraryTrackingPreferences.localKey)
        restoreTrackingBackend()
        configureMDBTracking()
    }
    func setMDBListTrackingEnabled(_ enabled: Bool) {
        guard mdbListTrackingEnabled != enabled else { return }
        flushLocalPlayback()
        mdbListTrackingEnabled = enabled
        defaults.set(enabled, forKey: LibraryTrackingPreferences.mdbKey)
        restoreTrackingBackend()
        configureMDBTracking()
    }
    private func restoreTrackingBackend() {
        trackingImport?.cancel()
        heldPlayback = nil
        playbackGeneration = UUID()
        let saved = activeTrackingCacheKey.flatMap { defaults.unpackedData(forKey: $0) }
            .flatMap { try? JSONDecoder().decode([LocalMediaPlayback].self, from: $0) } ?? []
        localPlayback = saved.map { Self.marked($0) }
        if mdbListTrackingEnabled { importMDBTracking(mdbListTracking.records) }
    }
    private func rememberMDBTrackingAccount(_ account: MDBListAccount, apiKey: String) {
        guard let id = account.userID, id > 0,
              let data = try? JSONEncoder().encode(MDBListTrackingAccount(userID: id,
                  keyDigest: MDBListTrackingAccount.digest(apiKey))) else { return }
        let changed = trackingAccountID != id
        defaults.set(data, forKey: LibraryTrackingPreferences.accountKey)
        if changed {
            trackingImport?.cancel()
            configureMDBTracking()
            if !localTrackingEnabled { restoreTrackingBackend() }
        }
    }
    private func configureMDBTracking() {
        let context = mdbListTrackingEnabled ? trackingAccountID.map {
            "\($0)|" + MDBListTrackingAccount.digest(trackingKey() ?? "")
        } : nil
        if context != trackingContext {
            trackingContext = context
            trackingRevision = UUID()
            trackingRefresh?.cancel(); trackingRefresh = nil
            trackingImport?.cancel()
            remoteMDBPlayback = []; remoteMDBAccount = nil
            for id in Array(mdbPlaybackSessions.keys) {
                mdbPlaybackSessions[id]?.resolving?.cancel()
                if mdbPlaybackSessions[id]?.closed == true { mdbPlaybackSessions[id] = nil; continue }
                mdbPlaybackSessions[id]?.resolving = nil
                mdbPlaybackSessions[id]?.target = nil
                mdbPlaybackSessions[id]?.lastSent = nil
                mdbPlaybackSessions[id]?.pending = nil
            }
        }
        mdbListTracking.configure(accountID: trackingAccountID, apiKey: trackingKey(), enabled: mdbListTrackingEnabled)
        if mdbListTrackingEnabled {
            importMDBTracking(mdbListTracking.records)
            if trackingAccountID == nil { loadMDBListIntegrationIfNeeded() }
            else { mdbListTracking.synchronize() }
        }
    }
    func refreshTracking(force: Bool = false) {
        if SimklTrackingStore.shared.isLinked {
            Task { await SimklTrackingStore.shared.syncNow() }
        }
        guard mdbListTrackingEnabled else { return }
        configureMDBTracking()
        if trackingAccountID == nil { loadMDBListIntegrationIfNeeded() }
        else if force {
            // Commit each active player's latest real sample before a manual
            // sync, even when its ordinary one-minute heartbeat is not due.
            for id in Array(mdbPlaybackSessions.keys) {
                guard let state = mdbPlaybackSessions[id], !state.closed, let sample = state.sample,
                      sample.playing || state.lastSent != nil, sample.duration.isFinite, sample.duration > 0,
                      sample.position.isFinite, sample.position >= 0 else { continue }
                queueMDBPlayback(id, action: sample.playing ? .start : .pause, progress: 100 * sample.position / sample.duration)
            }
            let token = trackingRevision
            let resolutions = mdbPlaybackSessions.values.compactMap(\.resolving)
            trackingRefresh?.cancel()
            trackingRefresh = Task { [weak self] in
                for resolution in resolutions { await resolution.value }
                guard let self, !Task.isCancelled, self.trackingRevision == token, self.mdbListTrackingEnabled else { return }
                self.mdbListTracking.synchronize(force: true)
            }
        } else { mdbListTracking.synchronize() }
    }

    func reportTrackingSample(_ sample: LibraryPlaybackSample, for item: MediaItem, sessionID: UUID) {
        guard siloPlaybackSessions[sessionID]?.isReplanning != true else { return }
        reportToServer(sample, sessionID: sessionID)
        if sample.duration.isFinite, sample.duration > 0, sample.position.isFinite, sample.position >= 0 {
            siloPlaybackSessions[sessionID]?.sample(position: sample.position, paused: !sample.playing)
        }
        guard let profile = serverID(of: item), recordSources.contains(profile),
              var state = mdbPlaybackSessions[sessionID], !state.closed,
              state.item.serverID == profile, Self.samePlaybackItem(state.item, item) else { return }
        let previous = state.sample
        let validClock = sample.duration.isFinite && sample.duration > 0 && sample.position.isFinite && sample.position >= 0
        let sample = validClock ? sample : LibraryPlaybackSample(playing: sample.playing,
            pictureInPicture: sample.pictureInPicture, position: previous?.position ?? 0, duration: previous?.duration ?? 0)
        state.sample = sample
        mdbPlaybackSessions[sessionID] = state
        if sample.duration.isFinite, sample.position.isFinite, sample.duration > 0, sample.position >= 0 {
            trackPlayback(of: item, position: sample.position, duration: sample.duration, sessionID: sessionID)
        }
        if state.presentationEnded, !sample.pictureInPicture {
            finishServerReport(sessionID)
            finishMDBPlayback(sessionID)
            flushLocalPlayback()
            playbackSessions[sessionID] = nil
            endSiloPlayback(sessionID)
            return
        }
        guard mdbListTrackingEnabled, sample.duration > 0, sample.duration.isFinite,
              sample.position.isFinite, sample.position >= 0 else { return }
        let action: MDBListTrackingWrite.Action
        if sample.playing {
            guard previous?.playing != true || state.lastSent == nil || Date().timeIntervalSince(state.lastSent!) >= 60 else { return }
            action = .start
        } else {
            guard previous?.playing == true || (state.lastSent != nil && abs(sample.position - (previous?.position ?? sample.position)) >= 5) else { return }
            action = .pause
        }
        queueMDBPlayback(sessionID, action: action, progress: 100 * sample.position / sample.duration)
    }

    private func finishMDBPlayback(_ id: UUID, completed: Bool = false) {
        guard var state = mdbPlaybackSessions[id] else { return }
        if state.completed { return }
        state.closed = true; state.completed = completed
        mdbPlaybackSessions[id] = state
        let sample = state.sample
        let progress = completed ? 100 : (sample?.duration ?? 0) > 0
            ? 100 * (sample?.position ?? 0) / (sample?.duration ?? 1) : 0
        if SimklTrackingStore.shared.isLinked, !completed, progress >= 80 {
            queueSimklMark(true, for: state.item)
        } else if SimklTrackingStore.shared.isLinked, !completed, progress >= 1 {
            queueSimklScrobble(action: "stop", progress: progress, for: state.item)
        }
        guard mdbListTrackingEnabled, completed || state.lastSent != nil else {
            state.resolving?.cancel(); mdbPlaybackSessions[id] = nil; return
        }
        queueMDBPlayback(id, action: .stop, progress: progress)
    }

    private func queueMDBPlayback(_ id: UUID, action: MDBListTrackingWrite.Action, progress: Double) {
        guard progress.isFinite, trackingAccountID != nil, var state = mdbPlaybackSessions[id] else { return }
        state.pending = (action, min(100, max(0, progress)), Date())
        state.lastSent = Date()
        mdbPlaybackSessions[id] = state
        if state.target != nil { sendPendingMDBPlayback(id); return }
        guard state.resolving == nil else { return }
        let token = trackingRevision, item = state.item
        mdbPlaybackSessions[id]?.resolving = Task { [weak self] in
            guard let self, self.trackingRevision == token, !Task.isCancelled else { return }
            let target = await self.mdbTrackingTarget(for: item)
            guard !Task.isCancelled, self.trackingRevision == token, self.mdbListTrackingEnabled,
                  self.serverID(of: item).map({ self.recordSources.contains($0) }) == true else { return }
            self.mdbPlaybackSessions[id]?.resolving = nil
            guard let target else { self.mdbListTracking.unavailableIdentity(); return }
            self.mdbPlaybackSessions[id]?.target = target
            self.sendPendingMDBPlayback(id)
        }
    }
    private func sendPendingMDBPlayback(_ id: UUID) {
        guard let state = mdbPlaybackSessions[id], let target = state.target, let pending = state.pending else { return }
        guard target.kind != .show else {
            mdbListTracking.unavailableIdentity(); mdbPlaybackSessions[id] = nil; return
        }
        let event = MDBListTrackingWrite(id: UUID(), sessionID: id, target: target, action: pending.0,
                                        progress: pending.1, occurredAt: pending.2)
        mdbListTracking.enqueue(event)
        rememberMDBWrite(event, for: state.item)
        mdbPlaybackSessions[id]?.pending = nil
        if state.closed { mdbPlaybackSessions[id] = nil }
    }
    private func queueMDBMark(_ played: Bool, for item: MediaItem) {
        guard let profileID = serverID(of: item) else { return }
        for id in Array(mdbPlaybackSessions.keys) where mdbPlaybackSessions[id].map({
            $0.item.serverID == profileID && (Self.samePlaybackItem($0.item, item)
                || (item.isSeries && $0.item.seriesID == item.id))
        }) == true {
            mdbPlaybackSessions[id]?.resolving?.cancel(); mdbPlaybackSessions[id] = nil
        }
        guard mdbListTrackingEnabled, trackingAccountID != nil else { return }
        let token = trackingRevision, date = Date()
        Task { [weak self] in
            guard let self, self.trackingRevision == token, self.mdbListTrackingEnabled else { return }
            let target = await self.mdbTrackingTarget(for: item)
            guard token == self.trackingRevision, self.mdbListTrackingEnabled,
                  self.serverID(of: item).map({ self.recordSources.contains($0) }) == true else { return }
            guard let target else { self.mdbListTracking.unavailableIdentity(); return }
            let event = MDBListTrackingWrite(id: UUID(), sessionID: nil, target: target,
                action: played ? .watched : .unwatched, progress: played ? 100 : 0, occurredAt: date)
            self.mdbListTracking.enqueue(event)
            self.rememberMDBWrite(event, for: item)
        }
    }
    private func rememberMDBWrite(_ event: MDBListTrackingWrite, for item: MediaItem) {
        guard let account = trackingAccountID, let profile = serverID(of: item) else { return }
        let key = LibraryTrackingPreferences.cacheKey(account)
        var records = defaults.unpackedData(forKey: key).flatMap { try? JSONDecoder().decode([LocalMediaPlayback].self, from: $0) } ?? []
        let previous = records.first { $0.profileID == profile && Self.samePlaybackItem($0.item, item) }
        records.removeAll { $0.profileID == profile && Self.samePlaybackItem($0.item, item) }
        let sample = event.sessionID.flatMap { mdbPlaybackSessions[$0]?.sample }
        let nativeDuration = [sample?.duration, previous?.nativeDuration].compactMap { $0 }
            .first { $0.isFinite && $0 > 0 }
        let duration = nativeDuration ?? [item.runTimeTicks.map { Double($0) / 10_000_000 }, previous?.duration]
            .compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? 1
        let watched = event.action == .watched || ([.pause, .stop].contains(event.action) && event.progress >= 80)
        records.append(LocalMediaPlayback(profileID: profile, item: item, position: duration * event.progress / 100,
            duration: duration, updatedAt: event.occurredAt, completed: watched,
            explicitlyUnwatched: event.action == .unwatched ? true : nil, nativeDuration: nativeDuration,
            mdbMovieIDs: event.target.kind == .movie ? event.target.ids : nil))
        if let data = Self.encodedPlayback(records) { defaults.set(data, forKey: key) }
        if !localTrackingEnabled {
            if heldPlayback.map({ Self.samePlaybackItem($0.item, item) && $0.profileID == profile }) == true { heldPlayback = nil }
            localPlayback = records
        }
    }

    private func mdbTrackingTarget(for item: MediaItem) async -> MDBListTrackingTarget? {
        guard ["Movie", "Series", "Episode"].contains(item.type) else { return nil }
        if item.type == "Episode" {
            guard let parent = await metadataParent(for: item) else { return nil }
            let identifiedParent = await libraryExternalIdentity(parent, requiring: "tmdb")
            return await metadataResolver.mdbTrackingEpisode(item, parent: identifiedParent, source: episodeDataSource)
        }
        let identified = await libraryExternalIdentity(item)
        let target = MDBListTrackingTarget(kind: item.type == "Movie" ? .movie : .show,
            ids: MDBListTrackingTarget.normalizedIDs(LibraryMetadataIdentity.ids(identified)))
        return target.valid ? target : nil
    }

    private struct TrackingIndex: Sendable {
        let byExternalID: [String: [MediaItem]]
        let previous: [String: LocalMediaPlayback]
    }

    nonisolated private static func makeTrackingIndex(inventory: [MediaItem], provider: ProviderVOD.Catalog?,
                                                       owners: Set<UUID>, saved: Data?) -> TrackingIndex? {
        let cached = saved.flatMap { try? JSONDecoder().decode([LocalMediaPlayback].self, from: $0) } ?? []
        var titles = inventory
        if let provider {
            titles += provider.films.map { ProviderVOD.item(for: $0, provider: provider.profileID) }
            titles += provider.shows.map { ProviderVOD.item(for: $0, provider: provider.profileID) }
        }
        var index: [String: [MediaItem]] = [:]
        for item in titles where item.type == "Movie" || item.type == "Series" {
            guard !Task.isCancelled else { return nil }
            for (provider, id) in MDBListTrackingTarget.normalizedIDs(LibraryMetadataIdentity.ids(item)) {
                index[item.type + "|" + provider + ":" + id, default: []].append(item)
            }
        }
        let inventoryByID = Dictionary(titles.map { ($0.libraryKey, $0) }, uniquingKeysWith: { first, _ in first })
        for value in cached where value.item.type == "Movie" && owners.contains(value.profileID) {
            let item = inventoryByID[value.item.libraryKey] ?? value.item
            guard item.type == "Movie" else { continue }
            let ids = MDBListTrackingTarget.normalizedIDs(value.mdbMovieIDs ?? LibraryMetadataIdentity.ids(value.item))
            let inventoryIDs = LibraryMetadataIdentity.ids(item)
            guard !inventoryIDs.contains(where: { provider, id in
                ids[provider].map { cachedID in cachedID != id } == true
            }) else { continue }
            for (provider, id) in ids {
                index["Movie|" + provider + ":" + id, default: []].append(item)
            }
        }
        let previous = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { $0.updatedAt > $1.updatedAt ? $0 : $1 })
        return TrackingIndex(byExternalID: index, previous: previous)
    }

    private func importMDBTracking(_ records: [MDBListTrackingRecord]) {
        guard mdbListTrackingEnabled, trackingAccountID != nil, mdbListTracking.hasSnapshot else { return }
        trackingImport?.cancel()
        let token = trackingRevision, started = Date(), account = trackingAccountID
        let localMode = localTrackingEnabled
        let saved = account.flatMap { defaults.unpackedData(forKey: LibraryTrackingPreferences.cacheKey($0)) }
        trackingImport = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let inventory: (items: [MediaItem], failure: Error?) = records.isEmpty
                ? ([], nil) : await self.combinedInventory()
            guard inventory.failure == nil, !Task.isCancelled else { return }
            let provider = records.isEmpty ? nil : self.providerVOD.ready?.catalog
            let owners = self.recordSources
            let worker = Task.detached(priority: .utility) {
                Self.makeTrackingIndex(inventory: inventory.items, provider: provider, owners: owners, saved: saved)
            }
            let prepared = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let prepared, !Task.isCancelled else { return }
            var episodeCache: [String: [MediaItem]] = [:]
            var imported: [String: LocalMediaPlayback] = [:]
            for record in records {
                guard !Task.isCancelled else { return }
                var matched: [String: MediaItem] = [:]
                let kind = record.target.kind == .movie ? "Movie" : "Series"
                for (provider, id) in record.target.ids {
                    for item in prepared.byExternalID[kind + "|" + provider + ":" + id] ?? [] { matched[item.libraryKey] = item }
                }
                for item in matched.values {
                    var target = item
                    if record.target.kind == .episode {
                        let episodes: [MediaItem]
                        if let cached = episodeCache[item.libraryKey] { episodes = cached }
                        else {
                            do {
                                if case .series(let id)? = ProviderItem(id: item.id), let provider = self.providerVOD.profile(item.serverID),
                                   let ready = self.providerVOD.ready(provider.id), let show = ready.index.show(seriesID: id, in: ready.catalog) {
                                    episodes = try await self.providerVOD.episodes(of: show, provider: provider.id)
                                        .map { ProviderVOD.item(for: $0, of: show, provider: provider.id) }
                                } else if let profile = self.profile(for: item) {
                                    episodes = try await self.client(for: profile).episodes(userID: profile.userID, seriesID: item.id).map { $0.servedBy(profile.id) }
                                } else { continue }
                            } catch { return } // retain the previous cache on a partial server read
                            episodeCache[item.libraryKey] = episodes
                            self.learnEpisodeOrder(episodes)
                        }
                        guard let episode = episodes.first(where: {
                            Self.matchesMDBEpisode($0, series: item, target: record.target, source: self.episodeDataSource)
                        }) else { continue }
                        target = episode
                    }
                    guard let profile = self.serverID(of: target) else { continue }
                    let previous = prepared.previous[profile.uuidString + "|" + target.id]
                    let observedDuration = previous?.nativeDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                    if record.state == .progress, observedDuration == nil, (target.runTimeTicks ?? 0) <= 0, record.runtime <= 0 {
                        do { target = try await self.details(of: target) }
                        catch { return }
                    }
                    let ownDuration = observedDuration ?? target.runTimeTicks.map { Double($0) / 10_000_000 } ?? 0
                    if record.state == .progress, ownDuration > 0, record.runtime > 0,
                       abs(ownDuration - record.runtime) > max(60, ownDuration * 0.02) {
                        // Do not apply another cut's percentage, or erase the
                        // real resume point this device recorded for its copy.
                        if observedDuration != nil, var previous {
                            previous.item = target
                            if imported[previous.id].map({ $0.updatedAt >= previous.updatedAt }) != true {
                                imported[previous.id] = previous
                            }
                        }
                        continue
                    }
                    let duration = max(1, ownDuration > 0 ? ownDuration : record.runtime)
                    if record.state == .progress, duration <= 1 { continue }
                    let value = LocalMediaPlayback(profileID: profile, item: target,
                        position: record.state == .watched ? duration : duration * record.progress / 100,
                        duration: duration, updatedAt: record.updatedAt, completed: record.state == .watched,
                        isUpNext: record.state == .upNext ? true : nil, nativeDuration: observedDuration,
                        mdbMovieIDs: record.target.kind == .movie ? record.target.ids : nil)
                    if let previous = imported[value.id], previous.updatedAt > value.updatedAt { continue }
                    imported[value.id] = value
                }
            }
            guard !Task.isCancelled, token == self.trackingRevision, account == self.trackingAccountID,
                  self.localTrackingEnabled == localMode, self.mdbListTrackingEnabled,
                  self.mdbListTracking.hasSnapshot, self.mdbListTracking.records == records,
                  self.mdbListTracking.pendingCount == 0 else { return }
            // The API's positive-state buckets cannot express an explicit
            // unwatched choice. Retain that account-scoped evidence until a
            // newer positive account record supersedes it.
            if let account, let data = self.defaults.unpackedData(forKey: LibraryTrackingPreferences.cacheKey(account)),
               let cached = try? JSONDecoder().decode([LocalMediaPlayback].self, from: data) {
                for value in cached where value.explicitlyUnwatched == true && self.recordSources.contains(value.profileID) {
                    if imported[value.id].map({ $0.updatedAt > value.updatedAt }) != true { imported[value.id] = value }
                }
            }
            if localMode {
                // Local records are already merged at read time. Copying them
                // into the account overlay resurrects cleared device history.
                self.remoteMDBPlayback = Array(imported.values)
                self.remoteMDBAccount = account
                if let account, let data = Self.encodedPlayback(self.remoteMDBPlayback) {
                    self.defaults.set(data, forKey: LibraryTrackingPreferences.cacheKey(account))
                }
            } else {
                let active = Set(self.playbackSessions.values.map { $0.item.libraryKey })
                for value in self.localPlayback where value.updatedAt >= started || active.contains(value.item.libraryKey) {
                    imported[value.id] = value
                }
                self.localPlayback = Array(imported.values)
                self.persistLocalPlayback()
            }
        }
    }

    private func queueSimklMark(_ played: Bool, for item: MediaItem) {
        guard SimklTrackingStore.shared.isLinked else { return }
        let date = Date()
        Task { [weak self] in
            guard let self else { return }
            guard let target = await self.mdbTrackingTarget(for: item) else { return }
            await SimklTrackingStore.shared.syncHistory(played: played, target: target, at: date)
        }
    }

    private func queueSimklScrobble(action: String, progress: Double, for item: MediaItem) {
        guard SimklTrackingStore.shared.isLinked, progress.isFinite else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let target = await self.mdbTrackingTarget(for: item) else { return }
            await SimklTrackingStore.shared.scrobble(action: action, target: target, progress: progress)
        }
    }

    private func importSimklTracking(_ records: [MDBListTrackingRecord]) {
        simklImportTask?.cancel()
        guard SimklTrackingStore.shared.isLinked, !records.isEmpty else {
            remoteSimklPlayback = []
            return
        }
        simklImportTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let inventory: (items: [MediaItem], failure: Error?) = await self.combinedInventory()
            guard inventory.failure == nil, !Task.isCancelled else { return }
            let provider = self.providerVOD.ready?.catalog
            let owners = self.recordSources
            let worker = Task.detached(priority: .utility) {
                Self.makeTrackingIndex(inventory: inventory.items, provider: provider, owners: owners, saved: nil)
            }
            let prepared = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let prepared, !Task.isCancelled else { return }

            var episodeCache: [String: [MediaItem]] = [:]
            var imported: [String: LocalMediaPlayback] = [:]
            var latestSeriesWatched: [String: (series: MediaItem, episodes: [MediaItem], lastEpisode: MediaItem, updatedAt: Date)] = [:]

            for record in records {
                guard !Task.isCancelled else { return }
                var matched: [String: MediaItem] = [:]
                let kind = record.target.kind == .movie ? "Movie" : "Series"
                for (provider, id) in record.target.ids {
                    for item in prepared.byExternalID[kind + "|" + provider + ":" + id] ?? [] {
                        matched[item.libraryKey] = item
                    }
                }
                for item in matched.values {
                    var target = item
                    if record.target.kind == .episode {
                        let episodes: [MediaItem]
                        if let cached = episodeCache[item.libraryKey] {
                            episodes = cached
                        } else {
                            do {
                                if case .series(let id)? = ProviderItem(id: item.id),
                                   let provider = self.providerVOD.profile(item.serverID),
                                   let ready = self.providerVOD.ready(provider.id),
                                   let show = ready.index.show(seriesID: id, in: ready.catalog) {
                                    episodes = try await self.providerVOD.episodes(of: show, provider: provider.id)
                                        .map { ProviderVOD.item(for: $0, of: show, provider: provider.id) }
                                } else if let profile = self.profile(for: item) {
                                    episodes = try await self.client(for: profile)
                                        .episodes(userID: profile.userID, seriesID: item.id)
                                        .map { $0.servedBy(profile.id) }
                                } else {
                                    continue
                                }
                            } catch {
                                continue
                            }
                            episodeCache[item.libraryKey] = episodes
                            self.learnEpisodeOrder(episodes)
                        }
                        guard let episode = episodes.first(where: {
                            Self.matchesMDBEpisode($0, series: item, target: record.target, source: self.episodeDataSource)
                        }) else { continue }
                        target = episode

                        if record.state == .watched {
                            if let existing = latestSeriesWatched[item.libraryKey] {
                                if record.updatedAt > existing.updatedAt {
                                    latestSeriesWatched[item.libraryKey] = (item, episodes, episode, record.updatedAt)
                                }
                            } else {
                                latestSeriesWatched[item.libraryKey] = (item, episodes, episode, record.updatedAt)
                            }
                        }
                    }

                    guard let profile = self.serverID(of: target) else { continue }
                    let duration = max(1, target.runTimeTicks.map { Double($0) / 10_000_000 } ?? 1)
                    let value = LocalMediaPlayback(
                        profileID: profile,
                        item: target,
                        position: record.state == .watched ? duration : duration * record.progress / 100,
                        duration: duration,
                        updatedAt: record.updatedAt,
                        completed: record.state == .watched,
                        isUpNext: record.state == .upNext ? true : nil
                    )
                    if let previous = imported[value.id], previous.updatedAt > value.updatedAt { continue }
                    imported[value.id] = value
                }
            }

            // Emit Up Next for the next unwatched episode after each series' latest Simkl watched episode.
            for (_, entry) in latestSeriesWatched {
                let ordered = entry.episodes
                    .filter { ($0.parentIndexNumber ?? 0) > 0 && ($0.indexNumber ?? 0) > 0 }
                    .sorted {
                        let s0 = $0.parentIndexNumber ?? 0, s1 = $1.parentIndexNumber ?? 0
                        if s0 != s1 { return s0 < s1 }
                        return ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0)
                    }
                guard let lastIdx = ordered.firstIndex(where: { $0.id == entry.lastEpisode.id }) else { continue }
                let nextCandidate = ordered[(lastIdx + 1)...].first { candidate in
                    guard let profile = self.serverID(of: candidate) else { return false }
                    let key = profile.uuidString + "|" + candidate.id
                    return imported[key]?.completed != true
                }
                if let nextEp = nextCandidate, let profile = self.serverID(of: nextEp) {
                    let duration = max(1, nextEp.runTimeTicks.map { Double($0) / 10_000_000 } ?? 1)
                    let upNext = LocalMediaPlayback(
                        profileID: profile,
                        item: nextEp,
                        position: 0,
                        duration: duration,
                        updatedAt: entry.updatedAt.addingTimeInterval(1),
                        completed: false,
                        isUpNext: true
                    )
                    if imported[upNext.id] == nil {
                        imported[upNext.id] = upNext
                    }
                }
            }

            guard !Task.isCancelled, SimklTrackingStore.shared.isLinked else { return }
            self.remoteSimklPlayback = Array(imported.values)
        }
    }

    nonisolated static func matchesMDBEpisode(_ episode: MediaItem, series: MediaItem,
                                              target: MDBListTrackingTarget, source: LibraryMetadataSource) -> Bool {
        let ids = MDBListTrackingTarget.normalizedIDs(LibraryMetadataIdentity.ids(episode))
        if target.episodeIDs.contains(where: { ids[$0.key] == $0.value }) { return true }
        if source == .tmdb {
            return episode.parentIndexNumber == target.season && episode.indexNumber == target.episode
                && LibraryMetadataIdentity.ids(series)["tmdb"] == target.ids["tmdb"] && target.ids["tmdb"] != nil
        }
        guard source == .tvdb else { return false }
        return target.tvdbSeason != nil && target.tvdbEpisode != nil && target.tvdbSeries != nil
            && episode.parentIndexNumber == target.tvdbSeason && episode.indexNumber == target.tvdbEpisode
            && LibraryMetadataIdentity.ids(series)["tvdb"] == target.tvdbSeries
    }
}

// MARK: - Progress kept with the server

/// One playback session's account with its Jellyfin, Emby or AIOStreams
/// server: what it has said, and when.
/// One server told of a session: its copy of the title, and the version
/// played when it is the server that played it.
private struct ServerReportTarget: Equatable {
    let profileID: UUID
    let itemID: String
    let mediaSourceID: String?
}

private struct ServerPlaybackReport {
    let owner: UUID
    /// The server that played it, the title's own server, and every other
    /// server that keeps progress and has the same title: each keeps the
    /// viewer's place, so every device and every app on any of them agrees,
    /// whichever server played it.
    var targets: [ServerReportTarget]
    let playSessionID = UUID().uuidString
    var started = false
    var paused = false
    var positionTicks: Int64 = 0
    var durationTicks: Int64 = 0
    var lastSent = Date.distantPast
    var lastStateChange = Date.distantPast
}

extension MediaLibrary {
    /// How often a playing title's position goes to its server.
    static let serverProgressInterval: TimeInterval = 10
    static let serverStateChangeGap: TimeInterval = 3

    /// A household account's progress stays with that account, even when
    /// another connected server can supply a stream for the same title.
    private func canReportProgress(from owner: UUID, to target: UUID) -> Bool {
        owner == target || (!householdAccountIDs.contains(owner) && !householdAccountIDs.contains(target))
    }

    /// A session on a server that keeps progress for its apps. Titles from
    /// the IPTV provider and Silo keep their own and are left out.
    fileprivate func beginServerReport(for item: MediaItem, id: UUID, mediaSourceID: String?,
                                       playedOn: (profileID: UUID, itemID: String)?) {
        guard serverTrackingEnabled, serverReports[id] == nil, let owner = serverID(of: item),
              ["Movie", "Episode", "Video"].contains(item.type) else { return }
        func keepsProgress(_ profileID: UUID) -> MediaServerProfile? {
            guard canReportProgress(from: owner, to: profileID),
                  let profile = profiles.first(where: { $0.id == profileID }),
                  (try? client(for: profile)) is JellyfinClient else { return nil }
            return profile
        }
        var targets: [ServerReportTarget] = []
        if let playedOn, keepsProgress(playedOn.profileID) != nil {
            targets.append(ServerReportTarget(profileID: playedOn.profileID, itemID: playedOn.itemID,
                                              mediaSourceID: mediaSourceID))
        }
        if ProviderItem(id: item.id) == nil, let home = profile(for: item), keepsProgress(home.id) != nil,
           !targets.contains(where: { $0.profileID == home.id }) {
            targets.append(ServerReportTarget(profileID: home.id, itemID: item.id,
                                              mediaSourceID: targets.isEmpty && (playedOn == nil || playedOn?.profileID == home.id) ? mediaSourceID : nil))
        }
        guard !targets.isEmpty else { return }
        serverReports[id] = ServerPlaybackReport(owner: owner, targets: targets)
        // The same title on the other servers, found as its streams were --
        // usually already known -- and told of the session as it is found.
        let others = profiles.filter { profile in
            !targets.contains { $0.profileID == profile.id } && keepsProgress(profile.id) != nil
        }
        guard !others.isEmpty else { return }
        Task { [weak self] in
            for profile in others {
                guard let self else { return }
                var lookup = CounterpartLookup()
                guard let copy = try? await self.counterpart(of: item, on: profile, lookup: &lookup) else { continue }
                self.addServerReportTarget(ServerReportTarget(profileID: profile.id, itemID: copy.id,
                                                              mediaSourceID: nil), to: id)
            }
        }
    }

    /// A server found to have the title after the session began: told it
    /// started, if it has, from where it is now.
    private func addServerReportTarget(_ target: ServerReportTarget, to sessionID: UUID) {
        guard var report = serverReports[sessionID], !report.targets.contains(target) else { return }
        report.targets.append(target)
        serverReports[sessionID] = report
        guard report.started else { return }
        deliver(report, to: [target], event: nil, ticks: report.positionTicks) { try await $0.reportPlaybackStarted($1) }
    }

    /// Started on the first sample, then where it is every ten seconds and
    /// at once on a pause or a resume.
    fileprivate func reportToServer(_ sample: LibraryPlaybackSample, sessionID: UUID) {
        guard var report = serverReports[sessionID], sample.position.isFinite, sample.position >= 0 else { return }
        report.positionTicks = Int64(sample.position * 10_000_000)
        if sample.duration.isFinite, sample.duration > 0 { report.durationTicks = Int64(sample.duration * 10_000_000) }
        let paused = !sample.playing
        let now = Date()
        let send: (JellyfinClient, JellyfinClient.PlaybackReport) async throws -> Void
        let event: String?
        if !report.started {
            guard sample.playing else { serverReports[sessionID] = report; return }
            report.started = true
            event = nil
            send = { try await $0.reportPlaybackStarted($1) }
        } else if paused != report.paused, now.timeIntervalSince(report.lastStateChange) >= Self.serverStateChangeGap {
            // A stream stalling and recovering flips between playing and
            // paused every second or two, and each flip told every server
            // at once. A pause is still sent at once; the next flip waits a
            // few seconds after it, and one that has passed by then is
            // never sent.
            event = paused ? "Pause" : "Unpause"
            report.lastStateChange = now
            send = { try await $0.reportPlaybackProgress($1) }
        } else if !paused, !report.paused, now.timeIntervalSince(report.lastSent) >= Self.serverProgressInterval {
            event = "TimeUpdate"
            send = { try await $0.reportPlaybackProgress($1) }
        } else {
            serverReports[sessionID] = report
            return
        }
        report.paused = paused
        report.lastSent = now
        serverReports[sessionID] = report
        deliver(report, event: event, ticks: report.positionTicks, send)
    }

    /// The session is over: where it stopped, or its end when it finished,
    /// so the server marks it watched as it would for any of its apps.
    fileprivate func finishServerReport(_ sessionID: UUID, completed: Bool = false) {
        guard let report = serverReports.removeValue(forKey: sessionID), report.started else { return }
        let ticks = completed && report.durationTicks > 0 ? report.durationTicks : report.positionTicks
        deliver(report, event: nil, ticks: ticks) { try await $0.reportPlaybackStopped($1) }
    }

    private func deliver(_ report: ServerPlaybackReport, to targets: [ServerReportTarget]? = nil,
                         event: String?, ticks: Int64,
                         _ send: @escaping (JellyfinClient, JellyfinClient.PlaybackReport) async throws -> Void) {
        for target in targets ?? report.targets {
            guard canReportProgress(from: report.owner, to: target.profileID),
                  let profile = profiles.first(where: { $0.id == target.profileID }),
                  let source = (try? client(for: profile)) as? JellyfinClient else { continue }
            let body = JellyfinClient.PlaybackReport(itemID: target.itemID, mediaSourceID: target.mediaSourceID,
                playSessionID: report.playSessionID, positionTicks: ticks, isPaused: report.paused, eventName: event)
            // A report that does not arrive is a position the server keeps
            // from the last one; playback never waits on it.
            Task { try? await send(source, body) }
        }
    }

    /// What the viewer is part way through or up to on the server, from any
    /// app, into Continue Watching. A title's newer position wins, wherever
    /// it was watched: one played here since is kept, one played elsewhere
    /// since replaces it. A title hidden from Continue Watching stays hidden.
    func importServerProgress(for profile: MediaServerProfile) async {
        guard serverTrackingEnabled, localTrackingEnabled, contains(profile),
              let source = (try? client(for: profile)) as? JellyfinClient else { return }
        let generation = playbackGeneration
        #if os(iOS)
        let request = UUID(), requestedAt = Date()
        progressRequests[profile.id] = request
        defer { if progressRequests[profile.id] == request { progressRequests[profile.id] = nil } }
        let kind = await serverKind(of: profile)
        let resumeOnly = kind == .aiostreams || (serverKinds[profile.id] == nil && aioResumeShelves[profile.id] != nil)
        guard !Task.isCancelled, progressRequests[profile.id] == request,
              playbackGeneration == generation, contains(profile) else { return }
        #else
        let resumeOnly = false
        #endif
        // What this device has under way from the server, to ask whether it
        // has since been finished somewhere else.
        let open = Array(Set(localPlayback.filter {
            $0.profileID == profile.id && !$0.completed && $0.position >= 5 && $0.explicitlyUnwatched != true
                && !$0.item.isUpcomingPlaceholder && ProviderItem(id: $0.item.id) == nil
        }.map(\.item.id))).prefix(150)
        async let resumeList = source.resumeItems(userID: profile.userID)
        async let nextList: [MediaItem] = resumeOnly ? [] : try await source.nextUpEpisodes(userID: profile.userID)
        async let openList = Self.currentState(of: Array(open), on: source, userID: profile.userID)
        let resumeResponse = try? await resumeList
        let resumed = resumeResponse ?? []
        let upNext = (try? await nextList) ?? []
        let current = await openList
        guard !Task.isCancelled, generation == playbackGeneration, contains(profile), serverTrackingEnabled, localTrackingEnabled else { return }
        #if os(iOS)
        guard progressRequests[profile.id] == request else { return }
        if resumeOnly, let resumeResponse {
            aioResumeShelves[profile.id] = AIOResumeShelf(items: resumeResponse, requestedAt: requestedAt)
            saveAIOResumeShelves()
        } else if !resumeOnly, serverKinds[profile.id] != nil, aioResumeShelves.removeValue(forKey: profile.id) != nil {
            saveAIOResumeShelves()
        }
        #endif

        // Apply this server response synchronously. Each Up Next entry can
        // request persistence, but the complete history needs only one write.
        batchingPlaybackWrites = true
        defer {
            batchingPlaybackWrites = false
            if playbackWritePending {
                playbackWritePending = false
                persistLocalPlayback()
            }
        }
        var records = localPlayback
        var changed = false
        // Finished on another device since it was last played here: it
        // leaves Continue Watching here too, and the show moves on below.
        for item in current where item.userData?.played == true {
            guard let playedAt = item.userData?.lastPlayed else { continue }
            for index in records.indices where records[index].profileID == profile.id
                && !records[index].completed && Self.samePlaybackItem(records[index].item, item)
                && playedAt > records[index].updatedAt {
                records[index].completed = true
                records[index].position = records[index].duration
                records[index].updatedAt = playedAt
                records[index].isUpNext = nil
                changed = true
            }
        }
        for raw in resumed where raw.isPlayable {
            let item = raw.servedBy(profile.id)
            guard let ticks = item.userData?.playbackPositionTicks, ticks > 0,
                  heldPlayback.map({ $0.profileID != profile.id || !Self.samePlaybackItem($0.item, item) }) ?? true,
                  !isHiddenFromContinueWatching(item, profileID: profile.id) else { continue }
            let position = Double(ticks) / 10_000_000
            let duration: TimeInterval
            if let runtime = item.runTimeTicks, runtime > ticks {
                duration = Double(runtime) / 10_000_000
            } else if resumeOnly, item.runTimeTicks == nil, let percent = item.userData?.playedPercentage,
                      percent > 0, percent < 100 {
                duration = position * 100 / percent
            } else { continue }
            let playedAt = item.userData?.lastPlayed ?? .distantPast
            if let index = records.firstIndex(where: {
                $0.profileID == profile.id && Self.samePlaybackItem($0.item, item)
            }) {
                let prior = records[index]
                // Older builds stamped imported queue entries with the time
                // of import. A fresh Resume response can repair those entries.
                let imported = resumeOnly && !prior.completed && prior.nativeDuration == nil
                    && prior.explicitlyUnwatched != true
                guard playedAt > prior.updatedAt || imported else { continue }
                if imported { records[index].item = item }
                records[index].position = position
                records[index].duration = duration
                records[index].updatedAt = playedAt
                records[index].completed = false
                records[index].isUpNext = nil
                records[index].explicitlyUnwatched = nil
                if records[index] == prior { continue }
            } else {
                records.append(LocalMediaPlayback(profileID: profile.id, item: item, position: position,
                    duration: duration, updatedAt: playedAt == .distantPast && !resumeOnly ? Date() : playedAt, completed: false))
            }
            changed = true
        }
        if changed {
            localPlayback = records
            persistLocalPlayback()
        }
        // Each show's next episode, where this device has nothing of the show.
        for episode in upNext where episode.type == "Episode" {
            rememberNextUp(episode.servedBy(profile.id))
        }
        if !resumeOnly || resumeResponse != nil { lastServerImport[profile.id] = Date() }
    }

    /// Titles as the server has them now, fifty at a time.
    nonisolated private static func currentState(of ids: [String], on source: JellyfinClient,
                                                 userID: String) async -> [MediaItem] {
        var found: [MediaItem] = []
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + 50, ids.count)])
            if let items = try? await source.items(userID: userID, ids: batch) { found += items }
            start += 50
        }
        return found
    }

    /// Picks up what was watched on other devices: as the app comes back to
    /// the front, and every few minutes while it stays there. A server asked
    /// within the last minute is left alone.
    func refreshServerProgress() async {
        guard serverTrackingEnabled, localTrackingEnabled else { return }
        for profile in profiles {
            if let last = lastServerImport[profile.id], Date().timeIntervalSince(last) < 60 { continue }
            await importServerProgress(for: profile)
        }
    }
}
