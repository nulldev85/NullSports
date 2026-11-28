#if os(iOS)
import SwiftUI

/// Dedicated "app inside an app" eBook Detail screen for Silo eBooks.
/// Matches Lineup's `MobileAudiobookDetailView` and `MediaDetailScreen` visual craft:
/// full-bleed ambient blurred cover bleeding behind the translucent navigation bar,
/// crisp 2:3 book cover with specular border, compact centered action cluster,
/// delicate progress indicator, saved bookmarks/highlights, companion audiobook link,
/// and deduplicated related book rails.
struct MobileEbookDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.mediaStreamScope) private var pageScope

    let item: MediaItem

    @State private var detail: SiloEbookDetail?
    @State private var annotations: [SiloEbookAnnotation] = []
    @State private var backdropImage: UIImage?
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

    private var coverURL: URL? {
        detail?.posterURL ?? item.posterURL.flatMap(URL.init(string:))
    }

    private var resolvedProgress: SiloEbookProgress? {
        if let profileID = serverContext?.profile.id {
            return SiloLocalEbookProgressStore.shared.resolvedProgress(
                profileID: profileID,
                contentID: item.id,
                server: detail?.progress
            )
        }
        return detail?.progress
    }

    private var effectiveProgress: Double {
        if let p = resolvedProgress { return p.clampedProgress }
        return isPlayed ? 1 : 0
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

                    if !annotations.isEmpty {
                        annotationsPreviewSection
                    }

                    if let series = detail?.series, series.entries.count > 1 {
                        relatedRail(title: "In \(series.name)", books: series.entries, showSeriesIndex: true)
                    }

                    if let also = detail?.alsoByAuthor {
                        let filtered = also.filter { $0.contentID != item.id }
                        if !filtered.isEmpty {
                            let authorHeading = detail?.authors.first.map { "Also by \($0.name)" } ?? "Also by Author"
                            relatedRail(title: authorHeading, books: filtered, showSeriesIndex: false)
                        }
                    }

                    if let similar = detail?.similar {
                        let filtered = similar.filter { $0.contentID != item.id }
                        if !filtered.isEmpty {
                            relatedRail(title: "More Like This", books: filtered, showSeriesIndex: false)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 150)
            }
        }
        .scrollIndicators(.hidden)
        .background(LineupStyle.background.ignoresSafeArea())
        .modifier(FullBleedHeader())
        .navigationDestination(item: $pushedBook) { next in
            MobileEbookDetailView(item: next)
                .environment(\.mediaStreamScope, serverContext?.profile.id ?? pageScope)
        }
        .navigationDestination(item: $pushedAudiobook) { audio in
            MobileAudiobookDetailView(item: audio)
                .environment(\.mediaStreamScope, serverContext?.profile.id ?? pageScope)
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
        .task(id: item.libraryKey) {
            await refreshAnnotationsAndDetail()
        }
        .task(id: coverURL) {
            guard let url = coverURL else { backdropImage = nil; return }
            backdropImage = await LineupArt.load(url, pixels: 600)
        }
    }

    // MARK: - Full-Bleed Hero Header (matching MobileAudiobookDetailView)

    private var heroHeader: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                ZStack {
                    if let backdropImage {
                        Image(uiImage: backdropImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 46, opaque: true)
                            .saturation(1.20)
                            .opacity(0.50)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color(red: 0.14, green: 0.15, blue: 0.20), LineupStyle.background],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    LinearGradient(
                        stops: [
                            .init(color: LineupStyle.background.opacity(0.32), location: 0.0),
                            .init(color: LineupStyle.background.opacity(0.68), location: 0.56),
                            .init(color: LineupStyle.background, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .ignoresSafeArea(edges: .top)

            VStack(spacing: 18) {
                MobileAudiobookCoverImage(url: coverURL, pixels: 960, fallbackSymbol: "book.closed.fill")
                    .frame(width: 192, height: 288)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.58), radius: 28, y: 14)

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
                        Text(Self.cleanAuthorName(detail.authorLine))
                            .font(.inter(15.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .multilineTextAlignment(.center)
                    }

                    if let publisher = detail?.publisher, !publisher.isEmpty {
                        Text(publisher)
                            .font(.inter(13, .medium))
                            .foregroundStyle(Color.white.opacity(0.54))
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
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
        if let file = detail?.primaryFile {
            result.append(file.displayFormat)
            if let size = file.formattedSize { result.append(size) }
        }
        if let year = detail?.year ?? item.productionYear {
            result.append(String(year))
        }
        return Array(result.prefix(3))
    }

    // MARK: - Compact Centered Action Cluster (matching MediaDetailScreen & MobileAudiobookDetailView)

    private var actionCluster: some View {
        VStack(spacing: 12) {
            if loading && detail == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(LineupPresentationStyle.text)
                    Text("Loading book…")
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
                HStack(spacing: 8) {
                    Button {
                        openReader(fromBeginning: false)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "book.pages.fill")
                                .font(.system(size: 14.5, weight: .bold))
                            Text(primaryButtonTitle)
                                .font(.inter(15, .heavy))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 20)
                        .frame(height: 46)
                    }
                    .buttonStyle(MobileLibraryDetailButtonStyle(selected: true))
                    .disabled(detail?.primaryFile == nil)

                    if effectiveProgress > 0.01 {
                        compactIconButton("arrow.counterclockwise", label: "Start Over") {
                            openReader(fromBeginning: true)
                        }
                    }

                    compactIconButton(
                        isFavorite ? "heart.fill" : "heart",
                        label: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        selected: isFavorite
                    ) {
                        toggleFavorite()
                    }

                    compactIconButton(
                        isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                        label: isPlayed ? "Mark Unread" : "Mark Finished",
                        selected: isPlayed
                    ) {
                        togglePlayed()
                    }

                    compactIconButton(
                        inWatchlist ? "bookmark.fill" : "bookmark",
                        label: inWatchlist ? "Remove from Watchlist" : "Add to Watchlist",
                        selected: inWatchlist
                    ) {
                        toggleWatchlist()
                    }

                    if let audioID = detail?.companionAudiobookID {
                        compactIconButton("headphones", label: "Switch to Audiobook") {
                            pushedAudiobook = MediaItem(
                                id: audioID,
                                name: detail?.title ?? item.name,
                                type: "Audiobook",
                                overview: detail?.overview,
                                productionYear: detail?.year,
                                primaryImageAspectRatio: 1.0,
                                childCount: nil,
                                posterURL: detail?.posterURL?.absoluteString,
                                serverID: serverContext?.profile.id ?? item.serverID
                            )
                        }
                    }
                }
                .disabled(savingState)

                if effectiveProgress > 0 && effectiveProgress < 1 {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Text("\(Int((effectiveProgress * 100).rounded()))% read")
                                .font(.interDigits(12, .semibold))
                                .foregroundStyle(LineupPresentationStyle.text)
                            if !annotations.isEmpty {
                                Text("·")
                                    .foregroundStyle(LineupPresentationStyle.secondary)
                                Text("\(annotations.count) \(annotations.count == 1 ? "note" : "notes")")
                                    .font(.inter(12, .medium))
                                    .foregroundStyle(LineupPresentationStyle.secondary)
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

    private var primaryButtonTitle: String {
        if effectiveProgress >= 0.99 || isPlayed { return "Read Again" }
        if effectiveProgress > 0.01 { return "Continue" }
        return "Read"
    }

    private func compactIconButton(_ symbol: String, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .frame(width: 46, height: 46)
        }
        .buttonStyle(MobileLibraryDetailButtonStyle(selected: selected))
        .accessibilityLabel(label)
    }

    // MARK: - Error Card, Synopsis, Annotations & Related Rails

    private func errorCard(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(LineupStyle.highlight)
            Text(message)
                .font(.inter(13.5, .medium))
                .foregroundStyle(LineupPresentationStyle.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry") {
                Task { await refreshAnnotationsAndDetail() }
            }
            .font(.inter(12.5, .bold))
            .foregroundStyle(LineupStyle.highlight)
        }
        .padding(14)
        .lineupPresentationSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func synopsisSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("ABOUT THIS BOOK")
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.inter(14.5, .regular))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .lineSpacing(4.5)
                    .lineLimit(expandedSynopsis ? nil : 5)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) { expandedSynopsis.toggle() }
                    }
                if text.count > 200 {
                    Button(expandedSynopsis ? "Show Less" : "Read More") {
                        withAnimation(.easeInOut(duration: 0.2)) { expandedSynopsis.toggle() }
                    }
                    .font(.inter(12.5, .bold))
                    .foregroundStyle(LineupStyle.highlight)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var annotationsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("BOOKMARKS & HIGHLIGHTS (\(annotations.count))")
            VStack(spacing: 8) {
                ForEach(annotations.prefix(4)) { ann in
                    Button {
                        openReader(atLocation: ann.location)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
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
                            VStack(alignment: .leading, spacing: 4) {
                                if let ch = ann.chapterTitle, !ch.isEmpty {
                                    Text(ch.uppercased())
                                        .font(.inter(10, .heavy)).tracking(0.6)
                                        .foregroundStyle(LineupPresentationStyle.secondary)
                                }
                                Text(ann.selectedText.isEmpty ? "Saved Bookmark" : "“\(ann.selectedText)”")
                                    .font(.inter(13.5, .medium))
                                    .foregroundStyle(LineupPresentationStyle.text)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !ann.note.isEmpty {
                                    Text(ann.note)
                                        .font(.inter(12, .semibold))
                                        .foregroundStyle(ann.highlightColor.swiftUIColor)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(LineupPresentationStyle.secondary.opacity(0.6))
                                .padding(.top, 4)
                        }
                        .padding(14)
                        .lineupPresentationSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(MobileCardButtonStyle())
                }
            }
        }
    }

    private func relatedRail(title: String, books: [SiloAudiobookRelatedBook], showSeriesIndex: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title.uppercased())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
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
                                posterURL: entry.posterURL?.absoluteString,
                                serverID: serverContext?.profile.id ?? item.serverID
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                MobileAudiobookCoverImage(url: entry.posterURL, pixels: 360, fallbackSymbol: "book.closed.fill")
                                    .frame(width: 112, height: 168)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(isCurrent ? LineupStyle.highlight : Color.white.opacity(0.11),
                                                          lineWidth: isCurrent ? 1.8 : 0.8)
                                    )
                                    .overlay(alignment: .topLeading) {
                                        if showSeriesIndex, let idx = entry.seriesIndex {
                                            Text("#\(idx)")
                                                .font(.interDigits(10, .heavy))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 7).padding(.vertical, 3)
                                                .background(Color.black.opacity(0.75), in: Capsule())
                                                .padding(7)
                                        }
                                    }

                                Text(entry.title)
                                    .font(.inter(12.5, .semibold))
                                    .foregroundStyle(isCurrent ? LineupStyle.highlight : Color.white.opacity(0.92))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if let year = entry.year {
                                    Text(String(year))
                                        .font(.interDigits(11, .medium))
                                        .foregroundStyle(LineupPresentationStyle.secondary)
                                }
                            }
                            .frame(width: 112, alignment: .leading)
                        }
                        .buttonStyle(MobileCardButtonStyle())
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.inter(11.5, .heavy))
            .tracking(1.0)
            .foregroundStyle(LineupPresentationStyle.secondary)
    }

    /// Converts "Kahneman, Daniel" into "Daniel Kahneman" when Silo returns Calibre-style inverted names.
    private static func cleanAuthorName(_ raw: String) -> String {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, !parts[0].contains(" "), !parts[1].isEmpty {
            return "\(parts[1]) \(parts[0])"
        }
        return raw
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

    private func togglePlayed() {
        guard let ctx = serverContext else { return }
        let next = !isPlayed
        isPlayed = next
        savingState = true
        Task {
            defer { savingState = false }
            do {
                try await ctx.client.setPlayed(userID: "", itemID: item.id, isPlayed: next)
            } catch {
                isPlayed = !next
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
