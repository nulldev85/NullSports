#if os(tvOS)
import SwiftUI

/// Dedicated living-room search screen scoped exclusively to a single Silo server.
/// Queries Movies, Shows, Audiobooks, and People directly from Silo v2 and
/// presents categorized filter chips, shelves, and grids designed for Siri Remote focus.
struct TVSiloSearchScreen: View {
    enum Category: String, CaseIterable, Identifiable {
        case movies, shows, audiobooks, ebooks, people
        var id: String { rawValue }

        var title: String {
            switch self {
            case .movies: "Movies"
            case .shows: "Shows"
            case .audiobooks: "Audiobooks"
            case .ebooks: "eBooks"
            case .people: "People"
            }
        }

        var symbol: String {
            switch self {
            case .movies: "film"
            case .shows: "tv"
            case .audiobooks: "headphones"
            case .ebooks: "book.closed"
            case .people: "person.2"
            }
        }
    }

    let profile: MediaServerProfile
    let client: SiloClient

    @State private var query = ""
    @State private var searchedTerm = ""
    @State private var selectedCategory: Category?
    @State private var movies: [MediaItem] = []
    @State private var shows: [MediaItem] = []
    @State private var audiobooks: [MediaItem] = []
    @State private var ebooks: [MediaItem] = []
    @State private var people: [SiloSearchPerson] = []
    @State private var searching = false
    @State private var pushedItem: MediaItem?
    @State private var pushedPerson: SiloSearchPerson?

    private let gridColumns = [GridItem(.adaptive(minimum: 240, maximum: 290), spacing: 40, alignment: .top)]

    private var totalCount: Int {
        movies.count + shows.count + audiobooks.count + ebooks.count + people.count
    }

    private func count(for category: Category) -> Int {
        switch category {
        case .movies: movies.count
        case .shows: shows.count
        case .audiobooks: audiobooks.count
        case .ebooks: ebooks.count
        case .people: people.count
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                headerBar

                if !searchedTerm.isEmpty {
                    categoryBar
                }

                resultsBody
            }
            .padding(.top, 24)
            .padding(.bottom, 90)
        }
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationDestination(item: $pushedItem) { item in
            MediaBrowseDestination(item: item)
                .environment(\.mediaStreamScope, profile.id)
        }
        .navigationDestination(item: $pushedPerson) { person in
            TVSiloSearchPersonScreen(profile: profile, client: client, person: person)
                .environment(\.mediaStreamScope, profile.id)
        }
        .environment(\.mediaStreamScope, profile.id)
        .task(id: query) {
            await performSearch(query)
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                MediaServerLogo(brand: .silo)
                    .frame(width: 36, height: 36)
                Text("Search \(profile.name)")
                    .font(.inter(42, .black))
                    .foregroundStyle(.white)
                Spacer()
                if searching {
                    ProgressView()
                }
            }

