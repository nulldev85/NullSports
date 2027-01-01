import SwiftUI

// MARK: - The Search tab

/// One search across the whole app: films and shows on the media servers,
/// live channels, the TV guide and the games, and the IPTV provider's VOD --
/// sorted into Movies, Shows, Live TV and VOD, each result saying where in
/// the app it lives. Typing "training day" says whether it is a film on a
/// server, a channel to tune to, a showing in the guide on Thursday, or a
/// copy on the provider's VOD shelves.
struct AppSearchView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    #if os(tvOS)
    private let showsGenreCategories = true
    #else
    @AppStorage(AppSearchGenre.visibilityKey) private var showsGenreCategories = true
    /// Plays a channel full screen. On the phone the player belongs to the
    /// view that owns the tabs.
    let play: (XtreamStream) -> Void
    #endif
    @State private var query = ""
    /// The query the results on screen are for, which trails the typing.
    @State private var searchedTerm = ""
    @State private var results = AppSearchResults()
    /// The chosen chip; nil is All.
    @State private var category: AppSearchCategory?
    @State private var searchingServers = false
    @State private var serverProblem: String?
    @State private var pushed: MediaItem?
    @State private var recentQueries: [String] = AppSearchHistory.load()
    #if !os(tvOS)
    @State private var homeRevision = 0
    @State private var combinedProviders: SportsLibrary?
    @State private var providerResultsTask: Task<Void, Never>?
    @State private var providerSearchID = UUID()
    @State private var mobilePlayback: MobileSearchProviderPlayback?
    @State private var personalCollectionID: UUID?
    #endif
    @State private var selectedGenre: AppSearchGenre?
    #if os(tvOS)
    @Environment(\.tvTabBar) private var tabBar
    #endif
    /// Something that is not on yet, asked about before anything is tuned.
    @State private var choice: AppSearchHit?
    #if os(tvOS)
    @State private var playback: AppSearchPlayback?
    #endif

    private typealias Metrics = AppSearchMetrics

    var body: some View {
        NavigationStack {
            Group {
                #if os(iOS)
                VStack(spacing: 0) {
                    mobileSearchHeader
                    ScrollView {
                        content
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, Metrics.bottomInset)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .mobileHideScrollEdges()
                    .clipped()
                }
                .background { LineupThemeBackdrop().ignoresSafeArea() }
                #else
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, Metrics.bottomInset)
                }
                #if os(iOS)
                .background { MobileThemeBackdrop().ignoresSafeArea() }
                #else
                .background(LineupStyle.background.ignoresSafeArea())
                #endif
                #endif
            }
            .tvBackToTabs()
            .foregroundStyle(LineupStyle.text)
            // As the Library registers them, so a page opened from here can
            // open the pages under it.
            .navigationDestination(for: MediaItem.self) { item in MediaBrowseDestination(item: item) }
            .navigationDestination(item: $pushed) { item in MediaBrowseDestination(item: item) }
            .navigationDestination(item: $selectedGenre) { genre in AppSearchGenreBrowseView(genre: genre) }
            #if os(tvOS)
            // Back on Search's own screen, with the tab bar up.
            .onAppear {
                tabBar?.reset()
                TVRemoteHost.shared.onSearchQuery = { remoteQuery in
                    if query != remoteQuery { query = remoteQuery }
                }
                let pending = TVRemoteHost.shared.searchQuery
                if !pending.isEmpty && query != pending {
                    query = pending
                }
            }
            .onChange(of: query) { _, value in
                if TVRemoteHost.shared.searchQuery != value {
                    TVRemoteHost.shared.searchQuery = value
                }
            }
            .searchable(text: $query, prompt: "Movies, shows, channels, games")
            #else
            .navigationDestination(item: $personalCollectionID) { id in MobilePersonalCollectionView(id: id) }
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            #endif
        }
        #if !os(tvOS)
        .id(homeRevision)
        .onChange(of: showsGenreCategories) { _, visible in
            if !visible { selectedGenre = nil }
        }
        .mobileTabHome(.search) {
            pushed = nil
            personalCollectionID = nil
            selectedGenre = nil
            query = ""
            searchedTerm = ""
            category = nil
            results = AppSearchResults()
            serverProblem = nil
            searchingServers = false
            choice = nil
            providerResultsTask?.cancel()
            providerSearchID = UUID()
            homeRevision &+= 1
        }
        #endif
        #if os(tvOS)
        .task(id: query) { await search(query) }
        #else
        .task(id: [AnyHashable(query)] + library.eventChannelsInputs) { await search(query) }
        #endif
        #if os(tvOS)
        .tvChoices(choice.map(choiceTitle) ?? "", symbol: "calendar",
                   isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                   message: choice.map(choiceMessage)) {
            // Only what is not on yet is asked about, so the channel is tuned
            // for what it shows now rather than for the game.
            guard let hit = choice, let station = channel(of: hit) else { return [] }
            return [TVChoice("Watch \(station.name) Now", symbol: "play.rectangle") { tune(station, game: nil) }]
        }
        #else
        .lineupChoices(choice.map(choiceTitle) ?? "", symbol: "calendar",
                       isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                       message: choice.map(choiceMessage)) {
            // Only what is not on yet is asked about, so the channel is tuned
            // for what it shows now rather than for the game.
            guard let hit = choice, let station = channel(of: hit) else { return [] }
            return [MobileMenuItem("Watch \(station.name) Now", symbol: "play.rectangle") {
                tune(station, game: nil)
            }]
        }
        .lineupFullScreenCover(item: $mobilePlayback) { selection in
            MobileSearchProviderPlayer(selection: selection).environment(library.providerRoot)
        }
        #endif
        #if os(tvOS)
        .lineupFullScreenCover(item: $playback) { playback in
            PlayerView(urls: library.playbackURLs(for: playback.channel),
                       title: playback.channel.name,
                       program: library.guidePrograms(for: playback.channel).normalizedEPG().first { $0.isLive },
                       game: playback.game,
                       channelID: playback.channel.id,
                       channel: playback.channel,
                       lineup: library.guideStreams(categoryID: nil, favoritesOnly: true, query: ""))
        }
        #endif
        #if !os(tvOS)
        .safeAreaInset(edge: .top, spacing: 0) { MobileProviderAvailabilityNotice(root: library.providerRoot) }
        #endif
        .onDisappear {
            #if !os(tvOS)
            providerResultsTask?.cancel()
            #endif
        }
    }

    // MARK: Searching

    /// The live side and the provider's VOD answer from what is already on the
    /// device, so they are listed at once; the media servers are asked over
    /// the network, and their films and shows join when they answer.
    private func search(_ text: String) async {
        #if !os(tvOS)
        let request = UUID()
        providerSearchID = request
        providerResultsTask?.cancel()
        #endif
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            searchedTerm = ""
            results = AppSearchResults()
            searchingServers = false
            serverProblem = nil
            return
        }
        // Each letter typed restarts this; only a pause searches.
        do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
        let snapshot = liveSnapshot()
        let live = await AppSearch.liveResults(term, in: snapshot)
        guard !Task.isCancelled else { return }
        let vod = await media.searchProviderVOD(term).map { found in
            let provider = library.profiles.first { $0.id == found.item.serverID }
            return AppSearchHit(id: "vod|" + found.item.id, kind: .vod(found.item, group: found.group),
                providerID: provider?.id, providerName: provider?.name)
        }
        guard !Task.isCancelled else { return }
        var next = AppSearchResults()
        next.live = live
        next.vod = vod
        if term == searchedTerm {
            // The same search again keeps the films and shows it found.
            next.movies = results.movies
            next.shows = results.shows
            next.audiobooks = results.audiobooks
            #if os(iOS)
            next.vod += results.vod.filter { if case .title = $0.kind { true } else { false } }
            #endif
        }
        results = next
        searchedTerm = term
        let updated = AppSearchHistory.record(term, in: recentQueries)
        if updated != recentQueries {
            recentQueries = updated
            AppSearchHistory.save(updated)
        }
        searchingServers = !media.profiles.isEmpty
        serverProblem = nil
        #if !os(tvOS)
        async let providers: Void = searchEnabledProviders(term, request: request)
        #endif
        if searchingServers {
            async let serversTask = media.searchServers(term)
            async let audiobooksTask = media.searchSiloAudiobooks(term)
            let servers = await serversTask
            let bookGroups = await audiobooksTask
            guard !Task.isCancelled else { return }
            let titles = AppSearch.titles(from: servers.groups)
            results.movies = titles.filter { $0.category == .movies }
            results.shows = titles.filter { $0.category == .shows }
            results.audiobooks = AppSearch.titles(from: bookGroups)
            #if os(iOS)
            results.vod = vod + titles.filter { $0.category == .vod }
            #endif
            searchingServers = false
            if titles.isEmpty, let error = servers.error, !MediaLibrary.isCancellation(error) {
                serverProblem = error.localizedDescription
            }
        }
        #if !os(tvOS)
        await providers
        #endif
    }

    #if !os(tvOS)
    private func searchEnabledProviders(_ term: String, request: UUID) async {
        _ = await library.providerRoot.combinedGuide { guide in
            guard !Task.isCancelled, providerSearchID == request else { return }
            combinedProviders = guide
            providerResultsTask?.cancel()
            let snapshot = liveSnapshot()
            providerResultsTask = Task { @MainActor in
                let found = await AppSearch.liveResults(term, in: snapshot)
                guard !Task.isCancelled, providerSearchID == request else { return }
                results.live = found
            }
        }
        await providerResultsTask?.value
    }
    #endif

    private func liveSnapshot() -> AppSearch.LiveSnapshot {
        #if !os(tvOS)
        let source = combinedProviders ?? library
        #else
        let source = library
        #endif
        let groups = Dictionary(source.categories.map { ($0.categoryID, $0.categoryName) },
                                uniquingKeysWith: { first, _ in first })
        #if !os(tvOS)
        let providers = source.searchProviderInfo
        let enabled = Set(library.providerRoot.enabledProfiles.map(\.id))
        let channels = source.streams.filter { providers[$0.id].map { enabled.contains($0.id) } == true }
        let valid = Set(channels.map(\.id))
        let games = source.searchGamesSnapshot.map { entry in
            (game: entry.game, channel: entry.channel.flatMap { valid.contains($0.id) ? $0 : nil })
        }
        #else
        let channels = source.streams
        let games = source.games(for: nil).map { (game: $0, channel: source.stream(for: $0)) }
        #endif
        var snapshot = AppSearch.LiveSnapshot(channels: channels, groups: groups,
                                      programs: source.programsByChannel, games: games)
        #if !os(tvOS)
        snapshot.providers = providers
        #endif
        return snapshot
    }

    // MARK: Choosing

    private func open(_ hit: AppSearchHit) {
        #if !os(tvOS)
        let owner = combinedProviders ?? library
        #else
        let owner = library
        #endif
        switch hit.kind {
        case .title(let item, _), .vod(let item, _):
            pushed = item
        #if os(iOS)
        case .serverCollection(let item, _): pushed = item
        case .personalCollection(let id, _): personalCollectionID = id
        #endif
        case .channel(let channel, _, _):
            tune(channel, game: nil)
        case .airing(let program, let channel, _, _):
            if program.isLive { tune(channel, game: nil) } else { choice = hit }
        case .game(let game, let channel):
            // The channel the Live tab would play: one chosen for this game
            // before, or the match it has checked; else the one the row names.
            if game.isLive, let station = owner.resolvedStream(for: game)
                ?? channel.flatMap({ owner.isStream($0, verifiedFor: game) ? $0 : nil }) {
                tune(station, game: game)
            } else {
                choice = hit
            }
        }
    }

    private func tune(_ channel: XtreamStream, game: SportsGame?) {
        choice = nil
        #if os(tvOS)
        playback = AppSearchPlayback(channel: channel, game: game)
        #else
        let owner = combinedProviders ?? library
        guard owner.stream(withID: channel.id) == channel else { return }
        mobilePlayback = MobileSearchProviderPlayback(library: owner, stream: channel)
        #endif
    }

    private func channel(of hit: AppSearchHit) -> XtreamStream? {
        switch hit.kind {
        case .airing(_, let channel, _, _): channel
        case .game(_, let channel): channel
        case .channel(let channel, _, _): channel
        case .title, .vod: nil
        #if os(iOS)
        case .serverCollection, .personalCollection: nil
        #endif
        }
    }

    private func choiceTitle(_ hit: AppSearchHit) -> String {
        switch hit.kind {
        case .airing(let program, _, _, _): program.title
        case .game(let game, _): AppSearchFormat.matchup(game)
        default: ""
        }
    }

    private func choiceMessage(_ hit: AppSearchHit) -> String {
        switch hit.kind {
        case .airing(let program, let channel, _, _):
            let time = program.start.formatted(date: .omitted, time: .shortened)
            return "Starts \(AppSearchFormat.day(program.start)) at \(time) on \(channel.name). Watch the channel now?"
        case .game(let game, let channel):
            guard let channel else {
                return "No channel has been matched to this game yet. It will be on the Sports tab once one is."
            }
            let time = game.start.formatted(date: .omitted, time: .shortened)
            return "Starts \(AppSearchFormat.day(game.start)) at \(time) on \(channel.name). Watch the channel now?"
        default:
            return ""
        }
    }

    // MARK: Layout

    @ViewBuilder
    private var content: some View {
        if searchedTerm.isEmpty {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                #if os(iOS)
                VStack(alignment: .leading, spacing: 18) {
                    if !recentQueries.isEmpty {
                        recentSearchesStrip
                    }
                    if showsGenreCategories && showsUnfilteredContent {
                        AppSearchGenreGrid(showsHeader: false) { genre in selectedGenre = genre }
                    } else if let category {
                        ContentUnavailableView("Search " + category.title, systemImage: category.symbol,
                                               description: Text("Enter a name in the search field."))
                    } else {
                        AppSearchPrompt(searching: false)
                    }
                }
                .padding(.top, 6)
                #else
                VStack(alignment: .leading, spacing: 30) {
                    if !recentQueries.isEmpty {
                        tvRecentSearchesStrip
                    }
                    if showsGenreCategories && showsUnfilteredContent {
                        AppSearchGenreGrid { genre in selectedGenre = genre }
                    } else {
                        AppSearchPrompt(searching: false)
                    }
                }
                .padding(.top, 10)
                #endif
            } else {
                AppSearchPrompt(searching: true)
            }
        } else {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                #if os(tvOS)
                chips
                #endif
                if media.seerr.isConnected && showsUnfilteredContent {
                    NavigationLink { SeerrBrowserView(query: searchedTerm).environment(media) } label: {
                        Label("Search Seerr for \"\(searchedTerm)\"", systemImage: "tray.and.arrow.down")
                    }.lineupButtonStyle().padding(.horizontal, Metrics.inset)
                }
                if let category {
                    categoryBody(category)
                } else {
                    allBody
                }
            }
            .padding(.top, Metrics.topInset)
        }
    }

    private var showsUnfilteredContent: Bool {
        #if os(iOS)
        category == nil
        #else
        true
        #endif
    }

    #if os(iOS)
    private var recentSearchesStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .frame(width: 22, height: 22)
                    .background(LineupStyle.highlight.opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text("RECENT SEARCHES")
                    .font(.inter(12, .heavy)).tracking(0.7)
                    .foregroundStyle(Color.white.opacity(0.76))
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        recentQueries = []
                        AppSearchHistory.save([])
                    }
                } label: {
                    Text("Clear")
                        .font(.inter(12, .bold))
                        .foregroundStyle(Color.white.opacity(0.52))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Metrics.inset)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(recentQueries, id: \.self) { term in
                        Button {
                            query = term
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.48))
                                Text(term)
                                    .font(.inter(13, .semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color(red: 0.095, green: 0.10, blue: 0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.8))
                        }
                        .buttonStyle(MobileCardButtonStyle())
                    }
                }
                .padding(.horizontal, Metrics.inset)
            }
        }
    }

    #if os(iOS)
    private var mobileSearchHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                    TextField("Movies, series, channels, programs", text: $query)
                        .font(.inter(15.5, .medium))
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.11), in: Capsule())

                MobileTVRemoteButton()
            }
            .padding(.horizontal, Metrics.inset)
            .padding(.top, 8)

            typeFilter

            if searchedTerm.isEmpty && showsGenreCategories && showsUnfilteredContent {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight)
                        .frame(width: 22, height: 22)
                        .background(LineupStyle.highlight.opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("BROWSE BY GENRE")
                        .font(.inter(12, .heavy)).tracking(0.7)
                        .foregroundStyle(Color.white.opacity(0.76))
                    Spacer()
                }
                .padding(.horizontal, Metrics.inset)
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
        }
    }
    #endif

    private var typeFilter: some View {
        let displayed = displayedResults
        let hasQuery = !searchedTerm.isEmpty
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                mobileFilterChip(nil, title: "All", symbol: "square.grid.2x2",
                                 count: hasQuery ? displayed.total : nil,
                                 waiting: hasQuery && searchingServers && displayed.total == 0)
                ForEach([AppSearchCategory.movies, .shows, .audiobooks, .vod, .collections, .live]) { kind in
                    mobileFilterChip(kind, title: kind.title, symbol: kind.symbol,
                                     count: hasQuery ? displayed.hits(in: kind).count : nil,
                                     waiting: hasQuery && searchingServers && kind.includesServerTitles)
                }
            }
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, 6)
        }
        #if os(iOS)
        .background { LineupThemeBackdrop() }
        #else
        #if os(iOS)
        .background { MobileThemeBackdrop().ignoresSafeArea() }
        #else
        .background(LineupStyle.background)
        #endif
        #endif
    }

    private func mobileFilterChip(_ kind: AppSearchCategory?, title: String, symbol: String,
                                  count: Int?, waiting: Bool) -> some View {
        let active = category == kind
        return Button {
            withAnimation(.easeOut(duration: 0.18)) { category = kind }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.84))
                Text(title)
                    .font(.inter(13, active ? .bold : .semibold))
                    .foregroundStyle(active ? Color.white : Color.white.opacity(0.84))
                if waiting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(LineupStyle.highlight)
                } else if let count {
                    Text("\(count)")
                        .font(.interDigits(11, .heavy))
                        .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.54))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(active ? LineupStyle.highlight.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(active ? LineupStyle.highlight.opacity(0.18) : Color(red: 0.095, green: 0.10, blue: 0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.09), lineWidth: active ? 1 : 0.8))
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
    #else
    private var tvRecentSearchesStrip: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .frame(width: 36, height: 36)
                    .background(LineupStyle.highlight.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("RECENT SEARCHES")
                    .font(.inter(20, .heavy)).tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.92))
                Spacer()
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: 20, drawsFocusChrome: false,
                             action: {
                                 withAnimation(.easeOut(duration: 0.18)) {
                                     recentQueries = []
                                     AppSearchHistory.save([])
                                 }
                             }) {
                    Text("Clear")
                        .font(.inter(18, .semibold))
                        .foregroundStyle(Color.white.opacity(0.74))
                        .padding(.horizontal, 18).frame(height: 40)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                }
            }
            .padding(.horizontal, Metrics.inset)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(recentQueries, id: \.self) { term in
                        TVSelectable(scale: LineupStyle.controlLift, fillRadius: 26, drawsFocusChrome: false,
                                     action: { query = term }) {
                            TVRecentSearchChipFace(term: term)
                        }
                    }
                }
                .padding(.horizontal, Metrics.inset)
                .padding(.vertical, 10)
            }
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Metrics.chipGap) {
                chip(nil, title: "All", count: results.total, waiting: searchingServers && results.total == 0)
                ForEach(AppSearchCategory.allCases) { kind in
                    chip(kind, title: kind.title, count: results.hits(in: kind).count,
                         waiting: searchingServers && (kind == .movies || kind == .shows))
                }
            }
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, Metrics.chipLift)
        }
        .scrollClipDisabled()
        .lineupFocusRegion()
    }

    @ViewBuilder
    private func chip(_ kind: AppSearchCategory?, title: String, count: Int, waiting: Bool) -> some View {
        let label = AppSearchChip(title: title, count: count, waiting: waiting, active: category == kind)
        TVSelectable(scale: LineupStyle.controlLift, fillRadius: Metrics.chipHeight / 2,
                     drawsFocusChrome: false, action: { category = kind }) { label }
    }
    #endif

    @ViewBuilder
    private var allBody: some View {
        let results = displayedResults
        ForEach(AppSearchCategory.allCases) { kind in
            let hits = results.hits(in: kind)
            if !hits.isEmpty {
                VStack(alignment: .leading, spacing: Metrics.headerGap) {
                    sectionHeader(kind.title, symbol: kind.symbol, count: hits.count, seeAll: kind)
                    switch kind {
                    case .movies, .shows, .vod, .audiobooks: posterShelf(hits)
                    case .live: liveList(Array(hits.prefix(Metrics.liveInAll)))
                    #if os(iOS)
                    case .collections: collectionRows(Array(hits.prefix(Metrics.liveInAll)))
                    #endif
                    }
                }
                .modifier(AppSearchPanel())
            }
        }
        if searchingServers {
            AppSearchWaiting(text: "Searching " + serverNames + "…")
                .padding(.horizontal, Metrics.inset)
        } else if results.total == 0 {
            AppSearchEmpty(title: "No results for “\(searchedTerm)”",
                           detail: serverProblem.map { "Your servers didn’t answer: " + $0 }
                               ?? "Nothing in your library, live TV, guide or VOD matched it.")
        } else if let serverProblem {
            Text("Your servers didn’t answer, so movies and shows may be missing: " + serverProblem)
                .font(.inter(Metrics.placeSize))
                .foregroundStyle(LineupStyle.secondary)
                .padding(.horizontal, Metrics.inset)
        }
    }

    @ViewBuilder
    private func categoryBody(_ kind: AppSearchCategory) -> some View {
        let hits = displayedResults.hits(in: kind)
        if hits.isEmpty {
            if searchingServers && kind.includesServerTitles {
                AppSearchWaiting(text: "Searching " + serverNames + "…")
                    .padding(.horizontal, Metrics.inset)
            } else {
                AppSearchEmpty(title: emptyTitle(kind), detail: emptyDetail(kind))
            }
        } else {
            switch kind {
            case .movies, .shows, .vod, .audiobooks:
                posterGrid(hits)
            case .live:
                liveSections(hits)
            #if os(iOS)
            case .collections: collectionRows(hits)
            #endif
            }
        }
    }

    private var displayedResults: AppSearchResults {
        #if os(iOS)
        if category == nil || category == .collections {
            var displayed = results
            displayed.collections = AppSearch.collections(matching: searchedTerm, personal: media.personalCollections,
                serverItems: media.collections, serverName: media.serverName(of:))
            return displayed
        }
        #endif
        return results
    }

    #if os(iOS)
    private func collectionRows(_ hits: [AppSearchHit]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(hits) { hit in
                Button { open(hit) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(LineupStyle.highlight)
                            .frame(width: 34, height: 34)
                            .background(LineupStyle.highlight.opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppSearchFormat.title(of: hit))
                                .font(.inter(15, .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(AppSearchFormat.place(of: hit).path.last ?? "Collections")
                                .font(.inter(12, .medium))
                                .foregroundStyle(Color.white.opacity(0.54))
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.30))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.8))
                    .contentShape(Rectangle())
                }.lineupFlatButton()
            }
        }.padding(.horizontal, Metrics.inset)
    }
    #endif

    private func emptyTitle(_ kind: AppSearchCategory) -> String {
        switch kind {
        case .movies: "No movies for “\(searchedTerm)”"
        case .shows: "No shows for “\(searchedTerm)”"
        case .live: "Nothing on Live TV for “\(searchedTerm)”"
        case .vod: "Nothing in VOD for “\(searchedTerm)”"
        case .audiobooks: "No audiobooks for “\(searchedTerm)”"
        #if os(iOS)
        case .collections: "No collections for “\(searchedTerm)”"
        #endif
        }
    }

    private func emptyDetail(_ kind: AppSearchCategory) -> String {
        switch kind {
        case .movies, .shows: serverProblem.map { "Your servers didn’t answer: " + $0 }
            ?? "None of your servers has one by that name."
        case .live: "No channel, game or listing in the guide matched it."
        case .audiobooks: "None of your Silo servers has an audiobook matching that name."
        #if os(iOS)
        case .vod: serverProblem.map { "Your servers didn’t answer: " + $0 } ?? "No provider VOD or server video matched that name."
        case .collections: "No saved iPhone or server collection matched that name."
        #else
        case .vod: "Your provider’s VOD has nothing by that name."
        #endif
        }
    }

    private var serverNames: String {
        let names = media.profiles.map(\.name)
        return names.isEmpty ? "your servers" : ListFormatter.localizedString(byJoining: names)
    }

    private func sectionHeader(_ title: String, symbol: String, count: Int,
                               seeAll kind: AppSearchCategory?) -> some View {
        #if os(tvOS)
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(LineupStyle.highlight)
                .frame(width: 36, height: 36)
                .background(LineupStyle.highlight.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title)
                .font(.inter(Metrics.headerSize + 6, .heavy))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.interDigits(17, .heavy))
                .foregroundStyle(Color.white.opacity(0.72))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(Color.white.opacity(0.09), in: Capsule())
            Spacer(minLength: 12)
            if let kind {
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: Metrics.seeAllHeight / 2, action: { category = kind }) {
                    AppSearchSeeAll()
                }
            }
        }
        .padding(.bottom, 16)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
        .padding(.horizontal, Metrics.inset)
        #else
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(LineupStyle.highlight)
                .frame(width: 24, height: 24)
                .background(LineupStyle.highlight.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .font(.inter(16, .heavy))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.interDigits(11, .bold))
                .foregroundStyle(Color.white.opacity(0.58))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.white.opacity(0.08), in: Capsule())
            Spacer(minLength: 8)
            if let kind {
                Button { withAnimation(.easeOut(duration: 0.18)) { category = kind } } label: { AppSearchSeeAll() }
                    .lineupFlatButton()
            }
        }
        .padding(.top, 14).padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
        .padding(.horizontal, Metrics.inset)
        #endif
    }

    private func posterShelf(_ hits: [AppSearchHit]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Metrics.posterGap) {
                ForEach(hits) { hit in
                    poster(hit).frame(width: Metrics.posterWidth)
                }
            }
            .padding(.vertical, Metrics.shelfLift)
        }
        .contentMargins(.horizontal, Metrics.inset, for: .scrollContent)
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        .lineupFocusRegion()
    }

    private func posterGrid(_ hits: [AppSearchHit]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.posterWidth, maximum: Metrics.posterWidth * 1.3),
                                     spacing: Metrics.posterGap, alignment: .top)],
                  alignment: .leading, spacing: Metrics.gridRowGap) {
            ForEach(hits) { hit in poster(hit) }
        }
        .padding(.horizontal, Metrics.inset)
        .lineupFocusRegion()
    }

    @ViewBuilder
    private func poster(_ hit: AppSearchHit) -> some View {
        if let item = AppSearchFormat.item(of: hit) {
            let card = AppSearchPosterCard(item: item, place: AppSearchFormat.place(of: hit))
            #if os(tvOS)
            TVSelectable(drawsFocusChrome: false, action: { open(hit) }) { card }
            #else
            Button { open(hit) } label: { card }.lineupFlatButton()
            #endif
        }
    }

    /// The live results as the guide would list them: games first, then
    /// channels, then programmes, each under its own heading.
    @ViewBuilder
    private func liveSections(_ hits: [AppSearchHit]) -> some View {
        let games = hits.filter { if case .game = $0.kind { true } else { false } }
        let channels = hits.filter { if case .channel = $0.kind { true } else { false } }
        let airings = hits.filter { if case .airing = $0.kind { true } else { false } }
        if !games.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.headerGap) {
                sectionHeader("Games", symbol: "sportscourt", count: games.count, seeAll: nil)
                liveList(games)
            }
            .modifier(AppSearchPanel())
        }
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.headerGap) {
                sectionHeader("Channels", symbol: "tv", count: channels.count, seeAll: nil)
                liveList(channels)
            }
            .modifier(AppSearchPanel())
        }
        if !airings.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.headerGap) {
                sectionHeader("On the TV Guide", symbol: "calendar", count: airings.count, seeAll: nil)
                liveList(airings)
            }
            .modifier(AppSearchPanel())
        }
    }

    private func liveList(_ hits: [AppSearchHit]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.rowGap, alignment: .top),
                                 count: Metrics.liveColumns),
                  alignment: .leading, spacing: Metrics.rowGap) {
            ForEach(hits) { hit in
                let row = AppSearchLiveRow(hit: hit)
                #if os(tvOS)
                TVSelectable(scale: LineupStyle.cardLift, fillRadius: Metrics.rowRadius, action: { open(hit) }) { row }
                #else
                Button { open(hit) } label: { row }.lineupFlatButton()
                #endif
            }
        }
        .padding(.horizontal, Metrics.inset)
        .lineupFocusRegion()
    }
}

