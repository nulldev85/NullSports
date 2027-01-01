import SwiftUI
import Foundation
import Observation

struct RootView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @Environment(\.scenePhase) private var scenePhase
    /// Watched so the app's tint follows the accent; the tabs below redraw
    /// themselves for it.
    @AppStorage(LineupAccent.storageKey) private var accent = LineupAccent.red.hex
    #if os(iOS)
    /// An Apple TV's setup code, opened from the Camera app.
    @State private var incomingSetup: DeviceSetupPairing?
    #endif

    var body: some View {
        Group {
            if (library.hasProfile || media.hasProfile) && !DeviceSetupHold.shared.keepsWelcome {
                MainView()
            } else {
                #if os(iOS)
                MobileWelcomeView().lineupAccentScope(accent)
                #else
                InitialSourceSetupView().lineupAccentScope(accent)
                #endif
            }
        }
        .foregroundStyle(LineupStyle.text)
        .tint(LineupStyle.highlight)
        .background(LineupStyle.background.ignoresSafeArea())
        #if os(iOS)
        .onOpenURL { url in
            if url.host == "external-playback-return" {
                Task { await ExternalPlaybackTracker.shared.handleReturn(media: media) }
                return
            }
            if let pairing = DeviceSetupPairing(url: url) { incomingSetup = pairing }
        }
        .lineupSheet(item: $incomingSetup) { pairing in
            MobileDeviceSetupSheet(pairing: pairing).environment(library).environment(media)
        }
        #endif
        #if os(tvOS)
        .onOpenURL { url in
            if url.host == "external-playback-return" {
                Task { await ExternalPlaybackTracker.shared.handleReturn(media: media) }
            }
        }
        // Every focusable surface in this app draws its own focus -- a filled
        // background, a lift, a border. tvOS's plate was drawn on top of that,
        // sized to the whole control, so anything that missed a local
        // focusEffectDisabled() carried a second, much larger frame. Disabling
        // it here covers the whole tree, including controls added later, rather
        // than relying on every call site to remember.
        .focusEffectDisabled()
        // Again once there is a window: the pass in the app's initialiser runs
        // before any tab bar exists, and the bar's own font is read off a label
        // it has laid out.
        .onAppear {
            applyLineupTabBarTheme()
            // Every moment the screen stands still, kept for Settings.
            FrameStallMonitor.shared.refresh = library.refreshProgress
            FrameStallMonitor.shared.start()
        }
        #endif
        .task {
            guard library.hasProfile else { return }
            if library.streams.isEmpty { await library.bootstrap() }
            else { library.refreshSchedule() }
        }
        .task {
            // Warm Library shelves & MDBList in the background right after the
            // opening Sports frame renders so switching to Library or Search is
            // already populated and ready.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            media.loadShelvesIfNeeded()
            media.loadMDBListIntegrationIfNeeded()
            TabWarmup.shared.start(library: library, media: media)
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            await AppSearchGenreArtworkStore.shared.loadIfNeeded(using: media)
        }
        #if os(iOS)
        .onChange(of: scenePhase, initial: true) { _, phase in
            library.setPreparationSuspended(phase == .background)
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            TabWarmup.shared.scenePhaseChanged(phase)
            if phase == .active && library.hasProfile && !library.streams.isEmpty {
                library.refreshSchedule()
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                library.refreshProviderIfNeeded()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if library.hasProfile { library.refreshSchedule() }
        }
        // Every refresh of the scores is looked at for the viewer's teams:
        // a game starting, close at the end, or going to overtime is held
        // for a player to show over the picture.
        .onChange(of: library.gamesRevision, initial: true) {
            let games = library.followedTeams.isEmpty ? [] : library.gamesByLeague.values.flatMap { $0 }
            GameAlertCenter.shared.observe(games, isFollowing: library.isFollowing)
        }
        #if os(tvOS)
        .tvChoices("Couldn’t Connect", symbol: "exclamationmark.triangle",
                   isPresented: Binding(get: { library.errorMessage != nil },
                                        set: { if !$0 { library.errorMessage = nil } }),
                   message: library.errorMessage ?? "Unknown error", cancelTitle: "OK") { [] }
        #else
        .lineupChoices("Couldn’t Connect", symbol: "exclamationmark.triangle",
                       isPresented: Binding(get: { library.errorMessage != nil },
                                            set: { if !$0 { library.errorMessage = nil } }),
                       message: library.errorMessage ?? "Unknown error", cancelTitle: "OK") { [] }
        #endif
    }
}

