import SwiftUI
import UIKit
import LineupAetherPlayback
import LineupMPVPlayback

/// The guide's colours: charcoal, light grey and white, and red for now.
enum GuidePalette {
    static var background: Color { LineupStyle.background }
    /// The channel column and the sidebar, a step darker than the grid so the
    /// names read as a margin rather than as more programmes.
    static var rail: Color { LineupStyle.sidebarRow }
    static var surface: Color { LineupStyle.surface }
    static var raised: Color { LineupStyle.raised }
    static var line: Color { LineupStyle.line }
    static var text: Color { LineupStyle.text }
    static var secondary: Color { LineupStyle.secondary }
    /// The channel artwork tints the grid underneath the programme cards.
    static var rowText: Color { LineupStyle.text.opacity(0.72) }
    static var channelText: Color { LineupStyle.secondary.opacity(0.82) }
}

private enum TVGuideViewMode: String, CaseIterable {
    case tvGuide
    case list

    static let storageKey = "Lineup.tv.guideViewMode.v1"
    static let defaultMode: Self = .tvGuide

    var title: String {
        switch self {
        case .tvGuide: "TV Guide"
        case .list: "List"
        }
    }

    var symbol: String {
        switch self {
        case .tvGuide: "rectangle.grid.1x2"
        case .list: "list.bullet"
        }
    }

    static func restored(_ rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? defaultMode
    }
}

