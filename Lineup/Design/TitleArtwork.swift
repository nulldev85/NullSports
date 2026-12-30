import SwiftUI
import UIKit

/// The same progressive title-art path on phone and television. A faster
/// source can display while the preferred one resolves in the background.
@MainActor
final class LineupTitleArtwork: ObservableObject {
    static let pixels = 1280
    private struct Loaded { let key: String; let image: UIImage; let rank: Int }
    private final class Cached {
        let image: UIImage
        let rank: Int
        let url: URL
        let expires = Date().addingTimeInterval(86_400)
        init(image: UIImage, rank: Int, url: URL) { self.image = image; self.rank = rank; self.url = url }
    }
    private static let cache: NSCache<NSString, Cached> = {
        let value = NSCache<NSString, Cached>()
        value.countLimit = 64
        value.totalCostLimit = 48 * 1024 * 1024
        return value
    }()
    @Published private var loaded: Loaded?
    private var generation = UUID()
    private var keepsFirst = false

    static func cacheKey(for item: MediaItem, catalogEnabled: Bool) -> String {
        let raw = item.withMetadata(nil)
        return [raw.libraryKey, raw.type, raw.name, String(catalogEnabled)].joined(separator: "|")
    }

    static func ready(for cacheKey: String) -> UIImage? { cached(cacheKey)?.image }

    /// Warms the title-logo cache ahead of time so rotating cards (such as
    /// Streaming Services posters) display each title's clearlogo on frame 0
    /// without waiting for a network fetch after the backdrop rotates in.
    static func prefetch(for item: MediaItem, in media: MediaLibrary) async {
        let subject = media.displayItem(item)
        let key = cacheKey(for: subject, catalogEnabled: media.fanartEnabled)
        guard cached(key) == nil else { return }
        let url: URL?
        if let server = media.logoURL(for: subject) {
            url = server
        } else if media.fanartEnabled, let fanart = await media.fastFanartLogo(for: subject) {
            url = fanart
        } else if media.fanartEnabled, let tmdb = await media.tmdbTitleLogo(for: subject) {
            url = tmdb
        } else {
            url = nil
        }
        guard let url, !Task.isCancelled,
              let image = await LineupArt.load(url, pixels: pixels),
              !Task.isCancelled else { return }
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        cache.setObject(Cached(image: image, rank: 1, url: url), forKey: key as NSString, cost: cost)
    }

    /// The logo each title first showed with `keepsFirst`, kept for the
    /// session by title rather than by request: a request's key moves as a
    /// title's IDs and logo address fill in, and a card then started over
    /// and changed logo again.
    private static let settledLogos: NSCache<NSString, UIImage> = {
        let value = NSCache<NSString, UIImage>()
        value.countLimit = 160
        return value
    }()

    static func settled(for key: String) -> UIImage? { settledLogos.object(forKey: key as NSString) }

    static func settle(_ image: UIImage, for key: String) {
        guard settledLogos.object(forKey: key as NSString) == nil else { return }
        settledLogos.setObject(image, forKey: key as NSString)
    }

    private static func cached(_ key: String) -> Cached? {
        guard let value = cache.object(forKey: key as NSString), value.expires > Date() else { return nil }
        return value
    }

    func image(for key: String) -> UIImage? { loaded?.key == key ? loaded?.image : nil }

    /// - Parameter keepsFirst: once a logo is showing, it stays for as long
    ///   as the view does, rather than giving way to a better source's that
    ///   arrives later -- a row scrolled past, where a logo changing under
    ///   the finger looks broken. The better one is still kept for next time.
    func load(key: String, pixels: Int, server: URL?, cacheKey: String? = nil, keepsFirst: Bool = false,
              fanart: @escaping @MainActor () async -> URL?,
              tmdb: @escaping @MainActor () async -> URL?,
              fetch: @escaping @MainActor (URL, Int) async -> UIImage? = LineupArt.load) async {
        guard !Task.isCancelled else { return }
        let token = UUID(); generation = token
        self.keepsFirst = keepsFirst
        if let cacheKey, let held = Self.cached(cacheKey) {
            let rank = held.rank == 0 && held.url != server ? Int.max : held.rank
            loaded = Loaded(key: key, image: held.image, rank: rank)
        }
        if let server, let ready = LineupArt.ready(server, pixels: pixels) {
            publish(ready, key: key, rank: 0, url: server, cacheKey: cacheKey)
            return
        }
        async let own: Void = candidate(key: key, token: token, rank: 0, pixels: pixels,
            cacheKey: cacheKey, resolve: { server }, fetch: fetch)
        async let catalog: Void = candidate(key: key, token: token, rank: 1, pixels: pixels,
            cacheKey: cacheKey, resolve: fanart, fetch: fetch)
        async let fallback: Void = candidate(key: key, token: token, rank: 2, pixels: pixels,
            cacheKey: cacheKey, resolve: tmdb, fetch: fetch)
        _ = await (own, catalog, fallback)
    }

    private func candidate(key: String, token: UUID, rank: Int, pixels: Int, cacheKey: String?,
                           resolve: @MainActor () async -> URL?,
                           fetch: @MainActor (URL, Int) async -> UIImage?) async {
        guard !Task.isCancelled, let url = await resolve(), !Task.isCancelled,
              let image = await fetch(url, pixels), !Task.isCancelled, generation == token else { return }
        guard loaded?.key != key || rank < (loaded?.rank ?? Int.max) else { return }
        publish(image, key: key, rank: rank, url: url, cacheKey: cacheKey)
    }

    private func publish(_ image: UIImage, key: String, rank: Int, url: URL, cacheKey: String?) {
        // Shown already and kept: the better logo goes to the cache only.
        if !(keepsFirst && loaded?.key == key) {
            loaded = Loaded(key: key, image: image, rank: rank)
        }
        guard let cacheKey, Self.cached(cacheKey).map({ rank <= $0.rank }) ?? true else { return }
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        Self.cache.setObject(Cached(image: image, rank: rank, url: url), forKey: cacheKey as NSString, cost: cost)
    }
}

struct LineupTitleLogo<Fallback: View>: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItem
    let width: CGFloat
    let height: CGFloat
    var alignment: Alignment = .leading
    /// Until there is a logo, takes only the room its fallback needs rather
    /// than the logo's height -- a player's title line, say, which the logo
    /// replaces when there is one.
    var collapsesWhenMissing = false
    /// Gives up width where there is less of it, beside a button say. A logo
    /// with a width of its own there pushes everything off the screen.
    var shrinksToFit = false
    /// The soft shadow that lifts a logo off a picture. A card that already
    /// darkens behind its logo turns it off: redrawn for every card in a
    /// row being scrolled, it is what made the row stutter.
    var shadowed = true
    /// See `LineupTitleArtwork.load(keepsFirst:)`.
    var keepsFirst = false
    /// What the kept logo is kept under: a card's own entry, so it holds even
    /// when the title it shows moves from an episode to its show.
    var keepKey: String? = nil
    @ViewBuilder var fallback: () -> Fallback
    @StateObject private var artwork = LineupTitleArtwork()

    init(item: MediaItem, width: CGFloat, height: CGFloat, alignment: Alignment = .leading,
         collapsesWhenMissing: Bool = false, shrinksToFit: Bool = false, shadowed: Bool = true, keepsFirst: Bool = false,
         keepKey: String? = nil, @ViewBuilder fallback: @escaping () -> Fallback) {
        self.item = item; self.width = width; self.height = height
        self.alignment = alignment; self.collapsesWhenMissing = collapsesWhenMissing
        self.shrinksToFit = shrinksToFit
        self.shadowed = shadowed; self.keepsFirst = keepsFirst; self.keepKey = keepKey
        self.fallback = fallback
    }

    private var cacheKey: String { LineupTitleArtwork.cacheKey(for: item, catalogEnabled: media.fanartEnabled) }
    private var requestID: String {
        let ids = LibraryMetadataIdentity.ids(item)
        return [cacheKey, ids["imdb"] ?? "", ids["tmdb"] ?? "", ids["tvdb"] ?? "",
                media.logoURL(for: item)?.absoluteString ?? ""].joined(separator: "|")
    }

    var body: some View {
        let found = artwork.image(for: requestID) ?? LineupTitleArtwork.ready(for: cacheKey)
            ?? LineupArt.ready(media.logoURL(for: item), pixels: LineupTitleArtwork.pixels)
        // Once a logo has shown, it is the one: no second change.
        let image = keepsFirst ? (LineupTitleArtwork.settled(for: keepKey ?? cacheKey) ?? found) : found
        let least = shrinksToFit ? 0 : width
        let shownHeight = collapsesWhenMissing && image == nil ? nil : height
        ZStack(alignment: alignment) {
            fallback().opacity(image == nil ? 1 : 0)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(minWidth: least, idealWidth: width, maxWidth: width,
                           minHeight: height, idealHeight: height, maxHeight: height, alignment: alignment)
                    .shadow(color: .black.opacity(shadowed ? 0.65 : 0), radius: shadowed ? 8 : 0, y: shadowed ? 3 : 0)
                    .id(ObjectIdentifier(image)).transition(.opacity)
            }
        }
        .frame(minWidth: least, idealWidth: width, maxWidth: width,
               minHeight: shownHeight, idealHeight: shownHeight, maxHeight: shownHeight, alignment: alignment)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: image.map { ObjectIdentifier($0) })
        .onChange(of: image.map { ObjectIdentifier($0) }, initial: true) {
            if keepsFirst, let image { LineupTitleArtwork.settle(image, for: keepKey ?? cacheKey) }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(item.name)
        .task(id: requestID) {
            let subject = item, enabled = media.fanartEnabled
            await artwork.load(key: requestID, pixels: LineupTitleArtwork.pixels,
                server: media.logoURL(for: subject), cacheKey: cacheKey, keepsFirst: keepsFirst,
                fanart: { enabled ? await media.fastFanartLogo(for: subject) : nil },
                tmdb: { enabled ? await media.tmdbTitleLogo(for: subject) : nil })
        }
    }
}