/// The original artwork and TMDB genre names shared by both discovery grids.
/// Some TMDB TV genres combine several movie genres; unsupported equivalents
/// remain visible as a tab and explain that TMDB has no matching TV genre.
struct AppSearchGenre: Identifiable, Hashable {
    static let visibilityKey = "lineup.search.showGenreCategories"

    let title: String
    let assetName: String
    let movieGenre: String
    let seriesGenre: String?

    var id: String { title }

    func tmdbID(for kind: TMDBCatalogMediaKind, in genres: [TMDBCatalogGenre]) -> Int? {
        let name = kind == .movie ? movieGenre : seriesGenre
        guard let name else { return nil }
        return genres.first { MediaTitleMatch.normalized($0.name) == MediaTitleMatch.normalized(name) }?.id
    }

    static let all: [AppSearchGenre] = [
        .init(title: "Action", assetName: "SearchGenreAction", movieGenre: "Action", seriesGenre: "Action & Adventure"),
        .init(title: "Comedy", assetName: "SearchGenreComedy", movieGenre: "Comedy", seriesGenre: "Comedy"),
        .init(title: "Drama", assetName: "SearchGenreDrama", movieGenre: "Drama", seriesGenre: "Drama"),
        .init(title: "Thriller", assetName: "SearchGenreThriller", movieGenre: "Thriller", seriesGenre: nil),
        .init(title: "Horror", assetName: "SearchGenreHorror", movieGenre: "Horror", seriesGenre: nil),
        .init(title: "Sci-Fi", assetName: "SearchGenreSciFi", movieGenre: "Science Fiction", seriesGenre: "Sci-Fi & Fantasy"),
        .init(title: "Adventure", assetName: "SearchGenreAdventure", movieGenre: "Adventure", seriesGenre: "Action & Adventure"),
        .init(title: "Romance", assetName: "SearchGenreRomance", movieGenre: "Romance", seriesGenre: nil),
        .init(title: "Animation", assetName: "SearchGenreAnimation", movieGenre: "Animation", seriesGenre: "Animation"),
        .init(title: "Fantasy", assetName: "SearchGenreFantasy", movieGenre: "Fantasy", seriesGenre: "Sci-Fi & Fantasy"),
        .init(title: "Crime", assetName: "SearchGenreCrime", movieGenre: "Crime", seriesGenre: "Crime"),
        .init(title: "Family", assetName: "SearchGenreFamily", movieGenre: "Family", seriesGenre: "Family"),
        .init(title: "Mystery", assetName: "SearchGenreMystery", movieGenre: "Mystery", seriesGenre: "Mystery"),
        .init(title: "Documentary", assetName: "SearchGenreDocumentary", movieGenre: "Documentary", seriesGenre: "Documentary"),
        .init(title: "Music", assetName: "SearchGenreMusic", movieGenre: "Music", seriesGenre: nil),
        .init(title: "History", assetName: "SearchGenreHistory", movieGenre: "History", seriesGenre: nil),
        .init(title: "War", assetName: "SearchGenreWar", movieGenre: "War", seriesGenre: "War & Politics"),
        .init(title: "Western", assetName: "SearchGenreWestern", movieGenre: "Western", seriesGenre: "Western")
    ]