struct GuideView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.tvTabStripInset) private var tabStripInset
    var isActive = true
    @FocusState private var gridFocus: GuideGridFocus?
    @FocusState private var sidebarFocus: String?
    @State private var returnGridFocus: GuideGridFocus?
    @State private var selectedCategoryID: String?
    @State private var favoritesOnly = true
    /// Recently watched channels in place of every one.
    @State private var recentsOnly = false
    /// The Guide opens on its categories, as the iPhone's does; choosing one
    /// opens its guide, and Back from the top of that comes back here.
    @State private var browsing = true
    /// The row chosen last, for the remote to land on coming back.
    @State private var lastChosen = "favorites"
    /// Coming back from a guide, where the remote already is: the list takes
    /// it, onto the row chosen last. Only then -- the list also appears as
    /// the TV Guide tab is passed over in the tab bar, and taking the remote
    /// there pulled it down out of the bar.
    @State private var refocusCategories = false
    /// A guide just opened from the categories takes the remote once its
    /// channels are in; see `restoreFilteredGuideFocus`.
    @State private var takeGuideFocus = false
    @AppStorage(TVGuideViewMode.storageKey) private var guideViewModeValue = TVGuideViewMode.defaultMode.rawValue
    /// Categories taken out of the Guide, as the iPhone keeps them: by
    /// provider, so Set Up with iPhone brings the phone's own across.
    @AppStorage(MobileGuideCategoryVisibility.storageKey) private var hiddenCategoriesRaw = "{}"
    @State private var hiddenMemo = TVGuideHiddenCategories()
    @State private var countMemo = TVGuideChannelCounts()
    @State private var searchActive = false
    @State private var query = ""
    /// What is full screen, with the preview's player when it carries on;
    /// see the Live tab's.
    @State private var fullScreen: TVFullScreenItem?
    @State private var multiviewPrimary: XtreamStream?
    @State private var multiviewSession: MultiviewSession?
    @State private var guideNow = Date()
    /// What the remote is on, held outside this screen's own state: see
    /// `GuideFocusModel`.
    @State private var focus = GuideFocusModel()
    /// A channel whose past programmes are being chosen from.
    @State private var catchUpChannel: XtreamStream?
    @State private var sidebarVisible = false
    @State private var closeSidebarWhenReady = false
    /// Asks the grid to go back to its first row; see `backAction`.
    @State private var topRequest = 0
    @State private var reorderingFavorites = false
    @State private var managingCategories = false
    /// Where the remote is taking focus, and which rows exist to take it.
    @State private var navigation = GuideNavigation()
    @State private var programWindow = TVGuideProgramWindow()
    @State private var channelSnapshot = TVGuideChannelSnapshot.empty
    @State private var installedChannels: ChannelRequest?
    @State private var initialPreview: TVGuideChannelSnapshot.Preview?
    private struct ChannelRequest: Hashable {
        let library: ObjectIdentifier
        let revision: Int
        let active: Bool
        let query: GuideChannelList.Query
    }
    /// This provider's hidden categories. Their channels stay out of All
    /// Channels and the Guide's search; Favorites and Recently Watched keep
    /// theirs.
    private var hiddenCategoryIDs: Set<String> {
        hiddenMemo.ids(raw: hiddenCategoriesRaw, provider: library.activeProfile?.id)
    }
    private func setCategory(_ id: String, hidden: Bool) {
        if let raw = MobileGuideCategoryVisibility(hiddenCategoriesRaw)
            .setting(hidden, category: id, provider: library.activeProfile?.id) {
            hiddenCategoriesRaw = raw
        }
    }
    private func showAllCategories() {
        if let raw = MobileGuideCategoryVisibility(hiddenCategoriesRaw)
            .settingAll(false, categories: Array(hiddenCategoryIDs), provider: library.activeProfile?.id) {
            hiddenCategoriesRaw = raw
        }
    }
    private func setAllCategories(_ ids: [String], hidden: Bool) {
        if let raw = MobileGuideCategoryVisibility(hiddenCategoriesRaw)
            .settingAll(hidden, categories: ids, provider: library.activeProfile?.id) {
            hiddenCategoriesRaw = raw
        }
    }
    private var channelRequest: ChannelRequest {
        ChannelRequest(library: ObjectIdentifier(library), revision: library.streamsRevision,
            active: isActive && (!browsing || takeGuideFocus) && scenePhase == .active && fullScreen == nil && multiviewSession == nil,
            query: .init(categoryID: searchActive ? nil : selectedCategoryID,
                favoritesOnly: !searchActive && favoritesOnly,
                recentsOnly: !searchActive && showsRecents, text: query,
                favorites: !searchActive && favoritesOnly ? library.favoriteStreamOrder : [],
                recents: !searchActive && showsRecents ? library.recentStreamOrder : [],
                hiddenCategories: hiddenCategoryIDs))
    }
    /// Recently watched channels are what's listed: not while a category or
    /// favorites are chosen.
    private var showsRecents: Bool { recentsOnly && !favoritesOnly && selectedCategoryID == nil }
    private var presentedChannels: ChannelRequest? {
        let request = channelRequest
        // A newer channel list for the same choice keeps the one on screen
        // until it is read. Emptied meanwhile, the grid took the focused row
        // away and the remote with it, out of the guide; the list came back
        // with nothing on it, and Down had nowhere to go.
        guard let installedChannels, installedChannels.library == request.library,
              installedChannels.query == request.query || sidebarVisible else { return nil }
        return installedChannels
    }
    private var filtered: [XtreamStream] {
        presentedChannels == nil ? [] : channelSnapshot.streams
    }
    private var loadingChannels: Bool {
        channelRequest.active && (installedChannels != channelRequest || library.isInitialProviderSync)
    }
    private var switchingSidebarCategory: Bool {
        sidebarVisible && presentedChannels != nil && installedChannels?.query != channelRequest.query
    }
    private func channelPosition(_ id: Int?) -> Int? {
        guard let id, !filtered.isEmpty else { return nil }
        return channelSnapshot.positions[id]
    }
    private func loadChannels() async {
        let request = channelRequest
        guard request.active else { return }
        if installedChannels == request {
            openSelectedGuide()
            return
        }
        let switchesCategory = browsing || (sidebarVisible && installedChannels?.query != request.query)
        let streams = library.streams
        guard let snapshot = try? await TVGuideChannelSnapshot.load(streams, query: request.query),
              !Task.isCancelled, channelRequest == request else { return }
        if switchesCategory {
            // Make the first preview available with the rows so the grid does
            // not jump down a second time when its preview arrives.
            let now = Date()
            let preview = try? await TVGuideChannelSnapshot.preview(in: snapshot.streams,
                                                                    programs: library.programsByChannel, now: now)
            guard !Task.isCancelled, channelRequest == request else { return }
            initialPreview = preview
            guideNow = now
            focus.item = nil
            navigation.clearTarget()
        } else {
            initialPreview = nil
        }
        channelSnapshot = snapshot
        installedChannels = request
        if browsing {
            openSelectedGuide()
            return
        }
        if sidebarVisible {
            if closeSidebarWhenReady { closeSidebar() }
            return
        }
        // The remote may be where it was in a list that has changed under it.
        focus.setBelowTop((channelPosition(gridFocus?.streamID) ?? 0) > 0)
        restoreFilteredGuideFocus()
    }

    private func openSelectedGuide() {
        guard browsing, takeGuideFocus else { return }
        browsing = false
    }
    /// The remote has landed on a programme, or on a channel in List.
    private func remoteLanded(on stream: XtreamStream, item: GuideFocusItem?) {
        if focus.item != item { focus.item = item }
        focus.setBelowTop((channelPosition(stream.id) ?? 0) > 0)
    }
    private var selectedTitle: String {
        let selection = presentedChannels?.query ?? channelRequest.query
        if selection.favoritesOnly { return "Favorites" }
        if selection.recentsOnly { return "Recently Watched" }
        return library.categories.first { $0.id == selection.categoryID }?.categoryName ?? "All channels"
    }
    private var guideViewMode: TVGuideViewMode { TVGuideViewMode.restored(guideViewModeValue) }

    private var controlBar: GuideControlBar {
        GuideControlBar(
            title: selectedTitle,
            channelCount: filtered.count,
            searchActive: $searchActive,
            query: $query,
            multiviewTitle: multiviewPrimary?.name,
            now: guideNow,
            guideViewModeValue: $guideViewModeValue,
            onCancelMultiview: { multiviewPrimary = nil }
        )
    }

    var body: some View {
        GeometryReader { container in
            let layout = GuideLayout(width: container.size.width - 2 * GuideLayout.margin)
            NavigationStack {
                ZStack {
                if browsing {
                    categoryList
                        .padding(.top, tabStripInset)
                        .transition(.opacity)
                } else {
                VStack(alignment: .leading, spacing: 18) {
                    GuideHeader(focus: focus, controls: controlBar, streams: filtered,
                                positions: channelSnapshot.positions,
                                installed: presentedChannels.map { AnyHashable($0) }, initialPreview: initialPreview,
                                active: channelRequest.active, now: guideNow)

                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 0) {
                            if guideViewMode == .tvGuide {
                                GuideTimelineHeader(now: guideNow)
                            } else {
                                GuideListHeader(now: guideNow, channelWidth: layout.listChannelWidth)
                            }
                            if filtered.isEmpty {
                                if loadingChannels {
                                    ProgressView("Loading channels…")
                                        .padding(.top, 28).padding(.leading, 14)
                                } else {
                                    GuideEmptyMessage(
                                        title: favoritesOnly ? "Your favorite channels will appear here."
                                            : showsRecents ? "Channels you watch will appear here."
                                            : "No channels in this category.",
                                        symbol: favoritesOnly ? "star" : showsRecents ? "clock.arrow.circlepath" : "rectangle.stack",
                                        gridFocus: $gridFocus, focus: focus,
                                        onAppear: {
                                            // A guide opened on an empty list
                                            // whose message was not up yet --
                                            // still loading, or still coming
                                            // in -- takes the remote now.
                                            // Before, it was left on the
                                            // categories that had gone, and
                                            // nothing on screen answered.
                                            let message = GuideGridFocus(streamID: -1, programStart: nil)
                                            if takeGuideFocus {
                                                restoreFilteredGuideFocus()
                                            } else if gridFocus == message {
                                                // Asked for before it was
                                                // there: asked again.
                                                gridFocus = nil
                                                Task { @MainActor in
                                                    await Task.yield()
                                                    gridFocus = message
                                                }
                                            }
                                        })
                                        .padding(.top, 20).padding(.leading, 4)
                                        .modifier(GuideLeftBoundary(enabled: !sidebarVisible && !searchActive, onOpen: openSidebar))
                                }
                            } else {
                                ScrollViewReader { proxy in
                                // Kept for the rows: a row that is not drawn
                                // again keeps the actions it was first given,
                                // and those find the list through here.
                                let _ = (navigation.scroll = proxy)
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 0) {
                                        ForEach(filtered) { stream in
                                            let programs = visibleGuidePrograms(for: stream)
                                            let currentProgram = programs.first { $0.start <= guideNow && guideNow < $0.end }
                                            Group {
                                                if guideViewMode == .tvGuide {
                                                    GuideChannelRow(
                                                        stream: stream,
                                                        visiblePrograms: programs,
                                                        favoritesMode: presentedChannels?.query.favoritesOnly == true,
                                                        now: guideNow,
                                                        gridFocus: $gridFocus,
                                                        focus: focus,
                                                        multiviewPrimaryID: multiviewPrimary?.id,
                                                        onPlay: { select(stream) },
                                                        onStartMultiview: { multiviewPrimary = stream },
                                                        onReorderFavorites: { reorderingFavorites = true },
                                                        onStartOver: { watchRecording(of: stream, programme: nil) },
                                                        onCatchUp: { catchUpChannel = stream },
                                                        onMoveFocus: { direction, focus in
                                                            moveGuideFocus(direction, from: focus, proxy: navigation.scroll ?? proxy)
                                                        },
                                                        onFocusProgram: { program in
                                                            remoteLanded(on: stream, item: GuideFocusItem(stream: stream, program: program))
                                                        }
                                                    )
                                                    // Drawn again when its channel, its
                                                    // programmes or the time change, not
                                                    // each time the remote moves.
                                                    .equatable()
                                                } else {
                                                    GuideChannelListRow(
                                                        stream: stream,
                                                        program: currentProgram,
                                                        now: guideNow,
                                                        quality: guideQuality(stream),
                                                        favoritesMode: presentedChannels?.query.favoritesOnly == true,
                                                        gridFocus: $gridFocus,
                                                        focus: focus,
                                                        multiviewPrimaryID: multiviewPrimary?.id,
                                                        onPlay: { select(stream) },
                                                        onStartMultiview: { multiviewPrimary = stream },
                                                        onReorderFavorites: { reorderingFavorites = true },
                                                        onStartOver: { watchRecording(of: stream, programme: nil) },
                                                        onCatchUp: { catchUpChannel = stream },
                                                        onMoveFocus: { direction, focus in
                                                            moveGuideListFocus(direction, from: focus, proxy: navigation.scroll ?? proxy)
                                                        },
                                                        onFocus: {
                                                            remoteLanded(on: stream, item: currentProgram.map { GuideFocusItem(stream: stream, program: $0) })
                                                        }
                                                    )
                                                    .equatable()
                                                }
                                            }
                                            .id(stream.id)
                                            .onAppear { rowBuilt(stream.id) }
                                            .onDisappear { navigation.builtRows.remove(stream.id) }
                                        }
                                    }.padding(.top, 2)
                                }
                                .onChange(of: topRequest) { _, _ in
                                    guard let first = filtered.first else { return }
                                    let target = firstRowFocus(first)
                                    navigation.heading(to: target, row: 0,
                                                       from: channelPosition(gridFocus?.streamID) ?? 0)
                                    proxy.scrollTo(first.id, anchor: .top)
                                    if navigation.builtRows.contains(first.id) { gridFocus = target }
                                }
                                .onChange(of: sidebarVisible) { _, visible in
                                    guard !visible, let target = gridFocus else { return }
                                    proxy.scrollTo(target.streamID, anchor: returnGridFocus == nil ? .top : .center)
                                    Task { @MainActor in
                                        await Task.yield()
                                        guard !sidebarVisible else { return }
                                        gridFocus = target
                                    }
                                }
                                .onChange(of: installedChannels) { _, _ in
                                    guard sidebarVisible, returnGridFocus == nil, let first = filtered.first else { return }
                                    proxy.scrollTo(first.id, anchor: .top)
                                }
                                }
                            }
                        }
                        .disabled(sidebarVisible && !searchActive)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { grid in
                            grid.opacity(switchingSidebarCategory ? 0.8 : 1)
                        }
                        .overlay(alignment: .topLeading) {
                            if guideViewMode == .tvGuide {
                                let anchor = guideTimelineAnchor(guideNow)
                                let nowOffset = CGFloat(max(0, guideNow.timeIntervalSince(anchor))) * (layout.slotWidth / 1800)
                                let totalGridWidth = layout.slotWidth * CGFloat(guideVisibleSlotCount)
                                if nowOffset > 0 && nowOffset < totalGridWidth {
                                    TVGuideNowPlayhead(
                                        x: GuideLayout.inset + layout.channelWidth + nowOffset
                                    )
                                }
                            }
                        }

                        if sidebarVisible && !searchActive {
                            GuideSidebar(
                                hidden: hiddenCategoryIDs,
                                selectedCategoryID: selectedCategoryID,
                                favoritesOnly: favoritesOnly,
                                recentsOnly: recentsOnly,
                                focus: $sidebarFocus,
                                onCollapse: closeSidebar,
                                choose: chooseSidebarCategory
                            )
                            .frame(width: layout.channelWidth)
                            .frame(maxHeight: .infinity)
                            .background(GuidePalette.rail)
                            .overlay(alignment: .trailing) {
                                Rectangle().fill(GuidePalette.line).frame(width: 1)
                            }
                            .lineupShadow(.overlayFromEdge)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                            .focusSection()
                        }
                    }
                    // The grid sits straight on the ground, clipped square so
                    // rows leave cleanly under the time bar rather than
                    // drawing past it.
                    .clipShape(Rectangle())
                }
                .padding(.horizontal, GuideLayout.margin).padding(.top, tabStripInset + 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // One place for Down from the tabs to go, whatever is in it.
                // Searched for straight below the tab, an empty guide --
                // its message on the left, Search on the right -- had
                // nothing under the TV Guide tab, and couldn't be reached.
                .focusSection()
                .transition(.opacity)
                .task {
                    await Task.yield()
                    guard !Task.isCancelled, !browsing, takeGuideFocus else { return }
                    restoreFilteredGuideFocus()
                }
                }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: browsing)
                .ignoresSafeArea(.container, edges: .bottom)
                .background {
                    TVGuideDynamicBackdrop(focus: focus, browsing: browsing || !isActive, fallbackStream: filtered.first)
                        .ignoresSafeArea()
                }
                .lineupFullScreenCover(item: $fullScreen) { item in
                    PlayerView(
                        urls: library.playbackURLs(for: item.stream),
                        title: item.stream.name,
                        program: library.guidePrograms(for: item.stream).normalizedEPG().first { $0.isLive },
                        channelID: item.stream.id,
                        channel: item.stream,
                        // Up and Down go through the Guide's own list, as
                        // it stands: the category or favourites on screen.
                        lineup: filtered,
                        recording: item.recording,
                        startsOver: item.startsOver,
                        continuing: item.preview
                    )
                }
                .lineupFullScreenCover(item: $catchUpChannel) { stream in
                    TVCatchUpScreen(stream: stream) { programme in
                        catchUpChannel = nil
                        watchRecording(of: stream, programme: programme)
                    }
                }
                .lineupFullScreenCover(item: $multiviewSession) { session in
                    MultiviewView(
                        primary: session.primary,
                        secondary: session.secondary,
                        primaryURLs: library.playbackURLs(for: session.primary),
                        secondaryURLs: library.playbackURLs(for: session.secondary),
                        primaryGame: session.primaryGame,
                        secondaryGame: session.secondaryGame
                    )
                }
                .lineupFullScreenCover(isPresented: $reorderingFavorites) {
                    TVFavoritesOrderView()
                }
                .lineupFullScreenCover(isPresented: $managingCategories) {
                    TVGuideManageCategoriesView(
                        categories: library.categories,
                        categoryCounts: categoryCounts,
                        hiddenIDs: hiddenCategoryIDs,
                        onToggle: { id, hidden in setCategory(id, hidden: hidden) },
                        onSetAll: { ids, hidden in setAllCategories(ids, hidden: hidden) }
                    )
                }
                .task(id: channelRequest.active && !browsing) {
                    guard channelRequest.active, !browsing else { return }
                    if Date().timeIntervalSince(guideNow) >= 30 { guideNow = Date() }
                    while !Task.isCancelled {
                        // The now line and progress bars move a pixel or two a
                        // minute: twice a minute is plenty, and every redraw of
                        // the Guide is every visible row drawn again.
                        do { try await Task.sleep(for: .seconds(30)) }
                        catch { return }
                        guideNow = Date()
                    }
                }
                .task(id: channelRequest) { await loadChannels() }
                // Turned off in Settings, Recently Watched is emptied and
                // leaves the categories; a guide open on it goes to every
                // channel rather than staying on a list that can't fill.
                // The remote has left an open categories sidebar for somewhere
                // other than the grid -- up to the tabs, or the header. The
                // sidebar goes, without taking the remote back: left open, it
                // kept the grid switched off, and Down from the tabs could not
                // reach the guide again.
                .onChange(of: sidebarFocus) { _, place in
                    guard place == nil, sidebarVisible, !searchActive else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard sidebarVisible, sidebarFocus == nil, gridFocus == nil else { return }
                        closeSidebarWhenReady = false
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { sidebarVisible = false }
                    }
                }
                .onChange(of: library.remembersRecentChannels, initial: true) { _, remembers in
                    guard !remembers, recentsOnly else { return }
                    // To the categories, where a guide is opened the usual
                    // way. Switched to every channel behind the remote's
                    // back, the guide could be reached only as far as its
                    // header.
                    selectCategory(.all)
                    if lastChosen == TVGuideCategoryChoice.recents.id { lastChosen = TVGuideCategoryChoice.all.id }
                    gridFocus = nil
                    focus.setBelowTop(false)
                    navigation.clearTarget()
                    browsing = true
                }
                .onChange(of: guideViewModeValue) { _, value in restoreGuideFocus(for: value) }
                .onChange(of: library.guideRevision) { _, _ in
                    guard channelRequest.active, guideViewMode == .tvGuide, !sidebarVisible,
                          let current = gridFocus, let row = channelPosition(current.streamID),
                          filtered.indices.contains(row) else { return }
                    let stream = filtered[row]
                    let programs = visibleGuidePrograms(for: stream)
                    let hasCurrentCell = current.programStart.map { start in
                        programs.contains { $0.start == start }
                    } ?? programs.isEmpty
                    if !hasCurrentCell {
                        gridFocus = firstRowFocus(stream)
                    }
                }
                // The one place the remote's position is read from the focus
                // engine. The cells take it from the model, each on its own.
                .onChange(of: gridFocus) { old, place in
                    navigation.focusMoved(from: old, to: place)
                    if focus.current != place { focus.current = place }
                    if let row = channelPosition(place?.streamID) { navigation.landed(on: row) }
                }
                .modifier(GuideBackAction(focus: focus, action: backAction))
            }
            .environment(\.guideLayout, layout)
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    }

    private func openSidebar() {
        guard !sidebarVisible, !searchActive else { return }
        returnGridFocus = gridFocus
        gridFocus = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { sidebarVisible = true }
    }

    private func closeSidebar() {
        if channelRequest.active, installedChannels != channelRequest {
            closeSidebarWhenReady = true
            return
        }
        closeSidebarWhenReady = false
        sidebarFocus = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { sidebarVisible = false }
        let channels = filtered
        let previous = channelPosition(returnGridFocus?.streamID).map { channels[$0] }
        let stream = previous ?? channels.first
        guard let stream else {
            gridFocus = GuideGridFocus(streamID: -1, programStart: nil)
            return
        }
        if previous != nil, guideViewMode == .tvGuide {
            let programs = visibleGuidePrograms(for: stream)
            let restored = programs.first { $0.start == returnGridFocus?.programStart } ?? programs.first
            gridFocus = GuideGridFocus(streamID: stream.id, programStart: restored?.start)
        } else {
            gridFocus = firstRowFocus(stream)
        }
    }

    private func restoreGuideFocus(for rawValue: String) {
        let channels = filtered
        guard let stream = channelPosition(gridFocus?.streamID).map({ channels[$0] }) ?? channels.first else { return }
        guard TVGuideViewMode.restored(rawValue) == .tvGuide else {
            gridFocus = GuideGridFocus(streamID: stream.id, programStart: nil)
            return
        }
        let programs = visibleGuidePrograms(for: stream)
        let current = programs.first { $0.start <= guideNow && guideNow < $0.end } ?? programs.first
        gridFocus = GuideGridFocus(streamID: stream.id, programStart: current?.start)
    }

    /// What Back does in the Guide: close the categories sidebar; from
    /// anywhere else in a guide, go back to the TV Guide's categories page.
    /// On that page nothing here takes it, and it goes up to the tabs.
    private func backAction(belowTop: Bool) -> (() -> Void)? {
        if browsing { return nil }
        if sidebarVisible && !searchActive { return { closeSidebar() } }
        return {
            if searchActive { searchActive = false; query = "" }
            browseCategories()
        }
    }

    /// Back to the categories, from the top of a guide.
    private func browseCategories() {
        gridFocus = nil
        focus.setBelowTop(false)
        navigation.clearTarget()
        refocusCategories = true
        browsing = true
    }

    private func selectCategory(_ choice: TVGuideCategoryChoice) {
        favoritesOnly = choice == .favorites
        recentsOnly = choice == .recents
        if case .category(let id) = choice { selectedCategoryID = id } else { selectedCategoryID = nil }
    }

    private func chooseSidebarCategory(_ choice: TVGuideCategoryChoice) {
        let previous = channelRequest.query
        closeSidebarWhenReady = false
        selectCategory(choice)
        if previous != channelRequest.query { returnGridFocus = nil }
    }

    private var categoryCounts: [String: Int] { countMemo.counts(in: library) }

    private var categoryList: some View {
        let hidden = hiddenCategoryIDs
        let counts = categoryCounts
        let visibleChannelCount = library.streams.count - hidden.reduce(0) { $0 + (counts[$1] ?? 0) }
        return TVGuideCategoryList(
            categories: library.categories.filter { !hidden.contains($0.id) },
            hiddenCategories: library.categories.filter { hidden.contains($0.id) },
            categoryCounts: counts,
            onHide: { setCategory($0.id, hidden: true) },
            onManageCategories: { managingCategories = true },
            favoritesCount: library.favoriteStreamOrder.count,
            recentsCount: library.recentStreamOrder.count,
            remembersRecents: library.remembersRecentChannels,
            channelCount: visibleChannelCount,
            lastChosen: lastChosen,
            takesFocus: refocusCategories,
            onTookFocus: { refocusCategories = false }
        ) { choice in
            lastChosen = choice.id
            refocusCategories = false
            selectCategory(choice)
            searchActive = false
            query = ""
            takeGuideFocus = true
            if installedChannels == channelRequest {
                guideNow = Date()
                openSelectedGuide()
            }
        }
    }

    /// The first channel's cell: what is on now in the Guide, the row itself
    /// in List.
    private func firstRowFocus(_ stream: XtreamStream) -> GuideGridFocus {
        guard guideViewMode == .tvGuide else { return GuideGridFocus(streamID: stream.id, programStart: nil) }
        let programs = visibleGuidePrograms(for: stream)
        let program = programs.first { $0.start <= guideNow && guideNow < $0.end } ?? programs.first
        return GuideGridFocus(streamID: stream.id, programStart: program?.start)
    }

    private func restoreFilteredGuideFocus() {
        // Only where the remote already is: a guide just opened from the
        // categories, or the grid itself. Channels load as the tab is passed
        // over in the tab bar too, and taking the remote then pulled it down
        // out of the bar.
        let opening = takeGuideFocus
        guard opening || gridFocus != nil else { return }
        if opening, loadingChannels, filtered.isEmpty { return }
        takeGuideFocus = false
        guard opening || channelPosition(gridFocus?.streamID) == nil else { return }
        guard let first = filtered.first else {
            gridFocus = GuideGridFocus(streamID: -1, programStart: nil)
            return
        }
        let target = firstRowFocus(first)
        navigation.heading(to: target, row: 0, from: 0)
        gridFocus = target
    }

    /// Keep vertical remote movement on what is airing now.
    ///
    /// Program blocks have different widths from channel to channel. Native
    /// geometric focus therefore sometimes treats a future block as the
    /// nearest target when moving up or down. Vertical movement is channel
    /// browsing, so it always lands on the adjacent channel's on-air block.
    /// Horizontal movement remains schedule browsing and walks every visible
    /// listing in the current row.
    ///
    /// A press is taken from where the last one was going, while that one is
    /// still on its way. Presses come faster than focus settles when a
    /// direction is held or swiped, and one taken from the cell that
    /// happened to have focus -- a row or more behind -- sent focus back up
    /// the guide it had just come down. A row not yet built is scrolled in
    /// first and focused once it is there; asked for before, focus had
    /// nowhere to go and fell back to a row on screen.
    @discardableResult
    private func moveGuideFocus(_ direction: MoveCommandDirection, from cell: GuideGridFocus,
                                proxy: ScrollViewProxy) -> Bool {
        let source = pressOrigin(direction, at: cell)
        guard let row = channelPosition(source.streamID) else { return false }

        switch direction {
        case .up, .down:
            let targetRow = direction == .up ? row - 1 : row + 1
            guard filtered.indices.contains(targetRow) else { return stayPut(source, from: cell, proxy: proxy) }
            let stream = filtered[targetRow]
            let programs = visibleGuidePrograms(for: stream)
            let onAir = programs.first { $0.start <= guideNow && guideNow < $0.end }
            send(GuideGridFocus(streamID: stream.id, programStart: (onAir ?? programs.first)?.start), proxy: proxy)
            return true

        case .left, .right:
            let stream = filtered[row]
            let programs = visibleGuidePrograms(for: stream)
            guard !programs.isEmpty else {
                guard direction == .left else { return stayPut(source, from: cell, proxy: proxy) }
                openSidebar()
                return true
            }
            let current = source.programStart.flatMap { start in
                programs.firstIndex(where: { $0.start == start })
            } ?? 0
            let target = direction == .left ? current - 1 : current + 1
            guard programs.indices.contains(target) else {
                guard direction == .left else { return stayPut(source, from: cell, proxy: proxy) }
                openSidebar()
                return true
            }
            send(GuideGridFocus(streamID: stream.id, programStart: programs[target].start), proxy: proxy)
            return true

        default:
            return false
        }
    }

    /// A press with nowhere to go in the guide -- right off the end of a
    /// row -- leaves focus where it was. If the focus engine had already
    /// taken it into another row, it goes back.
    private func stayPut(_ origin: GuideGridFocus, from cell: GuideGridFocus, proxy: ScrollViewProxy) -> Bool {
        guard origin != cell else { return false }
        send(origin, proxy: proxy)
        return true
    }

    /// Where a press starts from.
    ///
    /// The focus engine moves on a press as well as this guide does, and
    /// it can move first: the press then reaches the cell focus has just
    /// arrived on, and taken from there it went one step further than the
    /// press meant. Down once went two rows down; right, when the engine
    /// judged a programme in the row below the nearest thing to the right,
    /// went down a row and then right along it. A cell focus reached a
    /// moment ago, by whatever path, is that same press arriving late, so
    /// it is taken from the cell focus left, and the guide puts focus where
    /// the press meant it to go.
    private func pressOrigin(_ direction: MoveCommandDirection, at cell: GuideGridFocus) -> GuideGridFocus {
        if let heading = navigation.headingTo() { return heading }
        guard let left = navigation.justLeft(for: cell), channelPosition(left.streamID) != nil else { return cell }
        return left
    }

    /// In List mode the remote moves between channels only. Horizontal
    /// movement opens the existing category/favorites sidebar, just as it
    /// does at the left edge of the TV Guide grid.
    @discardableResult
    private func moveGuideListFocus(_ direction: MoveCommandDirection, from cell: GuideGridFocus,
                                    proxy: ScrollViewProxy) -> Bool {
        let source = pressOrigin(direction, at: cell)
        guard let row = channelPosition(source.streamID) else { return false }
        switch direction {
        case .left:
            openSidebar()
            return true
        case .up, .down:
            let targetRow = direction == .up ? row - 1 : row + 1
            guard filtered.indices.contains(targetRow) else { return false }
            send(GuideGridFocus(streamID: filtered[targetRow].id, programStart: nil), proxy: proxy)
            return true
        default:
            return false
        }
    }

    private func send(_ target: GuideGridFocus, proxy: ScrollViewProxy) {
        guard let row = channelPosition(target.streamID) else { return }
        navigation.heading(to: target, row: row, from: channelPosition(gridFocus?.streamID) ?? row)
        if navigation.builtRows.contains(target.streamID) {
            gridFocus = target
        } else {
            // Focused as it is built; see `rowBuilt`.
            proxy.scrollTo(target.streamID)
        }
    }

    /// A row has been built. If focus was on its way to it, it goes there now.
    private func rowBuilt(_ streamID: Int) {
        navigation.builtRows.insert(streamID)
        if let row = channelPosition(gridFocus?.streamID) { navigation.landed(on: row) }
        guard let target = navigation.headingTo(), target.streamID == streamID,
              !sidebarVisible, gridFocus != target else { return }
        gridFocus = target
    }

    private func visibleGuidePrograms(for stream: XtreamStream) -> [CurrentProgram] {
        let start = guideTimelineAnchor(guideNow)
        let end = start.addingTimeInterval(Double(guideVisibleSlotCount) * 1800)
        guard let channel = stream.epgChannelID else { return [] }
        return programWindow.programs(channel: channel, library: ObjectIdentifier(library), revision: library.guideRevision,
                                      start: start, end: end) { library.guidePrograms(for: stream) }
    }

    /// A channel's recording full screen: a programme from the past, or with
    /// none, the programme on now from its start. The preview's stream is
    /// let go first -- two streams of one channel is two connections.
    private func watchRecording(of stream: XtreamStream, programme: CatchUpProgramme?) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            fullScreen = TVFullScreenItem(stream: stream, recording: programme, startsOver: programme == nil)
        }
    }

    /// Select on a channel plays it full screen, as tapping one does on the
    /// phone. Choosing a second channel for multiview opens both.
    private func select(_ stream: XtreamStream) {
        guard let primary = multiviewPrimary else {
            fullScreen = TVFullScreenItem(stream: stream)
            return
        }
        guard primary.id != stream.id else { return }
        multiviewPrimary = nil
        multiviewSession = MultiviewSession(primary: primary, secondary: stream,
                                           primaryGame: nil, secondaryGame: nil)
    }
}

