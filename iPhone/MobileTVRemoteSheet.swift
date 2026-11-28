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
                ZStack(alignment: .bottomTrailing) {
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

                    if remote.isConnected {
                        Circle()
                            .fill(Color(red: 0.22, green: 0.88, blue: 0.54))
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.75), lineWidth: 1.5))
                            .offset(x: 1, y: 1)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apple TV Remote")
            .accessibilityHint("Controls Lineup on \(remote.selectedTV?.name ?? "Apple TV")")
        }
    }
}

/// Bespoke Lineup Apple TV Remote matching Lineup's obsidian glass aesthetic:
/// full-width sculpted glass touch & clickpad deck, machined Bento hardware keys,
/// live now-playing console, matched-geometry TV tab dock, keyboard search, and handoff.
struct MobileTVRemoteSheet: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    private var remote = MobileTVRemoteClient.shared
    private var activePlayback = MobileActivePlayback.shared

    @Namespace private var tabDockNamespace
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
                        handoffCard(session)
                    }

                    if let state = remote.tvState, state.isPlayerOpen {
                        nowPlayingCard(state)
                    }

                    RemoteTouchDeck(enabled: remote.isConnected && tvSupportsNavigation) { navAction in
                        let style: UIImpactFeedbackGenerator.FeedbackStyle = {
                            switch navAction {
                            case .select: .medium
                            case .holdSelect: .heavy
                            default: .soft
                            }
                        }()
                        remote.send(.navigate(navAction), haptic: style)
                    }

                    primaryHardwareRow

                    secondaryControlBar

                    tabDock

                    if !favoriteChannels.isEmpty {
                        favoritesRail
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 28)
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

    // MARK: - Atmospheric Backdrop

    private var remoteBackdrop: some View {
        let isPlaying = remote.tvState?.isPlayerOpen == true
        let isLive = remote.tvState?.isLive == true
        let auraColor: Color = isLive ? LineupStyle.liveStatus : LineupStyle.highlight

        return ZStack(alignment: .top) {
            LineupPresentationStyle.ground.ignoresSafeArea()

            // Soft top ambient wash matching Lineup's player & detail headers
            LinearGradient(
                colors: [
                    auraColor.opacity(isPlaying ? 0.17 : (remote.isConnected ? 0.11 : 0.04)),
                    Color.white.opacity(0.025),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 280)
            .ignoresSafeArea()

            // Subtle radial depth halo behind the touch deck
            RadialGradient(
                colors: [
                    auraColor.opacity(remote.isConnected ? 0.09 : 0.02),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.42),
                startRadius: 20,
                endRadius: 260
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            devicePill

            Spacer(minLength: 6)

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
                Image(systemName: showingSearch ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(showingSearch ? LineupStyle.onHighlight : .white.opacity(0.88))
                    .frame(width: 38, height: 38)
                    .background {
                        if showingSearch {
                            Circle().fill(LineupStyle.highlight)
                        } else {
                            ZStack {
                                Circle().fill(.ultraThinMaterial)
                                Circle().fill(Color.white.opacity(0.06))
                            }
                        }
                    }
                    .overlay(Circle().strokeBorder(Color.white.opacity(showingSearch ? 0.20 : 0.14), lineWidth: 0.85))
                    .shadow(color: showingSearch ? LineupStyle.highlight.opacity(0.32) : .clear, radius: 10, y: 3)
            }
            .buttonStyle(RemoteKeyPressStyle())
            .accessibilityLabel(showingSearch ? "Hide Apple TV Keyboard" : "Search on Apple TV")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
                    .frame(width: 38, height: 38)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(Color.white.opacity(0.06))
                        }
                    }
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.85))
            }
            .buttonStyle(RemoteKeyPressStyle())
            .accessibilityLabel("Close Remote")
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var devicePill: some View {
        let dotColor: Color = remote.isConnected
            ? Color(red: 0.22, green: 0.88, blue: 0.54)
            : (remote.isConnecting ? Color.orange : Color.white.opacity(0.32))

        let pillContent = HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "appletv.fill")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(remote.isConnected ? .white : Color.white.opacity(0.55))
                    .frame(width: 32, height: 32)
                    .background(
                        LinearGradient(
                            colors: [
                                (remote.isConnected ? LineupStyle.highlight : Color.white).opacity(0.24),
                                Color.white.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )

                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(LineupPresentationStyle.ground, lineWidth: 1.6))
                    .shadow(color: dotColor.opacity(0.7), radius: 4)
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(tvName)
                        .font(.inter(15.5, .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if remote.discoveredTVs.count > 1 {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                Text(headerSubtitle)
                    .font(.inter(11.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 13)
        .padding(.vertical, 5)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.white.opacity(0.045))
            }
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8))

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
                pillContent
            }
            .buttonStyle(.plain)
        } else {
            pillContent
        }
    }

    private var updateTVBanner: some View {
        HStack(spacing: 9) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.orange)
            Text("Install the latest Apple TV build to enable clickpad navigation and Options.")
                .font(.inter(12, .medium))
                .foregroundStyle(Color.white.opacity(0.84))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.85)
        )
    }

    // MARK: - Inline Apple TV Keyboard Search

    private var inlineSearchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(LineupStyle.highlight)
            TextField("Type to search on Apple TV…", text: $searchText)
                .font(.inter(15, .medium))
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
                        .font(.system(size: 17))
                        .foregroundStyle(Color.white.opacity(0.48))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(searchFieldFocused ? LineupStyle.highlight.opacity(0.55) : Color.white.opacity(0.12),
                              lineWidth: searchFieldFocused ? 1.1 : 0.8)
        )
    }

    // MARK: - Handoff Card

    private func handoffCard(_ session: MobileActivePlaybackSession) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(LineupStyle.highlight)
                .frame(width: 34, height: 34)
                .background(LineupStyle.highlight.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(LineupStyle.highlight.opacity(0.32), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("PLAYING ON IPHONE")
                    .font(.inter(9.5, .heavy)).tracking(0.8)
                    .foregroundStyle(LineupStyle.highlight)
                Text(session.title)
                    .font(.inter(14, .bold))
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
                        .font(.inter(12.5, .bold))
                }
                .foregroundStyle(LineupStyle.onHighlight)
                .padding(.horizontal, 13).padding(.vertical, 8.5)
                .background(LineupStyle.highlight, in: Capsule())
                .shadow(color: LineupStyle.highlight.opacity(0.32), radius: 8, y: 2)
            }
            .buttonStyle(RemoteKeyPressStyle())
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.45)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(LineupPanelStyle.fill)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [LineupStyle.highlight.opacity(0.14), .clear],
                                         startPoint: .leading, endPoint: .trailing))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LineupStyle.highlight.opacity(0.28), lineWidth: 0.9)
        )
    }

    // MARK: - Now Playing Console Card

    private func nowPlayingCard(_ state: TVRemoteState) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if state.isLive {
                            HStack(spacing: 4) {
                                Circle().fill(LineupStyle.liveStatus).frame(width: 6, height: 6)
                                Text("LIVE")
                                    .font(.inter(9.5, .heavy)).tracking(0.8)
                                    .foregroundStyle(LineupStyle.liveStatus)
                            }
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(LineupStyle.liveStatus.opacity(0.16), in: Capsule())
                        } else {
                            Text(state.isPlaying ? "PLAYING" : "PAUSED")
                                .font(.inter(9.5, .heavy)).tracking(0.8)
                                .foregroundStyle(state.isPlaying ? LineupStyle.highlight : Color.white.opacity(0.56))
                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                .background((state.isPlaying ? LineupStyle.highlight : Color.white).opacity(0.12), in: Capsule())
                        }

                        if let subtitle = state.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.inter(11.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.56))
                                .lineLimit(1)
                        }
                    }

                    Text(state.title ?? "Playing")
                        .font(.inter(16, .heavy))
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
                            Image(systemName: "cpu")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(LineupStyle.highlight)
                            Text(state.engineTitle ?? "Engine")
                                .font(.inter(11.5, .bold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .opacity(0.6)
                        }
                        .foregroundStyle(.white.opacity(0.90))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                    }
                }

                Button {
                    remote.send(.closePlayer, haptic: .medium)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.84))
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.09), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                }
                .buttonStyle(RemoteKeyPressStyle())
                .accessibilityLabel("Close Apple TV Player")
            }

            if !state.isLive && state.duration > 0 {
                VStack(spacing: 5) {
                    GeometryReader { geo in
                        let fraction = min(max(state.elapsed / max(state.duration, 1), 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule()
                                .fill(LinearGradient(
                                    colors: [LineupStyle.highlight.opacity(0.85), LineupStyle.highlight],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ))
                                .frame(width: max(6, geo.size.width * fraction))
                                .shadow(color: LineupStyle.highlight.opacity(0.45), radius: 4)
                        }
                    }
                    .frame(height: 4)

                    HStack {
                        Text(Self.clock(state.elapsed))
                        Spacer()
                        Text("-\(Self.clock(max(0, state.duration - state.elapsed)))")
                    }
                    .font(.interDigits(11, .semibold))
                    .foregroundStyle(Color.white.opacity(0.50))
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(LineupPanelStyle.fill.opacity(0.90))
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [(state.isLive ? LineupStyle.liveStatus : LineupStyle.highlight).opacity(0.10), .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 44)
                    Spacer(minLength: 0)
                }
                .clipShape(shape)
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 0.85
            )
        )
    }

    // MARK: - Primary Machined Hardware Row (Back · Play/Pause · Options)

    private var primaryHardwareRow: some View {
        let isPlaying = remote.tvState?.isPlaying == true
        let isPlayerOpen = remote.tvState?.isPlayerOpen == true

        return HStack(spacing: 10) {
            hardwareKey(
                symbol: "chevron.left",
                label: "Back",
                prominent: false,
                enabled: remote.isConnected && tvSupportsNavigation
            ) {
                remote.send(.navigate(.back), haptic: .light)
            }

            hardwareKey(
                symbol: isPlayerOpen ? (isPlaying ? "pause.fill" : "play.fill") : "playpause.fill",
                label: isPlayerOpen ? (isPlaying ? "Pause" : "Play") : "Play / Pause",
                prominent: true,
                accented: isPlayerOpen && isPlaying,
                enabled: remote.isConnected
            ) {
                if isPlayerOpen {
                    remote.send(.playPause, haptic: .medium)
                } else {
                    remote.send(.navigate(.select), haptic: .medium)
                }
            }
            .frame(maxWidth: .infinity)

            hardwareKey(
                symbol: "slider.horizontal.3",
                label: "Options",
                prominent: false,
                enabled: remote.isConnected && tvSupportsNavigation
            ) {
                remote.send(.navigate(.holdSelect), haptic: .medium)
            }
        }
    }

    private func hardwareKey(
        symbol: String,
        label: String,
        prominent: Bool,
        accented: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        return Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: prominent ? 20 : 16, weight: .bold, design: .rounded))
                    .foregroundStyle(accented ? LineupStyle.onHighlight : .white.opacity(0.94))
                Text(label)
                    .font(.inter(10.5, .semibold))
                    .foregroundStyle(accented ? LineupStyle.onHighlight.opacity(0.84) : Color.white.opacity(0.56))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background {
                if accented {
                    shape.fill(
                        LinearGradient(
                            colors: [LineupStyle.highlight, LineupStyle.highlight.opacity(0.76)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                } else {
                    ZStack {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.145, green: 0.152, blue: 0.175),
                                    Color(red: 0.088, green: 0.094, blue: 0.112)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        if prominent {
                            shape.fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.08), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                        }
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(accented ? 0.32 : (prominent ? 0.22 : 0.16)),
                            Color.white.opacity(0.04)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: accented ? LineupStyle.highlight.opacity(0.32) : Color.black.opacity(0.36),
                radius: accented ? 12 : 6,
                y: 4
            )
        }
        .buttonStyle(RemoteKeyPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.44)
    }

    // MARK: - Secondary Control Strip (Mute + Contextual Playback Actions)

    private var secondaryControlBar: some View {
        let state = remote.tvState
        let isMuted = state?.isMuted == true
        let isPlayerOpen = state?.isPlayerOpen == true

        return HStack(spacing: 4) {
            if isPlayerOpen {
                stripAction(symbol: "gobackward.15", title: "-15s", active: false) {
                    remote.send(.seekBy(-15))
                }
            }

            stripAction(
                symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: isMuted ? "Muted" : "Mute",
                active: isMuted,
                activeColor: LineupStyle.liveStatus
            ) {
                remote.send(.toggleMute, haptic: .light)
            }

            if let state, state.isPlayerOpen {
                if state.isLive {
                    stripAction(symbol: "dot.radiowaves.left.and.right", title: "Live", active: false) {
                        remote.send(.goLive)
                    }
                }
                if state.lastChannelName != nil {
                    stripAction(symbol: "arrow.uturn.backward", title: "Last", active: false) {
                        remote.send(.lastChannel)
                    }
                }
                if state.statsAvailable {
                    stripAction(symbol: "waveform.path.ecg", title: "Stats", active: state.statsShown) {
                        remote.send(.toggleStats)
                    }
                }
                stripAction(symbol: "goforward.15", title: "+15s", active: false) {
                    remote.send(.seekBy(15))
                }
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85)
        )
        .opacity(remote.isConnected ? 1 : 0.44)
        .disabled(!remote.isConnected)
    }

    private func stripAction(
        symbol: String,
        title: String,
        active: Bool,
        activeColor: Color = LineupStyle.highlight,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                Text(title)
                    .font(.inter(11.5, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? .white : Color.white.opacity(0.78))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(activeColor.opacity(0.26))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(activeColor.opacity(0.55), lineWidth: 0.9)
                        )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(RemoteKeyPressStyle())
    }

    // MARK: - Segmented Apple TV Tab Dock (Matches PlaybackOptionsPanel)

    private var tabDock: some View {
        HStack(spacing: 3) {
            ForEach(Self.tvTabs, id: \.tag) { item in
                let active = remote.tvState?.activeTab == item.tag && remote.tvState?.isPlayerOpen != true
                Button {
                    remote.send(.selectTab(item.tag), haptic: .light)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: active ? item.chosenSymbol : item.symbol)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(active ? LineupStyle.highlight : Color.white.opacity(0.56))
                        Text(item.title)
                            .font(.inter(10, active ? .bold : .semibold))
                            .foregroundStyle(active ? .white : Color.white.opacity(0.56))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(LineupStyle.highlight.opacity(0.18))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .strokeBorder(LineupStyle.highlight.opacity(0.42), lineWidth: 0.9)
                                )
                                .matchedGeometryEffect(id: "remoteActiveTab", in: tabDockNamespace)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(RemoteKeyPressStyle())
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85)
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: remote.tvState?.activeTab)
        .opacity(remote.isConnected ? 1 : 0.44)
        .disabled(!remote.isConnected)
    }

    // MARK: - Quick Tune Favorites Rail

    private var favoritesRail: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(LineupStyle.highlight)
                Text("QUICK TUNE")
                    .font(.inter(10.5, .heavy)).tracking(0.9)
                    .foregroundStyle(Color.white.opacity(0.46))
            }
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
                            HStack(spacing: 8) {
                                TeamBadge(url: stream.streamIcon ?? "", fallback: "TV", size: 26, tight: true)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                Text(stream.name)
                                    .font(.inter(12.5, .semibold))
                                    .foregroundStyle(.white.opacity(0.90))
                                    .lineLimit(1)
                            }
                            .padding(.leading, 7).padding(.trailing, 12).padding(.vertical, 7)
                            .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(RemoteKeyPressStyle())
                    }
                }
            }
        }
        .opacity(remote.isConnected ? 1 : 0.44)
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

// MARK: - Bespoke Sculpted Glass Touch & Clickpad Deck

private struct RemoteTouchDeck: View {
    let enabled: Bool
    let onAction: (TVRemoteNavAction) -> Void

    private static let deckHeight: CGFloat = 236
    private static let ringSize: CGFloat = 168
    private static let centerSize: CGFloat = 76

    @State private var activeHighlight: TVRemoteNavAction?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var longPressTask: Task<Void, Never>?
    @State private var didFireLongPress = false
    @State private var didSwipeThisDrag = false
    @State private var dragStart: CGPoint?
    @State private var hasInteracted = false

    var body: some View {
        let deckShape = RoundedRectangle(cornerRadius: 34, style: .continuous)

        GeometryReader { geo in
            ZStack {
                // Machined obsidian glass deck housing
                deckShape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.125, green: 0.132, blue: 0.156),
                                Color(red: 0.068, green: 0.072, blue: 0.088),
                                Color(red: 0.052, green: 0.056, blue: 0.068)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Top ambient specular sheen
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.white.opacity(0.085), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 64)
                    Spacer(minLength: 0)
                }
                .clipShape(deckShape)
                .allowsHitTesting(false)

                // Directional accent light bloom on swipe / cardinal tap
                if let highlight = activeHighlight, highlight != .select && highlight != .holdSelect {
                    deckShape
                        .fill(
                            RadialGradient(
                                colors: [LineupStyle.highlight.opacity(0.28), Color.clear],
                                center: glowCenter(for: highlight),
                                startRadius: 8,
                                endRadius: 150
                            )
                        )
                        .allowsHitTesting(false)
                }

                // Precision inlaid circular click-ring
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.045),
                                Color.black.opacity(0.18)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: Self.ringSize, height: Self.ringSize)
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                    )
                    .allowsHitTesting(false)

                // Cardinal chevrons embedded along the precision ring
                directionalIndicator(.up, symbol: "chevron.up")
                    .offset(y: -59)
                directionalIndicator(.down, symbol: "chevron.down")
                    .offset(y: 59)
                directionalIndicator(.left, symbol: "chevron.left")
                    .offset(x: -59)
                directionalIndicator(.right, symbol: "chevron.right")
                    .offset(x: 59)

                // Sculpted recessed center Select dome
                let isSelect = activeHighlight == .select
                let isHold = activeHighlight == .holdSelect
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.055, green: 0.060, blue: 0.074),
                                    Color(red: 0.105, green: 0.112, blue: 0.132)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    if isSelect || isHold {
                        Circle()
                            .fill(LineupStyle.highlight.opacity(isHold ? 0.30 : 0.18))
                    }
                    Circle()
                        .fill(isSelect || isHold ? LineupStyle.highlight : Color.white.opacity(0.26))
                        .frame(width: 7, height: 7)
                        .shadow(color: (isSelect || isHold) ? LineupStyle.highlight.opacity(0.8) : .clear, radius: 6)
                }
                .frame(width: Self.centerSize, height: Self.centerSize)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                (isSelect || isHold ? LineupStyle.highlight : Color.white).opacity(isSelect || isHold ? 0.72 : 0.18),
                                Color.white.opacity(0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isSelect || isHold ? 1.4 : 0.9
                    )
                )
                .shadow(color: (isSelect || isHold) ? LineupStyle.highlight.opacity(0.32) : Color.black.opacity(0.45),
                        radius: (isSelect || isHold) ? 14 : 8, y: 3)
                .scaleEffect(isSelect ? 0.92 : (isHold ? 1.07 : 1.0))
                .allowsHitTesting(false)

                // Subtle gesture hint tucked cleanly along the bottom edge
                VStack {
                    Spacer(minLength: 0)
                    Text("Swipe anywhere · Tap center to select")
                        .font(.inter(10, .semibold))
                        .tracking(0.2)
                        .foregroundStyle(Color.white.opacity(hasInteracted ? 0.18 : 0.34))
                        .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
            }
            .overlay(
                deckShape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.22),
                            Color.white.opacity(0.08),
                            Color.white.opacity(0.04)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.50), radius: 22, y: 12)
            .contentShape(deckShape)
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
                        if hypot(dx, dy) > 14 {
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
                        fire(tapAction(at: value.location, in: geo.size))
                    }
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.deckHeight)
        .opacity(enabled ? 1 : 0.44)
        .animation(.easeOut(duration: 0.14), value: activeHighlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apple TV Touchpad and Clickpad")
        .accessibilityHint("Swipe anywhere or tap edges to navigate, tap center to select, or press and hold for options")
    }

    private func directionalIndicator(_ direction: TVRemoteNavAction, symbol: String) -> some View {
        let lit = activeHighlight == direction
        return Image(systemName: symbol)
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(lit ? LineupStyle.highlight : Color.white.opacity(0.36))
            .scaleEffect(lit ? 1.24 : 1.0)
            .shadow(color: lit ? LineupStyle.highlight.opacity(0.75) : .clear, radius: 6)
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

    private func tapAction(at point: CGPoint, in size: CGSize) -> TVRemoteNavAction {
        let dx = point.x - size.width / 2
        let dy = point.y - size.height / 2
        if hypot(dx, dy) <= (Self.centerSize / 2) + 6 {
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
        if !hasInteracted { hasInteracted = true }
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

private struct RemoteKeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.80 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif
