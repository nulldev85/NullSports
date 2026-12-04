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
        // A change made inside `withAnimation` fades; any other is a cut.
        canvas.show(picture, fade: context.transaction.animation == nil ? 0 : fade)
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
    private static let sheenKey = "streaming-poster-sheen"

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
    #if !os(tvOS)
    private let sheen = CAGradientLayer()
    #endif

    init(span: Double, motion: Motion, accent: UIColor = .white) {
        self.span = span
        self.motion = motion
        self.accent = accent
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.masksToBounds = true
        #if !os(tvOS)
        configureSheen()
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setAccent(_ color: UIColor) {
        accent = color
        #if !os(tvOS)
        updateSheenColors()
        #endif
    }

    #if !os(tvOS)
    private func configureSheen() {
        sheen.startPoint = CGPoint(x: 0, y: 0.22)
        sheen.endPoint = CGPoint(x: 1, y: 0.78)
        sheen.locations = [0, 0.28, 0.48, 0.58, 1]
        sheen.opacity = 0
        sheen.zPosition = 10
        updateSheenColors()
        layer.addSublayer(sheen)
    }

    private func updateSheenColors() {
        sheen.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.05).cgColor,
            accent.withAlphaComponent(0.20).cgColor,
            UIColor.white.withAlphaComponent(0.16).cgColor,
            UIColor.clear.cgColor
        ]
    }

    private func triggerSheen() {
        guard motion == .running, bounds.width > 1, bounds.height > 1 else { return }
        let bandWidth = bounds.width * 1.15
        let bandHeight = bounds.height * 1.3
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheen.removeAnimation(forKey: Self.sheenKey)
        sheen.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bandHeight)
        sheen.position = CGPoint(x: -bandWidth * 0.75, y: bounds.midY)
        sheen.opacity = 0
        CATransaction.commit()

        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bandWidth * 0.75
        sweep.toValue = bounds.width + bandWidth * 0.75
        sweep.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let alpha = CAKeyframeAnimation(keyPath: "opacity")
        alpha.values = [0, 0.95, 0.7, 0]
        alpha.keyTimes = [0, 0.28, 0.65, 1]

        let group = CAAnimationGroup()
        group.animations = [sweep, alpha]
        group.duration = 1.15
        group.preferredFrameRateRange = Self.frameRate
        sheen.add(group, forKey: Self.sheenKey)
    }

    /// Dissolves the outgoing artwork one tiny square box at a time in a
    /// smooth diagonal + organic digital cascade, revealing the incoming
    /// artwork seamlessly underneath on the GPU.
    private func applyDigitalTileDissolve(to outgoing: CALayer, duration: Double, seed: Int) {
        let size = outgoing.bounds.size
        guard size.width >= 1, size.height >= 1 else { return }

        let cols = 10
        let tileW = size.width / CGFloat(cols)
        let rows = max(1, Int((size.height / tileW).rounded()))
        let tileH = size.height / CGFloat(rows)

        let maskHost = CALayer()
        maskHost.frame = outgoing.bounds

        let tileDuration = min(duration * 0.28, 0.40)
        let maxDelay = max(0, duration - tileDuration)
        let reverse = !seed.isMultiple(of: 2)
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        let black = UIColor.black.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.mask = maskHost
        let baseTime = maskHost.convertTime(CACurrentMediaTime(), from: nil)

        for r in 0..<rows {
            let ny = Double(r) / Double(max(rows - 1, 1))
            for c in 0..<cols {
                let nx = Double(c) / Double(max(cols - 1, 1))
                let diag = (nx + ny) * 0.5
                let wave = reverse ? (1.0 - diag) : diag

                let h = (UInt64(c + 1) &* 73856093)
                    ^ (UInt64(r + 1) &* 19349663)
                    ^ (UInt64(bitPattern: Int64(seed)) &+ 1) &* 83492791
                let mixed = (h ^ (h >> 13)) &* 1274126177
                let jitter = Double((mixed ^ (mixed >> 16)) & 0xFFFF) / 65535.0

                let order = wave * 0.52 + jitter * 0.48
                let delay = order * maxDelay

                let tile = CALayer()
                tile.backgroundColor = black
                tile.frame = CGRect(
                    x: CGFloat(c) * tileW - 0.25,
                    y: CGFloat(r) * tileH - 0.25,
                    width: tileW + 0.5,
                    height: tileH + 0.5
                )
                tile.opacity = 1.0
                maskHost.addSublayer(tile)

                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = 1.0
                anim.toValue = 0.0
                anim.beginTime = baseTime + delay
                anim.duration = tileDuration
                anim.timingFunction = timing
                anim.fillMode = .both
                anim.isRemovedOnCompletion = false
                anim.preferredFrameRateRange = Self.frameRate
                tile.add(anim, forKey: "tile-fade")
            }
        }
        CATransaction.commit()
    }
    #endif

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
        #if !os(tvOS)
        let usesTileDissolve = previous != nil && fade > 0 && bounds.width >= 1 && bounds.height >= 1
        if usesTileDissolve, let previous {
            layer.insertSublayer(next.frame, below: previous.frame)
        } else {
            layer.addSublayer(next.frame)
        }
        #else
        layer.addSublayer(next.frame)
        #endif
        size(next)
        startDrift(next, began: picture.began ?? CACurrentMediaTime())
        if fade > 0 {
            #if os(tvOS)
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0
            fadeIn.toValue = 1
            fadeIn.duration = fade
            fadeIn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fadeIn.preferredFrameRateRange = Self.frameRate
            next.frame.add(fadeIn, forKey: Self.fadeKey)
            #else
            if !usesTileDissolve {
                let curve = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                let fadeIn = CABasicAnimation(keyPath: "opacity")
                fadeIn.fromValue = 0
                fadeIn.toValue = 1
                fadeIn.duration = fade
                fadeIn.timingFunction = curve
                fadeIn.preferredFrameRateRange = Self.frameRate
                next.frame.add(fadeIn, forKey: Self.fadeKey)
            }
            #endif
        }
        CATransaction.commit()

        #if !os(tvOS)
        if previous != nil, fade > 0 {
            triggerSheen()
        }
        #endif

        // The old picture keeps moving under the new one until it is
        // covered, then goes. Only one is ever left behind.
        leaving.forEach { $0.removeFromSuperlayer() }
        leaving.removeAll()
        guard let previous else { return }
        guard fade > 0 else {
            previous.frame.removeFromSuperlayer()
            return
        }
        let old = previous.frame
        #if !os(tvOS)
        if usesTileDissolve {
            applyDigitalTileDissolve(to: old, duration: fade, seed: picture.index)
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
        }
        let cleanupDelay = fade + 0.08
        #else
        let cleanupDelay = fade
        #endif
        leaving.append(old)
        DispatchQueue.main.asyncAfter(deadline: .now() + cleanupDelay) { [weak self] in
            guard let self, let index = self.leaving.firstIndex(where: { $0 === old }) else { return }
            old.removeFromSuperlayer()
            self.leaving.remove(at: index)
        }
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shown?.frame.removeFromSuperlayer()
        leaving.forEach { $0.removeFromSuperlayer() }
        #if !os(tvOS)
        sheen.removeAnimation(forKey: Self.sheenKey)
        sheen.opacity = 0
        #endif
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
            #if !os(tvOS)
            sheen.removeAnimation(forKey: Self.sheenKey)
            sheen.opacity = 0
            #endif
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
        #if os(tvOS)
        shown.art.transform = shown.drift.transform(at: 0.5)
        #else
        shown.art.transform = cinematicTransform(for: shown, at: 0.5)
        #endif
    }

    #if !os(tvOS)
    /// A poised, slow cinematic breathe for iPhone cards: subtle zoom-out with
    /// a restrained diagonal float that always keeps the artwork safely within
    /// the card's bounds without busy horizontal ping-ponging.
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
    #endif

    /// To the far side and back, eased at each end, for as long as the
    /// picture is up. Never removed on completion: it has none, and keeping
    /// it is what carries it through the app going to the background.
    private func addDrift(to shown: Shown, localBegin: CFTimeInterval) {
        let drift = CABasicAnimation(keyPath: "transform")
        #if os(tvOS)
        let startTransform = shown.drift.transform(at: 0)
        let endTransform = shown.drift.transform(at: 1)
        drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        #else
        let startTransform = cinematicTransform(for: shown, at: 0)
        let endTransform = cinematicTransform(for: shown, at: 1)
        drift.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
        #endif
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