private struct GuideFocusItem: Equatable {
    let stream: XtreamStream
    let program: CurrentProgram
}

/// What the remote is on in the grid.
///
/// It was state of the Guide itself, read in the Guide's own body, so every
/// press of the remote drew the whole screen again: each row on it handed a
/// fresh set of actions and laid out afresh, cell by cell, to change one
/// border and the panel above. It is kept here now and read by the two
/// things that show it -- the panel, and what Back does -- and a press
/// redraws those and the two cells the remote moved between.
@Observable private final class GuideFocusModel {
    /// The cell the remote is on. Every cell reads this to know whether it
    /// is the one: a cell handed the focus binding alone is not told when
    /// it changes, and went on drawing itself unfocused.
    var current: GuideGridFocus?
    /// The programme under the remote, for the panel above the grid.
    var item: GuideFocusItem?
    /// Whether the remote is below the first channel, where Back goes to
    /// the top rather than out to the categories.
    private(set) var belowTop = false

    func setBelowTop(_ value: Bool) {
        if belowTop != value { belowTop = value }
    }
}

/// Back in the Guide. Only this reads where the remote is. With nothing
/// for the Guide to do, Back goes up to the tabs. It is the Guide's one
/// Back: a second handler for the tabs, nearer the remote, took every
/// press first, so Back in a guide went to the tabs.
private struct GuideBackAction: ViewModifier {
    @Environment(\.tvShowTabs) private var showTabs
    let focus: GuideFocusModel
    let action: (Bool) -> (() -> Void)?

    func body(content: Content) -> some View {
        content.onExitCommand(perform: action(focus.belowTop) ?? showTabs?.handler)
    }
}

/// The head of the Guide: the programme under the remote with the controls
/// beside it, or the controls alone before there is one.
private struct GuideHeader: View {
    @Environment(SportsLibrary.self) private var library
    let focus: GuideFocusModel
    let controls: GuideControlBar
    /// The channels listed, and each one's place among them.
    let streams: [XtreamStream]
    let positions: [Int: Int]
    /// The list those came from, so the first programme is looked for again
    /// when it changes.
    let installed: AnyHashable?
    let initialPreview: TVGuideChannelSnapshot.Preview?
    let active: Bool
    let now: Date
    /// What is on the first channel with a guide, shown until the remote
    /// lands on something.
    @State private var defaultPreview: (channels: AnyHashable?, item: TVGuideChannelSnapshot.Preview?)?

    private func listed(_ id: Int?) -> Bool {
        guard let id, !streams.isEmpty else { return false }
        return positions[id] != nil
    }

    private struct PreviewRequest: Hashable {
        let channels: AnyHashable?
        let guideRevision: Int
        let now: Date
        let active: Bool
    }

    private var previewRequest: PreviewRequest {
        PreviewRequest(channels: installed, guideRevision: library.guideRevision, now: now,
                       active: active && !listed(focus.item?.stream.id))
    }

    private var previewItem: GuideFocusItem? {
        if let item = focus.item, listed(item.stream.id) { return item }
        let preview = defaultPreview.flatMap { $0.channels == installed ? $0 : nil }
        if let preview = (preview == nil ? initialPreview : preview?.item), listed(preview.stream.id) {
            return GuideFocusItem(stream: preview.stream, program: preview.program)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let previewItem {
                let nextProgram = library.guidePrograms(for: previewItem.stream)
                    .normalizedEPG()
                    .first { $0.start >= previewItem.program.end }
                GuidePreviewPanel(
                    controls: controls,
                    item: previewItem,
                    nextProgram: nextProgram,
                    categoryName: library.categories.first(where: { $0.id == previewItem.stream.categoryID })?.categoryName ?? "Live TV",
                    quality: guideQuality(previewItem.stream),
                    verifiedQuality: ChannelQualityStore.shared.quality(
                        for: previewItem.stream,
                        serverURL: library.activeProfile?.serverURL,
                        urls: library.playbackURLs(for: previewItem.stream)
                    ),
                    now: now
                )
                .frame(height: GuidePreviewPanel.height)
                // In line with the channels below. It ran to the screen's
                // left edge for the video it once held, which cut into the
                // first letters.
                .padding(.horizontal, GuideLayout.inset)
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                controls.padding(.horizontal, GuideLayout.inset)
            }
        }
        .task(id: previewRequest) { await loadDefaultPreview() }
    }

    private func loadDefaultPreview() async {
        let request = previewRequest
        guard request.active else { return }
        let programs = library.programsByChannel
        let preview = try? await TVGuideChannelSnapshot.preview(in: streams, programs: programs, now: now)
        guard !Task.isCancelled, previewRequest == request else { return }
        defaultPreview = (request.channels, preview)
    }
}

private struct GuideControlBar: View {
    let title: String
    let channelCount: Int
    @Binding var searchActive: Bool
    @Binding var query: String
    let multiviewTitle: String?
    let now: Date
    @Binding var guideViewModeValue: String
    let onCancelMultiview: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            if let multiviewTitle {
                GuideTitleBlock(eyebrow: "MULTIVIEW  ·  CHOOSE A SECOND CHANNEL", title: multiviewTitle)
            } else if searchActive {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(GuidePalette.secondary)
                    TextField("Search channels", text: $query)
                        .textFieldStyle(.plain).focusEffectDisabled()
                        .font(.inter(22, .medium))
                }
                .padding(.horizontal, 18).frame(maxWidth: 620, minHeight: 52)
                .background(GuidePalette.surface, in: Capsule())
            } else {
                GuideTitleBlock(eyebrow: "TV GUIDE", title: title)
            }
            Spacer(minLength: 12)
            Text("\(channelCount) CHANNELS")
                .font(.inter(13, .heavy)).tracking(0.6)
                .foregroundStyle(GuidePalette.secondary)
            Rectangle().fill(GuidePalette.line).frame(width: 1, height: 26)
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.interDigits(24, .semibold))
                .foregroundStyle(GuidePalette.text)
                .fixedSize()
                .accessibilityLabel("Current time, \(now.formatted(date: .omitted, time: .shortened))")
            GuideHeaderButton(title: searchActive ? "Close" : "Search", symbol: searchActive ? "xmark" : "magnifyingglass") {
                searchActive.toggle()
                if !searchActive { query = "" }
            }
            if !searchActive && multiviewTitle == nil {
                TVGuideViewModePicker(value: $guideViewModeValue)
            }
            if multiviewTitle != nil { GuideHeaderButton(title: "Cancel", symbol: "xmark", action: onCancelMultiview) }
        }
        .foregroundStyle(GuidePalette.text)
        .frame(height: 64)
    }
}

/// This provider's hidden categories as last read, so the saved choice is
/// decoded when it changes rather than each time the Guide asks, which is
/// several times in one redraw. A class, and so not observed.
private final class TVGuideHiddenCategories {
    private var raw = ""
    private var provider: UUID?
    private var held: Set<String> = []

    func ids(raw: String, provider: UUID?) -> Set<String> {
        if raw != self.raw || provider != self.provider {
            self.raw = raw
            self.provider = provider
            held = MobileGuideCategoryVisibility(raw).hiddenIDs(provider: provider)
        }
        return held
    }
}

/// How many channels each category holds, counted once for each channel list:
/// the page that shows them redraws far more often than the list changes.
@MainActor
private final class TVGuideChannelCounts {
    private var library: ObjectIdentifier?
    private var revision = 0
    private var held: [String: Int] = [:]

    func counts(in library: SportsLibrary) -> [String: Int] {
        let id = ObjectIdentifier(library), revision = library.streamsRevision
        if id != self.library || revision != self.revision {
            self.library = id
            self.revision = revision
            held = [:]
            for stream in library.streams {
                if let category = stream.categoryID { held[category, default: 0] += 1 }
            }
        }
        return held
    }
}

/// What the Guide's first page offers.
enum TVGuideCategoryChoice: Equatable {
    case favorites, recents, all
    case category(String)

    var id: String {
        switch self {
        case .favorites: "favorites"
        case .recents: "recents"
        case .all: "all"
        case .category(let id): "category-" + id
        }
    }
}

/// The TV Guide's first page, as the iPhone's: Favorites, what was watched
/// lately and every channel, then the provider's categories in its order.
/// Choosing one opens its guide. This replaced a menu over the guide, which
/// hid the categories behind a button and a long list of them in a sheet.
private struct TVGuideCategoryList: View {
    let categories: [XtreamCategory]
    /// Categories the viewer took out, manageable in bulk via Manage Categories.
    let hiddenCategories: [XtreamCategory]
    let categoryCounts: [String: Int]
    let onHide: (XtreamCategory) -> Void
    let onManageCategories: () -> Void
    let favoritesCount: Int
    let recentsCount: Int
    /// Whether Recently Watched is turned on in Settings: its card is there
    /// whenever it is, empty or not, so turning it back on brings it back.
    let remembersRecents: Bool
    let channelCount: Int
    /// The row chosen last, where the remote lands coming back.
    let lastChosen: String
    /// Whether the list takes the remote as it appears: coming back from a
    /// guide, never as the tab is passed over in the tab bar.
    let takesFocus: Bool
    let onTookFocus: () -> Void
    let choose: (TVGuideCategoryChoice) -> Void

    private var hasFavorites: Bool { favoritesCount > 0 }
    private var hasRecents: Bool { recentsCount > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("TV GUIDE")
                        .font(.inter(15, .heavy)).tracking(LineupPanelStyle.headerTracking)
                        .foregroundStyle(LineupPanelStyle.caption)
                    Text("Categories")
                        .font(.inter(46, .heavy))
                        .foregroundStyle(GuidePalette.text)
                    Text(subtitleLine)
                        .font(.inter(20, .medium))
                        .foregroundStyle(GuidePalette.secondary)
                }
                Spacer(minLength: 20)
                if !categories.isEmpty || !hiddenCategories.isEmpty {
                    TVSelectable(scale: LineupStyle.controlLift, fillRadius: 28, drawsFocusChrome: false,
                                 action: onManageCategories) {
                        TVGuideManageButtonFace(hiddenCount: hiddenCategories.count)
                    }
                    .accessibilityLabel("Manage Categories")
                    .accessibilityHint("Show or hide multiple TV Guide categories at once")
                }
            }
            .padding(.horizontal, 30)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        quickAccessRow
                            .focusSection()
                            .padding(.bottom, 10)

                        if !categories.isEmpty {
                            HStack(spacing: 12) {
                                Text("CATEGORIES")
                                    .font(.inter(15, .heavy)).tracking(1.2)
                                    .foregroundStyle(GuidePalette.secondary)
                                Text("\(categories.count)")
                                    .font(.interDigits(14, .heavy))
                                    .foregroundStyle(GuidePalette.secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                                Spacer()
                                Text("Hold Select on a category to hide it")
                                    .font(.inter(16, .medium))
                                    .foregroundStyle(GuidePalette.secondary.opacity(0.75))
                            }
                            .padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 6)
                            .accessibilityAddTraits(.isHeader)
                        }

                        ForEach(categories) { category in
                            let style = GuideCategoryStyle.appearance(for: category.categoryName)
                            let count = categoryCounts[category.id]
                            row(.category(category.id), category.categoryName,
                                symbol: style.symbol, tint: style.tint,
                                count: count)
                                // Hold Select on a category to quickly hide it,
                                // or open Manage Categories for bulk toggling.
                                .tvHoldMenu(category.categoryName, symbol: style.symbol) {
                                    [TVChoice("Hide Category", symbol: "eye.slash") { onHide(category) },
                                     TVChoice("Manage Categories", symbol: "slider.horizontal.3", action: onManageCategories)]
                                }
                        }

                        if !hiddenCategories.isEmpty {
                            TVSelectable(scale: 1.015, fillRadius: 18, drawsFocusChrome: false,
                                         action: onManageCategories) {
                                TVGuideCategoryRow(
                                    title: "Manage Hidden Categories",
                                    symbol: "slider.horizontal.3",
                                    tint: Color(red: 0.56, green: 0.54, blue: 0.94),
                                    detail: hiddenCategories.count == 1 ? "1 hidden" : "\(hiddenCategories.count) hidden"
                                )
                            }
                            .padding(.top, 18)
                            .accessibilityLabel("Manage Hidden Categories, \(hiddenCategories.count) hidden")
                        }
                    }
                    .padding(.vertical, 20).padding(.horizontal, 30)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .task(id: takesFocus) {
                    guard takesFocus else { return }
                    proxy.scrollTo(lastChosen, anchor: .center)
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                    onTookFocus()
                }
            }
        }
        .frame(width: 1320, alignment: .leading)
        .padding(.top, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(GuidePalette.background.ignoresSafeArea())
    }

    private var subtitleLine: String {
        let channels = channelCount == 1 ? "1 channel" : "\(channelCount.formatted()) channels"
        if hiddenCategories.isEmpty { return channels }
        return "\(channels) · \(hiddenCategories.count) hidden"
    }

    private var quickAccessRow: some View {
        HStack(spacing: 22) {
            quickCard(.favorites, title: "Favorites",
                      subtitle: hasFavorites ? "\(favoritesCount) \(favoritesCount == 1 ? "channel" : "channels")" : "None yet",
                      symbol: "star.fill",
                      tint: Color(red: 1.0, green: 0.76, blue: 0.18))
            if remembersRecents || hasRecents {
                quickCard(.recents, title: "Recently Watched",
                          subtitle: hasRecents ? "\(recentsCount) \(recentsCount == 1 ? "channel" : "channels")" : "None yet",
                          symbol: "clock.arrow.circlepath",
                          tint: Color(red: 0.36, green: 0.62, blue: 1.0))
            }
            quickCard(.all, title: "All Channels",
                      subtitle: channelCount == 1 ? "1 channel" : "\(channelCount.formatted()) channels",
                      symbol: "tv.fill",
                      tint: LineupStyle.highlight)
        }
    }

    private func quickCard(_ choice: TVGuideCategoryChoice, title: String, subtitle: String,
                           symbol: String, tint: Color) -> some View {
        TVSelectable(scale: 1.03, fillRadius: 22, drawsFocusChrome: false,
                     action: { choose(choice) },
                     requestInitialFocus: takesFocus && choice.id == lastChosen) {
            TVGuideQuickCardFace(title: title, subtitle: subtitle, symbol: symbol, tint: tint)
        }
        .id(choice.id)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityHint("Opens the TV Guide on this")
    }

    private func row(_ choice: TVGuideCategoryChoice, _ title: String, symbol: String,
                     tint: Color, count: Int? = nil, detail: String? = nil) -> some View {
        let shownDetail = detail ?? count.map { $0 == 1 ? "1 channel" : "\($0.formatted())" }
        return TVSelectable(scale: 1.015, fillRadius: 18, drawsFocusChrome: false, action: { choose(choice) },
                            requestInitialFocus: takesFocus && choice.id == lastChosen) {
            TVGuideCategoryRow(title: title, symbol: symbol, tint: tint, detail: shownDetail)
        }
        .id(choice.id)
        .accessibilityLabel(shownDetail.map { "\(title), \($0)" } ?? title)
        .accessibilityHint("Opens the TV Guide on this")
    }
}

private struct TVGuideManageButtonFace: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let hiddenCount: Int

    var body: some View {
        let shape = Capsule()
        HStack(spacing: 12) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(focused ? Color.black : LineupStyle.highlight)
            Text("Manage Categories")
                .font(.inter(21, .bold))
                .foregroundStyle(focused ? Color.black : GuidePalette.text)
            if hiddenCount > 0 {
                Text("\(hiddenCount) hidden")
                    .font(.interDigits(16, .heavy))
                    .foregroundStyle(focused ? Color.black.opacity(0.75) : GuidePalette.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(focused ? Color.black.opacity(0.12) : Color.white.opacity(0.10), in: Capsule())
            }
        }
        .padding(.horizontal, 24).frame(height: 56)
        .background(focused ? Color.white : GuidePalette.surface, in: shape)
        .overlay(shape.strokeBorder(focused ? Color.clear : Color.white.opacity(0.12), lineWidth: 1))
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

private struct TVGuideQuickCardFace: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .frame(width: 50, height: 50)
                    .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(focused ? 0.85 : 0.35))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.inter(26, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.interDigits(18, .medium))
                    .foregroundStyle(Color.white.opacity(0.64))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(GuidePalette.surface)
                shape.fill(
                    LinearGradient(
                        colors: [tint.opacity(focused ? 0.30 : 0.18), tint.opacity(focused ? 0.08 : 0.03)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            }
        }
        .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .lineupFocusLight(focused, in: shape)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

private struct TVGuideCategoryRow: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let title: String
    let symbol: String
    var tint: Color = Color(red: 0.58, green: 0.62, blue: 0.72)
    let detail: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        HStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 46, height: 46)
                .background(tint.opacity(focused ? 0.28 : 0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(title)
                .font(.inter(25, .semibold))
                .lineLimit(1)
            Spacer(minLength: 20)
            if let detail {
                Text(detail)
                    .font(.interDigits(18, .bold))
                    .foregroundStyle(focused ? Color.white.opacity(0.88) : GuidePalette.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 5)
                    .background(Color.white.opacity(focused ? 0.14 : 0.07), in: Capsule())
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(focused ? Color.white : GuidePalette.secondary)
        }
        .foregroundStyle(GuidePalette.text)
        .padding(.horizontal, 22)
        .frame(height: 82)
        .background(focused ? GuidePalette.raised : GuidePalette.surface, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .lineupFocusLight(focused, in: shape)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

/// Multi-toggle Manage Categories modal for Apple TV: press Select on any row
/// to toggle its visibility immediately without closing the screen.
private struct TVGuideManageCategoriesView: View {
    @Environment(\.dismiss) private var dismiss
    let categories: [XtreamCategory]
    let categoryCounts: [String: Int]
    let hiddenIDs: Set<String>
    let onToggle: (String, Bool) -> Void
    let onSetAll: ([String], Bool) -> Void

    @State private var filterQuery = ""

    private var filteredCategories: [XtreamCategory] {
        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return categories }
        return categories.filter { $0.categoryName.localizedStandardContains(trimmed) }
    }

    private var visibleCount: Int {
        categories.filter { !hiddenIDs.contains($0.id) }.count
    }

    private var hiddenCount: Int {
        categories.count - visibleCount
    }

    var body: some View {
        ZStack {
            LineupPresentationStyle.ground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("TV GUIDE")
                            .font(.inter(14, .heavy)).tracking(0.8)
                            .foregroundStyle(LineupPresentationStyle.secondary)
                        Text("Manage Categories")
                            .font(.inter(44, .bold))
                            .foregroundStyle(.white)
                        Text("Select any category to show or hide it. Favorites and Recently Watched always stay available.")
                            .font(.inter(20, .medium))
                            .foregroundStyle(LineupPresentationStyle.secondary)
                    }
                    Spacer()
                    HStack(spacing: 12) {
                        Text("\(visibleCount) SHOWN · \(hiddenCount) HIDDEN")
                            .font(.interDigits(14, .heavy)).tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.86))
                            .padding(.horizontal, 18).frame(height: 48)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))

                        let targetIDs = filteredCategories.map(\.id)
                        let allTargetShown = !targetIDs.isEmpty && targetIDs.allSatisfy { !hiddenIDs.contains($0) }
                        let allTargetHidden = !targetIDs.isEmpty && targetIDs.allSatisfy { hiddenIDs.contains($0) }

                        TVManageActionPill(title: filterQuery.isEmpty ? "Show All" : "Show Matching",
                                           symbol: "eye", disabled: allTargetShown) {
                            onSetAll(targetIDs, false)
                        }
                        TVManageActionPill(title: filterQuery.isEmpty ? "Hide All" : "Hide Matching",
                                           symbol: "eye.slash", disabled: allTargetHidden) {
                            onSetAll(targetIDs, true)
                        }
                        TVReorderDoneButton { dismiss() }
                    }
                }
                .focusSection()

                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(GuidePalette.secondary)
                    TextField("Filter categories…", text: $filterQuery)
                        .textFieldStyle(.plain)
                        .font(.inter(22, .medium))
                }
                .padding(.horizontal, 22).frame(height: 58)
                .background(GuidePalette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                .focusSection()

                Group {
                    if filteredCategories.isEmpty {
                        LineupUnavailableView("No Matching Categories", systemImage: "magnifyingglass",
                                              description: Text("Try a different filter or clear the search text."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(filteredCategories) { category in
                                    let isShown = !hiddenIDs.contains(category.id)
                                    let style = GuideCategoryStyle.appearance(for: category.categoryName)
                                    let count = categoryCounts[category.id]
                                    TVSelectable(scale: 1.015, fillRadius: 16, drawsFocusChrome: false,
                                                 action: { onToggle(category.id, isShown) },
                                                 requestInitialFocus: category.id == filteredCategories.first?.id) {
                                        TVManageCategoryRow(
                                            title: category.categoryName,
                                            symbol: style.symbol,
                                            tint: style.tint,
                                            count: count,
                                            isShown: isShown
                                        )
                                    }
                                    .accessibilityLabel("\(category.categoryName), \(isShown ? "shown" : "hidden")")
                                    .accessibilityHint("Press Select to \(isShown ? "hide" : "show") this category")
                                }
                            }
                            .padding(.horizontal, 26).padding(.vertical, 24)
                        }
                        .scrollClipDisabled()
                    }
                }
                .background(GuidePalette.rail, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(GuidePalette.line, lineWidth: 1))
            }
            .padding(.horizontal, 80).padding(.vertical, 52)
        }
        .foregroundStyle(LineupStyle.text)
        .onExitCommand { dismiss() }
    }
}

