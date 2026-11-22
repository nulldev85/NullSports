#if os(iOS)
import SwiftUI

/// Compact top-bar remote button shown across every iPhone tab only when an Apple TV
/// running Lineup is discovered on local Wi-Fi.
struct MobileTVRemoteButton: View {
    private var remote = MobileTVRemoteClient.shared

    var body: some View {
        if remote.isAvailable {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                remote.isPresented = true
            } label: {
                Image(systemName: "appletvremote.gen4.fill")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 36, height: 36)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(Color.black.opacity(0.36))
                        }
                    }
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apple TV Remote")
            .accessibilityHint("Controls Lineup on \(remote.selectedTV?.name ?? "Apple TV")")
        }
    }
}

/// Authentic dark-titanium Siri Remote sheet with Lineup's smart extras
/// (Now Playing, engine switcher, live/stats/last, tab bar, favorites, handoff)
/// neatly docked below the remote body.
struct MobileTVRemoteSheet: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    private var remote = MobileTVRemoteClient.shared
    private var activePlayback = MobileActivePlayback.shared

    @State private var showingSearch = false
    @State private var searchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @FocusState private var searchFieldFocused: Bool

    private static let tvTabs: [(tag: Int, title: String, symbol: String, chosenSymbol: String)] = [
        (0, "Sports", "sportscourt", "sportscourt.fill"),
        (1, "Guide", "tv", "tv.fill"),
        (2, "Library", "play.square.stack", "play.square.stack.fill"),
        (4, "Search", "magnifyingglass", "magnifyingglass"),
        (3, "Settings", "gearshape", "gearshape.fill")
    ]

    private var favoriteChannels: [XtreamStream] {
        Array(library.favoriteStreamOrder.compactMap { library.stream(withID: $0) }.prefix(12))
    }

    private var tvName: String {
        remote.selectedTV?.name ?? remote.tvState?.tvName ?? "Apple TV"
    }

    private var tvSupportsNavigation: Bool {
        guard let state = remote.tvState else { return true }
        return (state.protocolVersion ?? 1) >= TVRemoteProtocol.currentVersion
    }

    private var headerSubtitle: String {
        if let note = remote.statusNote, !remote.isConnected { return note }
        if let state = remote.tvState, state.isPlayerOpen {
            let engine = state.engineTitle.map { " · \($0)" } ?? ""
            return (state.isLive ? "Live" : (state.isPlaying ? "Playing" : "Paused")) + engine
        }
        return "Browsing \(TVRemoteProtocol.tabTitle(for: remote.tvState?.activeTab ?? 0))"
    }

    var body: some View {
        ZStack {
            remoteBackdrop

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    headerBar

                    if showingSearch {
                        inlineSearchBar
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if remote.isConnected && !tvSupportsNavigation {
                        updateTVBanner
                    }

                    if let session = activePlayback.current {
                        handoffStrip(session)
                    }

                    // Authentic Siri Remote hardware body
                    siriRemoteChassis
                        .padding(.vertical, 2)

                    // Bottom smart dock: Now Playing + Tabs + Favorites
                    VStack(spacing: 12) {
                        if let state = remote.tvState, state.isPlayerOpen {
                            nowPlayingDockCard(state)
                        }

                        tabBarStrip

                        if !favoriteChannels.isEmpty {
                            favoritesStrip
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: showingSearch)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: remote.tvState?.isPlayerOpen == true)
        .onAppear {
            remote.connectIfNeeded()
        }
        .onDisappear {
            searchDebounceTask?.cancel()
        }
    }

    // MARK: - Backdrop

    private var remoteBackdrop: some View {
        ZStack(alignment: .top) {
            Color(red: 0.028, green: 0.031, blue: 0.038).ignoresSafeArea()
            RadialGradient(
                colors: [
                    Color.white.opacity(0.055),
                    Color.clear
                ],
                center: .init(x: 0.5, y: 0.28),
                startRadius: 20,
                endRadius: 320
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            deviceSelector

            Spacer(minLength: 8)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showingSearch.toggle()
                if showingSearch {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        searchFieldFocused = true
                    }
                } else {
                    searchFieldFocused = false
                }
            } label: {
                Image(systemName: showingSearch ? "keyboard.chevron.compact.down" : "magnifyingglass")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(showingSearch ? LineupStyle.onHighlight : .white.opacity(0.84))
                    .frame(width: 34, height: 34)
                    .background(
                        showingSearch ? LineupStyle.highlight : Color.white.opacity(0.075),
                        in: Circle()
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(showingSearch ? 0 : 0.10), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingSearch ? "Hide Apple TV Keyboard" : "Search on Apple TV")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.80))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.075), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Remote")
        }
    }

    @ViewBuilder
    private var deviceSelector: some View {
        let dotColor: Color = remote.isConnected
            ? Color(red: 0.24, green: 0.86, blue: 0.54)
            : (remote.isConnecting ? Color.orange : Color.white.opacity(0.32))

        let labelContent = HStack(spacing: 10) {
            ZStack {
                Circle().fill(dotColor.opacity(0.20)).frame(width: 18, height: 18)
                Circle().fill(dotColor).frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(tvName)
                        .font(.inter(15.5, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if remote.discoveredTVs.count > 1 {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                Text(headerSubtitle)
                    .font(.inter(11.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(1)
            }
        }

        if remote.discoveredTVs.count > 1 {
            Menu {
                ForEach(remote.discoveredTVs) { tv in
                    Button {
                        remote.selectTV(tv)
                    } label: {
                        Label(tv.name, systemImage: tv.id == remote.selectedTV?.id ? "checkmark" : "appletv.fill")
                    }
                }
            } label: {
                labelContent
            }
            .buttonStyle(.plain)
        } else {
            labelContent
        }
    }

    private var updateTVBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.orange)
            Text("Install the latest Apple TV build to enable clickpad navigation and Options.")
                .font(.inter(11.5, .medium))
                .foregroundStyle(Color.white.opacity(0.78))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.8)
        )
    }

    // MARK: - Inline Search Keyboard

    private var inlineSearchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.5))
            TextField("Type to search on Apple TV…", text: $searchText)
                .font(.inter(14.5, .medium))
                .foregroundStyle(.white)
                .focused($searchFieldFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit {
                    searchDebounceTask?.cancel()
                    remote.send(.setSearchQuery(searchText))
                }
                .onChange(of: searchText) { _, value in
                    guard searchFieldFocused else { return }
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        remote.send(.setSearchQuery(value))
                    }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    remote.send(.setSearchQuery(""))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        )
    }

    // MARK: - Handoff Strip

    private func handoffStrip(_ session: MobileActivePlaybackSession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ON THIS IPHONE")
                    .font(.inter(9, .heavy)).tracking(0.8)
                    .foregroundStyle(LineupStyle.highlight)
                Text(session.title)
                    .font(.inter(13.5, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                remote.sendHandoff(session)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "tv.and.hifispeaker.fill")
                        .font(.system(size: 11.5, weight: .bold))
                    Text("Send to TV")
                        .font(.inter(12, .bold))
                }
                .foregroundStyle(LineupStyle.onHighlight)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(LineupStyle.highlight, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.45)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(LineupStyle.highlight.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LineupStyle.highlight.opacity(0.26), lineWidth: 0.9)
        )
    }

    // MARK: - Authentic Apple TV Siri Remote Body

    private var siriRemoteChassis: some View {
        let isPlayerOpen = remote.tvState?.isPlayerOpen == true
        let isPlaying = remote.tvState?.isPlaying == true
        let isMuted = remote.tvState?.isMuted == true
        let canNavigate = remote.isConnected && tvSupportsNavigation
        let bodyShape = RoundedRectangle(cornerRadius: 42, style: .continuous)

        return VStack(spacing: 18) {
            // Top bar inside remote: tiny microphone/LED dot + top-right Power/Close button
            HStack {
                Circle()
                    .fill(Color.black.opacity(0.65))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6))
                    .padding(.leading, 8)

                Spacer()

                Button {
                    if isPlayerOpen {
                        remote.send(.closePlayer, haptic: .medium)
                    } else {
                        remote.send(.navigate(.back), haptic: .light)
                    }
                } label: {
                    Image(systemName: isPlayerOpen ? "power" : "tv")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isPlayerOpen ? LineupStyle.highlight : Color.white.opacity(0.55))
                        .frame(width: 28, height: 28)
                        .background(Color(red: 0.09, green: 0.095, blue: 0.11), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7))
                        .shadow(color: Color.black.opacity(0.45), radius: 3, y: 1.5)
                }
                .buttonStyle(RemoteHardwareButtonStyle())
                .disabled(!remote.isConnected)
                .accessibilityLabel(isPlayerOpen ? "Close Apple TV Player" : "Apple TV Tabs")
            }
            .padding(.horizontal, 14)

            // Signature Siri Remote matte-black Clickpad Wheel
            SiriClickpadWheel(enabled: canNavigate) { navAction in
                let style: UIImpactFeedbackGenerator.FeedbackStyle = {
                    switch navAction {
                    case .select: .medium
                    case .holdSelect: .heavy
                    default: .soft
                    }
                }()
                remote.send(.navigate(navAction), haptic: style)
            }

            // Authentic 2-column Siri Remote button grid:
            // Row 1: Back (<) | Options (...)
            // Rows 2-3 Left: Play/Pause, Mute
            // Rows 2-3 Right: Vertical rocker pill (+15s / -15s when playing, Up/Down step when browsing)
            VStack(spacing: 14) {
                HStack(spacing: 22) {
                    siriRoundButton(symbol: "chevron.left", active: false) {
                        remote.send(.navigate(.back), haptic: .light)
                    }
                    .disabled(!canNavigate)
                    .opacity(canNavigate ? 1 : 0.48)
                    .accessibilityLabel("Back")

                    siriRoundButton(symbol: "ellipsis", active: false) {
                        remote.send(.navigate(.holdSelect), haptic: .medium)
                    }
                    .disabled(!canNavigate)
                    .opacity(canNavigate ? 1 : 0.48)
                    .accessibilityLabel("Options")
                }

                HStack(spacing: 22) {
                    VStack(spacing: 14) {
                        siriRoundButton(
                            symbol: isPlayerOpen ? (isPlaying ? "pause.fill" : "play.fill") : "playpause.fill",
                            active: isPlayerOpen && isPlaying
                        ) {
                            if isPlayerOpen {
                                remote.send(.playPause, haptic: .medium)
                            } else {
                                remote.send(.navigate(.select), haptic: .medium)
                            }
                        }
                        .disabled(!remote.isConnected)
                        .opacity(remote.isConnected ? 1 : 0.48)
                        .accessibilityLabel(isPlaying ? "Pause" : "Play")

                        siriRoundButton(
                            symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            active: isMuted
                        ) {
                            remote.send(.toggleMute, haptic: .light)
                        }
                        .disabled(!remote.isConnected)
                        .opacity(remote.isConnected ? 1 : 0.48)
                        .accessibilityLabel(isMuted ? "Unmute" : "Mute")
                    }

                    // Iconic Siri Remote vertical rocker pill
                    siriRockerPill(isPlayerOpen: isPlayerOpen)
                        .disabled(!remote.isConnected)
                        .opacity(remote.isConnected ? 1 : 0.48)
                }
            }
            .padding(.bottom, 6)
        }
        .padding(.vertical, 16)
        .frame(width: 204)
        .background {
            // Brushed dark space-gray aluminum chassis
            bodyShape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.21, blue: 0.235),
                        Color(red: 0.145, green: 0.155, blue: 0.175),
                        Color(red: 0.115, green: 0.122, blue: 0.140)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .overlay(
            bodyShape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.32),
                        Color.white.opacity(0.11),
                        Color.white.opacity(0.05)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1.1
            )
        )
        .shadow(color: Color.black.opacity(0.65), radius: 26, y: 14)
    }

    private func siriRoundButton(symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.88))
                .frame(width: 54, height: 54)
                .background {
                    Circle().fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.085, green: 0.090, blue: 0.105),
                                Color(red: 0.050, green: 0.054, blue: 0.064)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .overlay(
                    Circle().strokeBorder(
                        active ? LineupStyle.highlight.opacity(0.55) : Color.white.opacity(0.10),
                        lineWidth: 0.9
                    )
                )
                .shadow(color: Color.black.opacity(0.50), radius: 5, y: 2.5)
        }
        .buttonStyle(RemoteHardwareButtonStyle())
    }

    private func siriRockerPill(isPlayerOpen: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                if isPlayerOpen {
                    remote.send(.seekBy(15), haptic: .light)
                } else {
                    remote.send(.navigate(.up), haptic: .soft)
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: isPlayerOpen ? "goforward.15" : "plus")
                        .font(.system(size: 14.5, weight: .bold))
                }
                .foregroundStyle(Color.white.opacity(0.86))
                .frame(width: 54, height: 61)
                .contentShape(Rectangle())
            }
            .buttonStyle(RemoteHardwareButtonStyle())
            .accessibilityLabel(isPlayerOpen ? "Skip forward 15 seconds" : "Move up")

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 30, height: 0.8)

            Button {
                if isPlayerOpen {
                    remote.send(.seekBy(-15), haptic: .light)
                } else {
                    remote.send(.navigate(.down), haptic: .soft)
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: isPlayerOpen ? "gobackward.15" : "minus")
                        .font(.system(size: 14.5, weight: .bold))
                }
                .foregroundStyle(Color.white.opacity(0.86))
                .frame(width: 54, height: 61)
                .contentShape(Rectangle())
            }
            .buttonStyle(RemoteHardwareButtonStyle())
            .accessibilityLabel(isPlayerOpen ? "Skip back 15 seconds" : "Move down")
        }
        .frame(width: 54, height: 122)
        .background {
            Capsule().fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.085, green: 0.090, blue: 0.105),
                        Color(red: 0.050, green: 0.054, blue: 0.064)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.9))
        .shadow(color: Color.black.opacity(0.50), radius: 5, y: 2.5)
    }

    // MARK: - Bottom Smart Dock: Now Playing

    private func nowPlayingDockCard(_ state: TVRemoteState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if state.isLive {
                            Circle().fill(LineupStyle.liveStatus).frame(width: 6, height: 6)
                            Text("LIVE")
                                .font(.inter(9.5, .heavy)).tracking(0.8)
                                .foregroundStyle(LineupStyle.liveStatus)
                        } else {
                            Text(state.isPlaying ? "PLAYING" : "PAUSED")
                                .font(.inter(9.5, .heavy)).tracking(0.8)
                                .foregroundStyle(Color.white.opacity(0.54))
                        }
                        if let subtitle = state.subtitle, !subtitle.isEmpty {
                            Text("· \(subtitle)")
                                .font(.inter(11, .medium))
                                .foregroundStyle(Color.white.opacity(0.50))
                                .lineLimit(1)
                        }
                    }
                    Text(state.title ?? "Playing")
                        .font(.inter(14.5, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !state.availableEngines.isEmpty {
                    Menu {
                        ForEach(state.availableEngines) { option in
                            Button {
                                remote.send(.switchEngine(option.id))
                            } label: {
                                Label(option.title, systemImage: state.engine == option.id ? "checkmark" : "cpu")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(state.engineTitle ?? "Engine")
                                .font(.inter(11, .bold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .opacity(0.65)
                        }
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 9).padding(.vertical, 5.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7))
                    }
                }
            }

            if !state.isLive && state.duration > 0 {
                VStack(spacing: 4) {
                    GeometryReader { geo in
                        let fraction = min(max(state.elapsed / max(state.duration, 1), 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.11))
                            Capsule().fill(.white.opacity(0.84))
                                .frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 2.5)
                    HStack {
                        Text(Self.clock(state.elapsed))
                        Spacer()
                        Text(Self.clock(state.duration))
                    }
                    .font(.interDigits(10.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.46))
                }
            }

            // Extra smart playback actions (Go Live, Last Channel, Live Stats)
            if state.isLive || state.lastChannelName != nil || state.statsAvailable {
                HStack(spacing: 8) {
                    if state.isLive {
                        dockChip(symbol: "dot.radiowaves.left.and.right", title: "Go Live", active: false) {
                            remote.send(.goLive)
                        }
                    }
                    if state.lastChannelName != nil {
                        dockChip(symbol: "arrow.uturn.backward", title: "Last", active: false) {
                            remote.send(.lastChannel)
                        }
                    }
                    if state.statsAvailable {
                        dockChip(symbol: "chart.bar.xaxis", title: "Live Stats", active: state.statsShown) {
                            remote.send(.toggleStats)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.8)
        )
    }

    private func dockChip(symbol: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold))
                Text(title)
                    .font(.inter(11, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? LineupStyle.onHighlight : .white.opacity(0.84))
            .padding(.horizontal, 11).padding(.vertical, 6.5)
            .background(
                active ? LineupStyle.highlight : Color.white.opacity(0.07),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(active ? 0 : 0.09), lineWidth: 0.7))
        }
        .buttonStyle(RemoteHardwareButtonStyle())
    }

    // MARK: - Bottom Smart Dock: Unified Tab Bar

    private var tabBarStrip: some View {
        HStack(spacing: 4) {
            ForEach(Self.tvTabs, id: \.tag) { item in
                let active = remote.tvState?.activeTab == item.tag && remote.tvState?.isPlayerOpen != true
                Button {
                    remote.send(.selectTab(item.tag), haptic: .light)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: active ? item.chosenSymbol : item.symbol)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.54))
                        Text(item.title)
                            .font(.inter(9.5, active ? .bold : .semibold))
                            .foregroundStyle(active ? .white : Color.white.opacity(0.54))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8.5)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color.white.opacity(0.11))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4.5)
        .background(Color.white.opacity(0.045), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8))
        .opacity(remote.isConnected ? 1 : 0.48)
        .disabled(!remote.isConnected)
    }

    // MARK: - Bottom Smart Dock: Favorites

    private var favoritesStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("FAVORITES")
                .font(.inter(9.5, .heavy)).tracking(0.9)
                .foregroundStyle(Color.white.opacity(0.40))
                .padding(.leading, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(favoriteChannels) { stream in
                        Button {
                            guard let url = library.playbackURLs(for: stream).first else { return }
                            remote.send(.tuneFavorite(
                                streamID: stream.id,
                                name: stream.name,
                                url: url.absoluteString
                            ), haptic: .medium)
                        } label: {
                            HStack(spacing: 7) {
                                TeamBadge(url: stream.streamIcon ?? "", fallback: "TV", size: 22, tight: true)
                                Text(stream.name)
                                    .font(.inter(12, .semibold))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                            }
                            .padding(.leading, 7).padding(.trailing, 11).padding(.vertical, 6.5)
                            .background(Color.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.085), lineWidth: 0.7))
                        }
                        .buttonStyle(RemoteHardwareButtonStyle())
                    }
                }
            }
        }
        .opacity(remote.isConnected ? 1 : 0.48)
        .disabled(!remote.isConnected)
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - Authentic Matte-Black Siri Remote Clickpad Wheel

private struct SiriClickpadWheel: View {
    let enabled: Bool
    let onAction: (TVRemoteNavAction) -> Void

    private static let outerSize: CGFloat = 156
    private static let centerSize: CGFloat = 72

    @State private var activeHighlight: TVRemoteNavAction?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var longPressTask: Task<Void, Never>?
    @State private var didFireLongPress = false
    @State private var didSwipeThisDrag = false
    @State private var dragStart: CGPoint?

    var body: some View {
        ZStack {
            // Outer matte-black clickpad ring
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.082, green: 0.088, blue: 0.102),
                            Color(red: 0.044, green: 0.048, blue: 0.058)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.18),
                                Color.white.opacity(0.06),
                                Color.black.opacity(0.45)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(0.55), radius: 8, y: 4)

            // Directional glow feedback
            if let highlight = activeHighlight, highlight != .select && highlight != .holdSelect {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.16), Color.clear],
                            center: glowCenter(for: highlight),
                            startRadius: 2,
                            endRadius: 54
                        )
                    )
                    .allowsHitTesting(false)
            }

            // Signature Siri Remote cardinal micro-dots
            cardinalDot(.up).offset(y: -57)
            cardinalDot(.down).offset(y: 57)
            cardinalDot(.left).offset(x: -57)
            cardinalDot(.right).offset(x: 57)

            // Recessed center Select disc
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.048, green: 0.052, blue: 0.062),
                            Color(red: 0.078, green: 0.084, blue: 0.098)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: Self.centerSize, height: Self.centerSize)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(activeHighlight == .select || activeHighlight == .holdSelect ? 0.38 : 0.12),
                                Color.white.opacity(0.03)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
                )
                .scaleEffect(activeHighlight == .select ? 0.92 : (activeHighlight == .holdSelect ? 1.06 : 1.0))
        }
        .frame(width: Self.outerSize, height: Self.outerSize)
        .contentShape(Circle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard enabled else { return }
                    if dragStart == nil {
                        dragStart = value.startLocation
                        didFireLongPress = false
                        didSwipeThisDrag = false
                        scheduleLongPress()
                    }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if hypot(dx, dy) > 12 {
                        longPressTask?.cancel()
                        longPressTask = nil
                    }
                    if !didSwipeThisDrag && !didFireLongPress && hypot(dx, dy) >= 24 {
                        didSwipeThisDrag = true
                        let direction: TVRemoteNavAction = abs(dx) > abs(dy)
                            ? (dx > 0 ? .right : .left)
                            : (dy > 0 ? .down : .up)
                        fire(direction)
                    }
                }
                .onEnded { value in
                    longPressTask?.cancel()
                    longPressTask = nil
                    defer {
                        dragStart = nil
                        didSwipeThisDrag = false
                        didFireLongPress = false
                    }
                    guard enabled, !didSwipeThisDrag, !didFireLongPress else { return }
                    fire(tapAction(at: value.location))
                }
        )
        .opacity(enabled ? 1 : 0.48)
        .animation(.easeOut(duration: 0.14), value: activeHighlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apple TV Clickpad")
        .accessibilityHint("Tap or swipe ring to navigate, tap center to select, or press and hold for options")
    }

    private func cardinalDot(_ direction: TVRemoteNavAction) -> some View {
        let lit = activeHighlight == direction
        return Circle()
            .fill(lit ? Color.white : Color.white.opacity(0.36))
            .frame(width: lit ? 6 : 4, height: lit ? 6 : 4)
            .allowsHitTesting(false)
    }

    private func glowCenter(for direction: TVRemoteNavAction) -> UnitPoint {
        switch direction {
        case .up: .top
        case .down: .bottom
        case .left: .leading
        case .right: .trailing
        default: .center
        }
    }

    private func tapAction(at point: CGPoint) -> TVRemoteNavAction {
        let center = Self.outerSize / 2
        let dx = point.x - center
        let dy = point.y - center
        if hypot(dx, dy) <= (Self.centerSize / 2) + 3 {
            return .select
        }
        if abs(dx) > abs(dy) {
            return dx < 0 ? .left : .right
        } else {
            return dy < 0 ? .up : .down
        }
    }

    private func scheduleLongPress() {
        longPressTask?.cancel()
        longPressTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, !didSwipeThisDrag else { return }
            didFireLongPress = true
            fire(.holdSelect)
        }
    }

    private func fire(_ action: TVRemoteNavAction) {
        activeHighlight = action
        onAction(action)
        highlightResetTask?.cancel()
        highlightResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                activeHighlight = nil
            }
        }
    }
}

private struct RemoteHardwareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif
