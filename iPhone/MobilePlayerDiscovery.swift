import SwiftUI

/// The player's More Like This: a panel over the picture with what is
/// playing, the episodes after it, who is in it and titles like it. The
/// picture plays on above it; a title chosen here plays next.
enum MobilePlayerDiscoveryTab: String, CaseIterable, Identifiable {
    case info = "Info", next = "Next", cast = "Cast", similar = "More Like This"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .info: "info.circle"
        case .next: "play.square.stack"
        case .cast: "person.2"
        case .similar: "square.stack"
        }
    }
}

struct MobilePlayerDiscoveryPanel: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The film or episode playing.
    let item: MediaItem
    /// The stream's formats, as the picture's badges show them.
    let badges: [String]
    let nextEpisode: MobileNextEpisodeOffer?
    let startOver: () -> Void
    /// Plays an episode in place of this one.
    let play: (MediaItem) -> Void
    /// Leaves the player for a suggestion's page, where its streams are.
    let openTitle: (MediaItem) -> Void
    let close: () -> Void

    @State private var tab: MobilePlayerDiscoveryTab = .similar
    /// The film or show itself, in full: the playing episode's show.
    @State private var subject: MediaItem?
    @State private var upcoming: [MediaItem]?
    @State private var cast: [LibraryCastMember]?
    @State private var similar: [MediaItem]?
    /// A More Like This title being found in the library.
    @State private var opening: String?
    @Namespace private var tabSelection

    private var isEpisode: Bool { item.type == "Episode" }
    private var tabs: [MobilePlayerDiscoveryTab] {
        MobilePlayerDiscoveryTab.allCases.filter { $0 != .next || isEpisode }
    }

    var body: some View {
        GeometryReader { screen in
            let landscape = verticalSizeClass == .compact
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                panel
                    .frame(maxWidth: 640)
                    .frame(height: screen.size.height * (landscape ? 0.92 : 0.74))
            }
            .frame(maxWidth: .infinity)
        }
        .task(id: item.libraryKey) { await load() }
    }

    private var panel: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            // The options menu's own tab bar, so the player's two menus match.
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(tabs) { choice in tabButton(choice) }
                }
                .padding(3.5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85)
                )
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 12).padding(.top, 14)

            ScrollView {
                Group {
                    switch tab {
                    case .info: info
                    case .next: nextList
                    case .cast: castGrid
                    case .similar: similarList
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.035, green: 0.037, blue: 0.045).opacity(0.97), in: shape)
        .ignoresSafeArea(edges: .bottom)
    }

    /// As the options menu draws its tabs: icon over name, the chosen one in
    /// the accent with a tinted plate that slides between them.
    private func tabButton(_ choice: MobilePlayerDiscoveryTab) -> some View {
        let selected = tab == choice
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) { tab = choice }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: choice.symbol)
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? LineupStyle.highlight : Color.white.opacity(0.58))
                Text(choice.rawValue)
                    .font(.inter(10, selected ? .bold : .semibold))
                    .foregroundStyle(selected ? .white : Color.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 2)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LineupStyle.highlight.opacity(0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(LineupStyle.highlight.opacity(0.45), lineWidth: 1)
                        )
                        .matchedGeometryEffect(id: "discoveryTab", in: tabSelection)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(DiscoveryTabPressStyle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Info

    private var info: some View {
        let shown = media.displayItem(item)
        let title = isEpisode ? (shown.seriesName ?? subject?.name ?? shown.name) : shown.name
        let poster = isEpisode ? media.seriesPosterURL(for: shown, width: 400) : media.imageURL(for: shown, width: 400)
        let facts = [shown.formattedRuntime, Self.airDate(shown.premiereDate)].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                LineupArtView(url: poster, width: 110) { image in
                    if let image { image.resizable().scaledToFill() }
                    else { LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                                          startPoint: .top, endPoint: .bottom) }
                }
                .frame(width: 104, height: 156)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.inter(22, .bold)).foregroundStyle(.white).lineLimit(2)
                    if isEpisode, !shown.name.isEmpty {
                        Text(shown.name).font(.inter(16, .medium)).foregroundStyle(Color.white.opacity(0.62)).lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        if isEpisode, let number = shown.indexNumber {
                            Text("S\(shown.parentIndexNumber ?? 1) E\(number)")
                                .font(.inter(13, .bold)).foregroundStyle(LineupStyle.highlight)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(LineupStyle.highlight.opacity(0.16), in: Capsule())
                        }
                        if !facts.isEmpty {
                            Text(facts.joined(separator: "  ·  "))
                                .font(.inter(14, .medium)).foregroundStyle(Color.white.opacity(0.62)).lineLimit(1)
                        }
                    }
                    if let rating = Self.rating(shown.communityRating) {
                        Label(rating, systemImage: "star.fill")
                            .font(.inter(14, .semibold)).foregroundStyle(Color.white.opacity(0.78))
                            .labelStyle(StarLabelStyle())
                    }
                    if !badges.isEmpty {
                        PlaybackBadgeFlow { ForEach(badges, id: \.self) { PlaybackFormatBadge(text: $0) } }
                    }
                }
            }
            HStack(spacing: 10) {
                pillButton("From Start", symbol: "arrow.counterclockwise") { startOver() }
                if let nextEpisode {
                    pillButton(["Next Episode", nextEpisode.code].compactMap { $0 }.joined(separator: " "),
                               symbol: "play.fill") { nextEpisode.play() }
                }
            }
            if let overview = shown.overview, !overview.isEmpty {
                Text(overview).font(.inter(16)).foregroundStyle(Color.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pillButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.inter(15, .semibold)).foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 16).frame(height: 42)
                .background(Color.white.opacity(0.1), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Next

    @ViewBuilder
    private var nextList: some View {
        if let upcoming {
            if upcoming.isEmpty {
                empty("No more episodes this season.")
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(upcoming, id: \.libraryKey) { episode in
                        Button { play(episode) } label: { episodeRow(episode) }
                            .buttonStyle(.plain)
                    }
                }
            }
        } else {
            loadingRow
        }
    }

    private func episodeRow(_ episode: MediaItem) -> some View {
        let shown = media.displayItem(episode)
        return HStack(alignment: .top, spacing: 14) {
            LineupArtView(url: media.imageURL(for: shown, width: 480), width: 150) { image in
                if let image { image.resizable().scaledToFill() }
                else { LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                                      startPoint: .top, endPoint: .bottom) }
            }
            .frame(width: 150, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
            .overlay(alignment: .bottomLeading) {
                if let number = shown.indexNumber {
                    Text("S\(shown.parentIndexNumber ?? 1) E\(number)")
                        .font(.inter(11.5, .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(6)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(shown.name).font(.inter(16, .semibold)).foregroundStyle(.white).lineLimit(2)
                if let runtime = shown.formattedRuntime {
                    Text(runtime).font(.inter(12.5, .semibold)).foregroundStyle(Color.white.opacity(0.7))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.1), in: Capsule())
                }
                if let overview = shown.overview, !overview.isEmpty {
                    Text(overview).font(.inter(13.5)).foregroundStyle(Color.white.opacity(0.56)).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays this episode")
    }

    // MARK: Cast

    @ViewBuilder
    private var castGrid: some View {
        if let cast {
            if cast.isEmpty {
                empty("No cast listed for this title.")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4),
                          spacing: 20) {
                    ForEach(cast) { member in
                        VStack(spacing: 6) {
                            LineupArtView(url: member.imageURL ?? member.fallbackImageURL, width: 140) { image in
                                if let image { image.resizable().scaledToFill() }
                                else {
                                    Image(systemName: "person.fill").font(.system(size: 26))
                                        .foregroundStyle(Color.white.opacity(0.35))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .background(Color.white.opacity(0.08))
                                }
                            }
                            .frame(width: 70, height: 70)
                            .clipShape(Circle())
                            Text(member.name).font(.inter(13.5, .semibold)).foregroundStyle(.white)
                                .multilineTextAlignment(.center).lineLimit(2)
                            if let role = member.role, !role.isEmpty {
                                Text(role).font(.inter(12)).foregroundStyle(Color.white.opacity(0.52))
                                    .multilineTextAlignment(.center).lineLimit(2)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        } else {
            loadingRow
        }
    }

    // MARK: More Like This

    @ViewBuilder
    private var similarList: some View {
        if let similar {
            if similar.isEmpty {
                empty("Nothing to suggest for this title yet.")
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(similar, id: \.libraryKey) { title in
                        Button { open(title) } label: { similarRow(title) }
                            .buttonStyle(.plain)
                            .disabled(opening != nil)
                        Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                            .padding(.leading, 104)
                    }
                }
            }
        } else {
            loadingRow
        }
    }

    private func similarRow(_ title: MediaItem) -> some View {
        HStack(alignment: .top, spacing: 16) {
            LineupArtView(url: media.imageURL(for: title, width: 300), width: 88) { image in
                if let image { image.resizable().scaledToFill() }
                else { LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                                      startPoint: .top, endPoint: .bottom) }
            }
            .frame(width: 88, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(title.name).font(.inter(17, .semibold)).foregroundStyle(.white).lineLimit(2)
                HStack(spacing: 10) {
                    if let year = title.productionYear { Text(String(year)) }
                    if let rating = Self.rating(title.communityRating) {
                        Label(rating, systemImage: "star.fill").labelStyle(StarLabelStyle())
                    }
                    if opening == title.libraryKey { ProgressView().controlSize(.small) }
                }
                .font(.inter(14, .medium)).foregroundStyle(Color.white.opacity(0.62))
                if let overview = title.overview, !overview.isEmpty {
                    Text(overview).font(.inter(14)).foregroundStyle(Color.white.opacity(0.56)).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this title's page")
    }

    /// A suggestion opens its page, as one does from a title's own page: the
    /// copy on your servers when there is one, its streams and requests
    /// there. Played straight from here, a suggestion found no streams.
    private func open(_ title: MediaItem) {
        guard opening == nil else { return }
        opening = title.libraryKey
        Task { @MainActor in
            defer { opening = nil }
            let copy = await media.libraryCopy(of: title)
            openTitle(copy ?? title)
        }
    }

    // MARK: Shared

    private var loadingRow: some View {
        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.inter(15, .medium)).foregroundStyle(Color.white.opacity(0.56))
            .frame(maxWidth: .infinity).padding(.top, 40)
    }

    private func load() async {
        let shown = media.displayItem(item)
        let whole: MediaItem
        if isEpisode, let show = media.series(of: shown) {
            whole = (try? await media.details(of: show)) ?? show
        } else {
            whole = (try? await media.details(of: shown)) ?? shown
        }
        guard !Task.isCancelled else { return }
        subject = whole
        async let episodes: [MediaItem] = isEpisode ? media.seasonEpisodes(of: shown) : []
        async let people = media.castCredits(for: whole)
        async let alike = media.similarCatalogTitles(for: whole)
        let current = shown.indexNumber ?? 0
        upcoming = (await episodes).filter { ($0.indexNumber ?? 0) > current }
        cast = await people
        similar = await alike
    }

    private static func rating(_ value: Double?) -> String? {
        guard let value, value > 0 else { return nil }
        return String(format: "%.1f", value)
    }

    /// "Nov 24, 2026" from a server's "2026-11-24T00:00:00Z".
    private static func airDate(_ raw: String?) -> String? {
        guard let raw, raw.count >= 10 else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: String(raw.prefix(10))) else { return nil }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// A yellow star before the rating.
private struct StarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.25))
            configuration.title
        }
    }
}

private struct DiscoveryTabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.74), value: configuration.isPressed)
    }
}