            TextField("Movies, shows, books, people…", text: $query)
                .font(.inter(26, .medium))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(maxWidth: 920)
        }
        .padding(.horizontal, 80)
        .lineupFocusRegion()
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                TVServerLibraryChip(
                    title: "All",
                    symbol: "square.grid.2x2",
                    detail: totalCount > 0 ? "\(totalCount)" : nil,
                    brand: .silo,
                    chosen: selectedCategory == nil
                ) {
                    selectedCategory = nil
                }

                ForEach(Category.allCases) { cat in
                    let n = count(for: cat)
                    if n > 0 || selectedCategory == cat {
                        TVServerLibraryChip(
                            title: cat.title,
                            symbol: cat.symbol,
                            detail: "\(n)",
                            brand: .silo,
                            chosen: selectedCategory == cat
                        ) {
                            selectedCategory = cat
                        }
                    }
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .lineupFocusRegion()
    }

    @ViewBuilder
    private var resultsBody: some View {
        if searchedTerm.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(LineupPanelStyle.quiet)
                Text("Search \(profile.name)")
                    .font(.inter(32, .bold))
                    .foregroundStyle(.white)
                Text("Find movies, TV shows, audiobooks, eBooks, actors, authors, and narrators directly on this Silo server.")
                    .font(.inter(22))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 780)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 110)
        } else if searching && totalCount == 0 {
            ProgressView("Searching \(profile.name)…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 110)
        } else if totalCount == 0 {
            VStack(spacing: 14) {
                Text("No results for “\(searchedTerm)”")
                    .font(.inter(30, .bold))
                    .foregroundStyle(.white)
                Text("Nothing in \(profile.name) matched your search.")
                    .font(.inter(22))
                    .foregroundStyle(LineupPanelStyle.quiet)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 110)
        } else if let selected = selectedCategory {
            filteredGrid(for: selected)
        } else {
            if !movies.isEmpty {
                mediaShelf(title: "Movies", items: movies, shape: .poster, category: .movies)
            }
            if !shows.isEmpty {
                mediaShelf(title: "Shows", items: shows, shape: .poster, category: .shows)
            }
            if !audiobooks.isEmpty {
                mediaShelf(title: "Audiobooks", items: audiobooks, shape: .square, category: .audiobooks)
            }
            if !ebooks.isEmpty {
                mediaShelf(title: "eBooks", items: ebooks, shape: .poster, category: .ebooks)
            }
            if !people.isEmpty {
                peopleShelf
            }
        }
    }

    @ViewBuilder
    private func filteredGrid(for category: Category) -> some View {
        switch category {
        case .movies:
            mediaGrid(items: movies, shape: .poster)
        case .shows:
            mediaGrid(items: shows, shape: .poster)
        case .audiobooks:
            mediaGrid(items: audiobooks, shape: .square)
        case .ebooks:
            mediaGrid(items: ebooks, shape: .poster)
        case .people:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 260), spacing: 36)], spacing: 44) {
                ForEach(people) { person in
                    personCard(person)
                }
            }
            .padding(.horizontal, 80)
            .lineupFocusRegion()
        }
    }

    private func mediaShelf(title: String, items: [MediaItem], shape: MediaArtShape, category: Category) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Text(title).font(.inter(30, .bold)).foregroundStyle(.white)
                Text("\(items.count)")
                    .font(.interDigits(20, .bold))
                    .foregroundStyle(LineupPanelStyle.quiet)
            }
            .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(items, id: \.libraryKey) { item in
                        TVSelectable(drawsFocusChrome: false, action: { pushedItem = item }) {
                            MediaItemCard(item: item, shape: shape)
                        }
                        .frame(width: 240)
                    }
                    if items.count > 6 {
                        TVServerLibraryChip(title: "See All", symbol: "chevron.right", brand: .silo, chosen: false) {
                            selectedCategory = category
                        }
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    private func mediaGrid(items: [MediaItem], shape: MediaArtShape) -> some View {
        LazyVGrid(columns: gridColumns, spacing: 48) {
            ForEach(items, id: \.libraryKey) { item in
                TVSelectable(drawsFocusChrome: false, action: { pushedItem = item }) {
                    MediaItemCard(item: item, shape: shape)
                }
            }
        }
        .padding(.horizontal, 80)
        .lineupFocusRegion()
    }

    private var peopleShelf: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("People")
                .font(.inter(30, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 32) {
                    ForEach(people) { person in
                        personCard(person)
                            .frame(width: 210)
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    private func personCard(_ person: SiloSearchPerson) -> some View {
        TVSelectable(scale: LineupStyle.cardLift, fillRadius: 22, action: { pushedPerson = person }) {
            VStack(spacing: 14) {
                AsyncImage(url: person.photoURL) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Color.white.opacity(0.08)
                            Image(systemName: "person.fill")
                                .font(.system(size: 48, weight: .light))
                                .foregroundStyle(Color.white.opacity(0.35))
                        }
                    }
                }
                .frame(width: 170, height: 170)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1.2))

                Text(person.name)
                    .font(.inter(21, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
        }
    }

    private func performSearch(_ raw: String) async {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            searchedTerm = ""
            movies = []
            shows = []
            audiobooks = []
            ebooks = []
            people = []
            searching = false
            return
        }
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }

        searching = true
        searchedTerm = term

        async let videoTask = (try? client.search(userID: profile.userID, query: term, types: ["Movie", "Series"])) ?? []
        async let booksTask = (try? client.search(userID: profile.userID, query: term, types: ["Audiobook"])) ?? []
        async let ebooksTask = (try? client.search(userID: profile.userID, query: term, types: ["Ebook"])) ?? []
        async let peopleTask = client.searchPeople(query: term, limit: 24)

        let (videos, books, foundEbooks, foundPeople) = await (videoTask, booksTask, ebooksTask, peopleTask)
        guard !Task.isCancelled else { return }

        let taggedVideos = videos.map { $0.servedBy(profile.id) }
        let taggedBooks = books.map { $0.servedBy(profile.id) }
        let taggedEbooks = foundEbooks.map { $0.servedBy(profile.id) }

        movies = taggedVideos.filter { $0.type == "Movie" }
        shows = taggedVideos.filter { $0.type == "Series" || $0.type == "Episode" || $0.type == "Season" }
        audiobooks = taggedBooks
        ebooks = taggedEbooks
        people = foundPeople
        searching = false
    }
}

// MARK: - Silo Person Credits Screen (tvOS)

private struct TVSiloSearchPersonScreen: View {
    let profile: MediaServerProfile
    let client: SiloClient
    let person: SiloSearchPerson

