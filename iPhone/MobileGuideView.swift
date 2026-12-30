import SwiftUI
import UIKit

/// What the Guide lists. One at a time: favorites, recently watched, every
/// channel, or one category.
///
/// These were two switches and a category picker, and the switches narrowed
/// whatever category was picked, so Favorites with a category ticked showed
/// only the favorites in that category -- usually none -- and favorites
/// showed in full only with All channels ticked as well.
enum MobileGuideFilter: Hashable {
    case favorites
    case recents
    case all
    case category(String)
    /// One provider's favorites, recently watched or every channel, where
    /// channels from several are combined.
    case providerFavorites(UUID)
    case providerRecents(UUID)
    case providerAll(UUID)

    var providerID: UUID? {
        switch self {
        case .providerFavorites(let id), .providerRecents(let id), .providerAll(let id): id
        default: nil
        }
    }
    var isFavorites: Bool {
        if case .providerFavorites = self { return true }
        return self == .favorites
    }
    var isRecents: Bool {
        if case .providerRecents = self { return true }
        return self == .recents
    }

    var categoryID: String? {
        if case .category(let id) = self { return id }
        return nil
    }
}

/// A programme picked from the catch-up list, played once the list closes.
private struct PendingRecording {
    let stream: XtreamStream
    let programme: CatchUpProgramme
}

