import SwiftUI

/// Browses Authors, Narrators, or Series inside a Silo Audiobook library.
struct MobileAudiobookGroupsGrid: View {
    let client: SiloClient
    let profileID: UUID
    let libraryID: String
    let groupBy: SiloAudiobookGroupBy
    let openGroup: (SiloAudiobookGroup) -> Void

    @State private var groups: [SiloAudiobookGroup] = []
    @State private var loading = true
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 148, maximum: 220), spacing: 14, alignment: .top)]

    var body: some View {
        Group {
            if loading && groups.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
            } else if let error, groups.isEmpty {
                VStack(spacing: 14) {
                    Text(error)
                        .font(.inter(15))
                        .foregroundStyle(LineupPanelStyle.quiet)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { Task { await load() } }
                        .lineupProminentButton()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .padding(.horizontal, 24)
            } else if groups.isEmpty {
                Text("No \(groupBy.title.lowercased()) found in this library.")
                    .font(.inter(16))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                    .padding(.horizontal, 24)
                    .multilineTextAlignment(.center)
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(groups) { group in
                        Button {
                            openGroup(group)
                        } label: {
                            MobileAudiobookGroupCard(group: group)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .task(id: "\(libraryID)|\(groupBy.rawValue)") {
            await load()
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            groups = try await client.audiobookGroups(libraryID: libraryID, groupBy: groupBy)
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
            }
        }
        loading = false
    }
}

private struct MobileAudiobookGroupCard: View {
    let group: SiloAudiobookGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            coverMosaic
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(group.name)
                    .font(.inter(15, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                Text(subtitle)
                    .font(.inter(12, .medium))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = [group.itemCount == 1 ? "1 book" : "\(group.itemCount) books"]
        if group.totalDurationSeconds >= 60 {
            parts.append(SiloAudiobookTimeline.formatDuration(group.totalDurationSeconds))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var coverMosaic: some View {
        let urls = Array(group.posterURLs.prefix(4))
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.15, blue: 0.19), Color(red: 0.08, green: 0.09, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if urls.isEmpty {
                Image(systemName: group.groupBy.symbol)
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.28))
            } else if urls.count == 1 {
                MobileAudiobookCoverImage(url: urls[0], pixels: 360)
            } else {
                // 2x2 cover collage
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        MobileAudiobookCoverImage(url: urls[0], pixels: 220)
                        MobileAudiobookCoverImage(url: urls[1], pixels: 220)
                    }
                    HStack(spacing: 2) {
                        MobileAudiobookCoverImage(url: urls.count > 2 ? urls[2] : urls[1], pixels: 220)
                        MobileAudiobookCoverImage(url: urls.count > 3 ? urls[3] : urls[0], pixels: 220)
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if group.inProgressCount > 0 {
                Text("\(group.inProgressCount) active")
                    .font(.inter(10.5, .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.76), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
                    .padding(8)
            }
        }
    }
}

/// All audiobooks for a selected Author, Narrator, or Series.
struct MobileAudiobookGroupBooksScreen: View {
    let client: SiloClient
    let profileID: UUID
    let libraryID: String
    let group: SiloAudiobookGroup

    @State private var items: [MediaItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var pushed: MediaItem?

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 174), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Label(group.groupBy.singularTitle, systemImage: group.groupBy.symbol)
                        .font(.inter(13, .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    if group.totalDurationSeconds >= 60 {
                        Text(SiloAudiobookTimeline.formatDuration(group.totalDurationSeconds))
                            .font(.inter(13, .semibold))
                            .foregroundStyle(LineupPanelStyle.quiet)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if loading && items.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                } else if let error, items.isEmpty {
                    Text(error)
                        .font(.inter(15))
                        .foregroundStyle(LineupPanelStyle.quiet)
                        .frame(maxWidth: .infinity)
                        .padding(32)
                } else {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(items, id: \.libraryKey) { item in
                            Button {
                                pushed = item
                            } label: {
                                MediaItemCard(item: item, shape: .square)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 130)
        }
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushed) { item in
            MobileAudiobookDetailView(item: item)
                .environment(\.mediaStreamScope, profileID)
        }
        .task(id: group.id) {
            loading = true
            error = nil
            do {
                let found = try await client.audiobooksInGroup(
                    libraryID: libraryID,
                    groupBy: group.groupBy,
                    name: group.name
                )
                items = found.map { $0.servedBy(profileID) }
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                }
            }
            loading = false
        }
    }
}

/// Reusable square audiobook artwork loader backed by LineupArt's cache.
struct MobileAudiobookCoverImage: View {
    let url: URL?
    var pixels: Int = 500
    var fallbackSymbol: String = "headphones"

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.16, green: 0.165, blue: 0.21), Color(red: 0.08, green: 0.085, blue: 0.115)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: min(geo.size.width, geo.size.height) * 0.28, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.24))
                }
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let ready = LineupArt.ready(url, pixels: pixels) {
                image = ready
                return
            }
            let loaded = await LineupArt.load(url, pixels: pixels)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
