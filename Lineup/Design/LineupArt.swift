import ImageIO
import SwiftUI
import UIKit

/// Artwork fetched once, decoded once, and kept.
///
/// Every picture in the app came through `AsyncImage`, which is written for a
/// picture that appears once and stays. In a scrolling list it is the wrong
/// shape entirely: a row scrolled off is torn down, and the row that takes its
/// place starts the same download over from nothing, every time. Nothing is
/// remembered between the two.
///
/// What that costs is paid on the main thread, a frame at a time. A JPEG is
/// decoded where it is drawn, at whatever size the server sent -- a 600-pixel
/// poster for a 150-point cell, a channel logo at its full original size for a
/// 44-point badge -- and a full-size decode is megabytes of pixels produced to
/// be thrown away by the downscale in the next breath. Do that for the rows
/// arriving during a flick and the frame is late. That is the stutter.
///
/// So: the bytes are fetched once, decoded once, off the main thread, at the
/// size they will actually be drawn, and the result is held. A cell scrolling
/// back into view finds its picture already made and draws it in the same
/// frame it appears -- no request, no decode, no flash of the placeholder.
enum LineupArt {
    /// Decoded, already sized to its cell. The cost is the pixels, so that is
    /// what the limit counts.
    ///
    /// The television draws at twice its point size, so one poster is over
    /// two megabytes of pixels and the phone's 64 held about twenty-five: a
    /// Library of a few shelves evicted its own first row before the last was
    /// in, and every shelf came back to a fresh decode and a grey card. The
    /// television keeps a Library's worth. NSCache still gives it all back
    /// the moment the system asks for memory.
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        #if os(tvOS)
        cache.totalCostLimit = 320 * 1024 * 1024
        #else
        cache.totalCostLimit = 144 * 1024 * 1024
        #endif
        return cache
    }()

    /// Art the app asked for and the server did not have. A channel list is
    /// full of these, and without remembering them every recycled row asks
    /// again and waits for the same 404.
    ///
    /// Only a real answer goes in here. Recording a cancelled request as
    /// missing is how the detail page lost its artwork: opening it tears the
    /// hero down and rebuilds it once as the page settles, the first request
    /// was cancelled by that, and the rebuilt view then found the address
    /// marked as having nothing behind it -- for the rest of the session.
    private static let missing = Missing()

    private final class Missing: @unchecked Sendable {
        private var keys: Set<String> = []
        /// Art that failed for a reason that may pass -- a server error, an
        /// expired sign-in, a dropped connection -- and is left alone for a
        /// while before it is asked for again. Without it a picture that kept
        /// failing was asked for on every turn of a carousel, every four
        /// seconds, for as long as it was on screen: a steady stream of
        /// requests at the viewer's own server for nothing.
        private var failures: [String: (count: Int, until: TimeInterval)] = [:]
        private let lock = NSLock()
        func contains(_ key: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return keys.contains(key)
        }
        func insert(_ key: String) {
            lock.lock(); defer { lock.unlock() }
            keys.insert(key)
        }
        /// Missing for good, or resting after a failure.
        func isHeldBack(_ key: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if keys.contains(key) { return true }
            guard let failure = failures[key] else { return false }
            return ProcessInfo.processInfo.systemUptime < failure.until
        }
        /// Six seconds after the first transient failure, doubling to two
        /// minutes: short enough that a cold-launch blip recovers right away,
        /// long enough that a genuinely failing host is not hammered.
        func failed(_ key: String) {
            lock.lock(); defer { lock.unlock() }
            let count = (failures[key]?.count ?? 0) + 1
            let rest = min(120, 6 * pow(2, Double(min(count - 1, 5))))
            failures[key] = (count, ProcessInfo.processInfo.systemUptime + rest)
        }
        func clearFailure(_ key: String) {
            lock.lock(); defer { lock.unlock() }
            failures[key] = nil
        }
        func succeeded(_ key: String) {
            lock.lock(); defer { lock.unlock() }
            failures[key] = nil
        }
        func clearAll() {
            lock.lock(); defer { lock.unlock() }
            keys.removeAll()
            failures.removeAll()
        }
    }

    /// Clears all in-memory decoded artwork, 404/backoff memory, and URLCache
    /// so posters and logos are freshly re-fetched from the network.
    static func clearCache() {
        cache.removeAllObjects()
        missing.clearAll()
        URLCache.shared.removeAllCachedResponses()
    }

    /// Loads already running, by key.
    ///
    /// Two things come from this. A picture two views want at once is fetched
    /// once, and -- the reason it exists -- a fetch outlives whoever asked for
    /// it. A view's `.task` dies when the view does, and a download killed
    /// halfway leaves nothing behind for the view that replaces it.
    private static let running = Running()

    private final class Running: @unchecked Sendable {
        private var tasks: [String: Task<UIImage?, Never>] = [:]
        private let lock = NSLock()

        /// The task for this key, starting one only if there is not one
        /// already. Unstructured on purpose: an unstructured task is not
        /// cancelled when the caller awaiting it is.
        func task(_ key: String, start: @escaping () async -> UIImage?) -> Task<UIImage?, Never> {
            lock.lock()
            if let existing = tasks[key] {
                lock.unlock()
                return existing
            }
            let task = Task { [weak self] () -> UIImage? in
                let image = await start()
                self?.finish(key)
                return image
            }
            tasks[key] = task
            lock.unlock()
            return task
        }

        private func finish(_ key: String) {
            lock.lock(); defer { lock.unlock() }
            tasks[key] = nil
        }
    }

    /// Its own session, because the shared one's cache is small enough that
    /// artwork evicts itself between launches. Cached bytes are preferred to a
    /// fresh check outright: a poster reissued on the server stays as it was
    /// until the cache drops it, which is the right trade for a picture that
    /// otherwise costs a round trip every time a shelf scrolls past.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024,
                                          diskCapacity: 256 * 1024 * 1024)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        // A shelf arriving is a dozen pictures from one server at once, and
        // the default few connections made the last of them wait for the
        // first. Bound request timeouts so one stalled socket cannot block a
        // host slot for a full minute.
        configuration.httpMaximumConnectionsPerHost = 10
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 45
        return URLSession(configuration: configuration)
    }()

    /// Parses a poster/artwork string into a URL, percent-encoding stray spaces
    /// or non-ASCII characters common in IPTV VOD and third-party catalogs.
    static func resolvedURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed) { return url }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            return URL(string: encoded)
        }
        return nil
    }

    private static func key(_ url: URL, _ pixels: Int) -> NSString {
        "\(url.absoluteString)|\(pixels)" as NSString
    }

    /// The longest edge, in pixels, the drawn art can use. Worked out once
    /// where the view is made, and carried from there as a plain number, so
    /// nothing downstream has to ask UIKit anything off the main thread.
    static func pixels(for width: CGFloat) -> Int {
        let scale = UITraitCollection.current.displayScale
        return max(32, Int((width * (scale > 0 ? scale : 2)).rounded(.up)))
    }

    /// What a view can draw this instant, without waiting for anything. A row
    /// coming back into view is answered from here, which is the whole point.
    static func ready(_ url: URL?, pixels: Int) -> UIImage? {
        guard let url else { return nil }
        return cache.object(forKey: key(url, pixels))
    }

    /// True when the server definitively reported this artwork does not exist.
    static func isPermanentlyMissing(_ url: URL?, pixels: Int) -> Bool {
        guard let url else { return true }
        return missing.contains(key(url, pixels) as String)
    }

    /// A carousel can change once the picture is decoded, or the server has
    /// confirmed it has no picture. A missing image must not stop rotation.
    static func isResolved(_ url: URL?, pixels: Int) -> Bool {
        guard let url else { return true }
        return ready(url, pixels: pixels) != nil || missing.isHeldBack(key(url, pixels) as String)
    }

    /// Fetches and keeps a picture nobody is drawing yet -- the shelf above
    /// or below, the title beside the one in focus -- so it is already made
    /// when it is wanted. Low priority, so it never holds up a picture that
    /// is on screen; already held or already coming, it does nothing.
    static func prefetch(_ url: URL?, pixels: Int) {
        guard let url else { return }
        let key = key(url, pixels)
        guard cache.object(forKey: key) == nil, !missing.isHeldBack(key as String) else { return }
        Task(priority: .low) { _ = await load(url, pixels: pixels) }
    }

    /// High-priority prefetch for top-of-screen shelves (Continue Watching &
    /// Up Next) so their cards are already decoded in memory before the user
    /// even opens Library.
    static func prefetchPriority(_ url: URL?, pixels: Int) {
        guard let url else { return }
        let key = key(url, pixels)
        guard cache.object(forKey: key) == nil, !missing.isHeldBack(key as String) else { return }
        Task(priority: .userInitiated) { _ = await load(url, pixels: pixels) }
    }

    static func load(_ url: URL, pixels: Int) async -> UIImage? {
        await performLoad(url, pixels: pixels, forceRetry: false)
    }

    static func loadRetrying(_ url: URL, pixels: Int) async -> UIImage? {
        await performLoad(url, pixels: pixels, forceRetry: true)
    }

    private static func performLoad(_ url: URL, pixels: Int, forceRetry: Bool) async -> UIImage? {
        let key = key(url, pixels) as String
        if let held = cache.object(forKey: key as NSString) { return held }
        if forceRetry {
            guard !missing.contains(key) else { return nil }
            missing.clearFailure(key)
        } else if missing.isHeldBack(key) {
            return nil
        }
        return await running.task(key) {
            let image = await fetch(url, pixels: pixels, key: key)
            if image != nil { missing.succeeded(key) }
            else if !Task.isCancelled, !missing.contains(key) { missing.failed(key) }
            return image
        }.value
    }

    /// Up to three attempts on transient network or server hiccups; real
    /// 404/410 answers are remembered immediately so dead URLs are not retried.
    private static func fetch(_ url: URL, pixels: Int, key: String) async -> UIImage? {
        let retryDelays: [Int] = [250, 800]
        for attempt in 0..<3 {
            do {
                // A file:// or data: URL reaches this too; URLSession handles both.
                let (data, response) = try await session.countedData(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    if http.statusCode == 404 || http.statusCode == 410 {
                        missing.insert(key)
                        return nil
                    }
                    if attempt < retryDelays.count && (http.statusCode == 429 || (500..<600).contains(http.statusCode)) {
                        try? await Task.sleep(for: .milliseconds(retryDelays[attempt]))
                        continue
                    }
                    return nil
                }
                if let image = await decode(data, to: pixels) {
                    let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                    cache.setObject(image, forKey: key as NSString, cost: cost)
                    return image
                }
                let mime = (response as? HTTPURLResponse)?.mimeType?.lowercased() ?? response.mimeType?.lowercased() ?? ""
                if !data.isEmpty && mime.hasPrefix("image/") {
                    missing.insert(key)
                    return nil
                }
                if attempt < retryDelays.count {
                    try? await Task.sleep(for: .milliseconds(retryDelays[attempt]))
                    continue
                }
                return nil
            } catch {
                if attempt < retryDelays.count && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(retryDelays[attempt]))
                    continue
                }
                return nil
            }
        }
        return nil
    }

    /// Decoding happens here and not at the point it is drawn, which is the
    /// difference between paying for it off the main thread and paying for it
    /// during a scroll. ImageIO produces the reduced image directly from the
    /// file, so the full-size one is never built at all.
    ///
    /// A few at a time, those on screen first. A shelf arriving used to start
    /// every one of its pictures at once, on every core the device has, and
    /// the main thread was left to scroll with what remained.
    private static func decode(_ data: Data, to pixels: Int) async -> UIImage? {
        // A picture somebody is waiting to see, rather than one fetched ahead.
        let waitedFor = Task.currentPriority >= .medium
        return await withCheckedContinuation { continuation in
            let operation = BlockOperation {
                continuation.resume(returning: decoded(data, to: pixels))
            }
            operation.queuePriority = waitedFor ? .high : .low
            operation.qualityOfService = waitedFor ? .userInitiated : .utility
            decoding.addOperation(operation)
        }
    }

    /// Never cancelled: every caller of `decode` is owed an answer.
    private static let decoding: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Lineup.art.decoding"
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        return queue
    }()

    private static func decoded(_ data: Data, to pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // The decoded pixels are produced now, on this thread, rather
            // than lazily the first time the image is drawn.
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary
        if let reduced = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
            return displayReady(UIImage(cgImage: reduced))
        }
        // Whatever ImageIO could not read, UIKit still might.
        return UIImage(data: data).map(displayReady)
    }

    /// Decoded is not yet drawable. Pixels laid out the way the file had them
    /// are copied into the screen's own layout the first time they are shown,
    /// on the main thread, in the frame the card arrives. That copy is made
    /// here instead. A picture that can't be prepared is used as it was, and
    /// so is one that comes back without the pixels the tints read.
    private static func displayReady(_ image: UIImage) -> UIImage {
        guard let prepared = image.preparingForDisplay(), prepared.cgImage != nil else { return image }
        return prepared
    }
}

