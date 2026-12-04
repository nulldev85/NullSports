import QuartzCore
import SwiftUI
import UIKit

// MARK: - The drift

/// How one title's art moves on a service's poster: it fills the card,
/// slightly zoomed, and over its span eases back to rest while gliding from
/// one side towards the other. The art covers the card at every moment of
/// that, so no edge of it ever shows.
///
/// Worked out as plain geometry so the canvas and its checks agree, and so
/// the canvas can stop and pick up again anywhere along the way.
struct StreamingPosterDrift: Equatable {
    static let zoom: CGFloat = 1.08

    /// The art's size at rest: the smallest, kept to its own shape, that
    /// covers the card.
    let fill: CGSize
    /// How far either side of centre it travels.
    let reach: CGFloat
    /// Which way: alternate titles go opposite ways.
    let direction: CGFloat

    init(picture: CGSize, card: CGSize, direction: CGFloat) {
        if picture.width > 0, picture.height > 0, card.width > 0, card.height > 0 {
            let scale = max(card.width / picture.width, card.height / picture.height)
            fill = CGSize(width: picture.width * scale, height: picture.height * scale)
        } else {
            fill = card
        }
        // The room at rest is the least there ever is, since the art only
        // grows from there; using part of it keeps the travel gentle.
        let room = max(0, (fill.width - card.width) / 2)
        reach = min(room * 0.6, card.width * 0.45)
        self.direction = direction < 0 ? -1 : 1
    }

    func scale(at progress: CGFloat) -> CGFloat {
        Self.zoom + (1 - Self.zoom) * Self.clamped(progress)
    }

    func offset(at progress: CGFloat) -> CGFloat {
        reach * direction * (1 - 2 * Self.clamped(progress))
    }

    /// Scaled about the card's centre, then moved across it.
    func transform(at progress: CGFloat) -> CATransform3D {
        let scale = scale(at: progress)
        return CATransform3DScale(CATransform3DMakeTranslation(offset(at: progress), 0, 0), scale, scale, 1)
    }

    /// Whether the art covers a card of this size all the way round.
    func covers(_ card: CGSize, at progress: CGFloat) -> Bool {
        let scale = scale(at: progress)
        let width = fill.width * scale, height = fill.height * scale
        let slack = (width - card.width) / 2 - abs(offset(at: progress))
        return slack >= -0.001 && height >= card.height - 0.001
    }

    private static func clamped(_ progress: CGFloat) -> CGFloat { min(max(progress, 0), 1) }
}

// MARK: - The art

/// The art behind a service's mark, drawn and moved by Core Animation.
///
/// Nothing about the motion goes through SwiftUI. Each title's drift and
/// each crossfade is one animation handed to the render server, which plays
/// it at the display's rate whatever the app is doing: a Library scrolling,
/// a shelf of artwork decoding, a page being built. SwiftUI only says which
/// picture is up, since when, and whether it should be moving.
struct StreamingPosterArt: UIViewRepresentable {
    let picture: StreamingPosterPicture?
    let motion: StreamingPosterCanvas.Motion
    /// How long one way of a drift takes.
    let span: Double
    /// How long a new title takes to fade in over the last.
    let fade: Double
    var accent: UIColor = .white

    func makeUIView(context: Context) -> StreamingPosterCanvas {
        let canvas = StreamingPosterCanvas(span: span, motion: motion, accent: accent)
        canvas.show(picture, fade: 0)
        return canvas
    }

    func updateUIView(_ canvas: StreamingPosterCanvas, context: Context) {
        canvas.setAccent(accent)
        canvas.setMotion(motion)
        let effectiveFade: Double = {
            if motion == .still { return 0 }
            if canvas.hasShownPicture { return fade }
            return context.transaction.animation == nil ? 0 : fade
        }()
        canvas.show(picture, fade: effectiveFade)
    }
}

/// A picture on a service's poster: where it came from, its place in the
/// reel, and when its drift began, on the device's clock (nil for now).
struct StreamingPosterPicture {
    let url: URL
    let image: UIImage
    let index: Int
    let began: CFTimeInterval?

