import Foundation

/// A Jellyfin server, or an Emby one.
///
/// Emby's API is the one Jellyfin grew from. What differs for a client is
/// where it lives -- under /emby on the server -- and that Emby reads the
/// client's description from its own header name, so one client serves both.
struct JellyfinClient: Sendable {
    let serverURL: URL
    let accessToken: String?
    let deviceID: String
    let software: MediaServerBrand
    /// The signed-in user, for the one request Emby wants told whose it is.
    let userID: String?
    private let session: URLSession

    init(serverURL: String, accessToken: String? = nil, deviceID: String,
         software: MediaServerBrand = .jellyfin, userID: String? = nil,
         session: URLSession = .shared) throws {
        guard let url = Self.address(from: serverURL) else {
            throw JellyfinError.invalidServer
        }
        self.serverURL = url
        self.accessToken = accessToken
        self.deviceID = deviceID
        self.software = software
        self.userID = userID
        self.session = session
    }

    /// Where the API is on the server: Emby keeps it under /emby.
    private var apiPrefix: String { software == .emby ? "emby/" : "" }

    /// What somebody typed, as an address to call.
    ///
    /// The scheme is supplied when it is missing, which is most of the time on
    /// a television: a Jellyfin server is "192.168.1.50:8096" to the person who
    /// set it up, and nobody types "http://" on a remote if they can help it.
    /// Without it `URL` reads the host as the scheme -- "192.168.1.50" -- and
    /// the address is rejected as unreadable, which is what it did.
    ///
    /// Plain http, because that is what a server on a home network answers on
    /// and this is the address of a box down the hall far more often than it is
    /// a public host. Anyone who needs TLS types it and is believed.
    static func address(from typed: String) -> URL? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let candidate = URL(string: trimmed)
        let scheme = candidate?.scheme?.lowercased()
        if let candidate, let scheme, ["http", "https"].contains(scheme), candidate.host != nil {
            return candidate
        }
        // Anything else is treated as a bare address. A scheme that is neither
        // http nor https is not honoured -- "192.168.1.50:8096" parses as one,
        // and it is a host and a port.
        guard let url = URL(string: "http://" + trimmed), url.host != nil else { return nil }
        return url
    }

    func authenticate(username: String, password: String) async throws -> JellyfinAuthenticationResponse {
        var request = try request(path: "users/authenticatebyname", method: "POST")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        return try await send(request)
    }

    func publicUsers() async throws -> [JellyfinAuthenticationResponse.User] {
        try await send(try request(path: "Users/Public"))
    }

    func profileImageURL(userID: String, tag: String?, info: MediaServerPublicInfo?,
                         tryUnlistedUser: Bool = false) -> URL? {
        guard (tag?.isEmpty == false || tryUnlistedUser), !userID.isEmpty,
              userID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        let legacy = info?.kind == .jellyfin && info?.version.map {
            $0.compare("10.9", options: .numeric) == .orderedAscending
        } == true
        var query = tag.map { [URLQueryItem(name: "tag", value: $0)] } ?? []
        // The user-specific path also works before sign-in, when the picker
        // doesn't know the server flavor yet. AIO's /UserImage is generic.
        if info == nil || info?.kind == .aiostreams || legacy {
            return authenticatedURL(path: "Users/\(userID)/Images/Primary", query: query)
        }
        query.append(URLQueryItem(name: "userId", value: userID))
        return authenticatedURL(path: "UserImage", query: query)
    }

    struct HouseholdUser: Decodable, Identifiable, Sendable {
        enum Secret: String, Decodable, Sendable { case pin, password, passwordPin = "password-pin" }
        let user: JellyfinAuthenticationResponse.User
        let needs: Secret?
        var id: String { user.id }
    }

    func householdUsers() async throws -> [HouseholdUser] {
        try await send(try request(path: "AIOStreams/Users"))
    }

    func switchHouseholdUser(id: String, secret: String) async throws -> JellyfinAuthenticationResponse {
        try await send(try request(path: "AIOStreams/Token", method: "POST", body: ["UserId": id, "Pw": secret]))
    }

    struct QuickConnectChallenge: Decodable {
        let code: String
        let secret: String
        enum CodingKeys: String, CodingKey { case code = "Code", secret = "Secret" }
    }

    func beginQuickConnect() async throws -> QuickConnectChallenge {
        let enabled: Bool = try await send(try request(path: "QuickConnect/Enabled"))
        guard enabled else { throw MediaIntegrationError.unavailable("Quick Connect is disabled on this server.") }
        let challenge: QuickConnectChallenge = try await send(try request(path: "QuickConnect/Initiate", method: "POST"))
        guard !challenge.code.isEmpty, !challenge.secret.isEmpty else { throw JellyfinError.invalidResponse }
        return challenge
    }

    func quickConnectAuthentication(secret: String) async throws -> JellyfinAuthenticationResponse? {
        struct Status: Decodable {
            let authenticated: Bool
            enum CodingKeys: String, CodingKey { case authenticated = "Authenticated" }
        }
        let status: Status
        do {
            var poll = try request(path: "QuickConnect/Connect", query: [URLQueryItem(name: "secret", value: secret)])
            poll.cachePolicy = .reloadIgnoringLocalCacheData
            status = try await send(poll)
        } catch JellyfinError.server(404) {
            throw MediaIntegrationError.unavailable("This code expired. Start Quick Connect again.")
        }
        guard status.authenticated else { return nil }
        try Task.checkCancellation()
        return try await send(try request(path: "Users/AuthenticateWithQuickConnect", method: "POST",
                                          body: ["Secret": secret]))
    }

    func views(userID: String) async throws -> [MediaItem] {
        let response: JellyfinItemsResponse = try await send(try request(path: "users/\(userID)/views"))
        return response.items
    }

    /// The libraries a server marks as holding collections. An AIOStreams
    /// server marks each catalog of collections this way -- film series,
    /// streaming services, its own picks -- so their collections can be
    /// listed one library at a time instead of by asking for everything.
    func collectionLibraryIDs(userID: String) async throws -> [String] {
        struct Library: Decodable {
            let id: String
            let collectionType: String?
            enum CodingKeys: String, CodingKey { case id = "Id", collectionType = "CollectionType" }
        }
        struct Libraries: Decodable {
            let items: [Library]
            enum CodingKeys: String, CodingKey { case items = "Items" }
        }
        let response: Libraries = try await send(try request(path: "users/\(userID)/views"))
        return response.items.filter { $0.collectionType?.lowercased() == "boxsets" }.map(\.id)
    }

    // Everything a shelf card, a show page and an episode card between them need.
    // Asked for once, so no screen has to go back for a second round.
    static let fields = "Overview,Genres,OfficialRating,CommunityRating,CriticRating,"
        + "RunTimeTicks,PremiereDate,PrimaryImageAspectRatio,ProductionYear,ChildCount,"
        + "People,Studios,ProductionLocations,Tags,RemoteTrailers,SeriesId,ProviderIds"
    /// What a card and a match need, for `allTitles`: a large library's cast,
    /// crew, studios and trailers can run to hundreds of megabytes, more than
    /// Apple TV lets an app hold. A title's page asks for the rest when it opens.
    static let titleFields = "Overview,Genres,OfficialRating,CommunityRating,CriticRating,"
        + "RunTimeTicks,PremiereDate,PrimaryImageAspectRatio,ProductionYear,ChildCount,"
        + "SeriesId,ProviderIds"

    func items(userID: String, parentID: String,
               sortBy: String = "SortName", limit: Int = 40) async throws -> [MediaItem] {
        try await items(userID: userID, parentID: parentID, sortBy: sortBy, limit: limit, genre: nil)
    }

    func items(userID: String, parent: MediaItem, sortBy: String, limit: Int) async throws -> [MediaItem] {
        try await items(userID: userID, parent: parent, sortBy: sortBy, limit: limit, filter: .all)
    }

    func items(userID: String, parent: MediaItem, sortBy: String, limit: Int, filter: CatalogMediaFilter) async throws -> [MediaItem] {
        var genre: String?
        if parent.serverExtensions?.genreRequired == true {
            let choices: JellyfinItemsResponse = try await send(try request(path: "genres", query: [
                URLQueryItem(name: "ParentId", value: parent.id), URLQueryItem(name: "UserId", value: userID)]))
            // "None" is the catalog's explicit all-genres value. Sending an
            // invented "All" (or no genre) makes required-genre catalogs empty.
            genre = choices.items.first { $0.name.caseInsensitiveCompare("None") == .orderedSame }?.id
                ?? choices.items.first?.id
            guard genre != nil else { return [] }
        }
        return try await items(userID: userID, parentID: parent.id, sortBy: sortBy, limit: limit, genre: genre, filter: filter)
    }

    private func items(userID: String, parentID: String, sortBy: String, limit: Int, genre: String?,
                       filter: CatalogMediaFilter = .all) async throws -> [MediaItem] {
        var query = [
            URLQueryItem(name: "ParentId", value: parentID),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: "Ascending")
        ]
        if let genre { query.append(URLQueryItem(name: "GenreIds", value: genre)) }
        if let type = filter.itemType { query.append(URLQueryItem(name: "IncludeItemTypes", value: type)) }
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query))
        return filter.apply(to: response.items)
    }

    /// Every collection on the server, whether or not it is promoted.
    ///
    /// A Nullfin addon catalog is imported as a collection and left unpromoted,
    /// and the views route filters on exactly that flag -- so an addon catalog
    /// is a BoxSet that `views` structurally cannot return, however many addons
    /// are attached. Asking for BoxSets is how a client reaches them. The flag
    /// itself is server-side only and no query of ours can set it either way.
    ///
    /// A stock Jellyfin server answers the same request with its own
    /// collections, which belong in the same list.
    /// Every collection, in pages, rather than the first page and a hope.
    ///
    /// A server that has imported a lot of catalogs has a lot of BoxSets, and
    /// they come back sorted by name — so a collection whose name sorts late
    /// falls off the end of a single capped request and is invisible to
    /// everything downstream: the shelf picker, the library tab, and the wait
    /// that watches for a newly imported catalog to appear.
    func allCollections(userID: String, pageSize: Int = 200, maxPages: Int = 25) async throws -> [MediaItem] {
        var all: [MediaItem] = []
        var seen: Set<String> = []
        for page in 0..<maxPages {
            let batch = try await collections(userID: userID, limit: pageSize,
                                              startIndex: page * pageSize)
            for item in batch where seen.insert(item.id).inserted { all.append(item) }
            if batch.count < pageSize { break }
        }
        return all
    }

    func collections(userID: String, limit: Int = 200, startIndex: Int = 0) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "IncludeItemTypes", value: "BoxSet"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query))
        return response.items
    }

    /// The complete episode order for a show in one request. This is used by
    /// local Continue Watching progression and deliberately includes later
    /// seasons, so finishing a finale can advance into the next season.
    func episodes(userID: String, seriesID: String) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "ParentId", value: seriesID),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
            URLQueryItem(name: "Limit", value: "10000"),
            URLQueryItem(name: "SortBy", value: "ParentIndexNumber,IndexNumber"),
            URLQueryItem(name: "SortOrder", value: "Ascending")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query, timeout: 30))
        return LocalEpisodeProgressionPolicy.ordered(response.items)
    }

    /// Movies and shows in the server, including provider ids. MDBList shelves
    /// use this one index to resolve a whole discovery list without issuing a
    /// separate server search for every title.
    func allTitles(userID: String, pageSize: Int = 500, maxPages: Int = 50) async throws -> [MediaItem] {
        var all: [MediaItem] = []
        var seen: Set<String> = []
        for page in 0..<maxPages {
            let query = [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                URLQueryItem(name: "Fields", value: Self.titleFields),
                URLQueryItem(name: "ImageTypeLimit", value: "1"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
                URLQueryItem(name: "Limit", value: String(pageSize)),
                URLQueryItem(name: "StartIndex", value: String(page * pageSize)),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending")
            ]
            let response: JellyfinItemsResponse = try await send(
                try request(path: "users/\(userID)/items", query: query))
            for item in response.items where seen.insert(item.id).inserted { all.append(item) }
            if response.items.count < pageSize { break }
        }
        return all
    }

    // MARK: - Nullfin addons
    //
    // These four routes are Nullfin's own and are administrator-only -- the
    // server asks for nothing more than the account's admin flag, which the
    // person who set the server up has. A stock Jellyfin server answers 404
    // and a non-admin account 401, and either way the caller falls back to
    // offering only what is already imported.

    func addons() async throws -> [NullfinAddon] {
        try await send(try request(path: "addons"))
    }

    func addonCatalogs(addonID: String) async throws -> [NullfinCatalog] {
        try await send(try request(path: "addons/\(addonID)/catalogs"))
    }

    /// Switch a catalog on or off for import. The route takes a batch; this
    /// sends the one catalog, and leaves max items and tags alone by omitting
    /// them, which the server reads as "keep what is there".
    func setCatalog(addonID: String, catalogID: String, enabled: Bool) async throws {
        var request = try request(path: "addons/\(addonID)/catalogs", method: "POST")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: [["catalogId": catalogID, "enabled": enabled]])
        try await sendIgnoringBody(request)
    }

    /// Ask the server to import every enabled catalog. Switching a catalog on
    /// only records the choice; nothing exists to browse until this has run.
    func refreshLibrary() async throws {
        try await sendIgnoringBody(try request(path: "library/refresh", method: "POST"))
    }

    /// Details need metadata, not playback sources. Nullfin interprets an
    /// omitted Fields query as a request to resolve stream addons as well,
    /// which can hold up the page. PlaybackInfo requests sources at Play.
    /// Keep the timeout for servers that build new catalog items on demand.
    func item(userID: String, itemID: String) async throws -> MediaItem {
        try await send(try request(path: "users/\(userID)/items/\(itemID)", query: [
            URLQueryItem(name: "Fields", value: Self.fields)
        ], timeout: 40))
    }

    private static let missingItems = MissingItems()

    /// Only a lookup of library items and shows is remembered: never a
    /// sign-in, Quick Connect, or a playback report. The key is the request
    /// without its access token.
    static func rememberedMissingKey(for request: URLRequest) -> String? {
        guard (request.httpMethod ?? "GET").uppercased() == "GET", let url = request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.path.lowercased()
        guard path.contains("/items") || path.contains("/shows/") else { return nil }
        parts.queryItems = parts.queryItems?.filter { $0.name.lowercased() != "api_key" }
        return parts.string
    }

    /// Titles a server answered 404 for, each kept six hours, and kept
    /// across launches: a memory that lasted only while the app was open
    /// still asked for every one of them again at each launch. Off under
    /// tests, whose stand-in servers answer 404 for anything they do not
    /// expect: one test's answer must never stand for another's.
    private final class MissingItems: @unchecked Sendable {
        private static let storeKey = "Lineup.missingServerItems.v1"
        private static let persists = NSClassFromString("XCTestCase") == nil
        private var until: [String: Date]
        private let lock = NSLock()

        init() {
            let saved = Self.persists
                ? UserDefaults.standard.dictionary(forKey: Self.storeKey) as? [String: Date] ?? [:] : [:]
            until = saved.filter { $0.value > Date() }
        }

        func contains(_ key: String) -> Bool {
            guard Self.persists else { return false }
            lock.lock(); defer { lock.unlock() }
            guard let date = until[key] else { return false }
            if date > Date() { return true }
            until[key] = nil
            return false
        }

        func insert(_ key: String) {
            guard Self.persists else { return }
            lock.lock(); defer { lock.unlock() }
            until[key] = Date().addingTimeInterval(6 * 60 * 60)
            let now = Date()
            until = until.filter { $0.value > now }
            if until.count > 2000, let cut = until.values.sorted().dropLast(2000).last {
                until = until.filter { $0.value > cut }
            }
            if Self.persists { UserDefaults.standard.set(until, forKey: Self.storeKey) }
        }
    }

    func similarItems(userID: String, itemID: String) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "Limit", value: "16")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "items/\(itemID)/similar", query: query))
        return response.items
    }

    func libraryCounts(userID: String) async throws -> MediaLibraryCounts {
        async let movies = itemCount(userID: userID, type: "Movie")
        async let shows = itemCount(userID: userID, type: "Series")
        async let episodes = itemCount(userID: userID, type: "Episode")
        let movieCount = try await movies
        let showCount = try await shows
        let episodeCount = try await episodes
        return MediaLibraryCounts(movies: movieCount, shows: showCount,
            episodes: episodeCount)
    }

    private func itemCount(userID: String, type: String) async throws -> Int {
        let query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: type),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Limit", value: "1")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query))
        guard let count = response.totalRecordCount else { throw JellyfinError.invalidResponse }
        return count
    }

    // The server already knows where a viewer is up to in a series, and it is a
    // better answer than any guess made from which episodes are marked played.
    func nextUp(userID: String, seriesID: String) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "userId", value: userID),
            URLQueryItem(name: "seriesId", value: seriesID),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "Limit", value: "1")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "shows/nextup", query: query))
        return response.items
    }

    // A Nullfin extension. Jellyfin has no such route and answers 404, which is
    // why the caller treats any failure as "this server has no extra scores".
    func itemMetrics(itemID: String) async throws -> [MediaMetric] {
        let response: MediaMetricsResponse = try await send(
            try request(path: "remux/metrics/\(itemID)"))
        return response.metrics
    }

    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {
        try await sendIgnoringBody(
            try request(path: "users/\(userID)/favoriteitems/\(itemID)",
                method: isFavorite ? "POST" : "DELETE"))
    }

    // MARK: - Watch progress, shared with every app on the server

    /// One report of what is playing and where, as Jellyfin's session API
    /// takes it. A server keeps resume points and watched state from these,
    /// so whatever app the viewer opens next picks up where they were.
    struct PlaybackReport: Encodable, Sendable {
        let itemID: String
        let mediaSourceID: String?
        let playSessionID: String
        let positionTicks: Int64
        let isPaused: Bool
        var eventName: String? = nil

        enum CodingKeys: String, CodingKey {
            case itemID = "ItemId", mediaSourceID = "MediaSourceId", playSessionID = "PlaySessionId"
            case positionTicks = "PositionTicks", isPaused = "IsPaused", eventName = "EventName"
            case canSeek = "CanSeek", playMethod = "PlayMethod"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(itemID, forKey: .itemID)
            try container.encodeIfPresent(mediaSourceID, forKey: .mediaSourceID)
            try container.encode(playSessionID, forKey: .playSessionID)
            try container.encode(positionTicks, forKey: .positionTicks)
            try container.encode(isPaused, forKey: .isPaused)
            try container.encodeIfPresent(eventName, forKey: .eventName)
            try container.encode(true, forKey: .canSeek)
            // Lineup plays the file as the server offers it.
            try container.encode("DirectPlay", forKey: .playMethod)
        }
    }

    func reportPlaybackStarted(_ report: PlaybackReport) async throws {
        try await sendIgnoringBody(try request(path: "sessions/playing", method: "POST", body: report))
    }

    func reportPlaybackProgress(_ report: PlaybackReport) async throws {
        try await sendIgnoringBody(try request(path: "sessions/playing/progress", method: "POST", body: report))
    }

    func reportPlaybackStopped(_ report: PlaybackReport) async throws {
        try await sendIgnoringBody(try request(path: "sessions/playing/stopped", method: "POST", body: report))
    }

    /// What the viewer is part way through, by any app, newest first.
    func resumeItems(userID: String, limit: Int = 30) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "MediaTypes", value: "Video"),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items/resume", query: query))
        return response.items
    }

    /// The next episode of each show the viewer is watching, by any app.
    func nextUpEpisodes(userID: String, limit: Int = 30) async throws -> [MediaItem] {
        let query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb")
        ]
        let response: JellyfinItemsResponse = try await send(try request(path: "shows/nextup", query: query))
        return response.items
    }

    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {
        try await sendIgnoringBody(
            try request(path: "users/\(userID)/playeditems/\(itemID)",
                method: isPlayed ? "POST" : "DELETE"))
    }

    /// What the server says about itself to anyone, signed in or not. Remux
    /// and AIOStreams each say here which of them they are.
    func publicInfo() async throws -> MediaServerPublicInfo {
        try await send(try request(path: "system/info/public", timeout: 15))
    }

    /// Items by their ids, as a list.
    ///
    /// A list rather than one item route per id because a list is how a
    /// server is asked about an item without being made to look up its
    /// streams too: AIOStreams resolves streams for the item route and for no
    /// list that leaves MediaSources out of its fields.
    func items(userID: String, ids: [String]) async throws -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        let query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Ids", value: ids.joined(separator: ",")),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query, timeout: 30))
        return response.items
    }

    /// Items holding any of these IMDb, TMDB or TVDB ids, keyed by provider:
    /// Emby's AnyProviderIdEquals, which Remux answers from what it holds.
    ///
    /// A server without the filter ignores it and answers with whatever of
    /// those types comes first, so what comes back is only ever a candidate.
    func items(userID: String, providerIDs: [String: String], types: [String]) async throws -> [MediaItem] {
        let names = ["imdb": "Imdb", "tmdb": "Tmdb", "tvdb": "Tvdb"]
        let tokens = providerIDs.sorted { $0.key < $1.key }.compactMap { provider, value in
            names[provider].map { "\($0).\(value)" }
        }
        guard !tokens.isEmpty else { return [] }
        let query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "AnyProviderIdEquals", value: tokens.joined(separator: ",")),
            URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
            URLQueryItem(name: "Limit", value: "20")
        ]
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: query, timeout: 30))
        return response.items
    }

    /// Search by name. `types` narrows it to what is being looked for, which
    /// a server that searches addons rather than a library answers faster:
    /// it asks only the catalogs of those types.
    func search(userID: String, query: String,
                types: [String] = ["Movie", "Series", "Episode", "Video"]) async throws -> [MediaItem] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !types.isEmpty else { return [] }
        let parameters = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "SearchTerm", value: value),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
            URLQueryItem(name: "Fields", value: Self.fields),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
            URLQueryItem(name: "Limit", value: "60")
        ]
        // A server can answer a search from its addons rather than its
        // library, which takes longer than reading a list.
        let response: JellyfinItemsResponse = try await send(
            try request(path: "users/\(userID)/items", query: parameters, timeout: 30))
        return response.items
    }

    func imageURL(itemID: String, type: String = "primary", maxWidth: Int = 600) -> URL? {
        authenticatedURL(path: "items/\(itemID)/images/\(type)", query: [
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "88")
        ])
    }

    func playbackURL(itemID: String) -> URL? {
        playbackURL(itemID: itemID, mediaSourceID: nil)
    }

    /// The streams for an item. The longest wait in the client, because a
    /// server that resolves streams through addons -- AIOStreams asking every
    /// one of its sources -- can take most of a minute to answer.
    func playbackInfo(itemID: String) async throws -> MediaPlaybackInfo {
        try await playbackInfo(itemID: itemID, options: MediaPlaybackRequest())
    }

    func playbackInfo(itemID: String, options: MediaPlaybackRequest) async throws -> MediaPlaybackInfo {
        // Emby works out which versions the user may play from the user it
        // is told; Jellyfin from the token.
        let query = software == .emby ? userID.map { [URLQueryItem(name: "UserId", value: $0)] } ?? [] : []
        var value = try request(path: "items/\(itemID)/playbackinfo", method: "POST", query: query, timeout: 60)
        value.httpBody = try JSONSerialization.data(withJSONObject: options.body)
        return try await send(value)
    }

    func playbackURL(itemID: String, mediaSourceID: String?) -> URL? {
        playbackURL(itemID: itemID, mediaSourceID: mediaSourceID, playSessionID: nil)
    }

    func playbackURL(itemID: String, mediaSourceID: String?, playSessionID: String?) -> URL? {
        var query = [URLQueryItem(name: "static", value: "true")]
        if let mediaSourceID { query.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceID)) }
        if let playSessionID, !playSessionID.isEmpty { query.append(URLQueryItem(name: "PlaySessionId", value: playSessionID)) }
        return authenticatedURL(path: "videos/\(itemID)/stream", query: query)
    }

    func seekPreview(userID: String, itemID: String, mediaSourceID: String) async throws -> MobileSeekPreviewSource? {
        guard software == .jellyfin, MobileSeekPreviewSource.versionKey(itemID) != nil,
              MobileSeekPreviewSource.versionKey(mediaSourceID) != nil else { return nil }
        let metadata = try request(path: "users/\(userID)/items/\(itemID)",
            query: [.init(name: "Fields", value: "Trickplay")], timeout: 6)
        let (data, response) = try await session.countedData(for: metadata)
        try Task.checkCancellation()
        try Self.check(response)
        guard let (version, info) = MobileSeekPreviewSource.select(data, mediaSourceID: mediaSourceID) else { return nil }
        var tile = try request(path: "videos/\(itemID)/trickplay/\(info.width)/0.jpg",
            query: [.init(name: "MediaSourceId", value: version)], timeout: 4)
        tile.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        return MobileSeekPreviewSource(info: info, firstTile: tile)
    }

    private func request(path: String, method: String = "GET", query: [URLQueryItem] = [],
                         timeout: TimeInterval = 20) throws -> URLRequest {
        guard var components = URLComponents(url: serverURL.appendingPathComponent(apiPrefix + path),
                                             resolvingAgainstBaseURL: false) else {
            throw JellyfinError.invalidServer
        }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw JellyfinError.invalidServer }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var authorization = "MediaBrowser Client=\"Lineup\", Device=\"Apple\", DeviceId=\"\(deviceID)\", Version=\"1.0\""
        if let accessToken { authorization += ", Token=\"\(accessToken)\"" }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        // Emby reads the same description from a header of its own name.
        if software == .emby { request.setValue(authorization, forHTTPHeaderField: "X-Emby-Authorization") }
        if let accessToken { request.setValue(accessToken, forHTTPHeaderField: "X-Emby-Token") }
        return request
    }

    /// A request carrying a JSON body.
    private func request<Body: Encodable>(path: String, method: String, body: Body) throws -> URLRequest {
        var value = try request(path: path, method: method)
        value.httpBody = try JSONEncoder().encode(body)
        return value
    }

    private func authenticatedURL(path: String, query: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(url: serverURL.appendingPathComponent(apiPrefix + path),
                                             resolvingAgainstBaseURL: false) else { return nil }
        var values = query
        if let accessToken { values.append(URLQueryItem(name: "api_key", value: accessToken)) }
        components.queryItems = values
        return components.url
    }

    private func sendIgnoringBody(_ request: URLRequest) async throws {
        let (_, response) = try await session.countedData(for: request)
        try Self.check(response)
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        // A title or show the server said it does not have -- removed since
        // it was watched, favourited or listed -- is not asked for again for
        // a while. History and favourites keep pointing at it, and every
        // launch asked again for each one, its episodes, its similar titles,
        // and got the same 404s back.
        let missingKey = Self.rememberedMissingKey(for: request)
        if let missingKey, Self.missingItems.contains(missingKey) { throw JellyfinError.server(404) }
        let (data, response) = try await session.countedData(for: request)
        if let missingKey, (response as? HTTPURLResponse)?.statusCode == 404 {
            Self.missingItems.insert(missingKey)
        }
        try Self.check(response)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw JellyfinError.invalidResponse }
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw JellyfinError.authenticationFailed }
            throw JellyfinError.server(http.statusCode)
        }
    }
}

enum JellyfinError: LocalizedError {
    case invalidServer
    case authenticationFailed
    case invalidResponse
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .invalidServer: "That does not look like a server address. Try the address and port, like 192.168.1.50:8096, or a full https:// address."
        case .authenticationFailed: "The media server rejected those credentials."
        case .invalidResponse: "The server returned an unsupported response."
        case .server(let status): "The media server returned HTTP \(status)."
        }
    }
}

// MARK: - The library as Jellyfin's and Emby's own apps show it

extension JellyfinClient: ServerLibraryBrowsing {
    /// The film and show libraries, in the server's order. Collections,
    /// music, Live TV and playlists have pages of their own elsewhere.
    func serverLibraries(userID: String) async throws -> [MediaItem] {
        struct Library: Decodable {
            let id: String
            let name: String
            let collectionType: String?
            enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", collectionType = "CollectionType" }
        }
        struct Libraries: Decodable {
            let items: [Library]
            enum CodingKeys: String, CodingKey { case items = "Items" }
        }
        let response: Libraries = try await send(try request(path: "users/\(userID)/views"))
        let shown: Set<String> = ["movies", "tvshows", "homevideos", "mixed", ""]
        return response.items.filter { shown.contains($0.collectionType?.lowercased() ?? "") }.map {
            MediaItem(id: $0.id, name: $0.name, type: "CollectionFolder", overview: nil, productionYear: nil,
                      primaryImageAspectRatio: nil, childCount: nil)
        }
    }