private struct TVManageActionPill: View {
    @FocusState private var focused: Bool
    let title: String
    let symbol: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.inter(18, .semibold))
            .padding(.horizontal, 20).frame(height: 48)
            .background(focused ? Color.white : LineupPresentationStyle.card, in: Capsule())
            .foregroundStyle(focused ? Color.black : LineupPresentationStyle.text)
            .overlay(Capsule().strokeBorder(focused ? Color.clear : LineupStyle.line, lineWidth: 1))
            .opacity(disabled ? 0.38 : 1)
            .contentShape(Capsule())
            .focusable(!disabled).focused($focused).focusEffectDisabled()
            .tvSelectAction { if !disabled { action() } }
            .focusLift(focused, scale: LineupStyle.controlLift)
            .animation(.easeOut(duration: 0.14), value: focused)
    }
}

private struct TVManageCategoryRow: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let title: String
    let symbol: String
    let tint: Color
    let count: Int?
    let isShown: Bool

    private static let shownGreen = Color(red: 0.18, green: 0.82, blue: 0.46)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(isShown ? tint : GuidePalette.secondary)
                .frame(width: 44, height: 44)
                .background((isShown ? tint : Color.white).opacity(isShown ? 0.18 : 0.06),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.inter(24, .semibold))
                    .foregroundStyle(isShown ? Color.white : Color.white.opacity(0.48))
                    .lineLimit(1)
                if let count {
                    Text(count == 1 ? "1 channel" : "\(count.formatted()) channels")
                        .font(.interDigits(16, .medium))
                        .foregroundStyle(GuidePalette.secondary.opacity(isShown ? 0.9 : 0.55))
                }
            }

            Spacer(minLength: 20)

            HStack(spacing: 10) {
                Image(systemName: isShown ? "checkmark.circle.fill" : "eye.slash")
                    .font(.system(size: 18, weight: .bold))
                Text(isShown ? "SHOWN" : "HIDDEN")
                    .font(.inter(15, .heavy)).tracking(0.9)
            }
            .foregroundStyle(isShown ? Self.shownGreen : Color.white.opacity(0.45))
            .padding(.horizontal, 18).frame(height: 40)
            .background(isShown ? Self.shownGreen.opacity(0.16) : Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(isShown ? Self.shownGreen.opacity(0.42) : Color.white.opacity(0.10), lineWidth: 1))
        }
        .padding(.horizontal, 22)
        .frame(height: 80)
        .background(focused ? GuidePalette.raised : GuidePalette.surface.opacity(isShown ? 1 : 0.65), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .lineupFocusLight(focused, in: shape)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

/// Switch between the schedule grid and the channel-first list while keeping
/// the same remote-friendly choice sheet used by the rest of tvOS.
private struct TVGuideViewModePicker: View {
    @Binding var value: String
    @State private var choosing = false

    private var selection: TVGuideViewMode { TVGuideViewMode.restored(value) }

    var body: some View {
        TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false,
                     action: { choosing = true }) {
            HStack(spacing: 9) {
                Image(systemName: selection.symbol)
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                Text(selection.title).font(.inter(17, .semibold)).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(GuidePalette.channelText)
            }
            .foregroundStyle(GuidePalette.rowText)
            .padding(.horizontal, 15).frame(height: 48)
            .background(GuidePalette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(GuidePalette.line, lineWidth: 1))
        }
        .tvChoices("TV Guide View", symbol: "rectangle.grid.1x2", isPresented: $choosing) {
            TVGuideViewMode.allCases.map { mode in
                TVChoice(mode.title, symbol: mode.symbol, id: mode.rawValue,
                        isSelected: selection == mode) { value = mode.rawValue }
            }
        }
        .accessibilityLabel("View mode: \(selection.title)")
    }
}

/// A screen's name with a quiet line over it.
private struct GuideTitleBlock: View {
    let eyebrow: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(eyebrow)
                .font(.inter(15, .heavy)).tracking(LineupPanelStyle.headerTracking)
                .foregroundStyle(LineupPanelStyle.caption).lineLimit(1)
            Text(title)
                .font(.inter(32, .bold))
                .foregroundStyle(GuidePalette.text).lineLimit(1)
        }
    }
}

/// The picture fills the left of the Guide's upper section, with its heading
/// and programme information together on the right.
private struct GuidePreviewPanel: View {
    /// The whole room previously split between the 64pt heading, an 18pt gap,
    /// and the 216pt preview. The channel grid stays at the same height.
    static let height: CGFloat = 298

    @Environment(\.tvTabStripInset) private var tabStripInset
    let controls: GuideControlBar
    let item: GuideFocusItem
    let nextProgram: CurrentProgram?
    let categoryName: String
    let quality: String?
    let verifiedQuality: VerifiedChannelQuality?
    let now: Date

    private var progress: CGFloat {
        let duration = item.program.end.timeIntervalSince(item.program.start)
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(now.timeIntervalSince(item.program.start) / duration, 0), 1))
    }

    /// "23 MIN LEFT", while the programme is on.
    private var remaining: String? {
        guard item.program.isLive else { return nil }
        let minutes = Int((item.program.end.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60) HR \(minutes % 60) MIN LEFT" : "\(minutes) MIN LEFT"
    }

    /// Formatted duration like "2h", "1h 30m", or "30m".
    private var durationLabel: String? {
        let mins = Int((item.program.end.timeIntervalSince(item.program.start) / 60).rounded())
        guard mins > 0 else { return nil }
        let hrs = mins / 60
        let rem = mins % 60
        if hrs > 0 && rem > 0 { return "\(hrs)h \(rem)m" }
        if hrs > 0 { return "\(hrs)h" }
        return "\(rem)m"
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Oversized top-right channel logo watermark bleeding behind the glass tab bar.
            HStack {
                Spacer(minLength: 0)
                LineupArtView(url: LineupArt.resolvedURL(item.stream.streamIcon), width: 680) { loaded in
                    if let image = loaded {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 640, maxHeight: 300, alignment: .topTrailing)
                            .opacity(0.88)
                            .mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0.0),
                                        .init(color: .white.opacity(0.65), location: 0.22),
                                        .init(color: .white, location: 0.48),
                                        .init(color: .white, location: 1.0)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            }
                    }
                }
                .transaction { $0.animation = nil }
                .offset(x: 0, y: -(tabStripInset * 0.45))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                controls
                programInfo
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 980, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var programInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.program.title.isEmpty ? item.stream.name : item.program.title)
                .font(.inter(38, .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)

            HStack(spacing: 10) {
                Text(durationLabel.map { "\(item.stream.name) · \($0)" } ?? item.stream.name)
                    .font(.inter(20, .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                if let verifiedQuality {
                    ChannelQualityBadges(quality: verifiedQuality, limit: 2)
                } else if let quality {
                    GuideTinyBadge(title: quality)
                }
                if item.program.isNew == true { GuideTinyBadge(title: "NEW") }
            }

            HStack(spacing: 14) {
                Text(item.program.start.formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(17, .semibold))
                    .foregroundStyle(Color.white.opacity(0.84))
                if item.program.isLive {
                    GuideProgressBar(progress: progress)
                        .frame(width: 260)
                } else {
                    Text("–")
                        .font(.inter(17, .semibold))
                        .foregroundStyle(Color.white.opacity(0.60))
                }
                Text(item.program.end.formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(17, .semibold))
                    .foregroundStyle(Color.white.opacity(0.84))
            }

            if !item.program.detail.isEmpty {
                Text(item.program.detail)
                    .font(.inter(18, .medium))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .lineLimit(2)
                    .frame(maxWidth: 900, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What Select does.
    private var playbackHints: some View {
        Label("SELECT TO WATCH", systemImage: "play.fill")
            .foregroundStyle(GuidePalette.secondary.opacity(0.85))
            .font(.inter(12, .heavy)).tracking(0.6)
            .fixedSize()
            .padding(.bottom, 8)
    }
}

/// The channel's mark on a dark plate, for a channel that is not playing.
private struct GuidePreviewArtwork: View {
    let stream: XtreamStream
    var body: some View {
        ZStack {
            GuidePalette.surface
            LineupArtView(url: LineupArt.resolvedURL(stream.streamIcon), width: 420) { loaded in
                if let image = loaded {
                    image.resizable().scaledToFit().padding(40)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "tv").font(.system(size: 38, weight: .light, design: .rounded))
                        Text(stream.name).font(.inter(18, .semibold))
                            .lineLimit(2).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(GuidePalette.secondary)
                    .padding(24)
                }
            }
            .transaction { $0.animation = nil }
        }
    }
}

/// Quality and NEW pills: crisp color accents for NEW and UHD/4K so they scan
/// instantly across the living room.
private struct GuideTinyBadge: View {
    let title: String

    private var tint: Color? {
        switch title.uppercased() {
        case "NEW": Color(red: 0.28, green: 0.64, blue: 1.0)
        case "UHD", "4K": Color(red: 0.98, green: 0.76, blue: 0.22)
        default: nil
        }
    }

    var body: some View {
        Text(title)
            .font(.inter(12.5, .heavy)).tracking(1.0)
            .foregroundStyle(tint ?? Color.white.opacity(0.76))
            .padding(.horizontal, 8).frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((tint ?? Color.white).opacity(tint == nil ? 0.08 : 0.16))
            )
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder((tint ?? Color.white).opacity(tint == nil ? 0.18 : 0.42), lineWidth: 1))
            .fixedSize()
    }
}

private func guideQuality(_ stream: XtreamStream) -> String? {
    let value = stream.name.uppercased()
    if value.contains("4K") || value.contains("UHD") { return "UHD" }
    if value.contains("FHD") || value.contains("1080") { return "FHD" }
    if value.contains("HD") || value.contains("720") { return "HD" }
    return nil
}

private func guideTimeRange(_ program: CurrentProgram) -> String {
    "\(program.start.formatted(date: .omitted, time: .shortened)) — \(program.end.formatted(date: .omitted, time: .shortened))"
}

struct MultiviewSession: Identifiable {
    let id = UUID()
    let primary: XtreamStream
    let secondary: XtreamStream
    let primaryGame: SportsGame?
    let secondaryGame: SportsGame?
}

private struct GuideSidebar: View {
    @Environment(SportsLibrary.self) private var library
    /// Categories taken out of the Guide.
    let hidden: Set<String>
    let selectedCategoryID: String?
    let favoritesOnly: Bool
    let recentsOnly: Bool
    let focus: FocusState<String?>.Binding
    let onCollapse: () -> Void
    let choose: (TVGuideCategoryChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GuideSidebarHeading(title: "BROWSE")
            GuideSidebarButton(title: "All channels", symbol: "square.grid.2x2", selected: selectedCategoryID == nil && !favoritesOnly && !recentsOnly, focus: focus, focusID: "all") {
                choose(.all)
            }
            GuideSidebarButton(title: "Favorites", symbol: "star", selected: favoritesOnly, focus: focus, focusID: "favorites") {
                choose(.favorites)
            }
            GuideSidebarHeading(title: "CATEGORIES").padding(.top, 10)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(library.categories.filter { !hidden.contains($0.id) }) { category in
                        GuideSidebarButton(title: category.categoryName,
                                           symbol: GuideCategoryStyle.symbol(for: category.categoryName),
                                           selected: selectedCategoryID == category.id && !favoritesOnly,
                                           focus: focus, focusID: "category-" + category.id) {
                            choose(.category(category.id))
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 12).padding(.top, 6)
        .onMoveCommand { direction in
            if direction == .right { onCollapse() }
        }
        .task {
            // All channels is always mounted; do not target an offscreen lazy category.
            focus.wrappedValue = favoritesOnly ? "favorites" : "all"
        }
    }
}

struct GuideSidebarHeading: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.inter(16, .heavy)).tracking(LineupPanelStyle.headerTracking)
            .foregroundStyle(LineupPanelStyle.caption)
            .lineLimit(1)
            .padding(.leading, 16)
            .frame(height: 40, alignment: .bottomLeading)
            .padding(.bottom, 4)
    }
}

