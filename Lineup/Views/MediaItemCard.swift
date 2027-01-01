import SwiftUI
import Observation
#if os(tvOS)
import UIKit
#endif

/// IMDb, TMDB, Rotten Tomatoes, Metacritic and Letterboxd as dark chips,
/// each source named in its own colour the way the sites' own badges are.
struct MediaRatingChips: View {
    let ratings: MediaRatings
    var centered = false

    private typealias Metrics = MediaRatingMetrics

    var body: some View {
        #if os(iOS)
        // Five sources can be wider than a phone: the chips tighten before
        // they take a second line.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.gap) { chips(tight: false) }.fixedSize()
            HStack(spacing: Metrics.tightGap) { chips(tight: true) }.fixedSize()
            BadgeFlow(spacing: Metrics.tightGap, centered: centered) { chips(tight: true) }
        }
        #else
        HStack(spacing: Metrics.gap) { chips(tight: false) }
            .fixedSize()
        #endif
    }

    @ViewBuilder
    private func chips(tight: Bool) -> some View {
        if let imdb = ratings.imdb {
            let shown = String(format: "%.1f", imdb)
            chip("Rating-IMDb", spoken: "IMDb", spokenValue: shown, tight: tight) { value(shown, tight: tight) }
        }
        if let tmdb = ratings.tmdb {
            let shown = String(format: "%.1f", tmdb)
            chip("Rating-TMDB", spoken: "TMDB", spokenValue: shown, tight: tight) { value(shown, tight: tight) }
        }
        if let tomatoes = ratings.rottenTomatoes {
            chip("Rating-RT", spoken: "Rotten Tomatoes", spokenValue: "\(tomatoes)%", tight: tight) {
                value("\(tomatoes)%", tight: tight)
            }
        }
        if let metascore = ratings.metacritic {
            chip("Rating-Metacritic", spoken: "Metacritic", spokenValue: "\(metascore)", tight: tight) {
                metascoreBox(metascore, tight: tight)
            }
        }
        if let stars = ratings.letterboxd {
            // Three dots side by side: as wide as IMDb's badge at a little
            // over half the height.
            chip("Rating-Letterboxd", spoken: "Letterboxd", spokenValue: String(format: "%.1f out of 5", stars),
                 logoScale: 0.62, tight: tight) {
                value(String(format: "%.1f", stars), tight: tight)
            }
        }
    }

    private func value(_ text: String, tight: Bool) -> some View {
        Text(text)
            .font(.interDigits(tight ? Metrics.tightValueSize : Metrics.valueSize, .bold))
            .foregroundStyle(Color.white)
    }

    /// The Metascore in the box Metacritic draws it in: green from 61,
    /// yellow from 40, red below.
    private func metascoreBox(_ score: Int, tight: Bool) -> some View {
        let fill = score >= 61 ? Color(red: 0, green: 0.808, blue: 0.478)
            : score >= 40 ? Color(red: 1, green: 0.741, blue: 0.247) : Color(red: 1, green: 0.408, blue: 0.455)
        let size = tight ? Metrics.tightValueSize : Metrics.valueSize
        return Text("\(score)")
            .font(.interDigits(size, .bold))
            .foregroundStyle(Color.black)
            .padding(.horizontal, 4)
            .frame(minWidth: size * 1.7, minHeight: size * 1.35)
            .background(fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    /// Each site by its own mark rather than its name in letters: IMDb's
    /// yellow badge, TMDB's square mark and the Tomatometer's tomato, all
    /// the same height.
    private func chip<Value: View>(_ logo: String, spoken: String, spokenValue: String,
                                   logoScale: CGFloat = 1, tight: Bool,
                                   @ViewBuilder value: () -> Value) -> some View {
        let content = value()
        return HStack(spacing: tight ? Metrics.tightInner : Metrics.inner) {
            Image(logo)
                .resizable()
                .scaledToFit()
                .frame(height: (tight ? Metrics.tightLogo : Metrics.logo) * logoScale)
                .accessibilityHidden(true)
            content
        }
        .padding(.horizontal, tight ? Metrics.tightPadding : Metrics.padding)
        .frame(height: Metrics.height)
        .background(Metrics.fill, in: RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spoken) \(spokenValue)")
    }
}

enum MediaRatingMetrics {
    static let fill = Color(red: 0.15, green: 0.16, blue: 0.19).opacity(0.9)
    #if os(tvOS)
    static let height: CGFloat = 42
    static let padding: CGFloat = 14
    static let gap: CGFloat = 12
    static let inner: CGFloat = 11
    static let logo: CGFloat = 26
    static let valueSize: CGFloat = 22
    static let radius: CGFloat = 10
    // One row always fits a television.
    static let tightPadding = padding
    static let tightGap = gap
    static let tightInner = inner
    static let tightLogo = logo
    static let tightValueSize = valueSize
    #else
    static let height: CGFloat = 30
    static let padding: CGFloat = 9
    static let gap: CGFloat = 8
    static let inner: CGFloat = 7
    static let logo: CGFloat = 18
    static let valueSize: CGFloat = 15
    static let radius: CGFloat = 8
    /// The same chips a little closer, for a row that would not fit.
    static let tightPadding: CGFloat = 6
    static let tightGap: CGFloat = 6
    static let tightInner: CGFloat = 5
    static let tightLogo: CGFloat = 15
    static let tightValueSize: CGFloat = 13
    #endif
}

#if os(tvOS)
/// A cover's animation, over its still, for as long as the card is in focus.
/// Nothing is fetched or decoded until the remote has rested on the card a
/// moment, so passing along a shelf costs nothing; a still cover never
/// shows anything here. The frames play in Core Animation, off the main
/// thread, and stop when focus moves on and this view goes.
struct TVAnimatedArtwork: View {
    let url: URL
    let width: CGFloat
    @State private var animation: UIImage?

    var body: some View {
        Group {
            if let animation {
                TVAnimatedImageView(image: animation).transition(.opacity)
            }
        }
        .task(id: url) {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            let found = await LineupArt.animation(url, pixels: LineupArt.pixels(for: width))
            guard !Task.isCancelled, let found else { return }
            withAnimation(.easeOut(duration: 0.2)) { animation = found }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TVAnimatedImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// BetterPosters' rated poster, drawn over the ordinary one, as the phone's
/// `MobileRatedPoster` does: keeps a stable outer view identity so an arriving
/// rated URL never tears down an in-flight poster load, and automatically
/// falls back to TMDB artwork (`secondaryFallback`) if the primary server
/// image fails.
struct TVRatedPoster<Content: View>: View {
    let url: URL?
    let fallback: URL?
    let secondaryFallback: URL?
    let width: CGFloat
    private let content: (Image?, Bool) -> Content

    @State private var ordinaryImage: UIImage?
    @State private var ratedImage: UIImage?
    @State private var hasSettled = false
    @Environment(\.lineupArtDeferred) private var deferred

    init(url: URL?, fallback: URL?, secondaryFallback: URL? = nil, width: CGFloat,
         @ViewBuilder content: @escaping (Image?, Bool) -> Content) {
        self.url = url
        self.fallback = fallback
        self.secondaryFallback = secondaryFallback
        self.width = width
        self.content = content
        let pixels = LineupArt.pixels(for: width)
        _ordinaryImage = State(initialValue: LineupArt.ready(fallback, pixels: pixels)
            ?? LineupArt.ready(secondaryFallback, pixels: pixels))
        let ratedURL = (url != nil && url != fallback) ? url : nil
        _ratedImage = State(initialValue: LineupArt.ready(ratedURL, pixels: pixels))
    }

    init(url: URL?, fallback: URL?, secondaryFallback: URL? = nil, width: CGFloat,
         @ViewBuilder content: @escaping (Image?) -> Content) {
        self.init(url: url, fallback: fallback, secondaryFallback: secondaryFallback, width: width) { image, _ in
            content(image)
        }
    }

    private struct OrdinaryKey: Equatable {
        let fallback: URL?
        let secondary: URL?
        let deferred: Bool
    }

    private struct RatedKey: Equatable {
        let url: URL?
        let deferred: Bool
    }

    var body: some View {
        let pixels = LineupArt.pixels(for: width)
        let effectiveRatedURL = (url != nil && url != fallback) ? url : nil
        let resolvedRated = ratedImage ?? LineupArt.ready(effectiveRatedURL, pixels: pixels)
        let resolvedOrdinary = ordinaryImage
            ?? LineupArt.ready(fallback, pixels: pixels)
            ?? LineupArt.ready(secondaryFallback, pixels: pixels)
        let finalImage = (resolvedRated ?? resolvedOrdinary).map { Image(uiImage: $0) }
        let hasCandidate = fallback != nil || secondaryFallback != nil || effectiveRatedURL != nil
        let isLoading = finalImage == nil && hasCandidate && !hasSettled && !deferred

        ZStack {
            Color.clear
                .frame(width: 0, height: 0)
                .task(id: OrdinaryKey(fallback: fallback, secondary: secondaryFallback, deferred: deferred)) {
                    await loadOrdinary(pixels: pixels)
                }
            Color.clear
                .frame(width: 0, height: 0)
                .task(id: RatedKey(url: effectiveRatedURL, deferred: deferred)) {
                    await loadRated(effectiveRatedURL, pixels: pixels)
                }
            content(finalImage, isLoading)
        }
    }

    private func loadOrdinary(pixels: Int) async {
        let candidates = [fallback, secondaryFallback].compactMap { $0 }
        guard !candidates.isEmpty else {
            if ordinaryImage != nil { ordinaryImage = nil }
            hasSettled = true
            return
        }
        if deferred {
            let held = candidates.lazy.compactMap { LineupArt.ready($0, pixels: pixels) }.first
            if ordinaryImage !== held { ordinaryImage = held }
            return
        }
        if let held = candidates.lazy.compactMap({ LineupArt.ready($0, pixels: pixels) }).first {
            LineupArt.drawn(candidates.first { LineupArt.ready($0, pixels: pixels) != nil }, pixels: pixels)
            if ordinaryImage !== held { ordinaryImage = held }
            hasSettled = true
            return
        }
        hasSettled = false
        if ordinaryImage != nil { ordinaryImage = nil }
        var seen: Set<URL> = []
        for candidate in candidates where seen.insert(candidate).inserted {
            if let loaded = await LineupArt.load(candidate, pixels: pixels) {
                guard !Task.isCancelled else { return }
                ordinaryImage = loaded
                hasSettled = true
                return
            }
            guard !Task.isCancelled else { return }
        }
        hasSettled = true
    }

    private func loadRated(_ ratedURL: URL?, pixels: Int) async {
        guard let ratedURL else {
            if ratedImage != nil { ratedImage = nil }
            return
        }
        if deferred {
            let held = LineupArt.ready(ratedURL, pixels: pixels)
            if ratedImage !== held { ratedImage = held }
            return
        }
        if let held = LineupArt.ready(ratedURL, pixels: pixels) {
            LineupArt.drawn(ratedURL, pixels: pixels)
            if ratedImage !== held { ratedImage = held }
            return
        }
        if ratedImage != nil { ratedImage = nil }
        let loaded = await LineupArt.load(ratedURL, pixels: pixels)
        guard !Task.isCancelled else { return }
        ratedImage = loaded
    }
}

/// Clean living-room poster placeholder shown while artwork loads or when a
/// title has no poster available.
private struct TVPosterPlaceholder: View {
    let title: String
    let isFolder: Bool
    let isLoading: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.14, green: 0.145, blue: 0.175),
                    Color(red: 0.085, green: 0.09, blue: 0.115)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(Color.white.opacity(0.45))
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: isFolder ? "rectangle.stack.fill" : "film")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text(title)
                        .font(.inter(18, .bold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 18)
                }
            }
        }
    }
}
#endif

/// An episode's primary image is a 16:9 still and a movie's is a portrait poster.
/// Choosing per item is what left a shelf ragged, so a screen picks one shape
/// from what it is showing and every card on it is cut to that shape.
enum MediaArtShape {
    case poster
    case still
    case square

    var ratio: CGFloat {
        switch self {
        case .poster: 2 / 3
        case .still: 16 / 9
        case .square: 1
        }
    }

    var isPoster: Bool { self == .poster }

    func showTitle(for item: MediaItem) -> String? {
        guard isPoster, item.type == "Episode", let title = item.seriesName,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return title
    }

    /// - Parameter landscape: the Library's Landscape Posters setting: a
    ///   row of films and shows is drawn wide instead of as posters.
    static func forItems<C: Collection>(_ items: C, shelfID: String? = nil,
                                        landscape: Bool = false) -> MediaArtShape where C.Element == MediaItem {
        if shelfID == LibraryShelfOrder.continueWatching { return .poster }
        if items.isEmpty { return .poster }
        if items.allSatisfy(\.isAudiobook) { return .square }
        // A row whose art is wide -- an AIOStreams catalog of collections
        // drawn landscape, say -- is drawn wide, rather than cut down to a
        // poster's middle third.
        if items.allSatisfy({ !$0.isPlayable && !$0.hasDetailPage && ($0.primaryImageAspectRatio ?? 0) > 1.2 }) {
            return .still
        }
        if landscape, items.allSatisfy({ ["Movie", "Series"].contains($0.type) }) { return .still }
        return items.contains(where: { $0.type != "Episode" }) ? .poster : .still
    }
}

struct MediaItemCard: View {
    @Environment(MediaLibrary.self) private var media
    #if !os(tvOS)
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .subheadline) private var titleHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) private var metadataHeight: CGFloat = 16

    /// A streaming service, a collection or a folder: a card that stands for
    /// a group of titles rather than one.
    private var isGrouping: Bool { Self.isGrouping(item) }

    static func isGrouping(_ item: MediaItem) -> Bool {
        StreamingService.service(for: item) != nil
            || ["BoxSet", "CollectionFolder", "Folder", "UserView"].contains(item.type)
    }

    /// How many titles a group holds, when the server says.
    private var groupingCount: String? {
        guard let count = item.childCount, count > 0 else { return nil }
        return count == 1 ? "1 TITLE" : "\(count) TITLES"
    }
    #endif
    #if os(tvOS)
    @Environment(\.lineupTVSelectableFocused) private var artworkFocused
    #endif
    private let originalItem: MediaItem
    private var item: MediaItem { media.displayItem(originalItem) }
    var shape: MediaArtShape = .poster

    private let showsResumeProgress: Bool

    init(item: MediaItem, shape: MediaArtShape = .poster, showsResumeProgress: Bool = false) {
        self.showsResumeProgress = showsResumeProgress
        originalItem = item
        self.shape = shape
    }

    var body: some View {
        let item = media.displayItem(originalItem)
        let playback = playbackPresentation(for: item)
        return VStack(alignment: .leading, spacing: 10) {
            // A resizable image keeps its own pixel size as its ideal size, so an
            // aspect box built around the art still took the shape of whatever the
            // server sent: shelves stayed ragged, and a 16:9 episode still grew
            // past its cell and painted over the cards beside it. The box is a
            // clear rectangle with no size of its own, sized from the width the
            // grid offers, and the art hangs off it as an overlay where filling
            // and cropping cannot reach the layout.
            artworkFrame(item: item, playback: playback)
                .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(posterBorderColor, lineWidth: 1))
                .lineupFocusLayer(artworkIsFocused, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous), over: .artwork)
                // An episode the server does not have yet: the day it airs.
                .overlay(alignment: .topLeading) {
                    if let label = item.upcomingLabel {
                        Text(label)
                            .font(.inter(upcomingLabelSize, .heavy)).tracking(LineupPanelStyle.headerTracking)
                            .foregroundStyle(LineupStyle.text)
                            .padding(.horizontal, upcomingLabelSize * 0.8).padding(.vertical, upcomingLabelSize * 0.4)
                            .background(LineupPanelStyle.fill.opacity(0.92), in: Capsule())
                            .padding(upcomingLabelSize * 0.8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if playback?.watched == true {
                        #if os(tvOS)
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .black, design: .rounded))
                            .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                            .frame(width: 32, height: 32)
                            .background(Color.black.opacity(0.76), in: Circle())
                            .overlay(Circle().strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.6), lineWidth: 1.4))
                            .padding(10)
                        #else
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.74), in: Circle())
                            .overlay(Circle().strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.55), lineWidth: 1))
                            .padding(8)
                        #endif
                    }
                }
            #if os(tvOS)
            Text(item.name).font(titleFont).lineLimit(2, reservesSpace: true)
                .foregroundStyle(artworkIsFocused ? Color.white : Color.white.opacity(0.70))
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
            #else
            if Self.isGrouping(item) {
                // A service or a collection is its artwork and its name. A row
                // of them is all one kind, so nothing below has to line up
                // with a film's year, and no empty lines are held for it.
                // One line, so a row of them is only as tall as it needs.
                Text(item.name).font(titleFont).foregroundStyle(Color.white.opacity(0.95)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                if let count = item.childCount, count > 0 {
                    Text(count == 1 ? "1 TITLE" : "\(count) TITLES")
                        .font(.inter(.caption2, .medium))
                        .foregroundStyle(Color.white.opacity(0.54))
                        .lineLimit(1)
                }
            } else {
                // Two lines are held whether or not the title needs them, so
                // the line under it lands on the same baseline across a row.
                Text(shape.showTitle(for: item) ?? item.name)
                    .font(titleFont)
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(2, reservesSpace: true)
                    .frame(height: titleHeight, alignment: .topLeading)
                // The television shows a poster and its title and nothing
                // more; the phone keeps the line on every card, so a row
                // stays even.
                HStack(spacing: 7) {
                    if shape.isPoster && item.type == "Episode" {
                        Text([item.episodeCode, shape.showTitle(for: item) == nil ? nil : item.name]
                            .compactMap { $0 }.joined(separator: " · "))
                    } else if item.isAudiobook {
                        Text("AUDIOBOOK")
                        if let duration = item.formattedRuntime { Text("· \(duration)") }
                        else if let year = item.productionYear { Text("· \(String(year))") }
                    } else if item.isEbook {
                        Text("EBOOK")
                        if let year = item.productionYear { Text("· \(String(year))") }
                    } else {
                        Text(item.type.uppercased())
                        if let year = item.productionYear { Text("· \(String(year))") }
                        if let count = item.childCount, count > 0 { Text("· \(count)") }
                    }
                }
                .font(.inter(.caption2, .medium))
                .foregroundStyle(Color.white.opacity(0.52))
                .lineLimit(1)
                .frame(height: metadataHeight, alignment: .topLeading)
            }
            #endif
        }
        .foregroundStyle(LineupStyle.lightPurple)
        .task(id: media.metadataRequestKey(for: originalItem)) {
            guard !originalItem.isAudiobook && !originalItem.isEbook else { return }
            // Avoid spawning metadata fetches for cards flicked past during fast scroll.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            await media.resolveMetadata(for: originalItem)
        }
        .task(id: media.betterPostersEnabled ? originalItem.libraryKey : "") {
            guard !originalItem.isAudiobook && !originalItem.isEbook else { return }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            await media.resolveBetterPosterIdentity(for: originalItem)
        }
    }

    private var artworkIsFocused: Bool {
        #if os(tvOS)
        artworkFocused
        #else
        false
        #endif
    }

    @ViewBuilder private func artworkFrame(item: MediaItem, playback: MediaCardPlayback?) -> some View {
        #if os(tvOS)
        TVMediaArtwork(playback: playback) { picture(for: item) }
            .aspectRatio(shape.ratio, contentMode: .fit)
        #else
        Color.clear.frame(maxWidth: .infinity)
            .aspectRatio(shape.ratio, contentMode: .fit)
            .overlay { picture(for: item) }
            .overlay(alignment: .bottom) {
                if let playback {
                    if showsResumeProgress {
                        if !playback.watched, playback.fraction > 0 {
                            MediaProgressTrack(fraction: playback.fraction, thickness: 3, rounded: false, rest: 0.28)
                                .accessibilityHidden(true)
                        }
                    } else {
                        MediaArtworkProgress(playback: playback)
                    }
                }
            }
        #endif
    }

    private func picture(for item: MediaItem) -> some View {
        ZStack {
            if let service = StreamingService.service(for: item) {
                StreamingServicePoster(service: service)
            } else {
                LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                #if os(tvOS)
                // BetterPosters' rated poster over the ordinary one, with
                // TMDB secondary fallback when the primary server image fails.
                let primaryArtURL = Self.artworkURL(for: item, shape: shape, in: media)
                TVRatedPoster(url: shape.isPoster ? media.betterPosterURL(for: item) : nil,
                              fallback: primaryArtURL,
                              secondaryFallback: media.fallbackPosterURL(for: item),
                              width: artWidth) { loaded, isLoading in
                    if let image = loaded {
                        image.resizable().scaledToFill()
                    } else {
                        TVPosterPlaceholder(title: shape.showTitle(for: item) ?? item.name,
                                            isFolder: item.isFolder,
                                            isLoading: isLoading)
                    }
                }
                // An animated cover plays on the card in focus, and only
                // there: a row of them all moving at once is noise.
                if artworkIsFocused, let primaryArtURL {
                    TVAnimatedArtwork(url: primaryArtURL, width: artWidth)
                }
                #else
                let art = Self.art(for: item, shape: shape, in: media, scale: displayScale)
                MobileRatedPoster(url: shape.isPoster ? media.betterPosterURL(for: item) : nil,
                                  fallback: art.url,
                                  secondaryFallback: media.fallbackPosterURL(for: item),
                                  pixels: art.pixels,
                                  // Set once: the poster this card first
                                  // shows is the one it keeps.
                                  settleKey: [originalItem.libraryKey, "\(shape)", "\(art.pixels)",
                                              "\(media.betterPostersEnabled)", media.betterPostersTemplate,
                                              "\(media.serverPostersEnabled)"].joined(separator: "|")) { loaded, isLoading in
                    if let image = loaded {
                        image.resizable().scaledToFill()
                    } else {
                        MobilePosterPlaceholder(title: shape.showTitle(for: item) ?? item.name,
                                                isFolder: item.isFolder,
                                                isLoading: isLoading)
                    }
                }
                #endif
                // A wide film or show on its backdrop: its logo, low left,
                // over a soft shade, as landscape art carries its title.
                if Self.drawsLandscapeLogo(item, shape: shape, in: media) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                    LineupTitleLogo(item: item, width: landscapeLogoSize.width, height: landscapeLogoSize.height,
                                    alignment: .bottomLeading, shadowed: false, keepsFirst: true,
                                    keepKey: "landscape|" + originalItem.libraryKey) { EmptyView() }
                        .padding(landscapeLogoSize.inset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var landscapeLogoSize: (width: CGFloat, height: CGFloat, inset: CGFloat) {
        #if os(tvOS)
        (170, 52, 16)
        #else
        (112, 34, 10)
        #endif
    }


    /// A show's poster -- or an episode's, standing in for its show --
    /// counts episodes; anything else counts time.
    private func playbackPresentation(for item: MediaItem) -> MediaCardPlayback? {
        media.cardPlayback(for: item, asShow: !showsResumeProgress && (item.isSeries || (shape.isPoster && item.type == "Episode")))
    }

    /// The widest this card is ever drawn -- the top of the grid's adaptive
    /// range, which is wider than the fixed width a shelf gives it. One size
    /// per shape means a title scrolled past in a shelf and met again in a
    /// grid is the same cached picture both times.
    private var artWidth: CGFloat { Self.artWidth(shape) }
    private var artworkURL: URL? {
        Self.artworkURL(for: item, shape: shape, in: media)
    }

    /// The card's art, address and size, worked out without a card, so a
    /// shelf can fetch it before the card is drawn and the card finds it
    /// made (`LineupArt.prefetch`).
    #if os(tvOS)
    static func art(for item: MediaItem, shape: MediaArtShape, in media: MediaLibrary) -> (url: URL?, pixels: Int) {
        (artworkURL(for: item, shape: shape, in: media), LineupArt.pixels(for: artWidth(shape)))
    }
    #else
    static func art(for item: MediaItem, shape: MediaArtShape, in media: MediaLibrary,
                    scale: CGFloat = UITraitCollection.current.displayScale) -> (url: URL?, pixels: Int) {
        let size = MobileLibraryArtworkSize(width: artWidth(shape), ratio: shape.ratio, scale: scale)
        let url: URL?
        if let wide = landscapeArt(for: item, shape: shape, width: size.width, in: media) {
            url = wide
        } else if shape.isPoster, item.type == "Episode" {
            url = media.seriesPosterURL(for: item, width: size.width)
                ?? media.series(of: item).flatMap { media.imageURL(for: $0, width: size.width) }
                ?? media.imageURL(for: item, width: size.width)
        } else {
            url = media.imageURL(for: item, width: size.width)
        }
        return (url, size.longestEdge)
    }
    #endif

    private var posterBorderColor: Color {
        #if os(tvOS)
        LineupStyle.line
        #else
        Color.white.opacity(0.09)
        #endif
    }

    /// A film or show drawn wide (Landscape Posters): its landscape art, else
    /// its backdrop -- never its portrait poster cut down to its middle.
    @MainActor private static func landscapeArt(for item: MediaItem, shape: MediaArtShape, width: Int,
                                                in media: MediaLibrary) -> URL? {
        guard shape == .still, ["Movie", "Series"].contains(item.type) else { return nil }
        return media.landscapeURL(for: item, width: width) ?? media.backdropURL(for: item, width: width)
    }

    /// A wide film or show on its backdrop, which -- unlike landscape art --
    /// carries no title: the title's logo goes over it.
    @MainActor static func drawsLandscapeLogo(_ item: MediaItem, shape: MediaArtShape, in media: MediaLibrary) -> Bool {
        shape == .still && ["Movie", "Series"].contains(item.type) && media.landscapeURL(for: item) == nil
    }

    private static func artWidth(_ shape: MediaArtShape) -> CGFloat {
        #if os(tvOS)
        shape == .poster ? 310 : 460
        #else
        shape == .poster ? 210 : 300
        #endif
    }

    private static func artworkURL(for item: MediaItem, shape: MediaArtShape, in media: MediaLibrary) -> URL? {
        let width = Int(artWidth(shape))
        if let wide = landscapeArt(for: item, shape: shape, width: width, in: media) { return wide }
        if shape.isPoster, item.type == "Episode" {
            return media.seriesPosterURL(for: item, width: width)
                ?? media.series(of: item).flatMap { media.imageURL(for: $0, width: width) }
                ?? media.imageURL(for: item, width: width)
        }
        return media.imageURL(for: item, width: width)
    }
    private var cardRadius: CGFloat {
        #if os(tvOS)
        18
        #else
        12
        #endif
    }
    private var upcomingLabelSize: CGFloat {
        #if os(tvOS)
        16
        #else
        10
        #endif
    }
    private var titleFont: Font {
        #if os(tvOS)
        // tvOS's semantic headline size is designed for page copy and made
        // shelf labels compete with the poster itself. A compact lockup size
        // stays readable from the couch, keeps long names to two clean lines,
        // and lets more of the next catalog remain visible.
        .inter(22, .semibold)
        #else
        .inter(.subheadline, .semibold)
        #endif
    }
}

#if os(tvOS)
/// The visible card owns progress, independently of the source image's fill
/// bounds. A portrait filling a still can extend far beyond the thumbnail;
/// attaching progress to that image puts its bar outside the clipped card.
struct TVMediaArtwork<Artwork: View>: View {
    let playback: MediaCardPlayback?
    private let artwork: Artwork

    init(playback: MediaCardPlayback?, @ViewBuilder artwork: () -> Artwork) {
        self.playback = playback
        self.artwork = artwork()
    }

    var body: some View {
        Color.clear.frame(maxWidth: .infinity)
            .overlay { artwork }
            .overlay(alignment: .bottom) {
                if let playback { MediaArtworkProgress(playback: playback) }
            }
    }
}
#endif

/// Where a viewer is in a title, laid across the foot of its artwork: the
/// words, the track under them, and a shade behind both so they read over
/// light art and dark alike.
///
/// It used to sit between the artwork and the title, which pushed that one
/// card's title a line below its neighbours'. On the art it takes no height
/// of the card's own, so every title in a row lines up.
/// Where the viewer is, on the art: a play mark, a bar and a few words over a
/// dark fall at the foot of the picture -- "8 of 16" for a show, the time
/// left for a film -- and, for a show, the episode under way as a thin bar
/// along the card's bottom edge.
struct MediaArtworkProgress: View {
    let playback: MediaCardPlayback

    var body: some View {
        VStack(spacing: playback.episodeFraction == nil ? 0 : rowToEdge) {
            HStack(spacing: gap) {
                Image(systemName: "play.fill")
                    .font(.system(size: glyph, weight: .bold, design: .rounded))
                MediaProgressTrack(fraction: playback.fraction, thickness: track)
                Text(playback.label)
                    .font(.interDigits(labelSize, .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .padding(.horizontal, inset)
            .padding(.bottom, playback.episodeFraction == nil ? inset : 0)
            if let episode = playback.episodeFraction {
                // Flush with the card's foot, rounded by its corners.
                MediaProgressTrack(fraction: episode, thickness: edge, rounded: false, rest: 0.28)
            }
        }
        .padding(.top, inset * 3.2)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.5), location: 0.4),
                .init(color: .black.opacity(0.84), location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(playback.spoken)
    }

    #if os(tvOS)
    private var glyph: CGFloat { 17 }
    private var track: CGFloat { 9 }
    private var labelSize: CGFloat { 19 }
    private var gap: CGFloat { 12 }
    private var inset: CGFloat { 14 }
    private var edge: CGFloat { 6 }
    private var rowToEdge: CGFloat { 12 }
    #else
    private var glyph: CGFloat { 10 }
    private var track: CGFloat { 5 }
    private var labelSize: CGFloat { 12 }
    private var gap: CGFloat { 7 }
    private var inset: CGFloat { 9 }
    private var edge: CGFloat { 3 }
    private var rowToEdge: CGFloat { 8 }
    #endif
}

#if !os(tvOS)
/// Smooth breathing skeleton while a poster is actively loading, settling into
/// a tasteful typographic emblem card only when no artwork is available.
private struct MobilePosterPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let isFolder: Bool
    let isLoading: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.115, blue: 0.145), Color(red: 0.065, green: 0.07, blue: 0.09)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            if isLoading {
                if reduceMotion {
                    Color.white.opacity(0.05)
                } else {
                    Color.white.opacity(0.07)
                        .phaseAnimator([false, true]) { layer, bright in
                            layer.opacity(bright ? 0.12 : 0.03)
                        } animation: { _ in
                            .easeInOut(duration: 0.95)
                        }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: isFolder ? "rectangle.stack.fill" : "film")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.30))
                    Text(title)
                        .font(.inter(11.5, .bold))
                        .foregroundStyle(Color.white.opacity(0.46))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 12)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
#endif

/// The app's progress bar on the art: the accent on a grey track. Along the
/// card's foot it runs flush, squared off and rounded only by the card's own
/// corners.
struct MediaProgressTrack: View {
    let fraction: Double
    let thickness: CGFloat
    var rounded = true
    var rest = 0.3

    var body: some View {
        if rounded {
            LineupProgressBar(value: fraction, height: thickness, track: .white.opacity(rest))
        } else {
            GeometryReader { proxy in
                let filled = proxy.size.width * CGFloat(min(max(fraction, 0), 1))
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(rest))
                    Rectangle().fill(LineupStyle.highlight).frame(width: filled)
                }
            }
            .frame(height: thickness)
        }
    }
}

/// A Continue Watching card: the title's wide picture fading to black, a red
/// bar for how far in, and the title's logo beside how long is left. An
/// episode shows its show's picture and logo, with its number by the time.
struct ContinueWatchingCard: View {
    private struct PictureAttempt: Equatable {
        let url: URL?
        let round: Int
    }

    @Environment(MediaLibrary.self) private var media
    #if os(tvOS)
    @Environment(\.lineupTVSelectableFocused) private var focused
    #endif
    let item: MediaItem
    let width: CGFloat
    /// Pictures that wouldn't load on this card, passed over for the next.
    @State private var failedPictures: Set<URL> = []
    /// How many times every picture has been tried and failed. A launch
    /// before the network is up can fail them all at once; they are tried
    /// again, a little later each time, rather than left blank.
    @State private var pictureRound = 0

    #if os(tvOS)
    /// About two posters wide, and a little shorter than one: the same
    /// footprint as the posters around it, turned landscape.
    static let shelfWidth: CGFloat = 380
    /// Between two of them. Wider than between posters: a card this wide
    /// grows by more when the remote is on it, and reached its neighbours.
    static let shelfSpacing: CGFloat = 34
    private static let radius: CGFloat = 18
    private static let inset: CGFloat = 16
    private static let barHeight: CGFloat = 6
    private static let textSize: CGFloat = 19
    private static let titleSize: CGFloat = 22
    private static let captionGap: CGFloat = 12
    private static let titleLine: CGFloat = 28
    private static let subtitleLine: CGFloat = 24
    #else
    static let shelfWidth: CGFloat = 300
    private static let radius: CGFloat = 16
    private static let inset: CGFloat = 12
    private static let barHeight: CGFloat = 5
    private static let textSize: CGFloat = 14
    private static let titleSize: CGFloat = 16
    private static let captionGap: CGFloat = 8
    private static let titleLine: CGFloat = 21
    private static let subtitleLine: CGFloat = 18
    #endif

    /// The card's height for a width: a 16:9 picture, the bar and where the
    /// viewer is on one line along its foot, then the title and the episode's
    /// name under it.
    static func height(for width: CGFloat) -> CGFloat {
        (width * 9 / 16 + captionGap + titleLine + subtitleLine).rounded()
    }

    private var shown: MediaItem { media.displayItem(item) }
    private var subject: MediaItem { Self.subject(for: item, in: media) }

    /// What each card settled on this session. Worked out again as metadata
    /// and shows arrive, an episode's card went from its own picture to its
    /// show's while it was on screen -- art changing under a finger
    /// scrolling the row. Once found, a card keeps it.
    @MainActor private static var keptSubjects: [String: MediaItem] = [:]
    @MainActor private static var keptPictures: [String: (url: URL, landscape: Bool)] = [:]

    /// Whose picture and logo: an episode's show, or the title itself.
    @MainActor static func subject(for item: MediaItem, in media: MediaLibrary) -> MediaItem {
        if let kept = keptSubjects[item.libraryKey] { return kept }
        let shown = media.displayItem(item)
        guard shown.type == "Episode" else { return shown }
        guard let series = media.series(of: shown) else { return shown }
        keptSubjects[item.libraryKey] = series
        return series
    }

    @MainActor static func pictureURL(for item: MediaItem, width: CGFloat, in media: MediaLibrary) -> URL? {
        picture(for: item, width: width, in: media).url
    }

    /// The card's picture, and whether it is the title's own landscape art --
    /// the server's Thumb, custom art that carries the title, so the card
    /// draws no logo of its own over it.
    @MainActor static func picture(for item: MediaItem, width: CGFloat, in media: MediaLibrary,
                                   skipping failed: Set<URL> = []) -> (url: URL?, landscape: Bool) {
        if let kept = keptPictures[item.libraryKey], !failed.contains(kept.url) { return (kept.url, kept.landscape) }
        let shown = media.displayItem(item)
        // Whether the show has landscape art isn't known yet: nothing rather
        // than its backdrop now and its landscape art a moment later.
        guard media.knowsLandscape(for: shown) else { return (nil, false) }
        let pixels = Int(width * 2)
        if let landscape = media.landscapeURL(for: shown, width: pixels), !failed.contains(landscape) {
            keptPictures[item.libraryKey] = (landscape, true)
            return (landscape, true)
        }
        let subject = Self.subject(for: item, in: media)
        // In order, the first that hasn't failed to load on this card: a
        // picture that won't load moves the card on to the next rather than
        // leaving it blank.
        let url = [media.backdropURL(for: subject, width: pixels),
                   media.backdropURL(for: shown, width: pixels),
                   media.imageURL(for: shown, width: pixels),
                   subject.libraryKey != shown.libraryKey ? media.imageURL(for: subject, width: pixels) : nil,
                   // The metadata source's poster, for a title its own
                   // server or provider has no working picture of.
                   media.fallbackPosterURL(for: shown)]
            .compactMap { $0 }
            .first { !failed.contains($0) }
        // An episode's own picture stands in only until its show is known.
        if let url, subject.libraryKey != shown.libraryKey || shown.type != "Episode" {
            keptPictures[item.libraryKey] = (url, false)
        }
        return (url, false)
    }


    /// What sits beside the bar: "S05E15 · 10m left", "1h 2m left" for a
    /// film, or just "S05E15" for an episode not started yet.
    private func pictureLine(_ playback: MediaCardPlayback?) -> String? {
        guard playback?.watched != true else { return nil }
        var parts: [String] = []
        if shown.type == "Episode", let code = shown.episodeCode { parts.append(code) }
        if let playback, playback.fraction > 0, !playback.label.isEmpty { parts.append(playback.label) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Under the card: the show, or the film.
    private var title: String { shown.type == "Episode" ? (shown.seriesName ?? subject.name) : shown.name }

    /// Under the title: the episode's name; a film's year.
    private var subtitle: String? {
        if shown.type == "Episode" {
            let name = shown.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        return shown.productionYear.map(String.init)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let playback = media.cardPlayback(for: item, asShow: false)
        let line = pictureLine(playback)
        let picture = Self.picture(for: item, width: width, in: media, skipping: failedPictures)
        let pictureHeight = (width * 9 / 16).rounded()
        VStack(alignment: .leading, spacing: Self.captionGap) {
            ZStack(alignment: .bottom) {
                LineupArtView(url: picture.url, width: width) { image in
                    if let image {
                        image.resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [LineupStyle.raised, LineupStyle.surface],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(width: width, height: pictureHeight)
                .clipped()
                // Only the foot darkens, under the one line there.
                LinearGradient(stops: [.init(color: .clear, location: 0.55),
                                       .init(color: .black.opacity(0.72), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                // The bar and where the viewer is, on one line.
                HStack(spacing: Self.inset * 0.8) {
                    if let started = playback?.fraction, started > 0, playback?.watched != true {
                        Capsule().fill(Color.white.opacity(0.3))
                            .frame(height: Self.barHeight)
                            .overlay(alignment: .leading) {
                                GeometryReader { track in
                                    Capsule().fill(Color.white)
                                        .frame(width: track.size.width * min(1, max(0.03, started)))
                                }
                            }
                            .frame(maxWidth: .infinity)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if let line {
                        Text(line)
                            .font(.interDigits(Self.textSize, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                    }
                }
                .padding(.horizontal, Self.inset)
                .padding(.bottom, Self.inset * 0.85)
            }
            .frame(width: width, height: pictureHeight)
            // An episode the server does not have yet: the day it airs.
            .overlay(alignment: .topLeading) {
                if let label = shown.upcomingLabel {
                    Text(label)
                        .font(.inter(Self.textSize * 0.75, .heavy)).tracking(LineupPanelStyle.headerTracking)
                        .foregroundStyle(LineupStyle.text)
                        .padding(.horizontal, Self.textSize * 0.6).padding(.vertical, Self.textSize * 0.3)
                        .background(LineupPanelStyle.fill.opacity(0.92), in: Capsule())
                        .padding(Self.inset * 0.8)
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 1))
            #if os(tvOS)
            .lineupFocusLayer(focused, in: shape, over: .artwork)
            #endif

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.inter(Self.titleSize, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(height: Self.titleLine, alignment: .leading)
                Text(subtitle ?? " ")
                    .font(.inter(Self.textSize, .medium))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
                    .frame(height: Self.subtitleLine, alignment: .leading)
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, height: Self.height(for: width), alignment: .top)
        // Up Next saved before Lineup read landscape art: whether the show
        // has some, asked once (debounced so fast scrolls don't storm).
        .task(id: item.libraryKey) {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            await media.resolveLandscape(for: shown)
        }
        // The title's metadata, and its show's, as every other card asks for:
        // where its own source has no picture that loads, the metadata
        // source's artwork is what the card draws.
        .task(id: media.metadataRequestKey(for: item)) {
            await media.resolveMetadata(for: item)
            let subject = Self.subject(for: item, in: media)
            if subject.libraryKey != item.libraryKey { await media.resolveMetadata(for: subject) }
        }
        // A picture that won't load is passed over for the next one. With
        // all of them failed, they are tried again a few times.
        .task(id: PictureAttempt(url: picture.url, round: pictureRound)) {
            let pixels = LineupArt.pixels(for: width)
            guard let url = picture.url else {
                guard !failedPictures.isEmpty, pictureRound < 3 else { return }
                try? await Task.sleep(for: .seconds(5 * (pictureRound + 1)))
                guard !Task.isCancelled else { return }
                failedPictures = []
                pictureRound += 1
                return
            }
            let image = pictureRound == 0
                ? await LineupArt.load(url, pixels: pixels)
                : await LineupArt.loadRetrying(url, pixels: pixels)
            guard image == nil, !Task.isCancelled else { return }
            failedPictures.insert(url)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, shown.type == "Episode" ? shown.name : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(line ?? "")
    }
}
