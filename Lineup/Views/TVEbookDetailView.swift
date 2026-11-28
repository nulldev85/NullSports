#if os(tvOS)
import SwiftUI

/// Living-room detail page for a Silo eBook.
/// Shows cover art, bibliographic metadata, synopsis, reading progress synced
/// from Silo v2, a one-click jump to a linked companion Audiobook when present,
/// and related titles in the same series or by the same author.
struct TVEbookDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.mediaStreamScope) private var scope

    let item: MediaItem

    @State private var detail: SiloEbookDetail?
    @State private var loading = true
    @State private var error: String?
    @State private var pushedItem: MediaItem?

    private var serverContext: (profile: MediaServerProfile, client: SiloClient)? {
        let preferredID = item.serverID ?? scope
        if let preferredID,
           let profile = media.siloProfiles.first(where: { $0.id == preferredID }),
           let client = media.siloClient(for: profile) {
            return (profile, client)
        }
        for profile in media.siloProfiles {
            if let client = media.siloClient(for: profile) {
                return (profile, client)
            }
        }
        return nil
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 42) {
                heroSection

                if let detail {
                    if let overview = detail.overview, !overview.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("ABOUT THIS BOOK")
                                .font(.inter(20, .heavy)).tracking(1.1)
                                .foregroundStyle(Color.white.opacity(0.54))
                            Text(overview)
                                .font(.inter(24, .regular))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .lineSpacing(6)
                        }
                        .padding(.horizontal, 80)
                    }

                    if let series = detail.series, series.entries.count > 1 {
                        relatedShelf(title: series.name, books: series.entries)
                    }
                    if !detail.alsoByAuthor.isEmpty {
                        let authorLabel = detail.authorLine.isEmpty ? "Author" : detail.authorLine
                        relatedShelf(title: "Also by \(authorLabel)", books: detail.alsoByAuthor)
                    }
                    if !detail.similar.isEmpty {
                        relatedShelf(title: "More Like This", books: detail.similar)
                    }
                } else if loading {
                    ProgressView("Loading book details…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                } else if let error {
                    VStack(spacing: 18) {
                        Text(error)
                            .font(.inter(22))
                            .foregroundStyle(LineupPanelStyle.quiet)
                        TVServerLibraryChip(title: "Try Again", symbol: "arrow.clockwise", chosen: false) {
                            Task { await loadDetail() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 50)
                }
            }
            .padding(.top, 46)
            .padding(.bottom, 90)
        }
        .background { backdropView }
        .navigationDestination(item: $pushedItem) { target in
            MediaBrowseDestination(item: target)
                .environment(\.mediaStreamScope, serverContext?.profile.id ?? scope)
        }
        .task(id: item.id) {
            await loadDetail()
        }
    }

    private var backdropView: some View {
        let coverURL = detail?.posterURL ?? item.posterURL.flatMap(URL.init(string:))
        return ZStack {
            LineupStyle.background
            if let coverURL {
                Color.clear
                    .overlay {
                        AsyncImage(url: coverURL) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                                    .blur(radius: 72)
                                    .opacity(0.28)
                            }
                        }
                    }
                    .clipped()
            }
            LinearGradient(
                stops: [
                    .init(color: LineupStyle.background.opacity(0.45), location: 0),
                    .init(color: LineupStyle.background.opacity(0.92), location: 0.65),
                    .init(color: LineupStyle.background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    private var heroSection: some View {
        let coverURL = detail?.posterURL ?? item.posterURL.flatMap(URL.init(string:))
        let pct = Int(((detail?.progress?.progress ?? 0) * 100).rounded())

        return HStack(alignment: .top, spacing: 52) {
            Color.clear
                .frame(width: 280, height: 420)
                .overlay {
                    AsyncImage(url: coverURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            ZStack {
                                LineupStyle.surface
                                Image(systemName: "book.closed.fill")
                                    .font(.system(size: 64, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.28))
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1.5)
                )
                .shadow(color: .black.opacity(0.5), radius: 28, y: 14)

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Label("EBOOK", systemImage: "book.closed.fill")
                        .font(.inter(16, .heavy)).tracking(0.8)
                        .foregroundStyle(LineupStyle.highlight)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(LineupStyle.highlight.opacity(0.16), in: Capsule())

                    if let series = detail?.series?.name, !series.isEmpty {
                        Text(series)
                            .font(.inter(18, .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                }

                Text(detail?.title ?? item.name)
                    .font(.inter(48, .black))
                    .foregroundStyle(.white)
                    .lineLimit(3)

                if let authors = detail?.authorLine, !authors.isEmpty {
                    Text(authors)
                        .font(.inter(26, .semibold))
                        .foregroundStyle(Color.white.opacity(0.82))
                }

                HStack(spacing: 14) {
                    if let year = detail?.year ?? item.productionYear {
                        metaChip(String(year))
                    }
                    if let file = detail?.primaryFile {
                        metaChip(file.displayFormat)
                        if let size = file.formattedSize { metaChip(size) }
                    }
                    if let publisher = detail?.publisher, !publisher.isEmpty {
                        metaChip(publisher)
                    }
                    if pct > 0 {
                        metaChip("\(pct)% read")
                    }
                }

                HStack(spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "iphone")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(LineupStyle.highlight)
                        Text("Open Lineup on iPhone to read with themes, highlights, and synced progress.")
                            .font(.inter(20, .medium))
                            .foregroundStyle(Color.white.opacity(0.86))
                    }
                    .padding(.horizontal, 22).padding(.vertical, 16)
                    .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1))

                    if let audioID = detail?.companionAudiobookID {
                        TVServerLibraryChip(title: "Listen to Audiobook", symbol: "headphones", brand: .silo, chosen: true) {
                            pushedItem = MediaItem(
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
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 80)
        .lineupFocusRegion()
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.inter(18, .semibold))
            .foregroundStyle(Color.white.opacity(0.76))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func relatedShelf(title: String, books: [SiloAudiobookRelatedBook]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title)
                .font(.inter(30, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(books) { entry in
                        let mediaItem = MediaItem(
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
                        TVSelectable(drawsFocusChrome: false, action: {
                            guard entry.contentID != item.id else { return }
                            pushedItem = mediaItem
                        }) {
                            MediaItemCard(item: mediaItem, shape: .poster)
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

    private func loadDetail() async {
        guard let ctx = serverContext else {
            loading = false
            error = "Silo server is not connected."
            return
        }
        loading = detail == nil
        error = nil
        do {
            detail = try await ctx.client.ebookDetail(itemID: item.id)
            loading = false
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }
}
#endif