/// A leading bar marks the chosen category. A bright outline follows the remote.
struct GuideSidebarButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let focus: FocusState<String?>.Binding
    let focusID: String
    private var isFocused: Bool { focus.wrappedValue == focusID }
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 14) {
            LineupIconTile(symbol: symbol, size: 32)
            Text(title)
                .font(.inter(21, selected ? .semibold : .medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(selected || isFocused ? GuidePalette.text : GuidePalette.secondary)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 50)
        .background {
            if isFocused {
                shape.fill(Color.white.opacity(0.24))
            } else if selected {
                shape.fill(GuidePalette.surface)
            }
        }
        .overlay(alignment: .leading) {
            if selected {
                Capsule().fill(GuidePalette.text).frame(width: 3, height: 22)
            }
        }
        .contentShape(shape).focusable().focused(focus, equals: focusID).focusEffectDisabled().tvSelectAction(action)
        .tvRemoteTrackFocus(isFocused, select: action)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct GuideHeaderButton: View {
    @FocusState private var isFocused: Bool
    let title: String
    let symbol: String
    var onMoveDown: (() -> Void)? = nil
    let action: () -> Void
    var body: some View {
        let shape = Capsule()
        LineupTileLabel(title: title, symbol: symbol, tileSize: 32)
            .font(.inter(18, .semibold))
            .foregroundStyle(GuidePalette.text)
            .padding(.leading, 8).padding(.trailing, 22).frame(height: 48)
            .background(GuidePalette.surface, in: shape)
            .lineupFocusLayer(isFocused, in: shape, lifts: false)
            .contentShape(shape).focusable().focused($isFocused).focusEffectDisabled().tvSelectAction(action)
            .tvRemoteTrackFocus(isFocused, select: action)
            .focusLift(isFocused, scale: LineupStyle.controlLift)
            .onMoveCommand { direction in if direction == .down { onMoveDown?() } }
    }
}

/// The day over the channels, and a tick and a time at every half hour.
private struct GuideTimelineHeader: View {
    @Environment(\.guideLayout) private var layout
    let now: Date

    var body: some View {
        let anchor = guideTimelineAnchor(now)
        let dayTitle = now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        HStack(spacing: 0) {
            Text(dayTitle)
                .font(.inter(23, .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(width: layout.channelWidth, alignment: .leading)
                .padding(.leading, 8)
            ForEach(0..<guideVisibleSlotCount, id: \.self) { step in
                Text(anchor.addingTimeInterval(Double(step) * 1800)
                    .formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(18, .semibold))
                    .foregroundStyle(Color.white.opacity(0.80))
                    .lineLimit(1)
                    .frame(width: layout.slotWidth, alignment: .leading)
            }
        }
        .padding(.horizontal, GuideLayout.inset)
        .frame(height: guideHeaderHeight)
        .background(Color.white.opacity(0.06))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
        }
    }
}

/// The programme grid and its time ruler share one dark leading-edge fade.
/// Keeping this overlay on the scrolling region blends each row into the
/// guide background without touching the pinned channel-logo rail.
private struct GuideEPGLeadingFade: View {
    let startX: CGFloat
    let width: CGFloat

    var body: some View {
        GeometryReader { bounds in
            LinearGradient(
                stops: [
                    .init(color: GuidePalette.background.opacity(0.68), location: 0),
                    .init(color: GuidePalette.background.opacity(0.24), location: 0.38),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width, height: bounds.size.height)
            .position(x: startX + width / 2, y: bounds.size.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The list has one programme column instead of a time ruler; this keeps the
/// channel and on-now information aligned to the exact same row boundaries.
private struct GuideListHeader: View {
    let now: Date
    let channelWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text("CHANNEL")
                .font(.inter(13, .heavy)).tracking(0.8)
                .foregroundStyle(GuidePalette.channelText)
                .frame(width: channelWidth, alignment: .leading)
            HStack(spacing: 8) {
                GuideLiveDot(size: 7)
                Text("NOW")
                    .font(.inter(13, .heavy)).tracking(0.8)
                    .foregroundStyle(GuidePalette.channelText)
                Text(now.formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(18, .semibold))
                    .foregroundStyle(GuidePalette.rowText)
            }
            .padding(.leading, 20)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, GuideLayout.inset)
        .frame(height: guideHeaderHeight)
        .overlay(alignment: .bottom) { Rectangle().fill(GuidePalette.line).frame(height: 1) }
    }
}

/// The time bar's height, which is also where the line for now begins.
private let guideHeaderHeight: CGFloat = 48

private let guideVisibleSlotCount = 6

// Grow the grid cells in both dimensions without scaling typography or artwork.
// Keep the original channel/half-hour widths and row aspect ratio in sync.
private struct GuideLayout {
    /// The grid runs nearly the screen's full width. With each row's own
    /// inset (`inset`) its logos and programmes sit 20 points from the edges.
    /// The grid scales as a whole to fill it, cells and rows in proportion,
    /// so nothing is stretched.
    static let margin: CGFloat = 6
    /// A row's own padding either side, which the standalone header takes
    /// too, so it lines up with the logos.
    static let inset: CGFloat = 14
    let width: CGFloat
    var slotWidth: CGFloat { max(1, width - 2 * Self.inset) / CGFloat(guideVisibleSlotCount + 1) }
    var channelWidth: CGFloat { slotWidth }
    var listChannelWidth: CGFloat { min(350, max(270, width * 0.2)) }
    // A guide is worth having in proportion to how much of it you can see at
    // once, and at 132 this showed four channels on a 1080 screen. Ninety-two
    // is what a row needs for a title and a time under it at this type size
    // and no more, which is six or seven channels -- enough to scan without
    // the rows becoming a list of hairlines.
    var rowHeight: CGFloat { 92 * slotWidth / 245 }
}

private struct GuideLayoutKey: EnvironmentKey {
    static let defaultValue = GuideLayout(width: 1800)
}

private extension EnvironmentValues {
    var guideLayout: GuideLayout {
        get { self[GuideLayoutKey.self] }
        set { self[GuideLayoutKey.self] = newValue }
    }
}

private func guideTimelineAnchor(_ date: Date) -> Date {
    let calendar = Calendar.current
    var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    components.minute = ((components.minute ?? 0) / 30) * 30
    components.second = 0
    let floor = calendar.date(from: components) ?? date
    return calendar.date(byAdding: .minute, value: -30, to: floor) ?? floor
}

private struct GuideGridFocus: Hashable {
    let streamID: Int
    let programStart: Date?
}

/// Where the remote is taking focus in the guide, and which rows exist.
///
/// A class, and so not observed: it changes with every press and every row
/// scrolled past, and redrawing the guide for either would be work for
/// nothing.
private final class GuideNavigation {
    var builtRows: Set<Int> = []
    /// The list of channels, as last drawn.
    var scroll: ScrollViewProxy?
    private var target: GuideGridFocus?
    private var sentAt: TimeInterval = 0
    /// The rows focus may pass through on its way: from the row it was on
    /// when the presses began to the one they are taking it to.
    private var rows: ClosedRange<Int>?
    private var origin = 0

    /// The last time focus went from one cell to another.
    private var lastMove: (from: GuideGridFocus, to: GuideGridFocus, at: TimeInterval)?

    func clearTarget() {
        target = nil
        rows = nil
    }

    func focusMoved(from old: GuideGridFocus?, to new: GuideGridFocus?) {
        guard let old, let new, old != new else {
            lastMove = nil
            return
        }
        lastMove = (old, new, ProcessInfo.processInfo.systemUptime)
    }

    /// The cell focus left for `cell` a moment ago, if it has only just
    /// arrived: soon enough that it came with the press now being handled.
    func justLeft(for cell: GuideGridFocus) -> GuideGridFocus? {
        guard let lastMove, lastMove.to == cell,
              ProcessInfo.processInfo.systemUptime - lastMove.at < 0.2 else { return nil }
        return lastMove.from
    }

    /// - Parameters:
    ///   - row: the target's row.
    ///   - from: the row focus is on now.
    func heading(to focus: GuideGridFocus, row: Int, from: Int) {
        if headingTo() == nil { origin = from }
        target = focus
        rows = min(origin, row)...max(origin, row)
        sentAt = ProcessInfo.processInfo.systemUptime
    }

    /// Where the last press sent focus, while it may still be on its way.
    /// After that, the focused cell itself is where a press starts.
    func headingTo() -> GuideGridFocus? {
        guard ProcessInfo.processInfo.systemUptime - sentAt < 0.45 else { return nil }
        return target
    }

    /// Focus has landed on `row`. A row off the way the presses were taking
    /// it means something else moved it -- a swipe the focus engine carried
    /// further than the presses went -- and the presses' target is let go.
    /// Kept, it pulled focus back a few rows once that row was built, or
    /// the next press started from it.
    func landed(on row: Int) {
        guard target != nil, let rows, !rows.contains(row) else { return }
        clearTarget()
    }
}

/// What an empty list says, where the remote can rest. It is drawn
/// focused when it is: it used to take focus without showing it, so the
/// remote seemed to have gone nowhere and Down to do nothing.
private struct GuideEmptyMessage: View {
    let title: String
    let symbol: String
    let gridFocus: FocusState<GuideGridFocus?>.Binding
    let focus: GuideFocusModel
    let onAppear: () -> Void
    private static let focusID = GuideGridFocus(streamID: -1, programStart: nil)
    private var isFocused: Bool { focus.current == Self.focusID }

    var body: some View {
        let shape = Capsule()
        Label(title, systemImage: symbol)
            .font(.inter(22, .medium))
            .foregroundStyle(isFocused ? GuidePalette.text : GuidePalette.secondary)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background { if isFocused { shape.fill(GuidePalette.raised) } }
            .lineupFocusLight(isFocused, in: shape)
            // Reached from anywhere above it: the whole width of the guide,
            // as a row of channels is.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .focusable().focused(gridFocus, equals: Self.focusID).focusEffectDisabled()
            .animation(.easeOut(duration: 0.14), value: isFocused)
            .task {
                await Task.yield()
                onAppear()
            }
    }
}

// Only the first reachable cell receives a directional handler. Other cells
// remain entirely under the native tvOS focus engine's control.
private struct GuideLeftBoundary: ViewModifier {
    let enabled: Bool
    let onOpen: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.onMoveCommand { direction in
                if direction == .left { onOpen() }
            }
        } else {
            content
        }
    }
}

private struct GuideChannelRow: View, Equatable {
    /// What the row is drawn from. Its actions are left out: they do the
    /// same thing for the same channel however many times they are made.
    /// Focus reaches the cells on its own, and the layout and the favourite
    /// star through the environment and the library.
    nonisolated static func == (lhs: GuideChannelRow, rhs: GuideChannelRow) -> Bool {
        lhs.stream == rhs.stream && lhs.visiblePrograms == rhs.visiblePrograms
            && lhs.favoritesMode == rhs.favoritesMode && lhs.now == rhs.now
            && (lhs.multiviewPrimaryID == lhs.stream.id) == (rhs.multiviewPrimaryID == rhs.stream.id)
    }

    @Environment(\.guideLayout) private var layout
    @Environment(SportsLibrary.self) private var library
    let stream: XtreamStream
    let visiblePrograms: [CurrentProgram]
    let favoritesMode: Bool
    let now: Date
    let gridFocus: FocusState<GuideGridFocus?>.Binding
    let focus: GuideFocusModel
    let multiviewPrimaryID: Int?
    let onPlay: () -> Void
    let onStartMultiview: () -> Void
    let onReorderFavorites: () -> Void
    /// The programme on now from its start, and the channel's past
    /// programmes: for a channel the provider records.
    let onStartOver: () -> Void
    let onCatchUp: () -> Void
    let onMoveFocus: (MoveCommandDirection, GuideGridFocus) -> Bool
    let onFocusProgram: (CurrentProgram) -> Void
    var body: some View {
        // Worked out once for the row rather than for each of its cells.
        let anchor = guideTimelineAnchor(now)
        let quality = guideQuality(stream)
        let logoURL = LineupArt.resolvedURL(stream.streamIcon)
        HStack(spacing: 0) {
            GuideChannelArtwork(stream: stream, isFavorite: !favoritesMode && library.isFavorite(stream))
                .frame(width: layout.channelWidth - 10, height: layout.rowHeight - 8)
                .background {
                    LineupChannelArtworkTint(url: logoURL, width: 150, fallback: GuidePalette.rail)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.vertical, 4)
                .padding(.trailing, 10)

            ZStack(alignment: .leading) {
                if visiblePrograms.isEmpty {
                    let focusID = GuideGridFocus(streamID: stream.id, programStart: nil)
                    GuideProgramCell(program: nil, empty: stream.name, subtitle: "Program guide not available", logoURL: logoURL, quality: quality, now: now, anchor: anchor, showsTime: true, onPlay: onPlay, onFocus: {}, gridFocus: gridFocus, focus: focus, focusID: focusID, onMove: { onMoveFocus($0, focusID) })
                        .frame(width: layout.slotWidth - 6, alignment: .leading)
                } else {
                    ForEach(visiblePrograms.indices, id: \.self) { index in
                        let program = visiblePrograms[index]
                        let width = guideProgramWidth(program, anchor: anchor, layout: layout)
                        let focusID = GuideGridFocus(streamID: stream.id, programStart: program.start)
                        GuideProgramCell(program: program, empty: "", subtitle: "", logoURL: logoURL, quality: quality, now: now, anchor: anchor, showsTime: width >= 110, onPlay: onPlay, onFocus: { onFocusProgram(program) }, gridFocus: gridFocus, focus: focus, focusID: focusID, onMove: { onMoveFocus($0, focusID) })
                            .frame(width: width, alignment: .leading)
                            .clipped()
                            .offset(x: guideProgramX(program, anchor: anchor, layout: layout))
                    }
                }
            }
            .frame(width: layout.slotWidth * CGFloat(guideVisibleSlotCount), alignment: .leading)
            .clipped()
        }
        .padding(.horizontal, GuideLayout.inset)
        .frame(width: layout.width, height: layout.rowHeight, alignment: .leading)
        // Multiview's first channel keeps a white frame while the second is
        // chosen, so it is never mistaken for where the remote is.
        .overlay {
            if multiviewPrimaryID == stream.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(GuidePalette.text, lineWidth: 2)
                    .padding(.horizontal, 8)
            }
        }
        .contentShape(Rectangle())
        .tvHoldMenu(stream.name, symbol: "tv") {
            var items: [TVChoice] = []
            if stream.hasCatchUp {
                items.append(TVChoice("Start Over", symbol: "backward.end") { onStartOver() })
                items.append(TVChoice("Catch Up", symbol: "clock.arrow.circlepath") { onCatchUp() })
            }
            let first = multiviewPrimaryID == stream.id
            items.append(TVChoice(first ? "First Multiview Channel" : "Start Multiview", symbol: "rectangle.split.2x1",
                                  isEnabled: !first) { onStartMultiview() })
            if favoritesMode {
                items.append(TVChoice("Reorder Favorites", symbol: "arrow.up.arrow.down") { onReorderFavorites() })
                items.append(TVChoice("Move Up", symbol: "arrow.up",
                                      isEnabled: library.canMoveFavorite(stream, offset: -1)) {
                    library.moveFavorite(stream, offset: -1)
                })
                items.append(TVChoice("Move Down", symbol: "arrow.down",
                                      isEnabled: library.canMoveFavorite(stream, offset: 1)) {
                    library.moveFavorite(stream, offset: 1)
                })
                items.append(TVChoice("Remove from Favorites", symbol: "star.slash", isDestructive: true) {
                    library.removeFavorite(stream)
                })
            } else if library.isFavorite(stream) {
                items.append(TVChoice("Reorder Favorites", symbol: "arrow.up.arrow.down") { onReorderFavorites() })
                items.append(TVChoice("Remove from Favorites", symbol: "star.slash", isDestructive: true) {
                    library.removeFavorite(stream)
                })
            } else {
                items.append(TVChoice("Add to Favorites", symbol: "star") { library.addFavorite(stream) })
            }
            return items
        }
    }
}

/// A channel-first alternative to the timeline. The logo occupies the tinted
/// rail and current programme details fill the matching dark row to its right.
private struct GuideChannelListRow: View, Equatable {
    /// As the grid's rows: what is drawn, not the actions.
    nonisolated static func == (lhs: GuideChannelListRow, rhs: GuideChannelListRow) -> Bool {
        lhs.stream == rhs.stream && lhs.program == rhs.program && lhs.now == rhs.now
            && lhs.quality == rhs.quality && lhs.favoritesMode == rhs.favoritesMode
            && (lhs.multiviewPrimaryID == lhs.stream.id) == (rhs.multiviewPrimaryID == rhs.stream.id)
    }

    @Environment(\.guideLayout) private var layout
    @Environment(SportsLibrary.self) private var library
    let stream: XtreamStream
    let program: CurrentProgram?
    let now: Date
    let quality: String?
    let favoritesMode: Bool
    let gridFocus: FocusState<GuideGridFocus?>.Binding
    let focus: GuideFocusModel
    let multiviewPrimaryID: Int?
    let onPlay: () -> Void
    let onStartMultiview: () -> Void
    let onReorderFavorites: () -> Void
    let onStartOver: () -> Void
    let onCatchUp: () -> Void
    let onMoveFocus: (MoveCommandDirection, GuideGridFocus) -> Bool
    let onFocus: () -> Void

    private var focusID: GuideGridFocus { GuideGridFocus(streamID: stream.id, programStart: nil) }
    private var isFocused: Bool { focus.current == focusID }
    private var logoWidth: CGFloat { layout.listChannelWidth }
    private var rowHeight: CGFloat { min(128, max(106, layout.rowHeight * 0.9)) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let programTitle = program.map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "Program guide not available"
        HStack(spacing: 0) {
            ZStack {
                LineupChannelArtworkTint(url: LineupArt.resolvedURL(stream.streamIcon),
                                         width: 150, fallback: GuidePalette.rail)
                GuideChannelArtwork(stream: stream, isFavorite: !favoritesMode && library.isFavorite(stream))
            }
            .frame(width: logoWidth, height: rowHeight)
            .clipShape(shape)

            VStack(alignment: .leading, spacing: 9) {
                Text(programTitle)
                    .font(.inter(28, .semibold))
                    .foregroundStyle(program == nil ? GuidePalette.channelText.opacity(0.7) : GuidePalette.rowText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 12) {
                    if let program {
                        if program.start <= now && now < program.end {
                            HStack(spacing: 7) {
                                GuideLiveDot(size: 8)
                                Text("LIVE").foregroundStyle(LineupStyle.liveStatus)
                            }
                        } else {
                            Text(guideTimeRange(program)).foregroundStyle(GuidePalette.channelText)
                        }
                        if program.isNew == true { GuideTinyBadge(title: "NEW") }
                    }
                    if let quality { GuideTinyBadge(title: quality) }
                }
                .font(.inter(16, .heavy)).tracking(0.5)
                .foregroundStyle(GuidePalette.channelText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .background(GuidePalette.background.opacity(0.45))
        }
        .padding(.horizontal, GuideLayout.inset)
        .frame(width: layout.width, height: rowHeight, alignment: .leading)
        .background(GuidePalette.rail, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.045), lineWidth: 1))
        .lineupFocusLayer(isFocused, in: shape, lifts: false)
        .contentShape(shape)
        .focusable().focused(gridFocus, equals: focusID).focusEffectDisabled()
        .tvSelectAction(onPlay)
        // The press is the guide's once it moves focus itself. Asked whether
        // focus had changed, it said no -- focus changes after this returns --
        // and the iPhone remote moved focus a second time on top.
        .tvRemoteTrackFocus(isFocused, select: onPlay, move: { dir in
            guard dir == .up || dir == .down else { return false }
            return onMoveFocus(dir, focusID)
        })
        .onMoveCommand { _ = onMoveFocus($0, focusID) }
        .onChange(of: isFocused) { _, focused in if focused { onFocus() } }
        .modifier(GuideChannelListMenu(stream: stream, favoritesMode: favoritesMode,
                                       isPrimary: multiviewPrimaryID == stream.id,
                                       onReorderFavorites: onReorderFavorites,
                                       onStartOver: onStartOver, onCatchUp: onCatchUp,
                                       onStartMultiview: onStartMultiview))
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stream.name), \(program?.title ?? "program guide not available")\(library.isFavorite(stream) ? ", favorite" : "")")
    }
}

/// Keep the Guide's long-press actions identical in List and TV Guide modes.
private struct GuideChannelListMenu: ViewModifier {
    @Environment(SportsLibrary.self) private var library
    let stream: XtreamStream
    let favoritesMode: Bool
    let isPrimary: Bool
    let onReorderFavorites: () -> Void
    let onStartOver: () -> Void
    let onCatchUp: () -> Void
    let onStartMultiview: () -> Void

    func body(content: Content) -> some View {
        content.tvHoldMenu(stream.name, symbol: "tv") {
            var items: [TVChoice] = []
            if stream.hasCatchUp {
                items.append(TVChoice("Start Over", symbol: "backward.end", action: onStartOver))
                items.append(TVChoice("Catch Up", symbol: "clock.arrow.circlepath", action: onCatchUp))
            }
            items.append(TVChoice(isPrimary ? "First Multiview Channel" : "Start Multiview",
                                  symbol: "rectangle.split.2x1", isEnabled: !isPrimary,
                                  action: onStartMultiview))
            if favoritesMode {
                items.append(TVChoice("Reorder Favorites", symbol: "arrow.up.arrow.down", action: onReorderFavorites))
                items.append(TVChoice("Move Up", symbol: "arrow.up",
                                      isEnabled: library.canMoveFavorite(stream, offset: -1)) {
                    library.moveFavorite(stream, offset: -1)
                })
                items.append(TVChoice("Move Down", symbol: "arrow.down",
                                      isEnabled: library.canMoveFavorite(stream, offset: 1)) {
                    library.moveFavorite(stream, offset: 1)
                })
                items.append(TVChoice("Remove from Favorites", symbol: "star.slash", isDestructive: true) {
                    library.removeFavorite(stream)
                })
            } else if library.isFavorite(stream) {
                items.append(TVChoice("Reorder Favorites", symbol: "arrow.up.arrow.down", action: onReorderFavorites))
                items.append(TVChoice("Remove from Favorites", symbol: "star.slash", isDestructive: true) {
                    library.removeFavorite(stream)
                })
            } else {
                items.append(TVChoice("Add to Favorites", symbol: "star") { library.addFavorite(stream) })
            }
            return items
        }
    }
}

/// A channel as the guide names it: its logo, its name under it, and a small
/// star in the corner if it is a favourite, as on the phone. Where there is no
/// logo, a quiet television mark holds its place so every name sits on the
/// same line.
private struct GuideChannelArtwork: View {
    let stream: XtreamStream
    let isFavorite: Bool

    var body: some View {
        VStack(spacing: 6) {
            LineupArtView(url: LineupArt.resolvedURL(stream.streamIcon), width: 120) { loaded in
                if let image = loaded {
                    image.resizable().scaledToFit()
                } else {
                    Image(systemName: "tv")
                        .font(.system(size: 20, weight: .regular, design: .rounded))
                        .foregroundStyle(GuidePalette.secondary)
                }
            }
            .transaction { $0.animation = nil }
            .frame(width: 120, height: 36)
            Text(stream.name)
                .font(.inter(16, .semibold))
                .foregroundStyle(GuidePalette.channelText)
                .lineLimit(1).minimumScaleFactor(0.8)
                .allowsTightening(true)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.22))
                    .padding(9)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Remote-friendly freeform ordering: select a channel to pick it up, focus any
/// destination, then select again to drop it at that position.
private struct TVFavoritesOrderView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var pickedStreamID: Int?
    @FocusState private var focusedStreamID: Int?

    private var favorites: [XtreamStream] {
        library.guideStreams(categoryID: nil, favoritesOnly: true, query: "")
    }

    var body: some View {
        ZStack {
            LineupPresentationStyle.ground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .center, spacing: 32) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("YOUR CHANNELS")
                            .font(.inter(13, .heavy)).tracking(0.6)
                            .foregroundStyle(LineupPresentationStyle.secondary)
                        Text("Arrange Favorites")
                            .font(.inter(46, .bold))
                        Text(instruction)
                            .font(.inter(.title3))
                            .foregroundStyle(LineupPresentationStyle.secondary)
                            .contentTransition(.opacity)
                    }
                    Spacer()
                    HStack(spacing: 10) {
                        Label("\(favorites.count) FAVORITES", systemImage: "star.fill")
                            .font(.inter(.caption, .bold)).tracking(1.2)
                            .padding(.horizontal, 16).frame(height: 46)
                            .nullGlass(clear: true, cornerRadius: 23)
                        TVReorderDoneButton { dismiss() }
                    }
                }

                Group {
                    if favorites.isEmpty {
                        LineupUnavailableView("No favorites", systemImage: "star",
                            description: Text("Add channels to Favorites from the TV Guide."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 12) {
                                    ForEach(Array(favorites.enumerated()), id: \.element.id) { index, stream in
                                        favoriteRow(stream, position: index + 1)
                                            .id(stream.id)
                                    }
                                }
                                .padding(.horizontal, 28).padding(.vertical, 26)
                            }
                            .scrollClipDisabled()
                            .onChange(of: focusedStreamID) { _, streamID in
                                guard let streamID else { return }
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                    proxy.scrollTo(streamID, anchor: .center)
                                }
                            }
                        }
                    }
                }
                .background(GuidePalette.rail, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(GuidePalette.line, lineWidth: 1))
            }
            .padding(.horizontal, 86).padding(.vertical, 58)
        }
        .foregroundStyle(LineupStyle.lightPurple)
        .task {
            if focusedStreamID == nil { focusedStreamID = favorites.first?.id }
        }
        .onExitCommand {
            if pickedStreamID != nil { pickedStreamID = nil }
            else { dismiss() }
        }
    }

    private var instruction: String {
        if let pickedStreamID, let stream = favorites.first(where: { $0.id == pickedStreamID }) {
            return "Moving \(stream.name)  ·  Choose any destination and press Select to place it."
        }
        return "Select a channel, move anywhere in the list, then Select again to place it."
    }

    private func favoriteRow(_ stream: XtreamStream, position: Int) -> some View {
        let isPicked = pickedStreamID == stream.id
        let isFocused = focusedStreamID == stream.id
        return HStack(spacing: 22) {
            ZStack {
                Circle().fill(isPicked ? LineupPresentationStyle.text : LineupPresentationStyle.row)
                Text("\(position)").font(.interDigits(.callout, .bold))
                    .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 4)
                    .foregroundStyle(isPicked ? GuidePalette.background : LineupPresentationStyle.secondary)
            }
            .frame(width: 44, height: 44)
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LineupPresentationStyle.row.opacity(0.82))
                LineupArtView(url: LineupArt.resolvedURL(stream.streamIcon), width: 100) { loaded in
                    if let image = loaded {
                        image.resizable().scaledToFit().padding(10)
                    } else {
                        Image(systemName: "tv").foregroundStyle(LineupPresentationStyle.secondary)
                    }
                }
                .transaction { $0.animation = nil }
            }
            .frame(width: 100, height: 60)
            VStack(alignment: .leading, spacing: 5) {
                Text(stream.name).font(.inter(.title3, .semibold)).lineLimit(1)
                Text(isPicked ? "Ready to move" : "Favorite channel")
                    .font(.inter(.caption)).foregroundStyle(LineupPresentationStyle.secondary)
            }
            Spacer()
            if isPicked {
                Label("PICKED UP", systemImage: "hand.draw.fill")
                    .font(.inter(.caption, .bold)).tracking(1.2)
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(LineupStyle.lightPurple, in: Capsule())
                    .foregroundStyle(GuidePalette.background)
            } else if pickedStreamID != nil && isFocused {
                Label("PLACE HERE", systemImage: "arrow.down.to.line")
                    .font(.inter(.caption, .bold)).tracking(1.2)
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(LineupStyle.lightPurple.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 88)
        .background(isPicked ? GuidePalette.raised : GuidePalette.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
            isPicked ? LineupPresentationStyle.text : LineupStyle.line,
            lineWidth: isPicked ? 2 : 1
        ))
        .lineupFocusLayer(isFocused && !isPicked, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
            if pickedStreamID != nil && isFocused && !isPicked {
                Capsule().fill(LineupPresentationStyle.text).frame(width: 4, height: 44).offset(x: -2)
            }
        }
        .contentShape(Rectangle())
        .focusable()
        .focused($focusedStreamID, equals: stream.id)
        .focusEffectDisabled()
        .onTapGesture { select(stream) }
        // Smaller than either standard step, and deliberately so: these cells
        // sit shoulder to shoulder in a grid, and a card step here would push
        // one over its neighbours rather than above them.
        .scaleEffect(isPicked ? 1.025 : (isFocused ? 1.012 : 1))
        .offset(y: isPicked ? -3 : 0)
        .lineupShadow(.lifted, on: isPicked || isFocused)
        .zIndex(isPicked ? 2 : (isFocused ? 1 : 0))
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: isPicked)
    }

    private func select(_ stream: XtreamStream) {
        guard let pickedStreamID else {
            self.pickedStreamID = stream.id
            return
        }
        guard pickedStreamID != stream.id else {
            self.pickedStreamID = nil
            return
        }
        guard let source = favorites.firstIndex(where: { $0.id == pickedStreamID }),
              let destination = favorites.firstIndex(where: { $0.id == stream.id }) else {
            self.pickedStreamID = nil
            return
        }
        library.moveFavorites(favorites, fromOffsets: IndexSet(integer: source),
            toOffset: destination > source ? destination + 1 : destination)
        self.pickedStreamID = nil
        focusedStreamID = pickedStreamID
    }
}