    @State private var items: [MediaItem] = []
    @State private var loading = true
    @State private var pushed: MediaItem?

    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 290), spacing: 40, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(spacing: 28) {
                    AsyncImage(url: person.photoURL) { phase in
                        if case .success(let img) = phase { img.resizable().scaledToFill() }
                        else { Color.white.opacity(0.08) }
                    }
                    .frame(width: 140, height: 140)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(person.name)
                            .font(.inter(44, .black))
                            .foregroundStyle(.white)
                        Text(loading ? "Loading titles…" : "\(items.count) \(items.count == 1 ? "title" : "titles") on \(profile.name)")
                            .font(.inter(22, .semibold))
                            .foregroundStyle(LineupPanelStyle.quiet)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.top, 40)

                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                } else if items.isEmpty {
                    Text("No titles found for \(person.name) on \(profile.name).")
                        .font(.inter(24)).foregroundStyle(LineupPanelStyle.quiet)
                        .frame(maxWidth: .infinity).padding(.vertical, 80)
                } else {
                    LazyVGrid(columns: columns, spacing: 48) {
                        ForEach(items, id: \.libraryKey) { item in
                            TVSelectable(drawsFocusChrome: false, action: { pushed = item }) {
                                MediaItemCard(item: item, shape: item.isAudiobook ? .square : .poster)
                            }
                        }
                    }
                    .padding(.horizontal, 80)
                    .lineupFocusRegion()
                }
            }
            .padding(.bottom, 90)
        }
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationDestination(item: $pushed) { item in
            MediaBrowseDestination(item: item)
                .environment(\.mediaStreamScope, profile.id)
        }
        .task {
            loading = true
            let video = (try? await client.search(userID: profile.userID, query: person.name, types: ["Movie", "Series", "Audiobook", "Ebook"])) ?? []
            items = video.map { $0.servedBy(profile.id) }
            loading = false
        }
    }
}

// MARK: - Silo Audiobook Groups Grid & Group Books (Authors / Narrators / Series)

struct TVAudiobookGroupsGrid: View {
    let client: SiloClient
    let profileID: UUID
    let libraryID: String
    let groupBy: SiloAudiobookGroupBy
    let open: (SiloAudiobookGroup) -> Void

    @State private var groups: [SiloAudiobookGroup] = []
    @State private var loading = true
    @State private var failure: String?

    private let columns = [GridItem(.adaptive(minimum: 340, maximum: 420), spacing: 36, alignment: .top)]

    var body: some View {
        Group {
            if loading && groups.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
            } else if let failure, groups.isEmpty {
                TVSiloStatus(message: failure) { Task { await load() } }
            } else if groups.isEmpty {
                TVSiloStatus(message: "No \(groupBy.title.lowercased()) found in this library.")
            } else {
                LazyVGrid(columns: columns, spacing: 32) {
                    ForEach(groups) { group in
                        TVSelectable(scale: LineupStyle.cardLift, fillRadius: 22, action: { open(group) }) {
                            HStack(spacing: 20) {
                                AsyncImage(url: group.posterURLs.first) { phase in
                                    if case .success(let img) = phase { img.resizable().scaledToFill() }
                                    else {
                                        ZStack {
                                            Color.white.opacity(0.08)
                                            Image(systemName: groupBy.symbol)
                                                .font(.system(size: 30, weight: .semibold))
                                                .foregroundStyle(Color.white.opacity(0.45))
                                        }
                                    }
                                }
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(group.name)
                                        .font(.inter(24, .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    Text("\(group.itemCount) \(group.itemCount == 1 ? "book" : "books") · \(SiloAudiobookTimeline.formatDuration(group.totalDurationSeconds))")
                                        .font(.inter(18, .semibold))
                                        .foregroundStyle(LineupPanelStyle.quiet)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(18)
                            .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                            )
                        }
                    }
                }
                .padding(.horizontal, 80)
                .lineupFocusRegion()
            }
        }
        .task(id: "\(libraryID)|\(groupBy.rawValue)") {
            await load()
        }
    }

    private func load() async {
        loading = true; failure = nil
        do {
            groups = try await client.audiobookGroups(libraryID: libraryID, groupBy: groupBy)
        } catch {
            failure = error.localizedDescription
        }
        loading = false
    }
}

struct TVAudiobookGroupBooksScreen: View {
    let client: SiloClient
    let profileID: UUID
    let libraryID: String
    let group: SiloAudiobookGroup

    @State private var books: [MediaItem] = []
    @State private var loading = true
    @State private var pushed: MediaItem?

    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 290), spacing: 40, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.groupBy.title.uppercased())
                        .font(.inter(16, .heavy)).tracking(1.4)
                        .foregroundStyle(LineupStyle.highlight)
                    Text(group.name)
                        .font(.inter(44, .black))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 80)
                .padding(.top, 40)

                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                } else {
                    LazyVGrid(columns: columns, spacing: 48) {
                        ForEach(books, id: \.libraryKey) { book in
                            TVSelectable(drawsFocusChrome: false, action: { pushed = book }) {
                                MediaItemCard(item: book, shape: .square)
                            }
                        }
                    }
                    .padding(.horizontal, 80)
                    .lineupFocusRegion()
                }
            }
            .padding(.bottom, 90)
        }
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationDestination(item: $pushed) { book in
            TVAudiobookDetailView(item: book)
                .environment(\.mediaStreamScope, profileID)
        }
        .task {
            loading = true
            let loaded = (try? await client.audiobooksInGroup(libraryID: libraryID, groupBy: group.groupBy, name: group.name)) ?? []
            books = loaded.map { $0.servedBy(profileID) }
            loading = false
        }
    }
}
#endif
