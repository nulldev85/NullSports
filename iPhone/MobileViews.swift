import SwiftUI
import LineupAetherPlayback
import LineupMPVPlayback

private struct MobileScheduleRefreshContext: Equatable {
    let scenePhase: ScenePhase
    let tab: Int
}

struct MainView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @Environment(MobileAudiobookPlayer.self) private var injectedAudiobookPlayer: MobileAudiobookPlayer?
    @Environment(\.scenePhase) private var scenePhase

    private var audiobookPlayer: MobileAudiobookPlayer { injectedAudiobookPlayer ?? .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab = 0
    @State private var playing: XtreamStream?
    @State private var inlinePlayerFullscreen = false
    @AppStorage(LineupAccent.storageKey) private var accent = LineupAccent.red.hex
    @AppStorage(MobileNavigationStyle.glassKey) private var navigationGlass = false
    @AppStorage(MobileNavigationOrder.storageKey) private var savedTabOrder = MobileNavigationOrder.defaultValue

    init(initialTab: MobileNavigationTab = .sports) {
        _tab = State(initialValue: initialTab.rawValue)
    }

    var body: some View {
        // Each tab's content is redrawn in a new accent, not the TabView: the
        // bar and the selected tab survive the change. The guide keeps its
        // own identity on the active profile, which this sits outside of.
        TabView(selection: $tab) {
            ForEach(MobileNavigationOrder.tabs(in: savedTabOrder)) { destination in
                tabContent(destination)
                    .lineupAccentScope(accent)
                    .mobileNativeTabBar(liquidGlass: navigationGlass, fullscreen: inlinePlayerFullscreen)
                    .tabItem { Label { Text(destination.title) } icon: { destination.icon(selected: tab == destination.rawValue) } }
                    .tag(destination.rawValue)
            }
        }
        // Both navigation styles share this TabView and its selection. The
        // selected icons and labels stay white in both appearances.
        .tint(.white)
        .mobileNavigationChrome(selection: $tab, liquidGlass: navigationGlass,
                                fullscreen: inlinePlayerFullscreen)
        // A title chosen in the player's More Like This opens in the Library.
        .onReceive(NotificationCenter.default.publisher(for: .lineupOpenLibraryTitle)) { _ in
            tab = MobileNavigationTab.library.rawValue
        }
        // Provider refresh feedback belongs to TV Guide alone.
        .overlay(alignment: .top) {
            if tab == MobileNavigationTab.guide.rawValue && !inlinePlayerFullscreen {
                DataRefreshPopup()
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { audiobookPlayer.isExpanded && audiobookPlayer.hasActiveBook },
            set: { audiobookPlayer.isExpanded = $0 }
        )) {
            MobileAudiobookPlayerView()
                .environment(audiobookPlayer)
        }
        // Touch-and-hold choices anywhere in the tabs rise over all of them.
        .lineupHoldMenuHost()
        .preferredColorScheme(.dark)
        .ignoresSafeArea(inlinePlayerFullscreen ? .all : [], edges: .all)
        .onChange(of: library.activeProfile?.id) { _, _ in
            playing = nil
            inlinePlayerFullscreen = false
        }
        .statusBarHidden(inlinePlayerFullscreen)
        .persistentSystemOverlays(inlinePlayerFullscreen ? .hidden : .automatic)
        .lineupFullScreenCover(item: $playing) { stream in
            MobilePlayerView(name: stream.name, urls: library.playbackURLs(for: stream), isLive: true)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            MobileTVRemoteClient.shared.setSceneActive(phase == .active)
        }
        .lineupSheet(isPresented: Binding(
            get: { MobileTVRemoteClient.shared.isPresented },
            set: { MobileTVRemoteClient.shared.isPresented = $0 }
        )) {
            MobileTVRemoteSheet().environment(library)
        }
        .task(id: MobileScheduleRefreshContext(scenePhase: scenePhase, tab: tab)) {
            // Live scores are only visible on the first two tabs. Keeping this
            // loop alive in Library or Account made those tabs absorb a full
            // schedule publication every 30 seconds for no visible benefit.
            guard scenePhase == .active, tab == 0 || tab == 1 else { return }
            while !Task.isCancelled {
                library.refreshSchedule(showsLoading: false, includeTomorrow: false)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    @ViewBuilder private func tabContent(_ destination: MobileNavigationTab) -> some View {
        switch destination {
        case .sports:
            MobileLiveView(isActive: tab == 0, onFullscreenChange: { setInlinePlayerFullscreen($0) }) { playing = $0 }
        case .guide:
            MobileCombinedGuideView(isActive: tab == 1, onFullscreenChange: { setInlinePlayerFullscreen($0) }) { playing = $0 }
        case .library: MediaServersView()
        case .search: AppSearchView { playing = $0 }
        case .settings: MobileAccountView(selectedTab: $tab)
        }
    }

    // An inline player raises this from inside its own animated change, so the
    // tab bar and status bar leave in the same movement the video grows in.
    private func setInlinePlayerFullscreen(_ value: Bool) {
        guard inlinePlayerFullscreen != value else { return }
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.34)
        withAnimation(animation) { inlinePlayerFullscreen = value }
    }
}

struct ProfileSetupView: View {
    @Environment(\.dismiss) private var dismiss
    var addingProvider = false
    @Environment(SportsLibrary.self) private var library
    @State private var name = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var connecting = false
    @State private var connectionError: String?
    @State private var playlistConnection = false
    @State private var guideURL = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("LINEUP").font(.inter(.caption, .bold)).tracking(3)
                        Text("Your games.\nAnywhere.").font(.inter(.largeTitle, .bold))
                        Text("Connect your provider to bring live sports to your iPhone.")
                    }.padding(.vertical, 16)
                }.lineupSettingsRows()
                Section {
                    Picker("Connection", selection: $playlistConnection) {
                        Label("Xtream", systemImage: "server.rack").tag(false)
                        Label("M3U / EPGenius", systemImage: "list.bullet.rectangle").tag(true)
                    }
                    TextField("Profile name", text: $name)
                        .textInputAutocapitalization(.words)
                    TextField(playlistConnection ? "Playlist URL" : "Server URL", text: $server)
                        .keyboardType(.URL).textContentType(.URL)
                    if playlistConnection {
                        TextField("XMLTV guide URL (optional)", text: $guideURL)
                            .keyboardType(.URL).textContentType(.URL)
                    } else {
                    TextField("Username", text: $username).textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                    }
                } header: {
                    Text("Your provider").lineupSettingsHeader()
                }.lineupSettingsRows()
                Section {
                    Button {
                        connecting = true
                        connectionError = nil
                        Task {
                            let added: Bool
                            if playlistConnection {
                                added = await library.addPlaylist(name: name, playlist: server, guide: guideURL)
                            } else {
                                added = await library.addProfile(name: name,
                                    serverURL: server.trimmingCharacters(in: .whitespacesAndNewlines),
                                    username: username, password: password)
                            }
                            connecting = false
                            if !added { connectionError = library.errorMessage }
                            if added && addingProvider { dismiss() }
                        }
                    } label: {
                        HStack {
                            Text(connecting ? "Connecting…" : "Connect")
                            Spacer()
                            if connecting { ProgressView() } else { Image(systemName: "arrow.right") }
                        }
                    }.disabled(connecting || server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                               || (!playlistConnection && (username.isEmpty || password.isEmpty)))
                } footer: {
                    Text(playlistConnection
                         ? "Use the playlist and EPG URLs supplied by EPGenius or your provider. Connection URLs are stored securely in Keychain. Playlist connections provide live TV; Xtream is required for provider VOD and catch up."
                         : "Use your Xtream-compatible provider. Your password is stored securely in this iPhone’s Keychain.")
                        .lineupSettingsFooter()
                }.lineupSettingsRows()
                if let connectionError {
                    Section { Text(connectionError).foregroundStyle(.red) }
                        .lineupSettingsRows()
                }
            }
            .navigationTitle(addingProvider ? "Add provider" : "")
            .toolbar {
                if addingProvider {
                    LineupToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.buttonStyle(LineupBarButtonStyle()).disabled(connecting)
                    }
                }
            }
            .interactiveDismissDisabled(connecting)
            .disabled(connecting)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .background(LineupPanelStyle.listGround)
        }
    }
}

/// The preferred-channel and recents lists, on a screen of their own.
///
/// They were rows in the Account form, where a viewer with a preference per
/// team turned the whole tab into a long scroll before reaching anything else.
/// Everything here is unchanged; it simply is not in the way any more.
private struct MobilePreferredChannelsView: View {
    @Environment(SportsLibrary.self) private var library
    @Binding var clearingPreferences: Bool

    var body: some View {
        Form {
            Section {
                if library.teamPreferences.isEmpty {
                        Text("No preferred channels yet. Choose a channel for a game and Lineup can remember it for either team.")
                            .font(.inter(15)).foregroundStyle(LineupPanelStyle.listValue)
                    } else {
                        ForEach(library.teamPreferences.listed()) { entry in
                            HStack(spacing: 14) {
                                LineupIconTile(symbol: "star", size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.preference.teamName.isEmpty ? entry.key.team : entry.preference.teamName)
                                        .font(.inter(17, .medium))
                                    HStack(spacing: 6) {
                                        Text(entry.preference.channelName)
                                            .font(.inter(13)).foregroundStyle(LineupPanelStyle.listValue)
                                        // A provider can drop a channel and carry
                                        // it again later, so this is a note, not a
                                        // reason to delete the preference.
                                        if !library.preferenceChannelIsAvailable(entry.preference) {
                                            Text("UNAVAILABLE")
                                                .font(.inter(8, .bold)).tracking(0.6)
                                                .padding(.horizontal, 5).padding(.vertical, 2)
                                                .background(LineupStyle.raised, in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                                Spacer(minLength: 8)
                                Text(entry.key.league).font(.inter(15)).foregroundStyle(LineupPanelStyle.listValue)
                                Button(role: .destructive) {
                                    library.removePreference(for: entry.key)
                                } label: {
                                    Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                                        .foregroundStyle(LineupPanelStyle.listValue)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove preferred channel for \(entry.preference.teamName)")
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Button(role: .destructive) { clearingPreferences = true } label: {
                            SettingsRow("Remove All", symbol: "trash",
                                        titleColor: LineupIconTile.red)
                        }
                    }
            } header: {
                Text("Teams").lineupSettingsHeader()
            } footer: {
                Text("Games on these teams open on the saved channel. If it is unavailable, Lineup uses its own match instead and keeps the preference. Both these lists and your favorites belong to this provider alone.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
            Section {
                Toggle(isOn: Binding(get: { library.remembersRecentChannels },
                                     set: { library.remembersRecentChannels = $0 })) {
                    SettingsRow("Recently Watched", symbol: "clock",
                                value: library.recentStreams.isEmpty ? nil : library.recentStreams.count.formatted())
                }
                .tint(LineupIconTile.green)
                if !library.recentStreams.isEmpty {
                    Button(role: .destructive) { library.clearRecentChannels() } label: {
                        SettingsRow("Clear Recent Channels", symbol: "clock.arrow.circlepath",
                                    titleColor: LineupIconTile.red)
                    }
                }
            } footer: {
                Text("When this is off, channels you watch on this iPhone are not kept and Recently Watched leaves TV Guide.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .lineupChoices("Remove every preferred channel?", symbol: "trash",
                       isPresented: $clearingPreferences,
                       message: "This clears the saved channels for \(library.activeProfile?.name ?? "this provider") only.") {
            [MobileMenuItem("Remove All", isDestructive: true) { library.removeAllPreferences() }]
        }
        .navigationTitle("Preferred Channels")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Channel matching and playback diagnostics, which are read when something is
/// wrong rather than browsed, so they sit one tap in rather than inline.
private struct MobileDiagnosticsView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @ObservedObject private var playbackDiagnostics = PlaybackDiagnostics.shared

    var body: some View {
        Form {
            Section {
                NavigationLink { MatchDiagnosticsView().environment(library) } label: {
                    SettingsRow("Channel Matching", symbol: "tv")
                }
                NavigationLink { StartupTraceReportView() } label: {
                    SettingsRow("Launch Timing", symbol: "timer")
                }
                NavigationLink { DeviceReportsView() } label: {
                    SettingsRow("Device Reports", symbol: "speedometer")
                }
                NavigationLink {
                    MobileNetworkActivityView().environment(library).environment(media)
                } label: {
                    SettingsRow("Network Activity", symbol: "antenna.radiowaves.left.and.right")
                }
            }
            .lineupSettingsRows()
            Section {
                Toggle(isOn: $playbackDiagnostics.isEnabled) {
                    SettingsRow("Playback Diagnostics", symbol: "waveform.path.ecg")
                }
                .tint(LineupIconTile.green)
                if playbackDiagnostics.isEnabled {
                    NavigationLink { PlaybackDiagnosticsReportView() } label: {
                        SettingsRow("Playback Report", symbol: "doc.text")
                    }
                }
            } footer: {
                Text("Network activity is a live view of every request this phone sends, by server, so you can see exactly how hard Lineup is working your providers and servers. Launch timing is always recorded and shows where the last start spent its time. Device reports are Apple's daily account of launches, hangs, battery-heavy work and data use on this phone. Playback diagnostics records what the player does while it is on — leave that off unless you are chasing a problem.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A Settings row the way the reference app draws one: a coloured tile, the
/// name in white, and what it is set to in grey after it. A row that leads
/// somewhere gets the list's own chevron from its link; a row that opens a
/// sheet draws the same one itself.
private struct SettingsRow<Trailing: View>: View {
    let title: String
    let symbol: String
    var value: String?
    var tint: Color?
    var titleColor: Color = LineupStyle.text
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 14) {
            LineupIconTile(symbol: symbol, size: 30, tint: tint)
            Text(title)
                .font(.inter(17, .medium))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                // The hairline under the row starts at the words, not at the
                // tile, as it does in Settings.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.inter(17))
                    .foregroundStyle(LineupPanelStyle.listValue)
                    .lineLimit(1)
            }
            trailing()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(_ title: String, symbol: String, value: String? = nil, tint: Color? = nil,
         titleColor: Color = LineupStyle.text) {
        self.init(title: title, symbol: symbol, value: value, tint: tint, titleColor: titleColor) { EmptyView() }
    }
}

/// The chevron a link row gets from the list, for rows that open a sheet.
private struct SettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(LineupPanelStyle.listChevron)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Settings and the pages under it: a dark grey ground, the rows a step
    /// lighter and a little taller than the system's, hairlines between them.
    func lineupSettingsList() -> some View {
        modifier(MobileSettingsListStyle()).lineupPresentation()
    }

    func lineupSettingsRows() -> some View {
        modifier(MobileSettingsRowsStyle())
    }

    /// An account card as a row of its own: it brings its own padding, and
    /// its surface is the row's.
    func lineupAccountCardRow() -> some View {
        self.listRowInsets(EdgeInsets())
            .modifier(MobileSettingsRowsStyle())
            .listRowSeparator(.hidden)
    }

    /// A section title above a group of rows, small and grey.
    func lineupSettingsHeader() -> some View {
        self.font(.inter(13, .semibold))
            .foregroundStyle(LineupPresentationStyle.secondary)
    }

    /// The note under a group of rows.
    func lineupSettingsFooter() -> some View {
        self.font(.inter(13))
            .foregroundStyle(LineupPresentationStyle.secondary)
    }
}

private struct MobileSettingsListStyle: ViewModifier {
    @Environment(\.lineupIsPresentation) private var presentation
    func body(content: Content) -> some View {
        content.listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 58)
            .listSectionSpacing(24)
            .scrollContentBackground(.hidden)
            .background {
                if presentation { MobileSettingsBackdrop() } else { LineupPanelStyle.listGround }
            }
    }
}

private struct MobileSettingsRowsStyle: ViewModifier {
    @Environment(\.lineupIsPresentation) private var presentation
    func body(content: Content) -> some View {
        content.listRowBackground(MobileSettingsRowGround(glass: presentation))
            .listRowSeparatorTint(presentation ? LineupPresentationStyle.divider : LineupPanelStyle.listSeparator)
    }
}

/// Behind the Settings lists: the app's black, lit only by a soft glow of the
/// chosen accent in the top left. Flat black would leave the see-through rows
/// nothing to show.
private struct MobileSettingsBackdrop: View {
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex

    var body: some View {
        let accent = LineupAccent.accent(forHex: accentHex).color
        ZStack {
            LineupPresentationStyle.ground
            RadialGradient(colors: [accent.opacity(0.26), .clear], center: UnitPoint(x: 0.1, y: 0.02),
                           startRadius: 0, endRadius: 460)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The Settings tab has no bar or title above its rows, the tab bar already
/// names it: the rows start under the clock, and the ground and its glow
/// carry on up behind it. The pages it opens keep their bar and back button.
struct MobileSettingsClearHeader: ViewModifier {
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    /// With the tabs at the side the clock moves there too, leaving almost
    /// no top margin, and the first card sat hard against the screen's top.
    static let sideTabsTopGap: CGFloat = 40

    @ViewBuilder
    func body(content: Content) -> some View {
        if verticalBars {
            clearHeader(content.safeAreaPadding(.top, Self.sideTabsTopGap))
        } else {
            clearHeader(content)
        }
    }

    @ViewBuilder
    private func clearHeader(_ content: some View) -> some View {
        if #available(iOS 26.0, *) {
            // The fade stands in for the system's edge, so every version looks the same.
            content.toolbar(.hidden, for: .navigationBar)
                .scrollEdgeEffectHidden(true, for: .top)
                .overlay { MobileSettingsTopFade() }
        } else {
            content.toolbar(.hidden, for: .navigationBar)
                .overlay { MobileSettingsTopFade() }
        }
    }
}

/// Over the top of the list, where the clock sits: the same ground and glow
/// as behind it, so a row fades out as it passes under the clock rather than
/// meeting a hard edge.
private struct MobileSettingsTopFade: View {
    var body: some View {
        GeometryReader { proxy in
            let top = proxy.safeAreaInsets.top
            let height = top + 6
            MobileSettingsBackdrop()
                .mask(alignment: .top) {
                    LinearGradient(stops: [.init(color: .black, location: max(0, top - 14) / height),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height)
                }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A Settings row's ground: drawn as the welcome card draws a field, white
/// let mostly through and nothing frosted, so the glow behind the list shows
/// plainly as it scrolls.
private struct MobileSettingsRowGround: View {
    let glass: Bool

    var body: some View {
        if glass {
            MobileMenuGlass.well
        } else {
            LineupPanelStyle.listCard
        }
    }
}

/// A connected media server. The Library uses every one of them at once, so
/// the row says how its own server is doing rather than offering to switch.
private struct MediaServerRow: View {
    @Environment(MediaLibrary.self) private var media
    let profile: MediaServerProfile
    let chooseProfile: () -> Void
    let remove: () -> Void

    var body: some View {
        let state = media.state(of: profile)
        HStack(spacing: 14) {
            // The server's own mark, on a tile like every other row's.
            MediaServerLogoTile(brand: .of(profile))
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).font(.inter(17, .medium)).foregroundStyle(LineupStyle.text).lineLimit(1)
                Text(profile.brand == .jellyfin ? "\(profile.username) · \(profile.displayHost)" : profile.displayHost)
                    .font(.inter(13))
                    .foregroundStyle(LineupPanelStyle.listValue).lineLimit(1)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
            if profile.brand == .jellyfin && media.profiles.contains(profile) {
                Button("Switch Profile", action: chooseProfile)
                    .buttonStyle(.borderless)
            } else if media.profiles.contains(profile) {
                Text(state.isLoading ? "Connecting…" : (state.isConnected ? "Connected" : "Offline"))
                    .font(.inter(15)).foregroundStyle(LineupPanelStyle.listValue)
            } else {
                Text("Saved").font(.inter(15)).foregroundStyle(LineupPanelStyle.listValue)
            }
            Button(role: .destructive, action: remove) {
                Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(LineupPanelStyle.listValue)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(profile.name)")
        }
    }
}

/// A provider, to switch to and to remove. The one in use carries the
/// accent's tick, as a chosen row does in Settings.
private struct AccountSourceRow: View {
    let name: String
    let detail: String
    let isActive: Bool
    let selectionDisabled: Bool
    let removalDisabled: Bool
    let select: () -> Void
    let rename: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: select) {
                HStack(spacing: 14) {
                    LineupIconTile(symbol: "antenna.radiowaves.left.and.right", size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.inter(17, .medium)).foregroundStyle(LineupStyle.text).lineLimit(1)
                        Text(detail).font(.inter(13))
                            .foregroundStyle(LineupPanelStyle.listValue).lineLimit(1)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer(minLength: 8)
                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(LineupStyle.highlight)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(selectionDisabled)
            .accessibilityLabel("\(name), \(isActive ? "preferred provider" : "make preferred provider")")
            Button(action: rename) {
                Image(systemName: "pencil").frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(LineupPanelStyle.listValue)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Rename \(name)")
            Button(role: .destructive, action: remove) {
                Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(LineupPanelStyle.listValue)
            }
            .buttonStyle(.borderless)
            .disabled(removalDisabled)
            .accessibilityLabel("Remove \(name)")
        }
    }
}

/// The choice sheet dismisses (and clears its selection) before running an
/// action. Retain the selected account when building its confirmation row.
@MainActor
enum MobileSettingsRemovalChoices {
    static func provider(_ selection: XtreamProfile?, library: SportsLibrary) -> [MobileMenuItem] {
        guard let profile = selection else { return [] }
        return [MobileMenuItem("Remove Provider", isDestructive: true) {
            Task { await library.removeProfile(profile) }
        }]
    }

    static func mediaServer(_ selection: MediaServerProfile?, media: MediaLibrary) -> [MobileMenuItem] {
        guard let profile = selection else { return [] }
        return [MobileMenuItem("Remove Media Server", isDestructive: true) {
            media.remove(profile)
        }]
    }
}

/// IPTV: the provider in use, every provider to switch between, and adding
/// one.
private struct MobileIPTVSettingsView: View {
    @Binding var selectedTab: Int
    @Environment(SportsLibrary.self) private var library
    @State private var addingProvider = false
    @State private var removingProfile: XtreamProfile?
    @State private var renamingProfile: XtreamProfile?
    @State private var providerName = ""

    var body: some View {
        List {
            if let profile = library.activeProfile {
                Section {
                    ProviderAccountCard(profile: profile) { selectedTab = 1 }
                        .lineupAccountCardRow()
                }
            }
            Section {
                ForEach(library.profiles) { profile in
                    VStack(alignment: .leading, spacing: 8) {
                    AccountSourceRow(
                        name: profile.name,
                        detail: profile.username,
                        isActive: library.activeProfile?.id == profile.id,
                        selectionDisabled: library.isSwitchingProfile || library.channelsAreSyncing || !library.isProviderEnabled(profile.id),
                        removalDisabled: library.isSwitchingProfile,
                        select: { Task { await library.selectProfile(profile) } },
                        rename: { providerName = profile.name; renamingProfile = profile },
                        remove: { removingProfile = profile }
                    )
                    Toggle("Enabled for Sports, TV Guide & Search", isOn: Binding(
                        get: { library.isProviderEnabled(profile.id) },
                        set: { library.setProviderEnabled(profile.id, enabled: $0) }))
                        .font(.inter(.caption)).tint(LineupStyle.highlight)
                        .accessibilityLabel("Enable \(profile.name)")
                    }
                }
                Button { addingProvider = true } label: {
                    SettingsRow("Add Provider", symbol: "plus")
                }
                .disabled(library.isSwitchingProfile)
                if library.isSwitchingProfile { ProgressView("Switching provider…") }
            } header: {
                Text("Providers").lineupSettingsHeader()
            } footer: {
                Text("Enable multiple providers together. Sports, TV Guide and Search combine their live channels. Each keeps its own login, favorites, preferred channels and recents. The checkmark selects the preferred provider for provider VOD and legacy defaults; selecting a feed does not change it. Use the pencil to rename a provider.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("IPTV")
        .navigationBarTitleDisplayMode(.inline)
        .lineupTextPrompt("Rename Provider", symbol: "antenna.radiowaves.left.and.right",
            isPresented: Binding(get: { renamingProfile != nil }, set: { if !$0 { renamingProfile = nil } }),
            text: $providerName, prompt: "Provider name",
            message: "Choose a name to identify this service in Settings and Sports channel results.",
            canSave: !providerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && providerName.count <= 80,
            onSave: {
                if let profile = renamingProfile { library.renameProfile(id: profile.id, name: providerName) }
                renamingProfile = nil
            })
        .lineupSheet(isPresented: $addingProvider) {
            ProfileSetupView(addingProvider: true)
                .environment(library)
                .tint(LineupStyle.highlight)
                .preferredColorScheme(.dark)
        }
        .lineupChoices("Remove \(removingProfile?.name ?? "provider") and its saved password?",
                       symbol: "trash",
                       isPresented: Binding(get: { removingProfile != nil }, set: { if !$0 { removingProfile = nil } })) {
            MobileSettingsRemovalChoices.provider(removingProfile, library: library)
        } onCancel: { removingProfile = nil }
    }
}

/// Media servers: what they hold between them, each server, and adding one.
private struct MobileMediaServerSettingsView: View {
    @Binding var selectedTab: Int
    @Environment(MediaLibrary.self) private var media
    @State private var addingMediaServer = false
    @State private var choosingProfile: MediaServerProfile?
    @State private var removingMediaProfile: MediaServerProfile?

    var body: some View {
        List {
            if media.hasAnySource {
                Section {
                    MediaServerAccountCard { selectedTab = 2 }
                        .lineupAccountCardRow()
                }
            }
            Section {
                ForEach(media.savedProfiles) { profile in
                    MediaServerRow(profile: profile, chooseProfile: { choosingProfile = profile },
                                   remove: { removingMediaProfile = profile })
                }
                Button { addingMediaServer = true } label: {
                    SettingsRow("Add Media Server", symbol: "plus")
                }
                if media.isAddingServer { ProgressView("Connecting…") }
            } header: {
                Text("Servers").lineupSettingsHeader()
            } footer: {
                Text("Your connected servers appear together in the Library. Choose which signed-in Jellyfin profile to use on each server.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Media Servers")
        .navigationBarTitleDisplayMode(.inline)
        .lineupSheet(item: $choosingProfile) { source in
            MobileJellyfinProfilePicker(source: source).environment(media)
        }
        .lineupSheet(isPresented: $addingMediaServer) {
            MediaServerSetupView()
                .environment(media)
                .tint(LineupStyle.highlight)
                .preferredColorScheme(.dark)
        }
        .lineupChoices("Remove \(removingMediaProfile?.name ?? "media server")?", symbol: "trash",
                       isPresented: Binding(get: { removingMediaProfile != nil }, set: { if !$0 { removingMediaProfile = nil } })) {
            MobileSettingsRemovalChoices.mediaServer(removingMediaProfile, media: media)
        } onCancel: { removingMediaProfile = nil }
    }
}

struct MobileJellyfinProfilePicker: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    let source: MediaServerProfile
    @State private var choices: [MediaLibrary.ProfileChoice] = []
    @State private var selected: MediaLibrary.ProfileChoice?
    @State private var password = ""
    @State private var pin = ""
    @State private var error: String?
    @State private var loading = true
    @State private var reload = UUID()
    @State private var submission: UUID?
    @State private var signingIn = false

    init(source: MediaServerProfile) {
        self.source = source
    }

    var body: some View {
        NavigationStack {
            List {
                Section(source.name) {
                    if loading { ProgressView("Loading profiles…") }
                    ForEach(choices) { choice in
                        Button {
                            selected = choice
                            password = ""
                            pin = ""
                            error = nil
                            if !needsPassword && !needsPIN { submission = UUID() }
                        } label: {
                            HStack {
                                JellyfinProfileAvatar(name: choice.name, url: choice.avatarURL)
                                Text(choice.name)
                                Spacer()
                                if choice.id == source.userID { Image(systemName: "checkmark").accessibilityLabel("Current profile") }
                            }
                        }
                        .disabled(choice.id == source.userID)
                    }
                }
                if let selected, needsPassword || needsPIN {
                    Section(selected.name) {
                        if needsPassword { SecureField("Password", text: $password).textContentType(.password) }
                        if needsPIN { SecureField("PIN", text: $pin).keyboardType(.numberPad) }
                        Button("Use " + selected.name) { submission = UUID() }
                            .disabled(needsPIN && pin.isEmpty)
                    }
                }
                if submission != nil { ProgressView("Switching profile…") }
                if let error {
                    Text(error).foregroundStyle(LineupStyle.live)
                    if choices.isEmpty { Button("Try again") { reload = UUID() } }
                }
                if !loading && !choices.contains(where: { if case .household = $0.access { return true }; return false }) {
                    Button("Sign in to another profile") { signingIn = true }
                }
            }
            .disabled(submission != nil)
            .navigationTitle("Switch Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: reload) {
                loading = true
                error = nil
                do {
                    let available = try await media.profileChoices(on: source)
                    guard !Task.isCancelled else { return }
                    choices = available
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = "Couldn’t load profiles from this server."
                }
                loading = false
            }
            .task(id: submission) {
                guard submission != nil, let selected else { return }
                let secret = needsPIN && needsPassword ? password + "/" + pin : (needsPIN ? pin : password)
                password = ""
                pin = ""
                do {
                    try await media.useProfile(selected, from: source, secret: secret)
                    if !Task.isCancelled { dismiss() }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = (error as? JellyfinError)?.errorDescription ??
                        (error as? MediaIntegrationError)?.errorDescription ?? "Couldn’t switch profiles. Try again."
                }
                submission = nil
            }
            .lineupSheet(isPresented: $signingIn, onDismiss: {
                if !media.profiles.contains(source) { dismiss() } else { reload = UUID() }
            }) {
                MediaServerSetupView(jellyfinAddress: source.serverURL).environment(media)
            }
        }
    }

    private var needsPassword: Bool {
        guard let selected else { return false }
        switch selected.access {
        case .signIn(let required): return required
        case .household(.password), .household(.passwordPin): return true
        default: return false
        }
    }

    private var needsPIN: Bool {
        guard let selected else { return false }
        switch selected.access {
        case .household(.pin), .household(.passwordPin): return true
        default: return false
        }
    }
}

/// The Library's hero, and the MDBList lists that become its shelves.
private struct MobileLibrarySettingsView: View {
    @Environment(MediaLibrary.self) private var media
    @State private var configuringMDBList = false

    var body: some View {
        List {
            Section {
                NavigationLink { SeerrSettingsView().environment(media) } label: {
                    SettingsRow("Seerr", symbol: "tray.and.arrow.down", value: media.seerr.isConnected ? "Connected" : "Connect")
                }
            } footer: {
                Text("Request movies and series and manage their availability through your Seerr server.").lineupSettingsFooter()
            }
            .lineupSettingsRows()
            Section {
                NavigationLink {
                    LibraryHeroSettingsView().environment(media)
                } label: {
                    SettingsRow("Library Hero", symbol: "sparkles.rectangle.stack",
                                value: media.heroCatalogTitle ?? "Choose")
                }
            } footer: {
                Text("Choose which sources supply featured titles at the top of your Library.").lineupSettingsFooter()
            }
            .lineupSettingsRows()
            Section {
                if let account = media.mdbListAccount {
                    SettingsRow("Account", symbol: "list.star", value: "@\(account.username)")
                    SettingsRow("Catalogs", symbol: "square.stack", value: media.mdbListCatalogs.count.formatted())
                    if let remaining = account.requestsRemaining {
                        SettingsRow("API Requests Left", symbol: "number", value: remaining.formatted())
                    }
                } else {
                    SettingsRow("Account", symbol: "list.star",
                                value: media.isMDBListConnected ? "Connected" : "Not Connected")
                }
                Button { configuringMDBList = true } label: {
                    SettingsRow(title: media.isMDBListConnected ? "Configure MDBList" : "Connect MDBList",
                                symbol: "slider.horizontal.3") { SettingsChevron() }
                }
                if media.isMDBListLoading { ProgressView("Updating MDBList…") }
            } header: {
                Text("MDBList").lineupSettingsHeader()
            } footer: {
                Text("MDBList adds your movie and show lists as Library shelves.").lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .lineupSheet(isPresented: $configuringMDBList) {
            MDBListIntegrationView()
                .environment(media)
                .tint(LineupStyle.highlight)
                .preferredColorScheme(.dark)
        }
    }
}

/// Settings, as the reference app lays its own out: short groups of rows,
/// each with a coloured tile, its name and what it is set to, leading to a
/// page of its own.
struct MobileAccountView: View {
    @Binding var selectedTab: Int
    @State private var homeRevision = 0
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @EnvironmentObject private var cloud: CloudSettingsSync
    @State private var clearingPreferences = false
    @AppStorage(LineupAccent.storageKey) private var accentHex = LineupAccent.red.hex
    @AppStorage(MobileNavigationStyle.glassKey) private var navigationGlass = false
    @AppStorage(MobilePlaybackPreference.storageKey) private var playbackEngine = MobilePlaybackPreference.aether.rawValue
    @AppStorage(AppSearchGenre.visibilityKey) private var showsSearchGenres = true
    @AppStorage(SportsVisibility.storageKey) private var hiddenSports = ""
    @AppStorage(CollegeFootballRankings.Poll.storageKey) private var collegePoll = CollegeFootballRankings.Poll.ap.rawValue
    @AppStorage(MediaStreamRow.serverFormatKey) private var serverStreamFormat = true
    @AppStorage(MediaStreamRow.badgesAboveKey) private var badgesAbove = false
    /// The player's glow around the picture, as YouTube's ambient mode.
    @AppStorage("Lineup.player.ambient.v1") private var ambientMode = true
    @AppStorage(PlaybackAudioPreference.key) private var audioLanguage = ""
    @AppStorage(MobileSubtitlePreferences.languageKey) private var subtitleLanguage = ""
    @State private var choosingAudioLanguage = false
    @State private var choosingSubtitleLanguage = false
    @State private var choosingAccent = false
    @State private var settingUpTV = false
    // The Library's options, which its dropdown used to hold.
    @State private var addingServer = false
    @State private var showingSeerr = false
    @State private var choosingShelf = false
    @State private var reorderingShelves = false
    @State private var clearingHistory = false
    @State private var choosingProfile: MediaServerProfile?
    /// Done in the picker, applied once it has gone: the change redraws this
    /// screen, and a sheet should not be torn down from under itself.
    @State private var pendingAccent: String?

    private var mediaValue: String {
        let count = media.profiles.count
        guard count > 0 else { return "None" }
        let online = media.profiles.filter { media.state(of: $0).isConnected }.count
        return online == count ? "\(count) Connected" : "\(online) of \(count)"
    }

    private var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "—") (\(info?["CFBundleVersion"] as? String ?? "—"))"
    }

    /// A count rather than the list, so the row says whether there is
    /// anything behind it without reproducing it.
    private var preferencesValue: String {
        let teams = library.teamPreferences.listed().count
        return teams == 0 ? "None" : teams.formatted()
    }

    /// Translucent card well so the top-left accent glow shines cleanly through
    /// as cards scroll under the status bar (verified by `SettingsBackdropTests`).
    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)
    private static let bentoColumns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    settingsMasthead
                    sourcesOverview
                    categoriesSection
                    versionFooter
                }
                .padding(.horizontal, LineupPanelStyle.margin)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background { MobileSettingsBackdrop() }
            .lineupPresentation()
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsPage.self) { settingsDestination($0) }
            .modifier(MobileSettingsClearHeader())
            .task {
                media.loadShelvesIfNeeded()
                media.loadMDBListIntegrationIfNeeded()
            }
            .lineupSheet(isPresented: $settingUpTV) {
                MobileDeviceSetupSheet().environment(library).environment(media)
            }
            .lineupSheet(isPresented: $addingServer) {
                MediaServerSetupView().environment(media).preferredColorScheme(.dark)
            }
            .lineupSheet(isPresented: $showingSeerr) {
                NavigationStack { SeerrSettingsView().environment(media) }
            }
            .lineupSheet(isPresented: $choosingShelf) {
                MediaShelfPicker().environment(media)
            }
            .lineupSheet(isPresented: $reorderingShelves) {
                LibraryShelfOrderSheet().environment(media).preferredColorScheme(.dark)
            }
            .lineupSheet(item: $choosingProfile) { source in
                MobileJellyfinProfilePicker(source: source).environment(media)
            }
            .lineupChoices("Clear local tracking?", symbol: "trash", isPresented: $clearingHistory,
                           message: "This removes Continue Watching and local watched status from this device.") {
                [MobileMenuItem("Clear Local Tracking", isDestructive: true) { media.clearLocalPlayback() }]
            }
            .lineupSheet(isPresented: $choosingAccent, onDismiss: {
                guard let chosen = pendingAccent else { return }
                pendingAccent = nil
                guard chosen != accentHex else { return }
                accentHex = chosen
                CloudSettingsSync.shared.localSettingsChanged()
            }) {
                MobileAccentPicker(hex: accentHex) { pendingAccent = $0 }
            }
        }
        .id(homeRevision)
        .mobileTabHome(.settings) { homeRevision &+= 1 }
    }

    // MARK: - Masthead & Sources Bento

    private var settingsMasthead: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 10) {
                Image("LineupBrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("SETTINGS")
                        .font(.inter(20, .black)).tracking(-0.5)
                        .foregroundStyle(LineupStyle.text.opacity(0.95))
                    Text("SOURCES · LIBRARY · SYSTEM")
                        .font(.inter(10, .bold)).tracking(0.75)
                        .foregroundStyle(LineupStyle.secondary.opacity(0.76))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                MobileTVRemoteButton()
                Text("v\(shortVersion)")
                    .font(.interDigits(11, .heavy))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7))
            }
        }
        .padding(.horizontal, 4)
    }

    private var sourcesOverview: some View {
        let enabledProviders = library.enabledProfiles.count
        let iptvReady = enabledProviders > 0 && !library.streams.isEmpty
        let iptvTitle = enabledProviders > 1
            ? "\(enabledProviders) Providers"
            : (library.activeProfile?.name ?? "Add Provider")
        let iptvSubtitle = !library.streams.isEmpty
            ? "\(library.streams.count.formatted()) channels"
            : (enabledProviders > 0 ? "Syncing…" : "Not connected")

        let connectedServers = media.profiles.filter { media.state(of: $0).isConnected }.count
        var seenBrands: Set<MediaServerBrand> = []
        let serverBrands = Array(media.profiles.map(\.brand).filter { seenBrands.insert($0).inserted }.prefix(3))

        return VStack(spacing: 10) {
            LazyVGrid(columns: Self.bentoColumns, spacing: 10) {
                NavigationLink {
                    MobileIPTVSettingsView(selectedTab: $selectedTab).environment(library)
                } label: {
                    sourceBentoCard(
                        label: "IPTV",
                        title: iptvTitle,
                        subtitle: iptvSubtitle,
                        connected: iptvReady,
                        tint: LineupStyle.highlight
                    ) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(LineupStyle.highlight)
                            .frame(width: 30, height: 30)
                            .background(LineupStyle.highlight.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .buttonStyle(MobileCardButtonStyle())

                NavigationLink {
                    MobileMediaServerSettingsView(selectedTab: $selectedTab).environment(media)
                } label: {
                    sourceBentoCard(
                        label: "Media Servers",
                        title: mediaValue,
                        subtitle: media.profiles.isEmpty ? "Add Jellyfin, Emby, Silo" : media.profiles.map(\.name).joined(separator: " · "),
                        connected: connectedServers > 0,
                        tint: Color(red: 0.36, green: 0.62, blue: 1.0)
                    ) {
                        if serverBrands.isEmpty {
                            Image(systemName: "play.square.stack.fill")
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(red: 0.36, green: 0.62, blue: 1.0))
                                .frame(width: 30, height: 30)
                                .background(Color(red: 0.36, green: 0.62, blue: 1.0).opacity(0.18),
                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        } else {
                            HStack(spacing: 5) {
                                ForEach(serverBrands, id: \.self) { brand in
                                    MediaServerLogo(brand: brand)
                                        .frame(width: 18, height: 18)
                                        .padding(5)
                                        .background(Color.white.opacity(0.08),
                                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                            .frame(height: 30)
                        }
                    }
                }
                .buttonStyle(MobileCardButtonStyle())
            }

            let tvShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            Button { settingUpTV = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "appletv.fill")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            LinearGradient(colors: [LineupStyle.highlight.opacity(0.85), LineupStyle.highlight.opacity(0.45)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Set Up Apple TV")
                            .font(.inter(15, .bold))
                            .foregroundStyle(.white)
                        Text("Transfer providers, servers & settings by code")
                            .font(.inter(11.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.56))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.32))
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .background {
                    ZStack {
                        tvShape.fill(Self.cardFill)
                        tvShape.fill(
                            LinearGradient(colors: [LineupStyle.highlight.opacity(0.14), Color.clear],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                    }
                }
                .overlay(tvShape.strokeBorder(LineupStyle.highlight.opacity(0.24), lineWidth: 1))
                .contentShape(tvShape)
            }
            .buttonStyle(MobileCardButtonStyle())
        }
    }

    private func sourceBentoCard<Icon: View>(label: String, title: String, subtitle: String,
                                             connected: Bool, tint: Color,
                                             @ViewBuilder icon: () -> Icon) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                icon()
                Spacer(minLength: 4)
                Circle()
                    .fill(connected ? Color(red: 0.20, green: 0.84, blue: 0.46) : Color.white.opacity(0.25))
                    .frame(width: 7, height: 7)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.30))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label.uppercased())
                    .font(.inter(9.5, .heavy)).tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.52))
                Text(title)
                    .font(.inter(15, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.interDigits(11, .medium))
                    .foregroundStyle(Color.white.opacity(0.54))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Self.cardFill)
                shape.fill(
                    LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.03)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            }
        }
        .overlay(shape.strokeBorder(tint.opacity(0.22), lineWidth: 1))
        .contentShape(shape)
    }

    // MARK: - Categories

    /// Everything past the sources, as six rows that each open a page of
    /// their own: the whole of Settings on one screen, nothing to scroll.
    private var categoriesSection: some View {
        let accent = LineupAccent.accent(forHex: accentHex)
        let teams = library.followedTeams.count
        return settingsGroup("PREFERENCES") {
            NavigationLink(value: SettingsPage.library) {
                cardRow("Library", symbol: "rectangle.stack.fill",
                        tint: Color(red: 0.96, green: 0.36, blue: 0.42),
                        value: media.libraryRows.isEmpty ? nil : "\(media.libraryRows.count) shelves")
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink { LibraryMetadataSettingsView().environment(media) } label: {
                cardRow("Artwork & Metadata", symbol: "text.book.closed.fill",
                        tint: Color(red: 0.24, green: 0.74, blue: 0.90),
                        value: media.metadataSource.title)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink(value: SettingsPage.playback) {
                cardRow(title: "Playback", symbol: "play.rectangle.fill",
                        tint: LineupStyle.highlight, showsChevron: true) {
                    PlaybackEngineText((MobilePlaybackPreference(rawValue: playbackEngine) ?? .aether).title, size: 12.5)
                        .font(.inter(12.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.white.opacity(0.07), in: Capsule())
                }
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink(value: SettingsPage.sports) {
                cardRow("Sports & Live TV", symbol: "sportscourt.fill",
                        tint: Color(red: 0.18, green: 0.78, blue: 0.46),
                        value: teams == 0 ? nil : (teams == 1 ? "1 team" : "\(teams) teams"))
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink(value: SettingsPage.appearance) {
                cardRow("Appearance", symbol: "paintpalette.fill", tint: accent.color, value: accent.name)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink(value: SettingsPage.system) {
                cardRow("System", symbol: "gearshape.fill",
                        tint: Color(red: 0.58, green: 0.62, blue: 0.72),
                        value: cloud.status)
            }
            .buttonStyle(.plain)
        }
    }

    /// A category's page. Built only when its row is opened, each in a frame
    /// of its own: built together inside the list of rows, the six pages were
    /// one value too large for the main thread's stack, and Settings -- and
    /// with it the app, at launch -- crashed on iOS 27.3.
    private enum SettingsPage: Hashable {
        case library, playback, sports, appearance, system
    }

    private func settingsDestination(_ page: SettingsPage) -> AnyView {
        switch page {
        case .library: libraryPage()
        case .playback: playbackPage()
        case .sports: sportsPage()
        case .appearance: appearancePage()
        case .system: systemPage()
        }
    }

    @inline(never) private func libraryPage() -> AnyView {
        AnyView(settingsPage("Library") {
            librarySection
            shelvesSection
        })
    }

    @inline(never) private func playbackPage() -> AnyView {
        AnyView(settingsPage("Playback") {
            playbackSection
            languagesSection
            streamsSection
        }
        .lineupChoices("Audio Language", symbol: "waveform", isPresented: $choosingAudioLanguage) {
            PlaybackAudioPreference.languages.map { code, name in
                MobileMenuItem(name, id: "audio-" + code, isSelected: PlaybackAudioPreference.language() == code) {
                    audioLanguage = code
                }
            }
        }
        .lineupChoices("Subtitle Language", symbol: "captions.bubble", isPresented: $choosingSubtitleLanguage) {
            MobileSubtitlePreferences.languages.map { code, name in
                MobileMenuItem(name, id: "subtitles-" + code, isSelected: MobileSubtitlePreferences().language == code) {
                    // As the player's own subtitle settings save it, so
                    // online subtitle search follows it too.
                    var preferences = MobileSubtitlePreferences()
                    preferences.language = code
                    preferences.save(to: .standard)
                }
            }
        })
    }

    @inline(never) private func sportsPage() -> AnyView {
        AnyView(settingsPage("Sports & Live TV") { sportsSection })
    }

    @inline(never) private func appearancePage() -> AnyView {
        AnyView(settingsPage("Appearance") { appearanceSection })
    }

    @inline(never) private func systemPage() -> AnyView {
        AnyView(settingsPage("System") { systemSection })
    }

    /// One category's page, in Settings' own cards and backdrop.
    private func settingsPage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content() }
                .padding(.horizontal, LineupPanelStyle.margin)
                .padding(.top, 8)
                .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sections

    private var librarySection: some View {
        let jellyfin = media.profiles.filter { $0.brand == .jellyfin }
        return settingsGroup("LIBRARY",
                             footer: "Switch between Lineup's Library and each server's own from the pill at the top of the Library tab.") {
            NavigationLink {
                MobileLibrarySettingsView().environment(media)
            } label: {
                cardRow("Library Hero & Display", symbol: "rectangle.stack.fill",
                        tint: Color(red: 0.96, green: 0.36, blue: 0.42),
                        value: media.heroCatalogTitle)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink { MobileLibraryCollectionsView().environment(media) } label: {
                cardRow("Collections", symbol: "folder.fill",
                        tint: Color(red: 0.98, green: 0.68, blue: 0.22))
            }
            .buttonStyle(.plain)

            if !media.providerVODChoices.isEmpty {
                cardDivider
                NavigationLink { MobileVODProviderView().environment(media) } label: {
                    cardRow("VOD Provider", symbol: "film.stack",
                            tint: Color(red: 0.62, green: 0.48, blue: 0.98),
                            value: media.providerVODSelection.flatMap { id in
                                media.providerVODChoices.first { $0.id == id }?.name
                            } ?? "All")
                }
                .buttonStyle(.plain)
            }

            cardDivider
            NavigationLink {
                LibraryTrackingSettingsView().environment(media)
            } label: {
                cardRow("Watch Tracking", symbol: "checkmark.circle.fill",
                        tint: Color(red: 0.20, green: 0.80, blue: 0.48),
                        value: media.trackingSummary)
            }
            .buttonStyle(.plain)

            cardDivider
            Button { showingSeerr = true } label: {
                cardRow("Seerr · Discover & Requests", symbol: "tray.and.arrow.down.fill",
                        tint: Color(red: 0.56, green: 0.50, blue: 0.96))
            }
            .buttonStyle(.plain)

            cardDivider
            Button { Task { await media.reload() } } label: {
                cardRow(title: media.isLoading ? "Refreshing Library…" : "Refresh Library",
                        symbol: "arrow.clockwise",
                        tint: Color(red: 0.24, green: 0.78, blue: 0.68),
                        showsChevron: false) {
                    if media.isLoading { ProgressView().controlSize(.small) }
                }
            }
            .buttonStyle(.plain)
            .disabled(media.isLoading || !media.hasAnySource)
            .opacity(media.hasAnySource ? 1 : 0.42)

            ForEach(jellyfin) { source in
                cardDivider
                Button { choosingProfile = source } label: {
                    cardRow(jellyfin.count == 1 ? "Switch Profile" : "Switch Profile · " + source.name,
                            symbol: "person.2.fill",
                            tint: Color(red: 0.67, green: 0.36, blue: 0.76))
                }
                .buttonStyle(.plain)
            }

            if !media.continueWatching.isEmpty || !media.watchHistory.isEmpty {
                cardDivider
                Button(role: .destructive) { clearingHistory = true } label: {
                    cardRow(title: "Clear Local Tracking", symbol: "trash.fill",
                            tint: LineupStyle.live, titleColor: LineupStyle.live,
                            showsChevron: false) { EmptyView() }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var shelvesSection: some View {
        settingsGroup("SHELVES", footer: "Add a shelf from your servers or catalogs, change the order the Library shows them in, or take one away.") {
            Button { choosingShelf = true } label: {
                cardRow("Add Shelf", symbol: "plus.rectangle.on.rectangle",
                        tint: Color(red: 0.22, green: 0.78, blue: 0.56))
            }
            .buttonStyle(.plain)
            .disabled(!media.hasAnySource)
            .opacity(media.hasAnySource ? 1 : 0.42)

            cardDivider
            Button { reorderingShelves = true } label: {
                cardRow("Reorder Shelves", symbol: "arrow.up.arrow.down",
                        tint: Color(red: 0.36, green: 0.64, blue: 1.0))
            }
            .buttonStyle(.plain)
            .disabled(media.libraryRows.count < 2)
            .opacity(media.libraryRows.count < 2 ? 0.42 : 1)

            cardDivider
            NavigationLink { MobileRemoveShelvesView().environment(media) } label: {
                cardRow("Remove Shelf", symbol: "minus.rectangle",
                        tint: Color(red: 0.95, green: 0.40, blue: 0.40))
            }
            .buttonStyle(.plain)
            .disabled(media.removableShelves.isEmpty && !media.showsCollectionsRow)
            .opacity(media.removableShelves.isEmpty && !media.showsCollectionsRow ? 0.42 : 1)
        }
    }

    /// The engine, and how Library playback treats intros, recaps and
    /// credits: once inside Metadata, where no one looked for them.
    private var playbackSection: some View {
        settingsGroup("PLAYBACK",
                      footer: "Skip Intro and Skip Recap use matching community timestamps from IntroDB for Library playback; nothing skips automatically. Next Episode keeps Lineup's own episode choice. Post-credit notices appear only when a movie has matching scene data. Ambient Mode spreads the picture's colours softly into the black around it.") {
            NavigationLink { MobilePlaybackSettingsView() } label: {
                cardRow(title: "Playback Engine", symbol: "play.rectangle.fill",
                        tint: LineupStyle.highlight, showsChevron: true) {
                    PlaybackEngineText((MobilePlaybackPreference(rawValue: playbackEngine) ?? .aether).title, size: 12.5)
                        .font(.inter(12.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.white.opacity(0.07), in: Capsule())
                }
            }
            .buttonStyle(.plain)

            cardDivider
            cardToggleRow("Skip Intro", symbol: "forward.end.fill",
                          tint: Color(red: 0.36, green: 0.64, blue: 1.0), isOn: Bindable(media).introDBEnabled)
            cardDivider
            cardToggleRow("Skip Recap", symbol: "backward.end.fill",
                          tint: Color(red: 0.48, green: 0.62, blue: 0.98), isOn: Bindable(media).recapSkippingEnabled)
            cardDivider
            cardToggleRow("Next Episode During Credits", symbol: "play.rectangle.on.rectangle",
                          tint: Color(red: 0.22, green: 0.78, blue: 0.56), isOn: Bindable(media).creditsPromptEnabled)
            cardDivider
            cardToggleRow("Post-Credit Scene Notices", symbol: "film.stack",
                          tint: Color(red: 0.98, green: 0.68, blue: 0.22), isOn: Bindable(media).postCreditsNoticeEnabled)
            cardDivider
            cardToggleRow("Ambient Mode", symbol: "sparkles.tv",
                          tint: Color(red: 0.62, green: 0.52, blue: 0.96), isOn: $ambientMode)
            cardDivider
            Link(destination: URL(string: "https://introdb.app")!) {
                cardRow(title: "Timestamps by IntroDB", symbol: "link",
                        tint: Color(red: 0.58, green: 0.62, blue: 0.72), showsChevron: false) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.28))
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// What a movie or episode starts with. A show keeps what was picked
    /// while watching it, over these.
    private var languagesSection: some View {
        let subtitles = MobileSubtitlePreferences.languages.first { $0.0 == subtitleLanguage }?.1 ?? "Player Default"
        return settingsGroup("LANGUAGES",
                             footer: "What a movie or episode starts with. A show remembers the audio and subtitles you pick while watching it, and uses those instead.") {
            Button { choosingAudioLanguage = true } label: {
                cardRow("Audio", symbol: "waveform",
                        tint: Color(red: 0.36, green: 0.64, blue: 1.0),
                        value: PlaybackAudioPreference.name(for: audioLanguage))
            }
            .buttonStyle(.plain)
            cardDivider
            Button { choosingSubtitleLanguage = true } label: {
                cardRow("Subtitles", symbol: "captions.bubble.fill",
                        tint: Color(red: 0.24, green: 0.78, blue: 0.74),
                        value: subtitles)
            }
            .buttonStyle(.plain)
        }
    }

    private var streamsSection: some View {
        let badges = StreamBadgeStore.shared.count
        return settingsGroup("STREAMS",
                             footer: "Server's Stream Format uses the text from your AIOStreams formatter. Add packs in Stream Badges to show matching badges on each stream.") {
            cardToggleRow("Server's Stream Format", symbol: "text.alignleft",
                          tint: Color(red: 0.24, green: 0.78, blue: 0.74), isOn: $serverStreamFormat)
            cardDivider
            cardToggleRow("Badges Above Stream Text", symbol: "arrow.up.to.line",
                          tint: Color(red: 0.36, green: 0.64, blue: 1.0), isOn: $badgesAbove)
            cardDivider
            NavigationLink { StreamBadgeSettingsView() } label: {
                cardRow("Stream Badges", symbol: "tag.fill",
                        tint: Color(red: 0.96, green: 0.56, blue: 0.22),
                        value: badges > 0 ? badges.formatted() : nil)
            }
            .buttonStyle(.plain)
        }
    }

    private var sportsSection: some View {
        let shown = SportsLeague.allCases.count - SportsVisibility.hidden(hiddenSports).count
        return settingsGroup("SPORTS & LIVE TV",
                             footer: "Follow your teams to spotlight their games, set preferred team channels, hide leagues, or keep duplicate channels across custom groups.") {
            NavigationLink {
                SportsTeamsSettingsView().environment(library)
            } label: {
                cardRow("My Teams", symbol: "star.fill",
                        tint: Color(red: 1.0, green: 0.76, blue: 0.18),
                        value: library.followedTeams.count.formatted())
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                MobileSportsVisibilityView()
            } label: {
                cardRow("Sports Shown", symbol: "sportscourt.fill",
                        tint: Color(red: 0.18, green: 0.78, blue: 0.46),
                        value: shown == SportsLeague.allCases.count ? "All" : "\(shown) of \(SportsLeague.allCases.count)")
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                MobilePreferredChannelsView(clearingPreferences: $clearingPreferences)
                    .environment(library)
            } label: {
                cardRow("Preferred Channels", symbol: "star.square.on.square.fill",
                        tint: Color(red: 0.36, green: 0.64, blue: 1.0),
                        value: preferencesValue)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                MobileCollegePollView { library.refreshSchedule() }
            } label: {
                cardRow("College Top 25", symbol: "list.number",
                        tint: Color(red: 0.98, green: 0.52, blue: 0.22),
                        value: (CollegeFootballRankings.Poll(rawValue: collegePoll) ?? .ap).title)
            }
            .buttonStyle(.plain)

            cardDivider
            cardToggleRow("Show Duplicate Channels", symbol: "square.on.square",
                          tint: Color(red: 0.48, green: 0.62, blue: 0.98),
                          isOn: Binding(get: { library.showsDuplicateChannels },
                                        set: { library.showsDuplicateChannels = $0 }))
        }
    }

    private var appearanceSection: some View {
        let accent = LineupAccent.accent(forHex: accentHex)
        let footerText = MobileNavigationStyle.supportsGlass
            ? "Off uses Lineup’s rectangular navigation bar. On uses Apple’s Liquid Glass."
            : "Lineup’s rectangular navigation bar is enabled. Liquid Glass requires iOS 26 or later."
        return settingsGroup("APPEARANCE", footer: footerText) {
            Button { choosingAccent = true } label: {
                cardRow(title: "Accent Color", symbol: "paintpalette.fill",
                        tint: accent.color, showsChevron: true) {
                    HStack(spacing: 6) {
                        Circle().fill(accent.color).frame(width: 10, height: 10)
                        Text(accent.name)
                            .font(.inter(12.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.66))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
            }
            .buttonStyle(.plain)

            cardDivider
            cardToggleRow("Liquid Glass", symbol: "sparkles",
                          tint: Color(red: 0.44, green: 0.74, blue: 1.0),
                          isOn: Binding(
                              get: { navigationGlass && MobileNavigationStyle.supportsGlass },
                              set: { navigationGlass = $0 }
                          ))
            .disabled(!MobileNavigationStyle.supportsGlass)
            .opacity(MobileNavigationStyle.supportsGlass ? 1 : 0.45)

            cardDivider
            NavigationLink { MobileNavigationOrderView() } label: {
                cardRow("Tab Order", symbol: "arrow.up.arrow.down",
                        tint: Color(red: 0.62, green: 0.52, blue: 0.96))
            }
            .buttonStyle(.plain)

            cardDivider
            cardToggleRow("Show Search Genres", symbol: "magnifyingglass",
                          tint: Color(red: 0.24, green: 0.78, blue: 0.74),
                          isOn: $showsSearchGenres)
        }
    }

    private var systemSection: some View {
        settingsGroup("SYSTEM") {
            cardRow(title: "iCloud Sync", symbol: "icloud.fill",
                    tint: Color(red: 0.28, green: 0.66, blue: 1.0),
                    showsChevron: false) {
                Text(cloud.status)
                    .font(.inter(12.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.white.opacity(0.07), in: Capsule())
            }

            cardDivider
            NavigationLink {
                MobileDiagnosticsView()
                    .environment(library)
                    .environment(media)
            } label: {
                cardRow("Diagnostics", symbol: "waveform.path.ecg",
                        tint: Color(red: 0.96, green: 0.56, blue: 0.22))
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink { MobilePlaybackAcknowledgementsView() } label: {
                cardRow("Playback Acknowledgements", symbol: "doc.text.fill",
                        tint: Color(red: 0.58, green: 0.62, blue: 0.72))
            }
            .buttonStyle(.plain)
        }
    }

    private var versionFooter: some View {
        HStack(spacing: 8) {
            Image("LineupBrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .opacity(0.75)
            Text("Lineup \(version)")
                .font(.interDigits(12, .semibold))
                .foregroundStyle(Color.white.opacity(0.42))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    // MARK: - Card Primitives

    private func settingsGroup<Content: View>(_ title: String, footer: String? = nil,
                                              @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) { content() }
                .background(Self.cardFill, in: shape)
                .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                .clipShape(shape)

            if let footer {
                Text(footer)
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .padding(.horizontal, 6)
            }
        }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.065))
            .frame(height: 1)
            .padding(.leading, 56)
    }

    private func cardRow(_ title: String, symbol: String, tint: Color,
                         value: String? = nil) -> some View {
        cardRow(title: title, symbol: symbol, tint: tint, showsChevron: true) {
            if let value, !value.isEmpty {
                Text(value)
                    .font(.inter(12.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.white.opacity(0.07), in: Capsule())
            }
        }
    }

    private func cardRow<Trailing: View>(title: String, symbol: String, tint: Color,
                                         titleColor: Color = Color.white.opacity(0.94),
                                         showsChevron: Bool = true,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.inter(15, .semibold))
                .foregroundStyle(titleColor)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.28))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func cardToggleRow(_ title: String, symbol: String, tint: Color,
                               isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Toggle(isOn: isOn) {
                Text(title)
                    .font(.inter(15, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
            }
            .tint(LineupStyle.highlight)
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

private struct MobilePlaybackSettingsView: View {
    @AppStorage(MobilePlaybackPreference.storageKey) private var preference = MobilePlaybackPreference.aether.rawValue
    private var selected: MobilePlaybackPreference {
        MobilePlaybackPreference(rawValue: preference) ?? .aether
    }
    var body: some View {
        List {
            Section {
                ForEach(MobilePlaybackPreference.allCases) { choice in
                    Button { preference = choice.rawValue } label: {
                        HStack {
                            HStack(spacing: 8) {
                                PlaybackEngineText(choice.title, style: .body).foregroundStyle(LineupStyle.text)
                                Text(choice.version)
                                    .font(.inter(12, .medium))
                                    .foregroundStyle(LineupPanelStyle.quiet)
                                    .accessibilityLabel("version \(choice.version)")
                            }
                            Spacer()
                            if choice == selected {
                                Image(systemName: "checkmark").foregroundStyle(LineupStyle.highlight)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("lineup.playback.preference.\(choice.rawValue)")
                }
            } footer: {
                PlaybackEngineText("AetherEngine supports Picture in Picture. If it cannot play a source, Lineup tries MPVKit.", size: 13)
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Playback Engine")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MobilePlaybackAcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PlaybackEngineText("AetherEngine \(PlaybackEngineVersions.aether) and its decoder libraries", style: .subheadline)
                    .font(.inter(.subheadline, .semibold)).foregroundStyle(LineupStyle.text)
                Text(AetherPlaybackSession.openSourceNotices() + "\n\n" + MPVPlaybackSession.openSourceNotices())
                    .font(.inter(.caption)).frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(20)
        }
        .background(LineupStyle.background)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Why each game matched the channel it did. A game that opens the wrong feed
/// should be able to name the rule that chose it, without a device log.
private struct MatchDiagnosticsView: View {
    @Environment(SportsLibrary.self) private var library

    private var games: [SportsGame] {
        library.games(for: nil).filter { $0.isLive || $0.isUpcoming }
    }

    var body: some View {
        List {
            Section {
                if !library.automaticMatchingReady {
                    ProgressView("Matching\u{2026}")
                } else if games.isEmpty {
                    Text("No live or upcoming games to match.").foregroundStyle(.secondary)
                }
                ForEach(games) { game in
                    row(game)
                }
            } footer: {
                Text("A match needs a guide listing or a channel name that names both teams. Report a wrong game with the line shown under its channel.")
                    .lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Channel Matching")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ game: SportsGame) -> some View {
        let stream = library.stream(for: game)
        let evidence = library.matchEvidence(for: game)
        return VStack(alignment: .leading, spacing: 5) {
            Text(game.matchupLine).font(.inter(.subheadline, .semibold))
            Text("\(game.league.shortName) \u{00B7} \(game.broadcast.isEmpty ? "No network listed" : game.broadcast)")
                .font(.inter(.caption)).foregroundStyle(.secondary)
            if let stream {
                Text(stream.name).font(.inter(.caption, .medium))
                if let rejection = library.playbackRejection(for: game) {
                    Text(rejection.rawValue).font(.inter(.caption2)).foregroundStyle(LineupStyle.live)
                } else {
                    Text(evidence?.rawValue ?? "Matched earlier, evidence not recorded yet")
                        .font(.inter(.caption2))
                        .foregroundStyle(evidence == .dedicatedFeed ? Color.secondary : LineupStyle.warning)
                }
            } else {
                Text("No match \u{2014} opens the channel picker")
                    .font(.inter(.caption2)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The Library's options, in Settings

/// Remove Shelf, from Settings: every shelf that can go, each a tap to remove.
struct MobileRemoveShelvesView: View {
    @Environment(MediaLibrary.self) private var media

    var body: some View {
        List {
            Section {
                if media.showsCollectionsRow {
                    Button(role: .destructive) { media.setShowsCollectionsRow(false) } label: {
                        SettingsRow("Collections", symbol: "folder", titleColor: LineupStyle.live)
                    }
                }
                ForEach(media.removableShelves, id: \.id) { shelf in
                    Button(role: .destructive) { media.removeShelf(shelf) } label: {
                        SettingsRow(media.shelfName(shelf), symbol: "minus.circle", titleColor: LineupStyle.live)
                    }
                }
                if media.removableShelves.isEmpty && !media.showsCollectionsRow {
                    Text("No shelves to remove.").font(.inter(15)).foregroundStyle(LineupPanelStyle.quiet)
                }
            } footer: {
                Text("A removed shelf can be added back with Add Shelf.").lineupSettingsFooter()
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("Remove Shelf").navigationBarTitleDisplayMode(.inline)
    }
}

/// Whose films and shows the Library's VOD shows, with more than one Xtream
/// provider: all of them, or one by the name it was given.
struct MobileVODProviderView: View {
    @Environment(MediaLibrary.self) private var media

    var body: some View {
        let chosen = media.providerVODSelection
        List {
            Section {
                choice("All", symbol: "square.stack.3d.up", selected: chosen == nil) {
                    Task { await media.selectProviderVOD(nil) }
                }
                ForEach(media.providerVODChoices) { provider in
                    choice(provider.name, symbol: "antenna.radiowaves.left.and.right",
                           selected: chosen == provider.id) {
                        Task { await media.selectProviderVOD(provider.id) }
                    }
                }
            }
            .lineupSettingsRows()
        }
        .lineupSettingsList()
        .navigationTitle("VOD").navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRow(title: title, symbol: symbol) {
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LineupStyle.highlight)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