private struct TVReorderDoneButton: View {
    @FocusState private var focused: Bool
    let action: () -> Void

    var body: some View {
        Label("Done", systemImage: "checkmark")
            .font(.inter(.callout, .semibold))
            .padding(.horizontal, 22).frame(height: 48)
            .background(LineupPresentationStyle.card, in: Capsule())
            .foregroundStyle(LineupPresentationStyle.text)
            .overlay(Capsule().strokeBorder(LineupStyle.line, lineWidth: 1))
            .lineupFocusLayer(focused, in: Capsule(), lifts: false)
            .contentShape(Capsule())
            .focusable().focused($focused).focusEffectDisabled()
            .tvSelectAction(action)
            .focusLift(focused, scale: LineupStyle.controlLift)
    }
}

private func guideProgramX(_ program: CurrentProgram, anchor: Date, layout: GuideLayout) -> CGFloat {
    let visibleStart = max(program.start, anchor)
    return max(0, CGFloat(visibleStart.timeIntervalSince(anchor) / 1800) * layout.slotWidth)
}

private func guideProgramWidth(_ program: CurrentProgram, anchor: Date, layout: GuideLayout) -> CGFloat {
    let windowEnd = anchor.addingTimeInterval(Double(guideVisibleSlotCount) * 1800)
    let visibleStart = max(program.start, anchor)
    let visibleEnd = min(program.end, windowEnd)
    let durationWidth = CGFloat(max(0, visibleEnd.timeIntervalSince(visibleStart)) / 1800) * layout.slotWidth
    return max(1, durationWidth - 6)
}