#if os(tvOS)
/// Whether the tab bar is up, decided here rather than left to each page.
///
/// A title's page hides the bar for its full-screen artwork. Asked for by
/// the page itself, tvOS was left to put the bar back when the page went,
/// and now and then it did not: the bar stayed gone on every tab until the
/// app was relaunched. Tracking each page and stating the answer on
/// every tab means a page closing is a change of state the bar follows,
/// and the Library's own screen puts it back whenever it shows.
@MainActor @Observable
final class TVTabBarState {
    private(set) var hidden = false
    /// Incremented whenever focus leaves the Settings tab downward so Settings
    /// lands on its left category sidebar instead of the sub-settings column.
    var focusSettingsSidebar = 0
    /// The Library's shelves are showing, their artwork filling the screen:
    /// the Library's screen then starts at the top of the screen, under the
    /// tab bar, so the artwork reaches the top. Its artwork stopped under the
    /// tab bar otherwise -- the navigation it sits in cuts off anything above
    /// its own frame.
    var libraryFullBleed = false
    @ObservationIgnored private var pagesOpen: Set<UUID> = []

    func pageAppeared(_ id: UUID) { pagesOpen.insert(id); sync() }
    func pageDisappeared(_ id: UUID) { pagesOpen.remove(id); sync() }
    /// A tab's own screen is showing: no page is over it.
    func reset() { pagesOpen.removeAll(); sync() }

    private func sync() {
        let hide = !pagesOpen.isEmpty
        if hidden != hide { hidden = hide }
    }
}

private struct TVTabBarStateKey: EnvironmentKey {
    static let defaultValue: TVTabBarState? = nil
}

private struct TVTabIsActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var tvTabIsActive: Bool {
        get { self[TVTabIsActiveKey.self] }
        set { self[TVTabIsActiveKey.self] = newValue }
    }
    var tvTabBar: TVTabBarState? {
        get { self[TVTabBarStateKey.self] }
        set { self[TVTabBarStateKey.self] = newValue }
    }
}

/// How far below the top of its screen a tab's content starts, when its
/// screen runs up behind the tab bar.
private struct TVTabStripInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var tvTabStripInset: CGFloat {
        get { self[TVTabStripInsetKey.self] }
        set { self[TVTabStripInsetKey.self] = newValue }
    }
}

/// Takes the remote up to the tabs: what Back does at the top of a tab.
///
/// One object for as long as the app is up. A closure here was a new one each
/// time the remote moved along the tabs, and every screen that had been opened
/// was gone through again for it.
@MainActor
final class TVShowTabsAction {
    var perform: () -> Void = {}
    var handler: () -> Void { { self.perform() } }
}

private struct TVShowTabsKey: EnvironmentKey {
    static let defaultValue: TVShowTabsAction? = nil
}

extension EnvironmentValues {
    var tvShowTabs: TVShowTabsAction? {
        get { self[TVShowTabsKey.self] }
        set { self[TVShowTabsKey.self] = newValue }
    }
}

private struct TVBackToTabs: ViewModifier {
    @Environment(\.tvShowTabs) private var showTabs
    func body(content: Content) -> some View { content.onExitCommand(perform: showTabs?.handler) }
}

extension View {
    /// Back from a tab's own screen goes up to the tabs, as it did with the
    /// system's tab bar. Put on a tab's root screen, inside any navigation
    /// stack, so a page opened over it still goes back to the screen.
    func tvBackToTabs() -> some View { modifier(TVBackToTabs()) }
}

/// One of the tabs along the top.
private struct TVTabItem: Identifiable {
    let tag: Int
    let title: String
    let symbol: String
    let chosenSymbol: String
    var id: Int { tag }
}

