import Foundation
import OSLog
import Observation

/// The one-file cache every install before this one wrote. Still read, once,
/// so an upgrade does not cost a viewer their channel list and a cold fetch;
/// it is split into the three below and deleted on the way past.
private struct LibraryCache: Codable, Sendable {
    let categories: [XtreamCategory]
    let streams: [XtreamStream]
    let programsByChannel: [String: [CurrentProgram]]
    let guideUpdatedAt: Date?
    let libraryUpdatedAt: Date?
    // Optional fields keep older installations' library caches readable.
    let matchCacheVersion: Int?
    let dailyMatches: DailyGameMatches<XtreamStream>?
    let sportsIndex: SportsIndex?
}

/// The channel list and what is built from it: everything the app needs before
/// it can put a row on screen, and a fraction of what the guide costs to read.
///
/// Kept by `ChannelArchive`; as JSON only by versions before it.
struct ChannelCache: Codable, Sendable {
    let categories: [XtreamCategory]
    let streams: [XtreamStream]
    let sportsIndex: SportsIndex?
}

/// The guide as versions before `GuideArchive` kept it. By far the largest of
/// the three, and the last one needed, so it is read after the channels are on
/// screen rather than in front of them.
private struct GuideCache: Codable, Sendable {
    let programsByChannel: [String: [CurrentProgram]]
}

/// Everything small and everything volatile: when each half was fetched, the
/// digest of what the server sent for it, and today's matches.
///
/// This is the file that is written on every refresh, because these are the
/// things that change on every refresh. Keeping them here is what stops a new
/// timestamp from rewriting a channel list and a day of listings alongside it.
private struct LibraryState: Codable, Sendable {
    let guideUpdatedAt: Date?
    let libraryUpdatedAt: Date?
    let matchCacheVersion: Int?
    let dailyMatches: DailyGameMatches<XtreamStream>?
    let categoriesDigest: String?
    let streamsDigest: String?
    let guideDigest: String?
    /// Which fields a channel list was read with. A list read before
    /// channels carried catch-up was read without it, and the digest saying
    /// "nothing changed" would keep it that way until the provider happened
    /// to change its list; a different number throws the digest away.
    var channelFormat: Int? = nil
    /// How many channels the last guide downloaded in full had listings
    /// for: what a complete guide looks like for this provider.
    var guideChannelCount: Int? = nil
}

/// The channels worth offering, and which league each belongs to.
///
/// It used to carry a third field: a per-stream search string, each one a
/// channel name glued to its whole day of listings. Nothing ever read it. It
/// was built for every one of twenty-six thousand streams, held in memory,
/// written into the cache file and read back on the next launch, and no code
/// anywhere consulted it. An older cache file still has it; Codable ignores a
/// key the type no longer declares.
struct SportsIndex: Codable, Sendable {
    let professional: [XtreamStream]
    let leagues: [SportsLeague: [XtreamStream]]
}

private struct ScheduleCache: Codable, Sendable {
    let savedAt: Date
    let games: [String: [SportsGame]]
}

/// The Sports tab's other days, by day key, kept between launches.
private struct SavedScheduleDay: Codable, Sendable {
    let day: Date
    let fetchedAt: Date
    let games: [String: [SportsGame]]
}

/// The channel list and the state beside it: what has to be read before
/// anything can be drawn, and nothing else.
///
/// `guide` comes back filled only when the read had to fall back to the
/// one-file cache, which holds all three together -- there is no reading part
/// of that file, so having read it there is no sense in reading it again.
private struct RestoredLibrary: Sendable {
    let channels: ChannelCache
    let state: LibraryState?
    let guide: [String: [CurrentProgram]]?
    /// Read from an earlier version's file, and due to be written as this one's.
    let isOldFile: Bool
}

@MainActor
@Observable
final class SportsLibrary {
    /// The fields a cached channel list was read with: 2 since channels
    /// carried catch-up. See `LibraryState.channelFormat`.
    nonisolated static let channelFormat = 3
    private(set) var isSwitchingProfile = false
    private let profileDefaults: UserDefaults
    private let credentials: ProviderCredentialStore
    private let persistsActiveSelection: Bool
    private(set) var disabledProviderIDs: Set<UUID> = []
    #if os(iOS)
    @ObservationIgnored private var providerContexts: [UUID: SportsLibrary] = [:]
    @ObservationIgnored private var providerContextLoads: [UUID: Task<SportsLibrary?, Never>] = [:]
    @ObservationIgnored private var providerBootstraps: [UUID: Task<Void, Never>] = [:]
    private var providerContextsRevision = 0
    @ObservationIgnored private var combinedGuideContext: SportsLibrary?
    @ObservationIgnored private var combinedRegistry: MobileProviderStreamRegistry?
    @ObservationIgnored private weak var combinedRoot: SportsLibrary?
    @ObservationIgnored private weak var providerOwner: SportsLibrary?
    @ObservationIgnored private var mirroredCategoriesRevision = -1
    @ObservationIgnored private var mirroredStreamsRevision = -1
    @ObservationIgnored private var mirroredGuideRevision = -1
    @ObservationIgnored private var mirroredPreparedRevision = -1
    /// The catalog answer this holds: when it last changed, and when it was
    /// last checked. One checked again and the same needs no rebuilding.
    @ObservationIgnored private var mirroredAnswer: (changedAt: Date, checkedAt: Date)?
    @ObservationIgnored private var combinedSources: [Int: MobileProviderPlaybackSource] = [:]
    @ObservationIgnored private var combinedDisplayIDs: [MobileProviderChannel.ID: Int] = [:]
    @ObservationIgnored private var nextCrossProviderDisplayID = -1_000_000
    @ObservationIgnored private var combinedProviderContexts: [UUID: SportsLibrary] = [:]
    @ObservationIgnored private var combinedSignature: [MobileCombinedCatalogVersion] = []
    @ObservationIgnored private var combinedIndexSignature: [String] = []
    /// A combined catalog, who plays each of its channels, and each channel
    /// by its provider's own number. Made together, away from the screen.
    private struct CombinedCatalogWork: Sendable {
        let catalog: MobileCombinedCatalog
        let sources: [Int: MobileProviderPlaybackSource]
        let displayIDs: [MobileProviderChannel.ID: Int]
    }
    @ObservationIgnored private var combinedCatalogBuild: (id: UUID, versions: [MobileCombinedCatalogVersion],
        registryRevision: Int, task: Task<CombinedCatalogWork?, Never>)?
    @ObservationIgnored private var combinedLoadCount = 0
    private(set) var providerProblems: [UUID: String] = [:]
    #endif
    private(set) var profiles: [XtreamProfile] = []
    var activeProfile: XtreamProfile?
    private(set) var categories: [XtreamCategory] = [] {
        didSet { categoriesRevision &+= 1 }
    }
    private var categoriesRevision = 0
    private(set) var streams: [XtreamStream] = [] {
        didSet { streamIndexCache = nil; streamsRevision &+= 1 }
    }
    /// Moves with every new channel list, for what is worked out from one.
    private(set) var streamsRevision = 0
    private(set) var professionalStreams: [XtreamStream] = []
    private(set) var programsByChannel: [String: [CurrentProgram]] = [:] {
        didSet { guideRevision &+= 1 }
    }
    /// Moves with every new guide.
    private(set) var guideRevision = 0
    private(set) var favoriteStreamOrder: [Int] = []
    private(set) var teamPreferences = TeamChannelPreferences()
    private(set) var gameChannelSelections = GameChannelSelections()
    private(set) var recentStreamOrder: [Int] = []
    private(set) var gamesByLeague: [SportsLeague: [SportsGame]] = [:] {
        didSet { gamesRevision &+= 1 }
    }
    /// Moves with every new schedule, for what looks at each one as it
    /// comes: game alerts and reminders.
    private(set) var gamesRevision = 0
    private(set) var dayGamesCache: [String: (fetchedAt: Date, games: [SportsLeague: [SportsGame]])] = [:]
    private(set) var loadingDayKeys: Set<String> = []
    @ObservationIgnored private var dayFetchTasks: [String: Task<Void, Never>] = [:]
    /// Reading the other days saved last time, once.
    @ObservationIgnored private var savedDaysRead: Task<Void, Never>?
    @ObservationIgnored private let dayWrites = LatestSnapshotQueue<URL, [String: SavedScheduleDay]>()
    private(set) var scheduleLoadedLeagues: Set<SportsLeague> = []
    private(set) var scheduleErrorMessage: String?
    private(set) var isScheduleLoading = false
    private(set) var isLoading = false
    private(set) var isGuideLoading = false
    var errorMessage: String?
    /// How far a refresh of the channel list, the guide and the matches has
    /// got, for the "Refreshing Data" pop-up. Watched by the pop-up alone.
    let refreshProgress = DataRefreshProgress()

    // Named for the app's old name on purpose: this is where existing installs
    // already keep their data, and renaming the key would hide it from them.
    private let profilesKey = SportsLibrary.storedProfilesKey
    private let activeKey = SportsLibrary.storedActiveKey
    nonisolated private static let storedProfilesKey = "NullSports.profiles"
    nonisolated private static let storedActiveKey = "NullSports.activeProfile"

    /// The provider in use, as saved -- for the Library, which plays the same
    /// provider's films and shows without holding this store.
    nonisolated static func storedActiveProfile(in defaults: UserDefaults) -> XtreamProfile? {
        guard let data = defaults.data(forKey: storedProfilesKey),
              let saved = try? JSONDecoder().decode([XtreamProfile].self, from: data) else { return nil }
        let activeID = defaults.string(forKey: storedActiveKey).flatMap(UUID.init(uuidString:))
        return saved.first { $0.id == activeID } ?? saved.first
    }
    private let favoritesKey = "NullSports.favoriteStreams"
    private let teamPreferencesKey = "NullSports.teamChannelPreferences"
    private let gameChannelSelectionsKey = "NullSports.gameChannelSelections"
    private let followedTeamsKey = "NullSports.followedTeams"
    private let recentsKey = "NullSports.recentChannels"
    private let scheduleKey = "NullSports.lastGoodSchedule"
    private var leagueStreamCache: [SportsLeague: [XtreamStream]] = [:]
    private var sportsIndexReady = false
    private var channelsValidatedThisSession = false
    private var guideValidatedThisSession = false
    private var scheduleValidatedLeagues: Set<SportsLeague> = []
    private var gameStreamCache: [String: XtreamStream] = [:]
    @ObservationIgnored private var measuredPlaybackURLs: [String: (url: URL, expires: Date)] = [:]
    @ObservationIgnored private var eventChannelCache: [String: (channels: [LiveEventChannel], expires: Date)] = [:]
    private var matchEvidenceScores: [String: Int] = [:]
    private var didCompleteMatching = false
    // Same-day matches can be released before the large XMLTV download finishes,
    // after the fresh schedule and channel list confirm their inputs.
    private var fastValidatedGameIDs: Set<String> = []
    @ObservationIgnored private var restoredMatchGameIDs: Set<String> = []
    @ObservationIgnored private var gameMatchSignatures: [String: String] = [:]
    private var matchedGameIdentities: [String: [String]] = [:]
    private var preparedMatches: [String: PreparedLiveMatch] = [:] {
        didSet { preparedMatchesRevision &+= 1 }
    }
    private var preparedMatchesRevision = 0
    @ObservationIgnored private var eventsNeedingPreparation: Set<String> = []
    @ObservationIgnored private var dailyPreparedAt: Date?
    private struct PreparedWriteRequest: Sendable {
        let snapshot: PreparedLiveSnapshot
        let profile: XtreamProfile
        let directory: URL?
        let secret: String?
        let sourceURLs: [Int: URL]
    }
    @ObservationIgnored private let preparedWriteQueue = LatestSnapshotQueue<UUID, PreparedWriteRequest>()
    @ObservationIgnored private var preparedWriteTask: Task<Void, Never>?
    @ObservationIgnored private var didRestoreProviderCache = false
    @ObservationIgnored private var hasFullCatalog = false
    @ObservationIgnored private var hasFullGuide = false
    @ObservationIgnored private var preparedPlaylistURLs: [Int: URL] = [:]
    @ObservationIgnored private var lastBackgroundRefreshAttempt: Date?
    /// Background refreshes in a row that came back without the channels or
    /// guide they went for. Each one doubles the wait before the next.
    @ObservationIgnored private var failedBackgroundRefreshes = 0
    /// Games whose channel list has already asked the provider once.
    @ObservationIgnored private var providerChecks: Set<String> = []
    @ObservationIgnored private var providerGeneration = UUID()
    private let preparedCacheDirectory: URL?
    private let automaticRefreshes: Bool
    private let providerSession: URLSession
    private let scheduleCacheLocation: URL?
    private let scheduleFetcher: @Sendable (Bool) async -> SportsScheduleClient.Snapshot
    @ObservationIgnored private var scheduleSnapshotAt: Date?
    @ObservationIgnored private var providerEvidenceRevision = 0
    @ObservationIgnored private var cachedRestoreInFlight = false
    @ObservationIgnored private var cachedRestoreWaiters: [CheckedContinuation<Void, Never>] = []
    #if os(tvOS)
    private var indexGeneration = UUID() {
        didSet {
            tvIndexWorkerCancel?()
            tvIndexWorkerCancel = nil
        }
    }
    @ObservationIgnored private var matchGeneration = UUID() {
        didSet {
            tvMatchingWorkerCancel?()
            tvMatchingWorkerCancel = nil
        }
    }
    @ObservationIgnored private var tvLivePreparation: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var tvLivePreparationRequested = false
    @ObservationIgnored private let tvMatchingQueue = TVSportsMatchingQueue()
    @ObservationIgnored private var tvIndexWorkerCancel: (() -> Void)?
    @ObservationIgnored private var tvMatchingWorkerCancel: (() -> Void)?
    @ObservationIgnored private var mobileEventCandidates: (generation: UUID, identities: [String: [String]],
        games: [String: Set<Int>], collegePool: Set<Int>)?
    /// Allows deterministic coverage of a schedule changing after calculation.
    /// Production leaves this nil; publication still validates generation/profile.
    @ObservationIgnored var beforeTVMatchPublication: (@MainActor () async -> Void)?
    #else
    private var indexGeneration = UUID()
    @ObservationIgnored private var matchGeneration = UUID()
    #endif
    #if os(iOS)
    private let mobileSportsWork = MobileSportsWork()
    @ObservationIgnored private let mobileMatchingQueue = SportsMatchingQueue()
    @ObservationIgnored private var preparationSuspended = false
    private var mobileEventCandidates: (generation: UUID, identities: [String: [String]],
        games: [String: Set<Int>], collegePool: Set<Int>)?
    #endif
    @ObservationIgnored private var guideListCache: (category: String?, favorites: Bool, recents: Bool, query: String, streams: [XtreamStream])?
    @ObservationIgnored private var didRestoreSchedule = false
    @ObservationIgnored private var scheduleDay: Date?
    private var bootstrapInFlight = false
    private var libraryRefreshInFlight = false
    private var channelMatchingWorkCount = 0
    @ObservationIgnored private var cacheWriteTask: Task<Void, Never>?
    @ObservationIgnored private var guideRefresh: Task<Void, Never>?
    /// Discards the answer from a promote pass that a newer one has overtaken.
    @ObservationIgnored private var promoteGeneration = UUID()
    /// Digests of what the server last sent for each list, carried across
    /// launches in the state file. A refresh that gets the same bytes back
    /// stops at the digest: nothing is decoded, compared, or written.
    @ObservationIgnored private var categoriesDigest: String?
    @ObservationIgnored private var streamsDigest: String?
    @ObservationIgnored private var guideDigest: String?
    /// Channels with listings in the last guide downloaded in full. A guide
    /// holding far fewer is only part of one -- the listings kept with
    /// today's matched games -- and is neither saved over a whole one nor
    /// trusted as current.
    @ObservationIgnored private var guideChannelCount: Int?

    /// The guide in hand is a fraction of what a full one is for this
    /// provider.
    private var guideIsPartial: Bool {
        guard let expected = guideChannelCount, expected >= 20 else { return false }
        return programsByChannel.count < expected / 2
    }
    /// What is already on disk, so a write can be skipped when it would put
    /// back exactly what is there. Set when a file is read and when one is
    /// written; nil means "unknown", which writes.
    @ObservationIgnored private var savedChannelsDigest: String?
    @ObservationIgnored private var savedGuideDigest: String?
    /// Set when a one-file cache was read, cleared once the three files that
    /// replace it have been written.
    @ObservationIgnored private var legacyCacheNeedsRetiring = false
    /// Held while a provider refresh is running *behind* restored cache, so a
    /// second one cannot start on top of it. The screen stays usable
    /// throughout, which is why nothing here feeds `channelsAreSyncing`.
    @ObservationIgnored private var backgroundRefresh: Task<Void, Never>?
    @ObservationIgnored private let scheduleWrites = LatestSnapshotQueue<URL, ScheduleCache>()
    /// When matching last ran, for throttling score-only maintenance.
    @ObservationIgnored private var lastMatchingPass = Date.distantPast
    private var scheduleRefreshInFlight = false
    @ObservationIgnored let schedulePreparation = SportsMatchingQueue()
    @ObservationIgnored private var lastSavedMatchIdentities: [String: [String]] = [:]
    @ObservationIgnored private var lastSavedMatchDay: Date?
    private var guideUpdatedAt: Date?
    private var libraryUpdatedAt: Date?
    @ObservationIgnored private var tomorrowScheduleUpdatedAt: Date?
    /// A provider's guide covers days ahead and is often over 100 MB. Twelve
    /// hours, and a new one each day, keeps it current without fetching it
    /// eight times a day for someone who opens the app all day.
    private var guideLifetime: TimeInterval { ContentPreferences.epgRefreshInterval }

    /// Total number of EPG programs currently loaded across all channels.
    var epgProgramCount: Int {
        programsByChannel.values.reduce(0) { $0 + $1.count }
    }

    /// Hostname of the active IPTV provider for status displays.
    var activeServerHost: String? {
        guard let raw = activeProfile?.serverURL else { return nil }
        return URL(string: raw)?.host ?? raw
    }
    /// The same as the guide's: the two are fetched together, so a channel
    /// list never outlives the guide it was read against, or the reverse.
    private let libraryLifetime: TimeInterval = 12 * 60 * 60
    private let tomorrowScheduleLifetime: TimeInterval = 3 * 60 * 60

    init(profileDefaults: UserDefaults = .standard, credentials: ProviderCredentialStore = .keychain,
         providerID: UUID? = nil, persistsActiveSelection: Bool = true,
         preparedCacheDirectory: URL? = nil, automaticRefreshes: Bool = true,
         providerSession: URLSession = .shared, scheduleCacheLocation: URL? = nil,
         scheduleFetcher: @escaping @Sendable (Bool) async -> SportsScheduleClient.Snapshot = {
             await SportsScheduleClient().gamesToday(includeTomorrow: $0)
         }) {
        self.profileDefaults = profileDefaults
        self.credentials = credentials
        self.persistsActiveSelection = persistsActiveSelection
        self.preparedCacheDirectory = preparedCacheDirectory
        self.automaticRefreshes = automaticRefreshes
        self.providerSession = providerSession
        self.scheduleCacheLocation = scheduleCacheLocation
        self.scheduleFetcher = scheduleFetcher
        disabledProviderIDs = Set((profileDefaults.stringArray(forKey: "Lineup.disabledIPTVProviders.v1") ?? []).compactMap(UUID.init(uuidString:)))
        if let data = profileDefaults.data(forKey: profilesKey),
           let decoded = try? JSONDecoder().decode([XtreamProfile].self, from: data) {
            profiles = decoded
        }
        if let id = profileDefaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:)) {
            activeProfile = profiles.first { $0.id == id }
        } else {
            activeProfile = profiles.first
        }
        if activeProfile == nil { activeProfile = profiles.first }
        if let providerID { activeProfile = profiles.first { $0.id == providerID } }
        // Claim legacy favorites once for the previously active provider.
        if let profile = activeProfile {
            let key = favoritesKey + "." + profile.id.uuidString
            if profileDefaults.object(forKey: key) == nil,
               let legacy = profileDefaults.array(forKey: favoritesKey) as? [Int] {
                profileDefaults.set(legacy, forKey: key)
            }
            profileDefaults.removeObject(forKey: favoritesKey)
        }
        restoreFavorites()
        restoreTeamPreferences()
        restoreGameChannelSelections()
        restoreRecentChannels()
    }

    var hasProfile: Bool { activeProfile != nil }

    // A rebuild no longer withdraws the matches already on screen: the first
    // completed pass is what makes them trustworthy, not the absence of work.
    var automaticMatchingReady: Bool {
        didCompleteMatching && channelsValidatedThisSession && guideValidatedThisSession && sportsIndexReady
    }

    private func matchIsReady(_ game: SportsGame) -> Bool {
        automaticMatchingReady || fastValidatedGameIDs.contains(game.id)
    }

    private func preparedMatch(for game: SportsGame, now: Date = Date()) -> PreparedLiveMatch? {
        guard game.isLive || game.isUpcoming, let saved = preparedMatches[game.id],
              saved.covers(game, now: now) else { return nil }
        return saved
    }

    // Providers publish a game's own feed, and its guide entry, around first
    // pitch. That window is the only time refetching the lineup is likely to
    // turn an unmatched game into a matched one, and starting a little early
    // means the channel is ready when the game is rather than found afterwards.
    /// The provider's data is only as old as the older of its two halves: a
    /// fresh channel list cannot help while the guide that confirms the game is
    /// from this morning.
    private var providerFetchedAt: Date? {
        switch (libraryUpdatedAt, guideUpdatedAt) {
        case let (library?, guide?): return min(library, guide)
        case let (library?, nil): return library
        case let (nil, guide?): return guide
        case (nil, nil): return nil
        }
    }

    /// Whether the channel list and guide in hand are the ones to say that a
    /// game has no channel: both checked this session, or both still fresh.
    /// Until then a matching pass only fills gaps. It never replaces or takes
    /// away a saved channel, or calls a game unmatched, on the strength of
    /// data that is about to be replaced itself.
    private var providerDataIsSettled: Bool {
        (channelsValidatedThisSession && guideValidatedThisSession) || (isLibraryFresh && isGuideFresh)
    }

    private var hasUnpreparedGames: Bool {
        let now = Date()
        return gamesByLeague.values.joined().contains {
            ($0.isLive || $0.isUpcoming) && preparedMatch(for: $0, now: now) == nil
        }
    }

    /// How old the channel list and guide on disk may be and still find a
    /// game's channel at launch, before the provider has been asked again.
    private static let keptDataLifetime: TimeInterval = 24 * 60 * 60

    /// Games with no saved channel are matched against the channel list and
    /// guide already on disk, rather than left until both have been downloaded
    /// again. The refresh that follows checks whatever this finds.
    private func matchFromKeptData() async {
        guard hasFullCatalog, hasFullGuide, let fetched = providerFetchedAt,
              Date().timeIntervalSince(fetched) < Self.keptDataLifetime, hasUnpreparedGames else { return }
        if sportsIndexReady { await rebuildGameStreamCache() } else { await rebuildProfessionalStreams() }
    }

    // A channel's guide usually only names the game once it is under way, and a
    // scoreless opening gives the schedule nothing to change, so nothing asks
    // matching to look again. Retry rather than leave a live game unmatched:
    // on every refresh around its start, when providers add a game's channel
    // and name it in the guide, and every few minutes after. A slate always
    // has some live game no provider carries, and retrying it every thirty
    // seconds all day rematched every channel just as often.
    private var hasUnmatchedLiveGame: Bool {
        let now = Date()
        let rested = now.timeIntervalSince(lastMatchingPass) >= Self.scoreOnlyRematchInterval
        return gamesByLeague.values.contains { games in
            games.contains { game in
                game.isLive && gameStreamCache[game.id] == nil
                    && (rested || now < game.start.addingTimeInterval(ProviderRefreshPolicy.window))
            }
        }
    }

    // Startup refreshes gate automatic matching; the Guide remains browsable.
    // Later score polling does not block already validated selections.
    var channelsAreSyncing: Bool {
        #if os(iOS)
        if let combinedRoot {
            return isLoading || combinedRoot.channelsAreSyncing
                || combinedProviderContexts.values.contains { $0.channelsAreSyncing }
        }
        #endif
        return bootstrapInFlight || libraryRefreshInFlight || isGuideLoading || channelMatchingWorkCount > 0
            || (scheduleRefreshInFlight && scheduleValidatedLeagues.isEmpty)
    }

    /// When the channel list or the guide was last brought up to date,
    /// whichever is later. The values behind it are written during a reload,
    /// which also republishes the lists the Account card counts, so a card
    /// reading this redraws when it changes.
    var lastRefreshedAt: Date? {
        [libraryUpdatedAt, guideUpdatedAt].compactMap { $0 }.max()
    }

    /// True only for the first sync of a provider that has nothing cached — the
    /// one wait a viewer genuinely has to sit through. Repeat launches restore
    /// from disk and refresh behind the screen instead, which is the difference
    /// between "still syncing" and "already usable".
    var isInitialProviderSync: Bool {
        hasProfile && streams.isEmpty && channelsAreSyncing
    }

    /// Something usable came back from disk, so the screen need not wait.
    var hasRestoredCache: Bool { !streams.isEmpty }

    private func rebuildProfessionalStreams(changedStreamIDs: Set<Int> = []) async {
        #if os(iOS)
        guard !preparationSuspended else { return }
        #endif
        sportsIndexReady = false
        channelMatchingWorkCount += 1
        defer { channelMatchingWorkCount -= 1 }
        let generation = UUID()
        indexGeneration = generation
        // The old index's matcher must not publish while its replacement builds.
        matchGeneration = UUID()
        let progress = refreshProgress
        let indexWork = progress.start(.indexing)
        defer { progress.finish(indexWork) }
        let profileID = activeProfile?.id
        let currentCategories = categories
        let currentStreams = streams
        let currentPrograms = programsByChannel
        // Timed apart from the matching that follows it. One number for the
        // pair could not say which half was slow, and for two rounds it was
        // read as though it were all the matching's.
        let worker = Task.detached(priority: .userInitiated) {
            try await Self.makeSportsIndex(categories: currentCategories, streams: currentStreams,
                                     programs: currentPrograms)
        }
        #if os(tvOS)
        tvIndexWorkerCancel = { worker.cancel() }
        defer { if indexGeneration == generation { tvIndexWorkerCancel = nil } }
        #endif
        #if os(iOS)
        let workID = mobileSportsWork.replace(.index, cancel: { worker.cancel() })
        defer { mobileSportsWork.finish(.index, id: workID) }
        #endif
        guard let built = try? await StartupTrace.shared.measure("build sports index", {
            try await worker.value
        }) else {
            StartupTrace.shared.note("sports index superseded", "obsolete work stopped")
            return
        }
        let index = built.index
        for phase in built.phases {
            StartupTrace.shared.append("    " + phase.name, seconds: phase.seconds, detail: nil)
        }
        guard DailyCachePolicy.shouldApplyRebuild(resultGeneration: generation, currentGeneration: indexGeneration,
            resultProfileID: profileID, currentProfileID: activeProfile?.id) else { return }
        professionalStreams = index.professional
        leagueStreamCache = index.leagues
        sportsIndexReady = true
        if !changedStreamIDs.isEmpty {
            let affected = Set(index.leagues.compactMap { league, channels in
                channels.contains { changedStreamIDs.contains($0.id) } ? league : nil
            })
            for game in gamesByLeague.values.joined()
                where affected.contains(game.league) || game.league.isCollege {
                eventsNeedingPreparation.insert(game.id)
            }
        }
        // A new channel list or guide may carry a game the last one did not.
        eventsNeedingPreparation.formUnion(preparedMatches.filter { $0.value.streams.isEmpty }.keys)
        let byLeague = SportsLeague.allCases
            .map { "\($0.rawValue) \(index.leagues[$0]?.count ?? 0)" }.joined(separator: ", ")
        StartupTrace.shared.note("index built",
                                 "\(index.professional.count) sports channels of \(currentStreams.count) — " + byLeague)
        progress.finish(indexWork)
        await rebuildGameStreamCache(force: true)
    }

    /// The index, and how long each part of building it took.
    ///
    /// The timings come back rather than being recorded in place because this
    /// runs off the main actor, and because one number for the whole thing was
    /// read wrongly twice.
    nonisolated private static func makeSportsIndex(
        categories: [XtreamCategory], streams: [XtreamStream], programs: [String: [CurrentProgram]]
    ) async throws -> (index: SportsIndex, phases: [(name: String, seconds: Double)]) {
        var phases: [(name: String, seconds: Double)] = []
        func clock() -> Double { ProcessInfo.processInfo.systemUptime }
        let categoryNames = categories.reduce(into: [String: String]()) { $0[$1.id] = $1.matchingName }

        // What each channel's own name and category say, or nil for one that
        // stays out of the index whatever its guide says.
        var started = clock()
        let named = try await ConcurrentWork.map(streams, atLeast: 500) { stream -> (isCollege: Bool, leagues: Set<SportsLeague>)? in
            let category = categoryNames[stream.categoryID ?? ""] ?? ""
            let type = stream.streamType?.lowercased()
            guard type != "radio_streams", type != "radio" else { return nil }
            let marks = indexMarks(name: stream.name, category: category)
            guard !marks.blocked else { return nil }
            return (marks.college, SportsLeague.named(in: [stream.name, category]))
        }
        phases.append(("channel names", clock() - started))

        // Which leagues a guide channel's listings point at, worked out once
        // for the channel rather than once for every stream that carries it:
        // HD, FHD, SD and a backup feed all point at the same listings. The
        // listings are read where they are; what is kept is the answer.
        started = clock()
        var guides: [String] = [], seen: Set<String> = []
        for (stream, found) in zip(streams, named) where found != nil {
            if let key = stream.epgChannelID, programs[key] != nil, seen.insert(key).inserted { guides.append(key) }
        }
        let listed = try await ConcurrentWork.map(guides, atLeast: 50) { key in
            SportsLeague.named(in: (programs[key] ?? []).flatMap { [$0.title, $0.detail] }, scannable: false)
        }
        let listingLeagues = Dictionary(uniqueKeysWithValues: zip(guides, listed))
        phases.append(("channel listings", clock() - started))

        // No matching happens here. The two readings above settled which
        // leagues each channel belongs to; this only sorts them.
        started = clock()
        // By id, so a channel the provider lists twice is filed one way.
        var professional: [XtreamStream] = []
        var streamLeagues: [Int: Set<SportsLeague>] = [:]
        var collegeStreamIDs: Set<Int> = []
        for (stream, found) in zip(streams, named) {
            guard let found else { continue }
            if found.isCollege { collegeStreamIDs.insert(stream.id) }
            let leagues = found.leagues.union(stream.epgChannelID.flatMap { listingLeagues[$0] } ?? [])
            guard !leagues.isEmpty else { continue }
            professional.append(stream)
            streamLeagues[stream.id] = leagues
        }
        var buckets = Dictionary(uniqueKeysWithValues: SportsLeague.allCases.map { ($0, [XtreamStream]()) })
        for stream in professional {
            let isCollege = collegeStreamIDs.contains(stream.id)
            for league in streamLeagues[stream.id] ?? [] where league.isCollege || !isCollege {
                buckets[league]?.append(stream)
            }
        }
        phases.append(("league buckets", clock() - started))
        return (SportsIndex(professional: professional, leagues: buckets), phases)
    }

    nonisolated private static let blockedFromIndex: Set<String> = ["radio", "audio", "sirius", "xm ", "music", "podcast",
        "fm ", "am ", "nfhs", "high school", "wnba"]
    nonisolated private static let collegeMarks: Set<String> = ["ncaa", "ncaaf", "college", "university", "acc network",
        "sec network", "big ten network", "big 12", "pac-12"]
    nonisolated private static let indexMarkScanner = SportsTermScanner([.init(anywhere: blockedFromIndex),
                                                                         .init(anywhere: collegeMarks)])

    /// Whether a channel's own words keep it out of the index, or mark it as
    /// college's.
    nonisolated private static func indexMarks(name: String, category: String) -> (blocked: Bool, college: Bool) {
        if let found = indexMarkScanner.groups(in: [name, category], scannable: true) {
            return (found & 1 != 0, found & 2 != 0)
        }
        let text = "\(name) \(category)".lowercased()
        return (blockedFromIndex.contains { text.contains($0) }, collegeMarks.contains { text.contains($0) })
    }

    func addProfile(name: String, serverURL: String, username: String, password: String) async -> Bool {
        let profile = XtreamProfile(name: name.isEmpty ? "My IPTV" : name, serverURL: serverURL, username: username)
        do {
            let client = XtreamClient(profile: profile, password: password)
            let envelope = try await client.authenticate()
            guard envelope.userInfo?.auth == 1 else { throw XtreamClient.XtreamError.unauthorized }
            return try await saveConnectedProfile(profile, secret: password)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func addPlaylist(name: String, playlist: String, guide: String) async -> Bool {
        do {
            let credentials = try PlaylistCredentials(playlist: playlist, guide: guide)
            // Public profile metadata holds only the origin, never a credential
            // path, query string, Drive file ID, or EPGenius token.
            var origin = URLComponents()
            origin.scheme = credentials.playlist.scheme
            origin.host = credentials.playlist.host
            origin.port = credentials.playlist.port
            var profile = XtreamProfile(name: name.isEmpty ? "My Playlist" : name,
                serverURL: origin.string ?? "", username: "M3U playlist")
            profile.connectionKind = "m3u"
            _ = try await PlaylistDownloads.shared.load(profileID: profile.id, secret: credentials.encoded,
                                                        keepDuplicates: Self.showsDuplicateChannels(in: profileDefaults))
            return try await saveConnectedProfile(profile, secret: credentials.encoded)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func saveConnectedProfile(_ profile: XtreamProfile, secret: String) async throws -> Bool {
            try credentials.save(secret, profile.id)
            passwordCache = nil
            profiles.append(profile)
            // Additional providers are saved without interrupting the current one.
            let isFirstProfile = activeProfile == nil
            if isFirstProfile {
                activeProfile = profile
                restoreFavorites()
                restoreTeamPreferences()
                restoreGameChannelSelections()
                restoreRecentChannels()
            }
            persistProfiles()
            if isFirstProfile { await reload() }
            return true
    }

    func bootstrap() async {
        guard let profile = activeProfile, !bootstrapInFlight else { return }
        let requestGeneration = providerGeneration
        bootstrapInFlight = true
        if !didRestoreProviderCache { cachedRestoreInFlight = true }
        defer {
            if providerGeneration == requestGeneration {
                finishCachedRestore()
                bootstrapInFlight = false
            }
        }
        let trace = StartupTrace.shared
        // Prepared playback is independent of the full catalog and guide.
        if !didRestoreProviderCache {
            trace.begin()
            _ = await trace.measure("read prepared playback", { await restorePreparedMatches() })
        }
        guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
        if !didRestoreSchedule {
            let key = scheduleKey
            let location = scheduleCacheLocation ?? Self.scheduleURL()
            let legacy = profileDefaults.data(forKey: key)
            let cached = await Task.detached(priority: .userInitiated) { () -> ScheduleCache? in
                // Earlier versions kept it in preferences; it is read from
                // there once and taken out.
                let saved = (try? Data(contentsOf: location)) ?? legacy
                guard let data = saved else { return nil }
                // Undated legacy snapshots need a fresh fetch, not a guessed date.
                return try? JSONDecoder().decode(ScheduleCache.self, from: data)
            }.value
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            didRestoreSchedule = true
            profileDefaults.removeObject(forKey: key)
            let now = Date()
            if let cached, DailyCachePolicy.canCarryMatches(savedAt: cached.savedAt, now: now), gamesByLeague.isEmpty {
                let today = Calendar.current.startOfDay(for: now)
                gamesByLeague = Dictionary(uniqueKeysWithValues: SportsLeague.allCases.map { league in
                    (league, (cached.games[league.rawValue] ?? []).filter { game in
                        game.start >= today || (game.isLive && now.timeIntervalSince(game.start) < 12 * 60 * 60)
                    })
                })
                scheduleLoadedLeagues = Set(cached.games.keys.compactMap(SportsLeague.init(rawValue:)))
                scheduleDay = today
                scheduleSnapshotAt = cached.savedAt
            }
        }
        if !didRestoreProviderCache {
            trace.note("restore provider", preparedMatches.isEmpty ? "no prepared games" : "prepared playback already available")
        }
        // Read beside the channels, and waited for once they are on screen.
        let guideRead = didRestoreProviderCache ? nil : Task { await Self.readGuide(profileID: profile.id) }
        let head: RestoredLibrary?
        if !didRestoreProviderCache {
            head = await trace.measure("read cache: channels + state", { await Self.readHead(profileID: profile.id) })
            guard providerGeneration == requestGeneration else { return }
            didRestoreProviderCache = true
        } else { head = nil }
        if let restored = head {
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            // The channel list goes up first. Every screen in the app needs it
            // and nothing needs it sooner, and it is a fraction of the size of
            // the guide that used to be decoded in front of it.
            categories = restored.channels.categories
            streams = restored.channels.streams
            var patchedCatalog = false
            // The compact snapshot is independently durable. If the large
            // cache is older (or a previous run ended between its writes), it
            // must not withdraw a channel that was just made playable.
            if !preparedMatches.isEmpty {
                var byID = Dictionary(streams.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var groups = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for match in preparedMatches.values {
                    for stream in match.streams {
                        if byID[stream.id] != stream { patchedCatalog = true }
                        byID[stream.id] = stream
                    }
                    for (id, name) in match.categoryNames {
                        if groups[id]?.matchingName != name { patchedCatalog = true }
                        groups[id] = .init(categoryID: id, categoryName: name)
                    }
                }
                let existing = Set(streams.map(\.id))
                streams = streams.map { byID[$0.id] ?? $0 } + byID.values.filter { !existing.contains($0.id) }
                // In the provider's order, as the list was saved. Sorted by
                // id, a playlist's categories -- ids made from their names --
                // came back scrambled, and stayed so until the provider
                // changed its list.
                let known = Set(categories.map(\.id))
                categories = categories.map { groups[$0.id] ?? $0 }
                    + groups.values.filter { !known.contains($0.id) }.sorted { $0.id < $1.id }
            }
            hasFullCatalog = true
            guideListCache = nil
            let state = restored.state
            guideUpdatedAt = state?.guideUpdatedAt
            libraryUpdatedAt = state?.libraryUpdatedAt
            let keepDuplicates = Self.showsDuplicateChannels(in: profileDefaults)
            let digestMatchesDuplicates = (state?.streamsDigest?.hasSuffix("|dup") ?? false) == keepDuplicates
            categoriesDigest = digestMatchesDuplicates ? state?.categoriesDigest : nil
            // A list read with older fields or a different duplicate-channel mode is read again, in full.
            streamsDigest = (state?.channelFormat == Self.channelFormat && digestMatchesDuplicates) ? state?.streamsDigest : nil
            if !digestMatchesDuplicates || state?.channelFormat != Self.channelFormat {
                libraryUpdatedAt = nil
            }
            guideDigest = state?.guideDigest
            guideChannelCount = state?.guideChannelCount
            if patchedCatalog {
                categoriesDigest = nil
                streamsDigest = nil
                libraryUpdatedAt = nil
            }
            // Now the expensive half, with something already on screen. The
            // index and the matching below both read it, so it has to be in
            // place before either of them runs -- but not before the channels
            // are, which is the whole change.
            trace.note("channels on screen", "\(streams.count) channels, \(categories.count) categories")
            var rewritesGuide = false
            if let carried = restored.guide {
                rewritesGuide = true
                legacyCacheNeedsRetiring = true
                programsByChannel = carried
                hasFullGuide = true
                trace.note("read cache: guide", "from the one-file cache, being migrated")
            } else {
                // Channels are on screen and the guide is not yet, which is a
                // state the app already has a word for. Saying it stops the
                // Guide printing "No listing" against every row for as long as
                // the read takes -- an empty guide and a guide still being
                // read look identical from a row, and only one of them is
                // worth telling anyone about.
                isGuideLoading = true
                let guide = await trace.measure("read cache: guide",
                                                { await guideRead?.value })
                guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else {
                    return
                }
                if let guide { programsByChannel = guide.programs; hasFullGuide = true }
                rewritesGuide = guide?.isOldFile ?? false
                isGuideLoading = false
                trace.note("guide on screen", "\(programsByChannel.count) channels with listings")
            }
            var restoredPrograms = programsByChannel
            var patchedGuide = false
            for match in preparedMatches.values {
                for (id, entries) in match.programs {
                    let laid = Self.layEvidence(entries, over: restoredPrograms[id] ?? [])
                    if restoredPrograms[id] != laid { patchedGuide = true }
                    restoredPrograms[id] = laid
                }
            }
            // The kept guide, with today's matched games' listings laid
            // over it, is still as old as it was: its time is kept. Clearing
            // it made every launch on a game day download the provider's
            // whole guide again -- over 100 MB from each provider. The digest
            // goes, so the next real refresh reads the guide in full.
            if patchedGuide { guideDigest = nil }
            if patchedGuide { programsByChannel = restoredPrograms }
            // A kept guide missing most of its channels, or one from before
            // its size was recorded, is fetched again in full: once, after
            // which a whole guide and its size are what is kept.
            // Once, too, after the fix above: a guide written over by that
            // copy can still hold most of its channels.
            let repairKey = "Lineup.guideRepaired.v2." + profile.id.uuidString
            if guideChannelCount == nil || guideIsPartial || !profileDefaults.bool(forKey: repairKey) {
                guideUpdatedAt = nil
                guideDigest = nil
                profileDefaults.set(true, forKey: repairKey)
            }
            guideListCache = nil
            savedChannelsDigest = restored.isOldFile ? nil : channelsSignature
            savedGuideDigest = rewritesGuide ? nil : guideSignature
            let now = Date()
            if preparedMatches.isEmpty, state?.matchCacheVersion == 2, let saved = state?.dailyMatches {
                let identities = matchIdentities(now: now)
                let legacyIdentities = Dictionary(gamesByLeague.values.joined().filter { identities[$0.id] != nil }
                    .map { ($0.id, PreparedLiveMatch.legacyIdentity(for: $0)) }, uniquingKeysWith: { first, _ in first })
                gameStreamCache = saved.restore(identities: identities, available: streams, now: now)
                    .merging(saved.restore(identities: legacyIdentities, available: streams, now: now),
                             uniquingKeysWith: { current, _ in current })
                restoredMatchGameIDs = Set(gameStreamCache.keys)
                matchedGameIdentities = identities.filter { gameStreamCache[$0.key] != nil }
                lastSavedMatchIdentities = saved.identities
                lastSavedMatchDay = saved.savedAt
                // Restored matches are kept as a pass keeps its own: in the
                // form a pass writes, or the first pass after a launch would
                // look for every one of them again.
                for game in gamesByLeague.values.flatMap({ $0 }) where gameStreamCache[game.id] != nil {
                    gameMatchSignatures[game.id] = Self.matchSignature(game)
                }
                await prepareRestoredPrimaryMatches(savedAt: saved.savedAt)
                guard providerGeneration == requestGeneration else { return }
            }
            // The index is a function of the channel list and the guide, and
            // neither of those is a function of what day it is. It used to be
            // gated on the saved *matches* being from today, which threw a
            // perfectly good index away on the first launch of every new day
            // and spent a minute building an identical one. The matches keep
            // their daily gate above, where it belongs; a refresh rebuilds the
            // index whenever either of its inputs actually changes.
            if let index = restored.channels.sportsIndex,
               DailyCachePolicy.hasCompleteIndex(savedLeagues: Set(index.leagues.keys.map(\.rawValue)),
                   expectedLeagues: Set(SportsLeague.allCases.map(\.rawValue))) {
                professionalStreams = index.professional
                leagueStreamCache = index.leagues
                sportsIndexReady = true
                trace.note("sports index restored", "from cache")
                // An incomplete slate is matched behind the screen below.
            } else {
                // Say which of the two it was. "Missing or stale" covered a
                // file that was not there, an index that did not cover every
                // league, and a state file that never arrived -- and guessing
                // between them cost a round of testing.
                let why: String
                if restored.channels.sportsIndex == nil {
                    why = state == nil
                        ? "no index in the cache, and no state file either"
                        : "no index in the cache"
                } else {
                    why = "index in the cache does not cover every league"
                }
                trace.note("sports index needs background rebuild", why)
            }
        }
        guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
        finishCachedRestore()
        if automaticRefreshes { refreshSchedule(showsLoading: false) }
        // With nothing restored there is nothing to show, so the first sync is
        // awaited and reported. With cache on screen the same refresh runs
        // behind it: the Live screen, the Guide, favorites, recent channels and
        // saved preferences are all usable while it runs, and matching
        // re-verifies itself when it lands — accuracy unchanged, wait removed.
        guard streams.isEmpty else {
            await matchFromKeptData()
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            refreshInBackground()
            return
        }
        await refreshLibrary(forceGuide: true, refreshChannels: true)
    }

    private func finishCachedRestore() {
        cachedRestoreInFlight = false
        let waiting = cachedRestoreWaiters
        cachedRestoreWaiters = []
        for continuation in waiting { continuation.resume() }
    }

    private func waitForCachedRestore() async {
        guard cachedRestoreInFlight else { return }
        await withCheckedContinuation { cachedRestoreWaiters.append($0) }
    }

    /// Secondary providers use this same local restore before any catalog I/O.
    @discardableResult
    func restorePreparedMatches(now: Date = Date()) async -> Bool {
        guard preparedMatches.isEmpty, let profile = activeProfile,
              !disabledProviderIDs.contains(profile.id), let secret = credentials.password(profile.id) else { return false }
        let directory = preparedCacheDirectory
        let requestGeneration = providerGeneration
        let restored = await Task.detached(priority: .userInitiated) {
            let saved = PreparedLiveStore.read(profile: profile, directory: directory)?.compactedForStorage()
            return (saved, PreparedPlaylistSources.open(saved?.playlistSources, secret: secret))
        }.value
        guard !Task.isCancelled, providerGeneration == requestGeneration, activeProfile == profile, credentials.password(profile.id) == secret,
              let saved = restored.0, !profile.isPlaylist || !restored.1.isEmpty else { return false }
        preparedPlaylistURLs = restored.1
        let today = Calendar.current.startOfDay(for: now)
        let games = saved.games.mapValues { $0.filter {
            ($0.isLive || $0.isUpcoming) && ($0.start >= today || now.timeIntervalSince($0.start) < 12 * 60 * 60)
        } }
        let savedGames = Dictionary(games.values.joined().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = Dictionary(saved.matches.compactMap { id, match -> (String, PreparedLiveMatch)? in
            guard let game = savedGames[id], let restored = match.restored(for: game, now: now) else { return nil }
            return (id, restored)
        }, uniquingKeysWith: { first, _ in first })
        // A schedule is useful even when every result is currently unmatched.
        // Publish it before any provider or guide work starts.
        var restoredSchedule = false
        if gamesByLeague.isEmpty, PreparedMatchPolicy.canUse(preparedAt: saved.savedAt, now: now) {
            gamesByLeague = Dictionary(uniqueKeysWithValues: games.compactMap { key, value in
                SportsLeague(rawValue: key).map { ($0, value) }
            })
            scheduleLoadedLeagues = Set(saved.loadedLeagues.compactMap(SportsLeague.init(rawValue:)))
            scheduleDay = today
            didRestoreSchedule = true
            scheduleSnapshotAt = saved.savedAt
            restoredSchedule = true
        }
        guard !matches.isEmpty else {
            #if os(iOS)
            if restoredSchedule { providerOwner?.providerContextsRevision &+= 1 }
            #endif
            return false
        }
        preparedMatches = matches
        dailyPreparedAt = saved.dailyPreparedAt
        var compactStreams: [Int: XtreamStream] = [:]
        var compactPrograms: [String: [CurrentProgram]] = [:]
        var compactCategories: [String: String] = [:]
        for match in matches.values {
            for stream in match.streams { compactStreams[stream.id] = stream }
            compactPrograms.merge(match.programs, uniquingKeysWith: { first, _ in first })
            compactCategories.merge(match.categoryNames, uniquingKeysWith: { first, _ in first })
        }
        if streams.isEmpty {
            streams = compactStreams.values.sorted { $0.id < $1.id }
            categories = compactCategories.map { XtreamCategory(categoryID: $0.key, categoryName: $0.value) }
            programsByChannel = compactPrograms
        }
        for (id, match) in matches {
            if let game = gamesByLeague.values.joined().first(where: { $0.id == id }) {
                gameStreamCache[id] = match.playbackCandidates(for: game, now: now).first
            }
            matchedGameIdentities[id] = match.identity
        }
        #if os(iOS)
        providerOwner?.providerContextsRevision &+= 1
        #endif
        StartupTrace.shared.note("prepared games playable", "\(matches.count) events; full guide not needed")
        return true
    }

    /// Upgrade an existing install without making it wait for another EPG
    /// download or a full matching pass. Only previously selected channels are
    /// checked here; the daily background pass prepares the complete alternatives.
    private func prepareRestoredPrimaryMatches(savedAt: Date) async {
        guard !gameStreamCache.isEmpty else { return }
        let generation = providerGeneration
        let games = gamesByLeague.values.flatMap { $0 }
        let selected = gameStreamCache, programs = programsByChannel, groups = categories
        let now = Date()
        let prepared = await Task.detached(priority: .userInitiated) {
            var result: [String: PreparedLiveMatch] = [:]
            let names = Dictionary(groups.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
            let board = Self.tournamentBoard(games)
            for game in games {
                guard let stream = selected[game.id], game.isLive || game.isUpcoming else { continue }
                let verified = Self.matchingEventChannels(for: game, candidates: [stream],
                    programs: programs, categories: groups, board: board, now: now)
                guard !verified.isEmpty else { continue }
                let evidence = stream.epgChannelID.map { [$0: programs[$0] ?? []] } ?? [:]
                let category = stream.categoryID.map { [$0: names[$0] ?? ""] } ?? [:]
                result[game.id] = PreparedLiveMatch(preparedAt: savedAt, eventStart: game.start,
                    identity: Self.matchIdentity(game), primary: stream, alternatives: verified,
                    programs: evidence, categoryNames: category)
            }
            return result
        }.value
        guard generation == providerGeneration else { return }
        let identities = matchIdentities(now: Date())
        for (id, entry) in prepared where identities[id] == entry.identity { preparedMatches[id] = entry }
        if !preparedMatches.isEmpty {
            persistPreparedMatches()
            await preparedWriteTask?.value
            StartupTrace.shared.note("existing matches prepared", "\(preparedMatches.count) games; no provider request")
        }
    }

    private func persistPreparedMatches() {
        #if os(iOS)
        guard combinedRoot == nil else { return }
        #endif
        guard let profile = activeProfile else { return }
        let identities = matchIdentities(now: Date())
        let snapshot = PreparedLiveSnapshot(version: PreparedLiveSnapshot.version,
            connection: PreparedLiveSnapshot.connection(for: profile), savedAt: Date(), dailyPreparedAt: dailyPreparedAt,
            games: Dictionary(uniqueKeysWithValues: gamesByLeague.map { ($0.key.rawValue, $0.value) }),
            loadedLeagues: Set(scheduleLoadedLeagues.map(\.rawValue)),
            matches: preparedMatches.filter { identities[$0.key] == $0.value.identity })
        let request = PreparedWriteRequest(snapshot: snapshot, profile: profile,
            directory: preparedCacheDirectory, secret: credentials.password(profile.id), sourceURLs: preparedPlaylistURLs)
        preparedWriteTask = preparedWriteQueue.submit(key: profile.id, value: request) { request in
            await Task.detached(priority: .utility) {
                var saved = request.snapshot.compactedForStorage()
                if request.profile.isPlaylist, let secret = request.secret {
                    let ids = Set(saved.matches.values.flatMap(\.streams).map(\.id))
                    let urls = PlaylistCache.read(profileID: request.profile.id, secret: secret)?.urls ?? request.sourceURLs
                    saved.playlistSources = PreparedPlaylistSources.seal(urls.filter { ids.contains($0.key) }, secret: secret)
                }
                if let problem = PreparedLiveStore.write(saved, profileID: request.profile.id, directory: request.directory) {
                    await StartupTrace.shared.note("prepared games not saved", problem)
                }
            }.value
        }
    }

    #if os(tvOS) || os(iOS)
    /// Validate outside the UI actor, then publish provider data and matching
    /// proof in one synchronous step. A tap never sees new guide data paired
    /// with proof from the previous guide. Concurrent guide/channel arrivals
    /// retry against the newest evidence rather than restoring retired feeds.
    private func installProviderEvidence(streams incomingStreams: [XtreamStream]? = nil,
        categories incomingCategories: [XtreamCategory]? = nil,
        programs incomingPrograms: [String: [CurrentProgram]]? = nil,
        generation: UUID, checkGuide: Bool, install: () -> Void) async -> Bool {
        while providerGeneration == generation, !Task.isCancelled {
            let revision = (preparedMatchesRevision, streamsRevision, guideRevision, providerEvidenceRevision)
            let matches = preparedMatches
            let channels = incomingStreams ?? streams
            let groups = incomingCategories ?? categories
            let programs = incomingPrograms ?? programsByChannel
            let games = Dictionary(gamesByLeague.values.joined().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let board = Self.tournamentBoard(Array(games.values))
            let result = await Task.detached(priority: .userInitiated) {
                PreparedMatchReconciliation(matches: matches, streams: channels,
                    categories: groups, programs: programs, checkGuide: checkGuide) { id, saved, candidates in
                    guard let game = games[id] else { return nil }
                    return Self.recheck(saved, game: game, candidates: candidates, programs: programs,
                                        categories: groups, board: board, preparedAt: checkGuide ? Date() : saved.preparedAt)
                }
            }.value
            guard providerGeneration == generation, !Task.isCancelled else { return false }
            guard revision == (preparedMatchesRevision, streamsRevision, guideRevision, providerEvidenceRevision) else { continue }
            install()
            providerEvidenceRevision &+= 1
            if !result.changedIDs.isEmpty {
                preparedMatches = result.matches
                eventsNeedingPreparation.formUnion(result.changedIDs)
                for id in result.changedIDs {
                    let kept = result.matches[id]
                    gameStreamCache[id] = kept?.primary
                    matchedGameIdentities[id] = kept?.identity
                    gameMatchSignatures[id] = nil
                    fastValidatedGameIDs.remove(id)
                }
                eventChannelCache = [:]
                persistPreparedMatches()
            }
            return true
        }
        return false
    }
    #endif

    private func refreshInBackground(topUp: Bool = false) {
        guard automaticRefreshes, backgroundRefresh == nil, !libraryRefreshInFlight,
              let profileID = activeProfile?.id else { return }
        let now = Date()
        if let attempted = lastBackgroundRefreshAttempt, attempted <= now,
           now.timeIntervalSince(attempted) < Self.backgroundRefreshWait(afterFailures: failedBackgroundRefreshes) { return }
        let dailyDue = PreparedMatchPolicy.needsRefresh(preparedAt: dailyPreparedAt, now: Date())
        let plan = ProviderPreparationPlan(topUp: topUp, libraryFresh: isLibraryFresh,
            guideFresh: isGuideFresh, dailyDue: dailyDue, indexReady: sportsIndexReady)
        // The channel list and the guide come together, every time. A channel finds its
        // listings by the guide id the channel list gives it, and providers
        // change those ids: a new guide read against a channel list hours
        // older left about a tenth of the channels with nothing, until a
        // refresh by hand fetched both.
        let guideDue = plan.guide || plan.channels, channelsDue = plan.channels || plan.guide
        guard channelsDue || guideDue || plan.prepare else { return }
        lastBackgroundRefreshAttempt = now
        let requestGeneration = providerGeneration
        backgroundRefresh = Task { [weak self] in
            if channelsDue || guideDue {
                await self?.refreshLibrary(forceGuide: guideDue, refreshChannels: channelsDue, invalidatesSession: !topUp)
                if let self, self.providerGeneration == requestGeneration {
                    let missed = (channelsDue && !self.isLibraryFresh) || (guideDue && !self.isGuideFresh)
                    self.failedBackgroundRefreshes = missed ? self.failedBackgroundRefreshes + 1 : 0
                }
            } else if let self {
                // Daily preparation uses fresh local inputs. It neither opens
                // another provider request nor announces a data download.
                if self.sportsIndexReady { await self.rebuildGameStreamCache() }
                else { await self.rebuildProfessionalStreams() }
            }
            guard let self, self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID else { return }
            self.backgroundRefresh = nil
        }
    }

    /// A game's channel list came up empty while the viewer is looking at
    /// it: ask the provider once for its channel list -- and its guide, if
    /// that is over an hour old -- and match again. A provider often renames
    /// an event channel ("NBA 05") for the game only shortly before it
    /// starts. Only for a game live or starting within half an hour, only
    /// once a game, and only because someone opened the list: nothing asks
    /// on its own. Returns whether it asked.
    @discardableResult
    func checkProviderOnce(for game: SportsGame) async -> Bool {
        let current = gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
        #if os(iOS)
        // Combined playlists: each provider is asked from its own context,
        // as `eventChannels(for:)` looks through each.
        if combinedRoot != nil {
            var asked = false
            for context in enabledProfiles.compactMap({ combinedProviderContexts[$0.id] }) {
                if await context.checkProviderOnce(for: current) { asked = true }
            }
            return asked
        }
        #endif
        let now = Date()
        guard current.isLive || (current.isUpcoming && current.start.timeIntervalSince(now) < 30 * 60),
              activeProfile != nil, !libraryRefreshInFlight,
              providerChecks.insert(game.id).inserted else { return false }
        #if os(iOS)
        guard !preparationSuspended else { return false }
        #endif
        let guideIsOld = guideUpdatedAt.map { now.timeIntervalSince($0) > 60 * 60 } ?? true
        await refreshLibrary(forceGuide: guideIsOld, refreshChannels: true, invalidatesSession: false)
        return true
    }

    /// How long a background refresh waits after the last one. Two minutes,
    /// doubling with each that failed, to an hour. A provider that kept
    /// failing -- down, overloaded, or unhappy with the account -- was asked
    /// for its whole channel list and guide every two minutes for as long as
    /// the app stayed open, which is how an account gets flagged.
    nonisolated static func backgroundRefreshWait(afterFailures failures: Int) -> TimeInterval {
        min(3600, 120 * pow(2, Double(min(max(failures, 0), 5))))
    }

    /// Maintenance runs while active and on resume. Suspension never makes
    /// saved playback wait for a missed refresh.
    func refreshProviderIfNeeded() {
        #if os(iOS)
        guard !preparationSuspended else { return }
        #else
        guard !isLivePlaybackActive else { return }
        #endif
        guard !bootstrapInFlight, didRestoreProviderCache else { return }
        refreshInBackground()
    }

    #if os(tvOS)
    @ObservationIgnored private var livePlaybackSessions: Set<UUID> = []
    var isLivePlaybackActive: Bool { !livePlaybackSessions.isEmpty }

    /// Pauses heavy provider catalog/EPG downloads and full-catalog channel
    /// matching while full-screen live video is playing so the player keeps
    /// full network and CPU headroom on Apple TV.
    @discardableResult
    func beginLivePlaybackSession() -> UUID {
        let token = UUID()
        livePlaybackSessions.insert(token)
        return token
    }

    func endLivePlaybackSession(_ token: UUID) {
        livePlaybackSessions.remove(token)
    }
    #endif

    #if os(iOS)
    /// Leaving the app stops disposable CPU work without retiring saved feeds
    /// or touching a video/PiP session. Resume uses the retained provider data.
    func setPreparationSuspended(_ suspended: Bool) {
        if let combinedRoot { combinedRoot.setPreparationSuspended(suspended); return }
        preparationSuspended = suspended
        if suspended {
            mobileSportsWork.cancel()
            mobileMatchingQueue.cancel()
            schedulePreparation.cancel()
            combinedCatalogBuild?.task.cancel()
            combinedCatalogBuild = nil
            refreshProgress.cancel()
        }
        for context in providerContexts.values { context.setPreparationSuspended(suspended) }
    }
    #endif

    func reload() async {
        #if os(iOS)
        if let combinedRoot {
            await MobileProviderCatalog.shared.invalidate()
            await combinedRoot.reload()
            _ = await combinedRoot.combinedGuide()
            return
        }
        #endif
        guard !isSwitchingProfile else { return }
        dailyPreparedAt = nil
        if automaticRefreshes { refreshSchedule() }
        // Asked for by hand: the other providers are read again in full too.
        await MobileProviderCatalog.shared.invalidate()
        await refreshLibrary(forceGuide: true)
    }

    // `invalidatesSession` is what makes startup withhold playback until a fetch
    // has happened this session, because providers recycle numbered event stream
    // IDs. A later top-up is replacing already validated data rather than waiting
    // for its first fetch, so it leaves that gate alone and keeps the matches up.
    private func refreshLibrary(forceGuide: Bool, refreshChannels: Bool = true,
                                invalidatesSession: Bool = true) async {
        guard !libraryRefreshInFlight,
              let profile = activeProfile, !disabledProviderIDs.contains(profile.id),
              let password = credentials.password(profile.id) else { return }
        let requestGeneration = providerGeneration
        libraryRefreshInFlight = true
        defer {
            if providerGeneration == requestGeneration {
                libraryRefreshInFlight = false
                refreshProgress.settle()
            }
            #if os(iOS)
            providerOwner?.providerContextsRevision &+= 1
            #endif
        }
        // Said in the pop-up when the app sets out to bring everything up to
        // date. A top-up behind a game about to start runs every two minutes
        // while it waits for that game's channel; announcing each of those
        // would be a pop-up that never went away.
        if invalidatesSession {
            var steps: [DataRefreshProgress.Step] = [.matching]
            if refreshChannels { steps.append(.channels) }
            if forceGuide && !isGuideLoading { steps += [.guide, .guideReading] }
            refreshProgress.plan(steps, profile: profile.id)
        }
        if refreshChannels && invalidatesSession {
            channelsValidatedThisSession = false
            fastValidatedGameIDs = []
        }
        if forceGuide && invalidatesSession { guideValidatedThisSession = false }
        // Set only when they change: a refresh for a game still looking for
        // its channel runs every two minutes around its start, and each
        // change redraws whatever watches the library.
        let loading = refreshChannels && streams.isEmpty
        if isLoading != loading { isLoading = loading }
        if errorMessage != nil { errorMessage = nil }
        let client = XtreamClient(profile: profile, password: password, session: providerSession)
        let oldGuideRevision = guideRevision
        // One index build after both responses, with saved playback usable for
        // the entire download. Neither response starts an overlapping build.
        let guideTask = forceGuide
            ? refreshGuide(client: client, profileID: profile.id, rebuildsIndex: !refreshChannels) : nil
        guard refreshChannels else {
            await guideTask?.value
            guard providerGeneration == requestGeneration else { return }
            if !sportsIndexReady { await rebuildProfessionalStreams() }
            else { await rebuildGameStreamCache() }
            return
        }
        let progress = refreshProgress
        let channelWork = progress.start(.channels)
        defer { progress.finish(channelWork) }
        do {
            // nil back means the server sent the same bytes as last time, so
            // there is nothing to decode and nothing to compare -- which on a
            // provider with tens of thousands of channels is most of what a
            // refresh used to do. The policy decides whether the app has
            // earned the right to ask that cheap question at all.
            let trace = StartupTrace.shared
            let keepDuplicates = Self.showsDuplicateChannels(in: profileDefaults)
            let answers = try await trace.measure("fetch channel list") {
                async let loadedCategories = client.categories(
                    ifChangedFrom: LibraryCachePolicy.digest(categoriesDigest,
                                                             whenHolding: !categories.isEmpty),
                    keepDuplicates: keepDuplicates)
                // The list of channels is the bulk of this, and what the
                // percentage follows; the categories are a few kilobytes.
                async let loadedStreams = client.streams(
                    ifChangedFrom: LibraryCachePolicy.digest(streamsDigest,
                                                             whenHolding: !streams.isEmpty),
                    keepDuplicates: keepDuplicates,
                    progress: {
                        guard self.providerGeneration == requestGeneration else { return }
                        progress.download(channelWork, $0)
                    })
                return try await (loadedCategories, loadedStreams)
            }
            let (freshCategories, freshStreams) = answers
            // The digest saves parsing these, never downloading them, so the
            // size is recorded either way -- it is the number that says
            // whether the next thing worth doing is at the HTTP level.
            trace.note("channel list downloaded",
                       "\(StartupTrace.size(freshCategories.bytes + freshStreams.bytes)), "
                       + (freshStreams.payload == nil ? "unchanged" : "changed"))
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            // Different bytes still need the old comparison: a server can
            // reorder a list, or restate it, without changing what it says.
            let oldCategories = categories
            let oldStreams = streams
            let newCategories = freshCategories.payload
            let newStreams = freshStreams.payload
            let changes = await trace.measure("compare channel list") {
                await Task.detached(priority: .userInitiated) {
                    let oldByID = Dictionary(oldStreams.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let oldGroups = Dictionary(oldCategories.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
                    let groups = Dictionary((newCategories?.value ?? oldCategories).map { ($0.id, $0.matchingName) },
                                            uniquingKeysWith: { first, _ in first })
                    let changedIDs = Set((newStreams?.value ?? oldStreams).filter { fresh in
                        guard let old = oldByID[fresh.id] else { return true }
                        return !DailyCachePolicy.isSameChannelSlot(cachedID: old.id, freshID: fresh.id,
                            cachedName: old.name, freshName: fresh.name,
                            cachedEPG: old.epgChannelID, freshEPG: fresh.epgChannelID)
                            || old.categoryID != fresh.categoryID || old.streamType != fresh.streamType
                            || oldGroups[old.categoryID ?? ""] != groups[fresh.categoryID ?? ""]
                    }.map(\.id))
                    return (newCategories.map { $0.value != oldCategories } ?? false,
                            newStreams.map { $0.value != oldStreams } ?? false, changedIDs)
                }.value
            }
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            // Playlist decryption/decoding can be as large as the channel list.
            let playlistURLs = profile.isPlaylist ? await Task.detached(priority: .userInitiated) {
                PlaylistCache.read(profileID: profile.id, secret: password)?.urls
            }.value : nil
            guard await installProviderEvidence(streams: newStreams?.value,
                categories: newCategories?.value, generation: requestGeneration, checkGuide: false, install: {
                    if let newCategories { categoriesDigest = newCategories.digest }
                    if let newStreams { streamsDigest = newStreams.digest }
                    if changes.0, let newCategories { categories = newCategories.value }
                    if changes.1, let newStreams {
                        guideListCache = nil
                        streams = newStreams.value
                    }
                    if changes.0 || changes.1 {
                        sportsIndexReady = false
                        indexGeneration = UUID()
                        matchGeneration = UUID()
                    }
                    libraryUpdatedAt = Date()
                    hasFullCatalog = true
                    didRestoreProviderCache = true
                    if let playlistURLs { preparedPlaylistURLs = playlistURLs }
                    channelsValidatedThisSession = true
                }) else { return }
            if isLoading { isLoading = false }
            // Input is now installed. Track the current index/match operations
            // separately, so an obsolete overlapping pass cannot hold this open.
            progress.finish(channelWork)
            // The guide is a hundred megabytes behind this list. An event
            // channel named for its game needs no guide to be found, so games
            // still without a channel are looked for now; the pass after the
            // guide arrives checks them, and settles the rest.
            if guideTask != nil, isGuideLoading, !sportsIndexReady, hasUnpreparedGames {
                await rebuildProfessionalStreams()
                guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            }
            await guideTask?.value
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            if changes.0 || changes.1 || oldGuideRevision != guideRevision || !sportsIndexReady {
                await trace.measure("rebuild sports index", detail: "channel list changed",
                                    { await rebuildProfessionalStreams(changedStreamIDs: changes.2) })
            } else { await rebuildGameStreamCache() }
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            if !channelsValidatedThisSession { channelsValidatedThisSession = true }
            await promoteCachedMatchesIfSafe()
            guard providerGeneration == requestGeneration else { return }
            if isLoading { isLoading = false }
            saveCache(profileID: profile.id)
        } catch {
            progress.fail(channelWork)
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            if isLoading { isLoading = false }
            if streams.isEmpty { errorMessage = error.localizedDescription }
            await guideTask?.value
            guard providerGeneration == requestGeneration, activeProfile?.id == profile.id else { return }
            if hasFullCatalog, oldGuideRevision != guideRevision { await rebuildProfessionalStreams() }
        }
    }

    /// Returns the task doing the work, so a caller that is about to rebuild
    /// the index can wait for the guide first.
    ///
    /// The channel list and the guide arrive seconds apart, and each used to
    /// rebuild the index on arrival: two full builds per launch, the first of
    /// them thrown away by the generation token the moment the second landed.
    @discardableResult
    private func refreshGuide(client: XtreamClient, profileID: UUID,
                              rebuildsIndex: Bool = true) -> Task<Void, Never>? {
        guard !isGuideLoading else { return guideRefresh }
        let requestGeneration = providerGeneration
        isGuideLoading = true
        let progress = refreshProgress
        let guideWork = progress.start(.guide)
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID { self.isGuideLoading = false }
                progress.finish(guideWork)
            }
            // Keep the last good guide and its timestamp when a refresh fails.
            // A thrown error and an unchanged guide are different answers: the
            // first leaves the timestamp alone, the second moves it on, because
            // the server did answer and it said nothing has changed.
            let trace = StartupTrace.shared
            let answer: XtreamAnswer<[String: [CurrentProgram]]>
            // As above: an empty guide cannot be left unchanged.
            let ask = LibraryCachePolicy.digest(self.guideDigest,
                                                whenHolding: !self.programsByChannel.isEmpty)
            do {
                // This covers the download and, when the bytes are new, the
                // XMLTV parse. Two very different costs, so the note below
                // says which one was paid.
                answer = try await trace.measure("fetch guide") {
                    try await client.programsToday(ifChangedFrom: ask, progress: { update in
                        guard self.providerGeneration == requestGeneration else { return }
                        progress.download(guideWork, update)
                    })
                }
            } catch {
                progress.fail(guideWork)
                return
            }
            trace.note("guide downloaded",
                       "\(StartupTrace.size(answer.bytes)), "
                       + (answer.payload == nil ? "unchanged — not parsed" : "parsed"))
            guard self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID else { return }
            let previousPrograms = self.programsByChannel
            let incoming = answer.payload
            let changed = await Task.detached(priority: .userInitiated) {
                incoming.map { previousPrograms != $0.value } ?? false
            }.value
            guard await self.installProviderEvidence(programs: incoming?.value,
                generation: requestGeneration, checkGuide: true, install: {
                    if let incoming {
                        self.guideDigest = incoming.digest
                        self.guideChannelCount = incoming.value.count
                    }
                    if changed, let incoming {
                        self.programsByChannel = incoming.value
                        self.sportsIndexReady = false
                        self.indexGeneration = UUID()
                        self.matchGeneration = UUID()
                    }
                    self.guideUpdatedAt = Date()
                    self.hasFullGuide = true
                    self.guideValidatedThisSession = true
                }) else { return }
            progress.finish(guideWork)
            if changed && rebuildsIndex {
                await trace.measure("rebuild sports index", detail: "guide changed",
                                    { await self.rebuildProfessionalStreams() })
            }
            guard self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID else { return }
            if !self.guideValidatedThisSession { self.guideValidatedThisSession = true }
            self.saveCache(profileID: profileID)
        }
        guideRefresh = task
        return task
    }

    private var isGuideFresh: Bool {
        guard hasFullGuide, let guideUpdatedAt else { return false }
        return Calendar.current.isDate(guideUpdatedAt, inSameDayAs: Date())
            && Date().timeIntervalSince(guideUpdatedAt) < guideLifetime
    }

    private var isLibraryFresh: Bool {
        guard hasFullCatalog, !streams.isEmpty, let libraryUpdatedAt else { return false }
        return Date().timeIntervalSince(libraryUpdatedAt) < libraryLifetime
    }

    private var channelsSignature: String {
        LibraryCachePolicy.channelsSignature(categoriesDigest: categoriesDigest,
                                             streamsDigest: streamsDigest,
                                             guideDigest: guideDigest,
                                             hasIndex: sportsIndexReady)
    }

    private var guideSignature: String {
        LibraryCachePolicy.guideSignature(guideDigest: guideDigest)
    }

    private func saveCache(profileID: UUID) {
        guard activeProfile?.id == profileID else { return }
        #if os(iOS)
        if combinedRoot != nil { return }
        // The playing provider's context in a combined guide only mirrors
        // the root, which owns that provider's files. Saving, it wrote the
        // copy it took at launch -- the guide from before the root's new one
        // arrived -- over the new one, and the next launch read a guide that
        // left part of the provider's channels empty until a refresh by hand.
        if let owner = providerOwner, owner.activeProfile?.id == profileID { return }
        #endif
        let now = Date()
        let identities = matchIdentities(now: now)
        // Always written: every one of these changes on every refresh, which
        // is the whole reason they were moved out of the big files.
        let state = LibraryState(
            guideUpdatedAt: guideUpdatedAt,
            libraryUpdatedAt: libraryUpdatedAt,
            matchCacheVersion: 2,
            dailyMatches: DailyGameMatches(savedAt: now, identities: matchedGameIdentities,
                channels: gameStreamCache.filter { key, _ in
                    identities[key] != nil && identities[key] == matchedGameIdentities[key]
                }),
            categoriesDigest: categoriesDigest,
            streamsDigest: streamsDigest,
            guideDigest: guideDigest,
            channelFormat: Self.channelFormat,
            guideChannelCount: guideChannelCount
        )
        lastSavedMatchIdentities = identities
        lastSavedMatchDay = now

        // Written only when they would say something new.
        var channels: ChannelCache?
        if LibraryCachePolicy.needsWriting(signature: channelsSignature, lastWritten: savedChannelsDigest) {
            let index: SportsIndex? = sportsIndexReady
                ? SportsIndex(professional: professionalStreams, leagues: leagueStreamCache) : nil
            channels = ChannelCache(categories: categories, streams: streams, sportsIndex: index)
        }
        // Never a partial guide over a whole one: a copy holding only the
        // matched games' listings, saved, came back at the next launch as
        // the guide, with most channels empty and nothing due to fix it.
        let guide: [String: [CurrentProgram]]? = !guideIsPartial && LibraryCachePolicy.needsWriting(
            signature: guideSignature, lastWritten: savedGuideDigest)
            ? programsByChannel : nil
        savedChannelsDigest = channelsSignature
        savedGuideDigest = guideSignature
        let retireLegacy = legacyCacheNeedsRetiring
        legacyCacheNeedsRetiring = false

        let previousWrite = cacheWriteTask
        cacheWriteTask = Task.detached(priority: .utility) {
            await previousWrite?.value
            if let channels, (try? ChannelArchive.encode(channels)
                .write(to: Self.channelsURL(profileID: profileID), options: .atomic)) != nil {
                try? FileManager.default.removeItem(at: Self.oldChannelsURL(profileID: profileID))
            }
            if let guide, (try? GuideArchive.encode(guide)
                .write(to: Self.guideURL(profileID: profileID), options: .atomic)) != nil {
                try? FileManager.default.removeItem(at: Self.oldGuideURL(profileID: profileID))
            }
            Self.write(state, to: Self.stateURL(profileID: profileID))
            // Only once the three that replace it are on disk.
            if retireLegacy {
                try? FileManager.default.removeItem(at: Self.cacheURL(profileID: profileID))
            }
        }
    }

    nonisolated private static func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // Someone is looking at an empty screen while these are read. At a lower
    // priority the system may give them to its slowest cores.
    nonisolated private static func readHead(profileID: UUID) async -> RestoredLibrary? {
        await Task.detached(priority: .userInitiated) {
            let decoder = JSONDecoder()
            // An earlier version's file first, for the reason `readGuide` gives.
            let old = (try? Data(contentsOf: oldChannelsURL(profileID: profileID)))
                .flatMap { try? decoder.decode(ChannelCache.self, from: $0) }
            if let channels = old ?? (try? Data(contentsOf: channelsURL(profileID: profileID), options: .mappedIfSafe))
                .flatMap(ChannelArchive.decode) {
                let state = (try? Data(contentsOf: stateURL(profileID: profileID)))
                    .flatMap { try? decoder.decode(LibraryState.self, from: $0) }
                return RestoredLibrary(channels: channels, state: state, guide: nil, isOldFile: old != nil)
            }
            guard let data = try? Data(contentsOf: cacheURL(profileID: profileID)),
                  let legacy = try? decoder.decode(LibraryCache.self, from: data) else { return nil }
            return RestoredLibrary(
                channels: ChannelCache(categories: legacy.categories, streams: legacy.streams,
                                       sportsIndex: legacy.sportsIndex),
                state: LibraryState(guideUpdatedAt: legacy.guideUpdatedAt,
                                    libraryUpdatedAt: legacy.libraryUpdatedAt,
                                    matchCacheVersion: legacy.matchCacheVersion,
                                    dailyMatches: legacy.dailyMatches,
                                    // A one-file cache predates digests, so the
                                    // next refresh fetches and compares as it
                                    // always did, and records them for the one
                                    // after that.
                                    categoriesDigest: nil, streamsDigest: nil, guideDigest: nil),
                guide: legacy.programsByChannel,
                isOldFile: true
            )
        }.value
    }

    /// A matched game's saved listing laid over a channel's kept listings.
    /// A prepared match keeps only the one programme that proves its game,
    /// and putting that in place of the channel's whole day left every
    /// matched channel -- most sports channels, on both providers -- with a
    /// single show and empty hours in the Guide after each launch, until a
    /// refresh by hand downloaded the guide again. The rest of the day stays;
    /// only listings the saved one overlaps give way to it.
    nonisolated static func layEvidence(_ evidence: [CurrentProgram], over listings: [CurrentProgram]) -> [CurrentProgram] {
        guard !evidence.isEmpty else { return listings }
        let kept = listings.filter { listing in
            !evidence.contains { $0.start < listing.end && listing.start < $0.end }
        }
        return (kept + evidence).sorted { $0.start < $1.start }
    }

    /// Writing the guide removes the older file, so where there is one it was
    /// written last: by a version before this, or by one gone back to.
    nonisolated private static func readGuide(profileID: UUID) async -> (programs: [String: [CurrentProgram]], isOldFile: Bool)? {
        await Task.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: oldGuideURL(profileID: profileID)),
               let guide = try? JSONDecoder().decode(GuideCache.self, from: data) {
                return (guide.programsByChannel, true)
            }
            guard let data = try? Data(contentsOf: guideURL(profileID: profileID), options: .mappedIfSafe) else { return nil }
            return GuideArchive.decode(data).map { ($0, false) }
        }.value
    }

    nonisolated private static func cacheDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    /// The last good schedule, for a cold start before the feed answers. A
    /// file, not a preference: preferences are read whole at launch and
    /// written whole on every save, and this changes with every score.
    nonisolated private static func scheduleURL() -> URL {
        cacheDirectory().appendingPathComponent("lineup-schedule.json")
    }

    /// The one-file cache written by every version before the split.
    nonisolated private static func cacheURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString).json")
    }

    nonisolated private static func channelsURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString)-channels.bin")
    }

    nonisolated private static func oldChannelsURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString)-channels.json")
    }

    nonisolated private static func guideURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString)-guide.bin")
    }

    nonisolated private static func oldGuideURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString)-guide.json")
    }

    nonisolated private static func stateURL(profileID: UUID) -> URL {
        cacheDirectory().appendingPathComponent("lineup-\(profileID.uuidString)-state.json")
    }

    nonisolated private static func removeCaches(profileID: UUID) {
        PlaylistCache.remove(profileID: profileID)
        let manager = FileManager.default
        for url in [cacheURL(profileID: profileID), channelsURL(profileID: profileID), oldChannelsURL(profileID: profileID),
                    guideURL(profileID: profileID), oldGuideURL(profileID: profileID), stateURL(profileID: profileID)] {
            try? manager.removeItem(at: url)
        }
    }

    func streams(for league: SportsLeague) -> [XtreamStream] {
        leagueStreamCache[league] ?? []
    }

    /// For the channel picker on a tennis match: the channels showing its
    /// tournament now, then any showing tennis -- where someone choosing a
    /// different feed would look first.
    func tennisCoverage(for game: SportsGame, now: Date = Date()) -> [XtreamStream] {
        guard game.league.isTennis else { return [] }
        let tournament = Self.tournamentWords(game.tennisTournament) + Self.tournamentWords(game.tennisCity)
        var ranked: [(stream: XtreamStream, score: Int)] = []
        for stream in streams(for: game.league) {
            let name = stream.name.lowercased()
            guard !["replay", "classic", "highlights", "radio"].contains(where: name.contains) else { continue }
            let showing = (programsByChannel[stream.epgChannelID ?? ""] ?? [])
                .filter { $0.start <= now && now < $0.end }
                .map { ($0.title + " " + $0.detail).lowercased() }.joined(separator: " ")
            var score = 0
            if !tournament.isEmpty, tournament.contains(where: showing.contains) { score += 4 }
            if showing.contains("tennis") || showing.contains("atp") || showing.contains("wta") { score += 2 }
            if name.contains("tennis") { score += 1 }
            if score > 0 { ranked.append((stream, score)) }
        }
        return ranked.sorted { $0.score == $1.score ? $0.stream.id < $1.stream.id : $0.score > $1.score }
            .prefix(6).map(\.stream)
    }

    /// A listing from the archive rather than the tennis being played: a
    /// classic, a replay, highlights, a preview, or a season other than this
    /// one -- "2025 Shanghai Masters Final" in 2026. Around New Year either
    /// neighbouring season can be current: the United Cup starts in
    /// December under the next year's name.
    nonisolated static func isArchive(_ listing: ProfessionalChannelMatcher.PreparedListing,
                                      season: Int, start: Date) -> Bool {
        let archive = [" classic ", " classics ", " replay ", " encore ", " rewind ", " highlights ",
                       " best of ", " flashback ", " preview ", " review ", " recap ", " documentary ",
                       " rebroadcast ", " re air "]
        if archive.contains(where: listing.text.contains) { return true }
        let month = Calendar.current.component(.month, from: start)
        let years = listing.text.split(separator: " ").compactMap { Int($0) }.filter { (1968...2100).contains($0) }
        return years.contains { year in
            guard year != season else { return false }
            let turnOfYear = (month == 12 && year == season + 1) || (month == 1 && year == season - 1)
            return !turnOfYear
        }
    }

    /// What a listing would call a tournament: "Rolex Shanghai Masters" is
    /// "shanghai"; "US Open" has no word of its own, so it is the name.
    nonisolated static func tournamentWords(_ venue: String?) -> [String] {
        var name = (venue ?? "").components(separatedBy: " \u{00B7} ").first?.lowercased() ?? ""
        // "... presented by Ecotrans Group": the sponsor is not the event.
        if let sponsor = name.range(of: " presented by ") { name = String(name[..<sponsor.lowerBound]) }
        let common: Set<String> = ["open", "masters", "championships", "championship", "cup", "tennis", "rolex",
                                   "mutua", "presented", "classic", "international", "internationals", "grand", "prix",
                                   "trophy", "tournament", "final", "finals", "with", "the", "women", "womens",
                                   "mens", "ladies", "tour", "series", "group", "city", "citta", "della", "pace"]
        let words = name.components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 4 && !common.contains($0) }
        if !words.isEmpty { return words }
        let whole = name.trimmingCharacters(in: .whitespaces)
        return whole.isEmpty ? [] : [whole]
    }

    func games(for league: SportsLeague?) -> [SportsGame] {
        let games = league.map { gamesByLeague[$0] ?? [] } ?? SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }
        return games.filter { ($0.isLive || $0.isUpcoming) && isListed($0) }.sorted { $0.start < $1.start }
    }

    private static let scheduleDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    static func scheduleDayKey(for date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Returns all games (live, upcoming, and final) for a specific calendar day.
    /// Today and Tomorrow read directly from the live `gamesByLeague` store with zero
    /// extra network calls; past and future days read from `dayGamesCache` populated
    /// on demand via `loadGamesIfNeeded(forDay:)`.
    func games(forDay date: Date, hiddenLeagues: Set<SportsLeague> = []) -> [SportsGame] {
        dayPool(for: date)
            .filter { !hiddenLeagues.contains($0.league) && isListed($0) }
            .sorted { lhs, rhs in
                if lhs.isLive != rhs.isLive { return lhs.isLive }
                if lhs.isUpcoming != rhs.isUpcoming { return lhs.isUpcoming }
                return lhs.start < rhs.start
            }
    }

    /// Every game known for a day, unfiltered and unsorted.
    private func dayPool(for date: Date) -> [SportsGame] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart

        let pool: [SportsGame]
        if calendar.isDateInToday(dayStart) {
            pool = SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }.filter {
                $0.isLive || ($0.start >= dayStart && $0.start < dayEnd)
            }
        } else if calendar.isDateInTomorrow(dayStart) {
            pool = SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }.filter {
                $0.start >= dayStart && $0.start < dayEnd
            }
        } else {
            let key = Self.scheduleDayKey(for: dayStart)
            let cached = dayGamesCache[key]?.games ?? [:]
            pool = SportsLeague.allCases.flatMap { cached[$0] ?? [] }
        }
        return pool
    }

    /// Whether a day already has games in memory (no network fetch triggered).
    /// Stops at the first listed game instead of sorting the day.
    func hasKnownGames(forDay date: Date, hiddenLeagues: Set<SportsLeague> = []) -> Bool {
        dayPool(for: date).contains { !hiddenLeagues.contains($0.league) && isListed($0) }
    }

    func isLoadingDay(_ date: Date) -> Bool {
        loadingDayKeys.contains(Self.scheduleDayKey(for: date))
    }

    /// Loads a non-Today/Tomorrow day's schedule on demand. Days are kept
    /// between launches and fetched again only when they can have changed:
    /// a day that ended hours ago never, yesterday every half hour, a day
    /// ahead every hour. Safe to call repeatedly.
    func loadGamesIfNeeded(forDay date: Date) {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        if calendar.isDateInToday(dayStart) || calendar.isDateInTomorrow(dayStart) { return }

        let key = Self.scheduleDayKey(for: dayStart)
        guard dayFetchTasks[key] == nil else { return }
        if let cached = dayGamesCache[key], Self.isDayFresh(dayStart, fetchedAt: cached.fetchedAt) { return }

        loadingDayKeys.insert(key)
        dayFetchTasks[key] = Task { [weak self] in
            await self?.readSavedDays()
            guard let self else { return }
            defer {
                self.loadingDayKeys.remove(key)
                self.dayFetchTasks.removeValue(forKey: key)
            }
            if let cached = self.dayGamesCache[key], Self.isDayFresh(dayStart, fetchedAt: cached.fetchedAt) { return }
            let snapshot = await SportsScheduleClient().games(forDay: dayStart)
            // A fetch where part of the schedule didn't answer keeps the
            // games already in hand; with none, it is shown but not saved,
            // and tried again the next time the day is opened.
            guard !snapshot.loadedLeagues.isEmpty, snapshot.errorMessage == nil else {
                if (self.dayGamesCache[key]?.fetchedAt ?? .distantPast) == .distantPast {
                    self.dayGamesCache[key] = (.distantPast, snapshot.games)
                }
                return
            }
            self.dayGamesCache[key] = (Date(), snapshot.games)
            self.saveDays()
        }
    }

    nonisolated private static func isDayFresh(_ dayStart: Date, fetchedAt: Date, now: Date = Date()) -> Bool {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let age = now.timeIntervalSince(fetchedAt)
        guard dayStart < today else { return age < 60 * 60 }
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        // Fetched once the day's last games were long over: final.
        if fetchedAt.timeIntervalSince(dayEnd) > 6 * 60 * 60 { return true }
        return age < 30 * 60
    }

    nonisolated private static func savedDaysURL() -> URL {
        cacheDirectory().appendingPathComponent("lineup-schedule-days.json")
    }

    /// The days on the Sports tab's bar: four back, six ahead.
    nonisolated private static func isOnDayBar(_ day: Date, now: Date = Date()) -> Bool {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -4, to: today),
              let last = calendar.date(byAdding: .day, value: 6, to: today) else { return false }
        return day >= first && day <= last
    }

    /// Puts the days saved last time in hand, so the day bar's dots show
    /// before any of them is opened.
    func restoreSavedDays() {
        guard savedDaysRead == nil else { return }
        Task { await readSavedDays() }
    }

    private func readSavedDays() async {
        if savedDaysRead == nil {
            let location = Self.savedDaysURL()
            savedDaysRead = Task { @MainActor [weak self] in
                let saved = await Task.detached(priority: .utility) { () -> [String: SavedScheduleDay]? in
                    guard let data = try? Data(contentsOf: location) else { return nil }
                    return try? JSONDecoder().decode([String: SavedScheduleDay].self, from: data)
                }.value
                guard let self, let saved else { return }
                for (key, entry) in saved where Self.isOnDayBar(entry.day) {
                    // What this launch already fetched is newer.
                    guard (self.dayGamesCache[key]?.fetchedAt ?? .distantPast) < entry.fetchedAt else { continue }
                    let games = Dictionary(uniqueKeysWithValues: entry.games.compactMap { raw, games in
                        SportsLeague(rawValue: raw).map { ($0, games) }
                    })
                    self.dayGamesCache[key] = (entry.fetchedAt, games)
                }
            }
        }
        await savedDaysRead?.value
    }

    private func saveDays() {
        var value: [String: SavedScheduleDay] = [:]
        let formatter = Self.scheduleDayFormatter
        formatter.timeZone = .current
        for (key, entry) in dayGamesCache where entry.fetchedAt != .distantPast {
            guard let day = formatter.date(from: key), Self.isOnDayBar(day) else { continue }
            value[key] = SavedScheduleDay(day: day, fetchedAt: entry.fetchedAt,
                games: Dictionary(uniqueKeysWithValues: entry.games.map { ($0.key.rawValue, $0.value) }))
        }
        let location = Self.savedDaysURL()
        _ = dayWrites.submit(key: location, value: value) { value in
            await Task.detached(priority: .utility) {
                Self.write(value, to: location)
            }.value
        }
    }

    /// Whether a game has a card of its own.
    ///
    /// Every game does but tennis. A day of tennis is sixty matches on a
    /// dozen courts across several tournaments, and the channels carry
    /// tournaments, not courts. Listed as they come, most of those cards
    /// could only open the picker. So tennis lists only what will play:
    /// one card for each tournament a channel is showing, and a match of
    /// its own only where a channel names that match.
    func isListed(_ game: SportsGame) -> Bool {
        guard game.league.isTennis else { return true }
        return stream(for: game) != nil
    }

    // `includeTomorrow: false` is for frequent, light-weight callers (e.g. a live-score
    // poll) that only need today's slate refreshed. Tomorrow's already-known games are
    // preserved rather than dropped, and are still refetched on their own lifetime.
    func refreshSchedule(showsLoading: Bool = false, includeTomorrow: Bool = true) {
        #if os(iOS)
        guard !preparationSuspended else { return }
        if let combinedRoot {
            combinedRoot.refreshSchedule(showsLoading: showsLoading, includeTomorrow: includeTomorrow)
            return
        }
        #endif
        guard !isSwitchingProfile else { return }
        refreshProviderIfNeeded()
        let today = Calendar.current.startOfDay(for: Date())
        if scheduleDay != today {
            scheduleDay = today
            // Yesterday's preparation includes today's upcoming slate. Keep
            // it and ongoing overnight games while fetching the new day.
            gamesByLeague = gamesByLeague.mapValues { $0.filter {
                $0.start >= today || ($0.isLive && Date().timeIntervalSince($0.start) < 12 * 60 * 60)
            } }
            scheduleValidatedLeagues = []
            let identities = matchIdentities(now: Date())
            gameStreamCache = gameStreamCache.filter { identities[$0.key] != nil }
            matchEvidenceScores = matchEvidenceScores.filter { identities[$0.key] != nil }
            didCompleteMatching = false
            fastValidatedGameIDs = []
            restoredMatchGameIDs = []
            gameMatchSignatures = [:]
            matchedGameIdentities = matchedGameIdentities.filter { identities[$0.key] == $0.value }
            preparedMatches = preparedMatches.filter { identities[$0.key] == $0.value.identity }
            matchGeneration = UUID()
            scheduleErrorMessage = nil
            tomorrowScheduleUpdatedAt = nil
        }
        guard !scheduleRefreshInFlight else { return }
        let profileID = activeProfile?.id
        let requestGeneration = providerGeneration
        scheduleRefreshInFlight = true
        if showsLoading { isScheduleLoading = true }
        let fetchesTomorrow = includeTomorrow
            || tomorrowScheduleUpdatedAt == nil
            || Date().timeIntervalSince(tomorrowScheduleUpdatedAt!) >= tomorrowScheduleLifetime
        let fetchSchedule = scheduleFetcher
        Task { [weak self] in
            let snapshot = await StartupTrace.shared.measure("fetch scores") {
                await fetchSchedule(fetchesTomorrow)
            }
            guard let self else { return }
            defer {
                if self.providerGeneration == requestGeneration {
                    self.scheduleRefreshInFlight = false
                    if showsLoading { self.isScheduleLoading = false }
                }
            }
            guard self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID else { return }
            // A response started yesterday cannot repopulate today's slate.
            guard Calendar.current.isDate(today, inSameDayAs: Date()) else { return }
            // Failed or partial fetches must remain eligible for the next poll.
            // A successful empty slate still has all leagues marked as loaded.
            if fetchesTomorrow {
                let succeeded = snapshot.errorMessage == nil
                    && snapshot.loadedLeagues == Set(SportsLeague.allCases)
                self.tomorrowScheduleUpdatedAt = succeeded ? Date() : nil
            }
            if !snapshot.loadedLeagues.isEmpty {
                let previousGames = self.gamesByLeague
                let tomorrowStart = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
                let update = await Task.detached(priority: .utility) {
                    var games = previousGames
                    for league in snapshot.loadedLeagues {
                        let fresh = snapshot.games[league] ?? []
                        if fetchesTomorrow {
                            games[league] = fresh
                        } else {
                            // This fetch only covers today; keep the tomorrow games
                            // already on hand instead of discarding them.
                            // A game the fetch did bring is never kept twice: a
                            // tennis tournament's card moves to tomorrow and back.
                            let freshIDs = Set(fresh.map(\.id))
                            let keptTomorrow = (previousGames[league] ?? [])
                                .filter { $0.start >= tomorrowStart && !freshIDs.contains($0.id) }
                            games[league] = (fresh + keptTomorrow).sorted { $0.start < $1.start }
                        }
                    }
                    return (games, games != previousGames,
                            Self.matchingInputs(games) != Self.matchingInputs(previousGames))
                }.value
                guard self.providerGeneration == requestGeneration, self.activeProfile?.id == profileID,
                      Calendar.current.isDate(today, inSameDayAs: Date()) else { return }
                if update.1 {
                    self.gamesByLeague = update.0
                    self.persistSchedule(loadedLeagues: self.scheduleLoadedLeagues.union(snapshot.loadedLeagues))
                }
                self.scheduleLoadedLeagues.formUnion(snapshot.loadedLeagues)
                self.scheduleSnapshotAt = Date()
                // A score or a clock moving can't change which channel carries a
                // game. A refresh that moved only those rematches every few
                // minutes, which still rechecks kept matches against the guide,
                // rather than every thirty seconds through a live game: each
                // pass prepares every channel's listings.
                let unprepared = self.gamesByLeague.values.joined().contains {
                    ($0.isLive || $0.isUpcoming)
                        && (self.eventsNeedingPreparation.contains($0.id) || self.preparedMatch(for: $0) == nil)
                }
                let needsMatching = update.2 || unprepared || self.hasUnmatchedLiveGame
                    || (update.1 && Date().timeIntervalSince(self.lastMatchingPass) >= Self.scoreOnlyRematchInterval)
                // Set on every refresh, even unchanged: the rows that read it are
                // redrawn by it, which is what moves a game to live as its start
                // time passes when nothing in the schedule did.
                self.scheduleValidatedLeagues.formUnion(snapshot.loadedLeagues)
                let loadedLeagues = self.scheduleLoadedLeagues.union(snapshot.loadedLeagues)
                if loadedLeagues != self.scheduleLoadedLeagues { self.scheduleLoadedLeagues = loadedLeagues }
                // Publication and the next score poll must not wait behind a
                // full provider match pass. Keep maintenance single-flight and
                // coalesce requests while it works on the latest schedule.
                self.schedulePreparation.request(force: needsMatching) { [weak self] needsMatching in
                    guard let self, !Task.isCancelled, self.providerGeneration == requestGeneration,
                          self.activeProfile?.id == profileID else { return }
                    #if os(iOS)
                    guard !self.preparationSuspended else { return }
                    #else
                    guard !self.isLivePlaybackActive else { return }
                    #endif
                    if needsMatching { await self.rebuildGameStreamCache() }
                    guard !Task.isCancelled, self.providerGeneration == requestGeneration,
                          self.activeProfile?.id == profileID else { return }
                    #if os(iOS)
                    guard !self.preparationSuspended else { return }
                    #else
                    guard !self.isLivePlaybackActive else { return }
                    #endif
                    // No provider download here. A game without a channel
                    // used to fetch the provider's whole channel list and
                    // guide every two minutes from five minutes before its
                    // start to half an hour after -- and a busy night always
                    // has a game the provider does not carry, so it ran all
                    // evening, over 100 MB a time. Games are matched from the
                    // regular refresh, and the pregame page and the Channels
                    // list during a game show what the provider has.
                    await self.promoteCachedMatchesIfSafe()
                }
            }
            if self.scheduleErrorMessage != snapshot.errorMessage { self.scheduleErrorMessage = snapshot.errorMessage }
        }
    }

    private func persistSchedule(loadedLeagues: Set<SportsLeague>) {
        let value = ScheduleCache(savedAt: Date(), games: Dictionary(uniqueKeysWithValues: loadedLeagues.map { ($0.rawValue, gamesByLeague[$0] ?? []) }))
        scheduleSnapshotAt = value.savedAt
        let location = scheduleCacheLocation ?? Self.scheduleURL()
        scheduleWrites.submit(key: location, value: value) { value in
            await Task.detached(priority: .utility) {
                Self.write(value, to: location)
            }.value
        }
        persistPreparedMatches()
    }

    func scheduleAvailable(for league: SportsLeague?) -> Bool {
        if let league { return scheduleLoadedLeagues.contains(league) }
        return Set(SportsLeague.allCases).isSubset(of: scheduleLoadedLeagues)
    }

    /// What `eventChannels(for:)` is worked out from, for a view showing its
    /// answer that should ask again when any of it moves.
    var eventChannelsInputs: [AnyHashable] {
        var inputs: [AnyHashable] = [activeProfile?.id, profiles.map { "\($0.id)|\($0.name)|\($0.serverURL)|\($0.username)|\($0.connectionKind ?? "")" },
         disabledProviderIDs, indexGeneration, streamsRevision, guideRevision, gamesRevision,
         scheduleValidatedLeagues, didCompleteMatching, channelsValidatedThisSession,
         guideValidatedThisSession, sportsIndexReady, fastValidatedGameIDs, channelsAreSyncing,
         preparedMatchesRevision]
        #if os(iOS)
        inputs.append(providerContextsRevision)
        #endif
        return inputs
    }

    func stream(for game: SportsGame) -> XtreamStream? {
        guard eventChannelsReady(for: game) else { return nil }
        if let prepared = preparedMatch(for: game) {
            return prepared.playbackCandidates(for: game, now: Date()).compactMap { self.stream(withID: $0.id) }.first
        }
        return gameStreamCache[game.id]
    }

    func eventChannelsReady(for game: SportsGame) -> Bool {
        if let current = gamesByLeague[game.league]?.first(where: { $0.id == game.id }),
           Self.matchIdentity(current) != Self.matchIdentity(game) { return false }
        #if os(iOS)
        if combinedRoot != nil {
            return combinedProviderContexts.values.contains { $0.eventChannelsReady(for: game) }
        }
        #endif
        return preparedMatch(for: game) != nil
            || (matchIsReady(game) && scheduleValidatedLeagues.contains(game.league))
    }

    /// Reapply the list's stricter evidence to the current guide at selection.
    func isEventChannel(_ stream: XtreamStream, verifiedFor game: SportsGame) -> Bool {
        #if os(iOS)
        if let source = combinedSources[stream.id] { return source.library.isEventChannel(source.stream, verifiedFor: game) }
        if combinedRoot != nil { return false }
        #endif
        guard eventChannelsReady(for: game) else { return false }
        let category = categories.first { $0.id == (stream.categoryID ?? "") }?.matchingName ?? ""
        return Self.eventChannelScore(stream, game: game, preparedGame: Self.prepared(game),
            listings: evidencePrograms(for: stream, game: game), category: category, now: Date()) != nil
    }

    /// Recheck the saved shortlist while a full guide search is getting started.
    func preparedEventChannels(for game: SportsGame) -> [LiveEventChannel]? {
        guard let prepared = preparedMatch(for: game) else { return nil }
        return Self.matchingEventChannels(for: game,
            candidates: prepared.alternatives.compactMap { stream(withID: $0.id) },
            programs: prepared.programs, categories: categories, board: eventChannelTournamentBoard, now: Date())
    }

    /// The event's actual matching channels, not broad league/search suggestions.
    /// Build off the main actor; a provider or guide change retires the result.
    func eventChannels(for game: SportsGame, deadline: TimeInterval? = nil,
                       recheckPrepared: Bool = false) async -> [LiveEventChannel] {
        guard eventChannelsReady(for: game) else { return [] }
        let current = gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
        guard current.isLive || current.isUpcoming else { return [] }
        #if os(iOS)
        if combinedRoot != nil {
            var result: [LiveEventChannel] = []
            for context in enabledProfiles.compactMap({ combinedProviderContexts[$0.id] }) {
                let found = await context.eventChannels(for: current, deadline: deadline)
                guard !Task.isCancelled else { return [] }
                result += found.compactMap { channel in
                    guard let display = displayStream(for: .init(library: context, stream: channel.stream)) else { return nil }
                    return LiveEventChannel(stream: display, program: channel.program, evidence: channel.evidence,
                                            quality: channel.quality, sharedCoverage: channel.sharedCoverage)
                }
            }
            return result
        }
        #endif
        if !recheckPrepared, let prepared = preparedEventChannels(for: current) { return prepared }
        let profile = activeProfile?.id, generation = indexGeneration
        let identity = Self.matchIdentity(current)
        let cacheKey = ([profile?.uuidString ?? "", generation.uuidString, current.id] + identity).joined(separator: "|")
        let now = Date()
        eventChannelCache = eventChannelCache.filter { $0.value.expires > now }
        if !recheckPrepared, let cached = eventChannelCache[cacheKey] { return cached.channels }
        var candidates = game.league.isCollege ? streams : streams(for: game.league)
        #if os(iOS)
        if combinedRoot != nil {
            candidates = candidates.filter { combinedSources[$0.id]?.library.automaticMatchingReady == true }
        }
        // Reuse only the conservative candidate hints from this exact guide/
        // channel index and event identity. The strict scorer below still runs.
        // Keep college channels outside its ordinary pool: the full Channels
        // policy may consider them even when automatic college matching did not.
        if let snapshot = mobileEventCandidates, snapshot.generation == generation,
           snapshot.identities[current.id] == identity, let possible = snapshot.games[current.id] {
            candidates = candidates.filter {
                possible.contains($0.id) || (current.league.isCollege && !snapshot.collegePool.contains($0.id))
            }
        }
        #endif
        let programs = programsByChannel, groups = categories
        let board = current.league.isTennis && current.isEvent
            ? Self.tournamentBoard(SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }) : []
        let work = Task.detached(priority: .userInitiated) {
            Self.matchingEventChannels(for: current, candidates: candidates, programs: programs,
                categories: groups, board: board, now: Date(), deadline: deadline)
        }
        let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled, activeProfile?.id == profile, indexGeneration == generation,
              Self.matchIdentity(gamesByLeague[game.league]?.first { $0.id == game.id } ?? game) == identity,
              eventChannelsReady(for: current) else { return [] }
        // Partial deadline-limited discovery is only for a quick automatic
        // selection. The Channels menu must still get its complete results.
        if deadline.map({ ProcessInfo.processInfo.systemUptime < $0 }) ?? true {
            if eventChannelCache.count >= 32 { eventChannelCache.removeAll() }
            let boundary = result.compactMap { $0.program?.end }.filter { $0 > now }.min()
            let expires = min(min(now.addingTimeInterval(15), boundary ?? now.addingTimeInterval(15)),
                current.isUpcoming ? current.start : now.addingTimeInterval(15))
            eventChannelCache[cacheKey] = (result, expires)
        }
        return result
    }

    /// Only automatic event playback calls this. Manual and team preferences
    /// remain explicit choices; unrelated channels never enter the probe list.
    func bestQualityStream(for game: SportsGame, fallback: XtreamStream) async -> XtreamStream? {
        if let prepared = preparedPlaybackStream(for: game) { return prepared }
        #if os(iOS)
        guard providerConnectionAvailable else { return nil }
        if let source = combinedSources[fallback.id] {
            guard source.library.providerConnectionAvailable else { return nil }
            guard let chosen = await source.library.bestQualityStream(for: game, fallback: source.stream) else { return nil }
            guard source.library.providerConnectionAvailable else { return nil }
            return displayStream(for: MobileProviderPlaybackSource(library: source.library, stream: chosen))
        }
        if combinedRoot != nil { return nil }
        #endif
        // Event discovery reads the current catalog, not video inputs. Quality
        // selection itself uses only sources confirmed by real playback.
        let deadline = ProcessInfo.processInfo.systemUptime + LiveQualityVerifier.startupBudget
        let profileID = activeProfile?.id
        let identity = Self.matchIdentity(game)
        let found = await eventChannels(for: game, deadline: deadline)
        guard !Task.isCancelled, activeProfile?.id == profileID else { return nil }
        let groups = Dictionary(categories.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
        func foreign(_ channel: LiveEventChannel) -> Bool {
            ChannelLanguage.isForeign(name: channel.stream.name, category: groups[channel.stream.categoryID ?? ""] ?? "")
        }
        // A tournament's own channel is measured, not one it shares, which
        // may be on another court -- in the order `ranksAhead` gives them.
        let channels = found.filter { channel in
            !channel.sharedCoverage || !found.contains { !$0.sharedCoverage && (!foreign($0) || foreign(channel)) }
        }
        #if os(iOS)
        StartupTrace.shared.note("quality discovery", "\(channels.count) verified channels; playback-confirmed cache only, no startup video probes")
        #endif
        let context = ([profileID?.uuidString ?? ""] + identity).joined(separator: "|")
        let now = Date()
        let candidates = channels.map { channel in
            LiveQualityVerifier.Candidate(id: channel.stream.id, urls: sourcePlaybackURLs(for: channel.stream),
                context: context + "|" + programs(for: channel.stream).filter { $0.start <= now && $0.end > now }
                    .map { "\($0.title)|\($0.start.timeIntervalSince1970)" }.joined(separator: "|"),
                languageRank: ChannelLanguage.isForeign(name: channel.stream.name,
                    category: groups[channel.stream.categoryID ?? ""] ?? "") ? 1 : 0,
                advertisedHeight: channel.quality.height)
        }
        let selection = await LiveQualityVerifier.shared.preferredPlayback(candidates, fallback: fallback.id)
        var selected = selection.streamID
        #if os(iOS)
        StartupTrace.shared.note("quality selection", "\(channels.count) verified event channels; selected ID \(selected), measured \(selection.quality?.label ?? "unknown"), URL variant \(selection.urlIndex.map(String.init) ?? "fallback")")
        #endif
        let current = gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
        guard !Task.isCancelled, !selection.wasCancelled, activeProfile?.id == profileID,
              current.isLive, Self.matchIdentity(current) == identity else { return nil }
        #if os(iOS)
        guard providerConnectionAvailable else { return nil }
        #endif
        // A new index generation alone is not a rejection. Revalidate the
        // exact source and event now, and fall back if a cached upgrade retired.
        let choice = stream(withID: selected)
        let allowed = choice.map { selected == fallback.id
            ? isStream($0, verifiedFor: current)
            : isEventChannel($0, verifiedFor: current) } ?? false
        if !allowed {
            guard let fallbackStream = stream(withID: fallback.id),
                  isStream(fallbackStream, verifiedFor: current) else { return nil }
            selected = fallback.id
        }
        guard let stream = stream(withID: selected) else { return nil }
        measuredPlaybackURLs = measuredPlaybackURLs.filter { $0.value.expires > Date() }
        if selected == selection.streamID, let index = selection.urlIndex, let candidate = candidates.first(where: { $0.id == selected }),
           candidate.urls.indices.contains(index) {
            measuredPlaybackURLs["\(profileID?.uuidString ?? "")|\(selected)"] =
                (candidate.urls[index], Date().addingTimeInterval(600))
        } else {
            measuredPlaybackURLs.removeValue(forKey: "\(profileID?.uuidString ?? "")|\(selected)")
        }
        gameStreamCache[game.id] = stream
        if let channel = channels.first(where: { $0.id == selected }) { matchEvidenceScores[game.id] = channel.evidence }
        return stream
    }

    // Which rule authorized a match, for the diagnostics screen. A wrong game
    // should be able to name the evidence behind it without a device log.
    enum MatchEvidence: String {
        case dedicatedFeed = "Channel is named for this game"
        case guideListing = "Guide listing named both teams"
        case playersListing = "Guide listing named both players"
        case tournamentListing = "Guide listing names this tournament"
        case networkOnly = "Network only, no game evidence"
    }

    // The two matchers score on different scales, so the league decides how a
    // score reads: college ranks guide evidence highest, while the professional
    // policy ranks a channel named for the game above a national channel's guide.
    enum MatchRejection: String {
        case scheduleChanged = "Matched, but the schedule moved since — a tap opens the picker"
        case noLongerShowing = "Matched, but the channel no longer shows this game — a tap opens the picker"
    }

    // Playback asks verifiedStream, which revalidates; the rows ask stream(for:),
    // which does not. A diagnostics row reporting the cheap answer could promise a
    // channel that a tap then refuses, so it reports the disagreement instead.
    func playbackRejection(for game: SportsGame) -> MatchRejection? {
        guard stream(for: game) != nil, verifiedStream(for: game) == nil else { return nil }
        return matchedGameIdentities[game.id] == Self.matchIdentity(game) ? .noLongerShowing : .scheduleChanged
    }

    func matchEvidence(for game: SportsGame) -> MatchEvidence? {
        guard let score = matchEvidenceScores[game.id] else { return nil }
        if game.league.isTennis {
            if score >= 400 { return .dedicatedFeed }
            return score >= 300 ? .playersListing : .tournamentListing
        }
        guard game.league.isCollege else { return score >= 400 ? .dedicatedFeed : .guideListing }
        if score >= 300 { return .guideListing }
        return score >= 200 ? .dedicatedFeed : .networkOnly
    }

    private func matchIdentities(now: Date) -> [String: [String]] {
        let day = Calendar.current.startOfDay(for: now)
        return gamesByLeague.values.flatMap { $0 }.reduce(into: [:]) { result, game in
            guard game.isLive || game.isUpcoming,
                  game.start >= day || (game.isLive && now.timeIntervalSince(game.start) < 12 * 60 * 60) else { return }
            result[game.id] = Self.matchIdentity(game)
        }
    }

    /// How often a refresh that moved only scores and clocks rematches.
    private static let scoreOnlyRematchInterval: TimeInterval = 5 * 60

    /// Each game as channel matching reads it: everything but what moves
    /// while it is played -- the score, the clock, a match's sets, a race's
    /// order. A college game's clock counts only as far as saying it is
    /// delayed, which its matcher reads.
    nonisolated private static func matchingInputs(_ games: [SportsLeague: [SportsGame]]) -> [String: [String]] {
        var inputs: [String: [String]] = [:]
        for game in games.values.joined() {
            inputs[game.id] = matchIdentity(game) + [
                game.state, game.venue ?? "", game.location ?? "",
                game.race.map { [$0.eventID, $0.title, $0.circuit ?? ""].joined(separator: "|") } ?? "",
                game.league.isCollege && collegeMatchup(game).isDelayed ? "delayed" : ""
            ]
        }
        return inputs
    }

    /// What a kept match is kept for: change any of it and the game is
    /// looked for again. A college game's also says whether it is delayed,
    /// which widens what its matcher accepts.
    nonisolated private static func matchSignature(_ game: SportsGame) -> String {
        if game.league.isCollege {
            return (["college-v1"] + matchIdentity(game)
                    + [collegeMatchup(game).isDelayed ? "delayed" : ""]).joined(separator: "|")
        }
        return "quality-v1|\(game.league.rawValue)|\(game.awayTeam)|\(game.homeTeam)|\(game.broadcast)"
    }

    nonisolated private static func matchIdentity(_ game: SportsGame) -> [String] {
        PreparedLiveMatch.identity(for: game)
    }

    // Only playback actions revalidate. Row rendering must remain a cheap lookup.
    func verifiedStream(for game: SportsGame) -> XtreamStream? {
        guard eventChannelsReady(for: game) else { return nil }
        #if os(iOS)
        if combinedRoot != nil {
            for profile in enabledProfiles {
                guard let context = combinedProviderContexts[profile.id],
                      let native = context.verifiedStream(for: game),
                      let id = combinedDisplayIDs[.init(providerID: profile.id, streamID: native.id)],
                      let displayed = stream(withID: id) else { continue }
                return displayed
            }
            return nil
        }
        #endif
        let candidates: [XtreamStream]
        if let prepared = preparedMatch(for: game) {
            candidates = prepared.playbackCandidates(for: game, now: Date())
        } else {
            guard matchedGameIdentities[game.id] == Self.matchIdentity(game) else { return nil }
            candidates = gameStreamCache[game.id].map { [$0] } ?? []
        }
        // A channel that would not start lately is tried after the others.
        for saved in ChannelHealth.shared.ordered(candidates, stream: { $0 }) {
            guard let current = stream(withID: saved.id),
                  DailyCachePolicy.isSameChannelSlot(cachedID: saved.id, freshID: current.id,
                    cachedName: saved.name, freshName: current.name,
                    cachedEPG: saved.epgChannelID, freshEPG: current.epgChannelID),
                  Self.carriesGame(current, game: game,
                    listings: evidencePrograms(for: current, game: game), now: Date()) else { continue }
            return current
        }
        return nil
    }

    /// This reads only already prepared results. Live taps use it directly;
    /// channel discovery and quality selection belong to background preparation.
    func preparedPlaybackStream(for game: SportsGame) -> XtreamStream? {
        #if os(iOS)
        if combinedRoot != nil {
            for profile in enabledProfiles {
                guard let context = combinedProviderContexts[profile.id],
                      let native = context.preparedPlaybackStream(for: game),
                      let id = combinedDisplayIDs[.init(providerID: profile.id, streamID: native.id)],
                      let displayed = stream(withID: id) else { continue }
                return displayed
            }
            return nil
        }
        #endif
        guard preparedMatch(for: game) != nil else { return nil }
        return verifiedStream(for: game)
    }

    /// Use a saved, working game channel first, then the verified daily match.
    /// The exact-game selection is provider-scoped and expires with the game.
    func resolvedStream(for game: SportsGame) -> XtreamStream? {
        let matched = verifiedStream(for: game)
        if let saved = gameChannelSelections.selection(for: game.id),
           let stream = stream(withID: saved.streamID), stream.name == saved.channelName,
           !(ChannelHealth.shared.isSuspect(stream) && matched.map { !ChannelHealth.shared.isSuspect($0) } == true) {
            return stream
        }
        return matched
    }

    /// A game's channel that would not play, or one that showed a picture,
    /// for the next time a game picks its channel.
    func noteChannelFailed(_ id: Int) {
        if let stream = stream(withID: id) { ChannelHealth.shared.failed(stream) }
    }

    func noteChannelPlayed(_ id: Int) {
        if let stream = stream(withID: id) { ChannelHealth.shared.played(stream) }
    }

    /// Does current evidence say this channel is carrying this game?
    ///
    /// The single question behind every automatic playback decision. Lineup's
    /// own match asks it through `verifiedStream(for:)`, a saved team preference
    /// asks it before being honoured, and failover asks it before adding a
    /// channel to its plan — all with the same rules, so a preference can never
    /// take a weaker path to playback than an automatic match would.
    func isStream(_ stream: XtreamStream, verifiedFor game: SportsGame) -> Bool {
        #if os(iOS)
        if let source = combinedSources[stream.id] { return source.library.isStream(source.stream, verifiedFor: game) }
        if combinedRoot != nil { return false }
        #endif
        guard eventChannelsReady(for: game), let current = self.stream(withID: stream.id),
              DailyCachePolicy.isSameChannelSlot(cachedID: stream.id, freshID: current.id,
                cachedName: stream.name, freshName: current.name,
                cachedEPG: stream.epgChannelID, freshEPG: current.epgChannelID) else { return false }
        return Self.carriesGame(current, game: game, listings: evidencePrograms(for: current, game: game), now: Date())
    }

    private func evidencePrograms(for stream: XtreamStream, game: SportsGame) -> [CurrentProgram] {
        if let prepared = preparedMatch(for: game), prepared.streams.contains(where: { $0.id == stream.id }) {
            return prepared.programs[stream.epgChannelID ?? ""] ?? []
        }
        return programs(for: stream)
    }

    /// The viewer's saved channel for either team, but only when evidence says
    /// it is carrying this game. A regional network that exists all season is
    /// not thereby showing tonight's nationally exclusive game.
    func verifiedPreferredStream(for game: SportsGame) -> XtreamStream? {
        for side in preferenceSides(for: game) {
            guard let saved = teamPreferences.preference(for: side.key),
                  let stream = stream(withID: saved.streamID),
                  isStream(stream, verifiedFor: game) else { continue }
            return stream
        }
        return nil
    }

    // Revalidated at selection time even if a score refresh had no changes. The
    // network a game is scheduled on is not evidence that a channel is carrying
    // it, so it cannot authorize playback on its own; a game left unmatched
    // opens the channel picker instead of playing a guess. College keeps its
    // own stricter policy, including the network-fallback refusal.
    nonisolated private static func carriesGame(_ stream: XtreamStream, game: SportsGame,
                                                listings: [CurrentProgram], now: Date) -> Bool {
        if game.league.isCollege {
            return CollegeChannelMatcher.score(channel: stream.name,
                listings: Self.collegeListings(listings),
                game: Self.collegeMatchup(game), now: now,
                allowNetworkFallback: false) != nil
        }
        return Self.professionalScore(
            stream, game: game, preparedGame: Self.prepared(game),
            channel: ProfessionalChannelMatcher.prepare(
                channel: stream.name, listings: Self.matcherListings(["": listings])[""] ?? []),
            listings: listings, now: now) != nil
    }

    nonisolated private static func collegeMatchup(_ game: SportsGame) -> CollegeChannelMatcher.Matchup {
        .init(broadcast: game.broadcast, away: game.awayTeam, home: game.homeTeam,
              awayAbbreviation: game.awayAbbreviation, homeAbbreviation: game.homeAbbreviation,
              kickoff: game.start, isLive: game.isLive, status: game.status,
              basketball: game.league == .ncaab)
    }

    nonisolated private static func collegeListings(_ programs: [CurrentProgram]) -> [CollegeChannelMatcher.Listing] {
        programs.map { .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end) }
    }

    /// The matcher's own view of a channel's listings, built once per channel.
    ///
    /// This used to be built inside the score, which is called for every
    /// candidate channel of every game -- sixty-six games against five
    /// thousand channels is three hundred thousand times, each one rebuilding
    /// the same array of the same listings for the same channel.
    nonisolated private static func matcherListings(
        _ programs: [String: [CurrentProgram]]
    ) -> [String: [ProfessionalChannelMatcher.PreparedListing]] {
        programs.mapValues { listings in
            ProfessionalChannelMatcher.prepare(
                listings.map { .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end) })
        }
    }

    nonisolated private static func prepared(_ game: SportsGame) -> ProfessionalChannelMatcher.PreparedGame {
        if game.league == .soccer { return ExpandedSportsChannelMatcher.soccer(game) }
        if game.league == .cricket { return ExpandedSportsChannelMatcher.cricket(game) }
        return ProfessionalChannelMatcher.prepare(
            .init(away: game.awayTeam, home: game.homeTeam,
                  awayAbbreviation: game.awayAbbreviation, homeAbbreviation: game.homeAbbreviation,
                  start: game.start, isLive: game.isLive))
    }

    /// The college policy reads what is on now, and what is on as the game
    /// starts. The rest of the day need not be prepared to be ignored.
    nonisolated private static func nearCollegeGame(_ listing: CurrentProgram, game: SportsGame, now: Date) -> Bool {
        (listing.start <= now && now < listing.end)
            || (listing.start <= game.start.addingTimeInterval(1800) && game.start < listing.end)
    }

    nonisolated private static func professionalScore(_ stream: XtreamStream, game: SportsGame,
                                                       preparedGame: ProfessionalChannelMatcher.PreparedGame,
                                                       channel: ProfessionalChannelMatcher.PreparedChannel,
                                                       listings: [CurrentProgram],
                                                       matchup: CollegeChannelMatcher.Matchup? = nil,
                                                       collegeChannel: CollegeChannelMatcher.Candidate? = nil,
                                                       now: Date) -> Int? {
        guard game.isLive || game.isUpcoming else { return nil }
        if game.league.isCollege {
            return CollegeChannelMatcher.score(
                candidate: collegeChannel ?? .init(id: stream.id, name: stream.name, listings:
                    Self.collegeListings(listings.filter { nearCollegeGame($0, game: game, now: now) })),
                game: matchup ?? Self.collegeMatchup(game), now: now, allowNetworkFallback: false)
        }
        if game.isNFLRedZone {
            return NFLRedZoneChannelMatcher.score(channel: stream.name)
        }
        if game.league == .soccer {
            return ExpandedSportsChannelMatcher.soccerScore(channel: channel, prepared: preparedGame, game: game, now: now)
        }
        if game.league == .cricket {
            return ExpandedSportsChannelMatcher.cricketScore(channel: channel, prepared: preparedGame, game: game, now: now)
        }
        if game.league.isRacing {
            return ExpandedSportsChannelMatcher.racingScore(channel: channel, game: game, now: now)
        }
        if game.league == .ufc {
            return ufcScore(channel: stream.name, listings: listings, game: game, now: now)
        }
        if game.league.isTennis {
            return tennisScore(channel: channel, game: game, now: now)
        }
        let score = ProfessionalChannelMatcher.score(channel: channel, game: preparedGame, now: now)
        if game.league == .nhl {
            return NHLChannelPolicy.adjustedScore(score, channel: stream.name,
                                                  broadcast: game.broadcast)
        }
        return score
    }

    /// How long a UFC card runs from the early prelims ESPN dates it by to the
    /// end of the main event, with room to spare.
    nonisolated private static let ufcCardLength: TimeInterval = 7 * 60 * 60

    nonisolated private static func ufcScore(channel: String, listings: [CurrentProgram],
                                              game: SportsGame, now: Date) -> Int? {
        func normalized(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        func contains(_ text: String, _ phrase: String) -> Bool {
            !phrase.isEmpty && (" " + text + " ").contains(" " + phrase + " ")
        }
        let name = normalized(channel)
        guard !["replay", "classic", "highlights", "radio", "audio"].contains(where: { contains(name, $0) }) else { return nil }
        let away = normalized(game.awayTeam).split(separator: " ").last.map(String.init) ?? ""
        let home = normalized(game.homeTeam).split(separator: " ").last.map(String.init) ?? ""
        let card = normalized(game.eventName ?? "")
        let cardParts = card.split(separator: " ")
        let numberedCard = cardParts.count > 1 && cardParts[0] == "ufc" && Int(cardParts[1]) != nil
            ? "ufc " + cardParts[1] : ""
        func identifiesCard(_ text: String) -> Bool {
            (contains(text, away) && contains(text, home))
                || (!numberedCard.isEmpty && contains(text, numberedCard))
        }
        // ESPN dates a card by its early prelims, and an event channel is as
        // often listed from the main card, hours later: a listing naming the
        // card anywhere across it counts. Before the card, what the guide has
        // across it is read, not just what it has as the prelims begin.
        let cardEnd = game.start.addingTimeInterval(ufcCardLength)
        let current = game.isLive
            ? listings.filter { $0.start <= now && now < $0.end }
            : listings.filter { $0.start < cardEnd && $0.end > game.start }
        let listingConfirms = current.contains {
            identifiesCard(normalized($0.title + " " + $0.detail))
                && $0.start < cardEnd && $0.end > game.start
        }
        let guideSilent = current.isEmpty || current.allSatisfy {
            let title = normalized($0.title)
            return ["", "live", "ufc", "mma", "pay per view", "ppv", "no program information"].contains(title)
                && normalized($0.detail).isEmpty
        }
        if identifiesCard(name) && (listingConfirms || guideSilent) { return 400 }
        return listingConfirms ? 300 : nil
    }

    /// Which channel carries a tennis card.
    ///
    /// A match:
    /// - 400: the channel is named for the match -- a provider's event feed,
    ///   "ESPN+ 07: Sinner vs Alcaraz" -- and its guide says nothing else.
    /// - 300: the listing on now names both players.
    ///
    /// A tournament's card (see `SportsScheduleClient.tennisEventCards`):
    /// - 220 / 200: the listing on now is that tournament's tennis, named in
    ///   its title or only in its detail. A tennis broadcast follows a
    ///   tournament -- "Center Court Live: Shanghai", "Live Tennis: WTA
    ///   Wuhan Open" -- the way a team's game is on its network. A channel
    ///   given over to that one tournament comes ahead of a show naming it
    ///   in passing.
    nonisolated static func tennisScore(channel: String, listings: [CurrentProgram],
                                        game: SportsGame, now: Date) -> Int? {
        tennisScore(channel: ProfessionalChannelMatcher.prepare(
            channel: channel,
            listings: ProfessionalChannelMatcher.prepare(
                listings.map { .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end) })),
            game: game, now: now)
    }

    /// The same, on a channel the matching pass has already prepared: its
    /// name and listings normalized once, rather than once for each of the
    /// day's sixty matches.
    nonisolated static func tennisScore(channel: ProfessionalChannelMatcher.PreparedChannel,
                                        game: SportsGame, now: Date) -> Int? {
        // Replays, highlights, radio and whip-around feeds are never a match.
        guard channel.eligible else { return nil }
        let current = currentTennisListings(channel.listings, game: game, now: now)
        // A tournament's card is played on the channel showing the
        // tournament; a match, only on one that names it.
        if game.isEvent {
            return tournamentScore(current, channel: channel, tournament: game.tennisTournament, city: game.tennisCity)
        }
        // Surnames, as a listing writes them: "Sinner v Alcaraz", "de Minaur".
        func surname(_ abbreviation: String, _ name: String) -> String {
            ProfessionalChannelMatcher.normalize(abbreviation.isEmpty ? name : abbreviation)
        }
        let away = surname(game.awayAbbreviation, game.awayTeam)
        let home = surname(game.homeAbbreviation, game.homeTeam)
        guard !away.isEmpty, !home.isEmpty, away != home else { return nil }
        let paddedAway = ProfessionalChannelMatcher.pad(away), paddedHome = ProfessionalChannelMatcher.pad(home)
        func namesBoth(_ padded: String) -> Bool { padded.contains(paddedAway) && padded.contains(paddedHome) }
        let listingConfirms = current.contains { namesBoth($0.text) }
        // A feed named for the match, with a guide that says nothing else.
        let guideSilent = current.isEmpty || current.allSatisfy {
            ["", "live", "tennis", "live tennis", "no program information"].contains($0.title) && $0.detail.isEmpty
        }
        if namesBoth(channel.padded) && (listingConfirms || guideSilent) { return 400 }
        return listingConfirms ? 300 : nil
    }

    /// What is on a channel when a tennis card plays, less anything from the
    /// archive: a classic final names the same players and the same
    /// tournament.
    nonisolated private static func currentTennisListings(_ listings: [ProfessionalChannelMatcher.PreparedListing],
                                                          game: SportsGame, now: Date) -> [ProfessionalChannelMatcher.PreparedListing] {
        let point = game.isLive ? now : max(now, game.start)
        let current = listings.filter { $0.start <= point && point < $0.end }
        guard !current.isEmpty else { return [] }
        let year = Calendar.current.component(.year, from: game.start)
        return current.filter { !isArchive($0, season: year, start: game.start) }
    }

    /// A tournament by the words a listing would use for it, padded for a
    /// word search: its own ("Shanghai"), or its city, for one whose name a
    /// guide does not use -- the Internazionali BNL d'Italia is "Rome" in a
    /// listing.
    nonisolated static func paddedTournament(_ name: String?, city: String?) -> [String] {
        (tournamentWords(name) + tournamentWords(city))
            .map { ProfessionalChannelMatcher.pad(ProfessionalChannelMatcher.normalize($0)) }
            .filter { $0.count > 2 }
    }

    /// Every tournament with a card, as `paddedTournament` gives it: what a
    /// listing can name besides the one a card is for.
    nonisolated static func tournamentBoard(_ games: [SportsGame]) -> [[String]] {
        var board: [[String]] = []
        for game in games where game.league.isTennis && game.isEvent {
            let words = paddedTournament(game.tennisTournament, city: game.tennisCity)
            if !words.isEmpty, !board.contains(words) { board.append(words) }
        }
        return board
    }

    /// Whether a listing takes turns between tournaments: it names another
    /// one on the board, or three tours' tags at once -- "Center Court Live:
    /// Brussels-ATP, Lyon-ATP, Almaty-ATP, Osaka-WTA & Ningbo-WTA Early
    /// Rounds". The picture is on any one of them at a time.
    nonisolated private static func takesTurns(_ listing: ProfessionalChannelMatcher.PreparedListing,
                                               others: [[String]]) -> Bool {
        let tags = listing.title.split(separator: " ").filter { $0 == "atp" || $0 == "wta" }.count
        return tags >= 3 || others.contains { $0.contains(where: listing.text.contains) }
    }

    /// Whether a tournament's card has this channel only shared with other
    /// tournaments: every listing on now that names it names others too.
    /// A channel on the tournament alone is the surer place for it -- the
    /// shared one may be on another tournament's court -- so it is offered
    /// first (see `ranksAhead`).
    nonisolated static func sharesCoverage(_ channel: ProfessionalChannelMatcher.PreparedChannel,
                                           game: SportsGame, board: [[String]], now: Date) -> Bool {
        guard game.league.isTennis, game.isEvent else { return false }
        let own = paddedTournament(game.tennisTournament, city: game.tennisCity)
        guard !own.isEmpty else { return false }
        // The same tournament on the other tour's board is not another one.
        let others = board.filter { Set($0).isDisjoint(with: own) }
        let naming = currentTennisListings(channel.listings, game: game, now: now)
            .filter { listing in own.contains(where: listing.text.contains) }
        return !naming.isEmpty && naming.allSatisfy { takesTurns($0, others: others) }
    }

    /// What a tournament's card is showing on a channel it shares: the
    /// show, and how many tournaments take turns on it -- "Center Court
    /// Live · 5 tournaments" -- rather than one tournament's name over
    /// another's match. A listing whose own title names them is used as it
    /// stands. Nil for a channel on the tournament alone, and for every
    /// other card.
    nonisolated static func sharedCoverageTitle(channel: String, listings: [CurrentProgram], game: SportsGame,
                                                board: [[String]], now: Date) -> String? {
        let prepared = ProfessionalChannelMatcher.prepare(listings.map {
            .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
        })
        guard sharesCoverage(ProfessionalChannelMatcher.prepare(channel: channel, listings: prepared),
                             game: game, board: board, now: now) else { return nil }
        let own = paddedTournament(game.tennisTournament, city: game.tennisCity)
        guard let index = prepared.indices.first(where: { index in
            own.contains(where: prepared[index].text.contains)
                && !currentTennisListings([prepared[index]], game: game, now: now).isEmpty
        }) else { return nil }
        let listing = prepared[index]
        let title = listings[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
        let show = title.split(separator: ":", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let showPadded = ProfessionalChannelMatcher.pad(ProfessionalChannelMatcher.normalize(show))
        if !show.isEmpty, own.contains(where: showPadded.contains) { return title }
        let tags = listing.title.split(separator: " ").filter { $0 == "atp" || $0 == "wta" }.count
        let named = board.filter { Set($0).isDisjoint(with: own) && $0.contains(where: listing.text.contains) }.count + 1
        let count = "\(max(tags, named, 2)) tournaments"
        return show.isEmpty ? count : "\(show) \u{00B7} \(count)"
    }

    /// A tournament on now: its tennis, named in the listing's title (220)
    /// or only in its detail (200), and a little less where the listing is
    /// both tours' coverage shared.
    nonisolated private static func tournamentScore(_ current: [ProfessionalChannelMatcher.PreparedListing],
                                                    channel: ProfessionalChannelMatcher.PreparedChannel,
                                                    tournament name: String?, city: String?) -> Int? {
        let tournament = paddedTournament(name, city: city)
        guard !tournament.isEmpty else { return nil }
        let tennisChannel = channel.padded.contains(" tennis ")
        var best: Int?
        for listing in current where tournament.contains(where: listing.text.contains) {
            // "Shanghai" in a newscast is not the tennis: the channel has to
            // be a tennis channel, or the listing has to say it is tennis.
            guard tennisChannel || [" tennis ", " atp ", " wta "].contains(where: listing.text.contains) else { continue }
            let inTitle = tournament.contains(where: ProfessionalChannelMatcher.pad(listing.title).contains)
            // "ATP Shanghai & WTA Wuhan" is two tournaments' coverage taking
            // turns; a channel on this one alone is the surer place for it.
            let shared = listing.text.contains(" atp ") && listing.text.contains(" wta ")
            best = max(best ?? 0, (inTitle ? 220 : 200) - (shared ? 10 : 0))
        }
        return best
    }

    /// The best of the channels that scored, which is to say of those that
    /// carry the game.
    nonisolated private static func matchedStream(for game: SportsGame,
                                                  scored: [(stream: XtreamStream, score: Int)],
                                                  channels: [Int: ProfessionalChannelMatcher.PreparedChannel],
                                                  foreign: Set<Int> = [],
                                                  qualities: [Int: LiveChannelQuality] = [:],
                                                  board: [[String]] = [],
                                                  now: Date) -> XtreamStream? {
        var best: (stream: XtreamStream, score: Int)?
        var shared: Set<Int> = []
        for (candidate, score) in scored {
            guard let prepared = channels[candidate.id] else { continue }
            if sharesCoverage(prepared, game: game, board: board, now: now) { shared.insert(candidate.id) }
            if let current = best {
                guard Self.ranksAhead((candidate.id, score), of: (current.stream.id, current.score),
                                      foreign: foreign, qualities: qualities, shared: shared) else { continue }
            }
            best = (candidate, score)
        }
        return best?.stream
    }

    /// Which of two channels carrying a game is offered first: one in English
    /// before one in another language, then a tennis tournament's channel to
    /// itself before one it shares (`shared`, see `sharesCoverage`), then
    /// advertised resolution/frame rate, evidence strength, and stable
    /// provider order. Only verified feeds enter.
    nonisolated static func ranksAhead(_ channel: (id: Int, score: Int), of other: (id: Int, score: Int),
                                       foreign: Set<Int>, qualities: [Int: LiveChannelQuality] = [:],
                                       shared: Set<Int> = []) -> Bool {
        let english = !foreign.contains(channel.id), otherEnglish = !foreign.contains(other.id)
        if english != otherEnglish { return english }
        // Whatever either's picture: a shared one may be on another court.
        let alone = !shared.contains(channel.id), otherAlone = !shared.contains(other.id)
        if alone != otherAlone { return alone }
        let quality = qualities[channel.id] ?? .unknown, otherQuality = qualities[other.id] ?? .unknown
        if quality != otherQuality { return quality > otherQuality }
        if channel.score != other.score { return channel.score > other.score }
        return channel.id < other.id
    }

    nonisolated private static let eventChannelTeams: [SportsLeague: [EventChannelEvidence.Team]] = {
        let clubCompetitions: Set<String> = ["eng.1", "esp.1", "ger.1", "ita.1", "fra.1", "usa.1", "usa.nwsl",
            "uefa.champions", "uefa.europa", "uefa.europa.conf", "eng.league_cup", "eng.fa",
            "esp.copa_del_rey", "esp.super_cup"]
        let professional: Set<SportsLeague> = [.nba, .nfl, .nhl, .mlb]
        let teams = SportsTeamDirectory.bundled.teams.filter { team in
            // Country names can identify a broadcaster's region. Only club
            // identities are negative evidence for soccer channel names.
            team.league != .soccer || !Set(team.competitions ?? []).isDisjoint(with: clubCompetitions)
        }
        return Dictionary(grouping: teams, by: \.league).mapValues { entries in
            entries.map { team in
                EventChannelEvidence.Team(name: team.name, abbreviation: team.abbreviation,
                    nicknames: professional.contains(team.league))
            }
        }
    }()

    nonisolated private static func eventChannelScore(_ stream: XtreamStream, game: SportsGame,
                                                      preparedGame: ProfessionalChannelMatcher.PreparedGame,
                                                      listings: [CurrentProgram], category: String, now: Date,
                                                      readings: EventChannelReadings = .init(),
                                                      matchup: CollegeChannelMatcher.Matchup? = nil) -> Int? {
        guard !["radio", "radio_streams", "movie", "series", "episode", "video", "vod"]
            .contains(stream.streamType?.lowercased() ?? "") else { return nil }
        // A college score reads the matchup and the listings, not this.
        let unread = ProfessionalChannelMatcher.PreparedChannel(padded: "", eligible: true, listings: [])
        // The listings at `places` as if they were the channel's whole guide.
        func score(at places: [Int], titlesOnly: Bool = false) -> Int? {
            let entries = places.map { index in
                let program = listings[index]
                return titlesOnly ? CurrentProgram(channelID: program.channelID, title: program.title,
                    detail: "", start: program.start, end: program.end) : program
            }
            if game.league.isCollege {
                let near = places.filter { nearCollegeGame(listings[$0], game: game, now: now) }
                return professionalScore(stream, game: game, preparedGame: preparedGame, channel: unread,
                    listings: entries, matchup: matchup, collegeChannel: readings.collegeChannel(stream,
                        guide: listings, at: near, titlesOnly: titlesOnly), now: now)
            }
            return professionalScore(stream, game: game, preparedGame: preparedGame,
                channel: readings.channel(stream, guide: listings, at: places, titlesOnly: titlesOnly),
                listings: entries, now: now)
        }
        func evidence() -> Int? {
            if game.league.isCollege { return score(at: Array(listings.indices)) }
            return professionalScore(stream, game: game, preparedGame: preparedGame,
                channel: readings.channel(stream, guide: listings), listings: listings, now: now)
        }
        // Every check from here has to pass, so they run cheapest first. What
        // is on at the game's time turns most channels away, and is one
        // listing to read; the evidence reads the channel's whole guide.
        let point = game.isLive ? now : game.start
        var current = listings.indices.filter {
            listings[$0].end > listings[$0].start && listings[$0].start <= point && point < listings[$0].end
        }
        if game.league == .ufc, !game.isLive {
            // Before a card, its channel is often off air or counting down
            // until the main card: what it lists across the card that names
            // the card is what counts, not what is on as the prelims begin.
            let cardEnd = game.start.addingTimeInterval(ufcCardLength)
            current = listings.indices.filter {
                listings[$0].end > listings[$0].start && listings[$0].start < cardEnd
                    && listings[$0].end > game.start && score(at: [$0]) != nil
            }
        }
        // A truly guide-free, explicit event feed remains usable. An expired
        // guide is not evidence of what an old event-channel name carries now.
        guard !current.isEmpty || listings.isEmpty,
              current.allSatisfy({ score(at: [$0]) != nil }) else { return nil }
        if game.league == .soccer {
            let women = ["fifa.wwc", "usa.nwsl"].contains(game.competition?.id ?? "")
            guard EventChannelEvidence.allowsSoccerContext(stream.name + " " + category, women: women) else { return nil }
        }
        if let race = game.race {
            guard EventChannelEvidence.allowsRacingSession(stream.name, session: race.title) else { return nil }
        }
        let teams = eventChannelTeams[game.league] ?? []
        let participants = Set(preparedGame.away + preparedGame.home)
        let source = readings.source(stream, category: category, league: game.league, date: game.start, teams: teams)
        guard source.isAllowed, !source.names(anyBut: participants) else { return nil }
        if !game.isEvent, !game.league.isRacing,
           !preparedGame.away.isEmpty, !preparedGame.home.isEmpty, source.namesMatchup {
            let name = readings.paddedName(stream)
            guard preparedGame.away.contains(where: name.contains),
                  preparedGame.home.contains(where: name.contains) else { return nil }
        }
        for index in current {
            let program = readings.program(stream, guide: listings, at: index, league: game.league,
                                           date: game.start, teams: teams)
            guard program.isAllowed else { return nil }
            if program.isGeneric {
                guard !program.names(anyBut: participants) else { return nil }
            } else {
                // Mentions in a synopsis cannot turn an unrelated titled show
                // into this event. Preserve the original description's vetoes.
                guard score(at: [index], titlesOnly: true) != nil else { return nil }
            }
        }
        return evidence()
    }

    nonisolated static func matchingEventChannels(for game: SportsGame, candidates: [XtreamStream],
                                                  programs: [String: [CurrentProgram]], categories: [XtreamCategory],
                                                  board: [[String]] = [],
                                                  now: Date, deadline: TimeInterval? = nil,
                                                  readings: EventChannelReadings = .init()) -> [LiveEventChannel] {
        let prepared = Self.prepared(game)
        // Worked out once for the game, not once per channel per listing.
        let matchup = game.league.isCollege ? Self.collegeMatchup(game) : nil
        let groups = Dictionary(categories.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
        var result: [LiveEventChannel] = []
        var seen: Set<Int> = []
        var categoryEligibility: [String: Bool] = [:]
        for stream in candidates {
            guard !Task.isCancelled else { return [] }
            if let deadline, ProcessInfo.processInfo.systemUptime >= deadline { break }
            guard seen.insert(stream.id).inserted else { continue }
            let categoryID = stream.categoryID ?? ""
            if categoryEligibility[categoryID] == nil {
                // Category vetoes are independent of the channel/guide. Check
                // once before preparing an excluded pool's thousands of feeds.
                categoryEligibility[categoryID] = readings.allows(category: groups[categoryID] ?? "", league: game.league)
            }
            guard categoryEligibility[categoryID] == true else { continue }
            let listings = programs[stream.epgChannelID ?? ""] ?? []
            guard let score = Self.eventChannelScore(stream, game: game, preparedGame: prepared,
                listings: listings, category: groups[stream.categoryID ?? ""] ?? "", now: now,
                readings: readings, matchup: matchup) else { continue }
            let point = game.isLive ? now : game.start
            let program = listings.first { $0.start <= point && point < $0.end }
            let shared = game.league.isTennis && game.isEvent
                && sharesCoverage(readings.channel(stream, guide: listings), game: game, board: board, now: now)
            result.append(.init(stream: stream, program: program, evidence: score, quality: .init(name: stream.name),
                                sharedCoverage: shared))
        }
        let foreign = Set(result.filter { ChannelLanguage.isForeign(name: $0.stream.name,
            category: groups[$0.stream.categoryID ?? ""] ?? "") }.map(\.id))
        let qualities = Dictionary(result.map { ($0.id, $0.quality) }, uniquingKeysWith: { first, _ in first })
        let shared = Set(result.filter(\.sharedCoverage).map(\.id))
        return result.sorted { ranksAhead(($0.id, $0.evidence), of: ($1.id, $1.evidence), foreign: foreign,
                                          qualities: qualities, shared: shared) }
    }

    /// A saved match whose channels' names or listings have changed, judged
    /// again on what they say now. A guide that moved a game by five minutes
    /// or reworded its listing still names the game, and its channel should
    /// not disappear until the whole slate has been searched again. The rules
    /// are the ones that found it: a channel now showing something else fails.
    nonisolated static func recheck(_ saved: PreparedLiveMatch, game: SportsGame, candidates: [XtreamStream],
                                            programs: [String: [CurrentProgram]], categories: [XtreamCategory],
                                            board: [[String]], preparedAt: Date, now: Date = Date()) -> PreparedLiveMatch? {
        guard game.isLive || game.isUpcoming, PreparedLiveMatch.identity(for: game) == saved.identity else { return nil }
        let verified = matchingEventChannels(for: game, candidates: candidates, programs: programs,
                                             categories: categories, board: board, now: now)
        guard !verified.isEmpty else { return nil }
        let primary = verified.first { $0.id == saved.primary?.id } ?? verified.first { !$0.sharedCoverage }
        var evidence: [String: [CurrentProgram]] = [:], names: [String: String] = [:]
        let groups = Dictionary(categories.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
        for stream in verified.map(\.stream) {
            if let key = stream.epgChannelID {
                evidence[key] = PreparedLiveMatch.evidence(programs[key] ?? [], eventStart: game.start, preparedAt: preparedAt)
            }
            if let key = stream.categoryID { names[key] = groups[key] ?? "" }
        }
        return PreparedLiveMatch(preparedAt: preparedAt, eventStart: game.start, identity: saved.identity,
            primary: primary?.stream, alternatives: verified, programs: evidence, categoryNames: names)
    }

    /// Match today's games to channels.
    ///
    /// iOS stops superseded work instead of queuing full passes or allowing
    /// stale passes to consume CPU until their result is rejected. Generation
    /// and provider checks still protect publication on both platforms.
    private func rebuildGameStreamCache(force: Bool = false) async {
        #if os(tvOS)
        // Live preparation remains independent of a long upcoming slate.
        let provider = providerGeneration
        await prepareTVLiveGames()
        guard providerGeneration == provider, !Task.isCancelled else { return }
        await tvMatchingQueue.run(force: force) { [weak self] force in
            guard let self, self.providerGeneration == provider else { return }
            await self.performGameStreamCacheRebuild(force: force)
        }
        #else
        let provider = providerGeneration
        await mobileMatchingQueue.run(force: force) { [weak self] force in
            guard let self, self.providerGeneration == provider else { return }
            await self.performGameStreamCacheRebuild(force: force)
        }
        #endif
    }

    private func performGameStreamCacheRebuild(force: Bool) async {
        #if os(iOS)
        guard !preparationSuspended else { return }
        #endif
        guard !Task.isCancelled else { return }
        // A schedule response may arrive before startup/index rebuilding finishes.
        // The completed index rebuild will match the latest schedule itself.
        guard sportsIndexReady else { return }
        let now = Date()
        let settled = providerDataIsSettled
        let allGames = SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }
        let dailyDue = channelsValidatedThisSession && guideValidatedThisSession
            && PreparedMatchPolicy.needsRefresh(preparedAt: dailyPreparedAt, now: now)
        let games = allGames.filter { game in
            guard game.isLive || game.isUpcoming else { return false }
            guard settled else { return preparedMatch(for: game, now: now) == nil }
            if eventsNeedingPreparation.contains(game.id) { return true }
            guard !dailyDue, let saved = preparedMatch(for: game, now: now) else { return true }
            if saved.primary != nil || !saved.alternatives.isEmpty { return false }
            let nearStart = abs(now.timeIntervalSince(game.start)) < ProviderRefreshPolicy.window
            return now.timeIntervalSince(saved.preparedAt) >= (nearStart ? 120 : Self.scoreOnlyRematchInterval)
        }
        guard !games.isEmpty else {
            if dailyDue { dailyPreparedAt = now; persistPreparedMatches() }
            return
        }
        lastMatchingPass = Date()
        channelMatchingWorkCount += 1
        defer { channelMatchingWorkCount -= 1 }
        let generation = UUID()
        matchGeneration = generation
        let progress = refreshProgress
        let matchingWork = progress.start(.matching)
        defer { progress.finish(matchingWork) }
        let profileID = activeProfile?.id
        let sourceGeneration = indexGeneration
        let leagues = leagueStreamCache
        let trace = StartupTrace.shared
        let listings = programsByChannel
        // College event channels may have neither a league token nor a network
        // name. Let the college policy inspect them without changing other indexes.
        let currentStreams = streams
        let currentCategories = categories
        let identities = matchIdentities(now: now)
        let previousMatches = gameStreamCache
        let previousEvidence = matchEvidenceScores
        let previousPrepared = preparedMatches
        // Invalidate signatures immediately so an overlapping schedule update also
        // rematches against a newly installed channel index.
        if force { gameMatchSignatures = [:] }
        let previousSignatures = gameMatchSignatures
        // The candidate shortlists the last pass worked out, while the channel
        // list and guide they came from are still the ones in use. A game
        // whose identity has not changed gets the same shortlist -- or one a
        // little longer, as listings end -- so it is carried, rather than
        // every guide the provider has being read again to rebuild it.
        let carriedShortlists = mobileEventCandidates.flatMap { snapshot in
            snapshot.generation == sourceGeneration ? (identities: snapshot.identities, games: snapshot.games) : nil
        }
        // Short work now, and the thing someone opening Sports is waiting for.
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            // Timed in two halves. The detail above counts only the league
            // buckets, and four rounds of tuning went into the half they
            // describe while the other half -- college, which casts its net
            // over every channel the provider has -- went unmeasured.
            var collegeSeconds = 0.0
            var professionalSeconds = 0.0
            func clock() -> Double { ProcessInfo.processInfo.systemUptime }

            // Everything below is read for a channel the first time the pass
            // needs it, and once. A pass that keeps every match reads the
            // kept channels' guides and no others; the first pass for a
            // channel list and guide still reads them all, building the
            // shortlists.
            //
            // Listings that have already finished are kept now, because the
            // Guide draws an hour of history and cannot show what was thrown
            // away. The matchers were never given them: the parser used to
            // drop them before anything saw them, and a matcher handed a
            // listing that ended an hour ago can credit a channel for a game
            // that is no longer on it. Matching sees exactly what it always saw.
            var currentGuides: [String: [CurrentProgram]] = [:]
            func guide(_ key: String) -> [CurrentProgram] {
                if let known = currentGuides[key] { return known }
                let entries = (listings[key] ?? []).filter { $0.end > now }
                currentGuides[key] = entries
                return entries
            }
            var preparedGuides: [String: [ProfessionalChannelMatcher.PreparedListing]] = [:]
            func preparedGuide(_ key: String) -> [ProfessionalChannelMatcher.PreparedListing] {
                if let known = preparedGuides[key] { return known }
                let prepared = ProfessionalChannelMatcher.prepare(guide(key).map {
                    .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
                })
                preparedGuides[key] = prepared
                return prepared
            }
            // A channel's name and listings normalized once for the pass
            // rather than once for each of sixty-six games.
            var preparedChannels: [Int: ProfessionalChannelMatcher.PreparedChannel] = [:]
            func preparedChannel(_ stream: XtreamStream) -> ProfessionalChannelMatcher.PreparedChannel {
                if let known = preparedChannels[stream.id] { return known }
                let prepared = ProfessionalChannelMatcher.prepare(channel: stream.name,
                                                                  listings: preparedGuide(stream.epgChannelID ?? ""))
                preparedChannels[stream.id] = prepared
                return prepared
            }

            let collegeSlate = games.filter { $0.league.isCollege && ($0.isLive || $0.isUpcoming) }.map(Self.collegeMatchup)
            let categoryNames = currentCategories.reduce(into: [String: String]()) { $0[$1.id] = $1.matchingName.lowercased() }
            let excludedFromCollege = Set(categoryNames.filter { _, name in
                ["radio", "audio", "wnba", "high school", "nfhs"].contains(where: { name.contains($0) })
            }.keys)
            let collegeStreams = collegeSlate.isEmpty ? [] : currentStreams.filter { stream in
                !["radio", "radio_streams"].contains(stream.streamType?.lowercased() ?? "")
                    && !excludedFromCollege.contains(stream.categoryID ?? "")
            }
            let collegeStreamsByID = Dictionary(grouping: collegeStreams, by: \.id)
            let collegeStreamIDs = Set(collegeStreamsByID.keys)
            // Only a shortlisted channel's guide is ever normalized, once,
            // including for its duplicate stream qualities.
            var collegeGuides: [String: [CollegeChannelMatcher.Listing]] = [:]
            // What a channel's name says, which is the same for every game.
            let collegeNames = SharedAnswers<Int, CollegeChannelMatcher.Candidate>()
            @Sendable func collegeChannel(_ stream: XtreamStream) -> CollegeChannelMatcher.Candidate {
                collegeNames.answer(for: stream.id) { .init(id: stream.id, name: stream.name, listings: []) }
            }
            func collegeCandidate(_ stream: XtreamStream) -> CollegeChannelMatcher.Candidate {
                let key = stream.epgChannelID ?? ""
                if collegeGuides[key] == nil { collegeGuides[key] = Self.collegeListings(guide(key)) }
                return CollegeChannelMatcher.Candidate(collegeChannel(stream), listings: collegeGuides[key] ?? [])
            }
            // The same readings, for many channels at once.
            func unread(_ streams: [XtreamStream], _ isRead: (String) -> Bool) -> [String] {
                var seen: Set<String> = []
                return streams.compactMap { stream in
                    let key = stream.epgChannelID ?? ""
                    return !isRead(key) && seen.insert(key).inserted ? key : nil
                }
            }
            func readCollegeGuides(_ streams: [XtreamStream]) async throws {
                let keys = unread(streams) { collegeGuides[$0] != nil }
                let read = try await ConcurrentWork.map(keys, atLeast: 8) { key in
                    Self.collegeListings((listings[key] ?? []).filter { $0.end > now })
                }
                for (key, entries) in zip(keys, read) { collegeGuides[key] = entries }
            }
            func readGuides(_ streams: [XtreamStream]) async throws {
                let keys = unread(streams) { preparedGuides[$0] != nil }
                let read = try await ConcurrentWork.map(keys, atLeast: 8) { key in
                    let entries = (listings[key] ?? []).filter { $0.end > now }
                    return (entries, ProfessionalChannelMatcher.prepare(entries.map {
                        .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
                    }))
                }
                for (key, (entries, prepared)) in zip(keys, read) {
                    currentGuides[key] = entries
                    preparedGuides[key] = prepared
                }
            }
            func carried(_ game: SportsGame) -> Set<Int>?? {
                guard let carriedShortlists, carriedShortlists.identities[game.id] == Self.matchIdentity(game) else { return nil }
                return .some(carriedShortlists.games[game.id])
            }
            // The index is built only when a game has no shortlist carried:
            // the first pass for a channel list and guide, or a game new to it.
            // One reading of the guide answers for every league. College looks
            // at every channel the provider has; the rest only at channels in
            // their own leagues' pools, which is all a score may read.
            var candidateIndex: MobileSportsCandidateIndex?
            func shortlist(_ game: SportsGame, aliases: [String]) async throws -> Set<Int>? {
                if let shortlist = carried(game) { return shortlist }
                if candidateIndex == nil {
                    var seen = collegeStreamIDs
                    let channels = collegeStreams + leagues.values.joined().filter { seen.insert($0.id).inserted }
                    let slate = collegeSlate.flatMap { $0.awayAliases + $0.homeAliases }
                        + games.filter { !$0.league.isCollege }.flatMap { game in
                            let prepared = Self.prepared(game)
                            return prepared.away + prepared.home
                        }
                    candidateIndex = try await MobileSportsCandidateIndex.build(channels: channels.map {
                        .init(id: $0.id, name: $0.name, guideID: $0.epgChannelID ?? "")
                    }, aliases: slate, listings: { key in
                        (listings[key] ?? []).filter { $0.end > now }.flatMap { [$0.title, $0.detail] }
                    })
                }
                return candidateIndex?.candidates(for: aliases)
            }
            var collegeScores = 0
            var professionalCandidatesScored = 0
            var collegeKept = 0
            var eventCandidates: [String: Set<Int>] = [:]
            try Task.checkCancellation()
            // Channels in another language, and what picture each advertises,
            // settled once for the pass and only for channels a game considers:
            // an English channel carrying the game comes before any of them.
            var foreign: Set<Int> = [], described: Set<Int> = []
            var qualities: [Int: LiveChannelQuality] = [:]
            func describe(_ stream: XtreamStream) {
                guard described.insert(stream.id).inserted else { return }
                qualities[stream.id] = LiveChannelQuality(name: stream.name)
                if ChannelLanguage.isForeign(name: stream.name, category: categoryNames[stream.categoryID ?? ""] ?? "") {
                    foreign.insert(stream.id)
                }
            }
            // The tournaments with a card, for telling a channel one shares.
            let board = Self.tournamentBoard(allGames)
            let activeIDs = Set(allGames.filter { $0.isLive || $0.isUpcoming }.map(\.id))
            var matches = previousMatches.filter { activeIDs.contains($0.key) }
            var signatures = previousSignatures.filter { activeIDs.contains($0.key) }
            var evidenceByGame = previousEvidence.filter { activeIDs.contains($0.key) }
            var processedGames = 0
            var reportedPercent = -1
            for game in games {
                try Task.checkCancellation()
                // Count completed games, including every early-continue path.
                // At most 100 main-actor updates per pass; no per-frame ticker.
                let percent = processedGames * 100 / max(1, games.count * 2)
                if percent != reportedPercent {
                    await progress.advance(matchingWork, completed: processedGames, total: games.count * 2)
                    reportedPercent = percent
                }
                processedGames += 1
                // What the match, if one is kept, was made for.
                let signature = Self.matchSignature(game)
                let mayKeep = DailyCachePolicy.canReuseMatch(savedSignature: signatures[game.id],
                    currentSignature: signature, hasMatch: matches[game.id] != nil)
                // A match in another language is not kept as it stands: it is
                // looked for again, in case an English channel carries the game.
                let keptForeign = matches[game.id].map { describe($0); return foreign.contains($0.id) } ?? false
                if game.league.isCollege {
                    guard game.isLive || game.isUpcoming else { matches[game.id] = nil; continue }
                    let collegeStart = clock()
                    defer { collegeSeconds += clock() - collegeStart }
                    let matchup = Self.collegeMatchup(game)
                    let possibleIDs = try await shortlist(game, aliases: matchup.awayAliases + matchup.homeAliases)
                    eventCandidates[game.id] = possibleIDs
                    // Kept the way every other league keeps its matches: a
                    // channel still showing the game is not looked past for
                    // another.
                    if mayKeep, !keptForeign, let kept = matches[game.id], collegeStreamsByID[kept.id] != nil,
                       let evidence = CollegeChannelMatcher.score(candidate: collegeCandidate(kept), game: matchup,
                                                                  now: now, allowNetworkFallback: false) {
                        collegeKept += 1
                        evidenceByGame[game.id] = evidence
                        let diagnostic = "game=\(game.id) network=\(game.broadcast) selectedID=\(kept.id) evidence=\(evidence) policy=college-reused"
                        Logger(subsystem: "com.nulldev85.NullSports", category: "ChannelMatch").info("\(diagnostic, privacy: .public)")
                        continue
                    }
                    let scoringPool = possibleIDs.map { ids in
                        ids.sorted().flatMap { collegeStreamsByID[$0] ?? [] }
                    } ?? collegeStreams
                    // A channel's score is its own question; which of them is
                    // best is settled below, in the pool's order.
                    try await readCollegeGuides(scoringPool)
                    let scores = try await ConcurrentWork.map(scoringPool.map(collegeCandidate), atLeast: 64) { candidate in
                        CollegeChannelMatcher.score(candidate: candidate, game: matchup,
                                                    now: now, allowNetworkFallback: false)
                    }
                    collegeScores += scoringPool.count
                    var best: (id: Int, score: Int)?
                    for (stream, score) in zip(scoringPool, scores) {
                        guard let score else { continue }
                        describe(stream)
                        if let current = best, !Self.ranksAhead((stream.id, score), of: current,
                            foreign: foreign, qualities: qualities) { continue }
                        best = (stream.id, score)
                    }
                    let selected = best.flatMap { match in collegeStreamsByID[match.id]?.first }
                    matches[game.id] = selected
                    signatures[game.id] = selected == nil ? nil : signature
                    // The evidence tier that authorized the match: a wrong game names
                    // the rule that approved it without reading the matcher's source.
                    let evidence = selected.flatMap {
                        CollegeChannelMatcher.score(candidate: collegeCandidate($0), game: matchup,
                                                    now: now, allowNetworkFallback: false)
                    }
                    evidenceByGame[game.id] = evidence
                    let diagnostic = "game=\(game.id) network=\(game.broadcast) selectedID=\(selected?.id.description ?? "none") evidence=\(evidence?.description ?? "none") policy=college-ranked-evidence"
                    Logger(subsystem: "com.nulldev85.NullSports", category: "ChannelMatch").info("\(diagnostic, privacy: .public)")
                    continue
                }
                let professionalStart = clock()
                defer { professionalSeconds += clock() - professionalStart }
                // Worked out once for this game, not once per candidate.
                let preparedGame = Self.prepared(game)
                let canIndex = [SportsLeague.nfl, .nba, .nhl, .mlb, .soccer].contains(game.league) && !game.isNFLRedZone
                let possibleIDs = canIndex ? try await shortlist(game, aliases: preparedGame.away + preparedGame.home) : nil
                eventCandidates[game.id] = possibleIDs
                // So is a tournament's channel it shares, in case one starts
                // showing that tournament alone.
                let keptShared = game.league.isTennis && game.isEvent && (matches[game.id].map { cached in
                    Self.sharesCoverage(preparedChannel(cached), game: game, board: board, now: now)
                } ?? false)
                let reused: (stream: XtreamStream, evidence: Int)? = mayKeep && !keptForeign && !keptShared
                    ? matches[game.id].flatMap { cached in
                        Self.professionalScore(cached, game: game, preparedGame: preparedGame,
                                               channel: preparedChannel(cached),
                                               listings: guide(cached.epgChannelID ?? ""), now: now)
                            .map { (cached, $0) }
                    }
                    : nil
                var evidence = reused?.evidence
                if reused == nil {
                    var candidates = leagues[game.league] ?? []
                    // These policies require team aliases in the name or guide.
                    // RedZone, racing, fights and tennis keep their full pools.
                    if let possibleIDs {
                        candidates = candidates.filter { possibleIDs.contains($0.id) }
                    }
                    professionalCandidatesScored += candidates.count
                    try await readGuides(candidates)
                    try Task.checkCancellation()
                    let scores = try await ConcurrentWork.map(candidates.map { candidate in
                        (candidate, preparedChannel(candidate), guide(candidate.epgChannelID ?? ""))
                    }, atLeast: 64) { candidate, channel, entries in
                        Self.professionalScore(candidate, game: game, preparedGame: preparedGame,
                                               channel: channel, listings: entries, now: now)
                    }
                    let scored = zip(candidates, scores).compactMap { candidate, score in
                        score.map { (stream: candidate, score: $0) }
                    }
                    for entry in scored { describe(entry.stream) }
                    if let stream = Self.matchedStream(for: game, scored: scored, channels: preparedChannels,
                                                       foreign: foreign, qualities: qualities,
                                                       board: board, now: now) {
                        matches[game.id] = stream
                        signatures[game.id] = signature
                        evidence = Self.professionalScore(stream, game: game, preparedGame: preparedGame,
                                                          channel: preparedChannel(stream),
                                                          listings: guide(stream.epgChannelID ?? ""), now: now)
                    } else {
                        matches.removeValue(forKey: game.id)
                        signatures.removeValue(forKey: game.id)
                    }
                }
                evidenceByGame[game.id] = evidence
                // Mirrors the college diagnostic above: a "no matching channel" report,
                // and the evidence tier behind a wrong one, should be readable from
                // device logs without static code review.
                let diagnostic = "game=\(game.id) network=\(game.broadcast) selectedID=\(matches[game.id]?.id.description ?? "none") evidence=\(evidence?.description ?? "none") candidates=\((leagues[game.league] ?? []).count) policy=\(reused == nil ? "professional-fresh" : "professional-reused")"
                Logger(subsystem: "com.nulldev85.NullSports", category: "ChannelMatch").info("\(diagnostic, privacy: .public)")
            }
            // Prepare the Channels menu in the same background pass. Retain
            // only real matches and their evidence, not the provider's catalog.
            var preparedResults = previousPrepared.filter { activeIDs.contains($0.key) }
            let alternativesStarted = clock()
            let outsideCollege = collegeSlate.isEmpty ? [] : currentStreams.filter { !collegeStreamIDs.contains($0.id) }
            // Each game's channels are its own question, so they are worked out
            // side by side, and put together in the slate's order below.
            let possibleByGame = eventCandidates
            let readings = EventChannelReadings(channels: preparedChannels, collegeNames: collegeNames, from: now)
            var alternativesByGame: [[LiveEventChannel]] = []
            for first in stride(from: 0, to: games.count, by: 16) {
                let completed = games.count + first
                let percent = completed * 100 / max(1, games.count * 2)
                if percent != reportedPercent {
                    await progress.advance(matchingWork, completed: completed, total: games.count * 2)
                    reportedPercent = percent
                }
                let batch = Array(games[first..<min(first + 16, games.count)])
                alternativesByGame += try await ConcurrentWork.map(batch) { game in
                    var candidates = game.league.isCollege ? currentStreams : (leagues[game.league] ?? [])
                    if let possible = possibleByGame[game.id] {
                        candidates = game.league.isCollege
                            ? possible.sorted().flatMap { collegeStreamsByID[$0] ?? [] } + outsideCollege
                            : candidates.filter { possible.contains($0.id) }
                    }
                    return Self.matchingEventChannels(for: game, candidates: candidates,
                        programs: listings, categories: currentCategories, board: board, now: now, readings: readings)
                }
            }
            for (game, alternatives) in zip(games, alternativesByGame) {
                try Task.checkCancellation()
                let selected = matches[game.id] ?? alternatives.first(where: { !$0.sharedCoverage })?.stream
                if let selected {
                    matches[game.id] = selected
                    signatures[game.id] = Self.matchSignature(game)
                    if let entry = alternatives.first(where: { $0.id == selected.id }) {
                        evidenceByGame[game.id] = entry.evidence
                    }
                }
                var evidence: [String: [CurrentProgram]] = [:]
                var groups: [String: String] = [:]
                for stream in (selected.map { [$0] } ?? []) + alternatives.map(\.stream) {
                    if let key = stream.epgChannelID {
                        evidence[key] = PreparedLiveMatch.evidence(listings[key] ?? [], eventStart: game.start, preparedAt: now)
                    }
                    if let key = stream.categoryID { groups[key] = categoryNames[key] ?? "" }
                }
                // Keep original category spelling: it is compared to fresh
                // category metadata, as well as fed to the strict scorer.
                for category in currentCategories where groups[category.id] != nil {
                    groups[category.id] = category.matchingName
                }
                preparedResults[game.id] = PreparedLiveMatch(preparedAt: now, eventStart: game.start,
                    identity: Self.matchIdentity(game), primary: selected, alternatives: alternatives,
                    programs: evidence, categoryNames: groups)
            }
            await trace.append("prepare event channels", seconds: clock() - alternativesStarted,
                detail: "\(games.count) games; reused prepared channel/guide facts")
            await progress.advance(matchingWork, completed: games.count * 2, total: games.count * 2)
            await trace.note("candidate scores", "college \(collegeScores) (\(collegeKept) kept), professional \(professionalCandidatesScored); \(preparedChannels.count) channels and \(Set(currentGuides.keys).union(collegeGuides.keys).count) guides read; shortlists \(candidateIndex.map { "rebuilt from \($0.guideChannelsRead) guides" } ?? "carried"); full evidence checks retained")
            return (matches, signatures, matches != previousMatches, evidenceByGame,
                    collegeSlate.count, collegeStreams.count, collegeSeconds, professionalSeconds,
                    (eventCandidates, collegeStreamIDs), preparedResults)
        }
        #if os(tvOS)
        tvMatchingWorkerCancel = { worker.cancel() }
        defer { if matchGeneration == generation { tvMatchingWorkerCancel = nil } }
        #endif
        #if os(iOS)
        let workID = mobileSportsWork.replace(.matching, cancel: { worker.cancel() })
        defer { mobileSportsWork.finish(.matching, id: workID) }
        #endif
        guard let result = try? await trace.measure("match games to channels",
            detail: "\(games.count) games, \(leagues.values.map(\.count).reduce(0, +)) league candidates", {
                try await worker.value
            }) else {
            trace.note("matching superseded", "obsolete work stopped")
            return
        }
        trace.note("  college", "\(result.4) games over \(result.5) candidates, "
                   + String(format: "%.1fs", result.6))
        trace.note("  professional", String(format: "%.1fs", result.7))
        guard DailyCachePolicy.shouldApplyRebuild(resultGeneration: generation, currentGeneration: matchGeneration,
            resultProfileID: profileID, currentProfileID: activeProfile?.id) else { return }
        #if os(tvOS)
        if settled { await beforeTVMatchPublication?() }
        guard DailyCachePolicy.shouldApplyRebuild(resultGeneration: generation, currentGeneration: matchGeneration,
            resultProfileID: profileID, currentProfileID: activeProfile?.id) else { return }
        #endif
        let currentIdentities = matchIdentities(now: Date())
        let publication = PreparedMatchPublication(requested: Set(games.map(\.id)),
            snapshot: identities, current: currentIdentities)
        var freshMatches = gameStreamCache.filter {
            currentIdentities[$0.key] != nil && currentIdentities[$0.key] == matchedGameIdentities[$0.key]
        }
        var freshIdentities = matchedGameIdentities.filter { currentIdentities[$0.key] == $0.value }
        var freshPrepared = preparedMatches.filter { currentIdentities[$0.key] == $0.value.identity }
        var freshSignatures = gameMatchSignatures.filter { currentIdentities[$0.key] != nil }
        var freshEvidence = matchEvidenceScores.filter { currentIdentities[$0.key] != nil }
        // Unsettled data can find a game's channel, not rule one out.
        let published = settled ? publication.accepted
            : publication.accepted.filter { result.9[$0].map { !$0.streams.isEmpty } ?? false }
        for id in published {
            freshMatches[id] = result.0[id]
            freshIdentities[id] = result.0[id] == nil ? nil : currentIdentities[id]
            freshPrepared[id] = result.9[id]
            freshSignatures[id] = result.1[id]
            freshEvidence[id] = result.3[id]
        }
        let identityChanged = freshIdentities != matchedGameIdentities
        if freshMatches != gameStreamCache { gameStreamCache = freshMatches }
        matchedGameIdentities = freshIdentities
        preparedMatches = freshPrepared
        gameMatchSignatures = freshSignatures
        if matchEvidenceScores != freshEvidence { matchEvidenceScores = freshEvidence }
        if settled { didCompleteMatching = publication.rejected.isEmpty }
        // A pass for a few new games leaves the others' shortlists standing:
        // they are from the same channels and guide, and the Channels menu and
        // the next full pass would otherwise search everything again.
        let keptShortlists = mobileEventCandidates.flatMap { $0.generation == sourceGeneration ? $0 : nil }
        var shortlistIdentities = (keptShortlists?.identities ?? [:]).filter { currentIdentities[$0.key] == $0.value }
        var shortlists = (keptShortlists?.games ?? [:]).filter { shortlistIdentities[$0.key] != nil }
        for game in games where publication.accepted.contains(game.id) {
            shortlistIdentities[game.id] = Self.matchIdentity(game)
            shortlists[game.id] = result.8.0[game.id]
        }
        mobileEventCandidates = (sourceGeneration, shortlistIdentities, shortlists,
                                 result.8.1.isEmpty ? keptShortlists?.collegePool ?? [] : result.8.1)
        // The completed daily baseline remains useful. Only changed/new events
        // need a follow-up; they must not trigger another provider download.
        if dailyDue { dailyPreparedAt = now }
        if settled {
            eventsNeedingPreparation.subtract(publication.accepted)
            eventsNeedingPreparation.formUnion(publication.rejected.filter { currentIdentities[$0] != nil })
        } else {
            eventsNeedingPreparation.formUnion(published)
        }
        persistPreparedMatches()
        await promoteCachedMatchesIfSafe()
        guard DailyCachePolicy.shouldApplyRebuild(resultGeneration: generation, currentGeneration: matchGeneration,
            resultProfileID: profileID, currentProfileID: activeProfile?.id) else { return }
        // Save changed matching results without rewriting the full guide on
        // every score/clock update. Writes remain serialized and atomic.
        if settled, let profileID, force || result.2 || identityChanged || matchIdentities(now: now) != lastSavedMatchIdentities
            || lastSavedMatchDay.map({ !Calendar.current.isDate($0, inSameDayAs: now) }) != false {
            saveCache(profileID: profileID)
        }
    }

    #if os(tvOS)
    /// Background preparation only. Live taps continue to read saved results;
    /// they never start a channel search. Concurrent refreshes share this work.
    private func prepareTVLiveGames() async {
        guard sportsIndexReady, channelsValidatedThisSession, guideValidatedThisSession else { return }
        tvLivePreparationRequested = true
        if let pending = tvLivePreparation {
            await pending.task.value
            return
        }
        let id = UUID(), provider = providerGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if self.tvLivePreparation?.id == id { self.tvLivePreparation = nil } }
            while self.tvLivePreparationRequested, self.providerGeneration == provider, !Task.isCancelled {
                self.tvLivePreparationRequested = false
                await self.prepareTVLiveGameBatch(provider: provider)
            }
        }
        tvLivePreparation = (id, task)
        await task.value
        if tvLivePreparation?.id == id { tvLivePreparation = nil }
    }

    private func prepareTVLiveGameBatch(provider: UUID) async {
        guard sportsIndexReady, channelsValidatedThisSession, guideValidatedThisSession else { return }
        let now = Date(), index = indexGeneration
        let channelRevision = streamsRevision, listingRevision = guideRevision
        let allGames = gamesByLeague.values.flatMap { $0 }
        let live = allGames.filter { $0.isLive && preparedMatch(for: $0, now: now) == nil }
            .sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        guard !live.isEmpty else { return }
        let progress = refreshProgress
        let work = progress.start(.matching)
        defer { progress.finish(work) }
        channelMatchingWorkCount += 1
        defer { channelMatchingWorkCount -= 1 }
        let programs = programsByChannel, groups = categories, allStreams = streams
        let board = Self.tournamentBoard(allGames)
        let names = Dictionary(groups.map { ($0.id, $0.matchingName) }, uniquingKeysWith: { first, _ in first })
        // One reading of the guide finds the few channels worth scoring for
        // every live game, instead of the whole pool being read for each.
        let pools = leagueStreamCache
        let indexWorker = Task.detached(priority: .userInitiated) { () async throws -> (shortlists: [String: Set<Int>], collegeIDs: Set<Int>) in
            var collegeStreams: [XtreamStream] = []
            if live.contains(where: \.league.isCollege) {
                let excluded = Set(groups.filter { group in
                    let name = group.matchingName.lowercased()
                    return ["radio", "audio", "wnba", "high school", "nfhs"].contains(where: { name.contains($0) })
                }.map(\.id))
                collegeStreams = allStreams.filter {
                    !["radio", "radio_streams"].contains($0.streamType?.lowercased() ?? "")
                        && !excluded.contains($0.categoryID ?? "")
                }
            }
            var aliases: [String: [String]] = [:]
            for game in live {
                if game.league.isCollege {
                    let matchup = Self.collegeMatchup(game)
                    aliases[game.id] = matchup.awayAliases + matchup.homeAliases
                } else if [.nfl, .nba, .nhl, .mlb, .soccer].contains(game.league), !game.isNFLRedZone {
                    let prepared = Self.prepared(game)
                    aliases[game.id] = prepared.away + prepared.home
                }
            }
            let collegeIDs = Set(collegeStreams.map(\.id))
            var seen = collegeIDs
            let others = Set(live.filter { !$0.league.isCollege && aliases[$0.id] != nil }.map(\.league))
                .flatMap { pools[$0] ?? [] }.filter { seen.insert($0.id).inserted }
            let candidates = try await MobileSportsCandidateIndex.build(channels: (collegeStreams + others).map {
                .init(id: $0.id, name: $0.name, guideID: $0.epgChannelID ?? "")
            }, aliases: aliases.values.flatMap { $0 }, listings: { key in
                (programs[key] ?? []).filter { $0.end > now }.flatMap { [$0.title, $0.detail] }
            })
            return (aliases.compactMapValues { candidates.candidates(for: $0) }, collegeIDs)
        }
        let indexed = await withTaskCancellationHandler {
            try? await indexWorker.value
        } onCancel: { indexWorker.cancel() }
        guard !Task.isCancelled, providerGeneration == provider, indexGeneration == index,
              streamsRevision == channelRevision, guideRevision == listingRevision,
              sportsIndexReady else { return }
        // The next few games are looked up while this one is, and share what
        // they read. Each is still published in its turn, the moment it is ready.
        let readings = EventChannelReadings()
        var workers: [Task<[LiveEventChannel], Never>] = []
        defer { for worker in workers { worker.cancel() } }
        func startLookup(_ game: SportsGame) {
            var candidates = game.league.isCollege ? allStreams : (pools[game.league] ?? [])
            if let indexed, let possible = indexed.shortlists[game.id] {
                candidates = candidates.filter {
                    possible.contains($0.id) || (game.league.isCollege && !indexed.collegeIDs.contains($0.id))
                }
            }
            workers.append(Task.detached(priority: .userInitiated) { [candidates] in
                Self.matchingEventChannels(for: game, candidates: candidates, programs: programs,
                    categories: groups, board: board, now: now, readings: readings)
            })
        }
        for (offset, game) in live.enumerated() {
            progress.advance(work, completed: offset, total: live.count)
            guard !Task.isCancelled, providerGeneration == provider, indexGeneration == index,
                  streamsRevision == channelRevision, guideRevision == listingRevision,
                  sportsIndexReady else { return }
            while workers.count < min(offset + 3, live.count) { startLookup(live[workers.count]) }
            let worker = workers[offset]
            let channels = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, providerGeneration == provider, indexGeneration == index,
                  streamsRevision == channelRevision, guideRevision == listingRevision,
                  sportsIndexReady else { return }
            guard let current = gamesByLeague[game.league]?.first(where: { $0.id == game.id }),
                  current.isLive, Self.matchIdentity(current) == Self.matchIdentity(game) else { continue }
            let primary = channels.first(where: { !$0.sharedCoverage })?.stream
            var evidence: [String: [CurrentProgram]] = [:], categories: [String: String] = [:]
            for channel in channels {
                if let key = channel.stream.epgChannelID { evidence[key] = programs[key] ?? [] }
                if let key = channel.stream.categoryID { categories[key] = names[key] ?? "" }
            }
            let identity = Self.matchIdentity(current)
            preparedMatches[game.id] = PreparedLiveMatch(preparedAt: now, eventStart: current.start,
                identity: identity, primary: primary, alternatives: channels,
                programs: evidence, categoryNames: categories)
            gameStreamCache[game.id] = primary
            matchedGameIdentities[game.id] = primary == nil ? nil : identity
            gameMatchSignatures[game.id] = primary == nil ? nil : Self.matchSignature(current)
            matchEvidenceScores[game.id] = channels.first(where: { $0.id == primary?.id })?.evidence
            eventsNeedingPreparation.remove(game.id)
            // Publish durable playback as each live event settles; a long
            // remaining slate must not prevent the next launch using it.
            persistPreparedMatches()
            StartupTrace.shared.note("TV live game prepared", "\(game.id); \(channels.count) verified feeds; remaining slate runs behind playback")
            // Let the Live screen consume this game's result before the next
            // event is scored. No global completion flag is needed to play it.
            await Task.yield()
        }
        guard providerGeneration == provider else { return }
        progress.advance(work, completed: live.count, total: live.count)
        persistPreparedMatches()
    }
    #endif

    // XMLTV is normally the slowest startup request. Reuse its same-day parsed
    // evidence while the replacement downloads, but only for a freshly returned
    // channel whose ID, name and EPG binding are all unchanged. The ordinary
    // matcher still rechecks the game, preserving every evidence threshold.
    /// Re-confirm the matches restored from cache against the channel list the
    /// server just returned.
    ///
    /// This used to run on the main actor, and it is not small work: a
    /// dictionary built from every one of twenty-six thousand channels, and
    /// then, for each game, a channel name and a day of its listings put
    /// through folding, lowercasing, splitting and rejoining. It runs whenever
    /// matching finishes and whenever a refresh lands, several times a launch.
    ///
    /// That is what froze the app. The picture kept playing -- video decodes
    /// on its own threads -- while nothing on screen would respond, and then
    /// the picture stopped too. The work happens in a detached task now and
    /// only the answer comes back to the main actor.
    private func promoteCachedMatchesIfSafe() async {
        guard channelsValidatedThisSession else {
            fastValidatedGameIDs = []
            return
        }
        guard !restoredMatchGameIDs.isEmpty else { return }
        let currentStreams = streams
        let games = gamesByLeague.values.flatMap { $0 }
        let restored = restoredMatchGameIDs
        let validatedLeagues = scheduleValidatedLeagues
        let identities = matchedGameIdentities
        let cache = gameStreamCache
        let listings = programsByChannel
        let now = Date()
        let generation = UUID()
        promoteGeneration = generation

        let found = await Task.detached(priority: .userInitiated) {
            let freshByID = Dictionary(grouping: currentStreams, by: \.id).compactMapValues { $0.first }
            var matches: [String: XtreamStream] = [:]
            var evidenceByGame: [String: Int] = [:]
            for game in games {
                guard restored.contains(game.id),
                      validatedLeagues.contains(game.league),
                      identities[game.id] == Self.matchIdentity(game),
                      let cached = cache[game.id], let fresh = freshByID[cached.id],
                      DailyCachePolicy.isSameChannelSlot(cachedID: cached.id, freshID: fresh.id,
                        cachedName: cached.name, freshName: fresh.name,
                        cachedEPG: cached.epgChannelID, freshEPG: fresh.epgChannelID) else { continue }
                let freshListings = fresh.epgChannelID.flatMap { listings[$0] } ?? []
                let evidence: Int?
                if game.league.isCollege {
                    evidence = CollegeChannelMatcher.score(channel: fresh.name,
                        listings: Self.collegeListings(freshListings),
                        game: Self.collegeMatchup(game), now: now, allowNetworkFallback: false)
                } else {
                    evidence = Self.professionalScore(
                        fresh, game: game, preparedGame: Self.prepared(game),
                        channel: ProfessionalChannelMatcher.prepare(
                            channel: fresh.name,
                            listings: Self.matcherListings(["": freshListings])[""] ?? []),
                        listings: freshListings, now: now)
                }
                guard let evidence else { continue }
                matches[game.id] = fresh
                evidenceByGame[game.id] = evidence
            }
            return (matches, evidenceByGame)
        }.value

        // A newer pass, or a different provider, owns the answer now.
        guard promoteGeneration == generation else { return }
        var refreshedMatches = gameStreamCache
        var refreshedEvidence = matchEvidenceScores
        for (id, stream) in found.0 { refreshedMatches[id] = stream }
        for (id, evidence) in found.1 { refreshedEvidence[id] = evidence }
        let validated = Set(found.0.keys)
        if refreshedMatches != gameStreamCache { gameStreamCache = refreshedMatches }
        if refreshedEvidence != matchEvidenceScores { matchEvidenceScores = refreshedEvidence }
        if validated != fastValidatedGameIDs { fastValidatedGameIDs = validated }
    }

    func guidePrograms(for stream: XtreamStream) -> [CurrentProgram] {
        #if os(iOS)
        if let source = combinedSources[stream.id], combinedRoot == nil {
            return source.library.guidePrograms(for: source.stream)
        }
        #endif
        return programs(for: stream)
    }

    /// `recentsOnly` is defaulted so the Apple TV call sites are unaffected.
    func guideStreams(categoryID: String?, favoritesOnly: Bool, query: String,
                      recentsOnly: Bool = false) -> [XtreamStream] {
        if let cached = guideListCache, cached.category == categoryID,
           cached.favorites == favoritesOnly, cached.recents == recentsOnly,
           cached.query == query { return cached.streams }
        let recentIDs = recentsOnly ? Set(recentStreamOrder) : []
        let favoriteIDs = favoritesOnly ? Set(favoriteStreamOrder) : []
        let filtered = streams.filter { stream in
            guard stream.streamType?.lowercased() != "radio_streams",
                  stream.streamType?.lowercased() != "radio" else { return false }
            if favoritesOnly && !favoriteIDs.contains(stream.id) { return false }
            if recentsOnly && !recentIDs.contains(stream.id) { return false }
            if let categoryID, stream.categoryID != categoryID { return false }
            return query.isEmpty || stream.name.localizedCaseInsensitiveContains(query)
        }
        let result: [XtreamStream]
        if favoritesOnly {
            let streamsByID = Dictionary(grouping: filtered, by: \.id).compactMapValues { $0.first }
            result = favoriteStreamOrder.compactMap { streamsByID[$0] }
        } else if recentsOnly {
            // Most recently watched first — the order is the whole point.
            let streamsByID = Dictionary(grouping: filtered, by: \.id).compactMapValues { $0.first }
            result = recentStreamOrder.compactMap { streamsByID[$0] }
        } else {
            result = filtered.sorted {
                if ($0.num ?? Int.max) != ($1.num ?? Int.max) { return ($0.num ?? Int.max) < ($1.num ?? Int.max) }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        guideListCache = (categoryID, favoritesOnly, recentsOnly, query, result)
        return result
    }

    func isFavorite(_ stream: XtreamStream) -> Bool {
        favoriteStreamOrder.contains(stream.id)
    }

    func addFavorite(_ stream: XtreamStream) {
        #if os(iOS)
        guard canUseProviderStream(stream) else { return }
        if let source = combinedSources[stream.id] { source.library.addFavorite(source.stream) }
        #endif
        guard !isFavorite(stream) else { return }
        favoriteStreamOrder.append(stream.id)
        persistFavorites()
    }

    func removeFavorite(_ stream: XtreamStream) {
        #if os(iOS)
        guard canUseProviderStream(stream) else { return }
        if let source = combinedSources[stream.id] { source.library.removeFavorite(source.stream) }
        #endif
        favoriteStreamOrder.removeAll { $0 == stream.id }
        persistFavorites()
    }

    func canMoveFavorite(_ stream: XtreamStream, offset: Int) -> Bool {
        guard let index = favoriteStreamOrder.firstIndex(of: stream.id) else { return false }
        return favoriteStreamOrder.indices.contains(index + offset)
    }

    func moveFavorite(_ stream: XtreamStream, offset: Int) {
        guard let index = favoriteStreamOrder.firstIndex(of: stream.id),
              favoriteStreamOrder.indices.contains(index + offset) else { return }
        favoriteStreamOrder.swapAt(index, index + offset)
        persistFavorites()
    }

    /// Applies a drag reorder made against `listed`, the favorites currently on screen.
    /// Follows SwiftUI's `onMove` contract: `destination` indexes `listed` as it stood
    /// before the dragged rows lifted out of it.
    func moveFavorites(_ listed: [XtreamStream], fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = listed.map(\.id)
        let lifted = source.map { reordered[$0] }
        let insertion = destination - source.count(in: 0..<destination)
        for index in source.sorted(by: >) { reordered.remove(at: index) }
        reordered.insert(contentsOf: lifted, at: insertion)
        // Favorites the provider no longer carries are absent from `listed`, so they hold their slots.
        let listedIDs = Set(reordered)
        var next = reordered.makeIterator()
        favoriteStreamOrder = favoriteStreamOrder.map { listedIDs.contains($0) ? (next.next() ?? $0) : $0 }
        persistFavorites()
    }

    private func persistFavorites() {
        guideListCache = nil
        #if os(iOS)
        if combinedRoot != nil {
            profileDefaults.set(favoriteStreamOrder, forKey: "Lineup.combinedGuide.favorites.v1")
            let contexts = Dictionary(combinedSources.values.compactMap { source in
                source.library.activeProfile.map { ($0.id, source.library) }
            }, uniquingKeysWith: { first, _ in first })
            for (id, context) in contexts {
                let native = favoriteStreamOrder.compactMap { combinedSources[$0] }
                    .filter { $0.library.activeProfile?.id == id }.map { $0.stream.id }
                let visible = Set(combinedSources.values.filter { $0.library.activeProfile?.id == id }.map { $0.stream.id })
                context.favoriteStreamOrder = native + context.favoriteStreamOrder.filter { !visible.contains($0) }
                context.persistFavorites()
            }
            return
        }
        #endif
        guard let profile = activeProfile else { return }
        profileDefaults.set(favoriteStreamOrder, forKey: favoritesKey + "." + profile.id.uuidString)
        #if os(iOS)
        if let providerOwner, providerOwner.activeProfile?.id == profile.id {
            providerOwner.favoriteStreamOrder = favoriteStreamOrder
            providerOwner.guideListCache = nil
        }
        #endif
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    // MARK: - Followed teams

    /// Whose games these are. Read by the Live tab to decide what goes at the
    /// top, and by reminders to decide what is worth saying.
    private(set) var followedTeams = FollowedTeams()

    func isFollowing(_ game: SportsGame) -> Bool {
        #if os(iOS)
        // A tour follow supplements any existing individual-player follows.
        if game.league.isTennis, let tour = game.league.seriesFollow, followedTeams.contains(tour.key) { return true }
        #endif
        if let racing = game.racingFollow { return followedTeams.contains(racing.key) }
        return FollowedSlate.follows(Self.preferenceGame(game), in: followedTeams)
    }

    func isFollowing(_ key: TeamChannelKey) -> Bool { followedTeams.contains(key) }

    /// The sides of this game that can be followed, with what it takes to draw
    /// one. An event has none, which is what leaves the menu off a fight card.
    func followableSides(of game: SportsGame) -> [FollowedTeam] {
        if let racing = game.racingFollow { return [racing] }
        guard !game.isEvent else { return [] }
        let preference = Self.preferenceGame(game)
        return [(preference.awayKey, game.awayTeam, game.awayAbbreviation, game.awayLogo),
                (preference.homeKey, game.homeTeam, game.homeAbbreviation, game.homeLogo)]
            .filter { $0.0.isUsable }
            .map { FollowedTeam(key: $0.0, name: $0.1, abbreviation: $0.2, logo: $0.3) }
    }

    func toggleFollow(_ team: FollowedTeam) {
        #if os(iOS)
        if let combinedRoot { combinedRoot.toggleFollow(team); return }
        #endif
        guard activeProfile != nil else { return }
        var teams = followedTeams
        teams.toggle(team)
        followedTeams = teams
        persistFollowedTeams()
    }

    func unfollow(_ key: TeamChannelKey) {
        #if os(iOS)
        if let combinedRoot { combinedRoot.unfollow(key); return }
        #endif
        var teams = followedTeams
        teams.unfollow(key)
        followedTeams = teams
        persistFollowedTeams()
    }

    private func persistFollowedTeams() {
        guard let profile = activeProfile else { return }
        let key = followedTeamsKey + "." + profile.id.uuidString
        if let data = try? JSONEncoder().encode(followedTeams) {
            profileDefaults.set(data, forKey: key)
        }
        #if os(iOS)
        combinedGuideContext?.followedTeams = followedTeams
        for context in providerContexts.values { context.followedTeams = followedTeams }
        #endif
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    private func restoreFollowedTeams() {
        guard let profile = activeProfile else {
            followedTeams = FollowedTeams()
            return
        }
        let key = followedTeamsKey + "." + profile.id.uuidString
        guard let data = profileDefaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(FollowedTeams.self, from: data) else {
            followedTeams = FollowedTeams()
            return
        }
        followedTeams = saved
    }

    // MARK: - Preferred channels by team

    /// The teams in a game, in the form the pure preference model works with.
    nonisolated static func preferenceGame(_ game: SportsGame) -> TeamChannelGame {
        // A team's short code names it; a tennis player's surname does not --
        // there are two Zverevs and two Williamses -- so a player is kept by
        // their whole name.
        let byName = game.league.isTennis
        return TeamChannelGame(league: game.league.rawValue,
                               homeTeam: game.homeTeam, homeAbbreviation: byName ? "" : game.homeAbbreviation,
                               awayTeam: game.awayTeam, awayAbbreviation: byName ? "" : game.awayAbbreviation,
                               homeIdentity: game.league == .soccer ? game.homeTeamID.map { "ESPN:" + $0 } : nil,
                               awayIdentity: game.league == .soccer ? game.awayTeamID.map { "ESPN:" + $0 } : nil)
    }

    /// What tapping this game should do. The decision itself lives in
    /// `TeamChannelPreferences.resolve`; this only supplies the provider's
    /// current reality — which channels exist, and whether matching has settled.
    func preferredChannel(for game: SportsGame) -> PreferredChannel {
        // A manual choice for this exact event is the strongest possible
        // evidence of intent. Unlike a team preference it does not need guide
        // verification: the viewer just confirmed the feed while watching the
        // game, and providers commonly leave those ad-hoc channels without EPG.
        // Unless it has failed since, and Lineup's own match has not.
        let matchedStream = verifiedStream(for: game)
        let matchedHealthy = matchedStream.map { !ChannelHealth.shared.isSuspect($0) } ?? false
        if let saved = gameChannelSelections.selection(for: game.id),
           let stream = stream(withID: saved.streamID), stream.name == saved.channelName,
           !(ChannelHealth.shared.isSuspect(stream) && matchedHealthy && matchedStream?.id != stream.id) {
            return .play(streamID: saved.streamID, source: .gameSelection)
        }
        let teams = Self.preferenceGame(game)
        // Only the two saved channels are tested here; failover does its own,
        // wider search. Each is judged by `isStream(_:verifiedFor:)` — the same
        // evidence that authorizes an automatic match.
        var verified: Set<Int> = []
        for key in [teams.homeKey, teams.awayKey] {
            guard let saved = teamPreferences.preference(for: key),
                  let stream = stream(withID: saved.streamID),
                  isStream(stream, verifiedFor: game),
                  // A preferred channel that failed lately gives way to a
                  // match that has not.
                  !(ChannelHealth.shared.isSuspect(stream) && matchedHealthy) else { continue }
            verified.insert(stream.id)
        }
        let matchedID = matchedStream?.id
        // Resolve can only choose these two verified preferences or the
        // verified match. Do not rebuild all provider IDs for every tap.
        var available = verified
        if let matchedID { available.insert(matchedID) }
        return teamPreferences.resolve(teams,
                                       // Unfinished *and* still working means wait.
                                       // Matching that has stopped without settling is
                                       // as good as it will get, so the picker opens
                                       // rather than a message that would never clear.
                                       matchingReady: eventChannelsReady(for: game) || !channelsAreSyncing,
                                       availableStreamIDs: available,
                                       verifiedStreamIDs: verified,
                                       verifiedStreamID: matchedID)
    }

    func stream(withID id: Int) -> XtreamStream? {
        streamIndex[id]
    }

    /// Each channel by its id, built the first time one is asked for after
    /// the list changes. A provider can have tens of thousands of channels,
    /// and finding one used to mean reading through all of them -- on the
    /// main thread, while screens drew.
    @ObservationIgnored private var streamIndexCache: [Int: XtreamStream]?
    private var streamIndex: [Int: XtreamStream] {
        if let streamIndexCache { return streamIndexCache }
        let built = Dictionary(streams.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        streamIndexCache = built
        return built
    }

    /// Which sides of this game a preference can be saved for, home first.
    func preferenceSides(for game: SportsGame) -> [TeamChannelSide] {
        let teams = Self.preferenceGame(game)
        return [TeamChannelSide(key: teams.homeKey, team: game.homeTeam, isHome: true),
                TeamChannelSide(key: teams.awayKey, team: game.awayTeam, isHome: false)]
            .filter { $0.key.isUsable }
    }

    func savePreference(_ stream: XtreamStream, for key: TeamChannelKey, teamName: String) {
        #if os(iOS)
        guard canUseProviderStream(stream) else { return }
        if let source = combinedSources[stream.id] { source.library.savePreference(source.stream, for: key, teamName: teamName) }
        #endif
        teamPreferences.set(TeamChannelPreference(streamID: stream.id, channelName: stream.name,
                                                  teamName: teamName), for: key)
        persistTeamPreferences()
    }

    /// Remember a manual channel only for this scheduled game. Every scope in
    /// the iPhone choice sheet records this exact-game selection; the team
    /// choices additionally call `savePreference` for future games.
    func saveGameSelection(_ stream: XtreamStream, for game: SportsGame) {
        #if os(iOS)
        guard canUseProviderStream(stream) else { return }
        if let source = combinedSources[stream.id] { source.library.saveGameSelection(source.stream, for: game) }
        #endif
        gameChannelSelections.prune()
        gameChannelSelections.set(GameChannelSelection(streamID: stream.id,
                                                        channelName: stream.name,
                                                        gameStart: game.start),
                                  for: game.id)
        persistGameChannelSelections()
    }

    func removePreference(for key: TeamChannelKey) {
        #if os(iOS)
        if combinedRoot != nil {
            for context in combinedProviderContexts.values { context.removePreference(for: key) }
        }
        #endif
        teamPreferences.remove(for: key)
        persistTeamPreferences()
        #if os(iOS)
        syncProviderPreferenceRemoval(key: key, all: false)
        #endif
    }

    func removeAllPreferences() {
        #if os(iOS)
        if combinedRoot != nil {
            for context in combinedProviderContexts.values { context.removeAllPreferences() }
        }
        #endif
        teamPreferences.removeAll()
        gameChannelSelections.removeAll()
        persistTeamPreferences()
        persistGameChannelSelections()
        #if os(iOS)
        syncProviderPreferenceRemoval(key: nil, all: true)
        #endif
    }

    #if os(iOS)
    /// Settings still edits the preferred account. Retire its displayed
    /// overrides too, so a removed preference cannot reappear on the next load.
    private func syncProviderPreferenceRemoval(key: TeamChannelKey?, all: Bool) {
        guard combinedRoot == nil, providerOwner == nil, let id = activeProfile?.id else { return }
        providerContexts[id]?.teamPreferences = teamPreferences
        providerContexts[id]?.gameChannelSelections = gameChannelSelections
        guard let guide = combinedGuideContext else { return }
        guide.teamPreferences = TeamChannelPreferences(entries: guide.teamPreferences.entries.filter { entry in
            let owned = guide.combinedSources[entry.value.streamID]?.library.activeProfile?.id == id
            return !owned || (!all && entry.key != key?.storageKey)
        })
        if all {
            guide.gameChannelSelections = GameChannelSelections(entries: guide.gameChannelSelections.entries.filter {
                guide.combinedSources[$0.value.streamID]?.library.activeProfile?.id != id
            })
            guide.persistGameChannelSelections()
        }
        guide.persistTeamPreferences()
    }
    #endif

    /// True when the provider no longer carries a saved preference's channel.
    /// Settings says so rather than hiding the row: the channel may come back,
    /// and deleting the preference is the viewer's call.
    func preferenceChannelIsAvailable(_ preference: TeamChannelPreference) -> Bool {
        streams.contains { $0.id == preference.streamID }
    }

    // MARK: - Recently watched

    /// Recorded only once a stream is genuinely playing — see the call site in
    /// the player surfaces. Opening a channel that never decodes must not push
    /// a dead feed to the top of the list.
    func recordRecentChannel(_ stream: XtreamStream) {
        guard Self.remembersRecentChannels(in: profileDefaults) else { return }
        #if os(iOS)
        guard canUseProviderStream(stream) else { return }
        if let source = combinedSources[stream.id] { source.library.recordRecentChannel(source.stream) }
        #endif
        let updated = RecentChannels.updated(recentStreamOrder, watching: stream.id)
        guard updated != recentStreamOrder else { return }
        recentStreamOrder = updated
        guideListCache = nil
        persistRecentChannels()
    }

    /// Most recent first, with anything the provider no longer carries dropped.
    /// Filtering on read rather than on write means a channel that vanishes from
    /// one refresh and returns in the next keeps its place, while never being
    /// playable from a stale entry in between.
    var recentStreams: [XtreamStream] {
        // In the order they were watched, leaving out any the provider no
        // longer has.
        recentStreamOrder.compactMap { streamIndex[$0] }
    }

    /// Saved favorite channels in the user's chosen order.
    var favoriteStreams: [XtreamStream] {
        favoriteStreamOrder.compactMap { streamIndex[$0] }
    }

    nonisolated static let remembersRecentChannelsKey = "Lineup.recentChannels.enabled.v1"

    nonisolated static func remembersRecentChannels(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: remembersRecentChannelsKey) as? Bool ?? true
    }

    /// Whether watching a channel adds it to Recently Watched, on this device.
    /// Turned off, what was kept is forgotten for every provider, so a channel
    /// one person watched is not shown to the next, and nothing new is kept.
    var remembersRecentChannels: Bool {
        get {
            access(keyPath: \.remembersRecentChannels)
            return Self.remembersRecentChannels(in: profileDefaults)
        }
        set {
            guard newValue != Self.remembersRecentChannels(in: profileDefaults) else { return }
            withMutation(keyPath: \.remembersRecentChannels) {
                profileDefaults.set(newValue, forKey: Self.remembersRecentChannelsKey)
            }
            if !newValue { forgetEveryRecentChannel() }
        }
    }

    nonisolated static let showsDuplicateChannelsKey = "Lineup.guide.showDuplicateChannels.v1"

    nonisolated static func showsDuplicateChannels(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: showsDuplicateChannelsKey) as? Bool ?? false
    }

    /// When enabled, channels duplicated across custom groups (in M3U playlists
    /// or Xtream `category_ids` / repeated entries) are kept instead of hidden.
    var showsDuplicateChannels: Bool {
        get {
            access(keyPath: \.showsDuplicateChannels)
            return Self.showsDuplicateChannels(in: profileDefaults)
        }
        set {
            guard newValue != Self.showsDuplicateChannels(in: profileDefaults) else { return }
            withMutation(keyPath: \.showsDuplicateChannels) {
                profileDefaults.set(newValue, forKey: Self.showsDuplicateChannelsKey)
            }
            reloadChannelsForDuplicateSetting()
        }
    }

    private func reloadChannelsForDuplicateSetting() {
        #if os(iOS)
        if let combinedRoot {
            combinedRoot.reloadChannelsForDuplicateSetting()
            return
        }
        #endif
        Task { @MainActor in
            await PlaylistDownloads.shared.invalidateAll()
            #if os(iOS)
            await MobileProviderCatalog.shared.invalidate()
            #endif
            // Wait briefly if a startup refresh is still in flight so this
            // preference change is never silently dropped.
            for _ in 0..<40 where libraryRefreshInFlight {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // Always refresh the root/primary store first: combinedGuide mirrors
            // the root store for the primary profile, so refreshing child contexts
            // without refreshing root previously overwrote duplicates right back.
            categoriesDigest = nil
            streamsDigest = nil
            libraryUpdatedAt = nil
            await refreshLibrary(forceGuide: false, refreshChannels: true, invalidatesSession: true)
            #if os(iOS)
            if !providerContexts.isEmpty {
                for (profileID, context) in providerContexts where profileID != activeProfile?.id {
                    context.categoriesDigest = nil
                    context.streamsDigest = nil
                    context.libraryUpdatedAt = nil
                }
                for profile in enabledProfiles where profile.id != activeProfile?.id {
                    if let context = providerContexts[profile.id] {
                        for _ in 0..<40 where context.libraryRefreshInFlight {
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        await context.refreshLibrary(forceGuide: false, refreshChannels: true, invalidatesSession: true)
                    }
                }
                _ = await combinedGuide()
            }
            #endif
        }
    }

    /// Every provider's list, not only the active one's: switching provider
    /// must not bring back what was watched before the list was turned off.
    private func forgetEveryRecentChannel() {
        clearRecentChannels()
        for key in profileDefaults.dictionaryRepresentation().keys
        where key.hasPrefix(recentsKey + ".") || key == "Lineup.combinedGuide.recents.v1" {
            profileDefaults.removeObject(forKey: key)
        }
    }

    func clearRecentChannels() {
        #if os(iOS)
        if combinedRoot != nil {
            for context in combinedProviderContexts.values { context.clearRecentChannels() }
        } else if providerOwner == nil, let id = activeProfile?.id {
            providerContexts[id]?.recentStreamOrder = []
            if let guide = combinedGuideContext {
                guide.recentStreamOrder.removeAll { guide.combinedSources[$0]?.library.activeProfile?.id == id }
                guide.guideListCache = nil
                guide.persistRecentChannels()
            }
        }
        #endif
        guard !recentStreamOrder.isEmpty else { return }
        recentStreamOrder = []
        guideListCache = nil
        persistRecentChannels()
    }

    private func persistRecentChannels() {
        #if os(iOS)
        if combinedRoot != nil {
            profileDefaults.set(recentStreamOrder, forKey: "Lineup.combinedGuide.recents.v1")
            return
        }
        #endif
        guard let profile = activeProfile else { return }
        profileDefaults.set(recentStreamOrder, forKey: recentsKey + "." + profile.id.uuidString)
        #if os(iOS)
        if let providerOwner, providerOwner.activeProfile?.id == profile.id { providerOwner.recentStreamOrder = recentStreamOrder }
        #endif
    }

    private func restoreRecentChannels() {
        guard Self.remembersRecentChannels(in: profileDefaults), let profile = activeProfile,
              let saved = profileDefaults.array(forKey: recentsKey + "." + profile.id.uuidString) as? [Int] else {
            recentStreamOrder = []
            return
        }
        recentStreamOrder = saved
    }

    // MARK: - Failover

    /// Channels Lineup may move to when the current feed stops working.
    ///
    /// Every entry is either the viewer's own saved channel or one the same
    /// matcher that authorizes normal playback verified for *this* game, so
    /// failover can never wander onto an unrelated feed. Bounded to the league's
    /// own channel index and to a handful of alternates, since this runs at the
    /// moment a stream is already failing.
    func failoverPlan(for game: SportsGame, limit: Int? = nil) -> [FailoverChannel] {
        // Soccer and racing are carried by many channels, each by a few;
        // there are more worth trying before giving up.
        let limit = limit ?? ([.soccer, .f1, .nascar].contains(game.league) ? 6 : 4)
        let verified = verifiedStream(for: game)
        let preferred = preferredFailoverChannel(for: game)
        let listings = programsByChannel
        let now = Date()
        let preparedGame = Self.prepared(game)
        let categoryNames = Dictionary(categories.map { ($0.categoryID, $0.matchingName) },
                                       uniquingKeysWith: { first, _ in first })
        let foreign = Set(streams(for: game.league).filter { stream in
            ChannelLanguage.isForeign(name: stream.name, category: categoryNames[stream.categoryID ?? ""] ?? "")
        }.map(\.id))
        let qualities = Dictionary(streams(for: game.league).map { ($0.id, LiveChannelQuality(name: $0.name)) },
                                  uniquingKeysWith: { first, _ in first })
        let board = game.league.isTennis && game.isEvent
            ? Self.tournamentBoard(SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }) : []
        var shared: Set<Int> = []
        let scored = streams(for: game.league)
            .filter { $0.id != verified?.id && $0.id != preferred?.streamID }
            .compactMap { stream -> (stream: XtreamStream, score: Int)? in
                let programs = stream.epgChannelID.flatMap { listings[$0] } ?? []
                let preparedListings = ProfessionalChannelMatcher.prepare(programs.map {
                    .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
                })
                let channel = ProfessionalChannelMatcher.prepare(channel: stream.name,
                                                                  listings: preparedListings)
                guard let score = Self.professionalScore(stream, game: game, preparedGame: preparedGame,
                                                         channel: channel, listings: programs, now: now) else { return nil }
                if Self.sharesCoverage(channel, game: game, board: board, now: now) { shared.insert(stream.id) }
                return (stream, score)
            }
        let alternates = scored
            .sorted { Self.ranksAhead(($0.stream.id, $0.score), of: ($1.stream.id, $1.score), foreign: foreign,
                                      qualities: qualities, shared: shared) }
            .prefix(limit)
            .map { FailoverChannel(streamID: $0.stream.id, name: $0.stream.name, reason: .alternate) }
        let plan = FailoverPlanner.plan(
            preference: preferred,
            verified: verified.map { FailoverChannel(streamID: $0.id, name: $0.name, reason: .verified) },
            alternates: Array(alternates))
        // Channels that would not start lately are tried last.
        return ChannelHealth.shared.ordered(plan, stream: { self.stream(withID: $0.streamID) })
    }

    /// The viewer's saved channel, and only when it is verified for this game.
    /// Failing over to the regional network during a nationally exclusive game
    /// would be switching to a feed that is not showing it.
    private func preferredFailoverChannel(for game: SportsGame) -> FailoverChannel? {
        verifiedPreferredStream(for: game)
            .map { FailoverChannel(streamID: $0.id, name: $0.name, reason: .preference) }
    }

    private func persistTeamPreferences() {
        #if os(iOS)
        if combinedRoot != nil {
            profileDefaults.set(try? JSONEncoder().encode(teamPreferences), forKey: "Lineup.combinedGuide.teamPreferences.v1")
            return
        }
        #endif
        // Strictly per provider, and never merged across them the way favorites
        // are: a channel identifier only means something inside the provider
        // that issued it.
        guard let profile = activeProfile,
              let data = try? JSONEncoder().encode(teamPreferences) else { return }
        profileDefaults.set(data, forKey: teamPreferencesKey + "." + profile.id.uuidString)
        #if os(iOS)
        if let providerOwner, providerOwner.activeProfile?.id == profile.id { providerOwner.teamPreferences = teamPreferences }
        #endif
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    private func restoreTeamPreferences() {
        guard let profile = activeProfile,
              let data = profileDefaults.data(forKey: teamPreferencesKey + "." + profile.id.uuidString),
              let saved = try? JSONDecoder().decode(TeamChannelPreferences.self, from: data) else {
            teamPreferences = TeamChannelPreferences()
            return
        }
        teamPreferences = saved
    }

    private func persistGameChannelSelections() {
        #if os(iOS)
        if combinedRoot != nil {
            profileDefaults.set(try? JSONEncoder().encode(gameChannelSelections), forKey: "Lineup.combinedGuide.gameSelections.v1")
            return
        }
        #endif
        guard let profile = activeProfile,
              let data = try? JSONEncoder().encode(gameChannelSelections) else { return }
        profileDefaults.set(data, forKey: gameChannelSelectionsKey + "." + profile.id.uuidString)
        #if os(iOS)
        if let providerOwner, providerOwner.activeProfile?.id == profile.id { providerOwner.gameChannelSelections = gameChannelSelections }
        #endif
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    private func restoreGameChannelSelections() {
        guard let profile = activeProfile,
              let data = profileDefaults.data(forKey: gameChannelSelectionsKey + "." + profile.id.uuidString),
              var saved = try? JSONDecoder().decode(GameChannelSelections.self, from: data) else {
            gameChannelSelections = GameChannelSelections()
            return
        }
        let unpruned = saved
        saved.prune()
        gameChannelSelections = saved
        // Put the pruned value back so finished games do not collect forever.
        if saved != unpruned { persistGameChannelSelections() }
    }

    /// A tournament's card on a channel it shares, as a picture of it is
    /// labeled -- see `sharedCoverageTitle(channel:listings:game:board:now:)`.
    func sharedCoverageTitle(for game: SportsGame, on stream: XtreamStream, now: Date = Date()) -> String? {
        guard game.league.isTennis, game.isEvent else { return nil }
        return Self.sharedCoverageTitle(channel: stream.name, listings: programs(for: stream), game: game,
            board: Self.tournamentBoard(SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] }), now: now)
    }

    private func programs(for stream: XtreamStream) -> [CurrentProgram] {
        guard let channelID = stream.epgChannelID else { return [] }
        return programsByChannel[channelID] ?? []
    }

    func playbackURLs(for stream: XtreamStream) -> [URL] {
        #if os(iOS)
        guard providerConnectionAvailable else { return [] }
        if let source = combinedSources[stream.id] {
            guard source.library.activeProfile.map({ providerRoot.isProviderEnabled($0.id) }) == true else { return [] }
            return source.library.playbackURLs(for: source.stream)
        }
        if combinedRoot != nil { return [] }
        #endif
        let urls = sourcePlaybackURLs(for: stream)
        if let profile = activeProfile,
           let preferred = measuredPlaybackURLs["\(profile.id.uuidString)|\(stream.id)"],
           preferred.expires > Date(), urls.contains(preferred.url) {
            return [preferred.url] + urls.filter { $0 != preferred.url }
        }
        return urls
    }

    private func sourcePlaybackURLs(for stream: XtreamStream) -> [URL] {
        #if os(iOS)
        guard providerConnectionAvailable else { return [] }
        if let source = combinedSources[stream.id] { return source.library.sourcePlaybackURLs(for: source.stream) }
        if combinedRoot != nil { return [] }
        #endif
        guard let profile = activeProfile, let password = password(for: profile) else { return [] }
        if profile.isPlaylist, let url = preparedPlaylistURLs[stream.id] { return [url] }
        return XtreamClient(profile: profile, password: password).playbackURLs(for: stream)
    }

    // MARK: - Catch-up

    /// On-demand NFL replay browsing, scoped to the account that requested it.
    /// The regular Guide keeps its existing, more permissive catch-up behavior.
    func gameReplayProgrammes(for stream: XtreamStream, profileID: UUID) async throws -> [CatchUpProgramme] {
        #if os(iOS)
        guard providerConnectionAvailable else { throw CancellationError() }
        if let source = combinedSources[stream.id], let id = source.library.activeProfile?.id {
            return try await source.library.gameReplayProgrammes(for: source.stream, profileID: id).map {
                CatchUpProgramme(streamID: stream.id, title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
            }
        }
        if combinedRoot != nil { throw XtreamClient.XtreamError.invalidResponse }
        #endif
        guard let profile = activeProfile, profile.id == profileID, !profile.isPlaylist,
              stream.hasCatchUp, let secret = password(for: profile) else { throw XtreamClient.XtreamError.invalidResponse }
        let table = try await XtreamClient(profile: profile, password: secret).catchUpTable(streamID: stream.playbackStreamID)
        guard !Task.isCancelled, activeProfile?.id == profileID else { throw CancellationError() }
        return table.confirmedGameRecordings(for: stream)
    }

    /// The server's time zone for the active provider, found once a session.
    @ObservationIgnored private var catchUpZoneCache: (profileID: UUID, zone: TimeZone)?

    /// The server's time zone, which catch-up addresses are written in: as
    /// the account's own details state it, else as a channel's catch-up
    /// table shows it, else UTC, which is what most panels keep. Only a zone
    /// the server gave is kept; a guess is tried again next time.
    func catchUpTimeZone(for stream: XtreamStream? = nil) async -> TimeZone {
        #if os(iOS)
        guard providerConnectionAvailable else { return TimeZone(secondsFromGMT: 0) ?? .current }
        if let stream, let source = combinedSources[stream.id] {
            return await source.library.catchUpTimeZone(for: source.stream)
        }
        #endif
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        guard let profile = activeProfile, let password = password(for: profile) else { return utc }
        if let catchUpZoneCache, catchUpZoneCache.profileID == profile.id { return catchUpZoneCache.zone }
        let client = XtreamClient(profile: profile, password: password)
        var zone = try? await client.authenticate().serverInfo?.timeZone
        if zone == nil, let stream {
            zone = try? await client.catchUpTable(streamID: stream.playbackStreamID).serverTimeZone
        }
        guard let zone else { return utc }
        if activeProfile?.id == profile.id { catchUpZoneCache = (profile.id, zone) }
        return zone
    }

    /// Where a channel's recording plays from, from `start` until `end`, in
    /// the order the playback engines try addresses in (the same order as
    /// `playbackURLs`: the one to try first is first).
    func catchUpURLs(for stream: XtreamStream, from start: Date, until end: Date,
                     in zone: TimeZone) -> [URL] {
        #if os(iOS)
        guard providerConnectionAvailable else { return [] }
        if let source = combinedSources[stream.id] {
            return source.library.catchUpURLs(for: source.stream, from: start, until: end, in: zone)
        }
        if combinedRoot != nil { return [] }
        #endif
        guard let profile = activeProfile, let password = password(for: profile) else { return [] }
        let begin = CatchUpPolicy.minute(start)
        return XtreamClient(profile: profile, password: password).catchUpURLs(
            for: stream, from: begin, minutes: CatchUpPolicy.minutes(from: begin, to: end),
            serverTimeZone: zone)
    }

    /// How to play a channel's recording, once the server's time zone is
    /// known. Nil for a channel the provider doesn't record.
    func catchUpSource(for stream: XtreamStream) async -> CatchUpSource? {
        guard stream.hasCatchUp else { return nil }
        #if os(iOS)
        guard !playbackURLs(for: stream).isEmpty else { return nil }
        #endif
        let zone = await catchUpTimeZone(for: stream)
        let programmes = guidePrograms(for: stream).normalizedEPG()
        return CatchUpSource(
            stream: stream,
            liveURLs: playbackURLs(for: stream),
            addresses: catchUpAddresses(for: stream, in: zone),
            programme: { time in programmes.first { $0.start <= time && time < $0.end } })
    }

    /// The recording's addresses from any start until any end, for a player
    /// to call as it moves through the recording. The account is read once,
    /// here, so the player can ask as often as it needs to.
    func catchUpAddresses(for stream: XtreamStream, in zone: TimeZone) -> (Date, Date) -> [URL] {
        #if os(iOS)
        if let source = combinedSources[stream.id] {
            return source.library.catchUpAddresses(for: source.stream, in: zone)
        }
        if combinedRoot != nil { return { _, _ in [] } }
        #endif
        guard let profile = activeProfile, let password = password(for: profile) else { return { _, _ in [] } }
        let client = XtreamClient(profile: profile, password: password)
        return { start, end in
            #if os(iOS)
            guard self.providerConnectionAvailable else { return [] }
            #endif
            let begin = CatchUpPolicy.minute(start)
            return client.catchUpURLs(for: stream, from: begin,
                                      minutes: CatchUpPolicy.minutes(from: begin, to: end),
                                      serverTimeZone: zone)
        }
    }

    /// What a channel showed that the provider kept, newest first, as far
    /// back as it keeps it. A panel that marks no listing as kept, though the
    /// channel says it records, is taken at the channel's word.
    func catchUpProgrammes(for stream: XtreamStream) async throws -> [CatchUpProgramme] {
        #if os(iOS)
        guard providerConnectionAvailable else { return [] }
        if let source = combinedSources[stream.id] {
            let native = try await source.library.catchUpProgrammes(for: source.stream)
            return native.map { CatchUpProgramme(streamID: stream.id, title: $0.title, detail: $0.detail, start: $0.start, end: $0.end) }
        }
        if combinedRoot != nil { return [] }
        #endif
        guard let profile = activeProfile, let password = password(for: profile) else { return [] }
        let table = try await XtreamClient(profile: profile, password: password)
            .catchUpTable(streamID: stream.playbackStreamID)
        let now = Date()
        let oldest = now.addingTimeInterval(-Double(max(1, stream.archiveDays)) * 86_400)
        let past = table.listings.filter { $0.start < now && $0.end > oldest }
        let kept = past.contains(where: \.hasArchive) ? past.filter(\.hasArchive) : past
        var seen = Set<Date>()
        return kept
            .filter { seen.insert($0.start).inserted }
            .map { CatchUpProgramme(streamID: stream.streamID, title: $0.title, detail: $0.detail,
                                    start: $0.start, end: $0.end) }
            .sorted { $0.start > $1.start }
    }

    /// The provider's password, read from the keychain once rather than on
    /// every call. Stream addresses are built while screens draw -- the Live
    /// tab's preview builds one on every redraw -- and each keychain read is
    /// a round trip to another process on the main thread.
    @ObservationIgnored private var passwordCache: (profileID: UUID, password: String)?

    private func password(for profile: XtreamProfile) -> String? {
        if let passwordCache, passwordCache.profileID == profile.id { return passwordCache.password }
        guard let password = credentials.password(profile.id) else { return nil }
        passwordCache = (profile.id, password)
        return password
    }

    private func restoreFavorites() {
        restoreFollowedTeams()
        guard let profile = activeProfile else {
            favoriteStreamOrder = []
            return
        }
        let currentKey = favoritesKey + "." + profile.id.uuidString
        if let saved = profileDefaults.array(forKey: currentKey) as? [Int], !saved.isEmpty {
            favoriteStreamOrder = saved
            return
        }

        // Re-entering a provider creates a new UUID. If only the provider record
        // disappeared, its per-profile favorites remain under the old UUID and
        // look empty from the new one. When this profile has no favorites yet,
        // merge every surviving orphan list in stable order; stale stream IDs
        // simply do not resolve against the current provider. Keep the old keys
        // as backups rather than deleting the only surviving copies.
        let knownKeys = Set(profiles.map { favoritesKey + "." + $0.id.uuidString })
        let orphaned = profileDefaults.dictionaryRepresentation().sorted { $0.key < $1.key }.compactMap { key, value -> [Int]? in
            guard key.hasPrefix(favoritesKey + "."), !knownKeys.contains(key) else { return nil }
            if let ids = value as? [Int], !ids.isEmpty { return ids }
            guard let values = value as? [Any] else { return nil }
            let ids = values.compactMap { ($0 as? NSNumber)?.intValue }
            return ids.isEmpty ? nil : ids
        }
        var seen = Set<Int>()
        let recovered = orphaned.flatMap { $0 }.filter { seen.insert($0).inserted }
        guard !recovered.isEmpty else {
            favoriteStreamOrder = []
            return
        }
        favoriteStreamOrder = recovered
        profileDefaults.set(recovered, forKey: currentKey)
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    // Let existing operations retire before replacing provider state. Their
    // cleanup must never reset loading flags belonging to the next provider.
    private func waitForProviderWork() async -> Bool {
        while bootstrapInFlight || libraryRefreshInFlight || isGuideLoading
            || scheduleRefreshInFlight || channelMatchingWorkCount > 0 {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
        }
        return !Task.isCancelled
    }

    func selectProfile(_ profile: XtreamProfile) async {
        guard !isSwitchingProfile, profiles.contains(where: { $0.id == profile.id }),
              activeProfile?.id != profile.id else { return }
        isSwitchingProfile = true
        #if !os(tvOS)
        guard await waitForProviderWork() else { isSwitchingProfile = false; return }
        #endif
        // On Apple TV, reset cancels old provider work and retires its
        // generation. A slow XMLTV download cannot hold the new selection.
        persistFavorites()
        resetProviderState()
        activeProfile = profiles.first { $0.id == profile.id } ?? profile
        restoreFavorites()
        restoreTeamPreferences()
        restoreGameChannelSelections()
        restoreRecentChannels()
        persistProfiles()
        isSwitchingProfile = false
        await bootstrap()
    }

    /// Change only the display name. Identity, credentials and every provider's
    /// favorites, channel preferences, caches and selected Guide category stay put.
    @discardableResult
    func renameProfile(id: UUID, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[index].name = trimmed
        if activeProfile?.id == id { activeProfile = profiles[index] }
        persistProfiles()
        return true
    }

    var enabledProfiles: [XtreamProfile] { profiles.filter { !disabledProviderIDs.contains($0.id) } }

    func isProviderEnabled(_ id: UUID) -> Bool {
        profiles.contains { $0.id == id } && !disabledProviderIDs.contains(id)
    }

    func setProviderEnabled(_ id: UUID, enabled: Bool) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        if enabled { disabledProviderIDs.remove(id) } else { disabledProviderIDs.insert(id) }
        profileDefaults.set(disabledProviderIDs.map(\.uuidString), forKey: "Lineup.disabledIPTVProviders.v1")
        #if os(iOS)
        if !enabled { providerContexts[id] = nil }
        #endif
    }

    var eventChannelTournamentBoard: [[String]] {
        Self.tournamentBoard(SportsLeague.allCases.flatMap { gamesByLeague[$0] ?? [] })
    }

    #if os(iOS)
    /// Each enabled account owns a separate store. Resolving a feed never
    /// switches the preferred account or retires another provider's playback.
    func providerContext(id: UUID, catalog: MobileProviderCatalog = .shared) async -> SportsLibrary? {
        if let combinedRoot { return await combinedRoot.providerContext(id: id, catalog: catalog) }
        if activeProfile?.id == id && !preparedMatches.isEmpty {
            providerContextLoads[id]?.cancel()
            providerContextLoads[id] = nil
            return await buildProviderContext(id: id, catalog: catalog)
        }
        if let pending = providerContextLoads[id] { return await pending.value }
        let pending = Task { await self.buildProviderContext(id: id, catalog: catalog) }
        providerContextLoads[id] = pending
        defer { providerContextLoads[id] = nil }
        return await pending.value
    }

    private func buildProviderContext(id: UUID, catalog: MobileProviderCatalog) async -> SportsLibrary? {
        guard isProviderEnabled(id), let profile = profiles.first(where: { $0.id == id }) else { return nil }
        guard let secret = credentials.password(id) else {
            providerProblems[id] = "Sign in again in Settings → IPTV"
            return nil
        }
        let context: SportsLibrary
        if let existing = providerContexts[id], let saved = existing.activeProfile,
           Self.sameProviderConnection(saved, profile) {
            context = existing
        } else {
            context = SportsLibrary(profileDefaults: profileDefaults, credentials: credentials,
                providerID: id, persistsActiveSelection: false, preparedCacheDirectory: preparedCacheDirectory,
                automaticRefreshes: automaticRefreshes, providerSession: providerSession,
                scheduleCacheLocation: scheduleCacheLocation)
            providerContexts[id] = context
        }
        context.providerOwner = self
        context.preparationSuspended = preparationSuspended
        // The primary uses the root's prepared proof. Other accounts restore
        // their own proof before asking their catalog for anything.
        if context.preparedMatches.isEmpty, preparedMatches.isEmpty || activeProfile?.id != id {
            _ = await context.restorePreparedMatches()
        }
        // Wait only for local cache installation, never for network refreshes.
        // Starting a second catalog request here used to keep the primary
        // provider hidden after its cached match was already playable.
        if activeProfile?.id == id, preparedMatches.isEmpty, cachedRestoreInFlight {
            await waitForCachedRestore()
            guard !Task.isCancelled, isProviderEnabled(id),
                  profiles.contains(where: { Self.sameProviderConnection($0, profile) }) else { return nil }
        }
        let usesPrimary = activeProfile?.id == id
            && (automaticMatchingReady || !preparedMatches.isEmpty || (channelsAreSyncing && !streams.isEmpty))
        let usesPrepared = !usesPrimary && !context.preparedMatches.isEmpty
        let snapshot: MobileProviderSnapshot
        if usesPrimary {
            snapshot = MobileProviderSnapshot(categories: categories, streams: streams, programs: programsByChannel,
                fetchedAt: min(libraryUpdatedAt ?? Date(), guideUpdatedAt ?? Date()))
        } else if usesPrepared {
            snapshot = MobileProviderSnapshot(categories: context.categories, streams: context.streams,
                programs: context.programsByChannel, fetchedAt: context.libraryUpdatedAt ?? .distantPast)
        } else {
            do { snapshot = try await catalog.snapshot(for: profile, secret: secret,
                                                       keepDuplicates: Self.showsDuplicateChannels(in: profileDefaults)) }
            catch {
                // Say why: a guide that will not read and a server that is
                // down call for different things from the person reading it.
                providerProblems[id] = "Channels or guide unavailable: \(error.localizedDescription)"
                return nil
            }
        }
        guard !Task.isCancelled, isProviderEnabled(id), credentials.password(id) == secret,
              let current = profiles.first(where: { $0.id == id }),
              Self.sameProviderConnection(current, profile) else { return nil }
        context.profiles = profiles
        context.providerOwner = self
        context.activeProfile = current
        context.disabledProviderIDs = disabledProviderIDs
        context.followedTeams = followedTeams
        if !gamesByLeague.isEmpty, context.gamesByLeague.isEmpty
            || (scheduleSnapshotAt ?? .distantPast) >= (context.scheduleSnapshotAt ?? .distantPast) {
            if context.gamesByLeague != gamesByLeague { context.gamesByLeague = gamesByLeague }
            context.scheduleLoadedLeagues = scheduleLoadedLeagues
            context.scheduleSnapshotAt = scheduleSnapshotAt
            context.scheduleDay = scheduleDay
            context.scheduleValidatedLeagues = scheduleValidatedLeagues
        }
        context.didRestoreSchedule = true
        context.channelsValidatedThisSession = usesPrimary ? channelsValidatedThisSession : (!usesPrepared || context.channelsValidatedThisSession)
        context.guideValidatedThisSession = usesPrimary ? guideValidatedThisSession : (!usesPrepared || context.guideValidatedThisSession)
        let changed = usesPrimary
            ? context.mirroredCategoriesRevision != categoriesRevision
                || context.mirroredStreamsRevision != streamsRevision || context.mirroredGuideRevision != guideRevision
            : context.mirroredAnswer?.changedAt != (snapshot.changedAt ?? snapshot.fetchedAt)
                || context.libraryUpdatedAt != context.mirroredAnswer?.checkedAt
        if changed && !usesPrepared {
            context.categories = snapshot.categories
            context.streams = snapshot.streams
            context.programsByChannel = snapshot.programs
            // What a whole guide is for this provider goes with it, so a
            // copy taken while the root still held only part of one is never
            // saved over the whole one on disk.
            context.guideChannelCount = usesPrimary ? guideChannelCount : snapshot.programs.count
            context.categoriesDigest = nil; context.streamsDigest = nil; context.guideDigest = nil
            context.savedChannelsDigest = nil; context.savedGuideDigest = nil
            context.passwordCache = nil
        }
        if !usesPrepared, changed || !usesPrimary {
            context.libraryUpdatedAt = snapshot.fetchedAt
            context.guideUpdatedAt = snapshot.guideFetchedAt ?? snapshot.fetchedAt
            context.mirroredAnswer = (snapshot.changedAt ?? snapshot.fetchedAt, snapshot.fetchedAt)
        }
        if usesPrimary {
            context.mirroredCategoriesRevision = categoriesRevision
            context.mirroredStreamsRevision = streamsRevision
            context.mirroredGuideRevision = guideRevision
            if context.mirroredPreparedRevision != preparedMatchesRevision {
                context.preparedMatches = preparedMatches
                context.mirroredPreparedRevision = preparedMatchesRevision
            }
            context.dailyPreparedAt = dailyPreparedAt
            context.hasFullCatalog = hasFullCatalog
            context.hasFullGuide = hasFullGuide
            context.preparedPlaylistURLs = preparedPlaylistURLs
            context.indexGeneration = indexGeneration
            context.professionalStreams = professionalStreams
            context.leagueStreamCache = leagueStreamCache
            context.sportsIndexReady = sportsIndexReady
            context.didCompleteMatching = didCompleteMatching
            context.gameStreamCache = gameStreamCache
            context.matchedGameIdentities = matchedGameIdentities
            context.fastValidatedGameIDs = fastValidatedGameIDs
        } else if usesPrepared {
            if automaticRefreshes, !context.didRestoreProviderCache, providerBootstraps[id] == nil {
                providerBootstraps[id] = Task { [weak self, weak context] in
                    await context?.bootstrap()
                    guard let self else { return }
                    self.providerBootstraps[id] = nil
                    self.providerContextsRevision &+= 1
                }
            } else { context.refreshProviderIfNeeded() }
        } else if changed {
            context.hasFullCatalog = true
            context.hasFullGuide = true
            await context.rebuildProfessionalStreams()
        } else { await context.rebuildGameStreamCache() }
        guard !Task.isCancelled, isProviderEnabled(id),
              let saved = profiles.first(where: { $0.id == id }),
              Self.sameProviderConnection(saved, current), credentials.password(id) == secret else { return nil }
        providerProblems[id] = nil
        return context
    }

    func prepareEventChannel(_ choice: MobileProviderChannel, for game: SportsGame,
                             catalog: MobileProviderCatalog = .shared) async -> MobileProviderPlaybackSource? {
        if let combinedRoot { return await combinedRoot.prepareEventChannel(choice, for: game, catalog: catalog) }
        guard let profile = profiles.first(where: { $0.id == choice.profile.id }),
              Self.sameProviderConnection(profile, choice.profile),
              let context = await providerContext(id: profile.id, catalog: catalog) else { return nil }
        let current = gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
        guard current.isLive || current.isUpcoming,
              let stream = context.stream(withID: choice.channel.id), stream == choice.channel.stream,
              context.isEventChannel(stream, verifiedFor: current)
                || context.isNetworkChannel(stream, for: current) else { return nil }
        return MobileProviderPlaybackSource(library: context, stream: stream)
    }

    /// A feed of the network the schedule says the game is on, by the rules
    /// it was offered under where a guide does not name the game -- its guide
    /// not showing something else then, not another game's own feed.
    func isNetworkChannel(_ stream: XtreamStream, for game: SportsGame) -> Bool {
        !NetworkChannelFallback.channels(for: game, streams: [stream], categories: categories,
                                         programs: programsByChannel).isEmpty
    }

    func providerSnapshot(_ profile: XtreamProfile, catalog: MobileProviderCatalog = .shared) async throws -> MobileProviderSnapshot {
        if let combinedRoot { return try await combinedRoot.providerSnapshot(profile, catalog: catalog) }
        guard isProviderEnabled(profile.id), let current = profiles.first(where: { $0.id == profile.id }),
              Self.sameProviderConnection(current, profile), let secret = credentials.password(profile.id) else {
            throw XtreamClient.XtreamError.unauthorized
        }
        let snapshot = try await catalog.snapshot(for: current, secret: secret,
                                                  keepDuplicates: Self.showsDuplicateChannels(in: profileDefaults))
        guard !Task.isCancelled, isProviderEnabled(current.id), credentials.password(current.id) == secret,
              profiles.contains(where: { Self.sameProviderConnection($0, current) }) else { throw CancellationError() }
        return snapshot
    }

    func playbackSource(for stream: XtreamStream) -> MobileProviderPlaybackSource {
        combinedSources[stream.id] ?? MobileProviderPlaybackSource(library: self, stream: stream)
    }

    /// Wraps a stream belonging to another connected provider in a unique
    /// negative display ID registered in `combinedSources` so single-provider
    /// screens (like the Sports tab) can tune cross-provider quality versions
    /// without addressing the wrong provider's server.
    func registerCrossProviderStream(_ native: XtreamStream, from context: SportsLibrary) -> XtreamStream {
        guard let providerID = context.activeProfile?.id else { return native }
        let key = MobileProviderChannel.ID(providerID: providerID, streamID: native.id)
        let displayID: Int
        if let existing = combinedDisplayIDs[key] {
            displayID = existing
        } else {
            while combinedSources[nextCrossProviderDisplayID] != nil {
                nextCrossProviderDisplayID -= 1
            }
            displayID = nextCrossProviderDisplayID
            nextCrossProviderDisplayID -= 1
            combinedDisplayIDs[key] = displayID
        }
        combinedSources[displayID] = MobileProviderPlaybackSource(library: context, stream: native)
        return XtreamStream(
            num: native.num,
            name: native.name,
            streamType: native.streamType,
            streamID: displayID,
            streamIcon: native.streamIcon,
            epgChannelID: native.epgChannelID,
            categoryID: native.categoryID,
            categoryIDs: native.categoryIDs,
            sourceStreamID: native.playbackStreamID,
            tvArchive: native.tvArchive,
            archiveDays: native.archiveDays
        )
    }

    var providerRoot: SportsLibrary { combinedRoot ?? providerOwner ?? self }

    private var providerConnectionAvailable: Bool {
        guard let providerOwner else { return true }
        guard let profile = activeProfile else { return false }
        return providerOwner.isProviderEnabled(profile.id)
            && providerOwner.profiles.contains { Self.sameProviderConnection($0, profile) }
    }

    private func canUseProviderStream(_ stream: XtreamStream) -> Bool {
        providerConnectionAvailable && (combinedRoot == nil
            || combinedSources[stream.id].map { $0.library.providerConnectionAvailable } == true)
    }

    func displayStream(for source: MobileProviderPlaybackSource) -> XtreamStream? {
        guard let id = source.library.activeProfile?.id,
              let displayed = combinedDisplayIDs[.init(providerID: id, streamID: source.stream.id)] else { return nil }
        return stream(withID: displayed)
    }

    var searchGamesSnapshot: [(game: SportsGame, channel: XtreamStream?)] {
        games(for: nil).flatMap { game -> [(game: SportsGame, channel: XtreamStream?)] in
            if combinedRoot != nil {
                let matched = enabledProfiles.compactMap { profile -> XtreamStream? in
                    guard let context = combinedProviderContexts[profile.id], let native = context.resolvedStream(for: game) else { return nil }
                    return displayStream(for: MobileProviderPlaybackSource(library: context, stream: native))
                }
                return matched.isEmpty ? [(game, nil)] : matched.map { (game, Optional($0)) }
            }
            return [(game, resolvedStream(for: game))]
        }
    }

    var searchProviderInfo: [Int: XtreamProfile] {
        Dictionary(streams.compactMap { stream in
            playbackSource(for: stream).library.activeProfile.map { (stream.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func categorySource(for id: String) -> (profileID: UUID?, categoryID: String) {
        if combinedRoot != nil, let split = id.firstIndex(of: "|"),
           let profileID = UUID(uuidString: String(id[..<split])) {
            return (profileID, String(id[id.index(after: split)...]))
        }
        return (activeProfile?.id, id)
    }

    func providerName(for stream: XtreamStream) -> String? {
        if combinedRoot != nil && combinedSources[stream.id] == nil { return nil }
        let source = playbackSource(for: stream)
        let id = source.library.activeProfile?.id
        return providerRoot.profiles.first { $0.id == id }?.name
    }

    func combinedGuide(catalog: MobileProviderCatalog = .shared,
                       onUpdate: @MainActor (SportsLibrary) -> Void = { _ in }) async -> SportsLibrary {
        if let combinedRoot { return await combinedRoot.combinedGuide(catalog: catalog, onUpdate: onUpdate) }
        if combinedRegistry == nil {
            let saved = await MobileProviderStreamRegistry.saved(in: profileDefaults)
            // The Sports tab and the Guide can both be first to ask.
            if combinedRegistry == nil {
                combinedRegistry = MobileProviderStreamRegistry(defaults: profileDefaults, saved: saved)
            }
        }
        let facade = combinedGuideContext ?? SportsLibrary(profileDefaults: profileDefaults,
            credentials: credentials, persistsActiveSelection: false)
        combinedGuideContext = facade
        combinedLoadCount += 1
        facade.isLoading = true
        defer { combinedLoadCount -= 1; facade.isLoading = combinedLoadCount > 0 }
        facade.combinedRoot = self
        let ids = enabledProfiles.map(\.id)
        var loaded = providerContexts.filter { isProviderEnabled($0.key) }
        await installCombinedGuide(facade, contexts: loaded)
        onUpdate(facade)
        await withTaskGroup(of: (UUID, SportsLibrary?).self) { group in
            for id in ids { group.addTask { (id, await self.providerContext(id: id, catalog: catalog)) } }
            while let (id, context) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let context, isProviderEnabled(id) { loaded[id] = context }
                else if let existing = loaded[id], isProviderEnabled(id), existing.providerConnectionAvailable {
                    // Keep an already-playing channel during metadata refresh/
                    // failure, but retire its automatic event evidence.
                    existing.channelsValidatedThisSession = false
                    existing.guideValidatedThisSession = false
                    existing.fastValidatedGameIDs = []
                } else { loaded[id] = nil }
                await installCombinedGuide(facade, contexts: loaded)
                onUpdate(facade)
            }
        }
        if !Task.isCancelled { await installCombinedGuide(facade, contexts: loaded) }
        return facade
    }

    private func combinedCatalogVersions(_ contexts: [SportsLibrary]) -> [MobileCombinedCatalogVersion] {
        contexts.compactMap { context in
            guard let profile = context.activeProfile else { return nil }
            return MobileCombinedCatalogVersion(providerID: profile.id, generation: context.providerGeneration,
                connection: PreparedLiveSnapshot.connection(for: profile), name: profile.name,
                categories: context.categoriesRevision, streams: context.streamsRevision, guide: context.guideRevision)
        }
    }

    private func currentCombinedContexts(_ supplied: [UUID: SportsLibrary]) -> [UUID: SportsLibrary] {
        // Concurrent Sports/Guide callers may have started with different
        // partial results. Never replace a newly ready provider with an older
        // caller's subset of the enabled accounts.
        supplied.merging(providerContexts.filter {
            isProviderEnabled($0.key) && ($0.value.hasFullCatalog || !$0.value.streams.isEmpty)
        }, uniquingKeysWith: { _, current in current })
    }

    private func installCombinedGuide(_ facade: SportsLibrary, contexts: [UUID: SportsLibrary]) async {
        guard let registry = combinedRegistry else { return }
        let available = currentCombinedContexts(contexts)
        let ordered = enabledProfiles.compactMap { available[$0.id] }
        facade.profiles = profiles
        facade.activeProfile = activeProfile
        facade.disabledProviderIDs = disabledProviderIDs
        facade.libraryUpdatedAt = ordered.compactMap(\.libraryUpdatedAt).min()
        facade.guideUpdatedAt = ordered.compactMap(\.guideUpdatedAt).min()
        // A provider may restore its compact snapshot before the root finishes
        // its own disk work. Publish that schedule instead of an empty facade.
        let scheduleSource = ([self] + ordered).filter { !$0.gamesByLeague.isEmpty }
            .max { ($0.scheduleSnapshotAt ?? .distantPast) < ($1.scheduleSnapshotAt ?? .distantPast) } ?? self
        if facade.gamesByLeague != scheduleSource.gamesByLeague { facade.gamesByLeague = scheduleSource.gamesByLeague }
        facade.scheduleLoadedLeagues = scheduleSource.scheduleLoadedLeagues
        facade.scheduleValidatedLeagues = scheduleSource.scheduleValidatedLeagues
        facade.scheduleSnapshotAt = scheduleSource.scheduleSnapshotAt
        facade.isScheduleLoading = isScheduleLoading
        facade.scheduleErrorMessage = scheduleErrorMessage
        facade.followedTeams = followedTeams
        let signature = combinedCatalogVersions(ordered)
        var savesRegistry = false
        if facade.combinedSignature != signature {
            let registryRevision = registry.revision
            let work: (id: UUID, versions: [MobileCombinedCatalogVersion], registryRevision: Int,
                       task: Task<CombinedCatalogWork?, Never>)
            if let existing = combinedCatalogBuild,
               existing.versions == signature, existing.registryRevision == registryRevision {
                work = existing
            } else {
                combinedCatalogBuild?.task.cancel()
                let snapshots = ordered.compactMap { context -> MobileCombinedCatalog.Provider? in
                    guard let profile = context.activeProfile else { return nil }
                    return .init(profile: profile, categories: context.categories,
                        streams: context.streams, programs: context.programsByChannel)
                }
                let ids = registry.snapshot
                work = (UUID(), signature, registryRevision, Task.detached(priority: .userInitiated) {
                    guard let catalog = try? MobileCombinedCatalog.build(providers: snapshots, registry: ids) else { return nil }
                    return CombinedCatalogWork(catalog: catalog, sources: catalog.sources.compactMapValues { source in
                        available[source.providerID].map { MobileProviderPlaybackSource(library: $0, stream: source.stream) }
                    }, displayIDs: Dictionary(catalog.sources.map { id, source in
                        (MobileProviderChannel.ID(providerID: source.providerID, streamID: source.stream.id), id)
                    }, uniquingKeysWith: { first, _ in first }))
                })
                combinedCatalogBuild = work
            }
            let generation = providerGeneration
            let profiles = enabledProfiles
            let result = await work.task.value
            if combinedCatalogBuild?.id == work.id { combinedCatalogBuild = nil }
            let latestContexts = currentCombinedContexts(contexts)
            guard !Task.isCancelled, !preparationSuspended, providerGeneration == generation,
                  enabledProfiles == profiles, signature == combinedCatalogVersions(ordered),
                  signature == combinedCatalogVersions(enabledProfiles.compactMap { latestContexts[$0.id] }),
                  ordered.allSatisfy({ context in
                      context.activeProfile.map { providerContexts[$0.id] === context } ?? false
                  }), let result else { return }
            guard registry.revision == registryRevision else {
                await installCombinedGuide(facade, contexts: contexts)
                return
            }
            // A joined waiter may already have installed these exact maps.
            if facade.combinedSignature != signature {
                let built = result.catalog
                registry.install(built.registry)
                facade.combinedSignature = signature
                facade.combinedSources = result.sources
                facade.combinedDisplayIDs = result.displayIDs
                facade.categories = built.categories
                facade.streams = built.channels
                facade.streamIndexCache = built.channelsByID
                facade.programsByChannel = built.programs
                savesRegistry = true
            }
        }
        facade.combinedProviderContexts = Dictionary(ordered.compactMap { context in
            context.activeProfile.map { ($0.id, context) }
        }, uniquingKeysWith: { first, _ in first })
        let indexSignature = ordered.map { "\($0.activeProfile!.id)|\($0.indexGeneration)|\($0.sportsIndexReady)" }
        if facade.combinedIndexSignature != indexSignature {
            facade.combinedIndexSignature = indexSignature
            var professional: [XtreamStream] = []
            var leagues: [SportsLeague: [XtreamStream]] = [:]
            for context in ordered where context.sportsIndexReady {
                guard let providerID = context.activeProfile?.id else { continue }
                func display(_ stream: XtreamStream) -> XtreamStream? {
                    facade.combinedDisplayIDs[.init(providerID: providerID, streamID: stream.id)]
                        .flatMap { facade.stream(withID: $0) }
                }
                professional += context.professionalStreams.compactMap(display)
                for (league, values) in context.leagueStreamCache {
                    leagues[league, default: []] += values.compactMap(display)
                }
            }
            facade.professionalStreams = professional
            facade.leagueStreamCache = leagues
        }
        let ready = ordered.contains { $0.automaticMatchingReady }
        facade.channelsValidatedThisSession = ready
        facade.guideValidatedThisSession = ready
        facade.sportsIndexReady = ready
        facade.didCompleteMatching = ready
        facade.refreshCombinedMatches(contexts: ordered, registry: registry)
        facade.restoreCombinedOrders()
        if savesRegistry { await registry.save() }
    }

    private func refreshCombinedMatches(contexts: [SportsLibrary], registry: MobileProviderStreamRegistry) {
        var matches: [String: XtreamStream] = [:]
        var teams = profileDefaults.data(forKey: "Lineup.combinedGuide.teamPreferences.v1")
            .flatMap { try? JSONDecoder().decode(TeamChannelPreferences.self, from: $0) }?.entries ?? [:]
        var selections = profileDefaults.data(forKey: "Lineup.combinedGuide.gameSelections.v1")
            .flatMap { try? JSONDecoder().decode(GameChannelSelections.self, from: $0) }?.entries ?? [:]
        teams = teams.filter { combinedSources[$0.value.streamID] != nil }
        selections = selections.filter { combinedSources[$0.value.streamID] != nil }
        for context in contexts {
            guard let profile = context.activeProfile else { continue }
            for (key, pref) in context.teamPreferences.entries {
                let id = registry.id(provider: profile.id, stream: pref.streamID)
                guard combinedSources[id] != nil, teams[key].map({ $0.savedAt < pref.savedAt }) ?? true else { continue }
                teams[key] = TeamChannelPreference(streamID: id, channelName: pref.channelName, teamName: pref.teamName, savedAt: pref.savedAt)
            }
            for (key, pref) in context.gameChannelSelections.entries where selections[key] == nil {
                let id = registry.id(provider: profile.id, stream: pref.streamID)
                if combinedSources[id] != nil { selections[key] = pref.replacingStreamID(id) }
            }
            for game in gamesByLeague.values.joined() where matches[game.id] == nil {
                guard context.eventChannelsReady(for: game), let native = context.stream(for: game) else { continue }
                matches[game.id] = stream(withID: registry.id(provider: profile.id, stream: native.id))
            }
        }
        if gameStreamCache != matches { gameStreamCache = matches }
        if teamPreferences.entries != teams { teamPreferences = TeamChannelPreferences(entries: teams) }
        if gameChannelSelections.entries != selections { gameChannelSelections = GameChannelSelections(entries: selections) }
        gameChannelSelections.prune()
        let identities = matchIdentities(now: Date())
        if matchedGameIdentities != identities { matchedGameIdentities = identities }
        let valid = Set(matches.keys)
        if fastValidatedGameIDs != valid { fastValidatedGameIDs = valid }
    }

    private func restoreCombinedOrders() {
        guideListCache = nil
        let valid = Set(combinedSources.keys)
        let saved = (profileDefaults.array(forKey: "Lineup.combinedGuide.favorites.v1") as? [Int] ?? []).filter { valid.contains($0) }
        let favorites = enabledProfiles.flatMap { profile in
            (combinedProviderContexts[profile.id]?.favoriteStreamOrder ?? []).compactMap {
                combinedDisplayIDs[.init(providerID: profile.id, streamID: $0)]
            }
        }
        let favoriteSet = Set(favorites), savedSet = Set(saved)
        let order = saved.filter { favoriteSet.contains($0) } + favorites.filter { !savedSet.contains($0) }
        if favoriteStreamOrder != order { favoriteStreamOrder = order }
        guard Self.remembersRecentChannels(in: profileDefaults) else {
            if !recentStreamOrder.isEmpty { recentStreamOrder = [] }
            return
        }
        let savedRecents = (profileDefaults.array(forKey: "Lineup.combinedGuide.recents.v1") as? [Int] ?? []).filter { valid.contains($0) }
        let nativeRecents = enabledProfiles.flatMap { profile in
            (combinedProviderContexts[profile.id]?.recentStreamOrder ?? []).compactMap {
                combinedDisplayIDs[.init(providerID: profile.id, streamID: $0)]
            }
        }
        let savedRecentIDs = Set(savedRecents)
        let recent = savedRecents + nativeRecents.filter { !savedRecentIDs.contains($0) }
        if recentStreamOrder != recent { recentStreamOrder = recent }
    }

    #endif

    nonisolated static func sameProviderConnection(_ lhs: XtreamProfile, _ rhs: XtreamProfile) -> Bool {
        lhs.id == rhs.id && lhs.serverURL == rhs.serverURL && lhs.username == rhs.username
            && lhs.connectionKind == rhs.connectionKind
    }

    #if os(tvOS)
    /// Retire explicit channel discovery only when its evidence changes.
    /// Score updates and the automatic match queue don't invalidate a guide scan.
    func tvEventChannelsInputs(for game: SportsGame) -> [AnyHashable] {
        let accounts = enabledProfiles.map { [$0.id.uuidString, $0.name, $0.serverURL, $0.username, $0.connectionKind ?? ""] }
        return [activeProfile?.id, accounts, streamsRevision, categoriesRevision, guideRevision,
                Self.matchIdentity(game), game.isLive, game.isUpcoming]
    }

    /// Resolve and recheck the selected guide entry in its own provider.
    /// Choosing another account's channel leaves the Guide's account alone.
    func prepareEventChannel(_ choice: MobileProviderChannel, for game: SportsGame,
                             confirmed: Bool) async -> MobileProviderPlaybackSource? {
        guard let profile = enabledProfiles.first(where: { Self.sameProviderConnection($0, choice.profile) }),
              let secret = credentials.password(profile.id) else { return nil }
        let openedProfileID = activeProfile?.id
        let alternate: MobileProviderSnapshot?
        if profile.id == openedProfileID {
            alternate = nil
        } else {
            guard let snapshot = try? await MobileProviderCatalog.shared.snapshot(
                for: profile, secret: secret, keepDuplicates: Self.showsDuplicateChannels(in: profileDefaults)
            ) else { return nil }
            alternate = snapshot
        }
        let current = gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
        let candidate: XtreamStream?
        if let alternate {
            candidate = alternate.streams.first { $0.id == choice.channel.id }
        } else {
            candidate = stream(withID: choice.channel.id)
        }
        guard !Task.isCancelled, activeProfile?.id == openedProfileID, current.isLive || current.isUpcoming,
              credentials.password(profile.id) == secret,
              enabledProfiles.contains(where: { Self.sameProviderConnection($0, profile) }),
              let stream = candidate, stream == choice.channel.stream else { return nil }
        let listings = alternate?.programs ?? programsByChannel
        let groups = alternate?.categories ?? categories
        if confirmed {
            let category = groups.first { $0.id == (stream.categoryID ?? "") }?.matchingName ?? ""
            let directMatch = Self.eventChannelScore(stream, game: current, preparedGame: Self.prepared(current),
                listings: listings[stream.epgChannelID ?? ""] ?? [], category: category, now: Date()) != nil
            guard directMatch || (alternate == nil && isEventChannel(stream, verifiedFor: current)) else { return nil }
        } else {
            guard !NetworkChannelFallback.channels(for: current, streams: [stream], categories: groups,
                programs: listings).isEmpty else { return nil }
        }

        if let alternate {
            let source = SportsLibrary(profileDefaults: profileDefaults, credentials: credentials, providerID: profile.id,
                persistsActiveSelection: false, automaticRefreshes: false, providerSession: providerSession,
                scheduleCacheLocation: scheduleCacheLocation)
            source.streams = alternate.streams
            source.categories = groups
            source.programsByChannel = listings
            source.gamesByLeague = gamesByLeague
            source.followedTeams = followedTeams
            guard !source.playbackURLs(for: stream).isEmpty else { return nil }
            return MobileProviderPlaybackSource(library: source, stream: stream)
        }
        guard !playbackURLs(for: stream).isEmpty else { return nil }
        return MobileProviderPlaybackSource(library: self, stream: stream)
    }
    #endif

    func removeActiveProfile() {
        guard let profile = activeProfile else { return }
        Task { await removeProfile(profile) }
    }

    func removeProfile(_ profile: XtreamProfile) async {
        guard !isSwitchingProfile, profiles.contains(where: { $0.id == profile.id }) else { return }
        isSwitchingProfile = true
        guard await waitForProviderWork() else { isSwitchingProfile = false; return }
        let removingActive = activeProfile?.id == profile.id
        credentials.delete(profile.id)
        #if os(iOS)
        providerContextLoads[profile.id]?.cancel()
        providerBootstraps[profile.id]?.cancel()
        if let context = providerContexts[profile.id] {
            context.resetProviderState()
            context.activeProfile = nil
            await context.preparedWriteTask?.value
        }
        providerBootstraps[profile.id] = nil
        providerContexts[profile.id] = nil
        providerProblems[profile.id] = nil
        #endif
        passwordCache = nil
        profiles.removeAll { $0.id == profile.id }
        profileDefaults.removeObject(forKey: favoritesKey + "." + profile.id.uuidString)
        profileDefaults.removeObject(forKey: teamPreferencesKey + "." + profile.id.uuidString)
        profileDefaults.removeObject(forKey: gameChannelSelectionsKey + "." + profile.id.uuidString)
        profileDefaults.removeObject(forKey: recentsKey + "." + profile.id.uuidString)
        if removingActive {
            resetProviderState()
            activeProfile = profiles.first
            restoreFavorites()
            restoreTeamPreferences()
            restoreGameChannelSelections()
            restoreRecentChannels()
        }
        // Finish an already queued cache write before deleting this cache.
        await cacheWriteTask?.value
        await preparedWriteTask?.value
        PreparedLiveStore.remove(profileID: profile.id, directory: preparedCacheDirectory)
        Self.removeCaches(profileID: profile.id)
        persistProfiles()
        isSwitchingProfile = false
        if removingActive, activeProfile != nil { await bootstrap() }
    }

    private func resetProviderState() {
        providerGeneration = UUID()
        #if os(tvOS)
        tvLivePreparation?.task.cancel()
        tvLivePreparation = nil
        tvLivePreparationRequested = false
        tvMatchingQueue.cancel()
        tvIndexWorkerCancel?()
        tvIndexWorkerCancel = nil
        tvMatchingWorkerCancel?()
        tvMatchingWorkerCancel = nil
        mobileEventCandidates = nil
        providerEvidenceRevision &+= 1
        #endif
        finishCachedRestore()
        bootstrapInFlight = false
        libraryRefreshInFlight = false
        scheduleRefreshInFlight = false
        schedulePreparation.cancel()
        guideRefresh?.cancel()
        guideRefresh = nil
        #if os(iOS)
        mobileSportsWork.cancel()
        mobileMatchingQueue.cancel()
        combinedCatalogBuild?.task.cancel()
        combinedCatalogBuild = nil
        mobileEventCandidates = nil
        #endif
        refreshProgress.cancel()
        measuredPlaybackURLs = [:]
        eventChannelCache = [:]
        // A refresh started for the previous provider must never land in the
        // next one's state. Everything provider-scoped — cached matches,
        // favorites, recent channels, preferences — is re-read from that
        // provider's own keys afterwards.
        backgroundRefresh?.cancel()
        backgroundRefresh = nil
        errorMessage = nil
        indexGeneration = UUID()
        matchGeneration = UUID()
        promoteGeneration = UUID()
        guideListCache = nil
        categories = []
        streams = []
        professionalStreams = []
        leagueStreamCache = [:]
        sportsIndexReady = false
        gameStreamCache = [:]
        matchEvidenceScores = [:]
        didCompleteMatching = false
        fastValidatedGameIDs = []
        restoredMatchGameIDs = []
        channelsValidatedThisSession = false
        guideValidatedThisSession = false
        scheduleValidatedLeagues = []
        gameMatchSignatures = [:]
        matchedGameIdentities = [:]
        preparedMatches = [:]
        eventsNeedingPreparation = []
        dailyPreparedAt = nil
        didRestoreProviderCache = false
        hasFullCatalog = false
        hasFullGuide = false
        preparedPlaylistURLs = [:]
        lastBackgroundRefreshAttempt = nil
        failedBackgroundRefreshes = 0
        lastSavedMatchIdentities = [:]
        lastSavedMatchDay = nil
        programsByChannel = [:]
        gamesByLeague = [:]
        scheduleLoadedLeagues = []
        scheduleDay = nil
        didRestoreSchedule = false
        scheduleSnapshotAt = nil
        scheduleErrorMessage = nil
        isScheduleLoading = false
        isGuideLoading = false
        isLoading = false
        guideUpdatedAt = nil
        libraryUpdatedAt = nil
        categoriesDigest = nil
        streamsDigest = nil
        guideDigest = nil
        savedChannelsDigest = nil
        savedGuideDigest = nil
        legacyCacheNeedsRetiring = false
        tomorrowScheduleUpdatedAt = nil
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            profileDefaults.set(data, forKey: profilesKey)
        }
        if persistsActiveSelection { profileDefaults.set(activeProfile?.id.uuidString, forKey: activeKey) }
        if profileDefaults === UserDefaults.standard { CloudSettingsSync.shared.localSettingsChanged() }
    }

    func restoreCloudSettings() async {
        guard let data = profileDefaults.data(forKey: profilesKey),
              let saved = try? JSONDecoder().decode([XtreamProfile].self, from: data) else { return }
        let activeID = profileDefaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
        profiles = saved
        let selected = saved.first { $0.id == activeID } ?? saved.first
        if selected?.id != activeProfile?.id
            || selected.map({ PreparedLiveSnapshot.connection(for: $0) }) != activeProfile.map({ PreparedLiveSnapshot.connection(for: $0) }) {
            resetProviderState()
            activeProfile = selected
            restoreFavorites()
            restoreTeamPreferences()
            restoreGameChannelSelections()
            restoreRecentChannels()
            if selected != nil { await bootstrap() }
        } else {
            activeProfile = selected
            restoreFavorites()
            restoreTeamPreferences()
            restoreGameChannelSelections()
            restoreRecentChannels()
        }
    }

    /// After a setup from the phone: everything saved read again, as it is at
    /// launch, and the provider connected afresh. Its sign-in may be new even
    /// where its address isn't, and a provider that failed to load before
    /// gets another go, rather than waiting for the app to be opened again.
    func adoptSetup() async {
        disabledProviderIDs = Set((profileDefaults.stringArray(forKey: "Lineup.disabledIPTVProviders.v1") ?? [])
            .compactMap(UUID.init(uuidString:)))
        guard let data = profileDefaults.data(forKey: profilesKey),
              let saved = try? JSONDecoder().decode([XtreamProfile].self, from: data) else { return }
        let activeID = profileDefaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
        resetProviderState()
        profiles = saved
        activeProfile = saved.first { $0.id == activeID } ?? saved.first
        restoreFavorites()
        restoreTeamPreferences()
        restoreGameChannelSelections()
        restoreRecentChannels()
        if activeProfile != nil { await bootstrap() }
    }

    #if os(iOS)
    // MARK: - Cross-Playlist Channel Quality Versions

    struct ChannelQualityVersion: Identifiable, Hashable {
        let id: String
        let stream: XtreamStream
        let providerID: UUID?
        let providerName: String?
        let categoryName: String?
        let qualityBadge: String?
        let fpsLabel: String?
        let codecLabel: String?
        let hasCatchUp: Bool
        let isCurrent: Bool
        let rankHeight: Int
        let rankFPS: Int

        var subtitleLine: String {
            var parts: [String] = []
            if let categoryName, !categoryName.isEmpty {
                parts.append(categoryName)
            } else if let providerName, !providerName.isEmpty {
                parts.append(providerName)
            }
            if let qualityBadge, !qualityBadge.isEmpty { parts.append(qualityBadge) }
            if let fpsLabel, !fpsLabel.isEmpty { parts.append(fpsLabel) }
            if let codecLabel, !codecLabel.isEmpty { parts.append(codecLabel) }
            return parts.joined(separator: " · ")
        }
    }

    /// Finds every quality version of `current` across all connected playlists,
    /// ranked highest resolution/frame-rate first.
    /// The version of a channel that plays best, measured -- Settings ›
    /// Playback › Multiple Versions › Choose automatically. Nil when the
    /// channel has no other version, or the choice was overtaken.
    func bestVersion(of stream: XtreamStream) async -> XtreamStream? {
        let versions = qualityVersions(for: stream)
        guard versions.count > 1 else { return nil }
        let context = ["channel", activeProfile?.id.uuidString ?? "", GuideChannelList.versionKey(for: stream.name)]
            .joined(separator: "|")
        let candidates = versions.map { version in
            LiveQualityVerifier.Candidate(id: version.stream.id, urls: sourcePlaybackURLs(for: version.stream),
                                          context: context, advertisedHeight: version.rankHeight)
        }
        let selection = await LiveQualityVerifier.shared.best(candidates, fallback: stream.id)
        guard !selection.wasCancelled, !Task.isCancelled else { return nil }
        return versions.first { $0.stream.id == selection.streamID }?.stream
    }

    func qualityVersions(for current: XtreamStream, liveCodec: String? = nil) -> [ChannelQualityVersion] {
        let targetKey = Self.canonicalChannelKey(for: current.name)
        let targetEPG = current.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasTargetEPG = targetEPG.map { !$0.isEmpty } ?? false

        struct Candidate {
            let stream: XtreamStream
            let sourceLibrary: SportsLibrary
            let providerID: UUID?
            let providerName: String?
            let categoryName: String?
            let isCurrent: Bool
        }

        var candidates: [Candidate] = []
        var seenKeys = Set<String>()

        func consider(_ stream: XtreamStream, library: SportsLibrary, isCurrent: Bool) {
            let source = library.playbackSource(for: stream)
            let provID = source.library.activeProfile?.id
            let dedupKey = "\(provID?.uuidString ?? "local")-\(stream.playbackStreamID)"
            guard seenKeys.insert(dedupKey).inserted else { return }

            let provName = library.providerName(for: stream) ?? source.library.activeProfile?.name
            let catName = stream.categoryID.flatMap { id in
                library.categories.first(where: { $0.id == id })?.categoryName
                    ?? source.library.categories.first(where: { $0.id == id })?.categoryName
            }
            candidates.append(Candidate(
                stream: stream,
                sourceLibrary: source.library,
                providerID: provID,
                providerName: provName,
                categoryName: catName,
                isCurrent: isCurrent
            ))
        }

        func matches(_ stream: XtreamStream) -> Bool {
            if stream.id == current.id && stream.playbackStreamID == current.playbackStreamID { return true }
            if hasTargetEPG,
               let epg = stream.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !epg.isEmpty, epg == targetEPG {
                return true
            }
            guard !targetKey.isEmpty else { return false }
            return Self.canonicalChannelKey(for: stream.name) == targetKey
        }

        // Always include the currently playing stream first.
        consider(current, library: self, isCurrent: true)

        // Search all streams in this library (which already spans every enabled
        // playlist when running on the combined guide).
        for stream in streams where matches(stream) {
            consider(stream, library: self, isCurrent: stream.id == current.id)
        }

        // Also search any other loaded connected provider contexts so single-
        // provider screens still surface versions across every connected playlist.
        // Route each foreign stream through a unique negative display ID in
        // `combinedSources` so `playbackURLs(for:)`, catch-up, EPG, and retry
        // always address that stream's own provider rather than `self`'s server.
        let root = providerRoot
        if combinedRoot == nil {
            var foreignContexts: [SportsLibrary] = []
            if root !== self,
               let rootProfile = root.activeProfile,
               root.isProviderEnabled(rootProfile.id) {
                foreignContexts.append(root)
            }
            for profile in root.enabledProfiles {
                guard let context = root.providerContexts[profile.id],
                      context !== self,
                      !foreignContexts.contains(where: { $0 === context }) else { continue }
                foreignContexts.append(context)
            }
            for context in foreignContexts {
                for stream in context.streams where matches(stream) {
                    let routed = registerCrossProviderStream(stream, from: context)
                    consider(routed, library: self, isCurrent: routed.id == current.id)
                }
            }
        }

        let multipleProviders = Set(candidates.compactMap(\.providerID)).count > 1

        let versions: [ChannelQualityVersion] = candidates.map { item in
            let verified = ChannelQualityStore.shared.quality(
                for: item.stream,
                serverURL: item.sourceLibrary.activeProfile?.serverURL
            )
            let named = LiveChannelQuality(name: item.stream.name)

            let height = verified?.shortEdge ?? named.height
            let fps = verified?.roundedHighFPS ?? (named.frameRate > 0 ? named.frameRate : nil)
            let badge = Self.shortQualityBadge(height: height, fallbackName: item.stream.name)
            let fpsLabel = fps.map { "\($0) fps" }
            let codec = (item.isCurrent ? liveCodec : nil) ?? Self.inferredCodecLabel(from: item.stream.name)

            var displayCategory = item.categoryName
            if multipleProviders, let prov = item.providerName, !prov.isEmpty {
                if let cat = displayCategory, !cat.isEmpty {
                    displayCategory = "\(prov) · \(cat)"
                } else {
                    displayCategory = prov
                }
            }

            return ChannelQualityVersion(
                id: "\(item.providerID?.uuidString ?? "local")-\(item.stream.id)",
                stream: item.stream,
                providerID: item.providerID,
                providerName: item.providerName,
                categoryName: displayCategory,
                qualityBadge: badge,
                fpsLabel: fpsLabel,
                codecLabel: codec,
                hasCatchUp: item.stream.hasCatchUp,
                isCurrent: item.isCurrent,
                rankHeight: height,
                rankFPS: fps ?? 0
            )
        }

        return versions.sorted { lhs, rhs in
            if lhs.rankHeight != rhs.rankHeight { return lhs.rankHeight > rhs.rankHeight }
            if lhs.rankFPS != rhs.rankFPS { return lhs.rankFPS > rhs.rankFPS }
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.hasCatchUp != rhs.hasCatchUp { return lhs.hasCatchUp }
            return lhs.stream.name.localizedCaseInsensitiveCompare(rhs.stream.name) == .orderedAscending
        }
    }

    static func shortQualityBadge(height: Int, fallbackName: String? = nil) -> String? {
        if height >= 2100 { return "4K" }
        if height >= 1000 { return "FHD" }
        if height >= 680 { return "HD" }
        if height > 0 { return "SD" }
        guard let fallbackName else { return nil }
        let named = LiveChannelQuality(name: fallbackName)
        if named.height >= 2100 { return "4K" }
        if named.height >= 1000 { return "FHD" }
        if named.height >= 680 { return "HD" }
        if named.height > 0 { return "SD" }
        return nil
    }

    private static func inferredCodecLabel(from name: String) -> String? {
        let upper = name.uppercased()
        if upper.contains("HEVC") || upper.contains("H265") || upper.contains("H.265") || upper.contains("X265") {
            return "HEVC"
        }
        if upper.contains("AV1") { return "AV1" }
        return nil
    }

    private static func canonicalChannelKey(for rawName: String) -> String {
        GuideChannelList.versionKey(for: rawName)
    }
    #endif
}
