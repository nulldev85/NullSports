import SwiftUI
import AVKit

/// Full-screen "app inside an app" Audiobook Player for Silo audiobooks.
/// Presents cover art over a dynamic blurred backdrop with chapter-aware
/// scrubbing, playback speed presets, sleep timer with fade-out, chapters list,
/// bookmarks, AirPlay route picker, and swipe-down minimize to the Mini-Player.
struct MobileAudiobookPlayerView: View {
    @Environment(MobileAudiobookPlayer.self) private var injectedPlayer: MobileAudiobookPlayer?

    private var player: MobileAudiobookPlayer { injectedPlayer ?? .shared }

    @State private var showChapters = false
    @State private var showSpeed = false
    @State private var showSleep = false
    @State private var showBookmarks = false
    @State private var scrubbingProgress: Double?
    @State private var dragOffset: CGFloat = 0
    @State private var markedFinished = false

    private var book: SiloAudiobookDetail? { player.book }

    private var chapterMode: Bool {
        player.showChapterTimeline && !player.chapters.isEmpty && player.currentChapter != nil
    }

    private var activeTimelineStart: Double {
        chapterMode ? (player.currentChapter?.startSeconds ?? 0) : 0
    }

    private var activeTimelineDuration: Double {
        if chapterMode, let ch = player.currentChapter, ch.durationSeconds > 0 {
            return ch.durationSeconds
        }
        return max(1, player.totalDuration)
    }

    private var displayedProgress: Double {
        if let scrubbingProgress { return scrubbingProgress }
        return chapterMode ? player.chapterProgress : player.bookProgress
    }

    private var displayedElapsed: Double {
        displayedProgress * activeTimelineDuration
    }

    private var displayedRemaining: Double {
        max(0, activeTimelineDuration - displayedElapsed)
    }

    var body: some View {
        ZStack {
            ambientBackdrop

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 8)
                    .padding(.horizontal, 20)

                Spacer(minLength: 10)

                coverArtwork
                    .padding(.horizontal, 34)

                Spacer(minLength: 16)

                titleAndChapterBlock
                    .padding(.horizontal, 24)

                if let error = player.error {
                    errorBanner(error)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                }

                scrubberBlock
                    .padding(.horizontal, 24)
                    .padding(.top, 18)

                transportControls
                    .padding(.horizontal, 20)
                    .padding(.top, 20)

                Spacer(minLength: 14)

                bottomToolDock
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
            }
        }
        .offset(y: max(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .onChanged { value in
                    guard value.translation.height > 0, abs(value.translation.height) > abs(value.translation.width) else { return }
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    if value.translation.height > 120 || value.predictedEndTranslation.height > 260 {
                        withAnimation(.smooth(duration: 0.28)) {
                            dragOffset = 0
                            player.isExpanded = false
                        }
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .lineupSheet(isPresented: $showChapters) {
            MobileAudiobookChaptersSheet(player: player)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .lineupSheet(isPresented: $showSpeed) {
            MobileAudiobookSpeedSheet(player: player)
                .presentationDetents([.height(350), .medium])
                .presentationDragIndicator(.visible)
        }
        .lineupSheet(isPresented: $showSleep) {
            MobileAudiobookSleepSheet(player: player)
                .presentationDetents([.height(440), .medium])
                .presentationDragIndicator(.visible)
        }
        .lineupSheet(isPresented: $showBookmarks) {
            MobileAudiobookBookmarksSheet(player: player)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Ambient Backdrop

    private var ambientBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                LineupPresentationStyle.ground
                if let art = player.artworkImage {
                    Image(uiImage: art)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 68, opaque: true)
                        .saturation(1.38)
                        .opacity(0.52)
                        .clipped()
                        .id(book?.contentID ?? "")
                        .transition(.opacity)
                }
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.28), location: 0.0),
                        .init(color: Color.black.opacity(0.58), location: 0.52),
                        .init(color: LineupPresentationStyle.ground.opacity(0.95), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .animation(.easeInOut(duration: 0.45), value: player.artworkImage != nil)
        }
        .ignoresSafeArea()
    }

    // MARK: - Top Bar

    private var topBar: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 38, height: 5)

            HStack {
                Button {
                    withAnimation(.smooth(duration: 0.25)) { player.isExpanded = false }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize Audiobook Player")

                Spacer()

                VStack(spacing: 2) {
                    Text("AUDIOBOOK")
                        .font(.inter(10.5, .heavy))
                        .tracking(1.6)
                        .foregroundStyle(Color.white.opacity(0.55))
                    if let seriesName = book?.series?.name, !seriesName.isEmpty {
                        Text(seriesName)
                            .font(.inter(12.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .lineLimit(1)
                    } else if let book, book.isMultiPart {
                        Text("Part \(player.activePartIndex + 1) of \(book.parts.count)")
                            .font(.interDigits(12, .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }

                Spacer()

                Menu {
                    Menu("Skip Back (\(player.skipBackSeconds)s)") {
                        ForEach(MobileAudiobookPlayer.skipBackOptions, id: \.self) { secs in
                            Button {
                                player.skipBackSeconds = secs
                            } label: {
                                if player.skipBackSeconds == secs {
                                    Label("\(secs) seconds", systemImage: "checkmark")
                                } else {
                                    Text("\(secs) seconds")
                                }
                            }
                        }
                    }
                    Menu("Skip Forward (\(player.skipForwardSeconds)s)") {
                        ForEach(MobileAudiobookPlayer.skipForwardOptions, id: \.self) { secs in
                            Button {
                                player.skipForwardSeconds = secs
                            } label: {
                                if player.skipForwardSeconds == secs {
                                    Label("\(secs) seconds", systemImage: "checkmark")
                                } else {
                                    Text("\(secs) seconds")
                                }
                            }
                        }
                    }
                    Toggle("Smart Rewind on Resume", isOn: Binding(
                        get: { player.smartRewindEnabled },
                        set: { player.smartRewindEnabled = $0 }
                    ))
                    Divider()
                    Button {
                        Task {
                            await player.markFinished()
                            markedFinished = true
                        }
                    } label: {
                        Label(markedFinished ? "Marked Finished" : "Mark Book Finished", systemImage: "checkmark.circle")
                    }
                    Divider()
                    Button(role: .destructive) {
                        player.close()
                    } label: {
                        Label("Stop & Close Player", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .accessibilityLabel("Audiobook Player Settings")
            }
        }
    }

    // MARK: - Cover Artwork

    private var coverArtwork: some View {
        MobileAudiobookCoverImage(url: book?.posterURL, pixels: 960)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 310, maxHeight: 310)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(player.isPlaying ? 0.62 : 0.36), radius: player.isPlaying ? 30 : 16, y: player.isPlaying ? 16 : 8)
            .scaleEffect(player.isPlaying ? 1.0 : 0.93)
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: player.isPlaying)
    }

    // MARK: - Title & Current Chapter

    private var titleAndChapterBlock: some View {
        VStack(spacing: 6) {
            Text(book?.title ?? "Audiobook")
                .font(.inter(21, .black))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if let byline = authorNarratorLine, !byline.isEmpty {
                Text(byline)
                    .font(.inter(14, .medium))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
            }

            if let chapter = player.currentChapter {
                Button {
                    showChapters = true
                } label: {
                    HStack(spacing: 6) {
                        Text(chapter.title)
                            .font(.inter(13, .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                        Text("· \(chapter.index + 1)/\(player.chapters.count)")
                            .font(.interDigits(12, .semibold))
                            .foregroundStyle(Color.white.opacity(0.55))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }

    private var authorNarratorLine: String? {
        guard let book else { return nil }
        var pieces: [String] = []
        if !book.authorLine.isEmpty { pieces.append(book.authorLine) }
        if !book.narratorLine.isEmpty { pieces.append("Read by \(book.narratorLine)") }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    // MARK: - Scrubber

    private var scrubberBlock: some View {
        VStack(spacing: 10) {
            // Interactive progress track
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(0, min(width, width * displayedProgress))
                let isDragging = scrubbingProgress != nil

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: isDragging ? 8 : 5)

                    Capsule()
                        .fill(.white)
                        .frame(width: fillWidth, height: isDragging ? 8 : 5)

                    Circle()
                        .fill(.white)
                        .frame(width: isDragging ? 18 : 13, height: isDragging ? 18 : 13)
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                        .offset(x: max(0, min(width - (isDragging ? 18 : 13), fillWidth - (isDragging ? 9 : 6.5))))
                }
                .frame(height: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if scrubbingProgress == nil {
                                player.beginScrubbing()
                            }
                            let fraction = max(0, min(1, value.location.x / width))
                            scrubbingProgress = fraction
                            let absolute = activeTimelineStart + fraction * activeTimelineDuration
                            player.scrub(to: absolute)
                        }
                        .onEnded { value in
                            let fraction = max(0, min(1, value.location.x / width))
                            let absolute = activeTimelineStart + fraction * activeTimelineDuration
                            scrubbingProgress = nil
                            player.endScrubbing(at: absolute)
                        }
                )
            }
            .frame(height: 28)

            HStack {
                Text(SiloAudiobookTimeline.formatClock(displayedElapsed))
                    .font(.interDigits(12, .semibold))
                    .foregroundStyle(Color.white.opacity(0.68))

                Spacer()

                if !player.chapters.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            player.showChapterTimeline.toggle()
                        }
                    } label: {
                        let remainingText = SiloAudiobookTimeline.formatRemaining(
                            player.bookRemainingSeconds,
                            rate: player.rate
                        )
                        Text(chapterMode ? "\(remainingText) in book" : "Full Book · \(Int((player.bookProgress * 100).rounded()))%")
                            .font(.interDigits(11.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(SiloAudiobookTimeline.formatRemaining(player.bookRemainingSeconds, rate: player.rate))
                        .font(.interDigits(11.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }

                Spacer()

                Text("-\(SiloAudiobookTimeline.formatClock(displayedRemaining))")
                    .font(.interDigits(12, .semibold))
                    .foregroundStyle(Color.white.opacity(0.68))
            }
        }
    }

    // MARK: - Transport Controls

    private var transportControls: some View {
        HStack(spacing: 0) {
            Button {
                player.previousChapter()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(player.chapters.isEmpty ? Color.white.opacity(0.26) : Color.white.opacity(0.86))
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .disabled(player.chapters.isEmpty)
            .accessibilityLabel("Previous Chapter")

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.skipBackward()
            } label: {
                Image(systemName: skipSymbol(forward: false, seconds: player.skipBackSeconds))
                    .font(.system(size: 31, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip Back \(player.skipBackSeconds) Seconds")

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(.white)
                        .frame(width: 74, height: 74)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

                    if player.isLoading && !player.isPlaying {
                        ProgressView()
                            .tint(.black)
                            .scaleEffect(1.15)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.skipForward()
            } label: {
                Image(systemName: skipSymbol(forward: true, seconds: player.skipForwardSeconds))
                    .font(.system(size: 31, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip Forward \(player.skipForwardSeconds) Seconds")

            Spacer()

            Button {
                player.nextChapter()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(canGoNextChapter ? Color.white.opacity(0.86) : Color.white.opacity(0.26))
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .disabled(!canGoNextChapter)
            .accessibilityLabel("Next Chapter")
        }
    }

    private var canGoNextChapter: Bool {
        SiloAudiobookTimeline.nextChapterStart(in: player.chapters, after: player.currentChapter) != nil
    }

    private func skipSymbol(forward: Bool, seconds: Int) -> String {
        let prefix = forward ? "goforward" : "gobackward"
        if [5, 10, 15, 30, 45, 60].contains(seconds) {
            return "\(prefix).\(seconds)"
        }
        return forward ? "goforward.30" : "gobackward.15"
    }

    // MARK: - Bottom 5-Tool Dock

    private var bottomToolDock: some View {
        HStack(spacing: 8) {
            dockButton(
                title: formattedSpeed(player.rate),
                symbol: "gauge.with.needle",
                active: abs(player.rate - 1.0) > 0.01
            ) {
                showSpeed = true
            }

            dockButton(
                title: player.sleepBadgeText ?? "Sleep",
                symbol: player.sleepMode == .off ? "moon" : "moon.zzz.fill",
                active: player.sleepMode != .off
            ) {
                showSleep = true
            }

            dockButton(
                title: "Chapters",
                symbol: "list.bullet",
                active: false,
                disabled: player.chapters.isEmpty
            ) {
                showChapters = true
            }

            dockButton(
                title: player.bookmarks.isEmpty ? "Bookmark" : "\(player.bookmarks.count) Saved",
                symbol: player.bookmarks.isEmpty ? "bookmark" : "bookmark.fill",
                active: !player.bookmarks.isEmpty
            ) {
                showBookmarks = true
            }

            VStack(spacing: 4) {
                AudiobookAirPlayButton()
                    .frame(width: 24, height: 24)
                Text("AirPlay")
                    .font(.inter(10.5, .semibold))
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.86))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(LineupPresentationStyle.card.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(LineupPresentationStyle.border, lineWidth: 0.8)
            )
        }
    }

    private func dockButton(title: String, symbol: String, active: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(active ? LineupStyle.highlight : LineupPresentationStyle.text.opacity(disabled ? 0.35 : 0.96))
                    .frame(height: 24)
                Text(title)
                    .font(.interDigits(10.5, .semibold))
                    .foregroundStyle(active ? .white : LineupPresentationStyle.text.opacity(disabled ? 0.35 : 0.84))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                active ? LineupPresentationStyle.selection(LineupStyle.highlight) : LineupPresentationStyle.card.opacity(0.76),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? LineupStyle.highlight.opacity(0.45) : LineupPresentationStyle.border, lineWidth: 0.85)
            )
        }
        .buttonStyle(MobileCardButtonStyle())
        .disabled(disabled)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.inter(12.5, .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer()
            Button("Retry") { player.retry() }
                .font(.inter(12.5, .bold))
                .foregroundStyle(LineupStyle.highlight)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75))
    }

    private func formattedSpeed(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.01 {
            return String(format: "%.1f×", value)
        }
        let two = String(format: "%.2f", value)
        return (two.hasSuffix("0") ? String(two.dropLast()) : two) + "×"
    }
}

// MARK: - AirPlay Route Picker Wrapper

private struct AudiobookAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.white.withAlphaComponent(0.88)
        picker.activeTintColor = UIColor(LineupStyle.highlight)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Chapters Sheet (Lineup-native smooth LazyVStack)

private struct MobileAudiobookChaptersSheet: View {
    let player: MobileAudiobookPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            sheetTopBar(
                title: "Chapters",
                symbol: "list.bullet",
                detail: "\(player.chapters.count) chapters"
            ) { dismiss() }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(player.chapters) { chapter in
                            let isCurrent = player.currentChapter?.id == chapter.id
                            let isDone = chapter.endSeconds <= player.currentTime && !isCurrent
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.jumpToChapter(chapter)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        if isCurrent {
                                            Image(systemName: player.isPlaying ? "waveform" : "play.fill")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundStyle(LineupStyle.highlight)
                                        } else if isDone {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                                        } else {
                                            Text("\(chapter.index + 1)")
                                                .font(.interDigits(12.5, .semibold))
                                                .foregroundStyle(LineupPresentationStyle.secondary)
                                        }
                                    }
                                    .frame(width: 26)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chapter.title)
                                            .font(.inter(15, isCurrent ? .bold : .medium))
                                            .foregroundStyle(isCurrent ? .white : LineupPresentationStyle.text.opacity(isDone ? 0.6 : 1))
                                            .lineLimit(2)
                                        Text("Starts at \(SiloAudiobookTimeline.formatClock(chapter.startSeconds))")
                                            .font(.interDigits(12, .medium))
                                            .foregroundStyle(LineupPresentationStyle.secondary)
                                    }

                                    Spacer(minLength: 8)

                                    Text(SiloAudiobookTimeline.formatClock(chapter.durationSeconds))
                                        .font(.interDigits(13, .semibold))
                                        .foregroundStyle(isCurrent ? LineupStyle.highlight : LineupPresentationStyle.secondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .background(isCurrent ? LineupPresentationStyle.selection(LineupStyle.highlight) : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(MobileCardButtonStyle())
                            .id(chapter.id)

                            if chapter.id != player.chapters.last?.id {
                                Rectangle()
                                    .fill(LineupPresentationStyle.divider)
                                    .frame(height: 1)
                                    .padding(.leading, 54)
                            }
                        }
                    }
                    .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    if let currentID = player.currentChapter?.id {
                        DispatchQueue.main.async {
                            proxy.scrollTo(currentID, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
    }
}

// MARK: - Playback Speed Sheet (Lineup-native)

private struct MobileAudiobookSpeedSheet: View {
    let player: MobileAudiobookPlayer
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    var body: some View {
        VStack(spacing: 18) {
            sheetTopBar(
                title: "Playback Speed",
                symbol: "gauge.with.needle",
                detail: SiloAudiobookTimeline.formatRemaining(player.bookRemainingSeconds, rate: player.rate) + " at this speed"
            ) { dismiss() }

            Text(String(format: "%.2f×", player.rate))
                .font(.interDigits(36, .black))
                .foregroundStyle(.white)

            HStack(spacing: 14) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.setRate(player.rate - 0.05)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .frame(width: 42, height: 42)
                        .background(LineupPresentationStyle.row, in: Circle())
                        .overlay(Circle().strokeBorder(LineupPresentationStyle.border, lineWidth: 0.8))
                }
                .buttonStyle(MobileCardButtonStyle())

                Slider(
                    value: Binding(get: { player.rate }, set: { player.setRate($0) }),
                    in: 0.5...3.0,
                    step: 0.05
                )
                .tint(LineupStyle.highlight)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.setRate(player.rate + 0.05)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .frame(width: 42, height: 42)
                        .background(LineupPresentationStyle.row, in: Circle())
                        .overlay(Circle().strokeBorder(LineupPresentationStyle.border, lineWidth: 0.8))
                }
                .buttonStyle(MobileCardButtonStyle())
            }
            .padding(.horizontal, 18)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(MobileAudiobookPlayer.speedPresets, id: \.self) { preset in
                    let selected = abs(player.rate - preset) < 0.015
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.setRate(preset)
                    } label: {
                        Text(presetLabel(preset))
                            .font(.interDigits(13.5, .bold))
                            .foregroundStyle(selected ? LineupStyle.highlight : LineupPresentationStyle.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                selected ? LineupPresentationStyle.selection(LineupStyle.highlight) : LineupPresentationStyle.row,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(selected ? LineupStyle.highlight.opacity(0.45) : LineupPresentationStyle.border, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(MobileCardButtonStyle())
                }
            }
            .padding(.horizontal, 18)

            Spacer(minLength: 8)
        }
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
    }

    private func presetLabel(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.01 { return String(format: "%.1f×", value) }
        let two = String(format: "%.2f", value)
        return (two.hasSuffix("0") ? String(two.dropLast()) : two) + "×"
    }
}

// MARK: - Sleep Timer Sheet (Lineup-native)

private struct MobileAudiobookSleepSheet: View {
    let player: MobileAudiobookPlayer
    @Environment(\.dismiss) private var dismiss

    private let options: [AudiobookSleepTimerMode] = [
        .off,
        .minutes(5),
        .minutes(15),
        .minutes(30),
        .minutes(45),
        .minutes(60),
        .endOfChapter
    ]

    var body: some View {
        VStack(spacing: 0) {
            sheetTopBar(
                title: "Sleep Timer",
                symbol: "moon.zzz",
                detail: player.sleepMode == .off ? "Fades out gently when time ends" : "Active · \(player.sleepMode.label)"
            ) { dismiss() }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options, id: \.self) { mode in
                        let isSelected = player.sleepMode == mode
                        let isDisabled = mode == .endOfChapter && player.currentChapter == nil
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.setSleepTimer(mode)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: mode == .off ? "moon" : (mode == .endOfChapter ? "text.book.closed" : "timer"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(isSelected ? LineupStyle.highlight : LineupPresentationStyle.secondary)
                                    .frame(width: 24)
                                Text(mode.label)
                                    .font(.inter(15.5, isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? .white : LineupPresentationStyle.text)
                                Spacer()
                                if isSelected {
                                    if let badge = player.sleepBadgeText {
                                        Text(badge)
                                            .font(.interDigits(13, .bold))
                                            .foregroundStyle(LineupStyle.highlight)
                                    }
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(LineupStyle.highlight)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .background(isSelected ? LineupPresentationStyle.selection(LineupStyle.highlight) : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(MobileCardButtonStyle())
                        .disabled(isDisabled)
                        .opacity(isDisabled ? 0.38 : 1)

                        if mode != options.last {
                            Rectangle()
                                .fill(LineupPresentationStyle.divider)
                                .frame(height: 1)
                                .padding(.leading, 52)
                        }
                    }
                }
                .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
    }
}

// MARK: - Bookmarks Sheet (Lineup-native)

private struct MobileAudiobookBookmarksSheet: View {
    let player: MobileAudiobookPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            sheetTopBar(
                title: "Bookmarks",
                symbol: "bookmark",
                detail: player.bookmarks.isEmpty ? "Save favorite passages or spots" : "\(player.bookmarks.count) saved"
            ) { dismiss() }

            ScrollView {
                VStack(spacing: 16) {
                    // Add Bookmark composer card
                    HStack(spacing: 10) {
                        TextField(text: $note, prompt: Text("Optional note…").foregroundStyle(LineupPresentationStyle.secondary)) {
                            Text("Bookmark note")
                        }
                        .font(.inter(15))
                        .foregroundStyle(LineupPresentationStyle.text)
                        .submitLabel(.done)
                        .onSubmit { saveCurrentBookmark() }
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(LineupPresentationStyle.row, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            saveCurrentBookmark()
                        } label: {
                            Label(SiloAudiobookTimeline.formatClock(player.currentTime), systemImage: "bookmark.fill")
                                .font(.interDigits(13, .bold))
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                        }
                        .buttonStyle(MobileLibraryDetailButtonStyle(selected: true))
                    }
                    .padding(12)
                    .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    if player.bookmarks.isEmpty {
                        Text("No bookmarks saved for this audiobook yet.")
                            .font(.inter(14.5))
                            .foregroundStyle(LineupPresentationStyle.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(player.bookmarks) { bookmark in
                                HStack(spacing: 12) {
                                    Button {
                                        player.jumpToBookmark(bookmark)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(SiloAudiobookTimeline.formatClock(bookmark.positionSeconds))
                                                .font(.interDigits(13, .bold))
                                                .foregroundStyle(LineupStyle.highlight)
                                                .frame(minWidth: 54, alignment: .leading)

                                            VStack(alignment: .leading, spacing: 3) {
                                                if !bookmark.note.isEmpty {
                                                    Text(bookmark.note)
                                                        .font(.inter(15, .semibold))
                                                        .foregroundStyle(.white)
                                                }
                                                if let chapter = bookmark.chapterTitle, !chapter.isEmpty {
                                                    Text(chapter)
                                                        .font(.inter(13, .medium))
                                                        .foregroundStyle(LineupPresentationStyle.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(MobileCardButtonStyle())

                                    Button(role: .destructive) {
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            player.deleteBookmark(bookmark)
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(LineupPresentationStyle.secondary)
                                            .frame(width: 34, height: 34)
                                            .background(LineupPresentationStyle.row, in: Circle())
                                    }
                                    .buttonStyle(MobileCardButtonStyle())
                                    .accessibilityLabel("Delete Bookmark")
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                                if bookmark.id != player.bookmarks.last?.id {
                                    Rectangle()
                                        .fill(LineupPresentationStyle.divider)
                                        .frame(height: 1)
                                        .padding(.leading, 16)
                                }
                            }
                        }
                        .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
        }
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
    }

    private func saveCurrentBookmark() {
        player.addBookmark(note: note)
        note = ""
    }
}

private func sheetTopBar(title: String, symbol: String, detail: String?, close: @escaping () -> Void) -> some View {
    HStack(alignment: .center, spacing: 12) {
        LineupPresentationHeading(title: title, symbol: symbol, detail: detail, compact: true)
        Button("Done", action: close)
            .font(.inter(15, .bold))
            .foregroundStyle(LineupStyle.highlight)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(LineupPresentationStyle.row, in: Capsule())
            .buttonStyle(MobileCardButtonStyle())
    }
    .padding(.horizontal, 16)
    .padding(.top, 18)
    .padding(.bottom, 14)
}