    static let alphabetical = all.sorted {
        $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }

    struct EditorialStyle {
        let deep: Color
        let mid: Color
        let glow: Color
        let symbol: String
    }

    /// Bespoke cinema-graded 3-tone palette and sculpted SF Symbol per genre.
    var editorialStyle: EditorialStyle {
        switch title {
        case "Action":
            return .init(deep: Color(red: 0.16, green: 0.03, blue: 0.05),
                         mid: Color(red: 0.54, green: 0.11, blue: 0.10),
                         glow: Color(red: 1.00, green: 0.42, blue: 0.18),
                         symbol: "flame.fill")
        case "Adventure":
            return .init(deep: Color(red: 0.03, green: 0.12, blue: 0.11),
                         mid: Color(red: 0.06, green: 0.36, blue: 0.30),
                         glow: Color(red: 0.90, green: 0.71, blue: 0.30),
                         symbol: "safari.fill")
        case "Animation":
            return .init(deep: Color(red: 0.05, green: 0.07, blue: 0.20),
                         mid: Color(red: 0.18, green: 0.28, blue: 0.72),
                         glow: Color(red: 0.22, green: 0.85, blue: 1.00),
                         symbol: "sparkles")
        case "Comedy":
            return .init(deep: Color(red: 0.16, green: 0.09, blue: 0.02),
                         mid: Color(red: 0.66, green: 0.40, blue: 0.05),
                         glow: Color(red: 1.00, green: 0.82, blue: 0.28),
                         symbol: "theatermasks.fill")
        case "Crime":
            return .init(deep: Color(red: 0.06, green: 0.06, blue: 0.10),
                         mid: Color(red: 0.31, green: 0.11, blue: 0.18),
                         glow: Color(red: 0.89, green: 0.24, blue: 0.38),
                         symbol: "lock.shield.fill")
        case "Documentary":
            return .init(deep: Color(red: 0.03, green: 0.10, blue: 0.15),
                         mid: Color(red: 0.09, green: 0.33, blue: 0.48),
                         glow: Color(red: 0.34, green: 0.74, blue: 0.92),
                         symbol: "camera.aperture")
        case "Drama":
            return .init(deep: Color(red: 0.10, green: 0.04, blue: 0.15),
                         mid: Color(red: 0.36, green: 0.14, blue: 0.48),
                         glow: Color(red: 0.76, green: 0.49, blue: 1.00),
                         symbol: "film.fill")
        case "Family":
            return .init(deep: Color(red: 0.04, green: 0.13, blue: 0.17),
                         mid: Color(red: 0.12, green: 0.43, blue: 0.56),
                         glow: Color(red: 1.00, green: 0.66, blue: 0.42),
                         symbol: "sun.max.fill")
        case "Fantasy":
            return .init(deep: Color(red: 0.08, green: 0.04, blue: 0.16),
                         mid: Color(red: 0.31, green: 0.14, blue: 0.62),
                         glow: Color(red: 0.66, green: 0.49, blue: 1.00),
                         symbol: "wand.and.stars")
        case "History":
            return .init(deep: Color(red: 0.12, green: 0.08, blue: 0.04),
                         mid: Color(red: 0.43, green: 0.29, blue: 0.14),
                         glow: Color(red: 0.88, green: 0.69, blue: 0.42),
                         symbol: "hourglass")
        case "Horror":
            return .init(deep: Color(red: 0.08, green: 0.02, blue: 0.03),
                         mid: Color(red: 0.36, green: 0.05, blue: 0.09),
                         glow: Color(red: 0.86, green: 0.14, blue: 0.22),
                         symbol: "eye.fill")
        case "Music":
            return .init(deep: Color(red: 0.12, green: 0.03, blue: 0.11),
                         mid: Color(red: 0.55, green: 0.11, blue: 0.41),
                         glow: Color(red: 1.00, green: 0.31, blue: 0.64),
                         symbol: "music.note.list")
        case "Mystery":
            return .init(deep: Color(red: 0.03, green: 0.07, blue: 0.13),
                         mid: Color(red: 0.12, green: 0.22, blue: 0.42),
                         glow: Color(red: 0.49, green: 0.66, blue: 0.97),
                         symbol: "magnifyingglass")
        case "Romance":
            return .init(deep: Color(red: 0.15, green: 0.04, blue: 0.08),
                         mid: Color(red: 0.56, green: 0.14, blue: 0.30),
                         glow: Color(red: 1.00, green: 0.49, blue: 0.66),
                         symbol: "heart.fill")
        case "Sci-Fi":
            return .init(deep: Color(red: 0.02, green: 0.07, blue: 0.13),
                         mid: Color(red: 0.04, green: 0.32, blue: 0.44),
                         glow: Color(red: 0.16, green: 0.88, blue: 0.91),
                         symbol: "atom")
        case "Thriller":
            return .init(deep: Color(red: 0.04, green: 0.08, blue: 0.11),
                         mid: Color(red: 0.11, green: 0.27, blue: 0.34),
                         glow: Color(red: 0.37, green: 0.92, blue: 0.83),
                         symbol: "bolt.fill")
        case "War":
            return .init(deep: Color(red: 0.08, green: 0.09, blue: 0.06),
                         mid: Color(red: 0.27, green: 0.30, blue: 0.20),
                         glow: Color(red: 0.75, green: 0.65, blue: 0.42),
                         symbol: "star.circle.fill")
        case "Western":
            return .init(deep: Color(red: 0.15, green: 0.06, blue: 0.03),
                         mid: Color(red: 0.55, green: 0.23, blue: 0.10),
                         glow: Color(red: 0.95, green: 0.60, blue: 0.29),
                         symbol: "sun.horizon.fill")
        default:
            return .init(deep: Color(red: 0.08, green: 0.08, blue: 0.11),
                         mid: Color(red: 0.24, green: 0.24, blue: 0.32),
                         glow: Color.white.opacity(0.72),
                         symbol: "film.fill")
        }
    }
}

