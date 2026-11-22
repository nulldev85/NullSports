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
                ZStack(alignment: .topTrailing) {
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

                    if remote.tvState?.isPlaying == true {
                        Circle()
                            .fill(LineupStyle.liveStatus)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(Color.black, lineWidth: 1.2))
                            .offset(x: -1, y: 1)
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

/// Sleek obsidian Apple TV remote sheet with a precision circular Siri-style clickpad wheel,
/// sculpted hardware buttons, live playback controls, keyboard search, and one-tap handoff.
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
                VStack(spacing: 16) {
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

                    if let state = remote.tvState, state.isPlayerOpen {
                        nowPlayingStrip(state)
                    }

                    RemoteClickpadWheel(enabled: remote.isConnected && tvSupportsNavigation) { navAction in
                        let style: UIImpactFeedbackGenerator.FeedbackStyle = {
                            switch navAction {
                            case .select: .medium
                            case .holdSelect: .heavy
                            default: .soft
                            }
                        }()
                        remote.send(.navigate(navAction), haptic: style)
                    }
                    .padding(.vertical, 4)

                    hardwareButtonCluster

                    if let state = remote.tvState, state.isPlayerOpen {
                        playbackQuickRow(state)
                    }

                    tabBarStrip

                    if !favoriteChannels.isEmpty {
                        favoritesStrip
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 26)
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
            Color(red: 0.032, green: 0.035, blue: 0.043).ignoresSafeArea()
            RadialGradient(
                colors: [
                    (remote.tvState?.isPlayerOpen == true ? LineupStyle.highlight : Color.white)
                        .opacity(remote.tvState?.isPlayerOpen == true ? 0.09 : 0.04),
                    Color.clear
                ],
                center: .top,
                startRadius: 10,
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
        .padding(.top, 2)
    }

    @ViewBuilder
    private var deviceSelector: some View {
        let dotColor: Color = remote.isConnected
            ? Color(red: 0.24, green: 0.86, blue: 0.54)
            : (remote.isConnecting ? Color.orange : Color.white.opacity(0.32))

        let labelContent = HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(dotColor.opacity(0.20))
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(tvName)
                        .font(.inter(16, .bold))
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
                    .foregroundStyle(Color.white.opacity(0.54))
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

    // MARK: - Inline Apple TV Keyboard Search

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
        .padding(.horizontal, 14).padding(.vertical, 11)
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
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(LineupStyle.highlight.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LineupStyle.highlight.opacity(0.26), lineWidth: 0.9)
        )
    }

    // MARK: - Compact Now Playing Strip

    private func nowPlayingStrip(_ state: TVRemoteState) -> some View {
        VStack(alignment: .leading, spacing: 9) {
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
                        .font(.inter(15, .bold))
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

                Button {
                    remote.send(.closePlayer, haptic: .medium)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Apple TV Player")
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
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.8)
        )
    }

    // MARK: - Circular Hardware Control Row

    private var hardwareButtonCluster: some View {
        let isPlaying = remote.tvState?.isPlaying == true
        let isPlayerOpen = remote.tvState?.isPlayerOpen == true
        let isMuted = remote.tvState?.isMuted == true

        return HStack(spacing: 20) {
            hardwareCircleButton(symbol: "chevron.left", label: "Back", highlighted: false) {
                remote.send(.navigate(.back), haptic: .light)
            }
            .disabled(!remote.isConnected || !tvSupportsNavigation)
            .opacity(remote.isConnected && tvSupportsNavigation ? 1 : 0.48)

            hardwareCircleButton(
                symbol: isPlayerOpen ? (isPlaying ? "pause.fill" : "play.fill") : "playpause.fill",
                label: isPlayerOpen ? (isPlaying ? "Pause" : "Play") : "Play",
                highlighted: isPlayerOpen && isPlaying,
                size: 56,
                iconSize: 18
            ) {
                if isPlayerOpen {
                    remote.send(.playPause, haptic: .medium)
                } else {
                    remote.send(.navigate(.select), haptic: .medium)
                }
            }
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.48)

            hardwareCircleButton(
                symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: isMuted ? "Muted" : "Mute",
                highlighted: isMuted
            ) {
                remote.send(.toggleMute, haptic: .light)
            }
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.48)

            hardwareCircleButton(symbol: "ellipsis", label: "Options", highlighted: false) {
                remote.send(.navigate(.holdSelect), haptic: .medium)
            }
            .disabled(!remote.isConnected || !tvSupportsNavigation)
            .opacity(remote.isConnected && tvSupportsNavigation ? 1 : 0.48)
        }
    }

    private func hardwareCircleButton(
        symbol: String,
        label: String,
        highlighted: Bool,
        size: CGFloat = 50,
        iconSize: CGFloat = 15.5,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(highlighted ? .white : .white.opacity(0.88))
                    .frame(width: size, height: size)
                    .background {
                        if highlighted {
                            Circle().fill(
                                LinearGradient(
                                    colors: [LineupStyle.highlight.opacity(0.92), LineupStyle.highlight.opacity(0.72)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        } else {
                            Circle().fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.105), Color.white.opacity(0.05)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    }
                    .overlay(
                        Circle().strokeBorder(
                            highlighted ? Color.white.opacity(0.24) : Color.white.opacity(0.11),
                            lineWidth: 0.8
                        )
                    )
                    .shadow(color: highlighted ? LineupStyle.highlight.opacity(0.25) : Color.black.opacity(0.32),
                            radius: highlighted ? 10 : 5, y: 3)

                Text(label)
                    .font(.inter(10.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
            }
        }
        .buttonStyle(RemoteHardwareButtonStyle())
    }

    // MARK: - Compact Media Action Row (When Playing)

    private func playbackQuickRow(_ state: TVRemoteState) -> some View {
        HStack(spacing: 8) {
            mediaChip(symbol: "gobackward.15", title: "-15s", active: false) {
                remote.send(.seekBy(-15))
            }
            if state.isLive {
                mediaChip(symbol: "dot.radiowaves.left.and.right", title: "Live", active: false) {
                    remote.send(.goLive)
                }
            }
            if state.lastChannelName != nil {
                mediaChip(symbol: "arrow.uturn.backward", title: "Last", active: false) {
                    remote.send(.lastChannel)
                }
            }
            if state.statsAvailable {
                mediaChip(symbol: "chart.bar.xaxis", title: "Stats", active: state.statsShown) {
                    remote.send(.toggleStats)
                }
            }
            mediaChip(symbol: "goforward.15", title: "+15s", active: false) {
                remote.send(.seekBy(15))
            }
        }
        .opacity(remote.isConnected ? 1 : 0.48)
        .disabled(!remote.isConnected)
    }

    private func mediaChip(symbol: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
                Text(title)
                    .font(.inter(11.5, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? LineupStyle.onHighlight : .white.opacity(0.82))
            .padding(.horizontal, 14).padding(.vertical, 8.5)
            .background(
                active ? LineupStyle.highlight : Color.white.opacity(0.06),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(active ? 0 : 0.085), lineWidth: 0.7))
        }
        .buttonStyle(RemoteHardwareButtonStyle())
    }

    // MARK: - Unified Tab Bar (Mirrors Apple TV TVTabStrip)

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
        .background(Color.white.opacity(0.042), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8))
        .opacity(remote.isConnected ? 1 : 0.48)
        .disabled(!remote.isConnected)
    }

    // MARK: - Quick Favorites Strip

    private var favoritesStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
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

