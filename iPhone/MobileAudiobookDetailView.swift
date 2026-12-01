import SwiftUI

/// Dedicated "app inside an app" Audiobook Detail screen for Silo audiobooks.
/// Opens instead of the video detail/stream-results screen, showing square cover
/// art, ambient blurred backdrop, author/narrator/series info, synopsis, chapters,
/// other narrations, and related audiobooks — launching straight into the full-screen
/// Audiobook Player on Play or chapter tap.
struct MobileAudiobookDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(MobileAudiobookPlayer.self) private var injectedAudiobookPlayer: MobileAudiobookPlayer?
    @Environment(MobileSiloDownloadManager.self) private var injectedDownloads: MobileSiloDownloadManager?
    @Environment(\.mediaStreamScope) private var pageScope

    private var audiobookPlayer: MobileAudiobookPlayer { injectedAudiobookPlayer ?? .shared }
    private var siloDownloads: MobileSiloDownloadManager { injectedDownloads ?? .shared }

    let item: MediaItem

    @State private var detail: SiloAudiobookDetail?
    @State private var loading = true
    @State private var error: String?
    @State private var expandedSynopsis = false
    @State private var showAllChapters = false
    @State private var backdropImage: UIImage?
    @State private var pushedBook: MediaItem?
    @State private var isFavorite = false
    @State private var inWatchlist = false
    @State private var isPlayed = false
    @State private var savingState = false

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
            VStack(alignment: .leading, spacing: 0) {
                heroHeader

                VStack(alignment: .leading, spacing: 26) {
                    actionCluster

                    if let error {
                        errorCard(error)
                    }

                    if let synopsis = detail?.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !synopsis.isEmpty {
                        synopsisSection(synopsis)
                    }

                    if let narrations = detail?.otherNarrations, !narrations.isEmpty {
                        otherNarrationsSection(narrations)
                    }

                    if let detail, !detail.chapters.isEmpty {
                        chaptersSection(detail)
                    }

                    if let series = detail?.series, series.entries.count > 1 {
                        relatedRail(title: "In \(series.name)", books: series.entries, showSeriesIndex: true)
                    }

                    if let also = detail?.alsoByAuthor, !also.isEmpty {
                        let authorHeading = detail?.authors.first.map { "Also by \($0.name)" } ?? "Also by Author"
                        relatedRail(title: authorHeading, books: also, showSeriesIndex: false)
                    }

                    if let similar = detail?.similar, !similar.isEmpty {
                        relatedRail(title: "More Like This", books: similar, showSeriesIndex: false)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 150)
            }
        }
        .scrollIndicators(.hidden)
        // In the Library tab, the colour of this book's cover, for this
        // page and every page opened from it.
        .mobileLibraryGround()
        .mobileLibraryTint(from: coverURL, title: item.libraryKey)
        .modifier(FullBleedHeader())
        .navigationDestination(item: $pushedBook) { next in
            MobileAudiobookDetailView(item: next)
                .environment(\.mediaStreamScope, serverContext?.profile.id ?? pageScope)
        }
        .task(id: item.libraryKey) {
            await loadDetail()
        }
        .task(id: coverURL) {
            guard let url = coverURL else { backdropImage = nil; return }
            backdropImage = await LineupArt.load(url, pixels: 600)
        }
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        ZStack(alignment: .bottom) {
            // Ambient blurred cover backdrop
            GeometryReader { geo in
                ZStack {
                    if let backdropImage {
                        Image(uiImage: backdropImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 44, opaque: true)
                            .saturation(1.25)
                            .opacity(0.55)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.15, blue: 0.22), LineupStyle.background],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    // Into the page's colour, whatever it is at the moment.
                    MobileLibraryGroundColor().mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.35), location: 0.0),
                                .init(color: .black.opacity(0.68), location: 0.55),
                                .init(color: .black, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
            }
            .ignoresSafeArea(edges: .top)

            VStack(spacing: 18) {
                MobileAudiobookCoverImage(url: coverURL, pixels: 960)
                    .frame(width: 274, height: 274)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.55), radius: 28, y: 14)

                VStack(spacing: 6) {
                    if let series = detail?.series, !series.name.isEmpty {
                        let bookNum = series.entries.first(where: { $0.contentID == item.id })?.seriesIndex
                        Text(bookNum.map { "\(series.name) · Book \($0)" } ?? series.name)
                            .font(.inter(12.5, .bold))
                            .tracking(0.4)
                            .foregroundStyle(LineupStyle.highlight)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .background(LineupStyle.highlight.opacity(0.14), in: Capsule())
                    }

                    Text(detail?.title ?? item.name)
                        .font(.inter(24, .black))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 12)

                    if let detail, !detail.authorLine.isEmpty {
                        Text(detail.authorLine)
                            .font(.inter(15.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .multilineTextAlignment(.center)
                    }

                    if let detail, !detail.narratorLine.isEmpty {
                        Text("Narrated by \(detail.narratorLine)")
                            .font(.inter(13.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .multilineTextAlignment(.center)
                    }

                    metadataPills
                        .padding(.top, 4)
                }
            }
            .padding(.top, 98)
            .padding(.bottom, 8)
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var metadataPills: some View {
        let pills = buildMetadataPills()
        if !pills.isEmpty {
            HStack(spacing: 8) {
                ForEach(pills, id: \.self) { text in
                    Text(text)
                        .font(.inter(12, .semibold))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
        }
    }

    private func buildMetadataPills() -> [String] {
        var result: [String] = []
        if effectiveTotalDuration >= 60 {
            result.append(SiloAudiobookTimeline.formatDuration(effectiveTotalDuration))
        }
        if let year = detail?.year ?? item.productionYear {
            result.append(String(year))
        }
        if let summary = detail?.formatSummary {
            result.append(summary)
        }
        return Array(result.prefix(3))
    }

    // MARK: - Primary Play / Resume & Actions

    private var actionCluster: some View {
        VStack(spacing: 12) {
            if loading && detail == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(LineupPresentationStyle.text)
                    Text("Loading audiobook…")
                        .font(.inter(14, .semibold))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                }
                .padding(.horizontal, 18)
                .frame(height: 46)
                .background(LineupPresentationStyle.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(LineupPresentationStyle.border, lineWidth: 0.75)
                )
            } else {
                // Sleek centered action row matching MediaDetailScreen's compact controls.
                HStack(spacing: 8) {
                    Button {
                        startListening(startAt: nil)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: primaryButtonIcon)
                                .font(.system(size: 15, weight: .bold))
                            Text(primaryButtonTitle)
                                .font(.inter(15, .heavy))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                    }
                    .buttonStyle(MobileLibraryDetailButtonStyle(selected: true))
                    .disabled(detail == nil || (detail?.parts.isEmpty ?? true))

                    if effectiveResumeSeconds > 15 {
                        compactIconButton("arrow.counterclockwise", label: "Start Over") {
                            startListening(startAt: 0)
                        }
                    }

                    compactIconButton(
                        isFavorite ? "heart.fill" : "heart",
                        label: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        selected: isFavorite
                    ) {
                        Task { await toggleFavorite() }
                    }

                    compactIconButton(
                        isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                        label: isPlayed ? "Mark Unfinished" : "Mark Finished",
                        selected: isPlayed
                    ) {
                        Task { await togglePlayed() }
                    }

                    compactIconButton(
                        inWatchlist ? "bookmark.fill" : "bookmark",
                        label: inWatchlist ? "Remove from Watchlist" : "Add to Watchlist",
                        selected: inWatchlist
                    ) {
                        Task { await toggleWatchlist() }
                    }

                    if let ctx = serverContext,
                       let bookDetail = detail,
                       siloDownloads.canDownload(on: ctx.profile.id)
                           || siloDownloads.record(forAudiobook: bookDetail.contentID, profileID: ctx.profile.id) != nil {
                        MobileSiloDownloadButton(
                            record: siloDownloads.record(forAudiobook: bookDetail.contentID, profileID: ctx.profile.id),
                            capability: siloDownloads.capability(for: ctx.profile.id),
                            isAudioOnly: true,
                            onStartQuality: { _ in
                                Task {
                                    await siloDownloads.startAudiobookDownload(
                                        detail: bookDetail,
                                        profile: ctx.profile,
                                        client: ctx.client
                                    )
                                }
                            },
                            onPlayOffline: { rec in
                                audiobookPlayer.playDownloaded(rec, client: ctx.client, openPlayer: true)
                            },
                            client: ctx.client
                        )
                    }
                }
                .disabled(savingState)

                if let ctx = serverContext,
                   let rec = siloDownloads.record(forAudiobook: item.id, profileID: ctx.profile.id),
                   rec.isCompleted || rec.state.isActive {
                    HStack(spacing: 6) {
                        Image(systemName: rec.isCompleted ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(LineupStyle.highlight)
                        Text(rec.isCompleted ? "Downloaded · \(rec.statusSummary)" : rec.statusSummary)
                            .font(.inter(12, .semibold))
                            .foregroundStyle(LineupPresentationStyle.secondary)
                            .lineLimit(1)
                    }
                }

                if effectiveProgress > 0 && effectiveProgress < 1 {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Text("\(Int((effectiveProgress * 100).rounded()))% listened")
                                .font(.interDigits(12, .semibold))
                                .foregroundStyle(LineupPresentationStyle.text)
                            if let sub = primaryButtonSubtitle {
                                Text("·")
                                    .foregroundStyle(LineupPresentationStyle.secondary)
                                Text(sub)
                                    .font(.inter(12, .medium))
                                    .foregroundStyle(LineupPresentationStyle.secondary)
                                    .lineLimit(1)
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.10))
                                Capsule()
                                    .fill(LineupStyle.highlight)
                                    .frame(width: max(6, geo.size.width * effectiveProgress))
                            }
                        }
                        .frame(height: 3.5)
                        .frame(maxWidth: 240)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var primaryButtonIcon: String {
        if isCurrentActiveBook && audiobookPlayer.isPlaying { return "waveform" }
        return "play.fill"
    }

    private var primaryButtonTitle: String {
        if isCurrentActiveBook {
            return audiobookPlayer.isPlaying ? "Now Playing" : "Resume"
        }
        if effectiveResumeSeconds > 15 && !isPlayed { return "Resume" }
        if isPlayed { return "Listen Again" }
        return "Listen"
    }

    private var primaryButtonSubtitle: String? {
        if isCurrentActiveBook, let chapter = audiobookPlayer.currentChapter {
            return chapter.title
        }
        if effectiveResumeSeconds > 15, effectiveTotalDuration > effectiveResumeSeconds {
            return SiloAudiobookTimeline.formatRemaining(effectiveTotalDuration - effectiveResumeSeconds)
        }
        return nil
    }

    private func compactIconButton(_ symbol: String, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .frame(width: 46, height: 46)
        }
        .buttonStyle(MobileLibraryDetailButtonStyle(selected: selected))
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Synopsis

    private func synopsisSection(_ synopsis: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("About this Audiobook")
            Text(synopsis)
                .font(.inter(14.5))
                .foregroundStyle(Color.white.opacity(0.82))
                .lineSpacing(4)
                .lineLimit(expandedSynopsis ? nil : 4)
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.2)) { expandedSynopsis.toggle() }
                }
            if synopsis.count > 200 {
                Button(expandedSynopsis ? "Show Less" : "Read More") {
                    withAnimation(.easeOut(duration: 0.2)) { expandedSynopsis.toggle() }
                }
                .font(.inter(13.5, .bold))
                .foregroundStyle(LineupStyle.highlight)
            }
            if let publisher = detail?.publisher, !publisher.isEmpty {
                Text("Published by \(publisher)")
                    .font(.inter(12.5, .medium))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Other Narrations

    private func otherNarrationsSection(_ narrations: [SiloAudiobookNarration]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Other Narrations")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(narrations) { edition in
                        Button {
                            pushedBook = edition.mediaItem(serverID: serverContext?.profile.id ?? item.serverID)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(edition.narrators.isEmpty ? edition.title : edition.narrators.joined(separator: ", "))
                                    .font(.inter(14, .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let year = edition.year {
                                    Text(String(year))
                                        .font(.inter(12, .medium))
                                        .foregroundStyle(LineupPanelStyle.quiet)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Chapters

    private func chaptersSection(_ detail: SiloAudiobookDetail) -> some View {
        let all = detail.chapters
        let visible = showAllChapters ? all : Array(all.prefix(12))
        let activeChapter = SiloAudiobookTimeline.chapter(in: all, at: effectiveResumeSeconds)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Chapters (\(all.count))")
                Spacer()
                if all.count > 12 {
                    Button(showAllChapters ? "Show Less" : "Show All") {
                        withAnimation(.easeOut(duration: 0.2)) { showAllChapters.toggle() }
                    }
                    .font(.inter(13.5, .bold))
                    .foregroundStyle(LineupStyle.highlight)
                }
            }

            LazyVStack(spacing: 0) {
                ForEach(visible) { chapter in
                    let isCurrent = activeChapter?.id == chapter.id && (effectiveResumeSeconds > 0 || isCurrentActiveBook)
                    let isDone = chapter.endSeconds <= effectiveResumeSeconds && effectiveResumeSeconds > 0

                    Button {
                        startListening(startAt: chapter.startSeconds)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                if isCurrent {
                                    Image(systemName: isCurrentActiveBook && audiobookPlayer.isPlaying ? "waveform" : "play.fill")
                                        .font(.system(size: 12, weight: .bold))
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
                            .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(chapter.title)
                                    .font(.inter(14.5, isCurrent ? .bold : .medium))
                                    .foregroundStyle(isCurrent ? .white : LineupPresentationStyle.text.opacity(isDone ? 0.65 : 1))
                                    .lineLimit(2)
                                Text("Starts at \(SiloAudiobookTimeline.formatClock(chapter.startSeconds))")
                                    .font(.interDigits(11.5, .medium))
                                    .foregroundStyle(LineupPresentationStyle.secondary)
                            }

                            Spacer(minLength: 8)

                            Text(SiloAudiobookTimeline.formatClock(chapter.durationSeconds))
                                .font(.interDigits(12.5, .semibold))
                                .foregroundStyle(isCurrent ? LineupStyle.highlight : LineupPresentationStyle.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(isCurrent ? LineupPresentationStyle.selection(LineupStyle.highlight) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MobileCardButtonStyle())

                    if chapter.id != visible.last?.id {
                        Rectangle()
                            .fill(LineupPresentationStyle.divider)
                            .frame(height: 1)
                            .padding(.leading, 50)
                    }
                }
            }
            .lineupPresentationSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Related Rails

    private func relatedRail(title: String, books: [SiloAudiobookRelatedBook], showSeriesIndex: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(books) { entry in
                        let isSelf = entry.contentID == item.id
                        Button {
                            guard !isSelf else { return }
                            pushedBook = entry.mediaItem(serverID: serverContext?.profile.id ?? item.serverID)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                MobileAudiobookCoverImage(url: entry.posterURL, pixels: 320)
                                    .frame(width: 118, height: 118)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(isSelf ? LineupStyle.highlight : Color.white.opacity(0.10), lineWidth: isSelf ? 2 : 0.75)
                                    )
                                    .overlay(alignment: .topLeading) {
                                        if showSeriesIndex, let idx = entry.seriesIndex {
                                            Text("#\(idx)")
                                                .font(.interDigits(10.5, .heavy))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.black.opacity(0.75), in: Capsule())
                                                .padding(6)
                                        }
                                    }

                                Text(entry.title)
                                    .font(.inter(13, .semibold))
                                    .foregroundStyle(isSelf ? LineupStyle.highlight : Color.white.opacity(0.92))
                                    .lineLimit(2, reservesSpace: true)
                                    .frame(width: 118, alignment: .topLeading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.inter(18, .heavy))
            .foregroundStyle(.white)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.inter(14))
                .foregroundStyle(Color.white.opacity(0.8))
                .multilineTextAlignment(.center)
            Button("Try Again") { Task { await loadDetail() } }
                .lineupProminentButton()
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Actions

    private func startListening(startAt: Double?) {
        guard let detail, let ctx = serverContext else { return }
        audiobookPlayer.play(
            book: detail,
            client: ctx.client,
            profileID: ctx.profile.id,
            startAt: startAt,
            openPlayer: true
        )
    }

    private func loadDetail() async {
        guard let ctx = serverContext else {
            if let offline = siloDownloads.completedRecord(for: item),
               let savedDetail = offline.audiobookDetail {
                detail = savedDetail
                loading = false
                return
            }
            error = "Connect your Silo server to load this audiobook."
            loading = false
            return
        }
        loading = true
        error = nil
        if siloDownloads.capability(for: ctx.profile.id) == nil {
            Task { _ = await siloDownloads.refreshCapability(for: ctx.profile, client: ctx.client) }
        }
        do {
            let loaded = try await ctx.client.audiobookDetail(itemID: item.id)
            guard !Task.isCancelled else { return }
            detail = loaded
            isFavorite = loaded.isFavorite
            inWatchlist = loaded.inWatchlist
            isPlayed = loaded.isPlayed
        } catch {
            guard !Task.isCancelled else { return }
            if let offline = siloDownloads.record(forAudiobook: item.id, profileID: ctx.profile.id),
               let savedDetail = offline.audiobookDetail {
                detail = savedDetail
                self.error = nil
            } else {
                self.error = error.localizedDescription
            }
        }
        loading = false
    }

    private func toggleFavorite() async {
        guard let ctx = serverContext else { return }
        savingState = true
        defer { savingState = false }
        let next = !isFavorite
        do {
            try await ctx.client.setFavorite(userID: ctx.profile.userID, itemID: item.id, isFavorite: next)
            isFavorite = next
        } catch {}
    }

    private func toggleWatchlist() async {
        guard let ctx = serverContext else { return }
        savingState = true
        defer { savingState = false }
        let next = !inWatchlist
        do {
            try await ctx.client.siloSetWatchlist(itemID: item.id, on: next)
            inWatchlist = next
        } catch {}
    }

    private func togglePlayed() async {
        guard let ctx = serverContext else { return }
        savingState = true
        defer { savingState = false }
        let next = !isPlayed
        do {
            try await ctx.client.setPlayed(userID: ctx.profile.userID, itemID: item.id, isPlayed: next)
            isPlayed = next
            SiloLocalAudiobookProgressStore.shared.markCompleted(profileID: ctx.profile.id, contentID: item.id, completed: next)
            NotificationCenter.default.post(name: .lineupAudiobookProgressDidSync, object: item.id)
        } catch {}
    }
}
