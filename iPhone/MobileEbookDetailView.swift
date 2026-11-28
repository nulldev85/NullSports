#if os(iOS)
import SwiftUI

/// Dedicated "app inside an app" eBook Detail screen for Silo eBooks.
/// Matches Lineup's obsidian glass aesthetic & `MobileAudiobookDetailView`,
/// showing crisp 2:3 book cover art, ambient blurred backdrop, authors,
/// series info, format badge, reading progress, saved bookmarks/highlights,
/// companion audiobook link, and launches straight into the full-screen Reader.
struct MobileEbookDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.mediaStreamScope) private var pageScope

    let item: MediaItem

    @State private var detail: SiloEbookDetail?
    @State private var annotations: [SiloEbookAnnotation] = []
    @State private var loading = true
    @State private var error: String?
    @State private var expandedSynopsis = false
    @State private var isFavorite = false
    @State private var inWatchlist = false
    @State private var isPlayed = false
    @State private var savingState = false

    @State private var readerLaunch: ReaderLaunch?
    @State private var pushedBook: MediaItem?
    @State private var pushedAudiobook: MediaItem?

    private struct ReaderLaunch: Identifiable {
        let id = UUID()
        let detail: SiloEbookDetail
        let file: SiloEbookFile
        let profile: MediaServerProfile
        let client: SiloClient
        let initialLocation: String?
    }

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

    private var resolvedProgress: SiloEbookProgress? {
        guard let profileID = serverContext?.profile.id else { return detail?.progress }
        return SiloLocalEbookProgressStore.shared.resolvedProgress(
            profileID: profileID,
            contentID: item.id,
            server: detail?.progress
        )
    }

    private var effectiveProgress: Double {
        if let p = resolvedProgress { return p.clampedProgress }
        if isPlayed { return 1 }
        return (item.userData?.playedPercentage ?? 0) / 100.0
    }

    private var coverURL: URL? {
        detail?.posterURL ?? item.posterURL.flatMap(URL.init(string:))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heroHeader

                VStack(alignment: .leading, spacing: 24) {
                    actionCluster

                    if let error {
                        errorCard(error)
                    }

                    if let synopsis = detail?.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !synopsis.isEmpty {
                        synopsisSection(synopsis)
                    }

                    if !annotations.isEmpty {
                        annotationsPreviewSection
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
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 140)
            }
        }
        .scrollIndicators(.hidden)
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushedBook) { next in
            MobileEbookDetailView(item: next)
        }
        .navigationDestination(item: $pushedAudiobook) { audio in
            MobileAudiobookDetailView(item: audio)
        }
        .fullScreenCover(item: $readerLaunch, onDismiss: {
            Task { await refreshAnnotationsAndDetail() }
        }) { launch in
            MobileEbookReaderView(
                detail: launch.detail,
                file: launch.file,
                profile: launch.profile,
                client: launch.client,
                initialLocation: launch.initialLocation
            )
        }
        .task(id: item.id) {
            await refreshAnnotationsAndDetail()
        }
    }

    // MARK: - Ambient Book Cover Hero Header

    private var heroHeader: some View {
        ZStack(alignment: .bottom) {
            // Full-bleed blurred ambient cover wash constrained via Color.clear.overlay
            Color.clear
                .overlay {
                    if let coverURL {
                        AsyncImage(url: coverURL) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .blur(radius: 44)
                                    .saturation(1.35)
                                    .opacity(0.45)
                            }
                        }
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.28), location: 0),
                            .init(color: LineupPresentationStyle.ground.opacity(0.76), location: 0.68),
                            .init(color: LineupPresentationStyle.ground, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            VStack(spacing: 16) {
                // Crisp 2:3 book cover with elevation & specular border
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(LineupPanelStyle.fill)
                    if let coverURL {
                        Color.clear
                            .overlay {
                                AsyncImage(url: coverURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFill()
                                    default:
                                        Image(systemName: "book.closed.fill")
                                            .font(.system(size: 40, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.35))
                                    }
                                }
                            }
                            .clipped()
                    } else {
                        Image(systemName: "book.closed.fill")
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
                .frame(width: 156, height: 234)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 24, y: 12)

                VStack(spacing: 6) {
                    if let series = detail?.series {
                        Text(series.name.uppercased())
                            .font(.inter(10.5, .heavy)).tracking(1.1)
                            .foregroundStyle(LineupStyle.highlight)
                            .lineLimit(1)
                    }

                    Text(detail?.title ?? item.name)
                        .font(.inter(24, .heavy))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)

                    if let authorLine = detail?.authorLine, !authorLine.isEmpty {
                        Text(authorLine)
                            .font(.inter(14.5, .semibold))
                            .foregroundStyle(.white.opacity(0.76))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }

                    // Facts strip: Year · Format · Size · Publisher
                    let facts = buildFacts()
                    if !facts.isEmpty {
                        Text(facts.joined(separator: "  ·  "))
                            .font(.inter(12, .medium))
                            .foregroundStyle(.white.opacity(0.52))
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
    }

    private func buildFacts() -> [String] {
        var out: [String] = []
        if let year = detail?.year ?? item.productionYear { out.append(String(year)) }
        if let primary = detail?.primaryFile {
            out.append(primary.displayFormat)
            if let size = primary.formattedSize { out.append(size) }
        }
        if let pub = detail?.publisher, !pub.isEmpty { out.append(pub) }
        return out
    }

    // MARK: - Primary Read CTA & Utility Pills

    private var actionCluster: some View {
        VStack(spacing: 12) {
            let hasProgress = effectiveProgress > 0.005 && effectiveProgress < 0.995
            let canOpen = detail?.primaryFile != nil && serverContext != nil

            Button {
                openReader(fromBeginning: false)
            } label: {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if loading {
                            ProgressView().tint(LineupStyle.onHighlight)
                        } else {
                            Image(systemName: hasProgress ? "book.pages.fill" : "book.fill")
                                .font(.system(size: 16, weight: .bold))
                        }
                        Text(hasProgress
                             ? "Continue Reading · \(Int((effectiveProgress * 100).rounded()))%"
                             : (isPlayed ? "Read Again" : "Read Book"))
                            .font(.inter(16, .heavy))
                    }
                    .foregroundStyle(LineupStyle.onHighlight)

                    if hasProgress {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.black.opacity(0.24))
                                Capsule()
                                    .fill(LineupStyle.onHighlight.opacity(0.92))
                                    .frame(width: max(6, geo.size.width * effectiveProgress))
                            }
                        }
                        .frame(height: 4)
                        .padding(.horizontal, 12)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, hasProgress ? 13 : 15)
                .background(LineupStyle.highlight, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: LineupStyle.highlight.opacity(0.32), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .opacity(canOpen ? 1 : 0.50)

            // Secondary glass action row
            HStack(spacing: 8) {
                if effectiveProgress > 0.01 {
                    pillAction(symbol: "arrow.counterclockwise", title: "Start Over") {
                        openReader(fromBeginning: true)
                    }
                }

                pillAction(symbol: isFavorite ? "heart.fill" : "heart",
                           title: isFavorite ? "Favorited" : "Favorite",
                           active: isFavorite) {
                    toggleFavorite()
                }

                pillAction(symbol: inWatchlist ? "bookmark.fill" : "bookmark",
                           title: inWatchlist ? "Saved" : "Watchlist",
                           active: inWatchlist) {
                    toggleWatchlist()
                }

                if let audioID = detail?.companionAudiobookID {
                    pillAction(symbol: "headphones", title: "Audio", active: false) {
                        pushedAudiobook = MediaItem(
                            id: audioID,
                            name: detail?.title ?? item.name,
                            type: "Audiobook",
                            overview: detail?.overview,
                            productionYear: detail?.year,
                            primaryImageAspectRatio: 1.0,
                            childCount: nil,
                            posterURL: coverURL?.absoluteString,
                            serverID: serverContext?.profile.id
                        )
                    }
                }
            }
        }
    }

    private func pillAction(symbol: String, title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(active ? LineupStyle.highlight : .white.opacity(0.88))
                Text(title)
                    .font(.inter(10.5, .bold))
                    .foregroundStyle(active ? .white : .white.opacity(0.68))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(active ? LineupStyle.highlight.opacity(0.18) : LineupPanelStyle.fill,
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(active ? LineupStyle.highlight.opacity(0.45) : Color.white.opacity(0.09), lineWidth: 0.85)
            )
        }
        .buttonStyle(.plain)
        .disabled(savingState)
    }

    // MARK: - Synopsis, Annotations & Related Rails

    private func synopsisSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("ABOUT THIS BOOK")
            Text(text)
                .font(.inter(14.5, .regular))
                .foregroundStyle(.white.opacity(0.82))
                .lineSpacing(4)
                .lineLimit(expandedSynopsis ? nil : 4)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { expandedSynopsis.toggle() }
                }
            if text.count > 180 {
                Button(expandedSynopsis ? "Show Less" : "Read More") {
                    withAnimation(.easeInOut(duration: 0.2)) { expandedSynopsis.toggle() }
                }
                .font(.inter(12.5, .bold))
                .foregroundStyle(LineupStyle.highlight)
            }
        }
    }

    private var annotationsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("BOOKMARKS & HIGHLIGHTS (\(annotations.count))")
            VStack(spacing: 8) {
                ForEach(annotations.prefix(4)) { ann in
                    Button {
                        openReader(atLocation: ann.location)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            if ann.kind == .bookmark {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(LineupStyle.highlight)
                                    .padding(.top, 2)
                            } else {
                                RoundedRectangle(cornerRadius: 2.5)
                                    .fill(ann.highlightColor.swiftUIColor)
                                    .frame(width: 4)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                if let ch = ann.chapterTitle, !ch.isEmpty {
                                    Text(ch.uppercased())
                                        .font(.inter(9.5, .heavy)).tracking(0.6)
                                        .foregroundStyle(.white.opacity(0.50))
                                }
                                Text(ann.selectedText.isEmpty ? "Saved Bookmark" : "“\(ann.selectedText)”")
                                    .font(.inter(13.5, .medium))
                                    .foregroundStyle(.white.opacity(0.90))
                                    .lineLimit(2)
                                if !ann.note.isEmpty {
                                    Text(ann.note)
                                        .font(.inter(12, .semibold))
                                        .foregroundStyle(ann.highlightColor.swiftUIColor)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.32))
                                .padding(.top, 4)
                        }
                        .padding(12)
                        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func relatedRail(title: String, books: [SiloAudiobookRelatedBook], showSeriesIndex: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            sectionTitle(title.uppercased())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(books) { entry in
                        let isCurrent = entry.contentID == item.id
                        Button {
                            guard !isCurrent else { return }
                            pushedBook = MediaItem(
                                id: entry.contentID,
                                name: entry.title,
                                type: "Ebook",
                                overview: nil,
                                productionYear: entry.year,
                                primaryImageAspectRatio: 2 / 3,
                                childCount: nil,
                                indexNumber: entry.seriesIndex,
                                posterURL: entry.posterURL?.absoluteString,
                                serverID: serverContext?.profile.id
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(LineupPanelStyle.fill)
                                    if let url = entry.posterURL {
                                        Color.clear
                                            .overlay {
                                                AsyncImage(url: url) { phase in
                                                    if case .success(let image) = phase {
                                                        image.resizable().scaledToFill()
                                                    } else {
                                                        Image(systemName: "book.closed.fill")
                                                            .foregroundStyle(.white.opacity(0.28))
                                                    }
                                                }
                                            }
                                            .clipped()
                                    } else {
                                        Image(systemName: "book.closed.fill")
                                            .foregroundStyle(.white.opacity(0.28))
                                    }
                                    if showSeriesIndex, let num = entry.seriesIndex {
                                        Text("#\(num)")
                                            .font(.interDigits(10, .heavy))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(Color.black.opacity(0.68), in: Capsule())
                                            .padding(6)
                                    }
                                }
                                .frame(width: 104, height: 156)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isCurrent ? LineupStyle.highlight : Color.white.opacity(0.12),
                                                      lineWidth: isCurrent ? 2 : 0.8)
                                )

                                Text(entry.title)
                                    .font(.inter(12, isCurrent ? .bold : .semibold))
                                    .foregroundStyle(isCurrent ? LineupStyle.highlight : .white.opacity(0.90))
                                    .lineLimit(2)
                                    .frame(width: 104, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
            Text(message)
                .font(.inter(13, .medium))
                .foregroundStyle(.white.opacity(0.84))
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.inter(11, .heavy)).tracking(0.9)
            .foregroundStyle(.white.opacity(0.50))
    }

    // MARK: - Data Loading & Actions

    private func refreshAnnotationsAndDetail() async {
        guard let ctx = serverContext else {
            loading = false
            error = "Silo server is not connected."
            return
        }
        loading = detail == nil
        error = nil
        do {
            async let detailTask = ctx.client.ebookDetail(itemID: item.id)
            async let annTask: [SiloEbookAnnotation] = (try? await ctx.client.ebookAnnotations(contentID: item.id)) ?? []
            let fetched = try await detailTask
            detail = fetched
            annotations = await annTask
            isFavorite = fetched.isFavorite
            inWatchlist = fetched.inWatchlist
            isPlayed = fetched.isPlayed
            loading = false
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func openReader(fromBeginning: Bool = false, atLocation: String? = nil) {
        guard let detail, let file = detail.primaryFile, let ctx = serverContext else { return }
        let startLoc = fromBeginning ? (file.isPDF ? "pdf:0" : "ch:0:0.0000") : atLocation
        readerLaunch = ReaderLaunch(
            detail: detail,
            file: file,
            profile: ctx.profile,
            client: ctx.client,
            initialLocation: startLoc
        )
    }

    private func toggleFavorite() {
        guard let ctx = serverContext else { return }
        let next = !isFavorite
        isFavorite = next
        savingState = true
        Task {
            defer { savingState = false }
            do {
                try await ctx.client.setFavorite(userID: "", itemID: item.id, isFavorite: next)
            } catch {
                isFavorite = !next
            }
        }
    }

    private func toggleWatchlist() {
        guard let ctx = serverContext else { return }
        let next = !inWatchlist
        inWatchlist = next
        savingState = true
        Task {
            defer { savingState = false }
            do {
                try await ctx.client.siloSetWatchlist(itemID: item.id, on: next)
            } catch {
                inWatchlist = !next
            }
        }
    }
}
#endif