struct MobileGuideView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mobileUsesNativeTabBarLayout) private var usesNativeTabBarLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    /// On the unfolded Duo, the categories' header sits up in the band
    /// beside the clock, level with Sports'.
    @State private var topBand = false
    @State private var screenWidth: CGFloat = 0
    @AppStorage(MobileGuideViewMode.storageKey) private var guideViewModeValue = MobileGuideViewMode.defaultMode.rawValue
    @AppStorage(MobileGuideDefaultCategory.storageKey) private var defaultCategories = "{}"
    @AppStorage(MobileGuideCategoryVisibility.storageKey) private var hiddenCategories = "{}"
    @AppStorage("lineup.mobile.guide.combinedDefaultProvider.v1") private var defaultProviderValue = ""
    @State private var query = ""
    @State private var showsSearch = false
    /// The TV Guide's options, dropped from the bar's ellipsis.
    @State private var optionsOpen = false
    /// The tab opens on its list of categories; this is whether one of
    /// them -- or a search -- has been opened over it.
    @State private var showsChannels = false
    /// The saved category has been opened on this visit to the tab. Back
    /// from it reaches the list and stays there until the tab is left;
    /// opening it again whenever the list appeared locked the viewer in.
    @State private var openedDefaultThisVisit = false
    @FocusState private var searchFocused: Bool
    /// What the viewer picked; until they pick, `filter` decides.
    @State private var chosenFilter: MobileGuideFilter?
    @State private var window = MobileGuideWindow(now: .now)
    /// How far the grid is scrolled sideways. Held in an object of its own
    /// that only the pinned logo column and each programme's title read:
    /// as plain state it redrew this whole screen on every frame of a
    /// sideways scroll -- every row's listings sorted and laid out again --
    /// to move those few things.
    @State private var gridScroll = MobileGuideGridScroll()
    /// The hidden categories and what is left, worked out once per change
    /// rather than at each of their many mentions in a redraw.
    @State private var categoryMemo = MobileGuideCategoryMemo()
    @State private var countMemo = MobileGuideCountMemo()
    @State private var resetPosition = UUID()
    @StateObject private var playbackSlot = MobilePlaybackSlot()
    /// A new selection gets a new controller; see `MobilePlaybackSlot`.
    private var playback: MobilePlaybackController {
        get { playbackSlot.controller }
        nonmutating set { playbackSlot.controller = newValue }
    }
    @State private var selectedStream: XtreamStream?
    @State private var qualityTask: Task<Void, Never>?
    @State private var qualityRequest: UUID?
    @State private var expanded = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var reorderingFavorites = false
    @State private var managingCategories = false
    /// The channel before the one in the player, for Last Channel.
    @State private var previousChannel: XtreamStream?
    /// The channel just tuned to, named over the picture for a moment.
    @State private var channelBanner: MobileChannelBannerInfo?
    @State private var bannerTask: Task<Void, Never>?
    /// The game an alert sent the player to, which a further alert about it
    /// would be no news of.
    @State private var watchingGame: SportsGame?
    /// Two channels at once, full screen.
    @State private var multiview: MobileMultiviewSession?
    @State private var pickingMultiviewSecond = false
    /// The channel whose past programmes are listed, and the one picked from
    /// the list, played once the list has gone.
    @State private var catchUpChannel: XtreamStream?
    @State private var pendingRecording: PendingRecording?
    /// Lineup's own match for the game being picked for. Resolved once when the
    /// picker appears: `verifiedStream` revalidates against the guide, which is
    /// far too costly to run per row on every redraw.
    @State private var recommendedStreamID: Int?
    @ScaledMetric(relativeTo: .caption) private var rowHeight = 72.0
    @ScaledMetric(relativeTo: .caption2) private var providerInfoHeight = MobilePlayerLayout.inlineProviderHeight
    var game: SportsGame? = nil
    var isActive = true
    var onFullscreenChange: (Bool) -> Void = { _ in }
    let onPlay: (XtreamStream) -> Void
    private var cardHeight: CGFloat { rowHeight - 4 }

    /// The phone is on its side. Every iPhone has a compact height there and
    /// only there.
    private var sideways: Bool { verticalSizeClass == .compact }

    private var guideViewMode: MobileGuideViewMode { MobileGuideViewMode.restored(guideViewModeValue) }

    /// The player fills the screen when asked to, and whenever the phone is
    /// on its side -- worked out from the orientation, so it happens inside
    /// the rotation rather than a beat after it, and undoes itself upright.
    ///
    /// Only on this tab: a player kept for Picture in Picture while another
    /// tab is open must not take the screen from it when the phone turns.
    private var fillsScreen: Bool { isActive && selectedStream != nil && (expanded || sideways) }

    /// A provider's saved starting category, then the existing Favorites/All
    /// behavior. Manual choices last until the next entry to this tab.
    private var filter: MobileGuideFilter {
        if let chosenFilter, chosenFilter.categoryID.map({ !hiddenCategoryIDs.contains($0) }) ?? true { return chosenFilter }
        return MobileGuideDefaultCategory.initialFilter(for: defaultCategoryProfile, in: defaultCategories,
            categoryIDs: visibleCategories.map(\.id), hasFavorites: !library.favoriteStreamOrder.isEmpty,
            isGamePicker: game != nil)
    }

    private var hiddenCategoryIDs: Set<String> {
        guard game == nil else { return [] }
        return categoryVisibility.hidden
    }
    private var visibleCategories: [XtreamCategory] {
        guard game == nil else { return library.categories }
        return categoryVisibility.visible
    }
    /// Decoding the saved choices and asking every category for its provider
    /// is the same answer until the choices, the categories or the provider
    /// change, so it is kept until one does. The library is still read on
    /// every pass, which is what keeps this screen following it.
    private var categoryVisibility: MobileGuideCategoryMemo.Value {
        let categories = library.categories
        let store = ContentPreferencesStore.shared
        let key = MobileGuideCategoryMemo.Key(raw: hiddenCategories, library: ObjectIdentifier(library),
                                              profile: library.activeProfile?.id, categories: categories,
                                              contentRevision: store.revision)
        if let kept = categoryMemo.value(for: key) { return kept }
        var hidden = MobileGuideCategoryVisibility(hiddenCategories)
            .hiddenDisplayIDs(in: categories, source: { library.categorySource(for: $0) })
        for category in categories where store.matchesSmartHide(category.categoryName, for: .live) {
            hidden.insert(category.id)
        }
        let visible = store.arranged(categories.filter { !hidden.contains($0.id) }, kind: .live)
            .map { XtreamCategory(categoryID: $0.categoryID, categoryName: store.displayName(for: $0, kind: .live), sourceCategoryName: $0.sourceCategoryName) }
        let value = MobileGuideCategoryMemo.Value(hidden: hidden, visible: visible)
        categoryMemo.keep(value, for: key)
        return value
    }

    /// Per-category, per-provider, and total visible channel counts cached once
    /// per stream revision + hidden-categories set so scrolling never recounts.
    private var channelCounts: MobileGuideCountMemo.Value {
        let key = MobileGuideCountMemo.Key(library: ObjectIdentifier(library),
                                           revision: library.streamsRevision,
                                           hiddenRaw: hiddenCategories)
        if let kept = countMemo.value(for: key) { return kept }
        let hidden = hiddenCategoryIDs
        var byCategory: [String: Int] = [:]
        var byProvider: [String: Int] = [:]
        var total = 0
        for stream in library.streams {
            if let category = stream.categoryID {
                if hidden.contains(category) { continue }
                byCategory[category, default: 0] += 1
                if let split = category.firstIndex(of: "|") {
                    byProvider[String(category[..<split]), default: 0] += 1
                }
            }
            total += 1
        }
        let value = MobileGuideCountMemo.Value(byCategory: byCategory, byProvider: byProvider, total: total)
        countMemo.keep(value, for: key)
        return value
    }

    private var defaultCategoryProfile: UUID? {
        if library.providerRoot !== library, let id = UUID(uuidString: defaultProviderValue),
           library.isProviderEnabled(id) { return id }
        return library.activeProfile?.id
    }

    /// A search looks through every channel, whatever the Guide is showing.
    private var searching: Bool { !query.isEmpty }

    /// Settings › Playback › Multiple Versions: a channel's HD, FHD and 4K
    /// copies as one entry.
    @AppStorage(PlaybackSettingsStore.channelsGroupSimilarKey) private var groupSimilarChannels = true
    /// Settings › Playback › Multiple Versions: a channel with several
    /// versions starts the one that measures best.
    @AppStorage(PlaybackSettingsStore.channelsChooseAutomaticallyKey) private var chooseChannelsAutomatically = false
    @State private var loadedChannels: [XtreamStream] = []
    @State private var installedChannelRequest: ChannelRequest?
    private var channels: [XtreamStream] {
        let request = channelRequest
        guard let installed = installedChannelRequest, installed.library == request.library,
              installed.revision == request.revision, installed.query == request.query else { return [] }
        return loadedChannels
    }
    private struct ChannelRequest: Hashable {
        let library: ObjectIdentifier
        let revision: Int
        let active: Bool
        let query: GuideChannelList.Query
    }
    private var channelRequest: ChannelRequest {
        ChannelRequest(library: ObjectIdentifier(library), revision: library.streamsRevision,
            active: isActive && scenePhase == .active,
            query: .init(categoryID: searching ? nil : filter.categoryID,
                favoritesOnly: !searching && filter.isFavorites,
                recentsOnly: !searching && filter.isRecents, text: query,
                favorites: !searching && filter.isFavorites ? library.favoriteStreamOrder : [],
                recents: !searching && filter.isRecents ? library.recentStreamOrder : [],
                hiddenCategories: hiddenCategoryIDs, gamePicker: game != nil,
                recommendedID: recommendedStreamID,
                categoryPrefix: searching ? nil : filter.providerID.map { $0.uuidString + "|" },
                groupsSimilar: groupSimilarChannels))
    }
    private func updateChannels() async {
        let request = channelRequest
        guard request.active else { return }
        // A tab change should keep its rows/scroll position without sorting
        // the same catalog again. The active flag controls cancellation only.
        if let installed = installedChannelRequest,
           installed.library == request.library, installed.revision == request.revision,
           installed.query == request.query { return }
        let streams = library.streams
        let result = try? await GuideChannelList.load(streams, query: request.query)
        guard !Task.isCancelled, channelRequest == request, let result else { return }
        loadedChannels = result
        installedChannelRequest = request
    }
    private var title: String {
        if game != nil { return "Choose a channel" }
        if searching { return "Search" }
        switch filter {
        case .favorites, .providerFavorites: return "Favorites"
        case .recents, .providerRecents: return "Recent"
        case .all, .providerAll: return "TV Guide"
        case .category(let id): return library.categories.first { $0.id == id }?.categoryName ?? "TV Guide"
        }
    }

    var body: some View {
        NavigationStack {
            guideObservations
        }
        .mobileTabHome(.guide) {
            guard !fillsScreen else { return }
            showsChannels = false
            showsSearch = false
            optionsOpen = false
            managingCategories = false
            query = ""
        }
        .task(id: channelRequest) { await updateChannels() }
    }

    // Keep the view tree unchanged while giving Swift separate, bounded
    // expressions for layout, chrome, observations and presentations.
    private var guideViewport: some View {
        GeometryReader { viewport in
            let showsMetadata = viewport.size.height > 400
            let metadataHeight: CGFloat = showsMetadata ? 104 : 0
            let providerHeight: CGFloat = (library.activeProfile == nil || showsMetadata) ? 0 : providerInfoHeight
            let timelineHeight: CGFloat = playback.catchUpSource != nil && playback.error == nil
                ? MobilePlayerLayout.inlineTimelineHeight : 0
            // Width bounds the picture upright on a phone; on a wide screen
            // its share of the height does, and two thirds of it -- with the
            // header out of the way while it plays -- still leaves rows of
            // the guide beneath.
            let videoHeight = min(viewport.size.width * 9 / 16, max(80, viewport.size.height * 0.64 - metadataHeight - providerHeight))
            let fullHeight = MobilePlayerLayout.fullscreenHeight(containerHeight: viewport.size.height,
                                                                safeAreaTop: viewport.safeAreaInsets.top,
                                                                safeAreaBottom: viewport.safeAreaInsets.bottom)
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if selectedStream != nil && !pickingMultiviewSecond {
                        Color.clear.frame(height: videoHeight + providerHeight + metadataHeight + timelineHeight)
                    }
                    if let game {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(game.awayTeam) vs. \(game.homeTeam)").font(.inter(.subheadline, .bold))
                            Text("Select your preferred channel.")
                                .font(.inter(.caption)).foregroundStyle(.secondary)
                            Text(game.broadcast.isEmpty ? "Network unavailable" : game.broadcast)
                                .font(.inter(.caption2)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    if library.providerRoot.enabledProfiles.isEmpty {
                        LineupUnavailableView("No enabled providers", systemImage: "tv",
                            description: Text("Enable a service in Settings → IPTV."))
                    } else if channels.isEmpty && !library.streams.isEmpty && installedChannelRequest != channelRequest {
                        ProgressView("Loading channels…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if channels.isEmpty && filter.isFavorites && !searching {
                        LineupUnavailableView("No favorites", systemImage: "star",
                            description: Text("Touch and hold a channel to add it to your favorites. All Channels is back on the TV Guide's first page."))
                    } else if channels.isEmpty, game == nil, !library.categories.isEmpty, visibleCategories.isEmpty, filter == .all {
                        LineupUnavailableView(title: "Categories Hidden", symbol: "eye.slash",
                            description: Text("Choose which categories you want to see in TV Guide.")) {
                            Button("Manage Categories") { managingCategories = true }.lineupButtonStyle()
                        }
                    } else if channels.isEmpty {
                        LineupUnavailableView("No channels", systemImage: "tv",
                            description: Text("Try another category or search, or refresh your guide."))
                    } else if isActive && !fillsScreen {
                        TimelineView(.periodic(from: .now, by: 30)) { clock in
                            guide(now: clock.date)
                                .onChange(of: clock.date) { _, now in
                                    // Keep live in view while preserving deliberate future browsing.
                                    if gridScroll.x < 1 && window.isStale(at: now) {
                                        window = MobileGuideWindow(now: now)
                                    }
                                }
                        }
                    } else {
                        // TabView keeps the Guide mounted while another tab or
                        // full-screen player covers it. Preserve its rows and
                        // scroll state without waking and rebuilding the hidden grid.
                        guide(now: window.anchor)
                    }
                }
                .allowsHitTesting(!fillsScreen)
                .accessibilityHidden(fillsScreen)
                if let stream = selectedStream {
                    if pickingMultiviewSecond && !fillsScreen {
                        TimelineView(.periodic(from: .now, by: 15)) { clock in
                            let currentProgram = library.guidePrograms(for: stream).first {
                                $0.start <= clock.date && clock.date < $0.end
                            }
                            VStack {
                                Spacer(minLength: 0)
                                HStack {
                                    Spacer(minLength: 0)
                                    MobileLiveMultiviewMiniPlayer(
                                        controller: playback,
                                        stream: stream,
                                        program: currentProgram,
                                        onReturnToPlayer: {
                                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                                pickingMultiviewSecond = false
                                                setExpanded(true)
                                            }
                                        },
                                        onClose: {
                                            pickingMultiviewSecond = false
                                            closePlayer()
                                        }
                                    )
                                }
                            }
                            .padding(.trailing, 16)
                            .padding(.bottom, 16)
                        }
                        .id(ObjectIdentifier(playback))
                    } else {
                    TimelineView(.periodic(from: .now, by: 30)) { clock in
                        let programs = library.guidePrograms(for: stream)
                        let currentProgram = programs.first { $0.start <= clock.date && clock.date < $0.end }
                        let upcomingProgram = programs.filter { $0.start >= clock.date }.min { $0.start < $1.start }
                        MobileGuidePlayer(controller: playback, stream: stream,
                            program: currentProgram,
                            expanded: fillsScreen, showsMetadata: showsMetadata,
                            videoHeight: fillsScreen ? fullHeight : videoHeight,
                            screenInsets: viewport.safeAreaInsets,
                            providerName: library.providerName(for: stream),
                            onClose: closePlayer, onExpand: sideways ? nil : { setExpanded(!expanded) },
                            onRetry: { playback.start(urls: library.playbackURLs(for: stream), channelID: stream.id) },
                            // Up and down the list on screen, whatever it
                            // is showing: favorites, a category, a search.
                            onStepChannel: channelStepper(around: stream),
                            lastChannelName: lastChannel?.name,
                            onLastChannel: { if let last = lastChannel { tune(last) } },
                            channelBanner: channelBanner,
                            watchingGameID: watchingGame?.id,
                            onWatchGame: { watchGame($0) },
                            onSelectChannel: { tune($0) },
                            onStartMultiview: game == nil ? {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    setExpanded(false)
                                    pickingMultiviewSecond = true
                                }
                            } : nil,
                            nextProgram: upcomingProgram,
                            embedsProviderInMetadata: true)
                            .environment(library)
                            .frame(height: fillsScreen ? fullHeight : videoHeight + providerHeight + metadataHeight + timelineHeight, alignment: .top)
                            .background(LineupStyle.background)
                    }
                    // The player is the one thing that reaches past the
                    // chrome, so it claims the whole screen itself rather
                    // than waiting for the guide around it to get out of the
                    // way first. Its position and size stay identical
                    // whether or not the bars have finished hiding.
                    .ignoresSafeArea(fillsScreen ? .all : [], edges: .all)
                    .id(ObjectIdentifier(playback))
                    .modifier(MobileDismissGesture(
                        enabled: fillsScreen,
                        onBeginExit: { playback.freezePictureForExit() },
                        onDismiss: closePlayer))
                    }
                }
            }
        }
    }

    private var guideNavigation: some View {
        // The header and the search field are stacked above the guide rather
        // than laid over it. Laid over it, the list of channels scrolled up
        // underneath them, and List layout -- which kept clear only of a
        // system bar -- lost its first channel behind the header.
        VStack(spacing: 0) {
            // Out of the way while a channel plays above the guide: the
            // picture takes the room, and what is on and where it comes from
            // are under it already. Closing the picture brings it back.
            if game == nil && !fillsScreen && (selectedStream == nil || pickingMultiviewSecond) { guideHeader }
            if showsSearch && !fillsScreen { guideSearchField }
            guideViewport
                .overlay {
                    MobileDropdownLayer(isPresented: optionsOpen && !fillsScreen, title: "TV Guide",
                                        symbol: "list.bullet.rectangle", sections: optionsSections,
                                        alignment: .topTrailing, transitionAnchor: .topTrailing) {
                        setOptions(false)
                    }
                }
        }
            .background { MobileGuideBackdrop().ignoresSafeArea() }
            .navigationTitle(game == nil ? "" : title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if game != nil {
                    LineupToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.buttonStyle(LineupBarButtonStyle()) }
                    LineupToolbarItem(placement: .primaryAction) {
                        MobileDropdownButton(isOpen: optionsOpen, label: "TV Guide options") {
                            setOptions(!optionsOpen)
                        }
                    }
                }
            }
            .toolbar(fillsScreen || game == nil ? .hidden : .visible, for: .navigationBar)
            .toolbar(fillsScreen || !usesNativeTabBarLayout ? .hidden : .visible, for: .tabBar)
            .statusBarHidden(fillsScreen)
            .persistentSystemOverlays(fillsScreen ? .hidden : .automatic)
    }

    private var guideSearchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search channels", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    if MobileGuideSearchPolicy.shouldCloseAfterSubmission(query) {
                        closeSearch()
                    } else {
                        searchFocused = false
                    }
                }
                .task { searchFocused = true }
            Button {
                if query.isEmpty {
                    closeSearch()
                } else {
                    query = ""
                    searchFocused = true
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(query.isEmpty ? "Close search" : "Clear search")
        }
        .padding(.leading, 14).padding(.trailing, 4)
        .frame(minHeight: 44)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: LineupStyle.compactRadius, style: .continuous))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(LineupStyle.background)
    }

    /// Over a category's guide, in place of a bar: back to the categories,
    /// the category's name, quick search, and the guide's options.
    private var guideHeader: some View {
        let subtitle: String? = {
            guard !showsSearch else { return nil }
            let countText = channels.isEmpty ? nil : "\(channels.count) \(channels.count == 1 ? "CHANNEL" : "CHANNELS")"
            if let provider = filterProviderName, let countText {
                return "\(provider.uppercased()) · \(countText)"
            }
            return filterProviderName?.uppercased() ?? countText
        }()
        return HStack(spacing: 12) {
            Button { showsChannels = false } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupPresentationStyle.text)
                    .frame(width: 36, height: 36)
                    .background(LineupPresentationStyle.card, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Categories")
            .accessibilityHint("Goes back to the list of categories")
            VStack(alignment: .leading, spacing: 1) {
                Text(showsSearch ? "Search" : filterTitle)
                    .font(.inter(19, .heavy))
                    .foregroundStyle(LineupStyle.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle {
                    Text(subtitle)
                        .font(.inter(10, .bold)).tracking(0.6)
                        .foregroundStyle(LineupPresentationStyle.secondary.opacity(0.84))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button {
                    if showsSearch {
                        closeSearch()
                    } else {
                        optionsOpen = false
                        showsSearch = true
                    }
                } label: {
                    Image(systemName: showsSearch ? "xmark" : "magnifyingglass")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .frame(width: 36, height: 36)
                        .background(LineupPresentationStyle.card, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsSearch ? "Close search" : "Search channels")
                MobileDropdownButton(isOpen: optionsOpen, label: "TV Guide options") {
                    setOptions(!optionsOpen)
                }
            }
        }
        .padding(.horizontal, 16)
        // With the tabs at the side the clock moves there too, leaving no
        // top margin of its own: the same gap the categories list and
        // Settings keep, which also holds the round buttons clear of the
        // screen's rounded corners. Elsewhere it sits under the clock.
        .padding(.top, verticalBars ? MobileSettingsClearHeader.sideTabsTopGap : 8)
        .padding(.bottom, 6)
        .frame(minHeight: 48)
        .background { MobileGuideBackdrop() }
    }

    /// Picking a channel for a game goes straight to the channels. The tab
    /// itself starts on its categories, each opening its own guide.
    @ViewBuilder
    private var guideRoot: some View {
        if game != nil {
            guidePresentations
        } else {
            categoryPage
                .navigationDestination(isPresented: $showsChannels) { guidePresentations }
        }
    }

    private var categoryPage: some View {
        let counts = channelCounts
        let favCount = library.favoriteStreamOrder.reduce(0) { total, id in
            total + (library.stream(withID: id) != nil ? 1 : 0)
        }
        return MobileGuideCategoryList(
            categories: visibleCategories,
            hasFavorites: !library.favoriteStreamOrder.isEmpty,
            hasRecents: !library.recentStreams.isEmpty,
            favoritesCount: favCount,
            recentsCount: library.recentStreams.count,
            totalChannelsCount: counts.total,
            categoryCounts: counts.byCategory,
            defaultCategoryID: savedDefaultFilter?.categoryID,
            allowsDefault: { library.categorySource(for: $0.id).profileID != nil },
            open: openChannels,
            setDefault: setDefaultCategory,
            hide: { setCategory($0.id, hidden: true) },
            manageCategories: { managingCategories = true },
            viewModeTitle: guideViewMode.title,
            viewModeSymbol: guideViewMode.symbol,
            showMasthead: !topBand,
            isRefreshing: library.channelsAreSyncing,
            search: {
                showsSearch = true
                showsChannels = true
            },
            changeViewMode: {
                let modes = MobileGuideViewMode.allCases
                let next = modes[((modes.firstIndex(of: guideViewMode) ?? 0) + 1) % modes.count]
                guideViewModeValue = next.rawValue
            },
            refresh: { Task { await library.reload() } },
            providers: categoryProviders)
            .navigationTitle("TV Guide")
            // No bar above the categories, as on Settings: the list starts
            // under the clock, and its options are rows at its foot.
            .modifier(MobileSettingsClearHeader())
            // On the unfolded Duo: a header up in the band beside the clock,
            // as Sports has, with search and the options to hand.
            .safeAreaInset(edge: .top, spacing: 0) {
                if topBand { categoriesHeader }
            }
            .ignoresSafeArea(.container, edges: topBand ? .top : [])
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                screenWidth = size.width
                topBand = MobileTopBand.isOpen(size, verticalBars: verticalBars)
            }
            .overlay {
                MobileDropdownLayer(isPresented: optionsOpen && !showsChannels && topBand, title: "TV Guide",
                                    symbol: "list.bullet.rectangle", sections: optionsSections,
                                    alignment: .topTrailing, transitionAnchor: .topTrailing) {
                    setOptions(false)
                }
            }
            .toolbar(usesNativeTabBarLayout ? .visible : .hidden, for: .tabBar)
            // Shown from whichever page is on screen; see `guidePresentations`.
            .lineupSheet(isPresented: Binding(get: { managingCategories && !showsChannels },
                                              set: { managingCategories = $0 })) {
                MobileGuideCategoryVisibilityView().environment(library).preferredColorScheme(.dark)
            }
    }

    /// The categories' header in the Duo's top band: the page's name, set as
    /// Sports sets its own, and round search and options buttons, all clear
    /// of the clock's corner.
    private var categoriesHeader: some View {
        HStack(alignment: .center) {
            Text("\(channelCounts.total.formatted()) CHANNELS")
                .font(.inter(11, .bold)).tracking(0.6).lineLimit(1)
                .foregroundStyle(LineupStyle.secondary.opacity(0.76))
            Spacer()
            HStack(spacing: 8) {
                Button {
                    showsSearch = true
                    showsChannels = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .frame(width: 36, height: 36)
                        .background(LineupPresentationStyle.card, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search channels")
                MobileTVRemoteButton()
                MobileDropdownButton(isOpen: optionsOpen, label: "TV Guide options") {
                    setOptions(!optionsOpen)
                }
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16 + MobileTopBand.clockCorner(screenWidth))
        .padding(.bottom, 12)
        .frame(height: 62, alignment: .bottom)
    }

    /// The categories under the provider each came from, when channels from
    /// more than one are combined; empty with one, where they need no
    /// grouping.
    private var categoryProviders: [MobileGuideCategoryList.Provider] {
        var byProvider: [UUID: [XtreamCategory]] = [:]
        for category in visibleCategories {
            guard let id = library.categorySource(for: category.id).profileID else { continue }
            byProvider[id, default: []].append(category)
        }
        guard byProvider.count > 1 else { return [] }
        // A channel's provider is in its category's ID; favorites and
        // recents are counted per provider for their rows.
        func provider(of streamID: Int) -> String? {
            guard let category = library.stream(withID: streamID)?.categoryID,
                  let split = category.firstIndex(of: "|") else { return nil }
            return String(category[..<split])
        }
        var favoriteCounts: [String: Int] = [:]
        for id in library.favoriteStreamOrder {
            if let key = provider(of: id) { favoriteCounts[key, default: 0] += 1 }
        }
        var recentCounts: [String: Int] = [:]
        for id in library.recentStreamOrder {
            if let key = provider(of: id) { recentCounts[key, default: 0] += 1 }
        }
        let counts = channelCounts.byProvider
        return library.providerRoot.enabledProfiles.compactMap { profile in
            byProvider[profile.id].map {
                let key = profile.id.uuidString
                let favs = favoriteCounts[key] ?? 0
                let recs = recentCounts[key] ?? 0
                return .init(id: profile.id, name: profile.name, categories: $0,
                             hasFavorites: favs > 0,
                             hasRecents: recs > 0,
                             favoritesCount: favs,
                             recentsCount: recs,
                             channelCount: counts[key] ?? 0)
            }
        }
    }

    /// A category by its own name, not "Provider · Name", with the provider
    /// beside it when channels from more than one are combined.
    private var filterProviderName: String? {
        let profileID: UUID?
        if let provider = filter.providerID {
            profileID = provider
        } else if case .category(let id) = filter, !categoryProviders.isEmpty {
            profileID = library.categorySource(for: id).profileID
        } else {
            profileID = nil
        }
        guard let profileID else { return nil }
        return library.providerRoot.enabledProfiles.first { $0.id == profileID }?.name
    }

    /// The category the tab opens on, when one is saved and still listed.
    private var savedDefaultFilter: MobileGuideFilter? {
        guard game == nil else { return nil }
        let saved = MobileGuideDefaultCategory.initialFilter(for: defaultCategoryProfile, in: defaultCategories,
            categoryIDs: visibleCategories.map(\.id), hasFavorites: false)
        return saved.categoryID == nil ? nil : saved
    }

    private func openChannels(_ filter: MobileGuideFilter) {
        optionsOpen = false
        chosenFilter = filter
        guard showsChannels else { showsChannels = true; return }
        // Already marked open though the list is what's showing: reset it,
        // then open, so the tap always lands.
        showsChannels = false
        DispatchQueue.main.async { showsChannels = true }
    }

    private func setDefaultCategory(_ category: XtreamCategory, _ on: Bool) {
        let source = library.categorySource(for: category.id)
        guard let profileID = source.profileID, library.isProviderEnabled(profileID),
              library.categories.contains(where: { $0.id == category.id }) else { return }
        defaultCategories = MobileGuideDefaultCategory.setting(on ? source.categoryID : nil, for: profileID, in: defaultCategories)
        defaultProviderValue = on ? profileID.uuidString : ""
    }

    /// Back on the categories: the guide that was open, its player and its
    /// search go with it, unless the picture is out in Picture in Picture.
    private func leaveChannels() {
        closeSearch()
        optionsOpen = false
        if !playback.pictureInPictureActive { closePlayer() }
    }

    private var guideObservations: some View {
        guideRoot
            .onChange(of: showsChannels) { _, shown in
                if !shown && game == nil { leaveChannels() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, qualityRequest != nil { cancelQualityCheck(); closePlayer() }
                if phase == .active { returnToNow() }
                // Backgrounding no longer stops the stream; MobileBackgroundPolicy
                // decides whether this transition touches playback at all.
                if selectedStream != nil { playback.handleScenePhase(active: phase == .active) }
            }
            .onChange(of: playback.isPlaying) { _, playing in
                // Genuinely playing, not merely selected.
                if playing, let stream = selectedStream { library.recordRecentChannel(stream) }
            }
            .onChange(of: selectedStream?.id) { _, id in
                // Its menu goes with the header it hangs from.
                if id != nil && game == nil { optionsOpen = false }
            }
            .onChange(of: fillsScreen) { _, value in
                if value { searchFocused = false; optionsOpen = false }
                onFullscreenChange(value)
            }
            .onChange(of: sideways) { _, value in
                // Full screen by hand, then turned on its side, comes back
                // upright as the guide's own player, not as full screen.
                if value { expanded = false }
            }
            .onChange(of: guideViewModeValue) { _, _ in resetGuideScrollPosition() }
            .onChange(of: filter) { _, _ in resetGuideScrollPosition() }
            .onChange(of: query) { _, _ in resetGuideScrollPosition() }
            // Adding, removing or moving a favorite keeps the list where it is.
            // Only the Recents list reorders itself under a new play.
            .onChange(of: library.recentStreamOrder) { _, _ in
                if filter.isRecents { resetGuideScrollPosition() }
            }
            .onChange(of: library.streamsRevision) { _, _ in guideStreamsChanged() }
            .onChange(of: enabledProviderIDs) { _, _ in closeRetiredProvider() }
            .onChange(of: isActive) { _, active in
                if !active { cancelQualityCheck() }
                // Leaving the Guide tab still tears the player down — except
                // while the PiP window is showing this stream, which the viewer
                // asked to keep watching.
                if !active {
                    closeSearch()
                    optionsOpen = false
                    openedDefaultThisVisit = false
                    if !playback.pictureInPictureActive { closePlayer() }
                } else {
                    restoreDefaultCategoryOnEntry()
                    returnToNow()
                }
            }
            .onAppear(perform: guideDidAppear)
            .onChange(of: hiddenCategories) { _, _ in
                if let category = chosenFilter?.categoryID, hiddenCategoryIDs.contains(category) { chosenFilter = nil }
                resetPosition = UUID()
            }
            // Something else began playing -- a film from the Library, a game
            // in Sports -- and stopped this channel: put its player away.
            .onReceive(NotificationCenter.default.publisher(for: MobilePlaybackController.stoppedForAnother)) { note in
                if (note.object as AnyObject?) === playback { closePlayer() }
            }
    }

    /// The guide's own presentations, on the guide page itself: under the
    /// category list they would be off screen while a category is open.
    private var guidePresentations: some View {
        guideNavigation
            .overlay(alignment: .top) {
                if qualityRequest != nil { LiveQualityProgress { cancelQualityCheck(); closePlayer() } }
            }
            .onDisappear { cancelQualityCheck() }
            // Played once the list has gone, so the player doesn't open
            // under a sheet that is still closing.
            .lineupFullScreenCover(item: $catchUpChannel, onDismiss: {
                guard let pending = pendingRecording else { return }
                pendingRecording = nil
                openRecording(pending.stream, programme: pending.programme)
            }) { stream in
                MobileCatchUpSheet(stream: stream) { programme in
                    pendingRecording = PendingRecording(stream: stream, programme: programme)
                    catchUpChannel = nil
                }
                .environment(library)
                .tint(LineupStyle.highlight)
                .preferredColorScheme(.dark)
            }
            .lineupFullScreenCover(item: $multiview) { session in
                MobileMultiviewView(session: session).environment(library)
            }
            .lineupSheet(isPresented: $reorderingFavorites) {
                FavoritesOrderView()
                    .environment(library)
                    .tint(LineupStyle.highlight)
                    .preferredColorScheme(.dark)
            }
            .lineupSheet(isPresented: Binding(get: { managingCategories && (game != nil || showsChannels) },
                                              set: { managingCategories = $0 })) {
                MobileGuideCategoryVisibilityView().environment(library).preferredColorScheme(.dark)
            }
    }

    private var enabledProviderIDs: [UUID] { library.providerRoot.enabledProfiles.map(\.id) }

    private func guideDidAppear() {
        // The categories are on screen, so no guide is open over them,
        // whatever the flag says. The tab's own button can return the stack
        // to its first page from UIKit, which leaves the flag set; a row
        // tapped after that set it to what it already was, and nothing
        // opened.
        if game == nil && showsChannels { showsChannels = false }
        returnToNow()
        openDefaultCategoryOnce()
        guard let game = game else { return }
        let recommended: XtreamStream? = library.verifiedStream(for: game)
        recommendedStreamID = recommended?.streamID
    }

    private func guideStreamsChanged() {
        if let stream = selectedStream, library.stream(withID: stream.id) == nil { closePlayer() }
        if let id = chosenFilter?.categoryID, !library.categories.contains(where: { $0.id == id }) { chosenFilter = nil }
        resetGuideScrollPosition()
    }

    private func closeRetiredProvider() {
        guard let stream = selectedStream else { return }
        let source = library.playbackSource(for: stream)
        let enabled: Bool = source.library.activeProfile.map { library.providerRoot.isProviderEnabled($0.id) } ?? false
        if library.stream(withID: stream.id) == nil || !enabled { closePlayer() }
    }

    /// One of the Guide's choices, ticked when it is the one shown. Picking
    /// it replaces whatever was ticked; picking the ticked one again keeps it.
    /// Touch and hold on a channel: its place in the favorites, and for a
    /// channel the provider records, what is on now from its start and what
    /// it showed before.
    private func channelMenuItems(_ stream: XtreamStream) -> [MobileMenuItem] {
        var items: [MobileMenuItem] = []
        if library.isFavorite(stream) {
            if filter == .favorites && !searching {
                items.append(MobileMenuItem("Move Up", symbol: "arrow.up",
                                            isEnabled: library.canMoveFavorite(stream, offset: -1)) {
                    library.moveFavorite(stream, offset: -1)
                })
                items.append(MobileMenuItem("Move Down", symbol: "arrow.down",
                                            isEnabled: library.canMoveFavorite(stream, offset: 1)) {
                    library.moveFavorite(stream, offset: 1)
                })
            }
            items.append(MobileMenuItem("Reorder Favorites", symbol: "arrow.up.arrow.down") {
                reorderingFavorites = true
            })
            items.append(MobileMenuItem("Remove Favorite", symbol: "star.slash", isDestructive: true) {
                library.removeFavorite(stream)
            })
        } else {
            items.append(MobileMenuItem("Add Favorite", symbol: "star") {
                if chosenFilter == nil { chosenFilter = filter }
                library.addFavorite(stream)
            })
        }
        if game == nil {
            if let category = stream.categoryID {
                let hidden = hiddenCategoryIDs.contains(category)
                items.append(MobileMenuItem(hidden ? "Show This Category" : "Hide This Category", symbol: hidden ? "eye" : "eye.slash") {
                    setCategory(category, hidden: !hidden)
                })
            }
            items.append(MobileMenuItem("Manage Categories", symbol: "list.bullet") { managingCategories = true })
        }
        // Beside the channel already playing, rather than instead of it.
        if let current = selectedStream, current.id != stream.id, game == nil {
            items.append(MobileMenuItem("Watch Side by Side", symbol: "rectangle.split.2x1") {
                let tiles = [MobileMultiviewSession.Tile(stream: current, game: watchingGame),
                             MobileMultiviewSession.Tile(stream: stream, game: nil)]
                // Its connection goes before multiview opens two of its own.
                closePlayer()
                multiview = MobileMultiviewSession(tiles: tiles)
            })
        }
        if stream.hasCatchUp && game == nil {
            items.append(MobileMenuItem("Start Over", symbol: "backward.end") {
                openRecording(stream, programme: nil)
            })
            items.append(MobileMenuItem("Catch Up", symbol: "clock.arrow.circlepath") { catchUpChannel = stream })
        }
        return items
    }

    private func setOptions(_ open: Bool) {
        guard optionsOpen != open else { return }
        if open {
            if showsSearch && query.isEmpty { closeSearch() }
            else { searchFocused = false }
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86)) {
            optionsOpen = open
        }
    }

    private var filterTitle: String {
        switch filter {
        case .favorites, .providerFavorites: "Favorites"
        case .recents, .providerRecents: "Recently Watched"
        case .all, .providerAll: "All Channels"
        case .category(let id):
            library.categories.first { $0.id == id }.map { $0.sourceCategoryName ?? $0.categoryName } ?? "TV Guide"
        }
    }

    private var filterSections: [MobileMenuSection] {
        let currentFilter = filter
        let categories = visibleCategories.map { category in
            let source = library.categorySource(for: category.id)
            let defaultID = MobileGuideDefaultCategory.categoryID(for: source.profileID, in: defaultCategories)
            var item = MobileGuideCategoryMenu.item(for: category, isSelected: currentFilter == .category(category.id),
                isDefault: defaultID == source.categoryID, allowsDefault: game == nil && source.profileID != nil, select: {
                chosenFilter = .category(category.id)
            }, changeDefault: { categoryID in
                guard let profileID = source.profileID, library.isProviderEnabled(profileID), game == nil,
                      library.categories.contains(where: { $0.id == category.id }) else { return }
                defaultCategories = MobileGuideDefaultCategory.setting(categoryID == nil ? nil : source.categoryID, for: profileID, in: defaultCategories)
                defaultProviderValue = categoryID == nil ? "" : profileID.uuidString
                chosenFilter = nil
            })
            if game == nil {
                item.holdItems.append(MobileMenuItem("Hide Category", symbol: "eye.slash") { setCategory(category.id, hidden: true) })
            }
            return item
        }
        let inCategory: Bool = { if case .category = currentFilter { return true } else { return false } }()
        return [
            MobileMenuSection(id: "channels", items: [
                MobileMenuItem("Favorites", symbol: "star", isSelected: filter == .favorites) {
                    chosenFilter = .favorites
                },
                MobileMenuItem("Recently Watched", symbol: "clock.arrow.circlepath",
                               isSelected: filter == .recents,
                               isEnabled: !library.recentStreams.isEmpty) {
                    chosenFilter = .recents
                },
                MobileMenuItem("All Channels", symbol: "tv", isSelected: filter == .all) {
                    chosenFilter = .all
                },
                MobileMenuItem("Categories", symbol: "square.stack", isSelected: inCategory,
                               isEnabled: !categories.isEmpty,
                               children: [MobileMenuSection(id: "categories", items: categories)])
            ])
        ]
    }

    private func restoreDefaultCategoryOnEntry() {
        chosenFilter = MobileGuideDefaultCategory.selectionOnEntry(chosenFilter,
            for: defaultCategoryProfile, in: defaultCategories, isGamePicker: game != nil)
        openDefaultCategoryOnce()
    }

    /// A category saved to open on is opened over the list, so Back still
    /// leads to every other category -- once a visit to the tab, not every
    /// time the list comes back into view, which is what Back does.
    private func openDefaultCategoryOnce() {
        guard !openedDefaultThisVisit else { return }
        openedDefaultThisVisit = true
        if savedDefaultFilter != nil, !showsChannels { showsChannels = true }
    }

    private func setCategory(_ category: String, hidden: Bool) {
        let source = library.categorySource(for: category)
        if let raw = MobileGuideCategoryVisibility(hiddenCategories).setting(hidden, category: source.categoryID, provider: source.profileID) {
            hiddenCategories = raw
        }
    }

    /// What the TV Guide's dropdown offers: getting about, which channels the
    /// guide displays, playback modes, and refresh actions. Channel filters
    /// belong to the centered selector on the main Guide, and remain in this
    /// menu while picking a channel for a sports event.
    private var optionsSections: [MobileMenuSection] {
        // Return to Now belongs to a guide; the category list has none.
        var moveItems: [MobileMenuItem] = []
        if showsChannels || game != nil {
            moveItems.append(MobileMenuItem("Return to Now", symbol: "clock") { returnToNow() })
        }
        moveItems.append(MobileMenuItem(showsSearch ? "Close Search" : "Search Channels",
                                        symbol: showsSearch ? "xmark" : "magnifyingglass") {
            if showsSearch { closeSearch() }
            else {
                showsSearch = true
                if game == nil { optionsOpen = false; showsChannels = true }
            }
        })
        var sections = [
            MobileMenuSection(id: "view-mode", title: "View Mode", items: MobileGuideViewMode.allCases.map { mode in
                MobileMenuItem(mode.title, symbol: mode.symbol, id: "view-\(mode.rawValue)",
                               isSelected: guideViewMode == mode) {
                    guideViewModeValue = mode.rawValue
                }
            }),
            MobileMenuSection(id: "move", items: moveItems)
        ]
        if game != nil { sections.append(contentsOf: filterSections) }
        else {
            sections.append(MobileMenuSection(id: "categories", items: [
                MobileMenuItem("Manage Categories", symbol: "eye.slash", isEnabled: !library.categories.isEmpty) { managingCategories = true }
            ]))
        }
        sections.append(MobileMenuSection(id: "refresh", items: [
            MobileMenuItem("Refresh Guide", symbol: "arrow.clockwise",
                           isEnabled: !library.channelsAreSyncing) {
                Task { await library.reload() }
            }
        ]))
        return sections
    }

    private func selectChannel(_ stream: XtreamStream) {
        cancelQualityCheck()
        if showsSearch { closeSearch() } else { searchFocused = false }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        // The manual game picker still returns its selection to the Live screen.
        guard game == nil else { onPlay(stream); return }
        if pickingMultiviewSecond, let current = selectedStream {
            pickingMultiviewSecond = false
            if current.id == stream.id {
                setExpanded(true)
                return
            }
            let tiles = [MobileMultiviewSession.Tile(stream: current, game: watchingGame),
                         MobileMultiviewSession.Tile(stream: stream, game: nil)]
            closePlayer()
            multiview = MobileMultiviewSession(tiles: tiles)
            return
        }
        guard selectedStream?.id != stream.id else {
            setExpanded(true)
            return
        }
        // A new selection gets a new VLC session and surface. A stopped renderer
        // from an earlier tab visit must never become the next channel's output.
        if let current = selectedStream { previousChannel = current }
        watchingGame = nil
        playback.shutdown()
        playback = MobilePlaybackController()
        selectedStream = stream
        setExpanded(true)
        // Choose automatically: the version of the channel that measures
        // best starts, the player already open while it is found.
        guard chooseChannelsAutomatically, library.qualityVersions(for: stream).count > 1 else {
            beginChannel(stream)
            return
        }
        let request = UUID()
        qualityRequest = request
        qualityTask = Task { @MainActor in
            let chosen = await library.bestVersion(of: stream) ?? stream
            guard !Task.isCancelled, qualityRequest == request, selectedStream?.id == stream.id else { return }
            qualityRequest = nil
            qualityTask = nil
            selectedStream = chosen
            beginChannel(chosen)
        }
    }

    /// A channel the player has just been opened on starts playing.
    private func beginChannel(_ stream: XtreamStream) {
        playback.remoteHandoffTitle = stream.name
        playback.remoteHandoffSubtitle = library.guidePrograms(for: stream).first(where: \.isLive)?.title
        playback.start(urls: library.playbackURLs(for: stream), channelID: stream.id)
        playback.loadCatchUpSource(for: stream, from: library)
    }

    /// A recording rather than the channel live: a programme from the past,
    /// or with nil the one on now from its start. Full screen, as something
    /// chosen to sit and watch.
    private func openRecording(_ stream: XtreamStream, programme: CatchUpProgramme?) {
        if let current = selectedStream, current.id != stream.id { previousChannel = current }
        watchingGame = nil
        if selectedStream == nil {
            // A fresh player for a fresh opening, as a new selection gets.
            playback.shutdown()
            playback = MobilePlaybackController()
        }
        selectedStream = stream
        setExpanded(true)
        let controller = playback
        Task { await controller.openRecording(of: stream, programme: programme, from: library) }
    }

    /// The channel Last Channel goes back to: the one played before this,
    /// else the last one watched anywhere.
    private var lastChannel: XtreamStream? {
        guard let current = selectedStream else { return nil }
        if let previousChannel, previousChannel.id != current.id { return previousChannel }
        return library.recentStreams.first { $0.id != current.id }
    }

    /// Steps along the list on screen from the channel playing, round from
    /// the end to the start. Nil while picking a channel for a game, or with
    /// nothing else in the list to step to.
    private func channelStepper(around stream: XtreamStream) -> ((Int) -> Void)? {
        guard game == nil else { return nil }
        let lineup = channels
        guard lineup.count > 1 else { return nil }
        return { step in
            let index = lineup.firstIndex { $0.id == stream.id }
            let next = index.map { ($0 + step + lineup.count) % lineup.count } ?? (step > 0 ? 0 : lineup.count - 1)
            tune(lineup[next])
        }
    }

    /// Changes channel on the same player, so full screen stays full screen,
    /// and names the new channel over the picture for a moment.
    private func tune(_ stream: XtreamStream, for game: SportsGame? = nil) {
        cancelQualityCheck()
        guard let current = selectedStream, current.id != stream.id || game != nil else { return }
        if current.id != stream.id { previousChannel = current }
        watchingGame = game
        selectedStream = stream
        playback.failover = nil
        playback.start(urls: library.playbackURLs(for: stream), channelID: stream.id)
        playback.loadCatchUpSource(for: stream, from: library)
        let info = MobileChannelBannerInfo(
            stream: stream,
            program: library.guidePrograms(for: stream).normalizedEPG().first { $0.isLive })
        channelBanner = info
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if channelBanner == info { channelBanner = nil }
        }
    }

    /// One of the viewer's teams' games, from an alert, on its channel. A
    /// game with no channel yet is left for the Live tab, where one can be
    /// chosen for it.
    private func watchGame(_ game: SportsGame) {
        cancelQualityCheck()
        GameAlertCenter.shared.dismiss()
        guard let stream = library.resolvedStream(for: game) else { return }
        guard case .play(_, .verified) = library.preferredChannel(for: game) else { tune(stream, for: game); return }
        playback.shutdown()
        playback = MobilePlaybackController()
        let request = UUID()
        qualityRequest = request
        qualityTask = Task { @MainActor in
            let chosen = await library.bestQualityStream(for: game, fallback: stream)
            guard !Task.isCancelled, qualityRequest == request else { return }
            qualityRequest = nil
            qualityTask = nil
            if let chosen { tune(chosen, for: game) }
            else { closePlayer() }
        }
    }

    private func cancelQualityCheck() {
        qualityTask?.cancel()
        qualityTask = nil
        qualityRequest = nil
    }

    /// Expanding moves the video, the guide behind it, the navigation bar, the
    /// tab bar and the status bar. Driving all of it from one animated change is
    /// what makes it read as a single motion instead of the video jumping first
    /// and the chrome catching up afterwards.
    private func setExpanded(_ value: Bool) {
        let fills = isActive && selectedStream != nil && (value || sideways)
        guard !reduceMotion else {
            expanded = value
            onFullscreenChange(fills)
            return
        }
        withAnimation(.smooth(duration: 0.34)) {
            expanded = value
            onFullscreenChange(fills)
        }
    }

    private func closePlayer() {
        cancelQualityCheck()
        guard selectedStream != nil else { return }
        playback.shutdown()
        selectedStream = nil
        expanded = false
    }

    private func closeSearch() {
        searchFocused = false
        showsSearch = false
        query = ""
    }

    private func returnToNow() {
        window = MobileGuideWindow(now: .now)
        resetGuideScrollPosition()
    }

    private func resetGuideScrollPosition() {
        gridScroll.x = 0
        resetPosition = UUID()
    }

    @ViewBuilder
    private func guide(now: Date) -> some View {
        switch guideViewMode {
        case .tvGuide:
            guideGrid(now: now)
        case .list:
            channelList(now: now)
        }
    }

    private func channelList(now: Date) -> some View {
        MobileGuideChannelScroll(resetToken: resetPosition, protectsTop: true) {
            LazyVStack(spacing: 9) {
                ForEach(channels) { stream in
                    channelListRow(stream, now: now)
                }
            }
            .padding(.horizontal, 12)
            // Separate top clearance from the scrolling content. The UIKit
            // probe resets the real scroll offset when this list's inputs
            // change, so the first favorite always begins below the chrome.
            .padding(.top, MobileGuideLayoutMetrics.listFirstRowTopInset)
            .padding(.bottom, 14)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await library.reload() }
    }

    private func channelListRow(_ stream: XtreamStream, now: Date) -> some View {
        let programs = library.guidePrograms(for: stream)
        var program: CurrentProgram?
        var nextProgram: CurrentProgram?
        for entry in programs {
            if program == nil, entry.start <= now, now < entry.end {
                program = entry
            } else if entry.start >= now {
                if let existing = nextProgram {
                    if entry.start < existing.start { nextProgram = entry }
                } else {
                    nextProgram = entry
                }
            }
        }
        let logoURL = stream.streamIcon.flatMap(URL.init(string:))
        let verifiedQuality = ChannelQualityStore.shared.quality(
            for: stream, serverURL: library.activeProfile?.serverURL, urls: library.playbackURLs(for: stream)
        )
        let quality = LiveChannelQuality(name: stream.name).label?
            .split(separator: "·", maxSplits: 1).first.map(String.init)
        let isWatching = selectedStream?.id == stream.id
        let isFavorite = library.isFavorite(stream) && !filter.isFavorites
        let progress = program.flatMap { MobileGuideProgramProgress.fraction(start: $0.start, end: $0.end, now: now) }
        let remaining = program.flatMap { MobileGuideProgramProgress.remainingLabel(end: $0.end, now: now) }
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)

        return Button { selectChannel(stream) } label: {
            HStack(spacing: 0) {
                LineupArtView(url: logoURL, width: 112) { loaded in
                    if let image = loaded {
                        image.resizable().scaledToFit().padding(9)
                    } else {
                        Image(systemName: "tv")
                            .font(.system(size: 27, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.82))
                    }
                }
                .frame(width: 112, height: 84)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 1)
                    .padding(.vertical, 12)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(stream.name)
                            .font(.inter(11.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.64))
                            .lineLimit(1)
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                                .accessibilityHidden(true)
                        }
                        Spacer(minLength: 4)
                        if isWatching {
                            HStack(spacing: 3) {
                                Image(systemName: "speaker.wave.2.fill").font(.system(size: 8, weight: .bold))
                                Text("WATCHING").font(.inter(8, .heavy)).tracking(0.4)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                            .background(LineupStyle.highlight.opacity(0.90), in: Capsule())
                        }
                    }

                    Text(program?.title ?? "Program guide not available")
                        .font(.inter(15, program == nil ? .semibold : .bold))
                        .foregroundStyle(program == nil ? LineupStyle.secondary.opacity(0.48) : Color.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let progress {
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule()
                                    .fill(isWatching ? LineupStyle.highlight : LineupStyle.liveStatus)
                                    .frame(width: max(4, bar.size.width * progress))
                            }
                        }
                        .frame(height: 3)
                        .padding(.vertical, 1)
                        .accessibilityHidden(true)
                    }

                    HStack(spacing: 6) {
                        if let program {
                            if program.start <= now && now < program.end {
                                MobileLiveDot()
                                Text("LIVE")
                                    .foregroundStyle(LineupStyle.liveStatus)
                                if let remaining {
                                    Text("· \(remaining)")
                                        .foregroundStyle(Color.white.opacity(0.56))
                                }
                            } else {
                                Text(program.start, format: .dateTime.hour().minute())
                                    .foregroundStyle(Color.white.opacity(0.62))
                            }
                            if program.isNew == true {
                                Text("NEW")
                                    .font(.inter(8, .heavy)).tracking(0.5)
                                    .foregroundStyle(Color(red: 0.45, green: 0.74, blue: 1.0))
                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                    .background(Color(red: 0.24, green: 0.54, blue: 1.0).opacity(0.22), in: Capsule())
                            }
                        }
                        if let verifiedQuality {
                            ChannelQualityBadges(quality: verifiedQuality, limit: 2)
                        } else if let quality {
                            Text(quality.uppercased())
                                .foregroundStyle(Color.white.opacity(0.76))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.28), in: Capsule())
                        }
                        if let nextProgram {
                            Spacer(minLength: 4)
                            Text("Next: \(nextProgram.title)")
                                .font(.inter(10, .medium))
                                .foregroundStyle(Color.white.opacity(0.42))
                                .lineLimit(1)
                        }
                    }
                    .font(.inter(9.5, .heavy))
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 11)
                .padding(.trailing, 12)
                .padding(.vertical, 10)
            }
            .frame(minHeight: 84)
            .background {
                ZStack {
                    Color(red: 0.08, green: 0.085, blue: 0.10)
                    MobileChannelLogoTint(url: logoURL, width: 112, fallback: LineupStyle.raised)
                }
                .clipShape(shape)
            }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .overlay(
            shape.strokeBorder(
                isWatching ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(0.075),
                lineWidth: isWatching ? 1.5 : 1
            )
        )
        .lineupHoldMenu(stream.name, symbol: "tv", press: .dim, items: { channelMenuItems(stream) }) {
            selectChannel(stream)
        }
        .accessibilityLabel("Watch \(stream.name) live\(program.map { ", \($0.title)" } ?? ", no guide information")\(library.isFavorite(stream) ? ", favorite" : "")")
    }

    private func guideGrid(now: Date) -> some View {
        MobileGuideViewport { viewport, listHeight in
            let logoRailWidth = MobileGuideLayoutMetrics.channelLogoRailWidth(for: viewport.size.width)
            // One horizontal scroller moves every program row and the ruler together.
            // The nested vertical scroller moves logos and programs as a single row.
            // Counter-offset logo tiles keep the channel column frozen horizontally.
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(spacing: 0) {
                    ruler(now: now, logoWidth: logoRailWidth)
                    MobileGuideChannelScroll {
                        LazyVStack(spacing: 0) {
                            ForEach(channels) { stream in
                                HStack(spacing: 0) {
                                    MobileGuidePinnedColumn(scroll: gridScroll) {
                                        channelTile(stream, logoWidth: logoRailWidth)
                                    }
                                    .zIndex(2)
                                    programRow(stream, now: now, viewportWidth: viewport.size.width - logoRailWidth,
                                               logoWidth: logoRailWidth)
                                }
                                .frame(width: logoRailWidth + window.width, height: rowHeight,
                                       alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        // Leave a little air below the ruler so the first
                        // favorite never appears tucked under its divider.
                        .padding(.top, MobileGuideLayoutMetrics.gridFirstRowTopInset)
                    }
                    .frame(height: listHeight)
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable { await library.reload() }
                }
                .frame(width: logoRailWidth + window.width, height: viewport.size.height, alignment: .topLeading)
                .background(MobileGuideScrollConfiguration(
                    horizontal: true,
                    resetToken: resetPosition,
                    initialOffsetX: 0
                ))
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.x + geometry.contentInsets.leading)
            } action: { _, newX in
                if abs(gridScroll.x - newX) > 0.25 {
                    gridScroll.x = newX
                }
            }
            .mobileHideScrollEdges()
            .contentMargins(.top, 0, for: .scrollContent)
            // Held clear of the sides rather than allowed to run under them.
            // In landscape the Dynamic Island eats into one edge, and the
            // frozen channel column lives against exactly that edge, so the
            // logos were disappearing behind it.
            .safeAreaPadding(.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(resetPosition)
        }
    }

    private func ruler(now: Date, logoWidth: CGFloat) -> some View {
        return HStack(spacing: 0) {
            MobileGuidePinnedColumn(scroll: gridScroll) {
                MobileGuideRulerCorner(scroll: gridScroll, window: window, now: now, width: logoWidth) {
                    returnToNow()
                }
            }
            .zIndex(2)
            ZStack(alignment: .leading) {
                ForEach(window.ticks, id: \.self) { date in
                    Text(date, format: .dateTime.hour().minute())
                        .font(.interDigits(13, .medium))
                        .foregroundStyle(Color.white.opacity(0.54))
                        .padding(.leading, 8)
                        .frame(width: MobileGuideWindow.pointsPerSecond * 1800, height: 38, alignment: .leading)
                        .offset(x: window.x(date))
                }
            }.frame(width: window.width, height: 38, alignment: .leading)
        }
        .background { MobileGuideBackdrop() }
    }

    /// Lineup's verified match, shown only while picking a channel for a game.
    private func isRecommended(_ stream: XtreamStream) -> Bool {
        game != nil && stream.id == recommendedStreamID
    }

    private func channelTile(_ stream: XtreamStream, logoWidth: CGFloat) -> some View {
        let logoURL = stream.streamIcon.flatMap(URL.init(string:))
        let isWatching = selectedStream?.id == stream.id
        let showFavoriteStar = library.isFavorite(stream) && !filter.isFavorites
        let tileShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Group {
            ZStack(alignment: .center) {
                MobileGuideBackdrop()
                ZStack(alignment: .center) {
                    tileShape.fill(Color(white: 0.04))
                    MobileChannelLogoTint(url: logoURL, width: logoWidth, fallback: LineupStyle.raised)
                        .opacity(0.65)
                        .clipShape(tileShape)
                    LineupArtView(url: logoURL, width: logoWidth) { loaded in
                        if let image = loaded {
                            image.resizable().scaledToFit()
                                .frame(width: logoWidth - 22, height: min(50, cardHeight - 14), alignment: .center)
                        } else {
                            Text(stream.name).font(.inter(12, .bold)).lineLimit(3)
                                .foregroundStyle(Color.white.opacity(0.92))
                                .multilineTextAlignment(.center).padding(8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .frame(width: logoWidth - 6, height: cardHeight, alignment: .center)
                .clipShape(tileShape)
            }
            .frame(width: logoWidth, height: rowHeight, alignment: .center)
            .overlay(alignment: .bottom) {
                if isRecommended(stream) {
                    Text("RECOMMENDED")
                        .font(.inter(7, .bold)).tracking(0.4)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(LineupStyle.highlight, in: Capsule())
                        .foregroundStyle(LineupStyle.onHighlight)
                        .padding(.bottom, 3)
                }
            }
            .overlay(alignment: .topLeading) {
                if showFavoriteStar {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
                        .padding(3.5)
                        .background(Color.black.opacity(0.76), in: Circle())
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isWatching {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(LineupStyle.highlight, in: Circle())
                        .padding(4)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .lineupHoldMenu(stream.name, symbol: "tv", press: .dim, items: { channelMenuItems(stream) }) {
            selectChannel(stream)
        }
        .accessibilityLabel("\(isRecommended(stream) ? "Recommended. " : "")Watch \(stream.name) live\(library.isFavorite(stream) ? ", favorite" : "")")
    }

    private func programRow(_ stream: XtreamStream, now: Date, viewportWidth: CGFloat,
                            logoWidth: CGFloat) -> some View {
        let logoURL = stream.streamIcon.flatMap(URL.init(string:))
        let programs = library.guidePrograms(for: stream)
        let segments = window.segments(programs.map { (start: $0.start, end: $0.end) })
        let isPlayingChannel = selectedStream?.id == stream.id
        let channelLabel = Self.cleanEPGChannelLabel(stream.name)
        return ZStack(alignment: .leading) {
            ForEach(segments) { segment in
                let program = segment.programIndex.map { programs[$0] }
                let cellX = window.x(segment.start)
                let width = max(1, window.x(segment.end) - cellX - 4)
                let live = program.map { $0.start <= now && now < $0.end } ?? false
                let isPast = program.map { $0.end <= now } ?? (segment.end <= now)
                let cellShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                Button { selectChannel(stream) } label: {
                    ZStack(alignment: .leading) {
                        if program != nil, live {
                            let elapsed = max(0, now.timeIntervalSince(segment.start))
                            let total = max(1, segment.end.timeIntervalSince(segment.start))
                            let progress = min(1, elapsed / total)
                            let progressWidth = MobileGuideLayoutMetrics.liveProgressWidth(cardWidth: width, progress: progress)
                            ZStack(alignment: .leading) {
                                MobileChannelLogoTint(url: logoURL, width: logoWidth, fallback: LineupStyle.raised)
                                    .opacity(0.52)
                                MobileChannelLogoTint(url: logoURL, width: logoWidth, fallback: LineupStyle.raised)
                                    .frame(width: progressWidth, height: cardHeight)
                            }
                            .frame(width: width, height: cardHeight, alignment: .leading)
                            .clipShape(cellShape)
                        } else if program != nil, !isPast {
                            MobileChannelLogoTint(url: logoURL, width: logoWidth, fallback: LineupStyle.raised)
                                .opacity(0.52)
                                .frame(width: width, height: cardHeight)
                                .clipShape(cellShape)
                        } else {
                            MobileChannelLogoTint(url: logoURL, width: logoWidth, fallback: LineupStyle.raised)
                                .opacity(program == nil ? 0.34 : 0.42)
                                .frame(width: width, height: cardHeight)
                                .clipShape(cellShape)
                        }
                        MobileGuideCellText(scroll: gridScroll, cellX: cellX, width: width,
                                            viewportWidth: viewportWidth) {
                            VStack(alignment: .leading, spacing: 3) {
                                if let program {
                                    Text("\(channelLabel)  \(program.start.formatted(date: .omitted, time: .shortened)) - \(program.end.formatted(date: .omitted, time: .shortened))")
                                        .font(.interDigits(12, .medium))
                                        .foregroundStyle(isPast ? Color.white.opacity(0.36) : Color.white.opacity(0.64))
                                        .lineLimit(1)
                                    Text(program.title)
                                        .font(.inter(15.5, .semibold))
                                        .foregroundStyle(isPast ? Color.white.opacity(0.50) : Color.white)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    Text(channelLabel)
                                        .font(.inter(12, .medium))
                                        .foregroundStyle(Color.white.opacity(0.42))
                                        .lineLimit(1)
                                    Text("Program guide not available")
                                        .font(.inter(14, .medium))
                                        .foregroundStyle(Color.white.opacity(0.32))
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                    }
                    .frame(width: width, height: cardHeight)
                    .clipShape(cellShape)
                    .overlay {
                        if live && isPlayingChannel {
                            cellShape.strokeBorder(LineupStyle.highlight.opacity(0.85), lineWidth: 1.5)
                        }
                    }
                    .contentShape(cellShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Watch \(stream.name) live. \(program?.title ?? "Program guide not available")")
                .offset(x: cellX)
            }
        }.frame(width: window.width, height: rowHeight, alignment: .leading)
    }

    private static func cleanEPGChannelLabel(_ name: String) -> String {
        var cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.contains("|") {
            let parts = cleaned.split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let last = parts.last, !last.isEmpty {
                cleaned = last
            }
        }
        for prefix in ["US: ", "UK: ", "CA: ", "AU: ", "DE: ", "FR: ", "ES: ", "IT: ", "4K: ", "FHD: ", "HD: "] {
            if cleaned.uppercased().hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func programTitleText(_ program: CurrentProgram, live: Bool, isPast: Bool) -> Text {
        let base = Text(program.title)
            .font(.inter(14.5, .semibold))
            .foregroundColor(isPast ? Color.white.opacity(0.45) : Color.white)
        if live {
            return base + Text("  LIVE")
                .font(.inter(9, .heavy))
                .foregroundColor(Color.white.opacity(0.68))
        }
        if program.isNew == true {
            return base + Text("  NEW")
                .font(.inter(9, .heavy))
                .foregroundColor(Color.white.opacity(0.68))
        }
        return base
    }
}

/// Geometry and restrained surface treatments shared by the Guide layouts
/// and their focused tests.
enum MobileGuideLayoutMetrics {
    static let gridFirstRowTopInset: CGFloat = 8
    static let listFirstRowTopInset: CGFloat = 24
    static let liveProgressOverlayOpacity = 0.26
    static let logoPanelOverlayOpacity = 0.035

    /// The channel artwork occupies the same strong left-hand column as the
    /// reference guide, while remaining bounded on narrow and wide devices.
    static func channelLogoRailWidth(for viewportWidth: CGFloat) -> CGFloat {
        min(124, max(108, viewportWidth * 0.32))
    }

    static func liveProgressWidth(cardWidth: CGFloat, progress: Double) -> CGFloat {
        guard cardWidth.isFinite, cardWidth > 0, progress.isFinite else { return 0 }
        return cardWidth * CGFloat(min(1, max(0, progress)))
    }
}

enum MobileGuideSearchPolicy {
    static func shouldCloseAfterSubmission(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// How far the Guide's grid is scrolled sideways, for the few views that
/// follow it; see `MobileGuideView.gridScroll`.
@Observable
final class MobileGuideGridScroll {
    var x: CGFloat = 0 {
        didSet {
            let now = MobileGuideCellInset.step(of: x)
            if now != step { step = now }
        }
    }
    /// Roughly where `x` is, changing only every 248 points of scroll. Every
    /// programme on screen followed `x` itself, and was drawn again for each
    /// frame of a sideways scroll to come out exactly where it was.
    private(set) var step = 0
}

/// Something held at the grid's leading edge while the grid scrolls sideways
/// under it: a channel's logo, the corner over them.
private struct MobileGuidePinnedColumn<Content: View>: View {
    let scroll: MobileGuideGridScroll
    @ViewBuilder var content: Content

    var body: some View {
        content.offset(x: scroll.x)
    }
}

/// A programme's title and time, kept in view at the leading edge of its
/// cell while the cell scrolls out under the channel column.
private struct MobileGuideCellText<Content: View>: View {
    let scroll: MobileGuideGridScroll
    let cellX: CGFloat
    let width: CGFloat
    let viewportWidth: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        let releaseMargin = min(width, 48)
        let maxInset = max(0, width - releaseMargin)
        let textInset = MobileGuideCellInset.settled(step: scroll.step, cellX: cellX, maxInset: maxInset)
            ?? MobileGuideCellInset.inset(x: scroll.x, cellX: cellX, maxInset: maxInset)
        let textWidth = max(1, min(width, viewportWidth))
        content
            .padding(.horizontal, 10)
            .frame(width: textWidth, alignment: .leading)
            .offset(x: textInset)
    }
}

/// The Guide's hidden categories and the ones left to show, kept between
/// redraws; see `MobileGuideView.categoryVisibility`. Not observed: keeping
/// an answer must not itself cause a redraw.
final class MobileGuideCategoryMemo {
    struct Key: Equatable {
        let raw: String
        let library: ObjectIdentifier
        let profile: UUID?
        let categories: [XtreamCategory]
        let contentRevision: Int
    }
    struct Value {
        let hidden: Set<String>
        let visible: [XtreamCategory]
    }
    private var kept: (key: Key, value: Value)?

    func value(for key: Key) -> Value? {
        guard let kept, kept.key == key else { return nil }
        return kept.value
    }

    func keep(_ value: Value, for key: Key) { kept = (key, value) }
}

/// Pinned top-left corner of the EPG ruler. Reads `scroll.x` locally so
/// sideways scrolling never re-evaluates `MobileGuideView.body`: shows a
/// quiet live time pill at rest and turns into a tappable `NOW` jump button
/// once scrolled into future hours.
private struct MobileGuideBackdrop: View {
    var body: some View {
        MobileThemeBackdrop()
    }
}

private struct MobileGuideRulerCorner: View {
    let scroll: MobileGuideGridScroll
    let window: MobileGuideWindow
    let now: Date
    let width: CGFloat
    let onReturnToNow: () -> Void

    private var dayLabel: String {
        let visibleDate = window.start.addingTimeInterval(Double(scroll.x) / MobileGuideWindow.pointsPerSecond)
        let calendar = Calendar.current
        if calendar.isDate(visibleDate, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(visibleDate, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        return visibleDate.formatted(.dateTime.weekday(.abbreviated))
    }

    var body: some View {
        let scrolledAway = scroll.x > 28
        ZStack(alignment: .leading) {
            MobileGuideBackdrop()
            Button(action: onReturnToNow) {
                HStack(spacing: 5) {
                    Text(dayLabel)
                        .font(.inter(19, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if scrolledAway {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.60))
                    }
                }
                .padding(.leading, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!scrolledAway)
            .accessibilityLabel(scrolledAway ? "Return to now" : dayLabel)
        }
        .frame(width: width, height: 38)
    }
}

/// Thin live playhead line across a program row. Reads `scroll.x` locally so
/// it vanishes the moment it reaches the pinned logo column instead of showing
/// through translucent channel tiles, without re-evaluating the parent view.
private struct MobileGuideNowLine: View {
    let scroll: MobileGuideGridScroll
    let x: CGFloat
    let height: CGFloat

    var body: some View {
        if x >= scroll.x {
            Rectangle()
                .fill(LineupStyle.liveStatus.opacity(0.55))
                .frame(width: 1.5, height: height)
                .offset(x: x - 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Cached per-category, per-provider, and total visible channel counts.
/// Not observed, matching `MobileGuideCategoryMemo`.
final class MobileGuideCountMemo {
    struct Key: Equatable {
        let library: ObjectIdentifier
        let revision: Int
        let hiddenRaw: String
    }
    struct Value {
        let byCategory: [String: Int]
        let byProvider: [String: Int]
        let total: Int
    }
    private var kept: (key: Key, value: Value)?

    func value(for key: Key) -> Value? {
        guard let kept, kept.key == key else { return nil }
        return kept.value
    }

    func keep(_ value: Value, for key: Key) { kept = (key, value) }
}

private struct GuideHorizontalPosition: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Favorites order drives the guide's channel order, so this list edits it directly:
/// drag a row to move a channel, swipe or tap the minus to drop it. Every move is
/// saved as it lands; closing the sheet confirms nothing.
///
/// The rows are this view's own copy of the order. The library's cached Guide
/// list is not observed, so reading it here left `onMove` working from the order
/// before the first drag, and later drags undid earlier ones.
private struct FavoritesOrderView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var listed: [XtreamStream] = []

    var body: some View {
        NavigationStack {
            Group {
                if listed.isEmpty {
                    LineupUnavailableView("No favorites", systemImage: "star",
                        description: Text("Touch and hold a channel in the guide to add it."))
                } else {
                    List {
                        ForEach(listed) { stream in
                            HStack(spacing: 12) {
                                LineupArtView(url: stream.streamIcon.flatMap(URL.init(string:)), width: 44) { loaded in
                                    if let image = loaded { image.resizable().scaledToFit() }
                                    else { Image(systemName: "tv").foregroundStyle(.secondary) }
                                }
                                .frame(width: 44, height: 30)
                                Text(stream.name).lineLimit(1)
                            }
                            .listRowBackground(LineupPresentationStyle.card)
                        }
                        .onMove { source, destination in
                            let before = listed
                            listed.move(fromOffsets: source, toOffset: destination)
                            library.moveFavorites(before, fromOffsets: source, toOffset: destination)
                        }
                        .onDelete { offsets in
                            let removed = offsets.map { listed[$0] }
                            listed.remove(atOffsets: offsets)
                            for stream in removed { library.removeFavorite(stream) }
                        }
                    }
                    .environment(\.editMode, .constant(.active))
                    .scrollContentBackground(.hidden)
                }
            }
            .background(LineupPresentationStyle.ground)
            .navigationTitle("Favorites").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LineupToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(LineupBarButtonStyle())
                        .accessibilityLabel("Close")
                }
            }
        }
        .onAppear(perform: refresh)
        // A provider refresh can add or drop favorites while this is open.
        .onChange(of: library.favoriteStreamOrder) { _, _ in refresh() }
    }

    private func refresh() {
        let current = library.guideStreams(categoryID: nil, favoritesOnly: true, query: "")
        if current.map(\.id) != listed.map(\.id) { listed = current }
    }
}

/// Keep the ruler and channel list in the Guide's available region.
struct MobileGuideViewport<Content: View>: View {
    private let content: (GeometryProxy, CGFloat) -> Content

    init(@ViewBuilder content: @escaping (GeometryProxy, CGFloat) -> Content) {
        self.content = content
    }

    var body: some View {
        GeometryReader { viewport in
            let listHeight = max(0, viewport.size.height - 38)
            content(viewport, listHeight)
                .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// UIKit can extend this nested scroll view past SwiftUI's proposed height
/// under the native glass bar. Reserve the measured overlap as a content
/// margin on the actual scroller, not by shortening its outer SwiftUI region.
struct MobileGuideChannelScroll<Content: View>: View {
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    @State private var topClearance: CGFloat = 0
    @State private var bottomClearance: CGFloat = 0
    @Environment(\.mobileUsesLineupNavigation) private var usesLineupNavigation
    @Environment(\.mobileUsesNativeTabBarLayout) private var keepsNativeBarLayout
    private let resetToken: UUID?
    private let protectsTop: Bool
    private let content: Content

    init(resetToken: UUID? = nil, protectsTop: Bool = false, @ViewBuilder content: () -> Content) {
        self.resetToken = resetToken
        self.protectsTop = protectsTop
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical) {
            content.background(MobileGuideScrollConfiguration(horizontal: false,
                usesLineupNavigation: usesLineupNavigation, keepsNativeBarLayout: keepsNativeBarLayout,
                verticalBars: verticalBars,
                resetToken: resetToken,
                onTopOverlap: protectsTop ? { updateClearance($0, at: .top) } : nil,
                onBottomOverlap: { updateClearance($0, at: .bottom) }))
        }
        // A reset token changing must recreate the actual SwiftUI scroll view;
        // setting UIKit's offset alone can lose a race with SwiftUI restoring
        // the prior position during the same update.
        .id(resetToken)
        .mobileHideScrollEdges()
        .contentMargins(.top, protectsTop ? topClearance : 0, for: .scrollContent)
        .contentMargins(.bottom, bottomClearance, for: .scrollContent)
        .contentMargins(.bottom, bottomClearance, for: .scrollIndicators)
        // The measured overlap already includes the home indicator. SwiftUI
        // content margins are added to its safe area, even with UIKit's
        // automatic adjustment disabled. Own only the container's bottom
        // here, preserving top/side protection and keyboard avoidance.
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func updateClearance(_ value: CGFloat, at edge: VerticalEdge) {
        // Bar presentation may animate, but interpolating content margins
        // re-anchors the last rows while scrolling or installing a category.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if edge == .top { topClearance = value }
            else { bottomClearance = value }
        }
    }
}

/// Navigation already positions this guide within the safe area. Its two nested
/// scrollers must not add that navigation inset again above the first channel.
struct MobileGuideScrollConfiguration: UIViewRepresentable {
    let horizontal: Bool
    var usesLineupNavigation: Bool? = nil
    var keepsNativeBarLayout = false
    var verticalBars = false
    var resetToken: UUID? = nil
    var initialOffsetX: CGFloat? = nil
    var onTopOverlap: ((CGFloat) -> Void)? = nil
    var onBottomOverlap: ((CGFloat) -> Void)? = nil

    func makeUIView(context: Context) -> Probe {
        let probe = Probe(frame: .zero)
        probe.horizontal = horizontal
        probe.resetToken = resetToken
        probe.initialOffsetX = initialOffsetX
        probe.usesLineupNavigation = usesLineupNavigation
        probe.keepsNativeBarLayout = keepsNativeBarLayout
        probe.verticalBars = verticalBars
        probe.onTopOverlap = onTopOverlap
        probe.onBottomOverlap = onBottomOverlap
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.horizontal = horizontal
        probe.usesLineupNavigation = usesLineupNavigation
        probe.keepsNativeBarLayout = keepsNativeBarLayout
        probe.verticalBars = verticalBars
        probe.resetToken = resetToken
        probe.initialOffsetX = initialOffsetX
        probe.onTopOverlap = onTopOverlap
        probe.onBottomOverlap = onBottomOverlap
        probe.requestRefresh()
    }

    static func dismantleUIView(_ probe: Probe, coordinator: ()) {
        probe.onTopOverlap = nil
        probe.onBottomOverlap = nil
        probe.detachObserver()
    }

    static func configure(_ scroll: UIScrollView, horizontal: Bool) {
        // Navigation already positions the guide inside the safe area, and
        // letting these scrollers adjust again put that inset in twice. The
        // cost is that they adjust for nothing else either, so the insets that
        // do matter -- the tab bar below, the island at the sides -- are
        // applied by the guide itself rather than left to the scroller.
        // Checked first: this runs on every layout of the list.
        if scroll.contentInsetAdjustmentBehavior != .never { scroll.contentInsetAdjustmentBehavior = .never }
        if !scroll.isDirectionalLockEnabled { scroll.isDirectionalLockEnabled = true }
        // Elastic horizontal overscroll would move the ruler beneath frozen logos.
        // Keep vertical elasticity for natural scrolling and pull-to-refresh.
        if horizontal && scroll.bounces { scroll.bounces = false }
    }

    /// Physical coverage, independent of scroll offsets and content insets.
    /// The channel list measures its UIScrollView, not an outer hosting view
    /// or the much taller scrolling content.
    static func bottomOverlap(of view: UIView, usesLineupNavigation: Bool? = nil,
                              keepsNativeBarLayout: Bool = false, verticalBars: Bool = false) -> CGFloat {
        guard let window = view.window else { return 0 }
        let viewBottom = view.convert(view.bounds, to: window).maxY
        if verticalBars {
            return max(0, (viewBottom - window.safeAreaLayoutGuide.layoutFrame.maxY).rounded())
        }
        let customTop = usesLineupNavigation == false ? nil : MobileLineupNavigationBoundary.find(in: window).map {
            $0.convert($0.bounds, to: window).minY
        }
        let nativeTop = tabBar(in: window).flatMap { bar -> CGFloat? in
            guard !bar.isHidden, bar.window === window,
                  keepsNativeBarLayout || bar.alpha > 0.01 else { return nil }
            return bar.convert(bar.bounds, to: window).minY
        }
        let barTop: CGFloat
        if keepsNativeBarLayout {
            // Glass fades while retaining its native layout. Reserve both
            // presentations even before the compact boundary attaches, so
            // opacity/category changes cannot shrink the bottom margin.
            let compactTop = MobileLineupNavigationLayout.compactTop(
                windowBottom: window.bounds.maxY, safeAreaBottom: window.safeAreaInsets.bottom)
            barTop = min(min(nativeTop ?? compactTop, customTop ?? compactTop), compactTop)
        } else {
            barTop = customTop ?? nativeTop ?? (window.bounds.maxY - window.safeAreaInsets.bottom)
        }
        return max(0, (viewBottom - barTop).rounded())
    }

    /// Height of a visible navigation bar covering the top of this actual
    /// scroll viewport. SwiftUI's zero scroll-content margin can let the first
    /// row slide beneath a translucent toolbar, so List mode reserves only
    /// the overlap that is physically present.
    static func topOverlap(of view: UIView, verticalBars: Bool = false) -> CGFloat {
        guard let window = view.window else { return 0 }
        let viewport = view.convert(view.bounds, to: window)
        // Side tabs leave the top to the status bar and the Guide's own
        // header; the list clears whichever reaches lower.
        var largestOverlap: CGFloat = verticalBars
            ? max(0, window.safeAreaLayoutGuide.layoutFrame.minY - viewport.minY) : 0

        // A SwiftUI NavigationStack may host its UINavigationBar in a private
        // controller that is not in the scroll view's responder chain. Search
        // the visible window hierarchy so List mode measures the same bar that
        // UIKit is actually drawing above the favorites.
        var pendingViews = window.subviews
        while let candidate = pendingViews.popLast() {
            pendingViews.append(contentsOf: candidate.subviews)
            guard let bar = candidate as? UINavigationBar,
                  bar.window === window, !bar.isHidden, bar.alpha > 0.01 else { continue }

            let frame = bar.convert(bar.bounds, to: window)
            guard frame.maxX > viewport.minX, frame.minX < viewport.maxX,
                  frame.maxY > viewport.minY, frame.minY < viewport.maxY else { continue }
            largestOverlap = max(largestOverlap, frame.maxY - viewport.minY)
        }
        return max(0, largestOverlap.rounded())
    }

    final class Probe: UIView {
        var horizontal = false
        var usesLineupNavigation: Bool?
        var keepsNativeBarLayout = false
        var verticalBars = false
        var resetToken: UUID?
        var initialOffsetX: CGFloat?
        var onTopOverlap: ((CGFloat) -> Void)?
        var onBottomOverlap: ((CGFloat) -> Void)?
        private(set) var reported: CGFloat?
        private(set) var reportedTop: CGFloat?
        private var scheduled = false
        private weak var observedScroll: UIScrollView?
        private weak var resetScroll: UIScrollView?
        private var appliedResetToken: UUID?
        private weak var topInsetScroll: UIScrollView?
        private var previousTopInset: CGFloat?
        private weak var boundaryWindow: UIWindow?
        private var observer: ViewportObserver?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detachObserver() }
            else { requestRefresh() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            requestRefresh()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            requestRefresh()
        }

        var enclosingScrollView: UIScrollView? {
            var ancestor = superview
            while let candidate = ancestor {
                if let scroll = candidate as? UIScrollView { return scroll }
                ancestor = candidate.superview
            }
            return nil
        }

        func requestRefresh() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.refresh()
            }
        }

        private func refresh() {
            guard let window, let scroll = enclosingScrollView else { return }
            MobileGuideScrollConfiguration.configure(scroll, horizontal: horizontal)
            if horizontal {
                if let initialX = initialOffsetX,
                   let token = resetToken,
                   appliedResetToken != token || resetScroll !== scroll,
                   scroll.contentSize.width > scroll.bounds.width {
                    let maxOffset = max(0, scroll.contentSize.width - scroll.bounds.width)
                    let target = min(max(0, initialX), maxOffset)
                    if abs(scroll.contentOffset.x - target) > 0.5 {
                        scroll.setContentOffset(CGPoint(x: target, y: scroll.contentOffset.y), animated: false)
                    }
                    appliedResetToken = token
                    resetScroll = scroll
                }
                return
            }
            // Unprotected lists can reset immediately. List mode first needs
            // the measured header clearance installed by SwiftUI below.
            if onTopOverlap == nil { updateScrollPosition(in: scroll) }
            guard !horizontal, onTopOverlap != nil || onBottomOverlap != nil else { detachViewportObserver(); return }
            if observedScroll !== scroll {
                detachViewportObserver()
                observedScroll = scroll
                let observer = ViewportObserver(frame: scroll.bounds)
                observer.owner = self
                observer.translatesAutoresizingMaskIntoConstraints = false
                observer.isUserInteractionEnabled = false
                observer.isOpaque = false
                observer.accessibilityElementsHidden = true
                scroll.addSubview(observer)
                NSLayoutConstraint.activate([
                    observer.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
                    observer.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
                    observer.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
                    observer.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor)
                ])
                self.observer = observer
            }
            if boundaryWindow !== window {
                NotificationCenter.default.removeObserver(self, name: MobileLineupNavigationBoundary.geometryDidChange,
                                                          object: boundaryWindow)
                boundaryWindow = window
                NotificationCenter.default.addObserver(self, selector: #selector(boundaryGeometryDidChange(_:)),
                    name: MobileLineupNavigationBoundary.geometryDidChange, object: window)
            }
            if onTopOverlap != nil {
                let top = MobileGuideScrollConfiguration.topOverlap(of: scroll, verticalBars: verticalBars)
                if reportedTop == nil || abs((reportedTop ?? 0) - top) > 0.5 {
                    reportedTop = top
                    onTopOverlap?(top)
                }
            }
            if onBottomOverlap != nil {
                let bottom = MobileGuideScrollConfiguration.bottomOverlap(of: scroll,
                    usesLineupNavigation: usesLineupNavigation, keepsNativeBarLayout: keepsNativeBarLayout,
                    verticalBars: verticalBars)
                if reported == nil || abs((reported ?? 0) - bottom) > 0.5 {
                    reported = bottom
                    onBottomOverlap?(bottom)
                }
            }
            if onTopOverlap != nil { updateScrollPosition(in: scroll) }
        }

        private func updateScrollPosition(in scroll: UIScrollView) {
            guard !horizontal else { return }
            let inset = scroll.adjustedContentInset.top
            if topInsetScroll !== scroll {
                topInsetScroll = scroll
                previousTopInset = inset
            }
            if onTopOverlap != nil {
                // Reporting coverage only schedules a SwiftUI margin update.
                // Do not consume the reset against the old (often zero) inset.
                guard let reportedTop, abs(inset - reportedTop) <= 0.5 else { return }
            }
            let needsReset = resetToken != nil && (resetScroll !== scroll || appliedResetToken != resetToken)
            var keepFirstRowAnchored = false
            if onTopOverlap != nil, let previousTopInset,
               abs(inset - previousTopInset) > 0.5,
               abs(scroll.contentOffset.y + previousTopInset) <= 0.5,
               !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating {
                // A late viewport/header change can add clearance after an
                // initial zero-inset reset. Move only a list still at its old
                // top; never pull an already-browsed category back upward.
                keepFirstRowAnchored = true
            }
            previousTopInset = inset
            guard needsReset || keepFirstRowAnchored else { return }
            if needsReset {
                resetScroll = scroll
                appliedResetToken = resetToken
            }
            let top = -inset
            if abs(scroll.contentOffset.y - top) > 0.5 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: top), animated: false)
            }
        }

        @objc private func boundaryGeometryDidChange(_ notification: Notification) {
            requestRefresh()
        }

        func detachObserver() {
            detachViewportObserver()
            resetScroll = nil
            appliedResetToken = nil
            topInsetScroll = nil
            previousTopInset = nil
        }

        private func detachViewportObserver() {
            NotificationCenter.default.removeObserver(self, name: MobileLineupNavigationBoundary.geometryDidChange,
                                                      object: boundaryWindow)
            boundaryWindow = nil
            observer?.owner = nil
            observer?.removeFromSuperview()
            observer = nil
            observedScroll = nil
            reported = nil
            reportedTop = nil
        }

        /// The content probe may be thousands of points tall and never resize.
        /// This transparent observer follows the actual scroll viewport, so a
        /// native bar's late frame/safe-area change invalidates the measurement.
        private final class ViewportObserver: UIView {
            weak var owner: Probe?
            override func layoutSubviews() { super.layoutSubviews(); owner?.requestRefresh() }
            override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); owner?.requestRefresh() }
            override func didMoveToWindow() { super.didMoveToWindow(); owner?.requestRefresh() }
        }
    }

    private static func tabBar(in window: UIWindow) -> UITabBar? {
        func search(_ controller: UIViewController?) -> UITabBar? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs.tabBar }
            for child in controller.children { if let bar = search(child) { return bar } }
            return search(controller.presentedViewController)
        }
        return search(window.rootViewController)
    }

}