/// The tabs along the top, drawn by Lineup rather than by tvOS, whose own bar
/// paints a white plate behind the tab the remote is on. Here, as everywhere
/// in the app, the tab under the remote rises, larger and with a shadow under
/// it; the chosen one is the bright one.
private struct TVTabStrip: View {
    let tabs: [TVTabItem]
    let selection: Int
    var focus: FocusState<Int?>.Binding
    let choose: (Int) -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 14) {
                ForEach(tabs) { tab in
                    let chosen = selection == tab.tag
                    let focused = focus.wrappedValue == tab.tag
                    HStack(spacing: 12) {
                        Image(systemName: chosen ? tab.chosenSymbol : tab.symbol)
                            .font(.system(size: 25, weight: .semibold))
                            .foregroundStyle(chosen ? LineupStyle.highlight : (focused ? Color.white : Color.white.opacity(0.55)))
                        // Always as wide as its bold self, so the tabs don't
                        // shift along as the remote passes over them.
                        Text(tab.title).font(.inter(26, .bold)).hidden()
                            .overlay {
                                Text(tab.title).font(.inter(26, chosen || focused ? .bold : .semibold)).fixedSize()
                            }
                    }
                    .foregroundStyle(chosen || focused ? Color.white : Color.white.opacity(0.58))
                    .padding(.horizontal, 26).padding(.vertical, 13)
                    .background {
                        if focused {
                            Capsule().fill(Color.white.opacity(0.24))
                        } else if chosen {
                            Capsule().fill(Color.white.opacity(0.11))
                        }
                    }
                    .overlay {
                        if chosen && !focused {
                            Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        }
                    }
                    .contentShape(Capsule())
                    .focusable()
                    .focused(focus, equals: tab.tag)
                    .focusEffectDisabled()
                    .tvSelectAction { choose(tab.tag) }
                    .tvRemoteTrackFocus(focused, select: { choose(tab.tag) })
                    .scaleEffect(focused ? 1.08 : 1)
                    .offset(y: focused ? -4 : 0)
                    .lineupShadow(.lifted, on: focused)
                    .zIndex(focused ? 1 : 0)
                    .animation(.spring(response: 0.16, dampingFraction: 0.84), value: focused)
                    .animation(.spring(response: 0.20, dampingFraction: 0.86), value: chosen)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.white.opacity(0.055), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            HStack(spacing: 12) {
                Image("LineupBrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text("LINEUP")
                    .font(.inter(22, .black)).tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.92))
            }
            .padding(.leading, 80)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.top, 22).padding(.bottom, 12)
        // Full-width focus section so pressing Up from left-aligned controls
        // (such as Sports' "All Sports" filter pill) always reaches the tabs.
        .focusSection()
        // Up into the tabs lands on the tab already chosen, not the one
        // nearest the card the remote left: that was often Library, and
        // landing on a tab opens it.
        .defaultFocus(focus, selection, priority: .userInitiated)
    }
}

private final class TVTabsLeft {
    var at: TimeInterval = 0
    /// The tab the remote was on when it left them.
    var from: Int?
    /// When it last came to a tab.
    var movedAt: TimeInterval = 0
}

/// How long the remote rests on a tab before its screen is brought up.
///
/// Bringing one up is the slowest thing the tabs do, and presses come 100 to
/// 200 milliseconds apart: any shorter than that and going back and forth
/// brought up each screen on the way, between one press and the next.
enum TVTabSettle {
    static let resting = 120
    static let gliding = 220
    /// Moving along can pass through no tab for an instant. Off the tabs for
    /// longer than this, the remote has gone down into the screen.
    static let gap = 40

    static func milliseconds(sinceLastMove elapsed: TimeInterval) -> Int {
        elapsed < 0.45 ? gliding : resting
    }
}

struct MainView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int
    @State private var remoteHandoff: TVRemoteHandoffRequest?
    @State private var tabBar = TVTabBarState()
    /// The tabs opened so far. Each is kept once opened, as the system's tab
    /// view kept them, so coming back to one finds it as it was left.
    @State private var opened: Set<Int>
    @FocusState private var tabFocus: Int?
    /// The tab bar's height, for the Library's screen to run up behind it.
    @State private var stripHeight: CGFloat = 0
    /// When the remote last left the tabs. Not observed: nothing is drawn
    /// from it.
    @State private var tabsLeft = TVTabsLeft()
    @State private var showTabs = TVShowTabsAction()
    @State private var settingsEntryTask: Task<Void, Never>?
    /// Short settle delay while gliding across top tabs so passing over
    /// TV Guide or Library never mounts/renders intermediate tabs on the
    /// main thread before the remote lands on its destination.
    @State private var tabSwitchTask: Task<Void, Never>?
    /// The accent chosen on the phone, which iCloud brings here: the tabs
    /// are drawn again in it when it changes, as the phone's are.
    @AppStorage(LineupAccent.storageKey) private var accent = LineupAccent.red.hex
    @AppStorage(LineupBackgroundTheme.storageKey) private var backgroundTheme = LineupBackgroundTheme.dynamic.rawValue
    @AppStorage(LineupFontChoice.storageKey) private var fontChoiceRaw = LineupFontChoice.sfRounded.rawValue

    private static let tabs = [
        TVTabItem(tag: 0, title: "Sports", symbol: "play.rectangle", chosenSymbol: "play.rectangle.fill"),
        TVTabItem(tag: 1, title: "TV Guide", symbol: "list.bullet.rectangle", chosenSymbol: "list.bullet.rectangle.fill"),
        TVTabItem(tag: 2, title: "Library", symbol: "play.square.stack", chosenSymbol: "play.square.stack.fill"),
        TVTabItem(tag: 4, title: "Search", symbol: "magnifyingglass", chosenSymbol: "magnifyingglass"),
        TVTabItem(tag: 3, title: "Settings", symbol: "person.crop.circle", chosenSymbol: "person.crop.circle.fill")
    ]

    private static func areNeighbours(_ one: Int, _ other: Int) -> Bool {
        guard let first = tabs.firstIndex(where: { $0.tag == one }),
              let second = tabs.firstIndex(where: { $0.tag == other }) else { return false }
        return abs(first - second) == 1
    }

    init(initialTab: Int = 0) {
        _selectedTab = State(initialValue: initialTab)
        _opened = State(initialValue: [initialTab])
    }

    var body: some View {
        // The tabs are Lineup's primary navigation, so they stay up; only a
        // title's page takes them away (`TVTabBarState`).
        VStack(spacing: 0) {
            if !tabBar.hidden {
                TVTabStrip(tabs: Self.tabs, selection: selectedTab, focus: $tabFocus) { tag in
                    tabSwitchTask?.cancel()
                    tabSwitchTask = nil
                    selectedTab = tag
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if abs(stripHeight - height) > 0.5 { stripHeight = height }
                }
                // Over the tab screens: the Library's runs up behind the
                // tabs, and must not be drawn over them.
                .zIndex(1)
            }
            TVTabPagesHost(
                tabs: Self.tabs,
                selectedTab: selectedTab,
                opened: opened,
                stripHeight: stripHeight,
                sportsUnderTabs: sportsUnderTabs,
                libraryUnderTabs: libraryUnderTabs,
                guideUnderTabs: guideUnderTabs,
                theme: "\(accent)|\(backgroundTheme)",
                fontChoiceRaw: fontChoiceRaw,
                activeProfileID: library.activeProfile?.id,
                selectedTabBinding: $selectedTab
            )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.easeInOut(duration: 0.25), value: tabBar.hidden)
        .environment(\.tvTabBar, tabBar)
        .environment(\.tvShowTabs, showTabs)
        // Every tab sits on the same plain ground under the same tabs.
        .background {
            LineupStyle.background.ignoresSafeArea()
        }
        // Moving along the tabs shows each one, as the system's tabs did.
        .onChange(of: tabFocus) { from, tab in
            let now = ProcessInfo.processInfo.systemUptime
            settingsEntryTask?.cancel()
            settingsEntryTask = nil
            tabSwitchTask?.cancel()
            tabSwitchTask = nil
            guard let tab else {
                tabsLeft.at = now
                tabsLeft.from = from
                guard let from else { return }
                guard from != selectedTab else { enterSettingsSidebar(from: from); return }
                // Down pressed before the tab had settled: bring it up now, so
                // focus enters the screen they aimed for. Only once the remote
                // is known to have left, or passing over a tab brought it up.
                let shown = selectedTab
                tabSwitchTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(TVTabSettle.gap))
                    guard !Task.isCancelled, tabFocus == nil, selectedTab == shown else { return }
                    selectedTab = from
                    enterSettingsSidebar(from: from)
                }
                return
            }
            let sinceLastMove = now - tabsLeft.movedAt
            tabsLeft.movedAt = now
            guard tab != selectedTab else { return }
            // Coming up from a tab's screen is never a choice of another
            // tab, wherever the focus engine put the remote; moving along
            // the tabs is. A move along them can pass through no tab for
            // an instant, so only a remote that has been away a while is
            // coming up from below.
            // Moving along the tabs passes through no tab only on its way to
            // the next one. Focus thrown back up from a screen in that moment
            // -- a screen with nowhere for it to go -- could land on any tab,
            // and Settings sent the remote to Sports that way.
            let passingAlong = now - tabsLeft.at < 0.2 && tabsLeft.from.map { $0 == tab || Self.areNeighbours($0, tab) } == true
            guard from != nil || passingAlong else {
                // Back to the tab it had just left, if it has only just left.
                tabFocus = now - tabsLeft.at < 0.2 ? tabsLeft.from ?? selectedTab : selectedTab
                return
            }
            // Nothing is brought up while the remote is still going along.
            let settle = TVTabSettle.milliseconds(sinceLastMove: sinceLastMove)
            tabSwitchTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(settle))
                guard !Task.isCancelled, tabFocus == tab else { return }
                selectedTab = tab
            }
        }
        // A tab changed is a tab's own screen showing.
        .onChange(of: selectedTab, initial: true) { _, tab in
            opened.insert(tab)
            if tabBar.hidden { tabBar.reset() }
            TVRemoteHost.shared.activeTab = tab
            FrameStallMonitor.shared.tab = [0: "Sports", 1: "TV Guide", 2: "Library", 3: "Settings", 4: "Search"][tab] ?? "Tab \(tab)"
        }
        .onAppear {
            showTabs.perform = { tabFocus = selectedTab }
            let host = TVRemoteHost.shared
            host.activeTab = selectedTab
            host.onSelectTab = { tag in
                remoteHandoff = nil
                selectedTab = tag
            }
            host.onBackToTabs = {
                tabFocus = selectedTab
            }
            host.onHandoff = { request in
                if request.isLive, let handedURL = request.urls.first,
                   let matched = Self.matchHandoffStream(url: handedURL, title: request.title, in: library) {
                    let tvURLs = library.playbackURLs(for: matched)
                    var combined: [URL] = tvURLs
                    if !combined.contains(handedURL) {
                        combined.append(handedURL)
                    }
                    let liveProgram = library.guidePrograms(for: matched).normalizedEPG().first { $0.isLive }?.title
                    remoteHandoff = TVRemoteHandoffRequest(
                        title: matched.name,
                        subtitle: request.subtitle ?? liveProgram,
                        urls: combined.isEmpty ? [handedURL] : combined,
                        isLive: true,
                        initialPosition: nil,
                        channelID: matched.id,
                        channel: matched,
                        media: request.media
                    )
                } else {
                    remoteHandoff = request
                }
            }
            host.onTuneFavorite = { streamID, name, fallbackURL in
                if let stream = library.stream(withID: streamID) {
                    let urls = library.playbackURLs(for: stream)
                    remoteHandoff = TVRemoteHandoffRequest(
                        title: stream.name,
                        subtitle: library.guidePrograms(for: stream).normalizedEPG().first { $0.isLive }?.title,
                        urls: urls.isEmpty ? [fallbackURL] : urls,
                        isLive: true,
                        initialPosition: nil,
                        channelID: stream.id,
                        channel: stream
                    )
                } else {
                    remoteHandoff = TVRemoteHandoffRequest(
                        title: name.isEmpty ? "Live TV" : name,
                        subtitle: nil,
                        urls: [fallbackURL],
                        isLive: true,
                        initialPosition: nil,
                        channelID: nil,
                        channel: nil
                    )
                }
            }
            if scenePhase == .active { host.start() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { TVRemoteHost.shared.start() }
            else { TVRemoteHost.shared.stop() }
        }
        .lineupFullScreenCover(item: $remoteHandoff) { item in
            if item.isLive {
                let program = item.channel.flatMap { library.guidePrograms(for: $0).normalizedEPG().first { $0.isLive } }
                PlayerView(
                    urls: item.urls,
                    title: item.title,
                    program: program,
                    isLive: true,
                    initialPosition: nil,
                    preserveURLOrder: true,
                    channelID: item.channelID,
                    synopsis: nil,
                    channel: item.channel
                )
                .environment(\.tvPlaybackPlace, .guide)
            } else {
                TVRemoteHandoffPlayerView(request: item)
                    .environment(\.tvPlaybackPlace, .library)
                    .environment(media)
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .tint(.white)
        // The Library can report a sync error while Settings is active.
        // Present above the kept-alive tabs so OK owns remote focus.
        .alert("Media Server", isPresented: Binding(
            get: { media.errorMessage != nil },
            set: { if !$0 { media.errorMessage = nil } }
        ), presenting: media.errorMessage) { _ in
            Button("OK") { media.errorMessage = nil }
        } message: { message in
            Text(message)
        }
        // Beside the tabs, where the set's own notices appear, over every
        // tab. A player covers it: they are all full-screen presentations.
        .overlay(alignment: .topTrailing) {
            if selectedTab == 1 { DataRefreshPopup() }
        }
    }

    /// Down from the Settings tab lands on its sidebar.
    private func enterSettingsSidebar(from tab: Int) {
        guard tab == 3, selectedTab == 3, !tabBar.hidden,
              media.errorMessage == nil, library.errorMessage == nil else { return }
        settingsEntryTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, tabFocus == nil, selectedTab == 3,
                  !tabBar.hidden, media.errorMessage == nil, library.errorMessage == nil else { return }
            tabBar.focusSettingsSidebar += 1
        }
    }

    private var sportsUnderTabs: Bool { !tabBar.hidden }
    private var libraryUnderTabs: Bool { tabBar.libraryFullBleed && !tabBar.hidden }
    private var guideUnderTabs: Bool { !tabBar.hidden }

    /// Matches a handed-off live stream URL or channel name against Apple TV's
    /// local IPTV library so PlayerView gets all fallback URLs, EPG, and channel info.
    @MainActor
    private static func matchHandoffStream(url: URL, title: String, in library: SportsLibrary) -> XtreamStream? {
        let stem = url.deletingPathExtension().lastPathComponent
        if let streamID = Int(stem), let exact = library.stream(withID: streamID) {
            return exact
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return library.streams.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

/// Isolated container for kept-alive tvOS tab pages so focusing/gliding across
/// `TVTabStrip` never re-evaluates any tab's view hierarchy until `selectedTab`
/// actually changes.
private struct TVTabPagesHost: View, Equatable {
    let tabs: [TVTabItem]
    let selectedTab: Int
    let opened: Set<Int>
    let stripHeight: CGFloat
    let sportsUnderTabs: Bool
    let libraryUnderTabs: Bool
    let guideUnderTabs: Bool
    let theme: String
    let fontChoiceRaw: String
    let activeProfileID: UUID?
    @Binding var selectedTabBinding: Int

    /// The tabs never change, and the binding is to the same place for good.
    nonisolated static func == (lhs: TVTabPagesHost, rhs: TVTabPagesHost) -> Bool {
        lhs.selectedTab == rhs.selectedTab && lhs.opened == rhs.opened && lhs.stripHeight == rhs.stripHeight
            && lhs.sportsUnderTabs == rhs.sportsUnderTabs && lhs.libraryUnderTabs == rhs.libraryUnderTabs
            && lhs.guideUnderTabs == rhs.guideUnderTabs && lhs.theme == rhs.theme
            && lhs.fontChoiceRaw == rhs.fontChoiceRaw && lhs.activeProfileID == rhs.activeProfileID
    }

    var body: some View {
        ZStack {
            ForEach(tabs) { tab in
                if opened.contains(tab.tag) {
                    let shown = selectedTab == tab.tag
                    page(tab.tag)
                        .opacity(shown ? 1 : 0)
                        // A tab out of sight takes no focus and no taps.
                        .disabled(!shown)
                        .accessibilityHidden(!shown)
                        .zIndex(shown ? 1 : 0)
                }
            }
        }
    }

    @ViewBuilder
    private func page(_ tag: Int) -> some View {
        switch tag {
        case 0:
            LiveView(isActive: selectedTab == 0)
                .environment(\.tvPlaybackPlace, .sports)
                .lineupAccentScope("\(theme)|\(fontChoiceRaw)")
                .padding(.top, sportsUnderTabs ? -stripHeight : 0)
                .environment(\.tvTabStripInset, sportsUnderTabs ? stripHeight : 0)
                .tvBackToTabs()
        case 1:
            GuideView(isActive: selectedTab == 1)
                .id(activeProfileID)
                .environment(\.tvPlaybackPlace, .guide)
                .lineupAccentScope("\(theme)|\(fontChoiceRaw)")
                .padding(.top, guideUnderTabs ? -stripHeight : 0)
                .environment(\.tvTabStripInset, guideUnderTabs ? stripHeight : 0)
        case 2:
            MediaServersView()
                .environment(\.tvTabIsActive, selectedTab == 2)
                .environment(\.tvPlaybackPlace, .library)
                .lineupAccentScope("\(theme)|\(fontChoiceRaw)")
                // Up under the tab bar while its shelves' artwork fills the
                // screen, told how far down to start its own content.
                .padding(.top, libraryUnderTabs ? -stripHeight : 0)
                .environment(\.tvTabStripInset, libraryUnderTabs ? stripHeight : 0)
        case 4:
            // Everything at once -- the Library, live TV, the guide and VOD --
            // each result saying which of the other tabs it lives in.
            AppSearchView()
                .environment(\.tvPlaybackPlace, .search)
                .lineupAccentScope("\(theme)|\(fontChoiceRaw)")
        default:
            // Not rebuilt for a new theme: the theme is chosen here, and
            // rebuilding would throw the remote off the row it is on.
            AccountView(selectedTab: $selectedTabBinding)
                .environment(\.tvTabIsActive, selectedTab == 3)
                .environment(\.tvPlaybackPlace, .library)
        }
    }
}

/// Resolves a handed-off movie or episode on Apple TV before starting playback
/// so AIOStreams/Jellyfin get a fresh Apple TV `PlaySessionId` and Silo gets a
/// fresh Apple TV lease instead of iPhone's expired or revoked URL.
private struct TVRemoteHandoffPlayerView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    let request: TVRemoteHandoffRequest
    @State private var resolved: MediaLibrary.ResolvedTVHandoff?

    var body: some View {
        Group {
            if let resolved {
                PlayerView(
                    urls: resolved.urls,
                    title: request.title,
                    program: nil,
                    isLive: false,
                    initialPosition: resolved.nativeSilo?.asset?.lease.playerStart ?? request.initialPosition,
                    expectedDuration: resolved.expectedDuration,
                    nativeSiloPlayback: resolved.nativeSilo,
                    preserveURLOrder: true,
                    channelID: nil,
                    synopsis: TVPlayerSynopsis(title: request.title, subtitle: request.subtitle, detail: nil),
                    channel: nil
                )
                .environment(\.tvPlaybackPlace, .library)
                .environment(media)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 22) {
                        LineupBarsLoader(size: 44)
                        Text("Opening \(request.title)…")
                            .font(.inter(24, .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .padding(48)
                }
                .onExitCommand { dismiss() }
            }
        }
        .task(id: request.id) {
            guard resolved == nil, let handedURL = request.urls.first else { return }
            let result = await media.resolveHandoffPlayback(
                url: handedURL,
                media: request.media,
                position: request.initialPosition
            )
            guard !Task.isCancelled else {
                if let silo = result.nativeSilo { await silo.stop() }
                return
            }
            PlaybackJournal.shared.note(result.note)
            resolved = result
        }
        .onDisappear {
            if let silo = resolved?.nativeSilo {
                Task { await silo.stop() }
            }
        }
    }
}
#endif

#if !os(tvOS)
extension View {
    /// Only the television's tabs are reached with Back.
    func tvBackToTabs() -> some View { self }
}
#endif