    func began(_ time: CFTimeInterval?) -> StreamingPosterPicture {
        StreamingPosterPicture(url: url, image: image, index: index, began: time)
    }
}

/// The layers behind `StreamingPosterArt`.
///
/// Each picture is two layers: an outer one that fades, and the art inside
/// it that drifts. The drift is a single animation that runs to the far side
/// and eases back, over and over, so a picture never comes to rest while it
/// is up -- whether the next title is late or there is no next title. On the
/// television a poster out of focus freezes its art exactly where it was,
/// and the fade, on the outer layer, is never caught by that.
final class StreamingPosterCanvas: UIView {
    enum Motion: Equatable {
        /// Drifting, and changing title on the beat.
        case running
        /// Held exactly where it is, ready to carry on.
        case paused
        /// Reduce Motion: the art still, at its middle.
        case still
    }

    private static let driftKey = "streaming-poster-drift"
    private static let fadeKey = "streaming-poster-fade"

    /// The display's own steady rate. A slow glide shows every dropped frame
    /// as a stutter, so the system is asked not to take it lower; nothing
    /// this slow is any smoother faster.
    private static let frameRate = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)

    private final class Shown {
        let frame = CALayer()
        let art = CALayer()
        let url: URL
        let image: UIImage
        var drift: StreamingPosterDrift

        init(_ picture: StreamingPosterPicture, card: CGSize) {
            url = picture.url
            image = picture.image
            // Alternate titles travel opposite ways.
            drift = StreamingPosterDrift(picture: picture.image.size, card: card,
                                         direction: picture.index.isMultiple(of: 2) ? 1 : -1)
        }

        var direction: CGFloat { drift.direction }
    }

    private let span: Double
    private var motion: Motion
    private var accent: UIColor
    private var shown: Shown?
    private var leaving: [CALayer] = []
    private var laidOutSize: CGSize = .zero

    /// Active micro-pixel dissolve state driven at display cadence via a
    /// single flat `CALayer.mask` bitmap (zero sublayer mask quirks).
    private final class DissolveState {
        let outgoing: CALayer
        let maskLayer: CALayer
        let dustLayer: CALayer
        let startTime: CFTimeInterval
        let duration: Double
        var displayLink: CADisplayLink?
        var lastFrameIndex: Int = -1

        init(outgoing: CALayer, maskLayer: CALayer, dustLayer: CALayer, startTime: CFTimeInterval, duration: Double) {
            self.outgoing = outgoing
            self.maskLayer = maskLayer
            self.dustLayer = dustLayer
            self.startTime = startTime
            self.duration = duration
        }

        func finish() {
            displayLink?.invalidate()
            displayLink = nil
            outgoing.mask = nil
            outgoing.removeFromSuperlayer()
            dustLayer.removeFromSuperlayer()
        }
    }

    private var activeDissolve: DissolveState?

    var hasShownPicture: Bool { shown != nil }

    init(span: Double, motion: Motion, accent: UIColor = .white) {
        self.span = span
        self.motion = motion
        self.accent = accent
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            activeDissolve?.finish()
            activeDissolve = nil
        }
    }

    func setAccent(_ color: UIColor) {
        accent = color
    }

    /// Pre-rendered micro-pixel dissolve atlas (44x66 crisp ~3.4pt digital
    /// squares across 42 smooth frames). Each frame is a single flat CGImage
    /// assigned to one `CALayer.mask`, guaranteeing rock-solid 60fps compositing
    /// on both iOS and tvOS with zero Core Animation mask-sublayer quirks.
    private enum DigitalDissolveAtlas {
        static let frames = 42
        static let cols = 44
        static let rows = 66

        struct Pack {
            let cumulative: [CGImage]
            let frontier: [CGImage]
        }

        static let shared: Pack = {
            var scores = [Double](repeating: 0, count: cols * rows)
            for y in 0..<rows {
                let ny = Double(y) / Double(rows - 1)
                for x in 0..<cols {
                    let nx = Double(x) / Double(cols - 1)
                    let diag = (nx + ny) * 0.5
                    let h = (UInt64(x + 1) &* 73856093) ^ (UInt64(y + 1) &* 19349663) ^ 0x9E3779B97F4A7C15
                    let mixed = (h ^ (h >> 13)) &* 1274126177
                    let jitter = Double((mixed ^ (mixed >> 16)) & 0xFFFF) / 65535.0
                    scores[y * cols + x] = diag * 0.35 + jitter * 0.65
                }
            }

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            let byteCount = cols * rows * 4

            func makeImage(from bytes: [UInt8]) -> CGImage? {
                bytes.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress,
                          let provider = CGDataProvider(data: Data(bytes: base, count: raw.count) as CFData) else {
                        return nil
                    }
                    return CGImage(
                        width: cols,
                        height: rows,
                        bitsPerComponent: 8,
                        bitsPerPixel: 32,
                        bytesPerRow: cols * 4,
                        space: colorSpace,
                        bitmapInfo: bitmapInfo,
                        provider: provider,
                        decode: nil,
                        shouldInterpolate: false,
                        intent: .defaultIntent
                    )
                }
            }

            var cumulative: [CGImage] = []
            var frontier: [CGImage] = []
            cumulative.reserveCapacity(frames)
            frontier.reserveCapacity(frames)

            let bandWidth = 0.075
            for f in 0..<frames {
                let t = Double(f) / Double(frames - 1) // 0.0 (solid) -> 1.0 (gone)
                var maskBytes = [UInt8](repeating: 0, count: byteCount)
                var dustBytes = [UInt8](repeating: 0, count: byteCount)
                for idx in 0..<(cols * rows) {
                    let s = scores[idx]
                    let offset = idx * 4
                    // Pixel remains visible in outgoing mask until threshold passes its score.
                    if t == 0 || (t < 1.0 && s >= t) {
                        maskBytes[offset] = 255
                        maskBytes[offset + 1] = 255
                        maskBytes[offset + 2] = 255
                        maskBytes[offset + 3] = 255
                    }
                    // Frontier micro-dust: pixels dissolving right at this moment catch a crisp white glint.
                    if t > 0.02 && t < 0.98 && s < t && s >= (t - bandWidth) {
                        let proximity = 1.0 - ((t - s) / bandWidth)
                        let alpha = UInt8(min(255, max(0, Int(proximity * 220))))
                        dustBytes[offset] = alpha
                        dustBytes[offset + 1] = alpha
                        dustBytes[offset + 2] = alpha
                        dustBytes[offset + 3] = alpha
                    }
                }
                if let m = makeImage(from: maskBytes), let d = makeImage(from: dustBytes) {
                    cumulative.append(m)
                    frontier.append(d)
                }
            }
            return Pack(cumulative: cumulative, frontier: frontier)
        }()
    }

    private func startDigitalPixelDissolve(outgoing: CALayer, duration: Double, seed: Int) {
        activeDissolve?.finish()
        activeDissolve = nil

        let pack = DigitalDissolveAtlas.shared
        guard !pack.cumulative.isEmpty, outgoing.bounds.width >= 1, outgoing.bounds.height >= 1 else {
            outgoing.removeFromSuperlayer()
            return
        }

        let reverse = !seed.isMultiple(of: 2)
        let flip = reverse ? CATransform3DMakeScale(-1, -1, 1) : CATransform3DIdentity

        let maskLayer = CALayer()
        maskLayer.frame = outgoing.bounds
        maskLayer.contents = pack.cumulative[0]
        maskLayer.contentsGravity = .resize
        maskLayer.magnificationFilter = .nearest
        maskLayer.minificationFilter = .nearest
        maskLayer.transform = flip

        let dustLayer = CALayer()
        dustLayer.frame = outgoing.bounds
        dustLayer.contents = pack.frontier[0]
        dustLayer.contentsGravity = .resize
        dustLayer.magnificationFilter = .nearest
        dustLayer.minificationFilter = .nearest
        dustLayer.transform = flip
        dustLayer.opacity = 0.52
        dustLayer.zPosition = 9

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.mask = maskLayer
        layer.insertSublayer(dustLayer, above: outgoing)
        CATransaction.commit()

        let state = DissolveState(
            outgoing: outgoing,
            maskLayer: maskLayer,
            dustLayer: dustLayer,
            startTime: CACurrentMediaTime(),
            duration: max(0.2, duration)
        )
        let link = CADisplayLink(target: self, selector: #selector(stepDigitalDissolve))
        link.preferredFrameRateRange = Self.frameRate
        link.add(to: .main, forMode: .common)
        state.displayLink = link
        activeDissolve = state
    }

    @objc private func stepDigitalDissolve() {
        guard let state = activeDissolve else { return }
        let elapsed = CACurrentMediaTime() - state.startTime
        let raw = min(1.0, max(0.0, elapsed / state.duration))
        // Smooth ease-in-out S-curve so the dissolve starts gently, flows briskly, and settles cleanly.
        let eased = raw * raw * (3.0 - 2.0 * raw)

        let pack = DigitalDissolveAtlas.shared
        let maxIndex = pack.cumulative.count - 1
        let frameIndex = min(maxIndex, max(0, Int((eased * Double(maxIndex)).rounded())))

        if frameIndex != state.lastFrameIndex {
            state.lastFrameIndex = frameIndex
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            state.maskLayer.contents = pack.cumulative[frameIndex]
            state.dustLayer.contents = pack.frontier[frameIndex]
            CATransaction.commit()
        }

        if raw >= 1.0 {
            state.finish()
            activeDissolve = nil
        }
    }

    // MARK: Pictures

    func show(_ picture: StreamingPosterPicture?, fade: Double) {
        // The same picture is the same picture, however it was handed over.
        if shown?.url == picture?.url { return }
        guard let picture else {
            clear()
            return
        }
        let next = Shown(picture, card: bounds.size)
        next.art.contents = picture.image.cgImage
        next.art.contentsGravity = .resize
        next.art.allowsEdgeAntialiasing = false
        let previous = shown
        shown = next
        // The very first picture comes up out of the flat card a little
        // quicker than one title gives way to the next.
        let fade = previous == nil ? min(fade, 0.6) : fade

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        next.frame.addSublayer(next.art)
        let usesTileDissolve = previous != nil && fade > 0 && bounds.width >= 1 && bounds.height >= 1
        if usesTileDissolve, let previous {
            layer.insertSublayer(next.frame, below: previous.frame)
        } else {
            layer.addSublayer(next.frame)
        }
        size(next)
        startDrift(next, began: picture.began ?? CACurrentMediaTime())
        if fade > 0, !usesTileDissolve {
            let curve = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0
            fadeIn.toValue = 1
            fadeIn.duration = fade
            fadeIn.timingFunction = curve
            fadeIn.preferredFrameRateRange = Self.frameRate
            next.frame.add(fadeIn, forKey: Self.fadeKey)
        }
        CATransaction.commit()

        // The old picture keeps moving under the new one until it is
        // covered, then goes. Only one is ever left behind.
        activeDissolve?.finish()
        activeDissolve = nil
        leaving.forEach { $0.removeFromSuperlayer() }
        leaving.removeAll()
        guard let previous else { return }
        guard fade > 0 else {
            previous.frame.removeFromSuperlayer()
            return
        }
        let old = previous.frame
        if usesTileDissolve {
            startDigitalPixelDissolve(outgoing: old, duration: fade, seed: picture.index)
        } else {
            let fadeOut = CABasicAnimation(keyPath: "opacity")
            fadeOut.fromValue = 1.0
            fadeOut.toValue = 0.0
            fadeOut.duration = fade
            fadeOut.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fadeOut.fillMode = .forwards
            fadeOut.isRemovedOnCompletion = false
            fadeOut.preferredFrameRateRange = Self.frameRate
            old.add(fadeOut, forKey: Self.fadeKey)
            leaving.append(old)
            DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.08) { [weak self] in
                guard let self, let index = self.leaving.firstIndex(where: { $0 === old }) else { return }
                old.removeFromSuperlayer()
                self.leaving.remove(at: index)
            }
        }
    }

    private func clear() {
        activeDissolve?.finish()
        activeDissolve = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shown?.frame.removeFromSuperlayer()
        leaving.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        shown = nil
        leaving.removeAll()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        guard let shown else { return }
        // A card of a new size gets its drift worked out afresh, keeping the
        // time it began, so it carries on from the same moment.
        let began = shown.art.animation(forKey: Self.driftKey)?.beginTime
        shown.drift = StreamingPosterDrift(picture: shown.image.size, card: bounds.size, direction: shown.direction)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        size(shown)
        if let began {
            shown.art.removeAnimation(forKey: Self.driftKey)
            addDrift(to: shown, localBegin: began)
        } else {
            settle(shown)
        }
        CATransaction.commit()
    }

    private func size(_ shown: Shown) {
        shown.frame.frame = bounds
        shown.art.bounds = CGRect(origin: .zero, size: shown.drift.fill)
        shown.art.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // MARK: Motion

    func setMotion(_ motion: Motion) {
        guard motion != self.motion else { return }
        self.motion = motion
        guard let shown else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch motion {
        case .still:
            shown.art.removeAnimation(forKey: Self.driftKey)
            resume(shown.art)
            settle(shown)
        case .running:
            if shown.art.animation(forKey: Self.driftKey) == nil { startDrift(shown, began: CACurrentMediaTime()) }
            resume(shown.art)
        case .paused:
            if shown.art.animation(forKey: Self.driftKey) == nil { startDrift(shown, began: CACurrentMediaTime()) }
            pause(shown.art)
        }
        CATransaction.commit()
    }

    /// Sets a new picture moving from `began`, a time on the device's clock,
    /// or holds it there.
    private func startDrift(_ shown: Shown, began: CFTimeInterval) {
        guard motion != .still else {
            settle(shown)
            return
        }
        addDrift(to: shown, localBegin: shown.art.convertTime(began, from: nil))
        if motion == .paused { pause(shown.art) }
    }

    private func settle(_ shown: Shown) {
        shown.art.transform = cinematicTransform(for: shown, at: 0.5)
    }

    /// A poised, slow cinematic breathe: subtle zoom-out with a restrained
    /// diagonal float that always keeps the artwork safely within the card's
    /// bounds without busy horizontal ping-ponging.
    private func cinematicTransform(for shown: Shown, at progress: CGFloat) -> CATransform3D {
        let p = min(max(progress, 0), 1)
        let startScale: CGFloat = 1.13
        let endScale: CGFloat = 1.04
        let scale = startScale + (endScale - startScale) * p
        let safeX = max(0, (shown.drift.fill.width * endScale - bounds.width) / 2 - 1)
        let safeY = max(0, (shown.drift.fill.height * endScale - bounds.height) / 2 - 1)
        let travelX = min(safeX, bounds.width * 0.06)
        let travelY = min(safeY, bounds.height * 0.02)
        let dx = travelX * shown.direction * (1 - 2 * p)
        let dy = travelY * (2 * p - 1)
        return CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1)
    }

    /// To the far side and back, eased at each end, for as long as the
    /// picture is up. Never removed on completion: it has none, and keeping
    /// it is what carries it through the app going to the background.
    private func addDrift(to shown: Shown, localBegin: CFTimeInterval) {
        let drift = CABasicAnimation(keyPath: "transform")
        let startTransform = cinematicTransform(for: shown, at: 0)
        let endTransform = cinematicTransform(for: shown, at: 1)
        drift.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
        drift.fromValue = startTransform
        drift.toValue = endTransform
        drift.duration = span
        drift.autoreverses = true
        drift.repeatCount = .infinity
        drift.beginTime = localBegin
        drift.fillMode = .both
        drift.isRemovedOnCompletion = false
        drift.preferredFrameRateRange = Self.frameRate
        shown.art.transform = startTransform
        shown.art.add(drift, forKey: Self.driftKey)
    }

    /// Stops a layer's own clock where it is.
    private func pause(_ layer: CALayer) {
        guard layer.speed != 0 else { return }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = 0
        layer.timeOffset = now
    }

    /// Starts it again from exactly where it stopped.
    private func resume(_ layer: CALayer) {
        guard layer.speed == 0 else { return }
        let stopped = layer.timeOffset
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
        layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - stopped
    }
}