// MARK: - Sculpted Circular Siri-Remote Clickpad Wheel

private struct RemoteClickpadWheel: View {
    let enabled: Bool
    let onAction: (TVRemoteNavAction) -> Void

    private static let outerSize: CGFloat = 196
    private static let centerSize: CGFloat = 78

    @State private var activeHighlight: TVRemoteNavAction?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var longPressTask: Task<Void, Never>?
    @State private var didFireLongPress = false
    @State private var didSwipeThisDrag = false
    @State private var dragStart: CGPoint?

    var body: some View {
        ZStack {
            // Outer sculpted clickpad ring
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.125, green: 0.135, blue: 0.158),
                            Color(red: 0.068, green: 0.074, blue: 0.088)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.22),
                                Color.white.opacity(0.07),
                                Color.white.opacity(0.04)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(0.48), radius: 20, y: 10)

            // Directional glow arcs on active press/swipe
            if let highlight = activeHighlight, highlight != .select && highlight != .holdSelect {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.14), Color.clear],
                            center: glowCenter(for: highlight),
                            startRadius: 4,
                            endRadius: 68
                        )
                    )
                    .allowsHitTesting(false)
            }

            // Cardinal chevrons nestled into the ring
            directionalChevron(.up, symbol: "chevron.up")
                .offset(y: -67)
            directionalChevron(.down, symbol: "chevron.down")
                .offset(y: 67)
            directionalChevron(.left, symbol: "chevron.left")
                .offset(x: -67)
            directionalChevron(.right, symbol: "chevron.right")
                .offset(x: 67)

            // Recessed inner Select disc
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.062, green: 0.068, blue: 0.082),
                            Color(red: 0.095, green: 0.102, blue: 0.120)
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
                                Color.white.opacity(activeHighlight == .select || activeHighlight == .holdSelect ? 0.34 : 0.12),
                                Color.white.opacity(0.04)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
                )
                .shadow(color: Color.black.opacity(0.40), radius: 6, y: 2)
                .scaleEffect(activeHighlight == .select ? 0.93 : (activeHighlight == .holdSelect ? 1.06 : 1.0))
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
                    if hypot(dx, dy) > 14 {
                        longPressTask?.cancel()
                        longPressTask = nil
                    }
                    if !didSwipeThisDrag && !didFireLongPress && hypot(dx, dy) >= 26 {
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
        .accessibilityHint("Tap or swipe edges to navigate, tap center to select, or press and hold for options")
    }

    private func directionalChevron(_ direction: TVRemoteNavAction, symbol: String) -> some View {
        let lit = activeHighlight == direction
        return Image(systemName: symbol)
            .font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(lit ? .white : Color.white.opacity(0.32))
            .scaleEffect(lit ? 1.22 : 1.0)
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
        if hypot(dx, dy) <= (Self.centerSize / 2) + 4 {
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
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif
