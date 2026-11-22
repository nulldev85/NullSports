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

/// Native iPhone remote sheet for controlling Lineup on Apple TV over local Wi-Fi.
struct MobileTVRemoteSheet: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    private var remote = MobileTVRemoteClient.shared
    private var activePlayback = MobileActivePlayback.shared

    @State private var searchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @FocusState private var searchFieldFocused: Bool

    private static let tvTabs: [(tag: Int, title: String, symbol: String)] = [
        (0, "Sports", "sportscourt.fill"),
        (1, "Guide", "tv.fill"),
        (2, "Library", "play.square.stack.fill"),
        (4, "Search", "magnifyingglass"),
        (3, "Settings", "gearshape.fill")
    ]

    private var favoriteChannels: [XtreamStream] {
        Array(library.favoriteStreamOrder.compactMap { library.stream(withID: $0) }.prefix(12))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let session = activePlayback.current {
                        handoffCard(session)
                    }

                    nowPlayingCard

                    tabSwitcherCard

                    searchCard

                    if !favoriteChannels.isEmpty {
                        favoritesCard
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    tvPickerHeader
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white.opacity(0.84))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Remote")
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            remote.connectIfNeeded()
            if let existing = remote.tvState?.searchQuery, searchText.isEmpty {
                searchText = existing
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var tvPickerHeader: some View {
        let name = remote.selectedTV?.name ?? remote.tvState?.tvName ?? "Apple TV"
        let dotColor: Color = remote.isConnected ? LineupStyle.liveStatus : (remote.isConnecting ? Color.orange : Color.white.opacity(0.35))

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
                HStack(spacing: 7) {
                    Circle().fill(dotColor).frame(width: 7, height: 7)
                    Text(name)
                        .font(.inter(14, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Color.white.opacity(0.08), in: Capsule())
            }
        } else {
            HStack(spacing: 7) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text(name)
                    .font(.inter(14, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Handoff

    private func handoffCard(_ session: MobileActivePlaybackSession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("PLAYING ON IPHONE")
                    .font(.inter(9.5, .heavy)).tracking(0.8)
                    .foregroundStyle(LineupStyle.highlight)
                Text(session.title)
                    .font(.inter(14, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let subtitle = session.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.inter(12, .medium))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                remote.sendHandoff(session)
            } label: {
                Label("Send to TV", systemImage: "tv.and.hifispeaker.fill")
                    .font(.inter(12.5, .bold))
                    .foregroundStyle(LineupStyle.onHighlight)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(LineupStyle.highlight, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.45)
        }
        .padding(14)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LineupStyle.highlight.opacity(0.32), lineWidth: 1)
        )
    }

    // MARK: - Now Playing & Transport

    private var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let note = remote.statusNote, !remote.isConnected {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(note)
                        .font(.inter(13.5, .semibold))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if let state = remote.tvState, state.isPlayerOpen {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if state.isLive {
                                Circle().fill(LineupStyle.liveStatus).frame(width: 6, height: 6)
                                Text("LIVE ON APPLE TV")
                                    .font(.inter(10, .heavy)).tracking(0.8)
                                    .foregroundStyle(LineupStyle.liveStatus)
                            } else {
                                Text("NOW PLAYING")
                                    .font(.inter(10, .heavy)).tracking(0.8)
                                    .foregroundStyle(LineupPresentationStyle.secondary)
                            }
                            if let engineTitle = state.engineTitle {
                                Text("· \(engineTitle)")
                                    .font(.inter(10, .bold))
                                    .foregroundStyle(Color.white.opacity(0.54))
                            }
                        }
                        Text(state.title ?? "Playing")
                            .font(.inter(18, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let subtitle = state.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.inter(13, .medium))
                                .foregroundStyle(LineupPresentationStyle.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Button {
                        remote.send(.closePlayer)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.76))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Apple TV Player")
                }

                if !state.isLive && state.duration > 0 {
                    VStack(spacing: 5) {
                        GeometryReader { geo in
                            let fraction = min(max(state.elapsed / max(state.duration, 1), 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule().fill(LineupStyle.highlight)
                                    .frame(width: max(4, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 4)
                        HStack {
                            Text(Self.clock(state.elapsed))
                            Spacer()
                            Text(Self.clock(state.duration))
                        }
                        .font(.interDigits(11, .semibold))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                    }
                }

                // Primary transport row
                HStack(spacing: 12) {
                    transportButton(symbol: "gobackward.15", label: "-15s") {
                        remote.send(.seekBy(-15))
                    }

                    Button {
                        remote.send(.playPause)
                    } label: {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(LineupStyle.onHighlight)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(LineupStyle.highlight, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.isPlaying ? "Pause Apple TV" : "Play Apple TV")

                    transportButton(symbol: "goforward.15", label: "+15s") {
                        remote.send(.seekBy(15))
                    }
                }

                // Secondary controls row
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 8)], spacing: 8) {
                    if state.isLive {
                        remotePillButton(title: "Go Live", symbol: "dot.radiowaves.left.and.right", active: false) {
                            remote.send(.goLive)
                        }
                    }
                    remotePillButton(
                        title: state.isMuted ? "Unmute" : "Mute",
                        symbol: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        active: state.isMuted
                    ) {
                        remote.send(.toggleMute)
                    }
                    if let lastName = state.lastChannelName {
                        remotePillButton(title: "Last", symbol: "arrow.uturn.backward", active: false) {
                            remote.send(.lastChannel)
                        }
                        .accessibilityLabel("Last channel: \(lastName)")
                    }
                    if state.statsAvailable {
                        remotePillButton(
                            title: "Live Stats",
                            symbol: "chart.bar.xaxis",
                            active: state.statsShown
                        ) {
                            remote.send(.toggleStats)
                        }
                    }
                }

                // Engine switcher
                if !state.availableEngines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("PLAYBACK ENGINE")
                            .font(.inter(9.5, .heavy)).tracking(0.8)
                            .foregroundStyle(LineupPresentationStyle.secondary)
                        HStack(spacing: 8) {
                            ForEach(state.availableEngines) { option in
                                let selected = state.engine == option.id
                                Button {
                                    remote.send(.switchEngine(option.id))
                                } label: {
                                    Text(option.title)
                                        .font(.inter(12, .bold))
                                        .foregroundStyle(selected ? LineupStyle.onHighlight : Color.white.opacity(0.82))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(
                                            selected ? LineupStyle.highlight : Color.white.opacity(0.07),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "appletv.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(remote.tvState?.tvName ?? remote.selectedTV?.name ?? "Apple TV")
                            .font(.inter(15, .bold))
                            .foregroundStyle(.white)
                        Text("Browsing \(TVRemoteProtocol.tabTitle(for: remote.tvState?.activeTab ?? 0))")
                            .font(.inter(12.5, .medium))
                            .foregroundStyle(LineupPresentationStyle.secondary)
                    }
                    Spacer()
                }
            }
        }
        .padding(16)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func transportButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .bold))
                Text(label)
                    .font(.inter(10, .bold))
            }
            .foregroundStyle(.white)
            .frame(width: 72, height: 52)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func remotePillButton(title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                Text(title)
                    .font(.inter(12, .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? LineupStyle.onHighlight : Color.white.opacity(0.88))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10).padding(.vertical, 10)
            .background(
                active ? LineupStyle.highlight : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab Switcher

    private var tabSwitcherCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("JUMP TO TAB")
                .font(.inter(10, .heavy)).tracking(0.8)
                .foregroundStyle(LineupPresentationStyle.secondary)

            HStack(spacing: 8) {
                ForEach(Self.tvTabs, id: \.tag) { item in
                    let active = remote.tvState?.activeTab == item.tag && remote.tvState?.isPlayerOpen != true
                    Button {
                        remote.send(.selectTab(item.tag))
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 15, weight: .semibold))
                            Text(item.title)
                                .font(.inter(10, .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? LineupStyle.onHighlight : Color.white.opacity(0.82))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            active ? LineupStyle.highlight : Color.white.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!remote.isConnected)
                }
            }
        }
        .padding(16)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Type to Apple TV Search

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SEARCH ON APPLE TV")
                .font(.inter(10, .heavy)).tracking(0.8)
                .foregroundStyle(LineupPresentationStyle.secondary)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LineupPresentationStyle.secondary)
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
                            .font(.system(size: 15))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(16)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Quick Favorite Channels

    private var favoritesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TUNE FAVORITE CHANNEL")
                .font(.inter(10, .heavy)).tracking(0.8)
                .foregroundStyle(LineupPresentationStyle.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(favoriteChannels) { stream in
                        Button {
                            guard let url = library.playbackURLs(for: stream).first else { return }
                            remote.send(.tuneFavorite(
                                streamID: stream.id,
                                name: stream.name,
                                url: url.absoluteString
                            ))
                        } label: {
                            HStack(spacing: 8) {
                                TeamBadge(url: stream.streamIcon ?? "", fallback: "TV", size: 28, tight: true)
                                Text(stream.name)
                                    .font(.inter(12.5, .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .disabled(!remote.isConnected)
                    }
                }
            }
        }
        .padding(16)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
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
#endif
