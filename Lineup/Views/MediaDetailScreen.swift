import SwiftUI
import Observation
#if os(tvOS)
import AVFoundation
import UIKit
#endif

/// The page a series or a film opens to: its art, what it is, and what to play
/// -- for a series, the episode the viewer is up to, with every episode of that
/// season under it; for a film, the film.
///
/// A film used to go from its poster straight to a list of streams, which
/// skipped the part where somebody decides whether to watch it: no
/// description, no year, no running time, no rating. It gets this page too now,
/// minus the parts a film has no answer for.
struct MediaDetailScreen: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let item: MediaItem

    @State private var detail: MediaItem?
    @State private var seasons: [MediaItem] = []
    @State private var selectedSeason: MediaItem?
    @State private var episodes: [MediaItem] = []
    @State private var nextUp: MediaItem?
    @State private var related: [MediaItem] = []
    @State private var pageReady = false
    #if os(tvOS)
    @State private var preparedHero: UIImage?
    @State private var summaryItem: MediaItem?
    #endif
    @State private var favorite = false
    private var watched: Bool { media.isWatched(subject) }
    @State private var expandedOverview = false
    @State private var playlistAvailability: MediaLibrary.PlaylistAvailability?
    @State private var loading = true
    @State private var error: String?
    @State private var chosen: MediaItem?
    /// Set by Start Over, so the stream that opens ignores the saved place.
    @State private var startingOver = false
    // The native phone row and TV cards hand navigation to the screen so a
    // recycled/offscreen card never owns the destination's lifetime.
    @State private var pushed: MediaItem?
    #if os(tvOS)
    @FocusState private var backFocused: Bool
    @Environment(\.tvTabBar) private var tabBar
    @State private var tabBarPageID = UUID()
    #endif
    @State private var choosingSeason = false
    #if !os(tvOS)
    /// The seasons, dropped from the Seasons button under the episodes'
    /// header.
    @State private var seasonMenuOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// IMDb, TMDB and Rotten Tomatoes, once found. The television draws its
    /// page through the hero's own view, which finds them itself.
    @State private var pageRatings: MediaRatings?
    @State private var castCredits: [LibraryCastMember] = []
    @State private var openingSimilar: String?
    @State private var similarTask: Task<Void, Never>?
    @State private var similarLookupID = UUID()
    @State private var similarRequest: SeerrTitleRoute?
    @State private var similarUnavailable = false
    @State private var similarTitle = ""
    @State private var addingServer = false
    @State private var siloPerson: MobileSiloPersonRoute?
    @Environment(MobileSiloDownloadManager.self) private var injectedSiloDownloads: MobileSiloDownloadManager?
    private var siloDownloads: MobileSiloDownloadManager { injectedSiloDownloads ?? .shared }
    @State private var playingOffline: MobileOfflineVideoSession?
    @State private var showingSeasonQualityPicker = false
    #else
    @State private var siloPerson: TVSiloPersonRoute?
    @State private var siloBoxSet: TVSiloBoxSetRoute?
    @State private var themePlayer = AVPlayer()
    @State private var themeTask: Task<Void, Never>?
    @State private var activeThemeID: String?
    @State private var choosingTheme = false
    @State private var themeUnavailable = false
    @State private var trailerUnavailable = false
    #endif
    /// The Library a page was opened from: a server's own, or Lineup's.
    @Environment(\.mediaStreamScope) private var pageScope
    /// What Silo adds to a Silo title's page: Watchlist, trailers, who is in
    /// it and its box set; and from Silo's own Library, Silo's More Like This.
    @State private var siloExtras: SiloTitleExtras?
    @State private var siloProfileID: UUID?
    @State private var siloLikeThis: [MediaItem] = []
    @State private var inWatchlist = false
    @State private var savingWatchlist = false

    private var subject: MediaItem { media.displayItem(detail ?? item) }
    /// A title from the Library's charts that no source has yet.
    private var isCatalogOnly: Bool { media.isCatalogOnly(item) }

    var body: some View {
        Group {
            #if os(tvOS)
            if pageReady {
                detailContent
            } else {
                ProgressView("Loading \(item.name)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .mediaFocusAnchor()
            }
            #else
            detailContent
            #endif
        }
        #if os(tvOS)
        .background(detailGround.ignoresSafeArea())
        #else
        // In the Library tab, the colour of this title's artwork, for this
        // page and every page opened from it.
        .mobileLibraryGround()
        .mobileLibraryTint(from: heroURL, title: item.libraryKey)
        #endif
        .foregroundStyle(detailText)
        #if !os(tvOS)
        .overlayPreferenceValue(MediaSeasonMenuAnchor.self) { anchor in
            GeometryReader { proxy in
                if seasonMenuOpen, let anchor {
                    seasonDropdown(from: proxy[anchor], in: proxy.size)
                }
            }
            .allowsHitTesting(seasonMenuOpen)
        }
        #endif
        .modifier(FullBleedHeader())
        .task(id: "silo|" + item.libraryKey) { await loadSiloExtras() }
        .task(id: item.libraryKey) { await load() }
        .task(id: "warm-streams|" + (playTarget?.libraryKey ?? "")) {
            // Once what Play starts has settled, so a page still finding its
            // next episode asks for one list, not one for each guess.
            guard let target = playTarget else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            media.warmStreams(for: target)
        }
        .task(id: "title-logo|" + media.metadataRequestKey(for: detail ?? item)) {
            // Begin even while TV prepares seasons/backdrop/focus. The title
            // view can use the same decoded logo on its very first frame.
            await media.warmTitleLogos(for: detail ?? item)
        }
        .task(id: media.metadataRequestKey(for: detail ?? item)) {
            await media.resolveMetadata(for: detail ?? item)
        }
        #if !os(tvOS)
        .task(id: item.libraryKey) { pageRatings = await media.ratings(for: item) }
        .task(id: castRequestKey) {
            castCredits = []
            let requested = subject
            let credits = await media.castCredits(for: requested)
            guard !Task.isCancelled else { return }
            castCredits = credits
        }
        .mobileExpandNavigationOnAppear()
        .task(id: "similar|" + castRequestKey) {
            related = []
            let titles = await media.similarCatalogTitles(for: subject)
            guard !Task.isCancelled else { return }
            related = titles
        }
        .onDisappear {
            similarLookupID = UUID(); similarTask?.cancel(); openingSimilar = nil
        }
        .overlay {
            if openingSimilar != nil {
                ProgressView("Finding your sources…").font(.inter(.callout, .semibold))
                    .padding(20).lineupPresentationSurface(RoundedRectangle(cornerRadius: 18))
                    .allowsHitTesting(false)
            }
        }
        .lineupMessage("Not found in your sources", symbol: "magnifyingglass", isPresented: $similarUnavailable,
            message: "\(similarTitle) was suggested by TMDB, but wasn't found on your connected servers or IPTV VOD.")
        .lineupSheet(item: $similarRequest) { route in
            NavigationStack { SeerrTitleView(id: route.id, kind: route.kind, initialTitle: route.title).environment(media) }
        }
        .navigationDestination(item: $pushed) { item in MediaBrowseDestination(item: item) }
        .task(id: "\(subject.libraryKey)|\(episodes.first?.libraryKey ?? "")") {
            guard media.hasAnySource else {
                playlistAvailability = nil
                return
            }
            await media.observeLiveSourceAvailability(
                for: subject,
                sampleEpisode: subject.isSeries ? episodes.first : nil
            ) { status in
                guard !Task.isCancelled else { return }
                playlistAvailability = status == .hidden ? nil : status
            }
        }
        .navigationDestination(item: $siloPerson) { route in MobileSiloPersonScreen(route: route) }
        .lineupSheet(isPresented: $addingServer) {
            MediaServerSetupView().environment(media).preferredColorScheme(.dark)
        }
        .toolbar {
            if ["Movie", "Series"].contains(subject.type), !isCatalogOnly {
                LineupToolbarItem(placement: .primaryAction) {
                    Button("Collections", systemImage: "folder.badge.plus") { media.collectionSelectionItem = subject }
                        .buttonStyle(LineupBarButtonStyle())
                }
            }
        }
        #endif
        #if os(tvOS)
        // Full-screen artwork: the tab bar goes while the page is up.
        .onAppear { tabBar?.pageAppeared(tabBarPageID) }
        .onDisappear { tabBar?.pageDisappeared(tabBarPageID) }
        .navigationDestination(item: $pushed) { item in MediaBrowseDestination(item: item) }
        .task(id: "\(subject.libraryKey)|\(episodes.first?.libraryKey ?? "")") {
            guard media.hasAnySource else {
                playlistAvailability = nil
                return
            }
            await media.observeLiveSourceAvailability(
                for: subject,
                sampleEpisode: subject.isSeries ? episodes.first : nil
            ) { status in
                guard !Task.isCancelled else { return }
                playlistAvailability = status == .hidden ? nil : status
            }
        }
        .navigationDestination(item: $siloPerson) { TVSiloPersonScreen(route: $0) }
        .navigationDestination(item: $siloBoxSet) { TVSiloBoxSetScreen(route: $0) }
        .onDisappear(perform: stopTheme)
        .onChange(of: chosen) { _, target in if target != nil { stopTheme() } }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notice in
            if let finished = notice.object as? AVPlayerItem, finished === themePlayer.currentItem { stopTheme() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notice in
            if let failed = notice.object as? AVPlayerItem, failed === themePlayer.currentItem {
                stopTheme()
                themeUnavailable = true
            }
        }
        .tvChoices("Theme Music", symbol: "music.note", isPresented: $choosingTheme) {
            (siloExtras?.themes ?? []).map { theme in
                TVChoice(theme.title ?? "Theme Music", id: theme.id) { playTheme(theme) }
            }
        }
        .lineupMessage("Theme Music Unavailable", symbol: "music.note", isPresented: $themeUnavailable,
                       message: "Lineup couldn't play this theme from Silo.")
        .lineupMessage("Trailer Unavailable", symbol: "play.rectangle", isPresented: $trailerUnavailable,
                       message: "Install YouTube on this Apple TV to open this trailer.")
        .onExitCommand { dismiss() }
        .lineupFullScreenCover(item: $chosen, onDismiss: refreshAfterPlayback) { episode in
            MediaSourcePicker(item: episode, startsOver: startingOver, scope: pageScope)
        }
        .lineupFullScreenCover(item: $summaryItem) { item in
            TVMediaSummarySheet(item: item).presentationBackground(.clear)
        }
        #else
        // From the start means from the start here too, as on the TV.
        .lineupFullScreenCover(item: $chosen) { episode in MediaSourcePicker(item: episode, startsOver: startingOver, scope: pageScope) }
        .lineupFullScreenCover(item: $playingOffline) { session in
            MobileOfflineVideoPlayerCover(session: session) { nextRecord in
                playingOffline = MobileOfflineVideoSession(record: nextRecord, nextEpisode: nil)
            }
        }
        .lineupSheet(isPresented: $showingSeasonQualityPicker) {
            if let server = media.siloServer(of: subject) {
                let cap = siloDownloads.capability(for: server.profile.id)
                let options = (cap?.allowsBulkQuality == true)
                    ? (cap?.resolvedQualityOptions ?? [SiloDownloadQualityOption(preset: "original", bitrate_kbps: nil, max_height: nil)])
                    : [SiloDownloadQualityOption(preset: "original", bitrate_kbps: nil, max_height: nil)]
                MobileSiloQualityPickerSheet(
                    title: "Download \(selectedSeason?.name ?? "Season")",
                    options: options
                ) { chosenQuality in
                    showingSeasonQualityPicker = false
                    Task {
                        await siloDownloads.startSeasonDownload(
                            series: subject,
                            seasonNumber: selectedSeason?.indexNumber,
                            episodes: episodes,
                            profile: server.profile,
                            client: server.client,
                            quality: chosenQuality
                        )
                    }
                }
                .presentationDetents([.medium])
            }
        }
        #endif
    }

    private var detailContent: some View {
        #if os(tvOS)
        tvDetailContent
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                VStack(alignment: .leading, spacing: 16) {
                    if let episodeContext = subject.episodeContextLabel {
                        VStack(spacing: 8) {
                            Text(episodeContext)
                                .font(.inter(12.5, .bold))
                                .tracking(0.4)
                                .foregroundStyle(LineupStyle.highlight)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4)
                                .background(LineupStyle.highlight.opacity(0.14), in: Capsule())
                                .lineLimit(1)
                            Text(subject.name).font(titleFont).lineLimit(2).minimumScaleFactor(0.8)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        GeometryReader { titleArea in
                            MobileFanartTitle(item: subject, width: titleArea.size.width, height: 88, alignment: .center) {
                                Text(subject.name).font(titleFont).lineLimit(2).minimumScaleFactor(0.8)
                                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            }
                        }.frame(height: 88)
                    }
                    if let ratings = pageRatings ?? media.knownRatings(for: subject), !ratings.isEmpty {
                        MediaRatingChips(ratings: ratings, centered: true).frame(maxWidth: .infinity, alignment: .center)
                    }
                    metaLine.frame(maxWidth: .infinity, alignment: .center).multilineTextAlignment(.center)
                    if isCatalogOnly { catalogActions } else { actions }
                    overview
                    if media.hasAnySource {
                        playlistAvailabilityBadge
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    LibraryMetadataCredit(item: subject).frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, horizontalPadding)
                // Up into the fade. The art running down the screen and the
                // title sitting on the last of it is one picture; the title
                // waiting below a finished band of artwork is two.
                .padding(.top, contentRise)
                if !isCatalogOnly { episodesSection }
                siloBoxSetSection
                trailersSection
                castSection
                if siloLikeThis.isEmpty { relatedSection } else { siloLikeThisSection }
            }
            .padding(.bottom, 44)
        }
        .defaultScrollAnchor(.top)
        .id(item.libraryKey)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }

    #if os(tvOS)
    private func refreshAfterPlayback() {
        media.flushLocalPlayback()
        if subject.isSeries {
            Task { nextUp = await media.resumeEpisode(in: subject) }
        }
    }

    /// Selection keeps the same backdrop and information hierarchy as Library
    /// focus, then adds actions and playable rows without dropping into a
    /// separate card-shaped page.
    private var tvDetailContent: some View {
        ZStack(alignment: .top) {
            TVMediaCinematicBackdrop(item: subject)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Room for the ratings above the year and genres.
                    TVMediaLibraryPreview(item: subject)
                        .frame(height: 460)
                        .allowsHitTesting(false)
                    tvActions.padding(.horizontal, horizontalPadding)
                    if let overview = subject.overview, !overview.isEmpty {
                        TVMediaSummaryPreview(text: overview) { summaryItem = subject }
                            .tvHoldMenu(subject.name, symbol: "film") { media.tvCardChoices(for: subject) }
                            .padding(.horizontal, horizontalPadding)
                            .lineupFocusRegion()
                    }
                    if media.hasAnySource {
                        playlistAvailabilityBadge
                            .padding(.horizontal, horizontalPadding)
                    }
                    episodesSection
                    tvSiloBoxSetSection
                    trailersSection
                    castSection
                    relatedSection
                    LibraryMetadataCredit(item: subject).padding(.horizontal, horizontalPadding)
                }
                .padding(.bottom, 60)
            }
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    }

    private var tvActions: some View {
        HStack(spacing: 16) {
            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false,
                         action: { choosePlayback(playTarget) }, requestInitialFocus: true) {
                tvTitleGlyph(resumeAction, symbol: "play.fill", prominent: true)
            }
            .accessibilityValue(playTarget?.episodeCode ?? "")
            .disabled(playTarget == nil)
            .opacity(playTarget == nil ? 0.45 : 1)

            if canResume {
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false,
                             action: { choosePlayback(playTarget, fromBeginning: true) }) {
                    tvTitleGlyph("Start Over", symbol: "arrow.counterclockwise")
                }
            }

            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: toggleDetailFavorite) {
                tvTitleGlyph(favoriteAction, symbol: favorite ? "heart.fill" : "heart", selected: favorite)
            }

            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: toggleDetailWatched) {
                tvTitleGlyph(watchedAction, symbol: watched ? "checkmark.circle.fill" : "checkmark.circle", selected: watched)
            }
            if siloExtras != nil {
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: toggleSiloWatchlist) {
                    tvTitleGlyph(inWatchlist ? "Remove from Watchlist" : "Add to Watchlist",
                                 symbol: inWatchlist ? "bookmark.fill" : "bookmark", selected: inWatchlist)
                }
            }
            if let themes = siloExtras?.themes, let first = themes.first {
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: {
                    if activeThemeID != nil { stopTheme() }
                    else if themes.count == 1 { playTheme(first) }
                    else { choosingTheme = true }
                }) {
                    tvTitleGlyph(activeThemeID == nil ? "Theme Music" : "Stop Theme",
                                 symbol: activeThemeID == nil ? "music.note" : "stop.fill")
                }
            }
        }
        .lineupFocusRegion()
    }

    private func tvTitleGlyph(_ label: String, symbol: String, prominent: Bool = false, selected: Bool = false) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 25, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .frame(width: prominent ? 74 : 56, height: 54)
            .modifier(TVMediaActionSurface(prominent: prominent, selected: selected))
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
    #endif

    // MARK: - Header

    private var hero: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .aspectRatio(heroRatio, contentMode: .fit)
            // Top, not centre. A backdrop is 16:9 and this box is wider than
            // that, so filling it crops the difference -- and centred, half of
            // that crop came off the top, which is where the faces are. Anchored
            // here the whole crop falls at the foot of the art, under the fade
            // that is already taking it into the page.
            .overlay {
                ZStack(alignment: .top) {
                    LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    #if os(tvOS)
                    if let preparedHero {
                        Image(uiImage: preparedHero).resizable().scaledToFill()
                    }
                    #else
                    MobileLibraryArtView(url: heroURL, pixels: LineupArt.pixels(for: heroWidth)) { loaded in
                        if let image = loaded { image.resizable().scaledToFill() }
                        // The gradient behind is the placeholder, so there is
                        // nothing to draw here -- but something has to be
                        // returned. A closure that can produce no view at all
                        // is what left this blank once already.
                        else { Color.clear }
                    }
                    #endif
                }
            }
            #if os(tvOS)
            .clipped()
            #else
            // The picture itself fades away into the page's colour behind
            // it: one layer of colour, so there is never a seam.
            // Over the lower half, eased, so it reads as the picture
            // dissolving rather than a band where it stops.
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0.45),
                    .init(color: .black.opacity(0.8), location: 0.58),
                    .init(color: .black.opacity(0.5), location: 0.7),
                    .init(color: .black.opacity(0.22), location: 0.82),
                    .init(color: .black.opacity(0.06), location: 0.92),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .mobileLibraryArtworkZoom()
            #endif
            #if os(tvOS)
            // The art has to end somewhere, and a hard edge across the screen
            // reads as a seam. It fades into the page instead -- over a long
            // way, and through a middle stop, because a two-stop fade over a
            // short distance is a visible band rather than a disappearance.
            .overlay(alignment: .bottom) {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: detailGround.opacity(0.62), location: 0.46),
                    .init(color: detailGround, location: 0.9)
                ], startPoint: .top, endPoint: .bottom)
                    .frame(height: fadeHeight)
            }
            #endif
            #if os(tvOS)
            // Focus needs a home at the top of the scroll view. Otherwise
            // tvOS chooses Play below the hero and scrolls the whole page on
            // entry, dragging the navigation/tab chrome off the screen.
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .frame(width: 56, height: 56)
                        .background(LineupStyle.background.opacity(0.72), in: Circle())
                }
                .lineupFlatButton()
                .focused($backFocused)
                .padding(.leading, horizontalPadding).padding(.top, 24)
                .onAppear { backFocused = true }
            }
            #endif
    }

    @ViewBuilder
    private var metaLine: some View {
        if !metaParts.isEmpty {
            Text(metaParts.joined(separator: "  \u{00B7}  "))
                .font(.inter(.subheadline, .medium))
                .foregroundStyle(LineupStyle.lightPurple.opacity(0.62))
        }
    }

    private var metaParts: [String] {
        [subject.productionYear.map(String.init),
         // Worth saying on a film, where a server reports one; a series has no
         // single running time and leaves this out.
         subject.formattedRuntime,
         subject.genres?.prefix(2).joined(separator: ", "),
         subject.officialRating]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    // MARK: - Actions

    /// What the play button starts: for a film, the film. For a series, the
    /// server's own next-up answer, else the first unwatched episode on
    /// screen, else the season from the top.
    private var playTarget: MediaItem? {
        guard subject.isSeries else { return subject }
        return media.seriesPlayTarget(in: subject, fallbackEpisodes: episodes, serverNext: nextUp)
    }

    private var canResume: Bool { playTarget.flatMap { media.resumePosition(for: $0) } != nil }
    private var resumeAction: String { canResume ? "Resume" : "Play" }
    private var favoriteAction: String { favorite ? "Remove from Favorites" : "Add to Favorites" }
    private var watchedAction: String { watched ? "Mark Unwatched" : "Mark Watched" }

    private func choosePlayback(_ item: MediaItem?, fromBeginning: Bool = false) {
        guard let item else { return }
        #if !os(tvOS)
        if let offline = siloDownloads.completedRecord(for: item, profileID: media.siloServer(of: item)?.profile.id),
           siloDownloads.localMediaURL(for: offline) != nil {
            playingOffline = MobileOfflineVideoSession(record: offline, nextEpisode: nil, startsOver: fromBeginning)
            return
        }
        #endif
        startingOver = fromBeginning
        chosen = item
    }

    private func toggleDetailFavorite() {
        favorite.toggle()
        media.setLocalFavorite(favorite, for: subject)
        Task { await media.setFavorite(favorite, for: subject) }
    }

    private func toggleDetailWatched() {
        let value = !watched
        Task { await media.setEpisodePlayedAndAdvance(value, for: subject) }
    }

    #if !os(tvOS)
    private var actions: some View {
        VStack(alignment: detailActionAlignment, spacing: 10) {
            HStack(spacing: 6) {
                Button { choosePlayback(playTarget) } label: { playLabel }
                    .buttonStyle(MobileLibraryDetailButtonStyle(selected: true))
                    .disabled(playTarget == nil)
                if canResume {
                    iconButton("arrow.counterclockwise", label: "Start Over") {
                        choosePlayback(playTarget, fromBeginning: true)
                    }
                }
                iconButton(favorite ? "heart.fill" : "heart", label: favoriteAction, selected: favorite,
                           action: toggleDetailFavorite)
                iconButton(watched ? "checkmark.circle.fill" : "checkmark.circle", label: watchedAction, selected: watched,
                           action: toggleDetailWatched)
                if siloExtras != nil { watchlistButton }
                if ["Movie", "Episode"].contains(subject.type),
                   let server = media.siloServer(of: subject),
                   siloDownloads.canDownload(on: server.profile.id)
                       || siloDownloads.record(for: subject, profileID: server.profile.id) != nil {
                    MobileSiloDownloadButton(
                        record: siloDownloads.record(for: subject, profileID: server.profile.id),
                        capability: siloDownloads.capability(for: server.profile.id),
                        isAudioOnly: false,
                        buttonSize: buttonHeight,
                        onStartQuality: { quality in
                            Task {
                                await siloDownloads.startMovieOrEpisodeDownload(
                                    item: subject,
                                    profile: server.profile,
                                    client: server.client,
                                    quality: quality
                                )
                            }
                        },
                        onPlayOffline: { rec in
                            playingOffline = MobileOfflineVideoSession(record: rec, nextEpisode: nil, startsOver: false)
                        },
                        client: server.client
                    )
                }
                if subject.isSeries {
                    iconButton("shuffle", label: "Shuffle Episodes") { choosePlayback(episodes.randomElement() ?? playTarget) }
                        .disabled(episodes.isEmpty)
                }
            }
            if media.seerr.isConnected {
                NavigationLink { SeerrLibraryRequestView(item: subject).environment(media) } label: {
                    HStack(spacing: 8) {
                        Image("SeerrLogo").renderingMode(.original).resizable().scaledToFit()
                            .frame(width: 22, height: 22).accessibilityHidden(true)
                        Text("Seerr")
                    }.padding(.horizontal, 14)
                }
                .buttonStyle(MobileLibraryDetailButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .lineupFocusRegion()
    }

    /// A chart title's page: Play stays in its place, greyed, with what it
    /// takes to play it. With a source connected, the title is looked for there.
    private var catalogActions: some View {
        VStack(spacing: 12) {
            Button {} label: { playLabel }
                .buttonStyle(MobileLibraryDetailButtonStyle())
                .disabled(true)
            if media.canPlayAnything {
                Button { openSimilar(subject) } label: {
                    Label("Find in My Sources", systemImage: "magnifyingglass").padding(.horizontal, 14)
                }
                .buttonStyle(MobileLibraryDetailButtonStyle())
                .disabled(openingSimilar != nil)
            } else {
                Text("Set up a media server to play this.")
                    .font(.inter(.subheadline)).foregroundStyle(LineupPresentationStyle.secondary)
                    .multilineTextAlignment(.center)
                Button("Add Media Server") { addingServer = true }.lineupProminentButton()
            }
            if media.seerr.isConnected {
                NavigationLink { SeerrLibraryRequestView(item: subject).environment(media) } label: {
                    HStack(spacing: 8) {
                        Image("SeerrLogo").renderingMode(.original).resizable().scaledToFit()
                            .frame(width: 22, height: 22).accessibilityHidden(true)
                        Text("Seerr")
                    }.padding(.horizontal, 14)
                }
                .buttonStyle(MobileLibraryDetailButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
    #endif

    private var detailActionAlignment: HorizontalAlignment {
        #if os(tvOS)
        .leading
        #else
        .center
        #endif
    }

    #if !os(tvOS)
    private var playLabel: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 21, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .frame(width: buttonHeight, height: buttonHeight)
            .accessibilityLabel(resumeAction)
            .accessibilityValue(playTarget?.episodeCode ?? subject.name)
    }

    private func iconButton(_ symbol: String, label: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .frame(width: buttonHeight, height: buttonHeight)
        }
        .buttonStyle(MobileLibraryDetailButtonStyle(selected: selected))
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    #endif

    @ViewBuilder
    private var overview: some View {
        if let text = subject.overview, !text.isEmpty {
            Text(text)
                .font(.inter(.subheadline))
                .foregroundStyle(LineupStyle.lightPurple.opacity(0.76))
                .lineLimit(expandedOverview ? nil : 3)
                #if os(tvOS)
                .multilineTextAlignment(.leading)
                #else
                .multilineTextAlignment(.center).frame(maxWidth: .infinity, alignment: .center)
                #endif
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { expandedOverview.toggle() }
                }
        }
    }

    @ViewBuilder
    private var playlistAvailabilityBadge: some View {
        let status = playlistAvailability ?? media.liveAvailabilityCache[subject.libraryKey]
        #if os(tvOS)
        let iconSize: CGFloat = 17
        let fontSize: CGFloat = 16
        #else
        let iconSize: CGFloat = 13.5
        let fontSize: CGFloat = 12.5
        #endif
        switch status {
        case .checking:
            HStack(spacing: 6) {
                LineupBarsLoader(size: iconSize)
                Text("Checking sources…")
                    .font(.inter(fontSize, .medium))
                    .foregroundStyle(.white.opacity(0.70))
            }
            .transition(.opacity)
        case .available(_, let isCheckingMore):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(Color(red: 0.25, green: 0.82, blue: 0.44))
                Text(status?.availableLabel ?? "Available in Playlist")
                    .font(.inter(fontSize, .medium))
                    .foregroundStyle(.white.opacity(0.80))
                    .lineLimit(1)
                if isCheckingMore {
                    LineupBarsLoader(size: iconSize)
                }
            }
            .transition(.opacity)
        case .unavailable:
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(Color(red: 0.96, green: 0.63, blue: 0.14))
                Text(media.unavailableSourceLabel)
                    .font(.inter(fontSize, .medium))
                    .foregroundStyle(.white.opacity(0.80))
            }
            .transition(.opacity)
        case .hidden, .none:
            EmptyView()
        }
    }

    // MARK: - Episodes

    @ViewBuilder
    private var episodesSection: some View {
        // A film has none, and an empty section would still cost the spacing
        // above it.
        if subject.isSeries {
            episodeList
        }
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(tvOS)
            seasonHeading.padding(.horizontal, horizontalPadding).lineupFocusRegion()
            #else
            PhoneShelfHeader(title: selectedSeason?.name ?? "Episodes", symbol: "list.number", divided: false) {
                HStack(spacing: 12) {
                    if let server = media.siloServer(of: subject),
                       let cap = siloDownloads.capability(for: server.profile.id),
                       cap.allowsSeasonDownload,
                       !episodes.isEmpty {
                        Button {
                            if cap.allowsBulkQuality && cap.resolvedQualityOptions.count > 1 {
                                showingSeasonQualityPicker = true
                            } else {
                                Task {
                                    await siloDownloads.startSeasonDownload(
                                        series: subject,
                                        seasonNumber: selectedSeason?.indexNumber,
                                        episodes: episodes,
                                        profile: server.profile,
                                        client: server.client,
                                        quality: "original"
                                    )
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 13, weight: .bold))
                                Text("Download")
                            }
                            .font(.inter(13, .bold))
                            .foregroundStyle(LineupStyle.highlight)
                            .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Download \(selectedSeason?.name ?? "Season")")
                    }
                    if seasons.count > 1 {
                        Button { setSeasonMenu(!seasonMenuOpen) } label: {
                            HStack(spacing: 3) {
                                Text("Seasons")
                                Image(systemName: "chevron.down").font(.system(size: 12, weight: .heavy, design: .rounded))
                                    .rotationEffect(.degrees(seasonMenuOpen ? -180 : 0))
                            }
                            .font(.inter(14, .bold))
                            .foregroundStyle(LineupStyle.highlight)
                            .fixedSize()
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .anchorPreference(key: MediaSeasonMenuAnchor.self, value: .bounds) { $0 }
                        .accessibilityLabel("Seasons")
                        .accessibilityHint(seasonMenuOpen ? "Closes the list of seasons" : "Shows the list of seasons")
                    }
                }
            }
            #endif
            if loading {
                // Play and shuffle are both disabled until an episode is known,
                // so until then this page has nothing focusable on it at all.
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                    .mediaFocusAnchor()
            } else if let error {
                Text(error).font(.inter(.footnote))
                    .foregroundStyle(LineupStyle.lightPurple.opacity(0.62))
                    .padding(.horizontal, horizontalPadding)
                    .mediaFocusAnchor()
            } else if episodes.isEmpty {
                Text("No episodes here yet.").font(.inter(.footnote))
                    .foregroundStyle(LineupStyle.lightPurple.opacity(0.62))
                    .padding(.horizontal, horizontalPadding)
                    .mediaFocusAnchor()
            } else {
                #if os(tvOS)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: MediaEpisodeCard.tvSpacing) {
                        ForEach(episodes) { episode in
                            MediaEpisodeCard(episode: episode,
                                             onPlay: { choosePlayback(episode) },
                                             onSummary: { summaryItem = episode })
                            .frame(width: MediaEpisodeCard.tvWidth, alignment: .topLeading)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                .lineupFocusRegion()
                #else
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(episodes) { episode in
                            MediaEpisodeCard(episode: episode)
                                .lineupHoldMenu(episode.name, symbol: "tv",
                                                items: { episodeContextMenuItems(for: episode) }) {
                                    choosePlayback(episode)
                                }
                                .frame(width: 265)
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                }
                #endif
            }
        }
        .modifier(PhoneDetailPanel(bottom: 18))
    }

    // MARK: - More about this title

    /// The title's trailers: the server's own, or on a Silo title with none,
    /// the ones Silo found.
    private var trailerList: [MediaTrailer] {
        let own = subject.remoteTrailers ?? []
        return own.isEmpty ? (siloExtras?.trailers ?? []) : own
    }

    @ViewBuilder
    private var trailersSection: some View {
        let trailers = trailerList.compactMap { trailer -> (String, URL, URL?)? in
            guard let address = trailer.url, let url = URL(string: address),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return (trailer.name ?? "Trailer", url, trailer.thumbnailURL)
        }
        if !trailers.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                detailSectionTitle("Trailers", symbol: "play.rectangle")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(trailers.indices, id: \.self) { index in
                            #if os(tvOS)
                            TVSelectable(drawsFocusChrome: false, action: { openTVTrailer(trailers[index].1) }) {
                                trailerCard(title: trailers[index].0, thumbnail: trailers[index].2)
                            }
                            #else
                            Link(destination: trailers[index].1) {
                                trailerCard(title: trailers[index].0, thumbnail: trailers[index].2)
                            }
                            .lineupFlatButton()
                            #endif
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                }
            }
            .modifier(PhoneDetailPanel(bottom: 18))
        }
    }

    private func trailerCard(title: String, thumbnail: URL?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(LineupStyle.surface)
                LineupArtView(url: thumbnail ?? media.backdropURL(for: subject), width: 320) { loaded in
                    if let loaded { loaded.resizable().scaledToFill() }
                    else { Color.clear }
                }
                Image(systemName: "play.fill")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(15)
                    .background(.black.opacity(0.58), in: Circle())
            }
            .frame(width: trailerWidth, height: trailerWidth * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            #if os(tvOS)
            .lineupSelectableLight(in: RoundedRectangle(cornerRadius: 12), over: .artwork)
            #endif
            Text(title).font(.inter(.subheadline, .semibold)).lineLimit(1)
        }
        .frame(width: trailerWidth, alignment: .leading)
    }

    @ViewBuilder
    private var castSection: some View {
        #if os(tvOS)
        let cast = (subject.people ?? []).filter { $0.type?.lowercased() == "actor" }
        #else
        let cast = LibraryCastMember.merged(provider: subject.people ?? [], credits: castCredits) {
            media.personImageURL(for: $0, of: subject)
        }
        #endif
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                detailSectionTitle("Cast", symbol: "person.2")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: castSpacing) {
                        ForEach(cast) { person in
                            let portrait = VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    #if os(tvOS)
                                    RoundedRectangle(cornerRadius: 12).fill(LineupStyle.surface)
                                    LineupArtView(url: media.personImageURL(for: person, of: subject), width: castPortraitWidth) { loaded in
                                        if let image = loaded {
                                            image.resizable().scaledToFill()
                                        } else {
                                            Image(systemName: "person.fill")
                                                .font(.inter(.largeTitle))
                                                .foregroundStyle(LineupStyle.lightPurple.opacity(0.35))
                                        }
                                    }
                                    #else
                                    MobileCastPortrait(member: person)
                                    #endif
                                }
                                .frame(width: castPortraitWidth, height: castPortraitHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                #if os(tvOS)
                                .lineupSelectableLight(in: RoundedRectangle(cornerRadius: 12), over: .artwork)
                                #endif
                                Text(person.name).font(.inter(.caption, .semibold)).lineLimit(2)
                                if let role = person.role, !role.isEmpty {
                                    Text(role).font(.inter(.caption2)).lineLimit(2)
                                        .foregroundStyle(LineupStyle.lightPurple.opacity(0.6))
                                }
                            }
                            .frame(width: castPortraitWidth, alignment: .leading)
                            #if os(tvOS)
                            if siloExtras?.people[person.name] != nil {
                                TVSelectable(drawsFocusChrome: false, action: { openSiloPerson(named: person.name) }) { portrait }
                            } else {
                                portrait
                            }
                            #else
                            portrait.contentShape(Rectangle())
                                .onTapGesture { openSiloPerson(named: person.name) }
                                .accessibilityAddTraits(siloExtras?.people[person.name] == nil ? [] : .isButton)
                            #endif
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                }
                #if !os(tvOS)
                if !castCredits.isEmpty {
                    Link("Cast · TMDB", destination: URL(string: "https://www.themoviedb.org/")!)
                        .font(.inter(.caption2)).foregroundStyle(LineupPresentationStyle.secondary)
                        .padding(.horizontal, horizontalPadding)
                }
                #endif
            }
            .modifier(PhoneDetailPanel(bottom: 18))
        }
    }

    @ViewBuilder
    private var relatedSection: some View {
        #if os(tvOS)
        let titles = siloLikeThis.isEmpty ? related : siloLikeThis
        #else
        let titles = related
        #endif
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                // Named for what it holds, because a row of posters under a
                // bare "Related" does not say whether it is offering films or
                // series.
                #if os(tvOS)
                detailSectionTitle(siloLikeThis.isEmpty ? (subject.isSeries ? "Related Shows" : "Related Movies")
                                                       : "More Like This", symbol: "square.stack")
                #else
                detailSectionTitle(subject.isSeries ? "Similar Shows" : "Similar Movies", symbol: "square.stack")
                #endif
                #if !os(tvOS)
                MobileLibraryShelf(items: related, shape: .poster, discoversSources: true) { openSimilar($0) }
                Link("Suggestions · TMDB", destination: URL(string: "https://www.themoviedb.org/")!)
                    .font(.inter(.caption2)).foregroundStyle(LineupPresentationStyle.secondary)
                    .padding(.horizontal, horizontalPadding)
                #else
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: relatedItemSpacing) {
                        ForEach(titles, id: \.libraryKey) { title in
                            Group {
                                #if os(tvOS)
                                TVSelectable(drawsFocusChrome: false, action: { pushed = title }) {
                                    MediaItemCard(item: title, shape: .poster)
                                }
                                .tvHoldMenu(title.name, symbol: "film") { media.tvCardChoices(for: title) }
                                #else
                                NavigationLink(destination: MediaBrowseDestination(item: title)) {
                                    MediaItemCard(item: title, shape: .poster)
                                }
                                .lineupFlatButton()
                                #endif
                            }
                            .frame(width: relatedCardWidth, alignment: .topLeading)
                        }
                    }
                    // Give the focused card's lift room without changing the
                    // top edge shared by every poster in the row.
                    .padding(.vertical, 8)
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                // After a viewer scrolls far sideways there may be no control
                // geometrically above that poster. Treating the shelf as one
                // focus region lets an Up press return to the rows above.
                .lineupFocusRegion()
                #endif
            }
            .modifier(PhoneDetailPanel())
        }
    }

    /// A section's title: the television's large heading, the phone's
    /// panel header with its hairline.
    @ViewBuilder
    private func detailSectionTitle(_ title: String, symbol: String) -> some View {
        #if os(tvOS)
        TVShelfTitle(title: title, symbol: symbol)
            .padding(.horizontal, horizontalPadding)
        #else
        // The Library's own header: no box, so no hairline under it either.
        PhoneShelfHeader(title: title, symbol: symbol, divided: false) { EmptyView() }
        #endif
    }

    private var relatedCardWidth: CGFloat {
        #if os(tvOS)
        // Match the poster shelves in MediaCatalogsScreen. The old 145-point
        // phone width made TV artwork cramped and visually uneven.
        230
        #else
        145
        #endif
    }

    private var relatedItemSpacing: CGFloat {
        #if os(tvOS)
        22
        #else
        14
        #endif
    }

    @ViewBuilder
    private var seasonHeading: some View {
        if seasons.count > 1 {
            #if os(tvOS)
            // A Menu renders through tvOS's own chrome, which is the bulk this
            // screen had left. Same treatment as Add Shelf: no Menu.
            TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: { choosingSeason = true }) {
                HStack(spacing: 7) {
                    Text(selectedSeason?.name ?? "Episodes").font(sectionTitleFont)
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .modifier(MediaChromeSurface())
            }
            .tvChoices("Season", symbol: "list.number", isPresented: $choosingSeason) {
                seasons.map { season in
                    TVChoice(season.name, id: "\(season.id)", isSelected: season.id == selectedSeason?.id) {
                        Task { await loadSeason(season) }
                    }
                }
            }
            #else
            // The phone's episodes header has its own Seasons dropdown.
            Text(selectedSeason?.name ?? "Episodes").font(sectionTitleFont)
            #endif
        } else {
            Text(selectedSeason?.name ?? "Episodes").font(sectionTitleFont)
        }
    }

    // MARK: - Loading

    private func load() async {
        loading = true
        error = nil
        detail = nil
        nextUp = nil
        seasons = []; selectedSeason = nil; episodes = []
        pageReady = false
        #if os(tvOS)
        related = []
        preparedHero = nil
        #endif
        // A chart title has no server to ask: its page is TMDB's details.
        let loaded = media.isCatalogOnly(item) ? nil : try? await media.details(of: item)
        guard !Task.isCancelled else { return }
        detail = loaded ?? item
        favorite = (loaded ?? item).isFavorite || media.isLocalFavorite(loaded ?? item)
        let detailedItem = subject
        // While the viewer reads the page, so its VOD copies are waiting when
        // they choose to play.
        media.prepareProviderLookup(for: detailedItem)
        #if os(tvOS)
        // Build the complete first frame before focus enters the page. The
        // artwork is decoded once, rather than popping in through AsyncImage.
        async let relatedItems = media.related(to: detailedItem)
        let heroURLs = [media.backdropURL(for: detailedItem),
                        media.imageURL(for: detailedItem, width: 1280)].compactMap { $0 }
        async let heroData = Self.fetchHeroData(from: heroURLs)
        related = await relatedItems
        preparedHero = (await heroData).flatMap(UIImage.init(data:))
        #else
        // TMDB suggestions have their own task; they never hold up seasons,
        // episode/resume selection or the detail header.
        #endif
        // A film is the whole of itself: nothing underneath to go and get.
        guard subject.isSeries, !media.isCatalogOnly(item) else { loading = false; pageReady = true; return }
        do {
            let children = try await media.numberedChildren(of: item)
            let seasonList = children.filter { $0.type == "Season" }
            guard !seasonList.isEmpty else {
                // Some imported catalogs hang episodes straight off the item.
                seasons = []
                selectedSeason = nil
                episodes = children.filter(\.isPlayable)
                loading = false
                pageReady = true
                return
            }
            seasons = seasonList
            // Where the viewer is in the show -- an episode part-watched on
            // this device, else the one after the last they finished, else
            // the server's next one -- and the season it is in, so the page
            // opens where they were, with every other episode a choice away.
            nextUp = await media.resumeEpisode(in: subject)
            let season = nextUp?.parentIndexNumber ?? media.lastFinishedSeason(of: subject)
            await loadSeason(seasonList.first { $0.indexNumber == season }
                ?? seasonList.first { $0.indexNumber != 0 } ?? seasonList[0])
            pageReady = true
        } catch {
            self.error = error.localizedDescription
            loading = false
            pageReady = true
        }
    }

    #if !os(tvOS)
    private func openSimilar(_ item: MediaItem) {
        guard openingSimilar == nil else { return }
        similarTask?.cancel()
        let request = UUID()
        similarLookupID = request
        openingSimilar = item.libraryKey
        similarTask = Task { @MainActor in
            defer { if similarLookupID == request { openingSimilar = nil } }
            let copy = await media.libraryCopy(of: item)
            guard !Task.isCancelled, similarLookupID == request else { return }
            if let copy { pushed = copy }
            else if media.seerr.isConnected, let raw = LibraryMetadataIdentity.ids(item)["tmdb"], let id = Int(raw) {
                similarRequest = SeerrTitleRoute(id: id, kind: item.isSeries ? .tv : .movie, title: item.name)
            } else { similarTitle = item.name; similarUnavailable = true }
        }
    }

    private func setSeasonMenu(_ open: Bool) {
        guard seasonMenuOpen != open else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86)) {
            seasonMenuOpen = open
        }
    }

    /// The seasons, hung from the button that opens them: under it where
    /// there is room, above it where it sits near the foot of the screen.
    private func seasonDropdown(from button: CGRect, in size: CGSize) -> some View {
        let width = min(260, size.width - 32)
        let x = min(max(16, button.maxX - width), size.width - width - 16)
        let below = size.height - button.maxY - 24
        let above = button.minY - 24
        let opensUp = below < 200 && above > below
        let sections = [MobileMenuSection(id: "seasons", items: seasons.map { season in
            MobileMenuItem(season.name, id: "\(season.id)", isSelected: season.id == selectedSeason?.id) {
                Task { await loadSeason(season) }
            }
        })]
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(MobileMenuGlass.backdrop)
                .contentShape(Rectangle())
                .onTapGesture { setSeasonMenu(false) }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                if opensUp { Spacer(minLength: 0) } else { Color.clear.frame(height: button.maxY + 6) }
                MobileDropdownPanel(title: "Seasons", symbol: "list.number", sections: sections,
                                    maxHeight: opensUp ? above : below) { setSeasonMenu(false) }
                    .frame(width: width)
                if opensUp { Color.clear.frame(height: size.height - button.minY + 6) } else { Spacer(minLength: 0) }
            }
            .padding(.leading, x)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .transition(.opacity)
    }
    #endif

    private func loadSeason(_ season: MediaItem) async {
        selectedSeason = season
        loading = true
        error = nil
        do { episodes = try await media.numberedChildren(of: season).filter(\.isPlayable) }
        catch { self.error = error.localizedDescription }
        loading = false
    }

    // MARK: - Metrics

    private var detailGround: Color {
        #if os(tvOS)
        LineupStyle.background
        #else
        LineupPresentationStyle.ground
        #endif
    }

    private var detailText: Color {
        #if os(tvOS)
        LineupStyle.lightPurple
        #else
        LineupPresentationStyle.text
        #endif
    }

    private var castPortraitWidth: CGFloat {
        #if os(tvOS)
        // A name and a part under it, in type read from the couch.
        176
        #else
        96
        #endif
    }

    private var castSpacing: CGFloat {
        #if os(tvOS)
        24
        #else
        14
        #endif
    }

    private var castPortraitHeight: CGFloat {
        #if os(tvOS)
        235
        #else
        128
        #endif
    }

    #if !os(tvOS)
    private var castRequestKey: String {
        let ids = LibraryMetadataIdentity.ids(subject)
        return ([subject.libraryKey] + ids.keys.sorted().map { "\($0):\(ids[$0] ?? "")" }).joined(separator: "|")
    }
    #endif

    private var heroURL: URL? {
        #if os(tvOS)
        media.backdropURL(for: subject) ?? media.imageURL(for: subject, width: 1280)
        #else
        media.backdropURL(for: subject, width: 1280) ?? media.imageURL(for: subject, width: 900)
        #endif
    }
    /// Wider than any iPhone, so the hero is never decoded short of the screen
    /// it fills. It is one picture on one page; the saving is not worth a
    /// measurement pass to get it exact.
    private var heroWidth: CGFloat { 460 }
    #if os(tvOS)
    nonisolated private static func fetchHeroData(from urls: [URL]) async -> Data? {
        for url in urls {
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            if let (data, response) = try? await URLSession.shared.countedData(for: request),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode), !data.isEmpty { return data }
        }
        return nil
    }
    #endif
    private var heroRatio: CGFloat {
        #if os(tvOS)
        // Leave the first action inside the initial focus viewport. At 20:9
        // the focused Play button was below the fold, so tvOS auto-scrolled
        // the whole page on entry and clipped the tab/navigation chrome.
        3
        #else
        16 / 10
        #endif
    }
    /// How far the page's text reaches up into the fading art. Negative: it is
    /// closing the gap the stack would otherwise leave.
    private var contentRise: CGFloat {
        #if os(tvOS)
        -110
        #else
        -36
        #endif
    }
    /// Feather the landscape backdrop into the detail page's title block.
    private var fadeHeight: CGFloat {
        #if os(tvOS)
        250
        #else
        120
        #endif
    }
    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        70
        #else
        LineupPanelStyle.inset
        #endif
    }
    private var buttonHeight: CGFloat { 46 }
    private var trailerWidth: CGFloat {
        #if os(tvOS)
        360
        #else
        260
        #endif
    }
    private var titleFont: Font {
        #if os(tvOS)
        .inter(40, .heavy)
        #else
        .inter(.title, .heavy)
        #endif
    }
    private var sectionTitleFont: Font {
        #if os(tvOS)
        .inter(24, .heavy)
        #else
        .inter(.title3, .heavy)
        #endif
    }
}

#if os(tvOS)
/// Detail actions keep their pill silhouette at all times and communicate
/// focus with an even light and a rise, never with a frame. Play is white
/// already, so it waits a shade down and comes up to full white.
private struct TVMediaActionSurface: ViewModifier {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let prominent: Bool
    let selected: Bool

    func body(content: Content) -> some View {
        let fill = prominent ? Color.white.opacity(focused ? 1 : 0.82) : Color.black.opacity(focused ? 0.78 : 0.55)
        let glyph = prominent ? Color.black : selected ? LineupStyle.highlight : Color.white
        content
            .foregroundStyle(glyph)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 1))
            .lineupFocusLayer(focused && !prominent, in: Capsule())
            .lineupShadow(.lifted, on: focused)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: focused)
    }
}
#endif

/// An episode card says which episode it is and what happens in it, so a viewer
/// picks by the description rather than by guessing from a still.
struct MediaEpisodeCard: View {
    @Environment(MediaLibrary.self) private var media
    #if !os(tvOS)
    @Environment(\.displayScale) private var displayScale
    #endif
    #if os(tvOS)
    @State private var artworkFocused = false

    /// Three to a screen, wide enough for words read from the couch.
    static let tvWidth: CGFloat = 560
    /// Clear of the still beside it when the remote raises one.
    static let tvSpacing: CGFloat = 40
    // Sizes of its own rather than text styles, which some of the app's
    // fonts draw at the phone's size here.
    private static var codeFont: Font { .inter(25, .semibold) }
    private static var nameFont: Font { .inter(32, .bold) }
    private static var footerFont: Font { .inter(27, .medium) }
    private static let codeOpacity = 0.75
    private static let footerOpacity = 0.8
    private static let lineGap: CGFloat = 8
    #else
    private static var codeFont: Font { .inter(.caption, .semibold) }
    private static var nameFont: Font { .inter(.subheadline, .bold) }
    private static var footerFont: Font { .inter(.caption2) }
    private static let codeOpacity = 0.55
    private static let footerOpacity = 0.45
    private static let lineGap: CGFloat = 4
    #endif
    private let originalEpisode: MediaItem
    private var episode: MediaItem { media.displayItem(originalEpisode) }
    var onPlay: () -> Void = {}
    var onSummary: () -> Void = {}

    init(episode: MediaItem, onPlay: @escaping () -> Void = {}, onSummary: @escaping () -> Void = {}) {
        originalEpisode = episode
        self.onPlay = onPlay
        self.onSummary = onSummary
    }

    var body: some View {
        let playback = playbackPresentation
        return VStack(alignment: .leading, spacing: 7) {
            #if os(tvOS)
            TVSelectable(drawsFocusChrome: false, action: onPlay,
                         onFocusChange: { artworkFocused = $0 }) {
                artwork(playback: playback)
                    .frame(height: Self.tvWidth * 9 / 16)
            }
            .tvHoldMenu(episode.name, symbol: "tv") { media.tvEpisodeChoices(for: episode) }
            .accessibilityLabel("Play \(episode.name)")
            #else
            artwork(playback: playback)
                .aspectRatio(16 / 9, contentMode: .fit)
            #endif
            if let label = episode.episodeCode ?? episode.episodeLabel {
                Text(label).font(Self.codeFont)
                    .foregroundStyle(LineupStyle.lightPurple.opacity(Self.codeOpacity))
            }
            // The name, and right under it when it aired and how long it
            // runs. Room is kept for a two-line name and that line together,
            // so a short name keeps its date beside it and the summaries
            // below still line up from card to card.
            VStack(alignment: .leading, spacing: Self.lineGap) {
                Text("A\nA").font(Self.nameFont).lineLimit(2, reservesSpace: true)
                Text(" ").font(Self.footerFont)
            }
            .hidden()
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: Self.lineGap) {
                    Text(episode.name).font(Self.nameFont).lineLimit(2)
                    if !footer.isEmpty {
                        Text(footer).font(Self.footerFont).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(LineupStyle.lightPurple.opacity(Self.footerOpacity))
                    }
                }
            }
            if let overview = episode.overview, !overview.isEmpty {
                #if os(tvOS)
                TVMediaSummaryPreview(text: overview, compact: true, action: onSummary)
                    .tvHoldMenu(episode.name, symbol: "tv") { media.tvEpisodeChoices(for: episode) }
                #else
                Text(overview).font(.inter(.caption))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(LineupStyle.lightPurple.opacity(0.6))
                #endif
            }
            LibraryMetadataCredit(item: episode, interactive: false)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LineupStyle.lightPurple)
        .task(id: media.metadataRequestKey(for: originalEpisode)) {
            await media.resolveMetadata(for: originalEpisode)
        }
    }

    private func artwork(playback: MediaCardPlayback?) -> some View {
        artworkFrame(playback: playback)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(LineupStyle.line, lineWidth: 1))
                .lineupFocusLayer(episodeArtworkIsFocused, in: RoundedRectangle(cornerRadius: 12, style: .continuous), over: .artwork)
                .overlay(alignment: .topLeading) {
                    if playback?.watched == true {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(LineupStyle.background)
                            .frame(width: 26, height: 26)
                            .background(LineupStyle.lightPurple, in: Circle())
                            .padding(8)
                    }
                }
                #if !os(tvOS)
                .overlay(alignment: .topTrailing) {
                    if let rec = MobileSiloDownloadManager.shared.completedRecord(for: episode), rec.isCompleted {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(LineupStyle.highlight)
                            .padding(4)
                            .background(Color.black.opacity(0.68), in: Circle())
                            .padding(8)
                    }
                }
                #endif
    }

    @ViewBuilder private func artworkFrame(playback: MediaCardPlayback?) -> some View {
        #if os(tvOS)
        TVMediaArtwork(playback: playback) { picture }
        #else
        Color.clear.frame(maxWidth: .infinity)
            .overlay { picture }
            .overlay(alignment: .bottom) {
                if let playback { MediaArtworkProgress(playback: playback) }
            }
        #endif
    }

    private var picture: some View {
        ZStack {
            LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            #if os(tvOS)
            LineupArtView(url: media.imageURL(for: episode, width: Int(Self.tvWidth * 2)), width: Self.tvWidth) { loaded in
                if let image = loaded { image.resizable().scaledToFill() }
                else { Image(systemName: "film.fill").font(.inter(.largeTitle)) }
            }
            #else
            let size = MobileLibraryArtworkSize(width: 265, ratio: 16 / 9, scale: displayScale)
            MobileLibraryArtView(url: media.imageURL(for: episode, width: size.width), pixels: size.longestEdge) { loaded in
                if let image = loaded { image.resizable().scaledToFill() }
                else { Image(systemName: "film.fill").font(.inter(.largeTitle)) }
            }
            #endif
        }
    }

    private var episodeArtworkIsFocused: Bool {
        #if os(tvOS)
        artworkFocused
        #else
        false
        #endif
    }

    private var playbackPresentation: MediaCardPlayback? {
        media.cardPlayback(for: episode, asShow: false)
    }

    private var footer: String {
        [episode.formattedAirDate, episode.formattedRuntime]
            .compactMap { $0 }.joined(separator: "  \u{00B7}  ")
    }
}

struct MediaPlayableCard: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.playMedia) private var playMedia
    @Environment(\.mediaStreamScope) private var streamScope
    let item: MediaItem
    var shape: MediaArtShape = .poster
    var onFocusChange: ((Bool) -> Void)? = nil
    #if os(tvOS)
    var leadingTVChoices: () -> [TVChoice] = { [] }
    #else
    /// What a held touch offers before the usual choices: taking a card off
    /// a server's own Continue Watching, say.
    var leadingMenuItems: () -> [MobileMenuItem] = { [] }
    #endif
    /// Only for a card shown outside the Library tab, which has no tab to
    /// hand the title to.
    @State private var choosingSource = false

    var body: some View {
        #if os(tvOS)
        TVSelectable(drawsFocusChrome: false, action: choose, onFocusChange: onFocusChange) {
            MediaItemCard(item: item, shape: shape)
        }
            .tvHoldMenu(item.name, symbol: item.type == "Episode" ? "tv" : "film") {
                leadingTVChoices() + media.tvCardChoices(for: item)
            }
            .lineupFullScreenCover(isPresented: $choosingSource) {
                MediaSourcePicker(item: item, scope: streamScope)
            }
        #else
        MediaItemCard(item: item, shape: shape)
            .lineupHoldMenu(item.name, symbol: item.type == "Episode" ? "tv" : "film",
                            items: { leadingMenuItems() + media.cardMenuItems(for: item) }, action: choose)
            .lineupFullScreenCover(isPresented: $choosingSource) {
                MediaSourcePicker(item: item, scope: streamScope)
            }
        #endif
    }

    /// The Library tab opens the streams, so the player outlives this card.
    private func choose() {
        if let playMedia { playMedia(item, scope: streamScope) } else { choosingSource = true }
    }
}