#if os(tvOS)
extension LineupArt {
    /// Animated covers, decoded only for the card in focus. A handful are
    /// kept so going back to a card does not decode it again.
    private static let animations: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// The most frames kept of one cover. A longer one plays every second
    /// or third frame, at the same overall pace.
    static let animationFrameLimit = 48

    /// The cover at `url` as an animation, when it is one -- a GIF, an
    /// animated PNG or WebP -- or nil for a still picture or a failure.
    /// Frames are made at the size the card draws, from the same cached
    /// bytes as its still.
    static func animation(_ url: URL, pixels: Int) async -> UIImage? {
        let key = "\(url.absoluteString)|\(pixels)|animated" as NSString
        if let held = animations.object(forKey: key) { return held }
        guard let fetched = try? await session.countedData(from: url),
              (fetched.1 as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              !Task.isCancelled else { return nil }
        let data = fetched.0
        let worker = Task.detached(priority: .utility) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let count = CGImageSourceGetCount(source)
            guard count > 1 else { return nil }
            let step = max(1, Int((Double(count) / Double(animationFrameLimit)).rounded(.up)))
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ] as CFDictionary
            var frames: [UIImage] = []
            var total: Double = 0
            for index in Swift.stride(from: 0, to: count, by: step) {
                guard !Task.isCancelled else { return nil }
                guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { continue }
                frames.append(UIImage(cgImage: frame))
                for skipped in index..<min(index + step, count) {
                    guard !Task.isCancelled else { return nil }
                    total += frameDelay(source, at: skipped)
                }
            }
            guard frames.count > 1 else { return nil }
            return UIImage.animatedImage(with: frames, duration: total > 0 ? total : Double(frames.count) / 12)
        }
        let image = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled else { return nil }
        if let image, let first = image.images?.first {
            let cost = Int(first.size.width * first.size.height * first.scale * first.scale * 4) * (image.images?.count ?? 1)
            animations.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// How long one frame is shown, from whichever format's own record of it.
    private static func frameDelay(_ source: CGImageSource, at index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        let dictionaries: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)
        ]
        for (dictionary, unclamped, clamped) in dictionaries {
            guard let values = properties[dictionary] as? [CFString: Any] else { continue }
            let delay = (values[unclamped] as? Double) ?? (values[clamped] as? Double) ?? 0
            // Browsers draw anything quicker than this at a tenth of a second.
            return delay >= 0.02 ? delay : 0.1
        }
        return 0.1
    }
}
#endif

/// A picture from the network, drawn through `LineupArt`.
///
/// Shaped like `AsyncImage` on purpose -- the content closure is handed the
/// image once there is one, and nil until then -- so a call site reads the
/// same either way. What differs is underneath: a cached picture is present
/// on the very first render rather than one frame later, and scrolling past a
/// row and back costs nothing.
struct LineupArtView<Content: View>: View {
    private let url: URL?
    private let pixels: Int
    private let content: (Image?) -> Content
    @State private var loaded: UIImage?
    /// Set on art far enough off screen that fetching it now would only hold
    /// up the art that is on screen (see `lineupArtDeferred`).
    @Environment(\.lineupArtDeferred) private var deferred

    /// - Parameter width: the width the art is drawn at, in points. It decides
    ///   what size is decoded and kept, so it should be the real drawn width
    ///   rather than the size of the file on the server.
    init(url: URL?, width: CGFloat, @ViewBuilder content: @escaping (Image?) -> Content) {
        let pixels = LineupArt.pixels(for: width)
        self.url = url
        self.pixels = pixels
        self.content = content
        // Not `.task` and not `.onAppear`: both land a frame after the row is
        // already on screen, which is the flash of grey that makes a fast
        // scroll look broken even when the picture was in hand the whole time.
        _loaded = State(initialValue: LineupArt.ready(url, pixels: pixels))
    }

    var body: some View {
        // The loader hangs off a view of this view's own, never off the
        // content, and that is the whole point of the ZStack.
        //
        // A content closure is free to produce nothing -- `if let image =
        // loaded { ... }` with no else is the obvious way to write a picture
        // that has no placeholder, and two call sites did. SwiftUI does not
        // run `.task` on a view that renders nothing, so those two deadlocked
        // on themselves: no picture, so an empty body, so no load, so no
        // picture. The hero on the detail page and the trailer thumbnails
        // beside it were blank for exactly that reason, and every call site
        // that happened to write an `else` was fine.
        //
        // This host renders either way and is where the load lives now, so
        // what the content closure returns cannot decide whether the picture
        // is ever fetched. It is 0x0, so the ZStack still takes the content's
        // size and no layout moves.
        ZStack {
            Color.clear
                .frame(width: 0, height: 0)
                .task(id: LoadKey(url: url, deferred: deferred)) { await load() }
            // The cache is asked again here, not just in `init`. A view
            // rebuilt while its own load was in flight keeps its identity and
            // its empty state, so without this it would sit blank over a
            // picture that had since been made and put away.
            content((loaded ?? LineupArt.ready(url, pixels: pixels)).map { Image(uiImage: $0) })
        }
    }

    private struct LoadKey: Equatable {
        let url: URL?
        let deferred: Bool
    }

    private func load() async {
        guard let url else {
            if loaded != nil { loaded = nil }
            return
        }
        // Deferring is about the network: a picture already made is drawn,
        // one not made yet waits, and nothing shows in the meantime -- never
        // the picture this view had for whatever title it showed before.
        if deferred {
            let held = LineupArt.ready(url, pixels: pixels)
            if loaded !== held { loaded = held }
            return
        }
        // It may already be made -- by this view's own init, or by whichever
        // row asked for the same picture first.
        if let held = LineupArt.ready(url, pixels: pixels) {
            if loaded !== held { loaded = held }
            return
        }
        // A row reused for a different title keeps its old picture until this
        // point and no further: showing the last one under the new name is
        // worse than showing none.
        if loaded != nil { loaded = nil }
        if let image = await LineupArt.load(url, pixels: pixels) {
            loaded = image
            return
        }
        // If a transient hiccup (e.g. cold launch or server wake) returned nil,
        // wait briefly and retry once while the card is still on screen.
        guard !Task.isCancelled, !LineupArt.isPermanentlyMissing(url, pixels: pixels) else { return }
        try? await Task.sleep(for: .seconds(2.2))
        guard !Task.isCancelled else { return }
        if let retryImage = await LineupArt.loadRetrying(url, pixels: pixels) {
            loaded = retryImage
        }
    }
}

private struct LineupArtDeferredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Art under this waits to be fetched until it is cleared again. A row
    /// built whole -- every card at once, so focus can land on any of them --
    /// sets it on the cards well off screen, so the few that are visible are
    /// not queued behind fifty that are not.
    var lineupArtDeferred: Bool {
        get { self[LineupArtDeferredKey.self] }
        set { self[LineupArtDeferredKey.self] = newValue }
    }
}
