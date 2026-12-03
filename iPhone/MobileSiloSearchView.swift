import SwiftUI

/// Dedicated search screen scoped exclusively to a single Silo server.
/// Queries Movies, TV Shows, Audiobooks, and People directly from Silo v2 and
/// presents results cleanly categorized with filter pills and section counts.
struct MobileSiloSearchScreen: View {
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
    @State private var error: String?
    @State private var pushedItem: MediaItem?
    @State private var pushedPerson: MobileSiloPersonRoute?
    @FocusState private var searchFocused: Bool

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

    private let gridColumns = MobileServerLibraryGrid.columns

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                searchBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if !searchedTerm.isEmpty {
                    categoryChips
                }

                contentBody
            }
            .padding(.bottom, 150)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .mobileLibraryGround()
        .navigationTitle("Search \(profile.name)")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushedItem) { item in
            MediaBrowseDestination(item: item)
                .environment(\.mediaStreamScope, profile.id)
        }
        .navigationDestination(item: $pushedPerson) { route in
            MobileSiloPersonScreen(route: route)
                .environment(\.mediaStreamScope, profile.id)
        }
        .environment(\.mediaStreamScope, profile.id)
        .task(id: query) {
            await performSearch(query)
        }
        .onAppear {
            if query.isEmpty {
                searchFocused = true
            }
        }
    }

    // MARK: - Search Input & Category Chips

    private var searchBar: some View {
        HStack(spacing: 10) {
            MediaServerLogo(brand: .silo)
                .frame(width: 18, height: 18)

            TextField(
                text: $query,
                prompt: Text("Movies, shows, books, people…").foregroundStyle(LineupPresentationStyle.secondary)
            ) {
                Text("Search \(profile.name)")
            }
            .font(.inter(16, .medium))
            .foregroundStyle(.white)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($searchFocused)

            if searching {
                ProgressView()
                    .controlSize(.small)
                    .tint(LineupStyle.highlight)
            } else if !query.isEmpty {
                Button {
                    query = ""
                    selectedCategory = nil
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(LineupPresentationStyle.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(searchFocused ? LineupStyle.highlight.opacity(0.45) : LineupPresentationStyle.border, lineWidth: 1)
        )
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(nil, title: "All", symbol: "square.grid.2x2", count: totalCount)
                ForEach(Category.allCases) { kind in
                    filterChip(kind, title: kind.title, symbol: kind.symbol, count: count(for: kind))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func filterChip(_ kind: Category?, title: String, symbol: String, count: Int) -> some View {
        let active = selectedCategory == kind
        return Button {
            withAnimation(.easeOut(duration: 0.18)) {
                selectedCategory = kind
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(active ? LineupStyle.highlight : LineupPresentationStyle.text)
                Text(title)
                    .font(.inter(13, active ? .bold : .semibold))
                    .foregroundStyle(active ? Color.white : LineupPresentationStyle.text)
                Text("\(count)")
                    .font(.interDigits(11, .heavy))
                    .foregroundStyle(active ? LineupStyle.highlight : LineupPresentationStyle.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(active ? LineupStyle.highlight.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(active ? LineupStyle.highlight.opacity(0.18) : LineupPresentationStyle.card, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? LineupStyle.highlight.opacity(0.65) : LineupPresentationStyle.border, lineWidth: active ? 1 : 0.8))
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - Results Body

    @ViewBuilder
    private var contentBody: some View {
        if searchedTerm.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupPresentationStyle.secondary)
                Text("Search \(profile.name)")
                    .font(.inter(18, .bold))
                    .foregroundStyle(.white)
                Text("Find movies, TV shows, audiobooks, eBooks, and people on this Silo server alone.")
                    .font(.inter(14))
                    .foregroundStyle(LineupPresentationStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 56)
        } else if searching && totalCount == 0 {
            HStack(spacing: 12) {
                ProgressView().tint(LineupStyle.highlight)
                Text("Searching \(profile.name)…")
                    .font(.inter(15, .semibold))
                    .foregroundStyle(LineupPresentationStyle.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 52)
        } else if let error, totalCount == 0 {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(LineupPresentationStyle.secondary)
                Text(error)
                    .font(.inter(14.5))
                    .foregroundStyle(LineupPresentationStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else if let selectedCategory {
            singleCategoryView(selectedCategory)
        } else if totalCount == 0 {
            emptyState("No results on \(profile.name) for “\(searchedTerm)”")
        } else {
            allCategorizedSections
        }
    }

    @ViewBuilder
    private var allCategorizedSections: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            if !movies.isEmpty {
                sectionCard(category: .movies, count: movies.count) {
                    horizontalMediaShelf(movies, shape: .poster)
                }
            }
            if !shows.isEmpty {
                sectionCard(category: .shows, count: shows.count) {
                    horizontalMediaShelf(shows, shape: .poster)
                }
            }
            if !audiobooks.isEmpty {
                sectionCard(category: .audiobooks, count: audiobooks.count) {
                    horizontalMediaShelf(audiobooks, shape: .square)
                }
            }
            if !ebooks.isEmpty {
                sectionCard(category: .ebooks, count: ebooks.count) {
                    horizontalMediaShelf(ebooks, shape: .poster)
                }
            }
            if !people.isEmpty {
                sectionCard(category: .people, count: people.count) {
                    horizontalPeopleShelf(people)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func singleCategoryView(_ category: Category) -> some View {
        switch category {
        case .movies:
            if movies.isEmpty { emptyState("No movies for “\(searchedTerm)”") }
            else { mediaGrid(movies, shape: .poster) }
        case .shows:
            if shows.isEmpty { emptyState("No TV shows for “\(searchedTerm)”") }
            else { mediaGrid(shows, shape: .poster) }
        case .audiobooks:
            if audiobooks.isEmpty { emptyState("No audiobooks for “\(searchedTerm)”") }
            else { mediaGrid(audiobooks, shape: .square) }
        case .ebooks:
            if ebooks.isEmpty { emptyState("No eBooks for “\(searchedTerm)”") }
            else { mediaGrid(ebooks, shape: .poster) }
        case .people:
            if people.isEmpty { emptyState("No people for “\(searchedTerm)”") }
            else { peopleGrid(people) }
        }
    }

    private func sectionCard<Content: View>(category: Category, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: category.symbol)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .frame(width: 24, height: 24)
                    .background(LineupStyle.highlight.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(category.title)
                    .font(.inter(16, .heavy))
                    .foregroundStyle(.white)
                Text("\(count)")
                    .font(.interDigits(11, .bold))
                    .foregroundStyle(LineupPresentationStyle.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: Capsule())
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        selectedCategory = category
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("See All")
                            .font(.inter(13, .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(LineupPresentationStyle.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            content()
                .padding(.bottom, 14)
        }
        .lineupPresentationSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func horizontalMediaShelf(_ items: [MediaItem], shape: MediaArtShape) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items, id: \.libraryKey) { item in
                    Button {
                        pushedItem = item
                    } label: {
                        MediaItemCard(item: item, shape: shape)
                            .frame(width: 124)
                    }
                    .buttonStyle(MobileCardButtonStyle())
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func mediaGrid(_ items: [MediaItem], shape: MediaArtShape) -> some View {
        LazyVGrid(columns: gridColumns, spacing: 20) {
            ForEach(items, id: \.libraryKey) { item in
                Button {
                    pushedItem = item
                } label: {
                    MediaItemCard(item: item, shape: shape)
                }
                .buttonStyle(MobileCardButtonStyle())
            }
        }
        .padding(.horizontal, 16)
    }

    private func horizontalPeopleShelf(_ people: [SiloSearchPerson]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(people) { person in
                    personCard(person)
                        .frame(width: 86)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func peopleGrid(_ people: [SiloSearchPerson]) -> some View {
        let columns = [GridItem(.adaptive(minimum: 88, maximum: 120), spacing: 14, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 18) {
            ForEach(people) { person in
                personCard(person)
            }
        }
        .padding(.horizontal, 16)
    }

    private func personCard(_ person: SiloSearchPerson) -> some View {
        Button {
            pushedPerson = MobileSiloPersonRoute(profileID: profile.id, personID: person.id, name: person.name)
        } label: {
            VStack(spacing: 8) {
                MobileAudiobookCoverImage(url: person.photoURL, pixels: 220, fallbackSymbol: "person.fill")
                    .frame(width: 72, height: 72)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(LineupPresentationStyle.border, lineWidth: 1))

                Text(person.name)
                    .font(.inter(12.5, .semibold))
                    .foregroundStyle(LineupPresentationStyle.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .buttonStyle(MobileCardButtonStyle())
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(LineupPresentationStyle.secondary)
            Text(text)
                .font(.inter(15, .semibold))
                .foregroundStyle(LineupPresentationStyle.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 52)
    }

    // MARK: - Query Execution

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
            error = nil
            return
        }

        do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
        guard !Task.isCancelled else { return }

        searchedTerm = term
        searching = true
        error = nil

        let userID = profile.userID
        let serverID = profile.id
        let siloClient = client

        func fetchVideos() async -> Result<[MediaItem], Error> {
            do {
                let items = try await siloClient.search(userID: userID, query: term, types: ["Movie", "Series"])
                return .success(items.map { $0.servedBy(serverID) })
            } catch {
                return .failure(error)
            }
        }
        func fetchAudiobooks() async -> [MediaItem] {
            let items = (try? await siloClient.search(userID: userID, query: term, types: ["Audiobook"])) ?? []
            return items.map { $0.servedBy(serverID) }
        }
        func fetchEbooks() async -> [MediaItem] {
            let items = (try? await siloClient.search(userID: userID, query: term, types: ["Ebook"])) ?? []
            return items.map { $0.servedBy(serverID) }
        }

        async let videoTask = fetchVideos()
        async let bookTask = fetchAudiobooks()
        async let ebookTask = fetchEbooks()
        async let peopleTask = siloClient.searchPeople(query: term, limit: 20)

        let (videoResult, foundBooks, foundEbooks, foundPeople) = await (videoTask, bookTask, ebookTask, peopleTask)
        guard !Task.isCancelled else { return }

        switch videoResult {
        case .success(let items):
            movies = items.filter { $0.type == "Movie" }
            shows = items.filter { $0.type == "Series" }
        case .failure(let err):
            movies = []
            shows = []
            if foundBooks.isEmpty && foundEbooks.isEmpty && foundPeople.isEmpty && !MediaLibrary.isCancellation(err) {
                error = err.localizedDescription
            }
        }
        audiobooks = foundBooks
        ebooks = foundEbooks
        people = foundPeople
        searching = false
    }
}