#if !os(tvOS)
extension MediaLibrary {
    /// What a touch held on a Library card offers: leaving Continue
    /// Watching, and for an episode, watched and favorite.
    func cardMenuItems(for item: MediaItem) -> [MobileMenuItem] {
        guard !isCatalogOnly(item) else { return [] }
        var items: [MobileMenuItem] = []
        if isInContinueWatching(item) {
            items.append(MobileMenuItem("Remove from Continue Watching", symbol: "rectangle.stack.badge.minus",
                                        isDestructive: true) {
                self.removeFromContinueWatching(item)
            })
        }
        if item.type == "Episode" { items += episodeMenuItems(for: item) }
        if let collections = collectionMenu(for: item) { items.append(collections) }
        return items
    }

    /// An episode's own: watched, and the Favorites library.
    func episodeMenuItems(for episode: MediaItem) -> [MobileMenuItem] {
        let watched = isWatched(episode)
        let favorite = isLocalFavorite(episode)
        return [
            MobileMenuItem(watched ? "Remove from Watched" : "Mark Watched",
                           symbol: watched ? "eye.slash" : "eye") {
                Task { await self.setEpisodePlayedAndAdvance(!watched, for: episode) }
            },
            MobileMenuItem(favorite ? "Remove from Favorites" : "Add to Favorites",
                           symbol: favorite ? "heart.slash" : "heart") {
                self.setLocalFavorite(!favorite, for: episode)
                Task { await self.setFavorite(!favorite, for: episode) }
            }
        ]
    }
}
#endif

#if os(tvOS)
extension MediaLibrary {
    /// What holding Select on a Library card offers: leaving Continue
    /// Watching, and for an episode, watched and favorite. One list, whether
    /// the card opens a page or the streams.
    func tvCardChoices(for item: MediaItem) -> [TVChoice] {
        var choices: [TVChoice] = []
        if isInContinueWatching(item) {
            choices.append(TVChoice("Remove from Continue Watching", symbol: "rectangle.stack.badge.minus",
                                    isDestructive: true) {
                self.removeFromContinueWatching(item)
            })
        }
        if item.isPlayable { choices += tvEpisodeChoices(for: item) }
        if let collections = tvCollectionChoice(for: item) { choices.append(collections) }
        return choices
    }

    /// Movies and episodes both offer watched status and Favorites.
    func tvEpisodeChoices(for episode: MediaItem) -> [TVChoice] {
        let watched = isWatched(episode)
        let favorite = isLocalFavorite(episode)
        return [
            TVChoice(watched ? "Mark Unwatched" : "Mark Watched", symbol: watched ? "eye.slash" : "eye") {
                Task { await self.setEpisodePlayedAndAdvance(!watched, for: episode) }
            },
            TVChoice(favorite ? "Remove from Favorites" : "Add to Favorites",
                     symbol: favorite ? "heart.slash" : "heart") {
                self.setLocalFavorite(!favorite, for: episode)
                Task { await self.setFavorite(!favorite, for: episode) }
            }
        ]
    }
}
#endif

// MARK: - Silo on a title's page

extension MediaDetailScreen {
    /// What Silo adds to the page of a film or show from a Silo server.
    fileprivate func loadSiloExtras() async {
        siloExtras = nil; siloLikeThis = []; inWatchlist = false; siloProfileID = nil
        guard let server = media.siloServer(of: item) else { return }
        #if !os(tvOS)
        if siloDownloads.capability(for: server.profile.id) == nil {
            _ = await siloDownloads.refreshCapability(for: server.profile, client: server.client)
        }
        #endif
        guard ["Movie", "Series"].contains(item.type) else { return }
        guard let found = try? await server.client.siloTitleExtras(itemID: item.id, isMovie: item.type == "Movie"),
              !Task.isCancelled else { return }
        siloProfileID = server.profile.id
        siloExtras = found
        inWatchlist = found.inWatchlist
        // Opened from Silo's own Library: Silo's More Like This, from what
        // is on the server, in place of the suggestions from TMDB.
        guard pageScope == server.profile.id,
              let similar = try? await server.client.siloSimilar(itemID: item.id), !Task.isCancelled else { return }
        siloLikeThis = similar.map { $0.servedBy(server.profile.id) }
    }

    fileprivate func toggleSiloWatchlist() {
        guard !savingWatchlist, let server = media.siloServer(of: item) else { return }
        let on = !inWatchlist
        inWatchlist = on
        savingWatchlist = true
        Task {
            defer { savingWatchlist = false }
            do {
                try await server.client.siloSetWatchlist(itemID: item.id, on: on)
                media.setSiloWatchlist(item, on: on, profileID: server.profile.id)
            }
            catch { inWatchlist = !on }
        }
    }

    fileprivate func openSiloPerson(named name: String) {
        guard let id = siloExtras?.people[name], let profile = siloProfileID else { return }
        #if os(tvOS)
        siloPerson = TVSiloPersonRoute(profileID: profile, personID: id, name: name)
        #else
        siloPerson = MobileSiloPersonRoute(profileID: profile, personID: id, name: name)
        #endif
    }

    #if !os(tvOS)
    fileprivate func episodeContextMenuItems(for episode: MediaItem) -> [MobileMenuItem] {
        var items = media.episodeMenuItems(for: episode)
        guard let server = media.siloServer(of: episode) ?? media.siloServer(of: subject) else { return items }
        if let existing = siloDownloads.record(for: episode, profileID: server.profile.id) {
            if existing.isCompleted {
                items.insert(MobileMenuItem("Play Downloaded", symbol: "arrow.down.circle.fill") {
                    playingOffline = MobileOfflineVideoSession(record: existing, nextEpisode: nil, startsOver: false)
                }, at: 0)
            }
            items.append(MobileMenuItem(existing.isCompleted ? "Remove Download" : "Cancel Download",
                                        symbol: "trash", isDestructive: true) {
                siloDownloads.deleteDownload(id: existing.id, client: server.client)
            })
        } else if siloDownloads.canDownload(on: server.profile.id) {
            items.insert(MobileMenuItem("Download Episode", symbol: "arrow.down.circle") {
                Task {
                    await siloDownloads.startMovieOrEpisodeDownload(
                        item: episode,
                        seriesItem: subject,
                        profile: server.profile,
                        client: server.client,
                        quality: "original"
                    )
                }
            }, at: 0)
        }
        return items
    }

    fileprivate var watchlistButton: some View {
        Button(action: toggleSiloWatchlist) {
            Image(systemName: inWatchlist ? "bookmark.fill" : "bookmark")
                .font(.system(size: 21, weight: .semibold))
                .frame(width: buttonHeight, height: buttonHeight)
        }
        .buttonStyle(MobileLibraryDetailButtonStyle(selected: inWatchlist))
        .accessibilityLabel(inWatchlist ? "Remove from Watchlist" : "Add to Watchlist")
    }

    /// The films of a film's box set the server has, in order.
    @ViewBuilder
    fileprivate var siloBoxSetSection: some View {
        if let set = siloExtras?.boxSet, let profile = siloProfileID {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    detailSectionTitle(set.title, symbol: "rectangle.stack")
                    let facts = [set.years, "\(set.items.count) movies"].compactMap { $0 }.joined(separator: " · ")
                    Text(facts).font(.inter(.caption, .semibold))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                        .padding(.horizontal, horizontalPadding)
                }
                MobileLibraryShelf(items: set.items.map { $0.servedBy(profile) }, shape: .poster) { title in
                    guard title.id != item.id else { return }
                    pushed = title
                }
            }
            .modifier(PhoneDetailPanel())
        }
    }

    /// Silo's More Like This, on a page opened from Silo's own Library.
    @ViewBuilder
    fileprivate var siloLikeThisSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            detailSectionTitle("More Like This", symbol: "square.stack")
            MobileLibraryShelf(items: siloLikeThis, shape: .poster) { pushed = $0 }
        }
        .modifier(PhoneDetailPanel())
    }
    #else
    @ViewBuilder
    fileprivate var tvSiloBoxSetSection: some View {
        if let set = siloExtras?.boxSet, let profile = siloProfileID {
            VStack(alignment: .leading, spacing: 14) {
                detailSectionTitle("Box Set", symbol: "rectangle.stack")
                TVServerLibraryChip(title: set.title, symbol: "rectangle.stack", detail: set.years, chosen: false) {
                    siloBoxSet = TVSiloBoxSetRoute(profileID: profile, set: set)
                }
                .padding(.horizontal, horizontalPadding)
            }
            .lineupFocusRegion()
        }
    }

    fileprivate func playTheme(_ theme: SiloThemeTrack) {
        guard let server = media.siloServer(of: item) else { return }
        stopTheme()
        activeThemeID = theme.id
        let ownerID = siloExtras?.themeOwnerID ?? item.id
        themeTask = Task {
            do {
                let url = try await server.client.siloThemePlaybackURL(itemID: ownerID, themeID: theme.id)
                guard !Task.isCancelled else { return }
                let asset = AVURLAsset(url: url)
                guard try await asset.load(.isPlayable) else { throw MediaIntegrationError.invalidResponse }
                guard !Task.isCancelled else { return }
                themePlayer.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                themePlayer.play()
            } catch {
                guard !Task.isCancelled else { return }
                stopTheme()
                themeUnavailable = true
            }
        }
    }

    fileprivate func stopTheme() {
        themeTask?.cancel()
        themeTask = nil
        themePlayer.pause()
        themePlayer.replaceCurrentItem(with: nil)
        activeThemeID = nil
    }

    fileprivate func openTVTrailer(_ url: URL) {
        stopTheme()
        guard var route = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(route.host?.lowercased() ?? ""),
              route.path == "/watch", route.queryItems?.contains(where: { $0.name == "v" }) == true else {
            openURL(url)
            return
        }
        route.host = "www.youtube.com"
        route.scheme = "youtube"
        guard let appURL = route.url else { return }
        openURL(appURL) { accepted in
            if !accepted { trailerUnavailable = true }
        }
    }
    #endif
}
