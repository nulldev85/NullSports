#if os(tvOS)
import SwiftUI

/// Dedicated living-room Audiobook Detail screen for Silo audiobooks on Apple TV.
/// Features square artwork with blurred ambient backdrop, Play/Resume, Start Over,
/// Favorite/Finished/Watchlist actions, focusable Chapters list, Other Narrations,
/// and related book rails — launching directly into `TVAudiobookPlayerView`.
struct TVAudiobookDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.mediaStreamScope) private var pageScope

    private var audiobookPlayer: TVAudiobookPlayer { .shared }
    let item: MediaItem

    @State private var detail: SiloAudiobookDetail?
    @State private var loading = true
    @State private var error: String?
    @State private var backdropImage: UIImage?
    @State private var pushedBook: MediaItem?
    @State private var isFavorite = false
    @State private var inWatchlist = false
    @State private var isPlayed = false
    @State private var savingState = false
    @State private var showingPlayer = false

    private var serverContext: (profile: MediaServerProfile, client: SiloClient)? {
        if let direct = media.siloServer(of: item) { return direct }
        if let scope = pageScope,
           let profile = media.profiles.first(where: { $0.id == scope }),
           let client = media.siloClient(for: profile) {
            return (profile, client)
        }
        if let firstSilo = media.profiles.first(where: { $0.brand == .silo }),
           let client = media.siloClient(for: firstSilo) {
            return (firstSilo, client)
        }
        return nil
    }

    private var isCurrentActiveBook: Bool {
        audiobookPlayer.book?.contentID == item.id
    }

    private var effectiveResumeSeconds: Double {
        if isCurrentActiveBook { return audiobookPlayer.currentTime }
        let serverPos = detail?.resumePositionSeconds ?? 0
        if let profileID = serverContext?.profile.id {
            return SiloLocalAudiobookProgressStore.shared.resolvedResumePosition(
                profileID: profileID,
                contentID: item.id,
                serverPosition: serverPos,
                serverCompleted: detail?.isPlayed ?? false
            )
        }
        return serverPos
    }

    private var effectiveTotalDuration: Double {
        if let d = detail?.totalDurationSeconds, d > 0 { return d }
        if let ticks = item.runTimeTicks, ticks > 0 { return Double(ticks) / 10_000_000 }
        return 0
    }

    private var effectiveProgress: Double {
        guard effectiveTotalDuration > 0 else { return 0 }
        if isPlayed && effectiveResumeSeconds <= 0 { return 1 }
        return min(1, max(0, effectiveResumeSeconds / effectiveTotalDuration))
    }

    private var coverURL: URL? {
        detail?.posterURL ?? item.posterURL.flatMap(URL.init(string:))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                heroSection

                if let error {
                    VStack(spacing: 18) {
                        Text(error).font(.inter(24)).foregroundStyle(Color.white.opacity(0.8))
                        TVServerLibraryChip(title: "Try Again", symbol: "arrow.clockwise", chosen: false) {
                            Task { await loadDetail() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(36)
                }

                if let synopsis = detail?.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !synopsis.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("About this Audiobook").font(.inter(30, .bold)).foregroundStyle(.white)
                        Text(synopsis)
                            .font(.inter(24))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .lineSpacing(7)
                            .frame(maxWidth: 1200, alignment: .leading)
                    }
                    .padding(.horizontal, 80)
                }

                if let detail, !detail.chapters.isEmpty {
                    chaptersSection(detail)
                }

                if let narrations = detail?.otherNarrations, !narrations.isEmpty {
                    otherNarrationsSection(narrations)
                }

                if let series = detail?.series, series.entries.count > 1 {
                    relatedRail(title: "In \(series.name)", books: series.entries, showSeriesIndex: true)
                }

                if let also = detail?.alsoByAuthor, !also.isEmpty {
                    let heading = detail?.authors.first.map { "Also by \($0.name)" } ?? "Also by Author"
                    relatedRail(title: heading, books: also, showSeriesIndex: false)
                }

                if let similar = detail?.similar, !similar.isEmpty {
                    relatedRail(title: "More Like This", books: similar, showSeriesIndex: false)
                }
            }
            .padding(.bottom, 100)
        }
        .background {
            ZStack {
                LineupStyle.background
                if let backdropImage {
                    Image(uiImage: backdropImage)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 85, opaque: true)
                        .saturation(1.25)
                        .opacity(0.32)
                }
                LinearGradient(
                    colors: [LineupStyle.background.opacity(0.25), LineupStyle.background.opacity(0.88), LineupStyle.background],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .ignoresSafeArea()
        }
        .navigationDestination(item: $pushedBook) { next in
            TVAudiobookDetailView(item: next)
                .environment(\.mediaStreamScope, serverContext?.profile.id ?? pageScope)
        }
        .lineupFullScreenCover(isPresented: $showingPlayer) {
            TVAudiobookPlayerView()
        }
        .task(id: item.libraryKey) {
            await loadDetail()
        }
        .task(id: coverURL) {
            guard let url = coverURL else { backdropImage = nil; return }
            backdropImage = await LineupArt.load(url, pixels: 600)
        }
    }

    // MARK: - Living-Room Hero

    private var heroSection: some View {
        HStack(alignment: .center, spacing: 64) {
            ZStack {
                if let backdropImage {
                    Image(uiImage: backdropImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                    Image(systemName: "headphones")
                        .font(.system(size: 72, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.35))
                }
            }
            .frame(width: 420, height: 420)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.6), radius: 36, y: 18)

            VStack(alignment: .leading, spacing: 18) {
                if let series = detail?.series, !series.name.isEmpty {
                    let num = series.entries.first(where: { $0.contentID == item.id })?.seriesIndex
                    Text(num.map { "\(series.name) · Book \($0)" } ?? series.name)
                        .font(.inter(18, .bold))
                        .foregroundStyle(LineupStyle.highlight)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .background(LineupStyle.highlight.opacity(0.16), in: Capsule())
                }

                Text(detail?.title ?? item.name)
                    .font(.inter(50, .black))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                if let detail, !detail.authorLine.isEmpty {
                    Text(detail.authorLine)
                        .font(.inter(28, .bold))
                        .foregroundStyle(Color.white.opacity(0.86))
                }

                if let detail, !detail.narratorLine.isEmpty {
                    Text("Narrated by \(detail.narratorLine)")
                        .font(.inter(22, .medium))
                        .foregroundStyle(Color.white.opacity(0.60))
                }

                HStack(spacing: 12) {
                    if effectiveTotalDuration >= 60 {
                        metaPill(SiloAudiobookTimeline.formatDuration(effectiveTotalDuration))
                    }
                    if let year = detail?.year ?? item.productionYear {
                        metaPill(String(year))
                    }
                    if let summary = detail?.formatSummary {
                        metaPill(summary)
                    }
                }

                if effectiveProgress > 0 && effectiveProgress < 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(Int((effectiveProgress * 100).rounded()))% listened · \(SiloAudiobookTimeline.formatDuration(max(0, effectiveTotalDuration - effectiveResumeSeconds))) left")
                            .font(.interDigits(19, .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.14))
                                Capsule().fill(LineupStyle.highlight)
                                    .frame(width: max(10, geo.size.width * effectiveProgress))
                            }
                        }
                        .frame(width: 420, height: 6)
                    }
                    .padding(.top, 4)
                }

                HStack(spacing: 18) {
                    if loading && detail == nil {
                        ProgressView().padding(.horizontal, 24)
                    } else {
                        TVServerLibraryChip(
                            title: isCurrentActiveBook && audiobookPlayer.isPlaying ? "Now Playing" : (effectiveResumeSeconds > 15 ? "Resume" : "Listen"),
                            symbol: isCurrentActiveBook && audiobookPlayer.isPlaying ? "waveform" : "play.fill",
                            chosen: true
                        ) {
                            startListening(startAt: nil)
                        }

                        if effectiveResumeSeconds > 15 {
                            TVServerLibraryChip(title: "Start Over", symbol: "arrow.counterclockwise", chosen: false) {
                                startListening(startAt: 0)
                            }
                        }

                        TVServerLibraryChip(
                            title: isFavorite ? "Favorited" : "Favorite",
                            symbol: isFavorite ? "heart.fill" : "heart",
                            chosen: isFavorite
                        ) {
                            Task { await toggleFavorite() }
                        }

                        TVServerLibraryChip(
                            title: isPlayed ? "Finished" : "Mark Finished",
                            symbol: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                            chosen: isPlayed
                        ) {
                            Task { await togglePlayed() }
                        }

                        TVServerLibraryChip(
                            title: inWatchlist ? "In Watchlist" : "Watchlist",
                            symbol: inWatchlist ? "bookmark.fill" : "bookmark",
                            chosen: inWatchlist
                        ) {
                            Task { await toggleWatchlist() }
                        }
                    }
                }
                .disabled(savingState)
                .padding(.top, 10)
                .lineupFocusRegion()
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 56)
    }

    private func metaPill(_ text: String) -> some View {
        Text(text)
            .font(.inter(19, .semibold))
            .foregroundStyle(Color.white.opacity(0.80))
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(Color.white.opacity(0.09), in: Capsule())
    }

    // MARK: - Chapters & Related Rails

    private func chaptersSection(_ detail: SiloAudiobookDetail) -> some View {
        let activeChapter = SiloAudiobookTimeline.chapter(in: detail.chapters, at: effectiveResumeSeconds)
        return VStack(alignment: .leading, spacing: 18) {
            Text("Chapters (\(detail.chapters.count))")
                .font(.inter(30, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 80)

            LazyVStack(spacing: 12) {
                ForEach(detail.chapters) { chapter in
                    let isCurrent = activeChapter?.id == chapter.id && (effectiveResumeSeconds > 0 || isCurrentActiveBook)
                    TVSelectable(scale: 1.015, fillRadius: 18, action: { startListening(startAt: chapter.startSeconds) }) {
                        HStack(spacing: 20) {
                            Text("\(chapter.index + 1)")
                                .font(.interDigits(20, .bold))
                                .foregroundStyle(isCurrent ? LineupStyle.highlight : Color.white.opacity(0.5))
                                .frame(width: 44)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.title)
                                    .font(.inter(24, isCurrent ? .bold : .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("Starts at \(SiloAudiobookTimeline.formatClock(chapter.startSeconds))")
                                    .font(.interDigits(18, .medium))
                                    .foregroundStyle(Color.white.opacity(0.55))
                            }
                            Spacer()
                            Text(SiloAudiobookTimeline.formatClock(chapter.durationSeconds))
                                .font(.interDigits(20, .semibold))
                                .foregroundStyle(isCurrent ? LineupStyle.highlight : Color.white.opacity(0.62))
                        }
                        .padding(.horizontal, 28).padding(.vertical, 20)
                        .background(
                            isCurrent ? LineupStyle.highlight.opacity(0.16) : Color.white.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(isCurrent ? LineupStyle.highlight.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
            .padding(.horizontal, 80)
            .lineupFocusRegion()
        }
    }

    private func otherNarrationsSection(_ narrations: [SiloAudiobookNarration]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Other Narrations")
                .font(.inter(30, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(narrations) { alt in
                        TVServerLibraryChip(
                            title: alt.narrators.isEmpty ? alt.title : alt.narrators.joined(separator: ", "),
                            symbol: "mic.fill",
                            detail: alt.year.map(String.init),
                            chosen: false
                        ) {
                            pushedBook = MediaItem(
                                id: alt.contentID, name: alt.title, type: "Audiobook", overview: nil,
                                productionYear: alt.year, primaryImageAspectRatio: 1.0, childCount: nil,
                                serverID: serverContext?.profile.id ?? item.serverID
                            )
                        }
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 12)
            }
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    private func relatedRail(title: String, books: [SiloAudiobookRelatedBook], showSeriesIndex: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title)
                .font(.inter(30, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(books) { entry in
                        let isSelf = entry.contentID == item.id
                        let mediaItem = entry.mediaItem(serverID: serverContext?.profile.id ?? item.serverID)
                        TVSelectable(drawsFocusChrome: false, action: {
                            guard !isSelf else { return }
                            pushedBook = mediaItem
                        }) {
                            MediaItemCard(item: mediaItem, shape: .square)
                                .overlay(alignment: .topLeading) {
                                    if showSeriesIndex, let idx = entry.seriesIndex {
                                        Text("#\(idx)")
                                            .font(.interDigits(16, .heavy))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 12).padding(.vertical, 5)
                                            .background(Color.black.opacity(0.78), in: Capsule())
                                            .padding(12)
                                    }
                                }
                        }
                        .frame(width: 240)
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    // MARK: - Actions

    private func startListening(startAt: Double?) {
        guard let detail, let ctx = serverContext else { return }
        audiobookPlayer.play(book: detail, client: ctx.client, profileID: ctx.profile.id, startAt: startAt, openPlayer: true)
        showingPlayer = true
    }

    private func loadDetail() async {
        guard let ctx = serverContext else {
            error = "Connect your Silo server to load this audiobook."
            loading = false
            return
        }
        loading = true
        error = nil
        do {
            let loaded = try await ctx.client.audiobookDetail(itemID: item.id)
            guard !Task.isCancelled else { return }
            detail = loaded
            isFavorite = loaded.isFavorite
            inWatchlist = loaded.inWatchlist
            isPlayed = loaded.isPlayed
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func toggleFavorite() async {
        guard let ctx = serverContext else { return }
        savingState = true; defer { savingState = false }
        let next = !isFavorite
        if (try? await ctx.client.setFavorite(userID: ctx.profile.userID, itemID: item.id, isFavorite: next)) != nil {
            isFavorite = next
        }
    }

    private func toggleWatchlist() async {
        guard let ctx = serverContext else { return }
        savingState = true; defer { savingState = false }
        let next = !inWatchlist
        if (try? await ctx.client.siloSetWatchlist(itemID: item.id, on: next)) != nil {
            inWatchlist = next
        }
    }

    private func togglePlayed() async {
        guard let ctx = serverContext else { return }
        savingState = true; defer { savingState = false }
        let next = !isPlayed
        if (try? await ctx.client.setPlayed(userID: ctx.profile.userID, itemID: item.id, isPlayed: next)) != nil {
            isPlayed = next
            SiloLocalAudiobookProgressStore.shared.markCompleted(profileID: ctx.profile.id, contentID: item.id, completed: next)
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: item.id)
        }
    }
}
#endif
