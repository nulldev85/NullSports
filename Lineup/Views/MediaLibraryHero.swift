import SwiftUI
import Observation
#if os(tvOS)
import UIKit
#endif

#if os(iOS)
/// Measure the foreground safe area before the Library scroller expands.
/// A fold or a split-window move can change either margin independently.
struct MobileLibraryHeroViewport<Content: View>: View {
    let extendsArtwork: Bool
    @ViewBuilder let content: (EdgeInsets) -> Content

    var body: some View {
        GeometryReader { viewport in
            let safe = viewport.safeAreaInsets
            let margins = EdgeInsets(top: 0, leading: extendsArtwork ? safe.leading : 0,
                                     bottom: 0, trailing: extendsArtwork ? safe.trailing : 0)
            content(margins)
                .ignoresSafeArea(.container, edges: extendsArtwork ? .horizontal : [])
        }
    }
}

extension View {
    /// Return an artwork layer to the scroller's full width after the stack
    /// has inset its foreground content around the system controls.
    func mobileHeroArtworkMargins(_ margins: EdgeInsets) -> some View {
        padding(.leading, -margins.leading)
            .padding(.trailing, -margins.trailing)
            .allowsHitTesting(false)
    }
}
#endif

/// A full-bleed top-ten carousel sourced from the catalog chosen in Account.
/// It advances gently when left alone. Changing the page by touch restarts the
/// four-second interval, so it never fights a swipe or immediately skips the
/// title the viewer deliberately chose.
struct MediaLibraryHero: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let catalog: MediaCatalog
    let onOpen: (MediaItem) -> Void
    #if !os(tvOS)
    let scrollActivity: MobileLibraryScrollActivity
    var artworkMargins = EdgeInsets()
    /// The page colour: set to each title's as the hero comes to it, and
    /// what the hero's picture fades into.
    var tint: MobileLibraryTint? = nil
    #endif
    @State private var index = 0
    @State private var isDragging = false
    @State private var isVisible = false
    /// Each title's ratings once found, so a slide shown again has its chips.
    @State private var ratings: [String: MediaRatings] = [:]
    /// Whether each title has playable results in the user's connected IPTV playlist(s).
    @State private var playlistStatus: [String: MediaLibrary.PlaylistAvailability] = [:]
    #if !os(tvOS)
    /// Each title's textless key art once looked for: its URL, or nil when
    /// it has none and keeps its backdrop.
    @State private var posters: [String: URL?] = Self.knownPosters

    /// The same, for as long as the app is open. Found before the Library is
    /// opened (`TabWarmup`), the hero draws its first picture at once.
    private static var knownPosters: [String: URL?] = [:]

    static func remember(_ poster: URL, for item: MediaItem) {
        if knownPosters.count > 200 { knownPosters.removeAll() }
        knownPosters[item.libraryKey] = .some(poster)
    }

    /// The size the hero's picture was last made at, which is the screen's
    /// width and its margins; the screen's width before there has been one.
    private static let pixelsKey = "Lineup.library.heroPixels.v1"
    static var pixels: Int {
        let saved = UserDefaults.standard.integer(forKey: pixelsKey)
        return saved > 0 ? saved : LineupArt.pixels(for: UIScreen.main.bounds.width)
    }
    private static func rememberPixels(_ pixels: Int) {
        guard pixels > 0, UserDefaults.standard.integer(forKey: pixelsKey) != pixels else { return }
        UserDefaults.standard.set(pixels, forKey: pixelsKey)
    }

    /// The picture for a title whose key art has been looked for.
    static func picture(for item: MediaItem, poster: URL?, in media: MediaLibrary) -> URL? {
        poster ?? media.backdropURL(for: item, width: artWidth) ?? media.imageURL(for: item, width: artWidth)
    }
    #endif

    private var items: [MediaItem] {
        MediaHeroCatalogSelection.featuredItems(in: catalog)
            .map { media.displayItem($0) }
            .filter { media.shouldShowInLibrary($0) }
    }

    var body: some View {
        Group {
            #if os(tvOS)
            if !items.isEmpty {
                heroSlide(item: items[min(index, items.count - 1)])
                    .overlay(alignment: .bottom) { pageIndicator }
                    .accessibilityAction(named: Text("Next title")) { move(1) }
                    .accessibilityAction(named: Text("Previous title")) { move(-1) }
            }
            #else
            if !items.isEmpty {
                GeometryReader { viewport in
                    let current = min(index, items.count - 1)
                    let rotates = isVisible && scenePhase == .active && !voiceOver
                        && !isDragging && !scrollActivity.isActive
                    let pixels = LineupArt.pixels(for: viewport.size.width + artworkMargins.leading + artworkMargins.trailing)
                    // Two overlapping slides fade together, including last to
                    // first. A page controller otherwise jumps across the list.
                    ZStack {
                        heroSlide(item: items[current])
                            .frame(width: viewport.size.width, height: viewport.size.height)
                            .id(items[current].libraryKey)
                            .transition(.opacity)
                    }
                    .animation(LibraryHeroRotation.animation(reduceMotion: reduceMotion),
                               value: items[current].libraryKey)
                    .overlay(alignment: .bottom) { pageIndicator }
                    .accessibilityAction(named: Text("Next title")) { move(1) }
                    .accessibilityAction(named: Text("Previous title")) { move(-1) }
                    .gesture(MobileLibraryHeroSwipe(onInteractionChanged: { isDragging = $0 },
                                                    onSwipe: move))
                    .task(id: LibraryHeroRotationKey(items: items.map(\.libraryKey), index: current,
                                                    enabled: rotates, pixels: pixels)) {
                        guard rotates else { return }
                        await rotate(pixels: pixels)
                    }
                    // Every title's key art, the one showing first. Kept
                    // across launches once found, so this is quick after
                    // the first time.
                    .task(id: isVisible ? items.map(\.libraryKey) : []) {
                        guard isVisible else { return }
                        Self.rememberPixels(pixels)
                        let ordered = Array(items[current...]) + Array(items[..<current])
                        for title in ordered where posters[title.libraryKey] == nil {
                            let found = await media.textlessPoster(for: title)
                            guard !Task.isCancelled else { return }
                            if let found { Self.remember(found, for: title) }
                            withAnimation(.easeInOut(duration: 0.35)) { posters[title.libraryKey] = .some(found) }
                        }
                    }
                    // The page behind takes this title's colour -- only while
                    // the hero is on screen: a tab kept alive behind another
                    // one does no colour work.
                    .task(id: isVisible ? pictureURL(for: items[current]) : nil) {
                        guard isVisible, let tint else { return }
                        let shown = items[current]
                        let colour = await MobileArtworkTint.tint(pictureURL(for: shown))
                        guard !Task.isCancelled else { return }
                        MobileArtworkTint.remember(colour, title: shown.libraryKey)
                        tint.show(colour)
                    }
                    .task(id: LibraryHeroRotationKey(items: items.map(\.libraryKey), index: current,
                                                    enabled: isVisible && scenePhase == .active,
                                                    pixels: pixels)) {
                        let candidates = items
                        guard isVisible, scenePhase == .active, candidates.count > 1 else { return }
                        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                        // Only the next two hero titles, never every Library
                        // poster. Existing API/image coalescers bound the work.
                        await withTaskGroup(of: Void.self) { group in
                            for step in 1...min(2, candidates.count - 1) {
                                let upcoming = candidates[(current + step) % candidates.count]
                                group.addTask(priority: .utility) { await media.warmTitleLogos(for: upcoming) }
                            }
                            // The colours either side, so a swipe either way
                            // or the next turn changes colour with the slide.
                            for step in Set([1, candidates.count - 1]) {
                                let beside = candidates[(current + step) % candidates.count]
                                let picture = pictureURL(for: beside)
                                group.addTask(priority: .utility) {
                                    let colour = await MobileArtworkTint.tint(picture)
                                    MobileArtworkTint.remember(colour, title: beside.libraryKey)
                                }
                            }
                        }
                    }
                }
            }
            #endif
        }
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        .frame(height: heroHeight)
        .clipped()
        #else
        .aspectRatio(Self.phoneHeroAspect, contentMode: .fit)
        #endif
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; isDragging = false }
        #if os(tvOS)
        // Any focused control inside the hero participates in the same
        // carousel. A left/right press therefore changes the feature directly
        // instead of first requiring focus to land on a tiny chevron.
        .onMoveCommand { direction in
            switch direction {
            case .left: move(-1)
            case .right: move(1)
            default: break
            }
        }
        #endif
        .onChange(of: catalog.id) { _, _ in index = 0 }
        .onChange(of: items.count) { _, count in
            if count == 0 { index = 0 }
            else { index = min(index, count - 1) }
        }
        // The title on screen, then the one after it, so the next slide
        // arrives with its chips already found.
        .task(id: items.indices.contains(index) ? media.metadataRequestKey(for: items[index]) : "") {
            if media.hideUnavailablePlaylistTitles {
                await media.warmPlaylistAvailabilityCatalogs()
                guard !Task.isCancelled else { return }
            }
            guard !items.isEmpty else { return }
            let current = min(index, items.count - 1)
            for offset in [current, (current + 1) % items.count] {
                let item = items[offset]
                await media.resolveMetadata(for: item)
                guard !Task.isCancelled else { return }
                if offset == current, media.hasAnySource {
                    await media.observeLiveSourceAvailability(for: media.displayItem(item)) { status in
                        guard !Task.isCancelled else { return }
                        if status != .hidden {
                            playlistStatus[item.libraryKey] = status
                        }
                    }
                    guard !Task.isCancelled else { return }
                }
                guard ratings[item.libraryKey] == nil else { continue }
                let found = await media.ratings(for: item)
                guard !Task.isCancelled else { return }
                ratings[item.libraryKey] = found
            }
        }
    }

    private func heroSlide(item: MediaItem) -> some View {
        GeometryReader { slide in
            let contentWidth = max(0, slide.size.width - heroHorizontalPadding * 2)
            let contentHeight = max(0, slide.size.height - heroTopPadding - heroBottomPadding)
            let readableWidth = min(copyWidth, contentWidth)
            #if os(tvOS)
            let artworkWidth = slide.size.width
            let artworkHeight = slide.size.height
            #else
            let artworkWidth = slide.size.width + artworkMargins.leading + artworkMargins.trailing
            #endif

            ZStack(alignment: .bottomLeading) {
                #if os(tvOS)
                ZStack {
                    LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    LineupArtView(url: artworkURL(for: item),
                                  // Decode for the resting viewport. Pulling
                                  // transforms the cached picture, without
                                  // changing the loader's pixel/cache key.
                                  width: artworkWidth) { image in
                        if let image { image.resizable().scaledToFill() }
                        else { Color.clear }
                    }
                }
                .frame(width: artworkWidth, height: artworkHeight)
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.9), location: 0),
                    .init(color: .black.opacity(0.5), location: 0.5),
                    .init(color: .clear, location: 0.86)
                ], startPoint: .leading, endPoint: .trailing)
                // Keep the picture alive almost to the first shelf, then finish
                // on the exact Library background at the seam. The older fade
                // became opaque too early and left a dead band above Continue
                // Watching even though the artwork itself filled the hero.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.72),
                    .init(color: .black.opacity(0.12), location: 0.9),
                    .init(color: LineupStyle.background.opacity(0.25), location: 0.98),
                    .init(color: LineupStyle.background, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                #endif

                VStack(alignment: .center, spacing: heroSpacing) {
                    Spacer(minLength: 0)

                    #if os(tvOS)
                    Text(item.name)
                        .font(.inter(titleSize, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(width: readableWidth, alignment: .center)
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                    #else
                    MobileFanartTitle(item: item, width: readableWidth,
                                      height: min(92, titleSize * 2.1), alignment: .center) {
                        Text(item.name)
                            .font(.inter(titleSize, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(width: readableWidth, alignment: .center)
                            .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                    }
                    #endif

                    Group {
                        if let shown = ratings[item.libraryKey] ?? media.knownRatings(for: item), !shown.isEmpty {
                            MediaRatingChips(ratings: shown)
                        } else {
                            Color.clear.frame(height: MediaRatingMetrics.height)
                        }
                    }

                    if !metadata(for: item).isEmpty {
                        Text(metadata(for: item).joined(separator: "  ·  "))
                            .font(.inter(metaSize, .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                            .frame(width: readableWidth, alignment: .center)
                    }

                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.inter(overviewSize))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(overviewLines)
                            .multilineTextAlignment(.center)
                            .frame(width: readableWidth, alignment: .center)
                    }

                    if media.hasAnySource {
                        playlistAvailabilityBadge(for: item)
                            .padding(.top, 2)
                    }

                    #if os(tvOS)
                    MediaHeroButton(title: item.hasDetailPage ? "Details" : "Play",
                                    symbol: item.hasDetailPage ? "info.circle.fill" : "play.fill") {
                        onOpen(item)
                    }
                    .frame(width: min(buttonMaxWidth, contentWidth), alignment: .center)
                    #endif
                }
                // This frame is explicit rather than an ideal/max width. A
                // long title can wrap inside it, but can never make a TabView
                // page wider and move its leading edge off screen again.
                .frame(width: contentWidth, height: contentHeight, alignment: .bottom)
                .padding(.horizontal, heroHorizontalPadding)
                .padding(.top, heroTopPadding)
                .padding(.bottom, heroBottomPadding)
            }
            .frame(width: slide.size.width, height: slide.size.height)
            #if os(tvOS)
            .clipped()
            #else
            .background(alignment: .top) {
                phoneArtwork(for: item, width: artworkWidth, slideHeight: slide.size.height)
            }
            #endif
        }
        .contentShape(Rectangle())
        #if !os(tvOS)
        // A horizontal swipe changes title; a tap opens it. The artwork is
        // the iPhone affordance, without a redundant Details button.
        .onTapGesture { onOpen(item) }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(item.hasDetailPage ? "View details for \(item.name)" : "Play \(item.name)")
        #endif
    }

    /// The year, the genres and the running time, under the ratings.
    private func metadata(for item: MediaItem) -> [String] {
        [item.productionYear.map(String.init),
         item.genres?.prefix(3).joined(separator: ", "),
         item.formattedRuntime]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    @ViewBuilder
    private func playlistAvailabilityBadge(for item: MediaItem) -> some View {
        let status = playlistStatus[item.libraryKey] ?? media.liveAvailabilityCache[item.libraryKey]
        Group {
            switch status {
            case .checking:
                HStack(spacing: 6) {
                    LineupBarsLoader(size: availabilityIconSize)
                    Text("Checking sources…")
                        .font(.inter(availabilityFontSize, .medium))
                        .foregroundStyle(.white.opacity(0.68))
                }
                .transition(.opacity)
            case .available(_, let isCheckingMore):
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: availabilityIconSize, weight: .semibold))
                        .foregroundStyle(Color(red: 0.25, green: 0.82, blue: 0.44))
                    Text(status?.availableLabel ?? "Available in Playlist")
                        .font(.inter(availabilityFontSize, .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                    if isCheckingMore {
                        LineupBarsLoader(size: availabilityIconSize)
                    }
                }
                .transition(.opacity)
            case .unavailable:
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: availabilityIconSize, weight: .semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.63, blue: 0.14))
                    Text(media.unavailableSourceLabel)
                        .font(.inter(availabilityFontSize, .medium))
                        .foregroundStyle(.white.opacity(0.78))
                }
                .transition(.opacity)
            case .hidden, .none:
                Color.clear.frame(height: availabilityRowHeight)
            }
        }
        .frame(height: availabilityRowHeight)
        .animation(.easeInOut(duration: 0.2), value: status)
    }

    #if !os(tvOS)
    /// The picture behind the iPhone hero's title: the title's textless key
    /// art, tall, at full strength down past the middle of the hero, then
    /// fading out slowly behind the logo and details -- gone by the foot,
    /// where the page's colour carries on alone. The picture fades itself, so
    /// that colour is the one layer behind it and there is never a seam. A
    /// title with no textless art has its backdrop filled into the same
    /// shape.
    @ViewBuilder
    private func phoneArtwork(for item: MediaItem, width: CGFloat, slideHeight: CGFloat) -> some View {
        // Nothing until it is known whether the title has key art, so a
        // backdrop never shows for a moment and is then swapped.
        let url = posters[item.libraryKey] == nil ? nil : pictureURL(for: item)
        let depth = max(slideHeight, 1)
        // Key art drawn at its own width, its top at the top; a backdrop
        // filled into the hero's shape.
        let pictureHeight = hasPoster(item) ? max(depth, width * 1.5) : depth
        ZStack(alignment: .top) {
            LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            LineupArtView(url: url,
                          // Decode for the resting viewport. Pulling
                          // transforms the cached picture, without
                          // changing the loader's pixel/cache key.
                          width: width) { image in
                if let image { image.resizable().scaledToFill() } else { Color.clear }
            }
            .frame(width: width, height: pictureHeight)
            .clipped()
        }
        .frame(width: width, height: depth, alignment: .top)
        .clipped()
        .overlay {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.36), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: artworkMargins.leading)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.36)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: artworkMargins.trailing)
            }
        }
        // Whole down to two fifths of the hero, then thinning out steadily
        // behind the logo and ratings, gone a little before the foot so the
        // description sits on the colour alone.
        .mask {
            LinearGradient(stops: [
                .init(color: .black, location: 0.4),
                .init(color: .black.opacity(0.68), location: 0.49),
                .init(color: .black.opacity(0.47), location: 0.57),
                .init(color: .black.opacity(0.3), location: 0.64),
                .init(color: .black.opacity(0.12), location: 0.71),
                .init(color: .black.opacity(0.04), location: 0.75),
                .init(color: .clear, location: 0.8)
            ], startPoint: .top, endPoint: .bottom)
        }
        .mobileLibraryArtworkZoom()
        .mobileHeroArtworkMargins(artworkMargins)
    }

    /// The hero's width to its height: tall enough for the title's key art
    /// to fill most of the screen, the logo and details rising into its fade.
    static let phoneHeroAspect: CGFloat = 3 / 4
    #endif

    /// What the hero draws for a title: on iPhone its textless key art once
    /// found, otherwise -- and on Apple TV -- its backdrop.
    private func pictureURL(for item: MediaItem) -> URL? {
        #if !os(tvOS)
        if let found = posters[item.libraryKey], let poster = found { return poster }
        #endif
        return artworkURL(for: item)
    }

    #if !os(tvOS)
    private func hasPoster(_ item: MediaItem) -> Bool {
        if let found = posters[item.libraryKey] { return found != nil }
        return false
    }
    #endif

    private func artworkURL(for item: MediaItem) -> URL? {
        media.backdropURL(for: item, width: Self.artWidth) ?? media.imageURL(for: item, width: Self.artWidth)
    }

    private func rotate(pixels: Int) async {
        let candidates = items
        guard candidates.count > 1 else { return }
        let current = min(index, candidates.count - 1)
        let next = (current + 1) % candidates.count
        for offset in [current, next, (next + 1) % candidates.count] {
            LineupArt.prefetch(pictureURL(for: candidates[offset]), pixels: pixels)
        }
        while !Task.isCancelled {
            do { try await Task.sleep(for: LibraryHeroRotation.interval) } catch { return }
            guard !Task.isCancelled else { return }
            #if !os(tvOS)
            // Not before it is known which picture the next title shows.
            guard posters[candidates[next].libraryKey] != nil else { continue }
            #endif
            let nextArtwork = pictureURL(for: candidates[next])
            guard LineupArt.isResolved(nextArtwork, pixels: pixels) else {
                // A transient error isn't cached; try again without dropping
                // the picture already on screen or duplicating an active load.
                LineupArt.prefetch(nextArtwork, pixels: pixels)
                continue
            }
            #if !os(tvOS)
            // Its colour too, so the page changes with the picture.
            if MobileArtworkTint.known(nextArtwork) == nil {
                let colour = await MobileArtworkTint.tint(nextArtwork)
                MobileArtworkTint.remember(colour, title: candidates[next].libraryKey)
                guard !Task.isCancelled else { return }
            }
            #endif
            move(1)
            return
        }
    }

    #if os(tvOS)
    private static let artWidth = 1800
    // From the physical top edge through the tab-bar chrome and down to the
    // first shelf, this gives tvOS the same cinematic proportion as iPhone.
    private var heroHeight: CGFloat { 700 }
    private var heroHorizontalPadding: CGFloat { 72 }
    private var heroTopPadding: CGFloat { 40 }
    private var heroBottomPadding: CGFloat { 76 }
    private var heroSpacing: CGFloat { 10 }
    private var titleSize: CGFloat { 48 }
    private var metaSize: CGFloat { 16 }
    private var overviewSize: CGFloat { 17 }
    private var overviewLines: Int { 2 }
    private var copyWidth: CGFloat { 720 }
    private var buttonMaxWidth: CGFloat { 190 }
    private var availabilityFontSize: CGFloat { 15 }
    private var availabilityIconSize: CGFloat { 16 }
    private var availabilityRowHeight: CGFloat { 24 }
    #else
    private static let artWidth = 1100
    private var heroHorizontalPadding: CGFloat { 22 }
    // Artwork runs behind the status/navigation area; copy begins below it.
    private var heroTopPadding: CGFloat { 82 }
    private var heroBottomPadding: CGFloat { 42 }
    private var heroSpacing: CGFloat { 8 }
    private var titleSize: CGFloat { 34 }
    private var metaSize: CGFloat { 13 }
    private var overviewSize: CGFloat { 14 }
    private var overviewLines: Int { 2 }
    private var copyWidth: CGFloat { 390 }
    private var buttonMaxWidth: CGFloat { 145 }
    private var availabilityFontSize: CGFloat { 12.5 }
    private var availabilityIconSize: CGFloat { 13.5 }
    private var availabilityRowHeight: CGFloat { 20 }
    #endif

    private var pageIndicator: some View {
        HStack(spacing: 5) {
            ForEach(items.indices, id: \.self) { page in
                #if os(tvOS)
                Capsule()
                    .fill(.white.opacity(page == index ? 0.92 : 0.3))
                    .frame(width: page == index ? 18 : 5, height: 5)
                #else
                Capsule()
                    .fill(page == index ? LineupStyle.highlight : Color.white.opacity(0.32))
                    .frame(width: page == index ? 20 : 5, height: 5)
                #endif
            }
        }
        #if os(tvOS)
        .padding(.bottom, 28)
        #else
        .padding(.bottom, 14)
        #endif
        .animation(.easeOut(duration: 0.2), value: index)
        .accessibilityHidden(true)
    }

    private func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let animation = LibraryHeroRotation.animation(reduceMotion: reduceMotion)
        let target = (min(index, items.count - 1) + delta + items.count) % items.count
        withAnimation(animation) { index = target }
        #if !os(tvOS)
        // The page's colour in the same breath as the picture, when it is
        // known already -- as it is for the titles either side.
        if let known = MobileArtworkTint.known(pictureURL(for: items[target])) {
            tint?.show(known, animation: animation)
        }
        #endif
    }
}

struct MediaHeroButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        #if os(tvOS)
        TVSelectable(scale: LineupStyle.controlLift, action: action) { label }
        #else
        Button(action: action) { label }.lineupFlatButton()
        #endif
    }

    private var label: some View {
        Label(title, systemImage: symbol)
            .font(.inter(buttonFont, .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, buttonInset)
            .frame(height: buttonHeight)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(.white.opacity(0.2), lineWidth: 1))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
    }

    #if os(tvOS)
    private var buttonFont: CGFloat { 17 }
    private var buttonInset: CGFloat { 18 }
    private var buttonHeight: CGFloat { 50 }
    #else
    private var buttonFont: CGFloat { 14 }
    private var buttonInset: CGFloat { 13 }
    private var buttonHeight: CGFloat { 42 }
    #endif
}

/// Account owns personalization; the Library hero only presents the result.
/// Keeping the choice here also gives it enough room to explain how many of a
/// shelf's titles will be used instead of putting a settings icon over art.
struct LibraryHeroSettingsView: View {
    @Environment(MediaLibrary.self) private var media

    /// Something the hero can feature: a shelf already on the Library, or
    /// any list the Library could add as one.
    private struct Choice: Identifiable {
        enum Pick {
            case shelf(MediaCatalog)
            case list(LibraryHeroSource)
        }
        let id: String
        let title: String
        let detail: String?
        let pick: Pick
    }

    private struct ChoiceGroup: Identifiable {
        let id: String
        let title: String
        let detail: String?
        /// The logo of the server the group is named for.
        var brand: MediaServerBrand? = nil
        let choices: [Choice]
    }

    /// The shelves first, then every list Add Shelf offers, grouped the way
    /// it groups them.
    private var groups: [ChoiceGroup] {
        var groups: [ChoiceGroup] = []
        let shelves = media.heroCatalogChoices.filter(MediaHeroCatalogSelection.features).map { catalog in
            Choice(id: catalog.id, title: media.shelfTitle(catalog),
                   detail: [featured(MediaHeroCatalogSelection.featuredItems(in: catalog).count),
                            media.serverName(for: catalog)]
                       .compactMap { $0 }.joined(separator: " · "),
                   pick: .shelf(catalog))
        }
        groups.append(ChoiceGroup(id: "shelves", title: "YOUR SHELVES", detail: "Already in the Library",
                                  choices: shelves))
        let several = media.profiles.count > 1
        for server in media.profiles {
            let owner = several ? " · " + server.name.uppercased() : ""
            let brand = several ? MediaServerBrand.of(server) : nil
            groups.append(ChoiceGroup(id: server.id.uuidString + "|libraries", title: "LIBRARIES" + owner,
                                      detail: nil, brand: brand,
                                      choices: media.availableLibraries(on: server).map(rootChoice)))
            groups.append(ChoiceGroup(id: server.id.uuidString + "|catalogs", title: "IMPORTED CATALOGS" + owner,
                                      detail: nil, brand: brand,
                                      choices: media.availableCatalogs(on: server).map(rootChoice)))
        }
        let categories = media.availableProviderShelves
        for profile in media.providerVOD.shown {
            let name = profile.name.uppercased()
            groups.append(ChoiceGroup(id: "provider|films|" + profile.id.uuidString, title: "MOVIES · " + name,
                                      detail: "Film categories from \(profile.name)",
                                      choices: categories.films.filter { $0.serverID == profile.id }.map(rootChoice)))
            groups.append(ChoiceGroup(id: "provider|shows|" + profile.id.uuidString, title: "SERIES · " + name,
                                      detail: "Series categories from \(profile.name)",
                                      choices: categories.shows.filter { $0.serverID == profile.id }.map(rootChoice)))
        }
        for section in MDBListCatalogSection.allCases {
            let lists = media.availableMDBListCatalogs.filter { $0.section == section }
            groups.append(ChoiceGroup(id: "mdblist|" + section.rawValue, title: section.title,
                                      detail: section.detail,
                                      choices: lists.map { list in
                                          Choice(id: list.shelfID, title: list.name,
                                                 detail: list.itemCount.map { "\($0) list titles" },
                                                 pick: .list(LibraryHeroSource(mdbListID: list.id, name: list.name)))
                                      }))
        }
        return groups.filter { !$0.choices.isEmpty }
    }

    private func rootChoice(_ root: MediaItem) -> Choice {
        Choice(id: MediaCatalog.id(for: root), title: root.name,
               // A server that does not count a library's titles reports
               // none; that is not an empty library, so nothing is said.
               detail: root.childCount.flatMap { $0 > 0 ? ($0 == 1 ? "1 title" : "\($0) titles") : nil },
               pick: .list(LibraryHeroSource(root: root, name: root.name)))
    }

    private func featured(_ count: Int) -> String {
        let shown = min(10, count)
        return "\(shown) featured title\(shown == 1 ? "" : "s")"
    }

    private func choose(_ choice: Choice) {
        #if os(iOS)
        if media.heroPreferences.mode == .selected {
            switch choice.pick {
            case .shelf(let catalog): media.toggleHeroSource(media.mixSource(for: catalog))
            case .list(let source): media.toggleHeroSource(source)
            }
            return
        }
        #endif
        if media.selectedHeroCatalogID == choice.id {
            media.clearHeroSelection()
            return
        }
        switch choice.pick {
        case .shelf(let catalog): media.selectHeroCatalog(catalog)
        case .list(let source): Task { await media.selectHeroSource(source) }
        }
    }

    /// The lists that are read on request, so every one is offered.
    private func loadSources() async {
        async let mdbList: Void = media.loadMDBListIntegration()
        async let provider: Void = media.loadProviderCatalog()
        _ = await (mdbList, provider)
    }

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                PageTitle(eyebrow: "Library", title: "Library Hero",
                          detail: "Choose any list to feature its first ten titles in the Library hero, or select it again to return to automatic.")
                if groups.isEmpty {
                    LineupUnavailableView("No Lists", systemImage: "rectangle.stack.badge.plus",
                        description: Text("Add a media server, then choose a list here."))
                        .frame(maxWidth: .infinity, minHeight: 280)
                        .mediaFocusAnchor()
                } else {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 14) {
                            groupHeading(group)
                            ForEach(group.choices) { choice in
                                TVSelectable(scale: LineupStyle.controlLift, action: { choose(choice) }) {
                                    choiceRow(choice)
                                }
                            }
                        }
                        .lineupFocusRegion()
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 70).padding(.vertical, 48)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
        .task { await loadSources() }
        #else
        let visibleGroups = media.heroPreferences.mode == .shuffle ? [] : groups
        List {
            Section {
                Picker("Hero Sources", selection: Binding(get: { media.heroPreferences.mode },
                                                          set: { media.setHeroMode($0) })) {
                    ForEach(LibraryHeroMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }
                if media.heroPreferences.mode == .shuffle {
                    Button("Shuffle Again") { media.shuffleHero() }
                }
            } footer: {
                switch media.heroPreferences.mode {
                case .single: Text("Feature the first ten titles from one source. Tap a selected source again to return to automatic.")
                case .selected: Text("Choose up to five sources. The hero takes turns featuring their titles, up to ten in total.")
                case .shuffle: Text("Feature up to ten titles drawn from the catalogs on your Library screen. The mix changes each time Lineup launches.")
                }
            }
            if media.heroPreferences.mode == .selected {
                let available = Set(visibleGroups.flatMap { $0.choices.map(\.id) })
                let missing = media.heroPreferences.sources.filter { !available.contains($0.id) }
                if !missing.isEmpty {
                    Section("Unavailable Sources") {
                        ForEach(missing, id: \.id) { source in
                            Button("Remove \(source.name)") { media.toggleHeroSource(source) }
                        }
                    }
                }
            }
            if visibleGroups.isEmpty && media.heroPreferences.mode != .shuffle {
                LineupUnavailableView("No Lists", systemImage: "rectangle.stack.badge.plus",
                    description: Text("Add a media server, then choose a list here."))
                    .listRowBackground(Color.clear)
            } else if media.heroPreferences.mode != .shuffle {
                ForEach(visibleGroups) { group in
                    Section {
                        ForEach(group.choices) { choice in
                            Button { choose(choice) } label: { choiceRow(choice) }
                                .buttonStyle(.plain)
                                .disabled(media.heroPreferences.mode == .selected
                                    && media.heroPreferences.sources.count >= LibraryHeroPreferences.limit
                                    && !media.heroPreferences.sources.contains { $0.id == choice.id })
                        }
                    } header: {
                        groupHeading(group)
                    }
                    .listRowBackground(LineupPanelStyle.listCard)
                    .listRowSeparatorTint(LineupPanelStyle.listSeparator)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(LineupPanelStyle.listGround)
        .navigationTitle("Library Hero")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadSources() }
        #endif
    }

    private func groupHeading(_ group: ChoiceGroup) -> some View {
        HStack(spacing: 7) {
            if let brand = group.brand {
                MediaServerLogo(brand: brand).frame(width: headingLogoSize, height: headingLogoSize)
            }
            #if os(tvOS)
            Text(group.title)
                .font(.inter(headingSize, .heavy)).tracking(1.4)
                .foregroundStyle(LineupPresentationStyle.text.opacity(0.5))
                .lineLimit(1)
            #else
            Text(group.title).modifier(LineupGroupHeading()).lineLimit(1)
            #endif
        }
        .textCase(nil)
    }

    private func choiceRow(_ choice: Choice) -> some View {
        #if os(iOS)
        let selected = media.heroPreferences.mode == .selected
            ? media.heroPreferences.sources.contains { $0.id == choice.id }
            : media.selectedHeroCatalogID == choice.id
        #else
        let selected = media.selectedHeroCatalogID == choice.id
        #endif
        let busy = media.loadingHeroSource == choice.id
        return HStack(spacing: 16) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: rowSymbolSize, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? LineupStyle.highlight : LineupPresentationStyle.secondary)
                .frame(width: rowSymbolFrame)
            VStack(alignment: .leading, spacing: 4) {
                Text(choice.title).font(.inter(rowTitleSize, .semibold)).lineLimit(1)
                if let detail = choice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.inter(rowDetailSize))
                        .foregroundStyle(LineupPresentationStyle.text.opacity(0.58))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if busy {
                ProgressView().controlSize(.small)
            } else if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: checkSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .accessibilityLabel("Selected")
            }
        }
        .foregroundStyle(LineupPresentationStyle.text)
        .padding(.horizontal, rowHorizontalPadding)
        .frame(minHeight: rowHeight)
        #if os(tvOS)
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(LineupStyle.line, lineWidth: 1))
        #endif
        .contentShape(Rectangle())
    }

    #if os(tvOS)
    private var rowSymbolSize: CGFloat { 25 }
    private var rowSymbolFrame: CGFloat { 42 }
    private var rowTitleSize: CGFloat { 21 }
    private var rowDetailSize: CGFloat { 15 }
    private var checkSize: CGFloat { 24 }
    private var rowHorizontalPadding: CGFloat { 24 }
    private var rowHeight: CGFloat { 82 }
    private var headingSize: CGFloat { 13 }
    private var headingLogoSize: CGFloat { 16 }
    #else
    private var rowSymbolSize: CGFloat { 20 }
    private var rowSymbolFrame: CGFloat { 30 }
    private var rowTitleSize: CGFloat { 16 }
    private var rowDetailSize: CGFloat { 13 }
    private var checkSize: CGFloat { 20 }
    private var rowHorizontalPadding: CGFloat { 0 }
    private var rowHeight: CGFloat { 58 }
    private var headingSize: CGFloat { 11 }
    private var headingLogoSize: CGFloat { 13 }
    #endif
}
