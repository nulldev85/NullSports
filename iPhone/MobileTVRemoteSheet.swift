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
                remote.present()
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

/// Flagship Lineup Apple TV Remote:
/// Living ambient artwork canvas, cinematic Now Playing stage with interactive live
/// progress scrubber, one-tap Send to TV handoff, edge-to-edge finger-tracking Liquid
/// Glass touch surface, sculpted circular hardware controls, glass favorite channel
/// tiles, and the matched-geometry Apple TV tab dock.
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

    // Interactive scrubber state
    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0
    @State private var optimisticSeekTarget: Double?
    @State private var optimisticSeekExpiresAt: Date = .distantPast

    private static let tvTabs: [(tag: Int, title: String, symbol: String, chosenSymbol: String)] = [
        (0, "Sports", "sportscourt", "sportscourt.fill"),
        (1, "Guide", "tv", "tv.fill"),
        (2, "Library", "play.square.stack", "play.square.stack.fill"),
        (4, "Search", "magnifyingglass", "magnifyingglass"),
        (3, "Settings", "gearshape", "gearshape.fill")
    ]

    private var favoriteChannels: [XtreamStream] {
        Array(library.favoriteStreamOrder.compactMap { library.stream(withID: $0) }.prefix(14))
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

    private func resolvedArtworkURL(for state: TVRemoteState?) -> URL? {
        guard let state, state.isPlayerOpen else { return nil }
        if let raw = state.artworkURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw) {
            return url
        }
        // Graceful fallback for older Apple TV builds: match live channel logo by title.
        if let title = state.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           let match = library.streams.first(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }),
           let icon = match.streamIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !icon.isEmpty,
           let url = URL(string: icon) {
            return url
        }
        return nil
    }

    var body: some View {
        let state = remote.tvState
        let playerOpen = state?.isPlayerOpen == true
        let handoffSession = activePlayback.availableForHandoff
        let artworkURL = resolvedArtworkURL(for: state)

        VStack(spacing: 12) {
            headerBar(showHeaderSendToTV: playerOpen && handoffSession != nil, handoffSession: handoffSession)

            if showingSearch {
                inlineSearchBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if remote.isConnected && !tvSupportsNavigation {
                updateTVBanner
            }

            if let state, state.isPlayerOpen {
                nowPlayingStage(state, artworkURL: artworkURL)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96)),
                        removal: .opacity
                    ))
            } else if let session = handoffSession {
                handoffSpotlightCard(session)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            SpatialTouchSurface(
                enabled: remote.isConnected && tvSupportsNavigation,
                accentColor: state?.isLive == true ? LineupStyle.liveStatus : LineupStyle.highlight
            ) { navAction in
                let style: UIImpactFeedbackGenerator.FeedbackStyle = {
                    switch navAction {
                    case .select: .medium
                    case .holdSelect: .heavy
                    default: .soft
                    }
                }()
                remote.send(.navigate(navAction), haptic: style)
            }
            .frame(minHeight: 176, maxHeight: .infinity)

            hardwareControlRow

            if !favoriteChannels.isEmpty {
                favoriteChannelsDock
            }

            tabDock
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            remoteBackdrop(artworkURL: artworkURL, state: state)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: showingSearch)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: playerOpen)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: handoffSession != nil)
        .onAppear {
            remote.markSheetVisible()
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            remote.markSheetDismissed()
        }
    }

    // MARK: - Ambient Living Canvas Backdrop

    private func remoteBackdrop(artworkURL: URL?, state: TVRemoteState?) -> some View {
        let isPlaying = state?.isPlayerOpen == true
        let isLive = state?.isLive == true
        let auraColor: Color = isLive ? LineupStyle.liveStatus : LineupStyle.highlight

        return ZStack {
            Color(red: 0.032, green: 0.036, blue: 0.048).ignoresSafeArea()

            // Full-bleed living ambient artwork wash constrained via Color.clear.overlay
            // so wide aspect-ratio images can never expand the sheet's layout width.
            if let artworkURL {
                Color.clear
                    .overlay {
                        AsyncImage(url: artworkURL) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .blur(radius: 56)
                                    .saturation(1.45)
                                    .opacity(0.42)
                                    .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                            }
                        }
                    }
                    .clipped()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // Soft atmospheric color aura
            RadialGradient(
                colors: [
                    auraColor.opacity(isPlaying ? 0.22 : (remote.isConnected ? 0.14 : 0.05)),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.14),
                startRadius: 10,
                endRadius: 340
            )
            .ignoresSafeArea()

            // Smooth obsidian vignette keeping controls crisp and luminous
            LinearGradient(
                colors: [
                    Color.black.opacity(artworkURL == nil ? 0.10 : 0.22),
                    Color(red: 0.032, green: 0.036, blue: 0.048).opacity(0.76),
                    Color(red: 0.024, green: 0.027, blue: 0.036).opacity(0.96)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Minimalist Header Bar

    private func headerBar(showHeaderSendToTV: Bool, handoffSession: MobileActivePlaybackSession?) -> some View {
        HStack(spacing: 8) {
            devicePill

            Spacer(minLength: 4)

            if showHeaderSendToTV, let session = handoffSession {
                Button {
                    remote.sendHandoff(session)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "tv.and.hifispeaker.fill")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        Text("Send")
                            .font(.inter(12, .bold))
                    }
                    .foregroundStyle(LineupStyle.onHighlight)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(LineupStyle.highlight, in: Capsule())
                    .shadow(color: LineupStyle.highlight.opacity(0.36), radius: 10, y: 3)
                }
                .buttonStyle(RemoteKeyPressStyle())
                .disabled(!remote.isConnected)
                .opacity(remote.isConnected ? 1 : 0.45)
                .accessibilityLabel("Send \(session.title) to Apple TV")
            }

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
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(showingSearch ? LineupStyle.onHighlight : .white.opacity(0.88))
                    .frame(width: 36, height: 36)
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
                    .overlay(Circle().strokeBorder(Color.white.opacity(showingSearch ? 0.22 : 0.14), lineWidth: 0.8))
                    .shadow(color: showingSearch ? LineupStyle.highlight.opacity(0.32) : .clear, radius: 10, y: 3)
            }
            .buttonStyle(RemoteKeyPressStyle())
            .accessibilityLabel(showingSearch ? "Hide Apple TV Keyboard" : "Search on Apple TV")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
                    .frame(width: 36, height: 36)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(Color.white.opacity(0.06))
                        }
                    }
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
            }
            .buttonStyle(RemoteKeyPressStyle())
            .accessibilityLabel("Close Remote")
        }
    }

    @ViewBuilder
    private var devicePill: some View {
        let dotColor: Color = remote.isConnected
            ? Color(red: 0.22, green: 0.88, blue: 0.54)
            : (remote.isConnecting ? Color.orange : Color.white.opacity(0.32))

        let pillContent = HStack(spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "appletv.fill")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(remote.isConnected ? .white : Color.white.opacity(0.55))
                    .frame(width: 30, height: 30)
                    .background(
                        LinearGradient(
                            colors: [
                                (remote.isConnected ? LineupStyle.highlight : Color.white).opacity(0.24),
                                Color.white.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: Circle()
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))

                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color(red: 0.032, green: 0.036, blue: 0.048), lineWidth: 1.6))
                    .shadow(color: dotColor.opacity(0.75), radius: 4)
                    .offset(x: 1, y: 1)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(tvName)
                        .font(.inter(14.5, .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if remote.discoveredTVs.count > 1 {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                Text(headerSubtitle)
                    .font(.inter(11, .semibold))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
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
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(Color.orange)
            Text("Install the latest Apple TV build for full touch navigation and artwork.")
                .font(.inter(11.5, .medium))
                .foregroundStyle(Color.white.opacity(0.84))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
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
                        .font(.system(size: 16.5))
                        .foregroundStyle(Color.white.opacity(0.48))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(searchFieldFocused ? LineupStyle.highlight.opacity(0.55) : Color.white.opacity(0.12),
                              lineWidth: searchFieldFocused ? 1.1 : 0.8)
        )
    }

    // MARK: - Hero Send to TV Spotlight (When TV Idle & iPhone Playing/Recent)

    private func handoffSpotlightCard(_ session: MobileActivePlaybackSession) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let eyebrow = activePlayback.isCurrentlyPlaying ? "PLAYING ON IPHONE" : "JUST WATCHED ON IPHONE"

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [LineupStyle.highlight.opacity(0.32), LineupStyle.highlight.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
            }
            .frame(width: 44, height: 44)
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(LineupStyle.highlight.opacity(0.38), lineWidth: 0.85)
            )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(eyebrow)
                    .font(.inter(9.5, .heavy)).tracking(0.85)
                    .foregroundStyle(LineupStyle.highlight)
                Text(session.title)
                    .font(.inter(14.5, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let sub = session.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.inter(11.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                remote.sendHandoff(session)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "tv.and.hifispeaker.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text("Send to TV")
                        .font(.inter(12.5, .bold))
                }
                .foregroundStyle(LineupStyle.onHighlight)
                .padding(.horizontal, 14).padding(.vertical, 9.5)
                .background(LineupStyle.highlight, in: Capsule())
                .shadow(color: LineupStyle.highlight.opacity(0.38), radius: 10, y: 3)
            }
            .buttonStyle(RemoteKeyPressStyle())
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.45)
        }
        .padding(12)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.36))
                shape.fill(
                    LinearGradient(
                        colors: [LineupStyle.highlight.opacity(0.16), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [LineupStyle.highlight.opacity(0.45), Color.white.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        )
    }

    // MARK: - Cinematic Now Playing Stage (Artwork + Live Scrubber + Contextual Controls)

    private func nowPlayingStage(_ state: TVRemoteState, artworkURL: URL?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let accent: Color = state.isLive ? LineupStyle.liveStatus : LineupStyle.highlight

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 12) {
                artworkBadge(url: artworkURL, isLive: state.isLive, accent: accent)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if state.isLive {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(LineupStyle.liveStatus)
                                    .frame(width: 6, height: 6)
                                    .shadow(color: LineupStyle.liveStatus.opacity(0.9), radius: 4)
                                Text("LIVE")
                                    .font(.inter(9.5, .heavy)).tracking(0.8)
                                    .foregroundStyle(LineupStyle.liveStatus)
                            }
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(LineupStyle.liveStatus.opacity(0.18), in: Capsule())
                        } else {
                            Text(state.isPlaying ? "ON APPLE TV" : "PAUSED")
                                .font(.inter(9.5, .heavy)).tracking(0.8)
                                .foregroundStyle(state.isPlaying ? LineupStyle.highlight : Color.white.opacity(0.60))
                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                .background((state.isPlaying ? LineupStyle.highlight : Color.white).opacity(0.14), in: Capsule())
                        }
                    }

                    Text(state.title ?? "Playing")
                        .font(.inter(15.5, .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let subtitle = state.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.inter(11.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        remote.send(.closePlayer, haptic: .medium)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.86))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.10), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                    }
                    .buttonStyle(RemoteKeyPressStyle())
                    .accessibilityLabel("Stop Apple TV Playback")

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
                            HStack(spacing: 3.5) {
                                Text(state.engineTitle ?? "Engine")
                                    .font(.inter(10, .bold))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .opacity(0.65)
                            }
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.white.opacity(0.09), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7))
                        }
                    }
                }
            }

            if !state.isLive && state.duration > 0 {
                liveProgressScrubber(state)
            } else if state.isLive {
                liveBroadcastBar
            }

            // Sleek inline contextual transport pills tucked cleanly inside the Now Playing stage
            HStack(spacing: 6) {
                stageChip(symbol: "gobackward.15", title: "-15s") {
                    remote.send(.seekBy(-15))
                }

                if state.isLive {
                    stageChip(symbol: "dot.radiowaves.left.and.right", title: "Live", tint: LineupStyle.liveStatus) {
                        remote.send(.goLive)
                    }
                }

                if state.lastChannelName != nil {
                    stageChip(symbol: "arrow.uturn.backward", title: "Last") {
                        remote.send(.lastChannel)
                    }
                }

                if state.statsAvailable {
                    stageChip(
                        symbol: "waveform.path.ecg",
                        title: "Stats",
                        active: state.statsShown,
                        tint: LineupStyle.highlight
                    ) {
                        remote.send(.toggleStats)
                    }
                }

                stageChip(symbol: "goforward.15", title: "+15s") {
                    remote.send(.seekBy(15))
                }
            }
        }
        .padding(13)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color(red: 0.06, green: 0.065, blue: 0.085).opacity(0.76))
                if let artworkURL {
                    Color.clear
                        .overlay {
                            AsyncImage(url: artworkURL) { phase in
                                if case .success(let image) = phase {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .blur(radius: 28)
                                        .saturation(1.35)
                                        .opacity(0.24)
                                }
                            }
                        }
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [accent.opacity(0.16), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 52)
                    Spacer(minLength: 0)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.9
            )
        )
        .shadow(color: Color.black.opacity(0.45), radius: 18, y: 8)
    }

    private func artworkBadge(url: URL?, isLive: Bool, accent: Color) -> some View {
        let width: CGFloat = isLive ? 54 : 74
        let height: CGFloat = 54
        let radius: CGFloat = isLive ? 14 : 12

        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0.24), Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let url {
                Color.clear
                    .overlay {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                if isLive {
                                    image
                                        .resizable()
                                        .scaledToFit()
                                        .padding(6)
                                } else {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                }
                            default:
                                Image(systemName: isLive ? "tv.fill" : "film.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(accent.opacity(0.85))
                            }
                        }
                    }
                    .clipped()
            } else {
                Image(systemName: isLive ? "tv.fill" : "film.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(accent.opacity(0.85))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(0.42), radius: 8, y: 4)
    }

    private func liveProgressScrubber(_ state: TVRemoteState) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let duration = max(state.duration, 1)
            let liveElapsed = interpolatedElapsed(for: state, at: timeline.date)
            let displayedElapsed = isScrubbing ? (scrubFraction * duration) : liveElapsed
            let fraction = min(max(displayedElapsed / duration, 0), 1)

            VStack(spacing: 5) {
                GeometryReader { geo in
                    let trackHeight: CGFloat = isScrubbing ? 8 : 5
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                            .frame(height: trackHeight)

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [LineupStyle.highlight.opacity(0.82), LineupStyle.highlight],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(trackHeight, geo.size.width * fraction), height: trackHeight)
                            .shadow(color: LineupStyle.highlight.opacity(0.55), radius: 6)

                        if isScrubbing {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 14, height: 14)
                                .shadow(color: LineupStyle.highlight.opacity(0.75), radius: 6)
                                .offset(x: min(max(geo.size.width * fraction - 7, 0), max(0, geo.size.width - 14)))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard remote.isConnected, geo.size.width > 1 else { return }
                                if !isScrubbing {
                                    isScrubbing = true
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                                scrubFraction = min(max(value.location.x / geo.size.width, 0), 1)
                            }
                            .onEnded { value in
                                guard remote.isConnected, geo.size.width > 1 else {
                                    isScrubbing = false
                                    return
                                }
                                let finalFraction = min(max(value.location.x / geo.size.width, 0), 1)
                                let target = finalFraction * duration
                                let current = interpolatedElapsed(for: state, at: Date())
                                let delta = target - current
                                optimisticSeekTarget = target
                                optimisticSeekExpiresAt = Date().addingTimeInterval(1.8)
                                isScrubbing = false
                                if abs(delta) >= 1 {
                                    remote.send(.seekBy(delta), haptic: .medium)
                                }
                            }
                    )
                }
                .frame(height: 18)
                .animation(.easeOut(duration: 0.14), value: isScrubbing)

                HStack {
                    Text(Self.clock(displayedElapsed))
                        .foregroundStyle(isScrubbing ? .white : Color.white.opacity(0.62))
                    Spacer()
                    Text("-\(Self.clock(max(0, duration - displayedElapsed)))")
                        .foregroundStyle(Color.white.opacity(0.52))
                }
                .font(.interDigits(11, .semibold))
            }
        }
    }

    private func interpolatedElapsed(for state: TVRemoteState, at now: Date) -> Double {
        if let optimistic = optimisticSeekTarget, now < optimisticSeekExpiresAt {
            return min(max(optimistic, 0), max(state.duration, 1))
        }
        let base = max(0, state.elapsed)
        guard state.isPlaying else { return min(base, max(state.duration, 1)) }
        let delta = max(0, now.timeIntervalSince(remote.tvStateReceivedAt))
        return min(base + delta, max(state.duration, 1))
    }

    private var liveBroadcastBar: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .trailing) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                LineupStyle.liveStatus.opacity(0.28),
                                LineupStyle.liveStatus.opacity(0.85),
                                LineupStyle.liveStatus
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 4)
                    .shadow(color: LineupStyle.liveStatus.opacity(0.45), radius: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: 7, height: 7)
                    .shadow(color: LineupStyle.liveStatus, radius: 5)
            }
            Text("ON AIR")
                .font(.inter(9.5, .heavy)).tracking(0.8)
                .foregroundStyle(LineupStyle.liveStatus.opacity(0.92))
        }
        .padding(.vertical, 2)
    }

    private func stageChip(
        symbol: String,
        title: String,
        active: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let activeTint = tint ?? LineupStyle.highlight
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                Text(title)
                    .font(.inter(11, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? .white : (tint ?? Color.white.opacity(0.80)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(active ? activeTint.opacity(0.28) : Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(active ? activeTint.opacity(0.55) : Color.white.opacity(0.09), lineWidth: 0.75)
            )
        }
        .buttonStyle(RemoteKeyPressStyle())
        .disabled(!remote.isConnected)
    }

    // MARK: - Sculpted 4-Button Circular Hardware Control Row

    private var hardwareControlRow: some View {
        let state = remote.tvState
        let isPlaying = state?.isPlaying == true
        let isPlayerOpen = state?.isPlayerOpen == true
        let isMuted = state?.isMuted == true

        return HStack(spacing: 0) {
            Spacer(minLength: 4)

            circularHardwareButton(
                symbol: "chevron.left",
                label: "Back",
                size: 56,
                enabled: remote.isConnected && tvSupportsNavigation
            ) {
                remote.send(.navigate(.back), haptic: .light)
            }

            Spacer(minLength: 8)

            circularHardwareButton(
                symbol: isPlayerOpen ? (isPlaying ? "pause.fill" : "play.fill") : "playpause.fill",
                label: isPlayerOpen ? (isPlaying ? "Pause" : "Play") : "Play",
                size: 62,
                iconSize: 22,
                tint: (isPlayerOpen && isPlaying) ? LineupStyle.highlight : nil,
                useOnHighlightForeground: isPlayerOpen && isPlaying,
                prominent: true,
                enabled: remote.isConnected
            ) {
                if isPlayerOpen {
                    remote.send(.playPause, haptic: .medium)
                } else {
                    remote.send(.navigate(.select), haptic: .medium)
                }
            }

            Spacer(minLength: 8)

            circularHardwareButton(
                symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: isMuted ? "Muted" : "Mute",
                size: 56,
                tint: isMuted ? LineupStyle.liveStatus : nil,
                enabled: remote.isConnected
            ) {
                remote.send(.toggleMute, haptic: .light)
            }

            Spacer(minLength: 8)

            circularHardwareButton(
                symbol: "ellipsis",
                label: "Options",
                size: 56,
                enabled: remote.isConnected && tvSupportsNavigation
            ) {
                remote.send(.navigate(.holdSelect), haptic: .medium)
            }

            Spacer(minLength: 4)
        }
        .padding(.vertical, 2)
    }

    private func circularHardwareButton(
        symbol: String,
        label: String,
        size: CGFloat,
        iconSize: CGFloat = 17,
        tint: Color? = nil,
        useOnHighlightForeground: Bool = false,
        prominent: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    if let tint {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [tint, tint.opacity(0.74)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    } else {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: prominent ? 0.165 : 0.14, green: prominent ? 0.172 : 0.146, blue: prominent ? 0.20 : 0.17),
                                        Color(red: 0.075, green: 0.080, blue: 0.098)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }

                    // Top metallic specular arc
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(tint != nil ? 0.24 : 0.10), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )

                    Image(systemName: symbol)
                        .font(.system(size: iconSize, weight: .bold, design: .rounded))
                        .foregroundStyle(useOnHighlightForeground ? LineupStyle.onHighlight : .white.opacity(0.94))
                }
                .frame(width: size, height: size)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(tint != nil ? 0.42 : (prominent ? 0.24 : 0.18)),
                                Color.white.opacity(0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.95
                    )
                )
                .shadow(
                    color: tint?.opacity(0.42) ?? Color.black.opacity(0.48),
                    radius: tint != nil ? 14 : 9,
                    y: 5
                )

                Text(label)
                    .font(.inter(10.5, .semibold))
                    .foregroundStyle(tint != nil ? .white.opacity(0.92) : Color.white.opacity(0.54))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RemoteKeyPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }

    // MARK: - Glass Favorite Channel Tiles

    private var favoriteChannelsDock: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(favoriteChannels) { stream in
                    let isCurrentlyTuned = remote.tvState?.isPlayerOpen == true
                        && remote.tvState?.title?.caseInsensitiveCompare(stream.name) == .orderedSame

                    Button {
                        guard let url = library.playbackURLs(for: stream).first else { return }
                        remote.send(.tuneFavorite(
                            streamID: stream.id,
                            name: stream.name,
                            url: url.absoluteString
                        ), haptic: .medium)
                    } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                isCurrentlyTuned ? LineupStyle.highlight.opacity(0.26) : Color.white.opacity(0.09),
                                                Color.white.opacity(0.035)
                                            ],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                TeamBadge(url: stream.streamIcon ?? "", fallback: "TV", size: 30, tight: true)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .frame(width: 78, height: 46)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        isCurrentlyTuned ? LineupStyle.highlight.opacity(0.65) : Color.white.opacity(0.11),
                                        lineWidth: isCurrentlyTuned ? 1.15 : 0.8
                                    )
                            )

                            Text(Self.shortChannelName(stream.name))
                                .font(.inter(10, isCurrentlyTuned ? .bold : .semibold))
                                .foregroundStyle(isCurrentlyTuned ? .white : Color.white.opacity(0.68))
                                .lineLimit(1)
                                .frame(width: 78)
                        }
                    }
                    .buttonStyle(RemoteKeyPressStyle())
                    .accessibilityLabel("Tune \(stream.name) on Apple TV")
                }
            }
            .padding(.horizontal, 2)
        }
        .opacity(remote.isConnected ? 1 : 0.42)
        .disabled(!remote.isConnected)
    }

    // MARK: - Segmented Apple TV Navigation Bar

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
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 17, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 17, style: .continuous).fill(Color.white.opacity(0.045))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.85)
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: remote.tvState?.activeTab)
        .opacity(remote.isConnected ? 1 : 0.44)
        .disabled(!remote.isConnected)
    }

    private static func shortChannelName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.contains("|") {
            let parts = name.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let last = parts.last, last.count >= 3 {
                name = last
            }
        }
        // Strip noisy country prefixes like "US: ", "UK: ", "CA: " on compact glass tiles
        if let colon = name.firstIndex(of: ":") {
            let prefix = name[..<colon].trimmingCharacters(in: .whitespaces)
            let remainder = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if prefix.count <= 4, remainder.count >= 3 {
                name = remainder
            }
        }
        return name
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