/// A programme block spans its full scheduled time. Elapsed time adds a wash
/// over the card so the rest of the programme still reads as part of the grid.
///
/// Every cell on screen is asked again each time the remote moves, since
/// each has to say whether it is the one in focus. What it shows is a view
/// of its own (`GuideProgramFace`) that only its programme and the time
/// change, so a move costs each cell a comparison and the two that changed
/// a light, not thirty titles and time ranges set again.
private struct GuideProgramCell: View {
    let program: CurrentProgram?
    let empty: String
    var subtitle: String = ""
    let logoURL: URL?
    let quality: String?
    let now: Date
    /// Where the grid's first column starts.
    let anchor: Date
    let showsTime: Bool
    let onPlay: () -> Void
    let onFocus: () -> Void
    let gridFocus: FocusState<GuideGridFocus?>.Binding
    let focus: GuideFocusModel
    let focusID: GuideGridFocus
    let onMove: (MoveCommandDirection) -> Bool
    private var isFocused: Bool { focus.current == focusID }

    private var isOnNow: Bool {
        guard let program else { return false }
        return program.start <= now && now < program.end
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        GuideProgramFace(program: program, empty: empty, subtitle: subtitle, logoURL: logoURL, quality: quality, now: now, anchor: anchor,
                         showsTime: showsTime)
            .equatable()
        // Cells sit edge to edge, so the one in focus can't rise. It lights up
        // further than a row does, past the wash of a programme's elapsed
        // time, with a hairline to say where it ends.
        .overlay {
            if isFocused {
                ZStack {
                    shape.fill(LineupStyle.focusLightFlush)
                    shape.strokeBorder(LineupStyle.focusHairline, lineWidth: LineupStyle.focusHairlineWidth)
                }
                .allowsHitTesting(false)
            }
        }
        .zIndex(isFocused ? 2 : 0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .contentShape(Rectangle()).focusable().focused(gridFocus, equals: focusID).focusEffectDisabled().tvSelectAction(onPlay)
        .tvRemoteTrackFocus(isFocused, select: onPlay, move: onMove)
        .onMoveCommand { _ = onMove($0) }
        .accessibilityValue(isOnNow ? "On now" : "")
        // Keep the focused block in timeline coordinates so its fill stays aligned.
        .onChange(of: isFocused) { _, focused in if focused { onFocus() } }
    }
}

/// What a programme block shows: its title, its times, and how far it has
/// run. Nothing here knows where the remote is.
private struct GuideProgramFace: View, Equatable {
    @Environment(\.guideLayout) private var layout
    let program: CurrentProgram?
    let empty: String
    let subtitle: String
    let logoURL: URL?
    let quality: String?
    let now: Date
    let anchor: Date
    let showsTime: Bool

    nonisolated static func == (lhs: GuideProgramFace, rhs: GuideProgramFace) -> Bool {
        lhs.program == rhs.program && lhs.empty == rhs.empty && lhs.subtitle == rhs.subtitle
            && lhs.logoURL == rhs.logoURL && lhs.quality == rhs.quality
            && lhs.now == rhs.now && lhs.anchor == rhs.anchor && lhs.showsTime == rhs.showsTime
    }

    private var isOnNow: Bool {
        guard let program else { return false }
        return program.start <= now && now < program.end
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if let program {
                HStack(spacing: 8) {
                    if isOnNow {
                        Text("NOW")
                            .font(.inter(13, .heavy)).tracking(0.5)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.90, green: 0.14, blue: 0.18), in: Capsule())
                    }
                    Text(program.title.isEmpty ? "Untitled" : program.title)
                        .font(.inter(22, .semibold))
                        .foregroundStyle(isOnNow ? .white : Color.white.opacity(0.90))
                        .lineLimit(1)
                    if showsTime && program.isNew == true {
                        Text("New")
                            .font(.inter(14, .semibold))
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                }
                if showsTime {
                    Text(guideTimeRange(program))
                        .font(.interDigits(17, .medium))
                        .foregroundStyle(Color.white.opacity(isOnNow ? 0.82 : 0.62))
                        .lineLimit(1)
                }
            } else {
                Text(empty)
                    .font(.inter(21, .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.inter(16, .medium))
                        .foregroundStyle(Color.white.opacity(0.54))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, showsTime ? 14 : 6).padding(.top, 12).padding(.bottom, 10)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: layout.rowHeight - 8, alignment: .topLeading)
        .background {
            ZStack(alignment: .leading) {
                if let program, isOnNow {
                    // Channel-brand tinted live cell with bright elapsed fill left of the NOW line.
                    ZStack(alignment: .leading) {
                        LineupChannelArtworkTint(url: logoURL, width: 150, fallback: GuidePalette.surface)
                            .overlay(Color.black.opacity(0.42))
                        GeometryReader { geometry in
                            let played = GuideProgress.playedWidth(
                                start: program.start, end: program.end, now: now,
                                visibleStart: anchor,
                                pointsPerSecond: Double(layout.slotWidth) / 1800,
                                cellWidth: Double(geometry.size.width))
                            LineupChannelArtworkTint(url: logoURL, width: 150, fallback: GuidePalette.surface)
                                .overlay(Color.white.opacity(0.16))
                                .frame(width: CGFloat(played), height: geometry.size.height)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    shape.fill(Color.black.opacity(program == nil ? 0.36 : 0.24))
                        .overlay(shape.fill(Color.white.opacity(0.06)))
                }
            }
            .clipShape(shape)
        }
        .clipShape(shape)
    }
}

/// Full-screen dynamic ambient wash driven by the focused channel's logo color.
private struct TVGuideDynamicBackdrop: View {
    let focus: GuideFocusModel
    let browsing: Bool
    let fallbackStream: XtreamStream?

    var body: some View {
        // Dynamic takes the channel's colour; Black and a theme's own don't.
        if browsing || LineupBackgroundTheme.current != .dynamic {
            GuidePalette.background
        } else {
            let stream = focus.item?.stream ?? fallbackStream
            let logoURL = LineupArt.resolvedURL(stream?.streamIcon)
            ZStack {
                LineupChannelArtworkTint(url: logoURL, width: 150, fallback: GuidePalette.background)
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.08), location: 0.0),
                        .init(color: Color.clear, location: 0.34),
                        .init(color: Color.black.opacity(0.32), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .animation(.easeInOut(duration: 0.42), value: stream?.id)
        }
    }
}

/// Continuous red vertical playhead running straight down through the TV Guide grid.
private struct TVGuideNowPlayhead: View {
    let x: CGFloat

    var body: some View {
        GeometryReader { bounds in
            Rectangle()
                .fill(Color(red: 0.94, green: 0.18, blue: 0.20))
                .frame(width: 3, height: bounds.size.height)
                .shadow(color: Color(red: 0.94, green: 0.18, blue: 0.20).opacity(0.55), radius: 5)
                .position(x: x, y: bounds.size.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// On air, as the app's small red dot.
private struct GuideLiveDot: View {
    var size: CGFloat = 10

    var body: some View {
        PulsingLiveDot(size: size)
    }
}

/// The dot and the word, for the preview of a programme on now.
private struct GuideLiveTag: View {
    var body: some View {
        HStack(spacing: 7) {
            GuideLiveDot(size: 10)
            Text("LIVE")
                .font(.inter(14, .heavy)).tracking(0.6)
                .foregroundStyle(LineupStyle.liveStatus)
        }
    }
}

private struct GuideProgressBar: View {
    let progress: CGFloat

    var body: some View {
        LineupProgressBar(value: Double(progress), height: 10)
    }
}