/// Loads and caches 3 real, deduplicated TMDB movie posters per genre so every
/// Search genre card displays authentic cinema artwork that reflects its genre.
@MainActor
@Observable
final class AppSearchGenreArtworkStore {
    static let shared = AppSearchGenreArtworkStore()

    /// The size a genre card's posters are made at, which is also the size
    /// they are made ahead at (`TabWarmup`).
    #if os(tvOS)
    static let posterDecodeWidth: CGFloat = 220
    #else
    static let posterDecodeWidth: CGFloat = 130
    #endif

    private(set) var postersByGenre: [String: [URL]] = [:]
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var lastLoadedAt: Date?

    private struct DiskCache: Codable {
        let savedAt: Date
        let posters: [String: [String]]
    }

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lineup-genre-posters-v1.json")
    }

    private static let cacheLifetime: TimeInterval = 12 * 60 * 60

    private init() {
        restoreFromDisk()
    }

    func posters(for genre: AppSearchGenre) -> [URL] {
        postersByGenre[genre.title] ?? []
    }

    func loadIfNeeded(using media: MediaLibrary) async {
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < Self.cacheLifetime,
           postersByGenre.count >= AppSearchGenre.all.count {
            return
        }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        guard let catalog = try? await media.tmdbBrowseGenres() else { return }
        let genres = AppSearchGenre.all

        // Fetch top popular movies for every genre with bounded concurrency (4 at a time).
        var rawByGenre: [String: [URL]] = [:]
        let batchSize = 4
        for start in stride(from: 0, to: genres.count, by: batchSize) {
            let batch = Array(genres[start..<min(start + batchSize, genres.count)])
            await withTaskGroup(of: (String, [URL]).self) { group in
                for genre in batch {
                    guard let genreID = genre.tmdbID(for: .movie, in: catalog.movies) else { continue }
                    group.addTask {
                        let page = try? await media.tmdbDiscover(genreID: genreID, kind: .movie, page: 1)
                        let urls = (page?.results ?? []).compactMap(\.officialPosterURL)
                        return (genre.title, urls)
                    }
                }
                for await (title, urls) in group {
                    if !urls.isEmpty { rawByGenre[title] = urls }
                }
            }
        }
        guard !rawByGenre.isEmpty else { return }

        // Assign 3 unique posters per genre (least-common genres first so niche
        // genres like Western/War/History always get their signature titles, and
        // no two cards duplicate the same movie poster).
        let orderedForAssignment = genres.sorted {
            (rawByGenre[$0.title]?.count ?? 0) < (rawByGenre[$1.title]?.count ?? 0)
        }
        var used: Set<URL> = []
        var assigned = postersByGenre
        for genre in orderedForAssignment {
            guard let candidates = rawByGenre[genre.title], !candidates.isEmpty else { continue }
            var picked: [URL] = []
            for url in candidates where !used.contains(url) {
                picked.append(url)
                used.insert(url)
                if picked.count == 3 { break }
            }
            if picked.count < 3 {
                for url in candidates where !picked.contains(url) {
                    picked.append(url)
                    if picked.count == 3 { break }
                }
            }
            if !picked.isEmpty {
                assigned[genre.title] = picked
            }
        }

        postersByGenre = assigned
        lastLoadedAt = Date()
        saveToDisk(assigned)
    }

    private func restoreFromDisk() {
        guard let url = Self.cacheURL,
              let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(DiskCache.self, from: data) else { return }
        var restored: [String: [URL]] = [:]
        for (key, strings) in cached.posters {
            let urls = strings.compactMap(URL.init(string:))
            if !urls.isEmpty { restored[key] = urls }
        }
        guard !restored.isEmpty else { return }
        postersByGenre = restored
        if Date().timeIntervalSince(cached.savedAt) < Self.cacheLifetime {
            lastLoadedAt = cached.savedAt
        }
    }

    private func saveToDisk(_ map: [String: [URL]]) {
        guard let url = Self.cacheURL else { return }
        let payload = DiskCache(
            savedAt: Date(),
            posters: map.mapValues { $0.map(\.absoluteString) }
        )
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

private struct AppSearchGenreGrid: View {
    @Environment(MediaLibrary.self) private var media
    @State private var artwork = AppSearchGenreArtworkStore.shared
    var showsHeader: Bool = true
    let select: (AppSearchGenre) -> Void
    #if os(tvOS)
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 24), count: 4)
    private let spacing: CGFloat = 24
    private let genres = AppSearchGenre.alphabetical
    #else
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    private let spacing: CGFloat = 12
    private let genres = AppSearchGenre.alphabetical
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            #if os(tvOS)
            HStack(spacing: 14) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .frame(width: 36, height: 36)
                    .background(LineupStyle.highlight.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("BROWSE BY GENRE")
                    .font(.inter(20, .heavy)).tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.92))
                Spacer()
            }
            .padding(.horizontal, AppSearchMetrics.inset)
            #else
            if showsHeader {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight)
                        .frame(width: 22, height: 22)
                        .background(LineupStyle.highlight.opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("BROWSE BY GENRE")
                        .font(.inter(12, .heavy)).tracking(0.7)
                        .foregroundStyle(Color.white.opacity(0.76))
                    Spacer()
                }
                .padding(.horizontal, AppSearchMetrics.inset)
            }
            #endif
            LazyVGrid(columns: columns, alignment: .center, spacing: spacing) {
                ForEach(genres) { genre in
                    let posters = artwork.posters(for: genre)
                    #if os(tvOS)
                    TVSelectable(drawsFocusChrome: false, action: { select(genre) }) {
                        AppSearchGenreCard(genre: genre, posters: posters)
                    }
                    .accessibilityLabel("Browse \(genre.title) movies and series")
                    #else
                    Button { select(genre) } label: {
                        AppSearchGenreCard(genre: genre, posters: posters)
                    }
                    .buttonStyle(MobileCardButtonStyle())
                    .accessibilityLabel("Browse \(genre.title) movies and series")
                    #endif
                }
            }
            .padding(.horizontal, AppSearchMetrics.inset)
        }
        #if os(tvOS)
        .padding(.top, 8)
        #endif
        .padding(.bottom, 24)
        .lineupFocusRegion()
        .task {
            await artwork.loadIfNeeded(using: media)
        }
    }
}

private struct AppSearchGenreCard: View {
    let genre: AppSearchGenre
    let posters: [URL]
    #if os(tvOS)
    @Environment(\.lineupTVSelectableFocused) private var focused
    private let titleSize: CGFloat = 28
    private let tagSize: CGFloat = 12
    private let inset: CGFloat = 24
    private let topInset: CGFloat = 18
    private let bottom: CGFloat = 20
    private let posterCorner: CGFloat = 10
    #else
    private let titleSize: CGFloat = 17.5
    private let tagSize: CGFloat = 9.5
    private let inset: CGFloat = 14
    private let topInset: CGFloat = 11
    private let bottom: CGFloat = 12
    private let posterCorner: CGFloat = 7
    #endif

    var body: some View {
        let style = genre.editorialStyle
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            let heroH = h * 0.90
            let heroW = heroH * (2.0 / 3.0)
            let sideH = h * 0.78
            let sideW = sideH * (2.0 / 3.0)

            ZStack(alignment: .bottomLeading) {
                // 1. Deep, refined cinema-tinted dark obsidian base
                LinearGradient(
                    stops: [
                        .init(color: style.deep, location: 0.0),
                        .init(color: style.mid.opacity(0.46), location: 0.65),
                        .init(color: style.mid.opacity(0.62), location: 1.0)
                    ],
                    startPoint: .bottomLeading,
                    endPoint: .topTrailing
                )

                // 2. Soft studio ambient glow behind the poster fan
                RadialGradient(
                    colors: [
                        style.glow.opacity(0.32),
                        style.mid.opacity(0.14),
                        .clear
                    ],
                    center: UnitPoint(x: 0.76, y: 0.35),
                    startRadius: 2,
                    endRadius: max(w, h) * 0.68
                )

                // 3. Real TMDB movie poster fan on the right half
                if !posters.isEmpty {
                    ZStack {
                        if posters.count >= 2 {
                            fanPoster(url: posters[1], width: sideW, height: sideH)
                                .rotationEffect(.degrees(-13))
                                .offset(x: -heroW * 0.44, y: h * 0.14)
                                .opacity(0.84)
                        }
                        if posters.count >= 3 {
                            fanPoster(url: posters[2], width: sideW, height: sideH)
                                .rotationEffect(.degrees(14))
                                .offset(x: heroW * 0.48, y: h * 0.16)
                                .opacity(0.88)
                        }
                        fanPoster(url: posters[0], width: heroW, height: heroH)
                            .rotationEffect(.degrees(2.5))
                            .offset(x: 0, y: h * 0.10)
                    }
                    .position(x: w * 0.76, y: h * 0.56)
                    .transition(.opacity)
                }

                // 4. Smooth left-to-right dark readability scrim so the genre
                //    title always pops cleanly over colorful movie posters
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.80), location: 0.0),
                        .init(color: Color.black.opacity(0.54), location: 0.42),
                        .init(color: Color.black.opacity(0.14), location: 0.74),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .bottomLeading,
                    endPoint: .topTrailing
                )

                // 5. Crisp editorial typography on the left
                VStack(alignment: .leading, spacing: 0) {
                    Text(genre.seriesGenre != nil ? "MOVIES · TV" : "MOVIES")
                        .font(.inter(tagSize, .bold))
                        .tracking(0.9)
                        .foregroundStyle(Color.white.opacity(0.56))
                        .padding(.top, topInset)

                    Spacer(minLength: 0)

                    Text(genre.title)
                        .font(.inter(titleSize, .bold))
                        .tracking(-0.2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .padding(.bottom, bottom)
                }
                .padding(.horizontal, inset)
                .frame(width: w, height: h, alignment: .leading)
            }
            .drawingGroup(opaque: true)
            .clipShape(shape)
            #if os(tvOS)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.08), .white.opacity(0.03)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.1
                )
            )
            .lineupFocusLayer(focused, in: shape, over: .artwork)
            #else
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.08), .white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
            #endif
            .contentShape(shape)
        }
        .aspectRatio(1.68, contentMode: .fit)
    }

    private func fanPoster(url: URL, width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: posterCorner, style: .continuous)
        return LineupArtView(url: url, width: AppSearchGenreArtworkStore.posterDecodeWidth) { image in
            if let image {
                image.resizable().scaledToFill()
            } else {
                Color.white.opacity(0.06)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.58), radius: 8, x: -2, y: 4)
    }
}

private struct AppSearchGenreBrowseView: View {
    @Environment(MediaLibrary.self) private var media
    let genre: AppSearchGenre

    @State private var selectedKind: TMDBCatalogMediaKind = .movie
    @State private var genreCatalog: TMDBCatalogGenres?
    @State private var items: [TMDBCatalogTitle] = []
    @State private var currentPage = 0
    @State private var totalPages = 0
    @State private var loading = true
    @State private var loadingMore = false
    @State private var error: String?
    @State private var pushed: MediaItem?
    @State private var openingID: String?
    @State private var unavailableTitle: String?
    @State private var showUnavailable = false
    @State private var requestingSeerr: SeerrTitleRoute?
    @State private var openTask: Task<Void, Never>?

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 240), spacing: 24, alignment: .top)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14, alignment: .top)]
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                mediaTypePicker
                content
            }
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        #if os(iOS)
        .background { LineupThemeBackdrop().ignoresSafeArea() }
        #else
        .background(LineupStyle.background.ignoresSafeArea())
        #endif
        .foregroundStyle(LineupStyle.text)
        #if !os(tvOS)
        .navigationTitle(genre.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(item: $pushed) { item in MediaBrowseDestination(item: item) }
        .task(id: selectedKind) { await loadFirstPage() }
        .lineupMessage("Not found in your sources", symbol: "magnifyingglass", isPresented: $showUnavailable,
            message: "\(unavailableTitle ?? "That title") is in TMDB’s catalog, but it was not found on your connected media servers or IPTV VOD.",
            onDismiss: { unavailableTitle = nil })
        .lineupSheet(item: $requestingSeerr) { route in
            NavigationStack { SeerrTitleView(id: route.id, kind: route.kind, initialTitle: route.title).environment(media) }
        }
        .onDisappear { openTask?.cancel() }
    }

    @ViewBuilder
    private var mediaTypePicker: some View {
        #if os(tvOS)
        HStack(spacing: 20) {
            Text(genre.title).font(.inter(34, .bold))
            Spacer(minLength: 24)
            ForEach([TMDBCatalogMediaKind.movie, .series], id: \.self) { kind in
                TVSelectable(scale: LineupStyle.controlLift, fillRadius: 28,
                             action: { selectedKind = kind }) {
                    Text(kind == .movie ? "Movies" : "Series")
                        .font(.inter(22, .semibold))
                        .foregroundStyle(selectedKind == kind ? LineupStyle.onHighlight : LineupStyle.text)
                        .padding(.horizontal, 30).frame(height: 56)
                        .background(selectedKind == kind ? LineupStyle.highlight : LineupStyle.surface, in: Capsule())
                }
            }
        }
        .padding(.horizontal, AppSearchMetrics.inset)
        .padding(.vertical, 16)
        .lineupFocusRegion()
        #else
        HStack(spacing: 8) {
            ForEach([TMDBCatalogMediaKind.movie, .series], id: \.self) { kind in
                let active = selectedKind == kind
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selectedKind = kind }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: kind == .movie ? "film.fill" : "tv.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.76))
                        Text(kind == .movie ? "Movies" : "Series")
                            .font(.inter(14, active ? .bold : .semibold))
                            .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(active ? LineupStyle.highlight.opacity(0.18) : Color(red: 0.095, green: 0.10, blue: 0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(active ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.09), lineWidth: active ? 1 : 0.8))
                }
                .buttonStyle(MobileCardButtonStyle())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, AppSearchMetrics.inset)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView("Loading \(genre.title) \(selectedKind == .movie ? "movies" : "series")…")
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        } else if let error {
            ContentUnavailableView("Couldn’t Load TMDB", systemImage: "film.stack",
                description: Text(error))
                .padding(.horizontal, AppSearchMetrics.inset)
        } else if tmdbGenreID == nil {
            ContentUnavailableView("No \(selectedKind == .movie ? "Movie" : "Series") Genre",
                systemImage: "rectangle.stack",
                description: Text("TMDB does not provide a matching \(selectedKind == .movie ? "movie" : "series") genre for \(genre.title)."))
                .padding(.horizontal, AppSearchMetrics.inset)
        } else if items.isEmpty {
            ContentUnavailableView("No Titles Found", systemImage: "film",
                description: Text("TMDB has no popular \(genre.title.lowercased()) \(selectedKind == .movie ? "movies" : "series") to show right now."))
                .padding(.horizontal, AppSearchMetrics.inset)
        } else {
            LazyVGrid(columns: columns, alignment: .center, spacing: 20) {
                ForEach(items) { title in
                    poster(title)
                        .onAppear {
                            if title.id == items.last?.id { loadNextPage() }
                        }
                }
            }
            .padding(.horizontal, AppSearchMetrics.inset)
            .lineupFocusRegion()
            if loadingMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12) }
        }
    }

    private var tmdbGenreID: Int? {
        guard let genreCatalog else { return nil }
        let available = selectedKind == .movie ? genreCatalog.movies : genreCatalog.series
        return genre.tmdbID(for: selectedKind, in: available)
    }

    private func loadFirstPage() async {
        loading = true
        loadingMore = false
        error = nil
        items = []
        currentPage = 0
        totalPages = 0
        let requestedKind = selectedKind
        do {
            let catalog = try await media.tmdbBrowseGenres()
            guard !Task.isCancelled, requestedKind == selectedKind else { return }
            genreCatalog = catalog
            let available = requestedKind == .movie ? catalog.movies : catalog.series
            guard let genreID = genre.tmdbID(for: requestedKind, in: available) else {
                loading = false
                return
            }
            let response = try await media.tmdbDiscover(genreID: genreID, kind: requestedKind, page: 1)
            guard !Task.isCancelled, requestedKind == selectedKind else { return }
            items = response.results.filter { $0.mediaItem(kind: requestedKind) != nil }
            currentPage = response.page
            totalPages = min(response.total_pages, 500)
            loading = false
        } catch {
            guard !Task.isCancelled, requestedKind == selectedKind else { return }
            self.error = media.metadataAvailable(.tmdb)
                ? "TMDB could not return this genre. Check your connection and try again."
                : "TMDB is not configured in this build."
            loading = false
        }
    }

    private func loadNextPage() {
        guard !loading, !loadingMore, currentPage > 0, currentPage < totalPages,
              let genreID = tmdbGenreID else { return }
        loadingMore = true
        let requestedKind = selectedKind
        let nextPage = currentPage + 1
        Task {
            defer { loadingMore = false }
            do {
                let response = try await media.tmdbDiscover(genreID: genreID, kind: requestedKind, page: nextPage)
                guard !Task.isCancelled, requestedKind == selectedKind else { return }
                var seen = Set(items.map(\.id))
                items += response.results.filter {
                    $0.mediaItem(kind: requestedKind) != nil && seen.insert($0.id).inserted
                }
                currentPage = response.page
                totalPages = min(response.total_pages, 500)
            } catch {
                // Keep already visible titles. The next scroll can retry.
            }
        }
    }

    @ViewBuilder
    private func poster(_ title: TMDBCatalogTitle) -> some View {
        if let item = title.mediaItem(kind: selectedKind) {
            #if os(tvOS)
            TVSelectable(drawsFocusChrome: false, action: { open(title) }) {
                posterContent(item)
            }
            .disabled(openingID != nil)
            .accessibilityLabel("\(item.name)\(item.productionYear.map { ", \($0)" } ?? "")")
            #else
            Button { open(title) } label: {
                posterContent(item)
            }
            .buttonStyle(.plain)
            .disabled(openingID != nil)
            .accessibilityLabel("\(item.name)\(item.productionYear.map { ", \($0)" } ?? "")")
            #endif
        }
    }

    private func posterContent(_ item: MediaItem) -> some View {
        #if os(tvOS)
        // MediaItemCard already renders the poster and title on tvOS; only add
        // a subtle year line underneath so titles are never duplicated.
        VStack(alignment: .center, spacing: 4) {
            MediaItemCard(item: item, shape: .poster)
                .overlay {
                    if openingID == item.id {
                        ProgressView().padding(11).background(.ultraThinMaterial, in: Circle())
                    }
                }
            if let year = item.productionYear {
                Text(String(year))
                    .font(.interDigits(17, .medium))
                    .foregroundStyle(LineupStyle.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .contentShape(Rectangle())
        #else
        // MediaItemCard already renders the poster, title, and year on iOS.
        MediaItemCard(item: item, shape: .poster)
            .overlay {
                if openingID == item.id {
                    ProgressView().padding(11).background(.ultraThinMaterial, in: Circle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        #endif
    }

    private func open(_ title: TMDBCatalogTitle) {
        guard let item = title.mediaItem(kind: selectedKind), openingID == nil else { return }
        openTask?.cancel()
        openTask = Task { @MainActor in
            openingID = item.id
            defer { openingID = nil; openTask = nil }

            let providerTitles = await media.searchProviderVOD(item.name)
            guard !Task.isCancelled else { return }
            if let match = providerTitles.first(where: { MediaTitleMatch.isSame(item, $0.item) })?.item {
                pushed = match
                return
            }
            let serverTitles = await media.searchServers(item.name)
            guard !Task.isCancelled else { return }
            if let match = serverTitles.groups.lazy.flatMap(\.items).first(where: { MediaTitleMatch.isSame(item, $0) }) {
                pushed = match
                return
            }
            unavailableTitle = item.name
            if media.seerr.isConnected {
                requestingSeerr = SeerrTitleRoute(id: title.id, kind: item.isSeries ? .tv : .movie, title: item.name)
            } else { showUnavailable = true }
        }
    }
}

#if os(tvOS)
private struct TVRecentSearchChipFace: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let term: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(focused ? Color.black.opacity(0.7) : Color.white.opacity(0.54))
            Text(term)
                .font(.inter(21, .semibold))
                .foregroundStyle(focused ? Color.black : Color.white.opacity(0.94))
                .lineLimit(1)
        }
        .padding(.horizontal, 22).frame(height: 52)
        .background(focused ? Color.white : LineupPanelStyle.fill, in: Capsule())
        .overlay(Capsule().strokeBorder(focused ? Color.clear : Color.white.opacity(0.11), lineWidth: 1))
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

/// A channel to play full screen from the Search tab, and the game it was
/// found for, so a game that loses its feed can move to another channel as
/// it would from the Live tab.
private struct AppSearchPlayback: Identifiable {
    let channel: XtreamStream
    let game: SportsGame?
    var id: String { "\(channel.streamID)|\(game?.id ?? "")" }
}
#endif

// MARK: - Pieces

/// A category chip: its name and how many it holds, or a spinner while the
/// servers are still being asked. The chosen one is white.
private struct AppSearchChip: View {
    let title: String
    let count: Int
    let waiting: Bool
    let active: Bool
    #if os(tvOS)
    @Environment(\.lineupTVSelectableFocused) private var focused
    #endif

    private typealias Metrics = AppSearchMetrics

    var body: some View {
        HStack(spacing: Metrics.chipCountGap) {
            Text(title)
                .font(.inter(Metrics.chipSize, .bold))
            if waiting {
                ProgressView().controlSize(.small)
                    .tint(active ? LineupStyle.onHighlight : LineupStyle.highlight)
            } else {
                Text("\(count)")
                    .font(.interDigits(Metrics.chipSize, .bold))
                    .opacity(0.55)
            }
        }
        // The app's chips, on the phone and the television alike: filled
        // with the accent when chosen, drawn in its outline otherwise.
        .foregroundStyle(active ? LineupStyle.onHighlight : LineupStyle.highlight)
        .padding(.horizontal, Metrics.chipPadding)
        .frame(height: Metrics.chipHeight)
        .background(Capsule().fill(active ? LineupStyle.highlight : Color.clear))
        .overlay(Capsule().strokeBorder(active ? Color.clear : LineupStyle.highlight, lineWidth: 1.5))
        #if os(tvOS)
        .lineupFocusLayer(focused, in: Capsule())
        #endif
        .animation(.easeOut(duration: 0.18), value: active)
    }
}

private struct AppSearchSeeAll: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("See All")
            Image(systemName: "chevron.right")
                .font(.system(size: AppSearchMetrics.headerSize - 4, weight: .heavy, design: .rounded))
                #if !os(tvOS)
                .foregroundStyle(LineupStyle.highlight)
                #endif
        }
        #if os(tvOS)
        .font(.inter(AppSearchMetrics.headerSize + 1, .semibold))
        .foregroundStyle(LineupStyle.text)
        .padding(.horizontal, AppSearchMetrics.seeAllPadding)
        .frame(height: AppSearchMetrics.seeAllHeight)
        .background(Capsule().fill(LineupStyle.surface))
        .overlay(Capsule().strokeBorder(LineupStyle.line, lineWidth: 1))
        #else
        .font(.inter(12, .bold))
        .foregroundStyle(Color.white.opacity(0.88))
        .textCase(nil)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7))
        .contentShape(Capsule())
        #endif
    }
}

/// Where in the app something is: the tab's own symbol, then the way there.
private struct AppSearchPlace: View {
    let place: AppSearchFormat.Place

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: place.symbol)
                .font(.system(size: AppSearchMetrics.placeSize - 1, weight: .semibold, design: .rounded))
            Text(place.path.joined(separator: " › "))
                .font(.inter(AppSearchMetrics.placeSize, .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(LineupStyle.secondary)
    }
}

/// A film or a show: its poster and title, as the Library draws it, and
/// under them where it is.
private struct AppSearchPosterCard: View {
    let item: MediaItem
    let place: AppSearchFormat.Place

    var body: some View {
        VStack(alignment: .leading, spacing: AppSearchMetrics.posterPlaceGap) {
            MediaItemCard(item: item, shape: item.isAudiobook ? .square : .poster)
            AppSearchPlace(place: place)
                #if os(tvOS)
                .frame(maxWidth: .infinity, alignment: .center)
                #endif
        }
    }
}

/// A game, a channel or a programme in the guide: its picture, what it is,
/// when, and where in the app it is -- with how many more times a programme
/// airs.
private struct AppSearchLiveRow: View {
    let hit: AppSearchHit

    private typealias Metrics = AppSearchMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous)
        HStack(alignment: .center, spacing: Metrics.rowInnerGap) {
            AppSearchLiveArt(hit: hit)
            VStack(alignment: .leading, spacing: Metrics.rowLineGap) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(AppSearchFormat.title(of: hit))
                        .font(.inter(Metrics.rowTitleSize, .bold))
                        .lineLimit(1)
                    if let badge = AppSearchFormat.badge(of: hit) {
                        AppSearchBadge(badge: badge)
                    }
                }
                if let detail = AppSearchFormat.detail(of: hit) {
                    Text(detail)
                        .font(.inter(Metrics.rowDetailSize, .medium))
                        .foregroundStyle(LineupStyle.text.opacity(0.78))
                        .lineLimit(1)
                }
                AppSearchPlace(place: AppSearchFormat.place(of: hit))
                if let providerName = hit.providerName {
                    #if os(tvOS)
                    HStack(spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .bold))
                        Text(providerName)
                            .font(.inter(15, .bold))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(Color.white.opacity(0.76))
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(Color.white.opacity(0.09), in: Capsule())
                    .padding(.top, 2)
                    #else
                    HStack(spacing: 4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(providerName)
                            .font(.inter(10, .bold))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(Color.white.opacity(0.68))
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .padding(.top, 1)
                    #endif
                } else if case .game = hit.kind {
                    Text("No matched provider feed yet").font(.inter(Metrics.rowDetailSize, .medium))
                        .foregroundStyle(LineupStyle.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .airing(_, _, let more, _) = hit.kind, more > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack")
                    Text("+\(more)").font(.interDigits(Metrics.rowDetailSize, .bold))
                }
                .font(.system(size: Metrics.rowDetailSize, weight: .semibold, design: .rounded))
                .foregroundStyle(LineupStyle.text.opacity(0.8))
                .padding(.horizontal, 14)
                .frame(height: Metrics.moreHeight)
                .background(Capsule().fill(LineupStyle.raised))
                .accessibilityLabel("\(more) more airings")
            }
        }
        .padding(Metrics.rowPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        .background(LineupPanelStyle.well, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        #else
        .background(Color.white.opacity(0.055), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.075), lineWidth: 0.8))
        #endif
        .foregroundStyle(LineupStyle.text)
        .accessibilityElement(children: .combine)
    }
}

/// A row's picture: the two teams' crests for a game, the channel's logo
/// otherwise, with how far through what is on now a bar along its foot.
private struct AppSearchLiveArt: View {
    let hit: AppSearchHit

    private typealias Metrics = AppSearchMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.artRadius, style: .continuous)
        ZStack {
            LinearGradient(colors: [LineupStyle.raised, LineupStyle.background],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch hit.kind {
            case .game(let game, _):
                HStack(spacing: Metrics.crestGap) {
                    crest(game.awayLogo)
                    crest(game.homeLogo)
                }
            case .channel(let channel, _, _), .airing(_, let channel, _, _):
                logo(channel)
            default:
                EmptyView()
            }
        }
        .frame(width: Metrics.artWidth, height: Metrics.artHeight)
        .overlay(alignment: .bottom) {
            if let fraction = AppSearchFormat.progress(of: hit) {
                LineupProgressBar(value: fraction, height: Metrics.progressHeight,
                                  track: .white.opacity(0.3))
                .padding(.horizontal, Metrics.progressInset)
                .padding(.bottom, Metrics.progressInset)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(LineupStyle.line, lineWidth: 1))
    }

    private func crest(_ address: String) -> some View {
        LineupArtView(url: LineupArt.resolvedURL(address), width: Metrics.crestSize) { image in
            if let image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: Metrics.crestSize / 2, design: .rounded))
                    .foregroundStyle(LineupStyle.secondary)
            }
        }
        .frame(width: Metrics.crestSize, height: Metrics.crestSize)
    }

    private func logo(_ channel: XtreamStream) -> some View {
        LineupArtView(url: LineupArt.resolvedURL(channel.streamIcon), width: Metrics.artWidth) { image in
            if let image {
                image.resizable().scaledToFit()
            } else {
                Text(AppSearchFormat.initials(channel.name))
                    .font(.inter(Metrics.rowTitleSize, .heavy))
                    .foregroundStyle(LineupStyle.secondary)
            }
        }
        .padding(Metrics.logoInset)
    }
}

/// NOW for a programme on now, LIVE for a game being played, the start for
/// one that is not.
private struct AppSearchBadge: View {
    let badge: AppSearchFormat.Badge

    var body: some View {
        #if os(tvOS)
        let isLiveNow = badge.live || badge.text == "NOW"
        HStack(spacing: 7) {
            if isLiveNow {
                Circle().fill(LineupStyle.liveDot).frame(width: 8, height: 8)
            }
            Text(badge.text)
                .font(.inter(AppSearchMetrics.badgeSize, .heavy)).tracking(1.1)
        }
        .foregroundStyle(isLiveNow ? LineupStyle.liveStatus : Color.white.opacity(0.86))
        .padding(.horizontal, 12)
        .frame(height: AppSearchMetrics.badgeHeight)
        .background(Capsule().fill(isLiveNow ? LineupStyle.liveDot.opacity(0.18) : Color.white.opacity(0.10)))
        .overlay(Capsule().strokeBorder(isLiveNow ? LineupStyle.liveDot.opacity(0.42) : Color.white.opacity(0.12), lineWidth: 1))
        .fixedSize()
        #else
        let isLiveNow = badge.live || badge.text == "NOW"
        HStack(spacing: 4) {
            if isLiveNow {
                MobileLiveDot()
            }
            Text(badge.text)
                .font(.inter(9.5, .heavy)).tracking(0.8)
        }
        .foregroundStyle(isLiveNow ? LineupStyle.liveStatus : Color.white.opacity(0.82))
        .padding(.horizontal, 8)
        .frame(height: 19)
        .background(Capsule().fill(isLiveNow ? LineupStyle.liveStatus.opacity(0.16) : Color.white.opacity(0.09)))
        .overlay(Capsule().strokeBorder(isLiveNow ? LineupStyle.liveStatus.opacity(0.35) : Color.white.opacity(0.10), lineWidth: 0.7))
        .fixedSize()
        #endif
    }
}

/// Before anything is typed: what this tab searches, and that each result
/// says where it is.
private struct AppSearchPrompt: View {
    let searching: Bool

    var body: some View {
        VStack(spacing: AppSearchMetrics.promptGap) {
            if searching {
                ProgressView().controlSize(.large)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: AppSearchMetrics.promptSymbol, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupStyle.secondary)
                Text("Search everything")
                    .font(.inter(AppSearchMetrics.promptTitle, .bold))
                Text("Movies and shows on your servers, live channels and games, the TV guide, and your provider’s VOD. Every result shows where it is in the app.")
                    .font(.inter(AppSearchMetrics.promptDetail))
                    .foregroundStyle(LineupStyle.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: AppSearchMetrics.promptWidth)
                #if os(tvOS)
                HStack(spacing: AppSearchMetrics.promptChipGap) {
                    ForEach(AppSearchCategory.allCases) { kind in
                        Label(kind.title, systemImage: kind.symbol)
                            .font(.inter(AppSearchMetrics.placeSize, .semibold))
                            .foregroundStyle(LineupStyle.secondary)
                    }
                }
                #endif
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, AppSearchMetrics.promptTop)
        .padding(.horizontal, AppSearchMetrics.inset)
    }
}

private struct AppSearchWaiting: View {
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            ProgressView()
            Text(text).font(.inter(AppSearchMetrics.rowDetailSize, .semibold))
                .foregroundStyle(LineupStyle.secondary)
        }
        .padding(.vertical, 8)
    }
}

private struct AppSearchEmpty: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppSearchMetrics.promptSymbol * 0.7, weight: .semibold, design: .rounded))
                .foregroundStyle(LineupStyle.secondary)
            Text(title).font(.inter(AppSearchMetrics.rowTitleSize, .bold))
                .multilineTextAlignment(.center)
            Text(detail).font(.inter(AppSearchMetrics.rowDetailSize))
                .foregroundStyle(LineupStyle.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: AppSearchMetrics.promptWidth)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, AppSearchMetrics.promptTop / 2)
        .padding(.horizontal, AppSearchMetrics.inset)
    }
}

// MARK: - Words

/// How a result is put into words: its title, what and when it is, and where
/// in the app it lives.
enum AppSearchFormat {
    /// Where something is: the tab's symbol, and the way there from it.
    struct Place {
        let symbol: String
        let path: [String]
    }

    struct Badge {
        let text: String
        let live: Bool
    }

    static func item(of hit: AppSearchHit) -> MediaItem? {
        switch hit.kind {
        case .title(let item, _), .vod(let item, _): item
        default: nil
        }
    }

    static func title(of hit: AppSearchHit) -> String {
        switch hit.kind {
        #if os(iOS)
        case .personalCollection(_, let name): name
        case .serverCollection(let item, _): item.name
        #endif
        case .title(let item, _), .vod(let item, _): item.name
        case .game(let game, _): matchup(game)
        case .channel(let channel, _, _): channel.name
        case .airing(let program, _, _, _): program.title
        }
    }

    static func matchup(_ game: SportsGame) -> String {
        if let event = game.eventName?.trimmingCharacters(in: .whitespacesAndNewlines), !event.isEmpty {
            return event
        }
        return game.matchupLine
    }

    static func badge(of hit: AppSearchHit, now: Date = Date()) -> Badge? {
        switch hit.kind {
        case .game(let game, _):
            if game.isLive {
                let score = game.awayScore.isEmpty || game.homeScore.isEmpty ? "" : " \(game.awayScore)–\(game.homeScore)"
                return Badge(text: "LIVE" + score, live: true)
            }
            return Badge(text: game.startLabel.uppercased(), live: false)
        case .airing(let program, _, _, _):
            return program.start <= now && now < program.end ? Badge(text: "NOW", live: false) : nil
        default:
            return nil
        }
    }

    /// What and when: the league and its channel for a game; what is on now
    /// for a channel; the channel and the time for a programme.
    static func detail(of hit: AppSearchHit, now: Date = Date()) -> String? {
        switch hit.kind {
        #if os(iOS)
        case .personalCollection, .serverCollection: return nil
        #endif
        case .game(let game, let channel):
            var parts = [game.league.shortName]
            if !game.isLive { parts.append(day(game.start) + " · " + game.start.formatted(date: .omitted, time: .shortened)) }
            parts.append(channel?.name ?? "No channel matched yet")
            return parts.joined(separator: " · ")
        case .channel(_, let current, _):
            guard let current else { return "No listing on now" }
            return "Now: " + current.title + " · until " + current.end.formatted(date: .omitted, time: .shortened)
        case .airing(let program, let channel, _, _):
            let times = program.start.formatted(date: .omitted, time: .shortened)
                + " – " + program.end.formatted(date: .omitted, time: .shortened)
            let live = program.start <= now && now < program.end
            return channel.name + " · " + (live ? times : day(program.start) + " · " + times)
        case .title(let item, _), .vod(let item, _):
            return item.productionYear.map(String.init)
        }
    }

    /// Where the result lives: the Library and the servers that have it; the
    /// Library's VOD shelves and the provider's category; the Guide and the
    /// channel's group or the channel; the Live tab and the league.
    static func place(of hit: AppSearchHit) -> Place {
        switch hit.kind {
        #if os(iOS)
        case .personalCollection: return Place(symbol: "folder", path: ["Library", "My Collections"])
        case .serverCollection(_, let server): return Place(symbol: "rectangle.stack", path: ["Library", server])
        #endif
        case .title(_, let servers):
            return Place(symbol: "play.square.stack", path: ["Library", servers.joined(separator: " · ")])
        case .vod(_, let group):
            return Place(symbol: "play.square.stack", path: ["Library", "VOD"] + (group.map { [$0] } ?? [])
                + (hit.providerName.map { [$0] } ?? []))
        case .game(let game, _):
            return Place(symbol: "play.rectangle", path: ["Sports", game.league.shortName])
        case .channel(_, _, let group):
            return Place(symbol: "list.bullet.rectangle", path: ["TV Guide"] + (group.map { [$0] } ?? []))
        case .airing(_, let channel, _, let group):
            return Place(symbol: "list.bullet.rectangle", path: ["TV Guide"] + (group.map { [$0] } ?? [channel.name]))
        }
    }

    /// How far through it is, for what is on now: a programme on now, a
    /// channel's current programme.
    static func progress(of hit: AppSearchHit, now: Date = Date()) -> Double? {
        let program: CurrentProgram?
        switch hit.kind {
        case .channel(_, let current, _): program = current
        case .airing(let airing, _, _, _): program = airing
        default: program = nil
        }
        guard let program, program.start <= now, now < program.end else { return nil }
        let length = program.end.timeIntervalSince(program.start)
        guard length > 0 else { return nil }
        return min(1, max(0, now.timeIntervalSince(program.start) / length))
    }

    /// "Today", "Tomorrow", or the day: "Thu, Oct 8".
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// A channel without a logo is drawn by the first letters of its name.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}

// MARK: - Sizes

private enum AppSearchMetrics {
    #if os(tvOS)
    static let inset: CGFloat = 80
    static let topInset: CGFloat = 24
    static let bottomInset: CGFloat = 80
    static let sectionGap: CGFloat = 54
    static let headerGap: CGFloat = 18
    static let headerSize: CGFloat = 22
    static let headerTracking: CGFloat = 0.6
    static let chipGap: CGFloat = 16
    static let chipSize: CGFloat = 22
    static let chipHeight: CGFloat = 56
    static let chipPadding: CGFloat = 26
    static let chipCountGap: CGFloat = 12
    static let chipLift: CGFloat = 12
    static let seeAllPadding: CGFloat = 18
    static let seeAllHeight: CGFloat = 40
    static let posterWidth: CGFloat = 220
    static let posterGap: CGFloat = 30
    static let posterPlaceGap: CGFloat = 4
    static let gridRowGap: CGFloat = 44
    static let shelfLift: CGFloat = 12
    static let placeSize: CGFloat = 16
    static let liveColumns = 2
    static let liveInAll = 6
    static let rowGap: CGFloat = 22
    static let rowInnerGap: CGFloat = 22
    static let rowLineGap: CGFloat = 6
    static let rowPadding: CGFloat = 16
    static let rowRadius: CGFloat = 20
    static let rowTitleSize: CGFloat = 25
    static let rowDetailSize: CGFloat = 19
    static let artWidth: CGFloat = 176
    static let artHeight: CGFloat = 99
    static let artRadius: CGFloat = 12
    static let logoInset: CGFloat = 16
    static let crestSize: CGFloat = 56
    static let crestGap: CGFloat = 14
    static let progressHeight: CGFloat = 5
    static let progressInset: CGFloat = 9
    static let badgeSize: CGFloat = 14
    static let badgeHeight: CGFloat = 26
    static let moreHeight: CGFloat = 42
    static let promptTop: CGFloat = 90
    static let promptGap: CGFloat = 18
    static let promptSymbol: CGFloat = 54
    static let promptTitle: CGFloat = 38
    static let promptDetail: CGFloat = 22
    static let promptWidth: CGFloat = 900
    static let promptChipGap: CGFloat = 34
    #else
    static let inset: CGFloat = LineupPanelStyle.inset
    static let topInset: CGFloat = 4
    static let bottomInset: CGFloat = 32
    static let sectionGap: CGFloat = LineupPanelStyle.gap
    static let headerGap: CGFloat = 16
    static let headerSize: CGFloat = 15
    static let headerTracking: CGFloat = 0.4
    static let chipGap: CGFloat = 10
    static let chipSize: CGFloat = 16
    static let chipHeight: CGFloat = 40
    static let chipPadding: CGFloat = 18
    static let chipCountGap: CGFloat = 8
    static let chipLift: CGFloat = 2
    static let seeAllPadding: CGFloat = 12
    static let seeAllHeight: CGFloat = 30
    static let posterWidth: CGFloat = 116
    static let posterGap: CGFloat = 12
    static let posterPlaceGap: CGFloat = 2
    static let gridRowGap: CGFloat = 20
    static let shelfLift: CGFloat = 2
    static let placeSize: CGFloat = 11
    static let liveColumns = 1
    static let liveInAll = 5
    static let rowGap: CGFloat = 10
    static let rowInnerGap: CGFloat = 12
    static let rowLineGap: CGFloat = 3
    static let rowPadding: CGFloat = 10
    static let rowRadius: CGFloat = 16
    static let rowTitleSize: CGFloat = 16
    static let rowDetailSize: CGFloat = 13
    static let artWidth: CGFloat = 96
    static let artHeight: CGFloat = 54
    static let artRadius: CGFloat = 8
    static let logoInset: CGFloat = 8
    static let crestSize: CGFloat = 30
    static let crestGap: CGFloat = 6
    static let progressHeight: CGFloat = 3
    static let progressInset: CGFloat = 5
    static let badgeSize: CGFloat = 10
    static let badgeHeight: CGFloat = 18
    static let moreHeight: CGFloat = 30
    static let promptTop: CGFloat = 60
    static let promptGap: CGFloat = 12
    static let promptSymbol: CGFloat = 38
    static let promptTitle: CGFloat = 24
    static let promptDetail: CGFloat = 15
    static let promptWidth: CGFloat = 340
    static let promptChipGap: CGFloat = 14
    #endif
}

/// A section of results as a panel, like the Library's shelves.
private struct AppSearchPanel: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        // Drawn behind, held in from the rows' own margin, so a focused
        // poster can still rise past the panel's edge.
        let shape = RoundedRectangle(cornerRadius: LineupPanelStyle.radius, style: .continuous)
        content
            .padding(.top, 28).padding(.bottom, 30)
            .background {
                shape
                    .fill(LineupPanelStyle.fill)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                    .padding(.horizontal, AppSearchMetrics.inset - LineupPanelStyle.inset)
            }
        #else
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.082, green: 0.086, blue: 0.105), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.075), lineWidth: 1))
            .padding(.horizontal, LineupPanelStyle.margin)
        #endif
    }
}

/// Bounded recent-search history persisted locally for quick one-tap recall.
enum AppSearchHistory {
    static let storageKey = "lineup.search.recentQueries.v1"
    static let limit = 8

    static func load(defaults: UserDefaults = .standard) -> [String] {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Array(saved.prefix(limit))
    }

    static func record(_ query: String, in existing: [String]) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return existing }
        let lower = trimmed.lowercased()
        let filtered = existing.filter { $0.lowercased() != lower }
        return Array(([trimmed] + filtered).prefix(limit))
    }

    static func save(_ terms: [String], defaults: UserDefaults = .standard) {
        if terms.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(Array(terms.prefix(limit))) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