// MARK: - Seamless Finger-Tracking Liquid Glass Touch Surface

private struct SpatialTouchSurface: View {
    let enabled: Bool
    let accentColor: Color
    let onAction: (TVRemoteNavAction) -> Void

    @State private var fingerLocation: CGPoint?
    @State private var activeHighlight: TVRemoteNavAction?
    @State private var ripplePoint: CGPoint?
    @State private var rippleExpanded = false
    @State private var rippleTask: Task<Void, Never>?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var longPressTask: Task<Void, Never>?
    @State private var didFireLongPress = false
    @State private var didSwipeThisDrag = false
    @State private var lastStepAnchor: CGPoint?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)

        GeometryReader { geo in
            ZStack {
                // Deep smoked anodized glass monolith
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.115, green: 0.122, blue: 0.148).opacity(0.92),
                                Color(red: 0.062, green: 0.066, blue: 0.084).opacity(0.96),
                                Color(red: 0.044, green: 0.048, blue: 0.062)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Precision micro-dot machined glass texture (fades radially toward perimeter)
                Canvas { context, size in
                    let spacing: CGFloat = 20
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let maxDist = hypot(size.width * 0.48, size.height * 0.48)
                    var y = spacing
                    while y < size.height - spacing * 0.5 {
                        var x = spacing
                        while x < size.width - spacing * 0.5 {
                            let dist = hypot(x - center.x, y - center.y)
                            let falloff = max(0, 1 - dist / maxDist)
                            let alpha = 0.065 * falloff * falloff
                            if alpha > 0.005 {
                                let rect = CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)
                                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
                            }
                            x += spacing
                        }
                        y += spacing
                    }
                }
                .clipShape(shape)
                .allowsHitTesting(false)

                // Top specular glass highlight
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.white.opacity(0.09), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 56)
                    Spacer(minLength: 0)
                }
                .clipShape(shape)
                .allowsHitTesting(false)

                // Live finger-tracking luminous spotlight
                if let point = fingerLocation {
                    let normX = min(max(point.x / max(geo.size.width, 1), 0), 1)
                    let normY = min(max(point.y / max(geo.size.height, 1), 0), 1)
                    shape
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.14),
                                    accentColor.opacity(0.24),
                                    Color.clear
                                ],
                                center: UnitPoint(x: normX, y: normY),
                                startRadius: 4,
                                endRadius: 115
                            )
                        )
                        .allowsHitTesting(false)
                }

                // Directional edge bloom when swiping or stepping
                if let highlight = activeHighlight, highlight != .select && highlight != .holdSelect {
                    shape
                        .fill(
                            RadialGradient(
                                colors: [accentColor.opacity(0.32), Color.clear],
                                center: edgeGlowCenter(for: highlight),
                                startRadius: 6,
                                endRadius: 145
                            )
                        )
                        .allowsHitTesting(false)
                }

                // Expanding liquid glass ripple on Select / Hold
                if let rPoint = ripplePoint {
                    Circle()
                        .strokeBorder(accentColor.opacity(rippleExpanded ? 0 : 0.70), lineWidth: rippleExpanded ? 1 : 2.5)
                        .frame(width: rippleExpanded ? 118 : 24, height: rippleExpanded ? 118 : 24)
                        .position(rPoint)
                        .allowsHitTesting(false)
                }

                // Minimalist perimeter micro-chevrons (flush along outer edges)
                VStack {
                    edgeChevron(.up, symbol: "chevron.up")
                        .padding(.top, 14)
                    Spacer()
                    edgeChevron(.down, symbol: "chevron.down")
                        .padding(.bottom, 14)
                }
                .allowsHitTesting(false)

                HStack {
                    edgeChevron(.left, symbol: "chevron.left")
                        .padding(.leading, 16)
                    Spacer()
                    edgeChevron(.right, symbol: "chevron.right")
                        .padding(.trailing, 16)
                }
                .allowsHitTesting(false)

                // Ultra-subtle tactile etched center index mark
                let isCenterActive = activeHighlight == .select || activeHighlight == .holdSelect
                Capsule()
                    .fill(isCenterActive ? accentColor : Color.white.opacity(fingerLocation == nil ? 0.16 : 0.30))
                    .frame(width: isCenterActive ? 34 : 24, height: 3.5)
                    .shadow(color: isCenterActive ? accentColor.opacity(0.85) : .clear, radius: 8)
                    .allowsHitTesting(false)
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(fingerLocation != nil ? 0.28 : 0.18),
                            Color.white.opacity(0.07),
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
            .contentShape(shape)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard enabled else { return }
                        fingerLocation = value.location
                        if lastStepAnchor == nil {
                            lastStepAnchor = value.startLocation
                            didFireLongPress = false
                            didSwipeThisDrag = false
                            scheduleLongPress(at: value.startLocation)
                        }
                        guard let anchor = lastStepAnchor else { return }
                        let dx = value.location.x - anchor.x
                        let dy = value.location.y - anchor.y
                        let dist = hypot(dx, dy)
                        if dist > 14 {
                            longPressTask?.cancel()
                            longPressTask = nil
                        }
                        let threshold: CGFloat = didSwipeThisDrag ? 44 : 24
                        if !didFireLongPress && dist >= threshold {
                            didSwipeThisDrag = true
                            lastStepAnchor = value.location
                            let direction: TVRemoteNavAction = abs(dx) > abs(dy)
                                ? (dx > 0 ? .right : .left)
                                : (dy > 0 ? .down : .up)
                            fire(direction)
                        }
                    }
                    .onEnded { value in
                        longPressTask?.cancel()
                        longPressTask = nil
                        let shouldTap = enabled && !didSwipeThisDrag && !didFireLongPress
                        let tapLocation = value.location
                        withAnimation(.easeOut(duration: 0.22)) {
                            fingerLocation = nil
                        }
                        lastStepAnchor = nil
                        didSwipeThisDrag = false
                        didFireLongPress = false
                        if shouldTap {
                            let action = tapAction(at: tapLocation, in: geo.size)
                            if action == .select {
                                triggerRipple(at: tapLocation)
                            }
                            fire(action)
                        }
                    }
            )
        }
        .frame(maxWidth: .infinity)
        .opacity(enabled ? 1 : 0.42)
        .animation(.easeOut(duration: 0.14), value: activeHighlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apple TV Glass Touchpad")
        .accessibilityHint("Swipe to navigate, tap center to select, tap outer edges to step, or press and hold for options")
    }

    private func edgeChevron(_ direction: TVRemoteNavAction, symbol: String) -> some View {
        let lit = activeHighlight == direction
        return Image(systemName: symbol)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .foregroundStyle(lit ? accentColor : Color.white.opacity(0.22))
            .scaleEffect(lit ? 1.32 : 1.0)
            .shadow(color: lit ? accentColor.opacity(0.85) : .clear, radius: 6)
    }

    private func edgeGlowCenter(for direction: TVRemoteNavAction) -> UnitPoint {
        switch direction {
        case .up: .top
        case .down: .bottom
        case .left: .leading
        case .right: .trailing
        default: .center
        }
    }

    private func tapAction(at point: CGPoint, in size: CGSize) -> TVRemoteNavAction {
        let nx = (point.x / max(size.width, 1)) - 0.5
        let ny = (point.y / max(size.height, 1)) - 0.5
        // Generous inner 56% of surface selects; outer perimeter steps directionally
        if abs(nx) <= 0.28 && abs(ny) <= 0.28 {
            return .select
        }
        if abs(nx) > abs(ny) {
            return nx < 0 ? .left : .right
        } else {
            return ny < 0 ? .up : .down
        }
    }

    private func triggerRipple(at point: CGPoint) {
        rippleTask?.cancel()
        ripplePoint = point
        rippleExpanded = false
        withAnimation(.easeOut(duration: 0.36)) {
            rippleExpanded = true
        }
        rippleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            ripplePoint = nil
            rippleExpanded = false
        }
    }

    private func scheduleLongPress(at point: CGPoint) {
        longPressTask?.cancel()
        longPressTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, !didSwipeThisDrag else { return }
            didFireLongPress = true
            triggerRipple(at: point)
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

private struct RemoteKeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .opacity(configuration.isPressed ? 0.80 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif
