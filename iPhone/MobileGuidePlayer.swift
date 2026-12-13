import SwiftUI
import LineupAetherPlayback

/// Both compact and expanded layouts keep this same surface and controller.
/// Resizing must not open a second provider connection or restart the stream —
/// and neither may entering Picture in Picture, which rides on the very same
/// `AVPlayerLayer` this surface already owns.
///
/// Changing channel keeps them too. The screen that owns the player starts
/// the next channel on this same controller, so the picture is swapped in
/// place: no new surface, no new layout, and full screen stays full screen.
struct MobileGuidePlayer: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(SportsLibrary.self) private var library
    @ObservedObject var controller: MobilePlaybackController
    let stream: XtreamStream
    let program: CurrentProgram?
    let expanded: Bool
    let showsMetadata: Bool
    let videoHeight: CGFloat
    /// The screen's own insets, handed down because this view cannot read them
    /// for itself: full screen reaches past the safe area deliberately, and a
    /// view that ignores an inset is told the inset is zero. The picture is
    /// meant to fill the screen; the controls on top of it are not, or they end
    /// up under the Dynamic Island — which a screenshot does not capture, so it
    /// only ever showed up on the device.
    var screenInsets: EdgeInsets = EdgeInsets()
    /// Supplied by the owning Guide so the name belongs to this account's
    /// channels. Display only; it does not affect the player or stream URLs.
    var providerName: String? = nil
    let onClose: () -> Void
    /// Nil hides the control: on its side the phone itself does the job.
    let onExpand: (() -> Void)?
    let onRetry: () -> Void
    /// Live supplies this to reopen the channel picker for the game on screen.
    /// The Guide leaves it nil, and the control does not appear there.
    var onChooseChannel: (() -> Void)? = nil
    /// Steps along the owning screen's lineup: +1 for the next channel, down
    /// the list, and -1 for the one before. Nil where there is no lineup to
    /// step through, which takes the channel buttons and the sideways swipe
    /// with it. Both work only while the picture fills the screen.
    var onStepChannel: ((Int) -> Void)? = nil
    /// The channel Last Channel goes back to, by name, and the way back to
    /// it. Both or neither.
    var lastChannelName: String? = nil
    var onLastChannel: (() -> Void)? = nil
    /// The channel just tuned to, named over the picture for a moment. The
    /// owning screen sets it and clears it.
    var channelBanner: MobileChannelBannerInfo? = nil
    /// The game on screen, which an alert about it would be no news of.
    var watchingGameID: String? = nil
    /// Opens one of the viewer's teams' games from an alert. Nil: the owning
    /// screen has no way to, and alerts are not shown.
    var onWatchGame: ((SportsGame) -> Void)? = nil
    /// Tunes directly to another channel chosen from the bottom-left drawer
    /// (Favorites, Recent, or Matches).
    var onSelectChannel: ((XtreamStream) -> Void)? = nil
    /// Minimizes the active player into a floating mini-player over the Guide
    /// so the viewer can pick a second channel for Multiview.
    var onStartMultiview: (() -> Void)? = nil
    /// Live stats for the game on screen, opened and closed from the top
    /// bar. Nil where there are none to show.
    var onToggleStats: (() -> Void)? = nil
    var statsShown = false
    /// Reports when the full-screen playback controls show or hide so overlays
    /// outside the player (like the compact portrait live-score bar) never
    /// collide with the bottom drawer pills.
    var onControlsVisibilityChange: ((Bool) -> Void)? = nil
    /// The next scheduled program on this channel, when available from EPG.
    var nextProgram: CurrentProgram? = nil
    /// When true and metadata is shown inline, folds the provider badge inside
    /// the Now Playing card to save vertical room for the guide beneath.
    var embedsProviderInMetadata = false
    @State private var controlsVisible = true
    @State private var activeDrawerTab: MobileLiveDrawerTab? = nil
    @State private var activeTool: MobileLiveToolKind? = nil
    @State private var showToolsMenu = false
    @State private var activeTopRightPopover: MobileLiveTopRightPopover? = nil
    @State private var cachedQualityVersions: [SportsLibrary.ChannelQualityVersion] = []
    @State private var editingTopRightSlider = false
    @StateObject private var volumeController = MobileSystemVolumeController()
    @StateObject private var brightnessController = MobileScreenBrightnessController()
    @AppStorage(PlaybackSettingsStore.channelsSwitchOnFreezeKey) private var autoSwitchQualityOnFreeze = false
    @State private var autoSwitchedStreamIDs: Set<Int> = []
    @State private var showSubtitleAppearance = false
    @State private var sleepOption: MobileLiveSleepOption = .off
    @State private var sleepTask: Task<Void, Never>?
    @State private var editingTimeline = false
    @State private var timelineBounds = CGRect.zero
    @State private var drawerBarBounds = CGRect.zero
    @State private var measuredHeaderHeight: CGFloat = 76
    @ScaledMetric(relativeTo: .caption2) private var previewInfoHeight: CGFloat = 32
    @ScaledMetric(relativeTo: .caption2) private var providerInfoHeight = MobilePlayerLayout.inlineProviderHeight
    @State private var hideControlsTask: Task<Void, Never>?
    @ObservedObject private var alerts = GameAlertCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                MobileVideoSurface(controller: controller)
                // Full screen only: a preview over the guide has no bars.
                LineupAmbientGlow(frames: { await controller.captureFrame() },
                                  enabled: expanded && !controller.loading && controller.error == nil
                                    && !controller.pictureInPictureActive)
                // Interactive video backdrop: tap for controls, plus left/right
                // vertical edge swipes for brightness & volume when fullscreen.
                MobilePlayerProGestureBackdrop(
                    brightnessController: brightnessController,
                    volumeController: volumeController,
                    enabled: expanded && !editingTopRightSlider && !editingTimeline && activeDrawerTab == nil && !hasOpenPopover,
                    allowsSpeedBoost: false,
                    onTap: { toggleControls() }
                )
                if let error = controller.error {
                    VStack(spacing: 8) {
                        Text(error).font(.inter(.caption)).multilineTextAlignment(.center)
                        Button("Retry", systemImage: "arrow.clockwise", action: onRetry)
                            .lineupProminentButton()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .lineupPlayerPanelGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 52)
                } else if controller.loading && !controlsVisible && activeDrawerTab == nil && !hasOpenPopover {
                    LineupBarsLoader(size: expanded ? 32 : 20)
                        .frame(width: expanded ? 72 : 44, height: expanded ? 72 : 44)
                        .lineupPlayerControlGlass(Circle(), prominent: expanded)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if let notice = controller.failoverNotice {
                    VStack {
                        Spacer()
                        PlaybackEngineText(notice, style: .caption)
                            .font(.inter(.caption, .semibold))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .lineupPlayerPanelGlass(Capsule())
                            .padding(.bottom, !expanded && controlsVisible ? 48 : 12)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.updatesFrequently)
                }
                VStack {
                    HStack {
                        Spacer()
                        PlaybackDiagnosticsOverlay(controller: controller)
                    }
                    Spacer()
                }
                // Over a full-screen picture only: inline, there is no room
                // beside the controls, and the channel only changes full
                // screen anyway.
                if expanded && (channelBanner != nil || visibleAlert != nil) {
                    messages
                }
                if (controlsVisible || activeDrawerTab != nil || hasOpenPopover) && !MobileScreenLock.shared.isLocked {
                    if expanded { shade }
                    topBar
                    if !expanded {
                        VStack {
                            Spacer(minLength: 0)
                            HStack(spacing: 6) {
                                ForEach(technicalFormatBadges, id: \.self) { badge in
                                    Text(badge)
                                        .font(.interDigits(11, .semibold))
                                        .foregroundStyle(LineupStyle.mediaText)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3.5)
                                        .background(Color.black.opacity(0.45), in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
                                }
                                Spacer(minLength: 0)
                                if controller.error == nil && !controller.loading {
                                    Text(controller.catchUp == nil ? "LIVE" : "REPLAY")
                                        .font(.inter(10.5, .bold))
                                        .foregroundStyle(LineupStyle.onHighlight)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(LineupStyle.highlight, in: Capsule())
                                }
                            }
                        }
                        .padding(10)
                    }
                    if activeDrawerTab == nil {
                        transport
                    }
                    if expanded { expandedFoot }
                    if expanded && activeTopRightPopover != nil { topRightPopoverOverlay }
                }
            }
            .foregroundStyle(LineupStyle.mediaText)
            .animation(.easeOut(duration: 0.16), value: controlsVisible)
            .animation(.easeInOut(duration: 0.2), value: controller.failoverNotice)
            .animation(.easeInOut(duration: 0.2), value: controller.catchUpSource != nil)
            .animation(.easeInOut(duration: 0.25), value: channelBanner)
            .animation(.easeInOut(duration: 0.3), value: visibleAlert?.id)
            .frame(height: videoHeight).background(.black).clipped()
            // Sideways across a full-screen picture changes channel. Beside
            // the tap above it, which a drag this long cancels, and beside
            // the screen's downward pull to close, which `MobileChannelSwipe`
            // keeps clear of: each drag is one or the other or neither. Off
            // inline, where the picture is a preview over the guide.
            .coordinateSpace(name: "GuidePlayer")
            .simultaneousGesture(channelSwipe, including: canSwipe ? .all : .subviews)
            // Full screen and locked, the picture plays on under a layer that
            // takes every touch.
            .overlay {
                if expanded && MobileScreenLock.shared.isLocked { MobileScreenLockOverlay() }
            }
            if !expanded, let providerName, !(showsMetadata && embedsProviderInMetadata) {
                providerIdentity(providerName)
                    .foregroundStyle(LineupStyle.secondary)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: providerInfoHeight)
                    .background(LineupStyle.background)
            }
            if !expanded && controller.catchUpSource != nil && controller.error == nil {
                MobileCatchUpBar(controller: controller, compact: true) {
                    showControls()
                    controller.startOver()
                }
                .frame(height: MobilePlayerLayout.inlineTimelineHeight - 20)
                .padding(10).background(LineupStyle.background)
            }
            if !expanded && showsMetadata {
                inlineNowPlayingCard
            }
        }
        .foregroundStyle(LineupStyle.text)
        .background(LineupStyle.background)
        .onChange(of: stream.id) { _, _ in
            showControls()
            if activeTopRightPopover == .quality {
                cachedQualityVersions = library.qualityVersions(for: stream, liveCodec: controller.mediaInfo.videoCodec)
            }
        }
        .onChange(of: activeTopRightPopover) { _, next in
            if next == .quality {
                cachedQualityVersions = library.qualityVersions(for: stream, liveCodec: controller.mediaInfo.videoCodec)
            } else {
                cachedQualityVersions = []
            }
            MobileDismissSuspension.shared.isSuspended = hasOpenPopover || activeDrawerTab != nil
        }
        .onChange(of: activeDrawerTab) { _, _ in
            MobileDismissSuspension.shared.isSuspended = hasOpenPopover || activeDrawerTab != nil
        }
        .onChange(of: hasOpenBottomRightPopover) { _, _ in
            MobileDismissSuspension.shared.isSuspended = hasOpenPopover || activeDrawerTab != nil
        }
        .onDisappear {
            MobileDismissSuspension.shared.isSuspended = false
        }
        .onChange(of: controller.error) { _, newError in
            guard newError != nil, expanded, autoSwitchQualityOnFreeze,
                  controller.failover == nil, let onSelectChannel else { return }
            autoSwitchedStreamIDs.insert(stream.id)
            let alternates = library.qualityVersions(for: stream, liveCodec: controller.mediaInfo.videoCodec)
                .filter { !$0.isCurrent && !autoSwitchedStreamIDs.contains($0.stream.id) }
            if let next = alternates.first {
                onSelectChannel(next.stream)
            }
        }
        .onChange(of: controlsVisible, initial: true) { _, visible in
            onControlsVisibilityChange?(visible)
        }
        .onChange(of: statsShown) { _, shown in
            if shown && expanded && verticalSizeClass != .compact {
                hideControlsTask?.cancel()
                controlsVisible = false
            }
        }
        .onChange(of: controller.isPlaying) { _, playing in
            if playing {
                autoSwitchedStreamIDs.removeAll()
                scheduleAutoHide()
            } else {
                hideControlsTask?.cancel()
                controlsVisible = true
            }
        }
        // A programme from the past played to its end closes the player, as
        // the end of a film does. Nothing else this player shows can finish.
        .onChange(of: controller.finished) { _, finished in
            if finished { onClose() }
        }
        // The lock is for a picture filling the screen, and goes with it:
        // back over the guide, or closed, nothing is left locked.
        .onChange(of: expanded) { _, full in
            if !full {
                MobileScreenLock.shared.unlock()
                activeDrawerTab = nil
                activeTool = nil
                showToolsMenu = false
                activeTopRightPopover = nil
                editingTopRightSlider = false
            }
        }
        .onChange(of: showSubtitleAppearance) { _, shown in
            if shown { hideControlsTask?.cancel() } else { scheduleAutoHide() }
        }
        .sheet(isPresented: $showSubtitleAppearance) {
            MobileSubtitleSettingsSheet(controller: controller)
        }
        .onDisappear {
            hideControlsTask?.cancel()
            sleepTask?.cancel()
            sleepTask = nil
            MobileScreenLock.shared.endPlayerSession()
        }
    }

    // MARK: Controls

    private var topBar: some View {
        VStack {
            LineupGlassGroup {
            VStack(alignment: .leading, spacing: 8) {
            MobilePlayerHeader {
            HStack(spacing: 8) {
                if expanded {
                    MobileLiveTopLeftControls(
                        controller: controller,
                        compact: verticalSizeClass != .compact,
                        onClose: {
                            MobileScreenLock.shared.endPlayerSession()
                            onClose()
                        },
                        onStartMultiview: onStartMultiview.map { start in
                            {
                                activeTool = nil
                                showToolsMenu = false
                                activeTopRightPopover = nil
                                activeDrawerTab = nil
                                MobileScreenLock.shared.endPlayerSession()
                                start()
                            }
                        },
                        onInteract: { showControls() }
                    )
                } else {
                    control("xmark", label: "Close player") {
                        MobileScreenLock.shared.endPlayerSession()
                        onClose()
                    }
                }
                Spacer(minLength: 8)
                if !expanded {
                    if let onToggleStats {
                        control(statsShown ? "chart.bar.fill" : "chart.bar", label: statsShown ? "Hide stats" : "Show stats") {
                            showControls()
                            onToggleStats()
                        }
                    }
                    if let onChooseChannel {
                        control("list.bullet", label: "Choose another channel") {
                            showControls()
                            onChooseChannel()
                        }
                    }
                    let landscape = verticalSizeClass == .compact
                    control(landscape ? "rotate.left" : "rotate.right",
                            label: landscape ? "Switch to portrait" : "Switch to landscape") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showControls()
                        MobileScreenLock.shared.toggleLandscape()
                    }
                    if controller.canOfferPictureInPicture {
                        control("pip.enter", label: "Picture in Picture") {
                            showControls()
                            controller.togglePictureInPicture()
                        }
                    }
                    if let onExpand {
                        control("arrow.up.left.and.arrow.down.right", label: "Expand player") {
                            showControls()
                            onExpand()
                        }
                    }
                } else {
                    MobileLiveTopRightControls(
                        isLandscape: verticalSizeClass == .compact,
                        qualityLabel: currentQualityLabel,
                        activePopover: $activeTopRightPopover,
                        brightness: brightnessController,
                        volume: volumeController,
                        onEditingSlider: { editing in
                            editingTopRightSlider = editing
                            if editing {
                                activeTool = nil
                                showToolsMenu = false
                                hideControlsTask?.cancel()
                                controlsVisible = true
                            } else {
                                scheduleAutoHide()
                            }
                        },
                        onInteract: {
                            if activeTopRightPopover != nil {
                                activeDrawerTab = nil
                                activeTool = nil
                                showToolsMenu = false
                                hideControlsTask?.cancel()
                                controlsVisible = true
                            } else {
                                showControls()
                            }
                        }
                    )
                }
            }
            } details: {
                EmptyView()
            }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeaderHeight = $0 }
            }
            Spacer()
        }
        .padding(.horizontal, expanded ? (verticalSizeClass == .compact ? 24 : 14) : 10)
        .padding(.vertical, expanded ? 20 : 10)
        .padding(.leading, expanded ? screenInsets.leading : 0)
        .padding(.trailing, expanded ? screenInsets.trailing : 0)
        .padding(.top, expanded ? screenInsets.top : 0)
        .transition(.opacity)
    }

    private func providerIdentity(_ name: String) -> some View {
        Label("Provider: \(name)", systemImage: "antenna.radiowaves.left.and.right")
            .font(.inter(.caption2, .semibold))
            .lineLimit(1).truncationMode(.middle)
            .accessibilityLabel("IPTV provider: \(name)")
            .accessibilityIdentifier("lineup.playback.provider")
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var playbackDetails: some View {
        if controller.error == nil && !controller.loading {
            MobilePlaybackEngineBadge(engine: controller.engine)
            statusBadge.fixedSize()
            if controller.catchUp == nil, let quality = controller.streamQualityLabel {
                qualityBadge(quality).fixedSize()
            }
            ForEach(controller.mediaInfo.badges, id: \.self) { PlaybackFormatBadge(text: $0) }
        }
    }

    /// Centered transport cluster: previous channel (or back 10s in replay),
    /// large play/pause (morphing into Lineup's animated 3-bar loader while
    /// loading, buffering, or reconnecting), and next channel (or forward 10s in replay).
    @ViewBuilder
    private var transport: some View {
        if controller.error == nil {
            let inReplay = controller.catchUp != nil
            let centerSize: CGFloat = expanded ? 72 : 42
            LineupGlassGroup {
                HStack(spacing: MobilePlayerLayout.channelTransportSpacing(expanded: expanded)) {
                    if expanded {
                        control(inReplay ? "gobackward.10" : "backward.end.fill",
                                label: inReplay ? "Back 10 seconds" : "Previous channel",
                                size: 54) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showControls()
                            if inReplay {
                                controller.skip(by: -CatchUpPolicy.skip)
                            } else {
                                onStepChannel?(-1)
                            }
                        }
                        .disabled(!inReplay && onStepChannel == nil)
                        .opacity(!inReplay && onStepChannel == nil ? 0.4 : 1)
                    } else if controller.catchUpSource != nil {
                        control("gobackward.10", label: "Back 10 seconds", size: nil) {
                            showControls()
                            controller.skip(by: -CatchUpPolicy.skip)
                        }
                    }

                    if controller.loading {
                        LineupBarsLoader(size: expanded ? 32 : 20)
                            .frame(width: centerSize, height: centerSize)
                            .lineupPlayerControlGlass(Circle(), prominent: expanded)
                            .allowsHitTesting(false)
                            .accessibilityLabel(controller.loadingMessage)
                    } else {
                        control(controller.showsPauseControl ? "pause.fill" : "play.fill",
                                label: controller.showsPauseControl ? "Pause" : "Play", size: centerSize) {
                            controller.toggle()
                            showControls()
                        }
                    }

                    if expanded {
                        control(inReplay ? "goforward.10" : "forward.end.fill",
                                label: inReplay ? "Forward 10 seconds" : "Next channel",
                                size: 54) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showControls()
                            if inReplay {
                                controller.skip(by: CatchUpPolicy.skip)
                            } else {
                                onStepChannel?(1)
                            }
                        }
                        .disabled(!inReplay && onStepChannel == nil)
                        .opacity(!inReplay && onStepChannel == nil ? 0.4 : 1)
                    } else if controller.catchUpSource != nil {
                        control("goforward.10", label: "Forward 10 seconds", size: nil) {
                            showControls()
                            controller.skip(by: CatchUpPolicy.skip)
                        }
                        .disabled(controller.catchUp == nil)
                        .opacity(controller.catchUp == nil ? 0.4 : 1)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.18), value: controller.loading)
            .transition(.opacity)
        }
    }

    /// The channel buttons a remote has, at the trailing edge and halfway
    /// down, clear of the centre cluster on any iPhone: up the list, down
    /// it, and back to the last channel.
    private var channelButtons: some View {
        VStack(spacing: 10) {
            if let onStepChannel {
                control("chevron.up", label: "Previous channel") {
                    showControls()
                    onStepChannel(-1)
                }
                control("chevron.down", label: "Next channel") {
                    showControls()
                    onStepChannel(1)
                }
            }
            if let lastChannelName, let onLastChannel {
                control("arrow.uturn.backward", label: "Last channel, \(lastChannelName)") {
                    showControls()
                    onLastChannel()
                }
                .padding(.top, onStepChannel == nil ? 0 : 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 24 + screenInsets.trailing)
        .transition(.opacity)
    }

    /// A soft shade at the top and the foot of a full-screen picture, so
    /// white controls read on it without panels behind them.
    private var shade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 170)
            Spacer(minLength: 0)
            LinearGradient(
                colors: [.clear, .black.opacity(activeDrawerTab != nil ? 0.84 : 0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: activeDrawerTab != nil ? 330 : 240)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// Full screen: what is on, set straight on the picture at the bottom
    /// left; a glass toolbar at the bottom right; a recorded channel's
    /// timeline across the foot; and the bottom-left quick drawer pills
    /// (`Info`, `Matches`, `Favorites`, `Recent`, `Replay`).
    private var expandedFoot: some View {
        VStack(alignment: .leading, spacing: 12) {
            if activeDrawerTab == nil {
                HStack(alignment: .bottom, spacing: 12) {
                    nowPlaying
                    Spacer(minLength: 8)
                    expandedToolbar
                }
                liveTimelineBar
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("GuidePlayer")) }) { timelineBounds = $0 }
            }

            MobileLiveDrawerPillBar(activeTab: $activeDrawerTab) {
                if activeDrawerTab != nil {
                    activeTool = nil
                    showToolsMenu = false
                    activeTopRightPopover = nil
                    hideControlsTask?.cancel()
                    controlsVisible = true
                } else {
                    showControls()
                }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("GuidePlayer")) }) { drawerBarBounds = $0 }

            if let tab = activeDrawerTab {
                MobileLiveDrawerContent(
                    controller: controller,
                    tab: tab,
                    stream: stream,
                    program: program,
                    onSelectChannel: onSelectChannel,
                    onWatchGame: onWatchGame,
                    onClose: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            activeDrawerTab = nil
                        }
                        showControls()
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, verticalSizeClass == .compact ? 24 : 14)
        .padding(.bottom, 20)
        .padding(.leading, screenInsets.leading)
        .padding(.trailing, screenInsets.trailing)
        .padding(.bottom, screenInsets.bottom)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: activeDrawerTab)
        .transition(.opacity)
    }

    /// Channel logo, program title, and technical format pills
    /// (`2160p60`, `HDR10`, `STEREO AAC`) anchored at bottom-left.
    private var nowPlaying: some View {
        let replay = controller.catchUp
        let title = replay?.title ?? program?.title
        let badges = technicalFormatBadges
        return VStack(alignment: .leading, spacing: 5) {
            if let icon = stream.streamIcon, let url = URL(string: icon) {
                LineupArtView(url: url, width: 150) { loaded in
                    if let image = loaded {
                        image.resizable().scaledToFit()
                    }
                }
                .frame(maxWidth: 150, maxHeight: 34, alignment: .leading)
            }

            Text(title ?? stream.name)
                .font(.inter(23, .bold))
                .foregroundStyle(LineupStyle.mediaText)
                .lineLimit(2)

            if !badges.isEmpty {
                PlaybackBadgeFlow(spacing: 6) {
                    ForEach(badges, id: \.self) { badge in
                        Text(badge)
                            .font(.interDigits(11.5, .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(LineupStyle.mediaText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
                    }
                }
                .padding(.top, 2)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 8, y: 1)
        .frame(maxWidth: 460, alignment: .leading)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }

    private var technicalFormatBadges: [String] {
        Self.formatBadges(videoHeight: controller.videoHeight, mediaInfo: controller.mediaInfo)
    }

    static func formatBadges(videoHeight: Int?, mediaInfo: PlaybackMediaInfo) -> [String] {
        var result: [String] = []
        if let height = videoHeight, height > 0 {
            let standardHeight: Int
            if height >= 2100 { standardHeight = 2160 }
            else if height >= 1400 { standardHeight = 1440 }
            else if height >= 1000 { standardHeight = 1080 }
            else if height >= 680 { standardHeight = 720 }
            else if height >= 460 { standardHeight = 480 }
            else { standardHeight = height }

            var res = "\(standardHeight)p"
            if let fps = mediaInfo.frameRate, fps.isFinite, fps >= 23, fps <= 240 {
                let rounded: Int
                if abs(fps - 60) <= 3 { rounded = 60 }
                else if abs(fps - 50) <= 3 { rounded = 50 }
                else if abs(fps - 120) <= 4 { rounded = 120 }
                else if abs(fps - 30) <= 2 { rounded = 30 }
                else if abs(fps - 25) <= 2 { rounded = 25 }
                else if abs(fps - 24) <= 1 { rounded = 24 }
                else { rounded = Int(fps.rounded()) }
                res += "\(rounded)"
            }
            result.append(res)
        }

        if let range = mediaInfo.dynamicRange, !range.isEmpty, range.lowercased() != "sdr" {
            result.append(range)
        }

        if mediaInfo.isDolbyAtmos {
            result.append("DOLBY ATMOS")
        } else {
            let layout: String? = {
                if let raw = mediaInfo.audioLayout?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    if raw.contains("7.1") { return "7.1" }
                    if raw.contains("5.1") { return "5.1" }
                    if raw.contains("stereo") || raw == "2.0" { return "STEREO" }
                    if raw.contains("mono") || raw == "1.0" { return "MONO" }
                    return raw.uppercased()
                }
                if let ch = mediaInfo.audioChannels {
                    switch ch {
                    case 1: return "MONO"
                    case 2: return "STEREO"
                    case 6: return "5.1"
                    case 8: return "7.1"
                    default: return "\(ch)CH"
                    }
                }
                return nil
            }()
            let codec = mediaInfo.audioCodec?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let audioParts = [layout, codec].compactMap { ($0?.isEmpty == false) ? $0 : nil }
            if !audioParts.isEmpty {
                result.append(audioParts.joined(separator: " "))
            }
        }
        return result
    }

    @State private var scrubFraction: Double? = nil

    private var liveTimelineBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let now = clock.date
            let atLive = controller.catchUp == nil
            let span = MobileCatchUpBar.span(catchUp: controller.catchUp, source: controller.catchUpSource, now: now)
            let playbackTime = controller.catchUpPosition ?? now
            let canScrub = controller.catchUpSource != nil && controller.error == nil
            let currentFraction: Double = {
                if let scrubFraction { return scrubFraction }
                if atLive { return 1.0 }
                return Double(MobileCatchUpBar.fraction(playbackTime, in: span))
            }()
            let displayedTime: Date = {
                if let scrubFraction {
                    let length = span.end.timeIntervalSince(span.start)
                    return span.start.addingTimeInterval(max(0, length * scrubFraction))
                }
                return atLive ? now : playbackTime
            }()

            HStack(spacing: 12) {
                Text(displayedTime.formatted(date: .omitted, time: .standard))
                    .font(.interDigits(13, .medium))
                    .foregroundStyle(LineupStyle.mediaText.opacity(0.9))
                    .fixedSize()

                GeometryReader { geo in
                    let clamped = min(max(currentFraction, 0), 1)
                    let fillWidth = max(8, geo.size.width * clamped)
                    let barHeight: CGFloat = editingTimeline ? 9 : 7
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.black.opacity(0.45))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9))
                            .frame(height: barHeight)
                        Capsule()
                            .fill(Color.black.opacity(0.35))
                            .overlay(Capsule().fill(LineupStyle.highlight.opacity(0.28)))
                            .overlay(Capsule().strokeBorder(LineupStyle.highlight.opacity(0.75), lineWidth: 1))
                            .frame(width: fillWidth, height: barHeight)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                guard canScrub, geo.size.width > 0 else { return }
                                if !editingTimeline {
                                    editingTimeline = true
                                    controlsVisible = true
                                    hideControlsTask?.cancel()
                                }
                                let ratio = min(max(Double(gesture.location.x / geo.size.width), 0), 1)
                                scrubFraction = ratio
                            }
                            .onEnded { gesture in
                                guard canScrub, geo.size.width > 0 else { return }
                                let ratio = min(max(Double(gesture.location.x / geo.size.width), 0), 1)
                                scrubFraction = nil
                                editingTimeline = false
                                let length = span.end.timeIntervalSince(span.start)
                                if ratio >= 0.98 && !controller.recordingEndsWithProgramme {
                                    controller.goLive()
                                } else if controller.recordingEndsWithProgramme,
                                          let progress = controller.recordingProgress, progress.duration > 0 {
                                    controller.seek(to: progress.duration * ratio)
                                } else if length > 0 {
                                    let target = span.start.addingTimeInterval(length * ratio)
                                    controller.skip(by: target.timeIntervalSince(playbackTime))
                                }
                                scheduleAutoHide()
                            }
                    )
                }
                .frame(height: 24)
                .animation(.easeOut(duration: 0.12), value: editingTimeline)

                Button {
                    guard !atLive else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showControls()
                    controller.goLive()
                } label: {
                    Text("LIVE")
                        .font(.inter(11.5, .bold))
                        .foregroundStyle(LineupStyle.mediaText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background {
                            Capsule()
                                .fill(Color.black.opacity(0.48))
                                .overlay(
                                    Capsule()
                                        .fill(atLive ? LineupStyle.highlight.opacity(0.24) : Color.white.opacity(0.08))
                                )
                        }
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    atLive ? LineupStyle.highlight.opacity(0.72) : Color.white.opacity(0.28),
                                    lineWidth: 1
                                )
                        )
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!atLive)
            }
        }
    }

    /// Bottom-right Liquid Glass controls: lock and rotate circles beside the
    /// 5-tool capsule (collapsed into `•••` in portrait). Opening a tool replaces
    /// the capsule in place directly above the timeline bar, matching the design.
    @ViewBuilder
    private var expandedToolbar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let onToggleStats {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    activeTool = nil
                    showToolsMenu = false
                    activeTopRightPopover = nil
                    activeDrawerTab = nil
                    showControls()
                    onToggleStats()
                } label: {
                    Image(systemName: statsShown ? "chart.bar.fill" : "chart.bar")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(statsShown ? LineupStyle.highlight : LineupStyle.mediaText)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(MobilePlayerButtonStyle())
                .lineupPlayerControlGlass(Circle())
                .accessibilityLabel(statsShown ? "Hide live stats" : "Show live stats")
            }

            control("lock.open", label: "Lock screen") {
                activeTool = nil
                showToolsMenu = false
                activeTopRightPopover = nil
                activeDrawerTab = nil
                hideControlsTask?.cancel()
                controlsVisible = false
                MobileScreenLock.shared.lock()
            }

            let landscape = verticalSizeClass == .compact
            control(landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                    label: landscape ? "Switch to portrait" : "Switch to landscape") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                activeTool = nil
                showToolsMenu = false
                activeTopRightPopover = nil
                showControls()
                MobileScreenLock.shared.toggleLandscape()
            }

            MobileLiveRightToolbar(
                isLandscape: landscape,
                activeTool: $activeTool,
                showToolsMenu: $showToolsMenu,
                sleepActive: sleepOption != .off
            ) {
                if activeTool != nil || showToolsMenu {
                    activeDrawerTab = nil
                    activeTopRightPopover = nil
                    hideControlsTask?.cancel()
                    controlsVisible = true
                } else {
                    showControls()
                }
            }
            .opacity(hasOpenBottomRightPopover ? 0 : 1)
            .allowsHitTesting(!hasOpenBottomRightPopover)
        }
        .overlay(alignment: .bottomTrailing) {
            if hasOpenBottomRightPopover {
                MobileLiveToolPopover(
                    controller: controller,
                    activeTool: $activeTool,
                    showToolsMenu: $showToolsMenu,
                    programEnd: program?.end,
                    sleepOption: $sleepOption,
                    onOpenSubtitleAppearance: { showSubtitleAppearance = true },
                    onSelectSleep: { applySleepTimer($0) },
                    onDismiss: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            activeTool = nil
                            showToolsMenu = false
                        }
                        scheduleAutoHide()
                    }
                )
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: activeTool)
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: showToolsMenu)
    }

    private var currentQualityLabel: String {
        SportsLibrary.shortQualityBadge(height: controller.videoHeight ?? 0, fallbackName: stream.name) ?? "HD"
    }

    private var hasOpenBottomRightPopover: Bool {
        activeTool != nil || showToolsMenu
    }

    private var hasOpenPopover: Bool {
        hasOpenBottomRightPopover || activeTopRightPopover != nil
    }

    private var topRightPopoverOverlay: some View {
        VStack {
            switch activeTopRightPopover {
            case .quality:
                MobileLiveQualityPopover(
                    versions: cachedQualityVersions,
                    autoSwitchOnFreeze: $autoSwitchQualityOnFreeze,
                    onSelectVersion: { version in
                        autoSwitchedStreamIDs.removeAll()
                        onSelectChannel?(version.stream)
                    },
                    onDismiss: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            activeTopRightPopover = nil
                        }
                        scheduleAutoHide()
                    }
                )
                .padding(.top, screenInsets.top + 64)
            case .brightness:
                HStack {
                    Spacer(minLength: 0)
                    MobileLiveGlassSliderCapsule(
                        symbol: "sun.max",
                        value: brightnessController.brightness,
                        width: 210,
                        accessibilityLabel: "Screen brightness",
                        onChange: { brightnessController.setBrightness($0) },
                        onEditingChanged: { editing in
                            editingTopRightSlider = editing
                            if editing { hideControlsTask?.cancel() } else { scheduleAutoHide() }
                        }
                    )
                }
                .padding(.top, screenInsets.top + 72)
                .padding(.trailing, 24 + screenInsets.trailing)
                .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
            case .volume:
                HStack {
                    Spacer(minLength: 0)
                    MobileLiveGlassSliderCapsule(
                        symbol: volumeController.speakerSymbol,
                        value: volumeController.volume,
                        width: 210,
                        accessibilityLabel: "Volume",
                        onSymbolTap: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            volumeController.toggleMute()
                        },
                        onChange: { volumeController.setVolume($0) },
                        onEditingChanged: { editing in
                            editingTopRightSlider = editing
                            if editing { hideControlsTask?.cancel() } else { scheduleAutoHide() }
                        }
                    )
                }
                .padding(.top, screenInsets.top + 72)
                .padding(.trailing, 24 + screenInsets.trailing)
                .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
            case nil:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: activeTopRightPopover)
    }

    private func applySleepTimer(_ option: MobileLiveSleepOption) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepOption = option
        guard let fireDate = option.fireDate(programEnd: program?.end) else {
            sleepOption = .off
            return
        }
        let delay = max(1, fireDate.timeIntervalSinceNow)
        sleepTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                sleepOption = .off
                controller.stop()
                MobileScreenLock.shared.endPlayerSession()
                onClose()
            }
        }
    }

    private func toolButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .frame(width: 44, height: 46)
                .contentShape(Circle())
        }
        .buttonStyle(MobilePlayerButtonStyle())
        .accessibilityLabel(label)
    }

    private static func timeText(_ start: Date, _ end: Date) -> String {
        "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: Messages

    /// An alert about a game other than the one on screen, while the picture
    /// fills the screen and the screen holding it can open a game.
    private var visibleAlert: GameAlert? {
        guard expanded, onWatchGame != nil, let alert = alerts.current,
              alert.game.id != watchingGameID else { return nil }
        return alert
    }

    /// The channel just tuned to, and an alert, stacked under the top bar.
    /// Always at the same height, whether or not the bar is showing, so
    /// nothing jumps as the controls come and go.
    private var messages: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let channelBanner {
                MobileChannelBanner(info: channelBanner)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let alert = visibleAlert, let onWatchGame {
                MobileGameAlertBanner(alert: alert,
                                      onWatch: { onWatchGame(alert.game) },
                                      onDismiss: { alerts.dismiss() })
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 24)
        .padding(.leading, screenInsets.leading)
        .padding(.trailing, screenInsets.trailing)
        // Below the top bar: its own padding, then a control's height.
        .padding(.top, screenInsets.top + 20 + measuredHeaderHeight + 10)
    }

    // MARK: Gestures

    private var canSwipe: Bool { expanded && activeDrawerTab == nil && !hasOpenPopover && !editingTopRightSlider && onStepChannel != nil && !MobileScreenLock.shared.isLocked }

    private var channelSwipe: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .named("GuidePlayer"))
            .onEnded { value in
                guard !timelineBounds.contains(value.startLocation),
                      !drawerBarBounds.contains(value.startLocation),
                      !editingTimeline, !editingTopRightSlider, !controller.isScrubbing, let onStepChannel,
                      let swipe = MobileChannelSwipe.direction(width: Double(value.translation.width),
                                                               height: Double(value.translation.height))
                else { return }
                onStepChannel(swipe.step)
            }
    }

    // Tapping the video is the only way to dismiss controls manually; while
    // actively playing they also fade on their own after a few seconds, same
    // as any other video player. Paused/loading/error states stay visible
    // since there's no motion to signal that the video is still alive.
    private func toggleControls() {
        if hasOpenPopover {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                activeTool = nil
                showToolsMenu = false
                activeTopRightPopover = nil
            }
            scheduleAutoHide()
            return
        }
        if activeDrawerTab != nil {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                activeDrawerTab = nil
            }
            scheduleAutoHide()
            return
        }
        if controlsVisible {
            hideControlsTask?.cancel()
            controlsVisible = false
        } else {
            showControls()
        }
    }

    private func showControls() {
        controlsVisible = true
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        guard controller.isPlaying, !editingTimeline, !editingTopRightSlider, activeDrawerTab == nil, !hasOpenPopover, !showSubtitleAppearance else { return }
        hideControlsTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled, !editingTimeline, !editingTopRightSlider, activeDrawerTab == nil, !hasOpenPopover, !showSubtitleAppearance else { return }
            controlsVisible = false
        }
    }

    /// A round glass button that gives under a finger, as the system's own
    /// player controls do. Play and pause, the large one, sits a shade
    /// brighter than the rest.
    private func control(_ symbol: String, label: String, size: CGFloat? = nil,
                         action: @escaping () -> Void) -> some View {
        // Full screen, the system player's sizes; inline, a preview's.
        let size = size ?? (expanded ? 44 : 36)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size >= 70 ? 30 : (size >= 42 ? 18 : 14), weight: .semibold, design: .rounded))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .lineupPlayerControlGlass(Circle(), prominent: size >= 42 && symbol.hasSuffix(".fill") && (symbol.hasPrefix("play") || symbol.hasPrefix("pause")))
        }.buttonStyle(MobilePlayerButtonStyle()).accessibilityLabel(label)
    }

    private func timeRange(_ start: Date, _ end: Date) -> some View {
        Text("\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))")
            .font(.inter(.caption2))
            .foregroundStyle(LineupStyle.lightPurple.opacity(0.65))
            .lineLimit(1)
    }

    // Doubles as a jump-back-to-live action: reopens the stream fresh, so a
    // viewer who paused for a few seconds (or hit a stall) can snap back to
    // the live edge instead of waiting or guessing why nothing's happening.
    // From a recording it is the way back to the channel live.
    private var statusBadge: some View {
        Button { controller.goLive() } label: {
            HStack(spacing: 6) {
                if controller.catchUp == nil && controller.isPlaying { MobileLiveDot() }
                Text(badgeText).font(.inter(.caption2, .bold))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .contentShape(Capsule())
            .lineupPlayerControlGlass(Capsule())
        }
        .buttonStyle(MobilePlayerButtonStyle(pressedScale: 0.94))
        .accessibilityLabel(badgeAccessibilityLabel)
    }

    /// LIVE or PAUSED on the channel; REPLAY on its recording, with how far
    /// behind -- or, for a programme from the past, which day -- full screen.
    /// Inline, the timeline under the picture says how far behind instead.
    private var badgeText: String {
        guard let catchUp = controller.catchUp else { return controller.isPlaying ? "LIVE" : "PAUSED" }
        guard expanded else { return "REPLAY" }
        // A programme from the past is a replay of a day, not a delay.
        if controller.recordingEndsWithProgramme {
            return "REPLAY · " + catchUp.programmeStart
                .formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased()
        }
        let behind = MobileCatchUpLabel.minutesBehind(position: controller.catchUpPosition ?? Date(), now: Date())
        return behind < 1 ? "REPLAY" : "REPLAY · \(MobileCatchUpLabel.duration(minutes: behind)) BEHIND"
    }

    private var badgeAccessibilityLabel: String {
        guard let catchUp = controller.catchUp else {
            return controller.isPlaying ? "Live. Tap to jump back to live." : "Paused. Tap to jump back to live."
        }
        if controller.recordingEndsWithProgramme {
            return "Replay from \(catchUp.programmeStart.formatted(date: .complete, time: .omitted)). Tap to watch the channel live."
        }
        let behind = MobileCatchUpLabel.minutesBehind(position: controller.catchUpPosition ?? Date(), now: Date())
        return behind < 1 ? "Replay. Tap to go back to live."
            : "Replay, \(behind) minute\(behind == 1 ? "" : "s") behind live. Tap to go back to live."
    }

    private func qualityBadge(_ text: String) -> some View {
        Text(text).font(.inter(.caption2, .semibold)).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .lineupPlayerPanelGlass(Capsule())
    }

    private var inlineNowPlayingCard: some View {
        let replay = controller.catchUp
        let now = Date()
        let logoURL = stream.streamIcon.flatMap(URL.init(string:))
        let progress = replay == nil ? program.flatMap {
            MobileGuideProgramProgress.fraction(start: $0.start, end: $0.end, now: now)
        } : nil
        let remaining = replay == nil ? program.flatMap {
            MobileGuideProgramProgress.remainingLabel(end: $0.end, now: now)
        } : nil
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return HStack(spacing: 11) {
            LineupArtView(url: logoURL, width: 52) { loaded in
                if let image = loaded {
                    image.resizable().scaledToFit().padding(6)
                } else {
                    Image(systemName: "tv")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.72))
                }
            }
            .frame(width: 52, height: 42)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if replay == nil {
                        HStack(spacing: 4) {
                            MobileLiveDot()
                            Text("LIVE")
                                .font(.inter(9, .heavy)).tracking(0.8)
                                .foregroundStyle(LineupStyle.liveStatus)
                        }
                    } else {
                        Text("REPLAY")
                            .font(.inter(9, .heavy)).tracking(0.8)
                            .foregroundStyle(LineupStyle.highlight)
                    }
                    if replay == nil && program?.isNew == true {
                        Text("NEW")
                            .font(.inter(8, .heavy)).tracking(0.5)
                            .foregroundStyle(Color(red: 0.45, green: 0.74, blue: 1.0))
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Color(red: 0.24, green: 0.54, blue: 1.0).opacity(0.22), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color(red: 0.45, green: 0.74, blue: 1.0).opacity(0.35), lineWidth: 0.6))
                    }
                    if embedsProviderInMetadata, let providerName {
                        HStack(spacing: 3) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 8, weight: .bold))
                            Text(providerName)
                                .font(.inter(9, .bold))
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundStyle(Color.white.opacity(0.68))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .accessibilityLabel("IPTV provider: \(providerName)")
                        .accessibilityIdentifier("lineup.playback.provider")
                    }
                    Spacer(minLength: 4)
                    if let replay {
                        timeRange(replay.programmeStart, replay.programmeEnd)
                    } else if let remaining {
                        Text(remaining)
                            .font(.interDigits(10, .bold))
                            .foregroundStyle(Color.white.opacity(0.66))
                            .lineLimit(1)
                    } else if let program {
                        timeRange(program.start, program.end)
                    }
                }

                Text(replay?.title ?? program?.title ?? "Live channel · No guide information")
                    .font(.inter(15.5, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)

                if let progress {
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule()
                                .fill(LineupStyle.highlight)
                                .frame(width: max(4, bar.size.width * progress))
                        }
                    }
                    .frame(height: 3)
                    .accessibilityHidden(true)
                }

                HStack(spacing: 6) {
                    Text(stream.name)
                        .font(.inter(11.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.60))
                        .lineLimit(1)
                    if replay == nil, let nextProgram {
                        Text("·")
                            .font(.inter(11, .bold))
                            .foregroundStyle(Color.white.opacity(0.30))
                        Text("Next: \(nextProgram.title)")
                            .font(.inter(11.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.46))
                            .lineLimit(1)
                    } else if replay == nil, let program {
                        Spacer(minLength: 4)
                        timeRange(program.start, program.end)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 92)
        .background(Color(red: 0.082, green: 0.086, blue: 0.105), in: cardShape)
        .overlay(cardShape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(height: 104)
        .accessibilityElement(children: .combine)
    }
}

/// Elapsed fraction and compact remaining-time string for live TV programs.
enum MobileGuideProgramProgress {
    static func fraction(start: Date, end: Date, now: Date) -> Double? {
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return nil }
        return min(1, max(0, now.timeIntervalSince(start) / duration))
    }

    static func remainingLabel(end: Date, now: Date) -> String? {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 60 {
            let hours = minutes / 60
            let rem = minutes % 60
            return rem == 0 ? "\(hours)h left" : "\(hours)h \(rem)m left"
        }
        return "\(minutes)m left"
    }
}
