import SwiftUI
import UIKit

/// Opt-in seasonal Christmas theme shared across iOS and tvOS.
/// Isolated in a single file so it can be toggled cleanly by users and
/// removed without side effects after the holidays.
enum LineupHolidayTheme {
    static let enabledKey = "lineup.appearance.christmasTheme.v1"
    static let snowfallKey = "lineup.appearance.christmasSnowfall.v1"
    static let previousAccentKey = "lineup.appearance.christmasPreviousAccent.v1"
    static let previousBackgroundKey = "lineup.appearance.christmasPreviousBackground.v1"

    /// Festive holly crimson hex stored as the active accent while Christmas
    /// theme is enabled, restoring the user's previous accent on disable.
    static let crimsonHex = "DC2433"

    static var isEnabled: Bool {
        LineupAppearanceCache.shared.christmasEnabled
    }

    static var snowfallEnabled: Bool {
        guard UserDefaults.standard.object(forKey: snowfallKey) != nil else { return true }
        return UserDefaults.standard.bool(forKey: snowfallKey)
    }

    // MARK: - Holiday Palette

    /// Deep pine-evergreen canvas.
    static let evergreenGround = Color(red: 0.043, green: 0.135, blue: 0.092)
    /// Slightly deeper spruce tone for subtle depth.
    static let evergreenDeep = Color(red: 0.024, green: 0.082, blue: 0.056)
    /// Festive holly crimson for active controls, buttons, and pills.
    static let crimson = Color(red: 0.86, green: 0.14, blue: 0.20)
    /// Warm champagne gold for holiday highlights and sparkles.
    static let gold = Color(red: 0.93, green: 0.77, blue: 0.36)
    /// Crisp winter frost border sheen.
    static let frostEdge = Color.white.opacity(0.20)

    /// Enables or disables the opt-in Christmas theme while preserving the
    /// user's previous accent and background mode so turning it off restores
    /// their exact prior setup.
    @MainActor
    static func setEnabled(_ enable: Bool) {
        let defaults = UserDefaults.standard
        let wasEnabled = defaults.bool(forKey: enabledKey)
        guard enable != wasEnabled else { return }

        if enable {
            let currentAccent = defaults.string(forKey: LineupAccent.storageKey) ?? LineupAccent.red.hex
            let currentBg = defaults.string(forKey: LineupBackgroundTheme.storageKey) ?? LineupBackgroundTheme.dynamic.rawValue
            defaults.set(currentAccent, forKey: previousAccentKey)
            defaults.set(currentBg, forKey: previousBackgroundKey)
            defaults.set(true, forKey: enabledKey)
            if defaults.object(forKey: snowfallKey) == nil {
                defaults.set(true, forKey: snowfallKey)
            }
            defaults.set(crimsonHex, forKey: LineupAccent.storageKey)
            defaults.set(LineupBackgroundTheme.tinted.rawValue, forKey: LineupBackgroundTheme.storageKey)
        } else {
            defaults.set(false, forKey: enabledKey)
            if let prevAccent = defaults.string(forKey: previousAccentKey), !prevAccent.isEmpty {
                defaults.set(prevAccent, forKey: LineupAccent.storageKey)
            }
            if let prevBg = defaults.string(forKey: previousBackgroundKey), !prevBg.isEmpty {
                defaults.set(prevBg, forKey: LineupBackgroundTheme.storageKey)
            }
        }
        LineupAppearanceCache.shared.invalidate()
        CloudSettingsSync.shared.localSettingsChanged()
    }
}

/// Deep evergreen canvas used across tabs when the opt-in Christmas theme is active.
struct LineupChristmasBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [
                LineupHolidayTheme.evergreenGround,
                LineupHolidayTheme.evergreenDeep
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Subtle festive snowflake + gold glow accent shown beside the Lineup brand mark
/// while the Christmas theme is enabled.
struct LineupChristmasSparkle: View {
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: "snowflake")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(LineupHolidayTheme.gold)
            .shadow(color: LineupHolidayTheme.gold.opacity(0.55), radius: 4)
            .accessibilityHidden(true)
    }
}

/// Lightweight GPU-friendly ambient snowfall overlay drawn on a single SwiftUI
/// `Canvas` at 30fps. Automatically pauses during video playback and disables
/// itself when Reduce Motion is enabled.
struct LineupSnowfallOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var paused: Bool = false
    var flakeCount: Int = 38

    private struct Flake {
        let depthLayer: Int
        let xFraction: Double
        let yPhase: Double
        let speed: Double
        let radius: CGFloat
        let driftAmp: Double
        let driftFreq: Double
    }

    private static let layerOpacities: [Double] = [0.24, 0.40, 0.56]
    private let flakes: [Flake]

    init(paused: Bool = false, flakeCount: Int = 38) {
        self.paused = paused
        self.flakeCount = flakeCount
        // Deterministic pseudo-random distribution so particles never reallocate
        // or jump across SwiftUI view updates.
        var generated: [Flake] = []
        generated.reserveCapacity(flakeCount)
        var seed: UInt64 = 0xC421_57A5_2026
        func nextUnit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0xFFFF) / Double(0xFFFF)
        }
        for i in 0..<flakeCount {
            let layer = i % 3 // 0 = far, 1 = mid, 2 = near
            let depth = Double(layer)
            let radius: CGFloat = layer == 0 ? 1.5 : (layer == 1 ? 2.4 : 3.5)
            let speed = layer == 0 ? 0.022 : (layer == 1 ? 0.036 : 0.052)
            generated.append(Flake(
                depthLayer: layer,
                xFraction: nextUnit(),
                yPhase: nextUnit(),
                speed: speed * (0.85 + nextUnit() * 0.30),
                radius: radius * CGFloat(0.85 + nextUnit() * 0.30),
                driftAmp: (8 + depth * 6) * (0.7 + nextUnit() * 0.6),
                driftFreq: 0.45 + nextUnit() * 0.55
            ))
        }
        self.flakes = generated
    }

    var body: some View {
        let isPaused = paused || scenePhase != .active
        if !reduceMotion && !isPaused {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: isPaused)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let height = Double(size.height)
                    let width = Double(size.width)
                    // Batch all flakes into 3 Paths (one per depth/opacity layer)
                    // so GPU issues 3 draw calls per frame instead of 38.
                    var layerPaths = [Path(), Path(), Path()]
                    for flake in flakes {
                        let yNorm = (flake.yPhase + t * flake.speed).truncatingRemainder(dividingBy: 1.0)
                        let y = yNorm * (height + 24) - 12
                        let sway = sin(t * flake.driftFreq + flake.yPhase * 6.28318) * flake.driftAmp
                        var x = flake.xFraction * width + sway
                        if x < -10 { x += width + 20 }
                        if x > width + 10 { x -= width + 20 }
                        let rect = CGRect(
                            x: x - Double(flake.radius),
                            y: y - Double(flake.radius),
                            width: Double(flake.radius * 2),
                            height: Double(flake.radius * 2)
                        )
                        layerPaths[flake.depthLayer].addEllipse(in: rect)
                    }
                    for layer in 0..<3 {
                        context.fill(layerPaths[layer], with: .color(Color.white.opacity(Self.layerOpacities[layer])))
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Pre-baked realistic C9 Christmas bulb & additive glow sprites matching the
/// website's outdoor string lights (`nullsapps.github.io`):
/// - Classic 5-color incandescent glass palette (red, green, amber, blue, warm yellow)
/// - Lit & unlit tapered glass bulbs with inner filament gradient, specular sheen,
///   and ribbed dark-green plastic sockets
/// - Pre-rendered 4-stop radial bloom halos blitted with `.plusLighter`
private final class LineupChristmasLightSprites: @unchecked Sendable {
    static let shared = LineupChristmasLightSprites()

    struct Palette {
        let lit: Image
        let unlit: Image
        let glow: Image
    }

    static let glowRadius: CGFloat = 36
    let palettes: [Palette]

    private init() {
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (255, 42, 34),   // Classic holiday red
            (26, 200, 88),   // Classic emerald green
            (255, 150, 24),  // Warm amber
            (46, 116, 255),  // Cobalt blue
            (255, 212, 66)   // Warm incandescent yellow
        ]
        self.palettes = colors.map { c in
            Palette(
                lit: Image(uiImage: Self.makeBulb(c, on: true)),
                unlit: Image(uiImage: Self.makeBulb(c, on: false)),
                glow: Image(uiImage: Self.makeGlow(c))
            )
        }
    }

    private static func tinted(_ c: (CGFloat, CGFloat, CGFloat), factor f: CGFloat, alpha: CGFloat = 1) -> UIColor {
        func ch(_ v: CGFloat) -> CGFloat {
            let out = f >= 0 ? v + (255 - v) * f : v * (1 + f)
            return max(0, min(255, out)) / 255.0
        }
        return UIColor(red: ch(c.0), green: ch(c.1), blue: ch(c.2), alpha: alpha)
    }

    private static func makeBulb(_ c: (CGFloat, CGFloat, CGFloat), on: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 30), format: format)
        return renderer.image { ctx in
            let g = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()

            // Tapered C9 glass bulb path hanging from (8, 0)
            let bulb = CGMutablePath()
            bulb.move(to: CGPoint(x: 4.8, y: 8.5))
            bulb.addCurve(to: CGPoint(x: 8, y: 27.5),
                          control1: CGPoint(x: 1.6, y: 11.5),
                          control2: CGPoint(x: 1.8, y: 18.5))
            bulb.addCurve(to: CGPoint(x: 11.2, y: 8.5),
                          control1: CGPoint(x: 14.2, y: 18.5),
                          control2: CGPoint(x: 14.4, y: 11.5))
            bulb.closeSubpath()

            g.saveGState()
            g.addPath(bulb)
            g.clip()
            let gradColors: [CGColor]
            let locations: [CGFloat]
            if on {
                gradColors = [
                    tinted(c, factor: 0.90).cgColor,
                    tinted(c, factor: 0.50).cgColor,
                    tinted(c, factor: 0.00).cgColor,
                    tinted(c, factor: -0.45).cgColor
                ]
                locations = [0.0, 0.22, 0.58, 1.0]
            } else {
                gradColors = [
                    tinted(c, factor: -0.30).cgColor,
                    tinted(c, factor: -0.58).cgColor,
                    tinted(c, factor: -0.80).cgColor
                ]
                locations = [0.0, 0.55, 1.0]
            }
            if let rg = CGGradient(colorsSpace: cs, colors: gradColors as CFArray, locations: locations) {
                g.drawRadialGradient(
                    rg,
                    startCenter: CGPoint(x: 8, y: 14),
                    startRadius: 0,
                    endCenter: CGPoint(x: 8, y: 15),
                    endRadius: 11,
                    options: [.drawsAfterEndLocation]
                )
            }
            g.restoreGState()

            // Subtle glass rim outline
            g.addPath(bulb)
            g.setStrokeColor(UIColor(white: 0, alpha: 0.30).cgColor)
            g.setLineWidth(0.5)
            g.strokePath()

            // Tilted specular glass reflection
            g.saveGState()
            g.translateBy(x: 5.7, y: 14)
            g.rotate(by: 0.22)
            g.setFillColor(UIColor(white: 1, alpha: on ? 0.60 : 0.26).cgColor)
            g.fillEllipse(in: CGRect(x: -1.0, y: -3.4, width: 2.0, height: 6.8))
            g.restoreGState()

            // Ribbed dark-green plastic socket
            let socketRect = CGRect(x: 4.5, y: 1.0, width: 7.0, height: 8.2)
            let socketPath = UIBezierPath(roundedRect: socketRect, cornerRadius: 1.6).cgPath
            g.saveGState()
            g.addPath(socketPath)
            g.clip()
            let socketColors: [CGColor] = [
                UIColor(red: 10/255, green: 29/255, blue: 13/255, alpha: 1).cgColor,
                UIColor(red: 47/255, green: 94/255, blue: 53/255, alpha: 1).cgColor,
                UIColor(red: 9/255, green: 26/255, blue: 11/255, alpha: 1).cgColor
            ]
            if let sg = CGGradient(colorsSpace: cs, colors: socketColors as CFArray, locations: [0, 0.45, 1]) {
                g.drawLinearGradient(sg, start: CGPoint(x: 4.5, y: 0), end: CGPoint(x: 11.5, y: 0), options: [])
            }
            g.restoreGState()

            // Socket horizontal ribs
            g.setStrokeColor(UIColor(white: 0, alpha: 0.38).cgColor)
            g.setLineWidth(0.6)
            g.move(to: CGPoint(x: 4.8, y: 3.7))
            g.addLine(to: CGPoint(x: 11.2, y: 3.7))
            g.move(to: CGPoint(x: 4.8, y: 6.3))
            g.addLine(to: CGPoint(x: 11.2, y: 6.3))
            g.strokePath()
        }
    }

    private static func makeGlow(_ c: (CGFloat, CGFloat, CGFloat)) -> UIImage {
        let r = glowRadius
        let size = CGSize(width: r * 2, height: r * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let g = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors: [CGColor] = [
                tinted(c, factor: 0, alpha: 0.52).cgColor,
                tinted(c, factor: 0, alpha: 0.27).cgColor,
                tinted(c, factor: 0, alpha: 0.08).cgColor,
                tinted(c, factor: 0, alpha: 0.00).cgColor
            ]
            if let rg = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 0.18, 0.45, 1]) {
                g.drawRadialGradient(
                    rg,
                    startCenter: CGPoint(x: r, y: r),
                    startRadius: 0,
                    endCenter: CGPoint(x: r, y: r),
                    endRadius: r,
                    options: []
                )
            }
        }
    }
}

/// Realistic draped C9 Christmas string lights matching the website's outdoor
/// string effect: pre-baked lit/unlit glass bulb sprites, additive bloom glow,
/// two-layer cord, and organic per-bulb smoothstep fade/rest/bloom twinkling.
struct LineupChristmasLightsString: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var bulbCount: Int = 11
    var swagDepth: CGFloat = 6
    var bulbScale: CGFloat = 1.0
    var paused: Bool = false

    private static func rnd(_ i: Int, _ s: Int) -> Double {
        let v = sin(Double(i) * 127.1 + Double(s) * 311.7) * 43758.5453
        return v - floor(v)
    }

    private static func smoothstep(_ t: Double) -> Double {
        t * t * (3 - 2 * t)
    }

    private static func brightness(index i: Int, seconds: Double, reduceMotion: Bool) -> Double {
        if reduceMotion || i % 3 == 1 { return 1.0 }
        let period = 2.6 + rnd(i, 11) * 2.6
        let offset = rnd(i, 13) * 12.0
        let c = (seconds + offset).truncatingRemainder(dividingBy: period)
        if c < 0.55 { return 1.0 - smoothstep(c / 0.55) }
        if c < 1.00 { return 0.0 }
        if c < 1.65 { return smoothstep((c - 1.00) / 0.65) }
        return 1.0
    }

    var body: some View {
        let isPaused = reduceMotion || paused || scenePhase != .active
        let sprites = LineupChristmasLightSprites.shared
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: isPaused)) { timeline in
            let secs = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                let width = size.width
                guard width > 24, bulbCount >= 2 else { return }

                let topY: CGFloat = 2.5
                let count = max(2, bulbCount)
                let s = bulbScale * 0.72
                let glowR = LineupChristmasLightSprites.glowRadius * s
                let bulbW: CGFloat = 16 * s
                let bulbH: CGFloat = 30 * s

                // Compute bulb anchor points along graceful scalloped swags
                let spans = max(2, min(3, count / 4))
                let spanWidth = width / CGFloat(spans)
                let inset: CGFloat = 10 * bulbScale
                let usable = max(1, width - inset * 2)

                // 1. Two-layer insulated dark green cord with subtle specular sheen
                var wire = Path()
                wire.move(to: CGPoint(x: 0, y: topY))
                for sp in 0..<spans {
                    let x0 = CGFloat(sp) * spanWidth
                    let x1 = x0 + spanWidth
                    let ctrl = CGPoint(x: (x0 + x1) * 0.5, y: topY + swagDepth * 2.1)
                    wire.addQuadCurve(to: CGPoint(x: x1, y: topY), control: ctrl)
                }
                context.stroke(
                    wire,
                    with: .color(Color(red: 10/255, green: 24/255, blue: 13/255, opacity: 0.96)),
                    style: StrokeStyle(lineWidth: 2.0 * bulbScale, lineCap: .round)
                )
                context.stroke(
                    wire,
                    with: .color(Color(red: 150/255, green: 190/255, blue: 150/255, opacity: 0.16)),
                    style: StrokeStyle(lineWidth: 0.65 * bulbScale, lineCap: .round)
                )

                func wirePointAndSlope(at x: CGFloat) -> (y: CGFloat, angle: CGFloat) {
                    let sp = min(spans - 1, max(0, Int(x / spanWidth)))
                    let localT = max(0, min(1, (x - CGFloat(sp) * spanWidth) / spanWidth))
                    let yc = topY + swagDepth * 2.1
                    let oneMinus = 1 - localT
                    let y = oneMinus * oneMinus * topY + 2 * oneMinus * localT * yc + localT * localT * topY
                    let dydt = 2 * (1 - 2 * localT) * (yc - topY)
                    let slope = dydt / max(spanWidth, 1)
                    return (y, atan(slope) * 0.65)
                }

                // Resolve sprites once per frame
                let resolvedPalettes = sprites.palettes.map { p in
                    (
                        lit: context.resolve(p.lit),
                        unlit: context.resolve(p.unlit),
                        glow: context.resolve(p.glow)
                    )
                }

                // Precompute per-bulb transforms & brightness
                struct Placement {
                    let x: CGFloat
                    let y: CGFloat
                    let tilt: CGFloat
                    let ci: Int
                    let brightness: Double
                }
                var placements: [Placement] = []
                placements.reserveCapacity(count)
                for i in 0..<count {
                    let frac = count == 1 ? 0.5 : CGFloat(i) / CGFloat(count - 1)
                    let x = inset + usable * frac
                    let (y, slopeAngle) = wirePointAndSlope(at: x)
                    let jitter = CGFloat((Self.rnd(i, 1) - 0.5) * 0.28)
                    let v = Self.brightness(index: i, seconds: secs, reduceMotion: reduceMotion)
                    placements.append(Placement(
                        x: x, y: y, tilt: slopeAngle + jitter,
                        ci: i % resolvedPalettes.count, brightness: v
                    ))
                }

                // 2. Additive bloom pass (`plusLighter`) for all lit bulbs
                var glowCtx = context
                glowCtx.blendMode = .plusLighter
                for p in placements where p.brightness >= 0.02 {
                    var bCtx = glowCtx
                    bCtx.translateBy(x: p.x, y: p.y)
                    bCtx.rotate(by: Angle(radians: Double(p.tilt)))
                    bCtx.opacity = p.brightness
                    let rect = CGRect(x: -glowR, y: 17 * s - glowR, width: glowR * 2, height: glowR * 2)
                    bCtx.draw(resolvedPalettes[p.ci].glow, in: rect)
                }

                // 3. Crisp glass bulb sprites (unlit base + crossfaded lit glass)
                let bulbRect = CGRect(x: -bulbW * 0.5, y: 0, width: bulbW, height: bulbH)
                for p in placements {
                    var bCtx = context
                    bCtx.translateBy(x: p.x, y: p.y)
                    bCtx.rotate(by: Angle(radians: Double(p.tilt)))
                    if p.brightness < 0.98 {
                        bCtx.opacity = 1.0
                        bCtx.draw(resolvedPalettes[p.ci].unlit, in: bulbRect)
                    }
                    if p.brightness >= 0.02 {
                        bCtx.opacity = p.brightness
                        bCtx.draw(resolvedPalettes[p.ci].lit, in: bulbRect)
                    }
                }
            }
        }
        .frame(height: (swagDepth + 32) * bulbScale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