    /// What the server's own home page shows for one library: what is being
    /// watched, what is next, what is new, the best of it and a few at random.
    func serverLibraryHome(userID: String, library: MediaItem) async throws -> ServerLibraryHome {
        let page = String(ServerLibraryQuery.rowSize)
        let common = [URLQueryItem(name: "ParentId", value: library.id),
                      URLQueryItem(name: "Fields", value: Self.fields),
                      URLQueryItem(name: "EnableUserData", value: "true"),
                      URLQueryItem(name: "ImageTypeLimit", value: "1"),
                      URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb,Logo"),
                      URLQueryItem(name: "Limit", value: page)]
        async let resume: JellyfinItemsResponse? = try? send(try request(
            path: "users/\(userID)/items/resume",
            query: common + [URLQueryItem(name: "MediaTypes", value: "Video")]))
        async let nextUp: JellyfinItemsResponse? = try? send(try request(
            path: "shows/nextup", query: common + [URLQueryItem(name: "UserId", value: userID)]))
        let views: [(id: String, title: String, browse: ServerLibraryBrowse)] = [
            ("recently-added", "Recently Added", ServerLibraryBrowse(sort: .added, descending: true)),
            ("top-rated", "Top Rated", ServerLibraryBrowse(sort: .rating, descending: true)),
            ("random", "Random Picks", ServerLibraryBrowse(sort: .random))
        ]
        // Every row is asked for at once, and kept in this order.
        let found = await withTaskGroup(of: (Int, ServerLibraryPage?).self) { group -> [Int: ServerLibraryPage] in
            for (index, view) in views.enumerated() {
                group.addTask {
                    (index, try? await serverLibraryTitles(userID: userID, library: library, browse: view.browse, cursor: nil))
                }
            }
            var pages: [Int: ServerLibraryPage] = [:]
            for await (index, page) in group { if let page { pages[index] = page } }
            return pages
        }
        let sorted = views.enumerated().compactMap { index, view -> ServerLibraryRow? in
            guard let page = found[index], !page.items.isEmpty else { return nil }
            return ServerLibraryRow(id: view.id, title: view.title,
                                    items: Array(page.items.prefix(ServerLibraryQuery.rowSize)),
                                    source: .browse(view.browse), total: page.total)
        }
        var rows: [ServerLibraryRow] = []
        if let watching = await resume?.items, !watching.isEmpty {
            rows.append(ServerLibraryRow(id: "continue-watching", title: "Continue Watching", items: watching))
        }
        if let next = await nextUp?.items, !next.isEmpty {
            rows.append(ServerLibraryRow(id: "next-up", title: "Next Up", items: next))
        }
        return ServerLibraryHome(rows: rows + sorted)
    }

    func serverLibraryTitles(userID: String, library: MediaItem, browse: ServerLibraryBrowse,
                             cursor: String?) async throws -> ServerLibraryPage {
        let offset = ServerLibraryQuery.offset(cursor)
        let sort: String = switch browse.sort {
        case .title: "SortName"
        case .added: "DateCreated,SortName"
        case .released: "PremiereDate,ProductionYear,SortName"
        case .rating: "CommunityRating,SortName"
        case .random: "Random"
        }
        var query = [URLQueryItem(name: "ParentId", value: library.id),
                     URLQueryItem(name: "Recursive", value: "true"),
                     URLQueryItem(name: "IncludeItemTypes", value: browse.kind.itemType ?? "Movie,Series"),
                     URLQueryItem(name: "Fields", value: Self.fields),
                     URLQueryItem(name: "EnableUserData", value: "true"),
                     URLQueryItem(name: "ImageTypeLimit", value: "1"),
                     URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
                     URLQueryItem(name: "SortBy", value: sort),
                     URLQueryItem(name: "SortOrder", value: browse.descending ? "Descending" : "Ascending"),
                     URLQueryItem(name: "StartIndex", value: String(offset)),
                     URLQueryItem(name: "Limit", value: String(ServerLibraryQuery.pageSize)),
                     URLQueryItem(name: "EnableTotalRecordCount", value: "true")]
        if let genre = browse.genre { query.append(URLQueryItem(name: "Genres", value: genre)) }
        if browse.unwatchedOnly { query.append(URLQueryItem(name: "Filters", value: "IsUnplayed")) }
        let response: JellyfinItemsResponse = try await send(try request(path: "users/\(userID)/items", query: query))
        // Random has no end: one page of it is the row and the grid.
        let total = browse.sort == .random ? response.items.count : response.totalRecordCount
        return ServerLibraryPage(items: response.items,
                                 next: browse.sort == .random ? nil
                                     : ServerLibraryQuery.next(after: offset, read: response.items.count, total: total),
                                 total: total)
    }

    /// The collections that hold this library's titles. A collection lives
    /// in the server's own Collections library rather than in a film
    /// library, so with none filed under this one, the server's own are
    /// listed, as its own Collections tab lists them.
    func serverLibraryCollections(userID: String, library: MediaItem) async throws -> [ServerLibraryCollection] {
        let query = [URLQueryItem(name: "ParentId", value: library.id),
                     URLQueryItem(name: "Recursive", value: "true"),
                     URLQueryItem(name: "IncludeItemTypes", value: "BoxSet"),
                     URLQueryItem(name: "Fields", value: Self.fields),
                     URLQueryItem(name: "ImageTypeLimit", value: "1"),
                     URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop"),
                     URLQueryItem(name: "SortBy", value: "SortName"),
                     URLQueryItem(name: "Limit", value: "500")]
        let filed: JellyfinItemsResponse? = try? await send(try request(path: "users/\(userID)/items", query: query))
        var found = filed?.items ?? []
        if found.isEmpty { found = try await collections(userID: userID, limit: 500, startIndex: 0) }
        return found.map { ServerLibraryCollection(item: $0, detail: nil) }
    }

    func serverLibraryGenres(userID: String, library: MediaItem) async throws -> [String] {
        let response: JellyfinItemsResponse = try await send(try request(path: "genres", query: [
            URLQueryItem(name: "ParentId", value: library.id), URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "SortBy", value: "SortName")]))
        return response.items.map(\.name)
    }
}
