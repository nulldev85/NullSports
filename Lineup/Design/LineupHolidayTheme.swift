import SwiftUI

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

/// Realistic draped C9 Christmas string lights with graceful scalloped wire,
/// tilted tapered glass bulbs with sockets & specular glass highlights, and a
/// warm alternating twinkle glow — rendered on a single lightweight `Canvas`.
struct LineupChristmasLightsString: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var bulbCount: Int = 11
    var swagDepth: CGFloat = 6
    var bulbScale: CGFloat = 1.0
    var paused: Bool = false

    private static let bulbColors: [Color] = [
        Color(red: 1.00, green: 0.18, blue: 0.24), // Holiday red
        Color(red: 0.14, green: 0.88, blue: 0.38), // Emerald green
        Color(red: 1.00, green: 0.82, blue: 0.18), // Golden yellow
        Color(red: 0.16, green: 0.66, blue: 1.00), // Cobalt blue
        Color(red: 1.00, green: 0.96, blue: 0.86)  // Warm incandescent white
    ]

    var body: some View {
        let isPaused = reduceMotion || paused || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 8.0, paused: isPaused)) { timeline in
            let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                let width = size.width
                guard width > 24, bulbCount >= 2 else { return }

                let topY: CGFloat = 2.5
                let count = max(2, bulbCount)
                // Broad, graceful arches (2–3 swags across the screen width)
                let spans = max(2, min(3, count / 4))
                let spanWidth = width / CGFloat(spans)

                // 1. Draw the graceful scalloped dark wire
                var wire = Path()
                wire.move(to: CGPoint(x: 0, y: topY))
                for s in 0..<spans {
                    let x0 = CGFloat(s) * spanWidth
                    let x1 = x0 + spanWidth
                    let ctrl = CGPoint(x: (x0 + x1) * 0.5, y: topY + swagDepth * 2.1)
                    wire.addQuadCurve(to: CGPoint(x: x1, y: topY), control: ctrl)
                }
                context.stroke(
                    wire,
                    with: .color(Color(red: 0.12, green: 0.15, blue: 0.13).opacity(0.95)),
                    style: StrokeStyle(lineWidth: 1.75 * bulbScale, lineCap: .round)
                )

                func wirePointAndSlope(at x: CGFloat) -> (y: CGFloat, angle: CGFloat) {
                    let s = min(spans - 1, max(0, Int(x / spanWidth)))
                    let localT = max(0, min(1, (x - CGFloat(s) * spanWidth) / spanWidth))
                    let yc = topY + swagDepth * 2.1
                    let oneMinus = 1 - localT
                    let y = oneMinus * oneMinus * topY + 2 * oneMinus * localT * yc + localT * localT * topY
                    // Derivative dy/dx for natural bulb tilt along the swag
                    let dydt = 2 * (1 - 2 * localT) * (yc - topY)
                    let slope = dydt / max(spanWidth, 1)
                    return (y, atan(slope) * 0.65)
                }

                // Precompute shared bulb geometry once per frame instead of per bulb.
                let socketW: CGFloat = 4.6 * bulbScale
                let socketH: CGFloat = 4.2 * bulbScale
                let bulbW: CGFloat = 7.2 * bulbScale
                let bulbH: CGFloat = 11.4 * bulbScale
                let bulbCenter = CGPoint(x: 0, y: socketH + bulbH * 0.46)
                let socketPath = Path(roundedRect: CGRect(x: -socketW * 0.5, y: -0.6, width: socketW, height: socketH),
                                      cornerRadius: 1.3 * bulbScale)
                let topBulbY = socketH - 0.5
                let botBulbY = socketH + bulbH
                let halfW = bulbW * 0.5
                var bulbPath = Path()
                bulbPath.move(to: CGPoint(x: -halfW * 0.52, y: topBulbY))
                bulbPath.addCurve(
                    to: CGPoint(x: 0, y: botBulbY),
                    control1: CGPoint(x: -halfW * 1.15, y: topBulbY + bulbH * 0.42),
                    control2: CGPoint(x: -halfW * 0.85, y: botBulbY - bulbH * 0.12)
                )
                bulbPath.addCurve(
                    to: CGPoint(x: halfW * 0.52, y: topBulbY),
                    control1: CGPoint(x: halfW * 0.85, y: botBulbY - bulbH * 0.12),
                    control2: CGPoint(x: halfW * 1.15, y: topBulbY + bulbH * 0.42)
                )
                bulbPath.closeSubpath()
                let coreW = bulbW * 0.44
                let coreH = bulbH * 0.46
                let corePath = Path(ellipseIn: CGRect(x: -coreW * 0.5, y: topBulbY + bulbH * 0.22, width: coreW, height: coreH))
                let glintPath = Path(ellipseIn: CGRect(x: -halfW * 0.58, y: topBulbY + bulbH * 0.22, width: 1.5 * bulbScale, height: 3.6 * bulbScale))

                // 2. Draw alternating twinkling C9 teardrop bulbs
                let inset: CGFloat = 12 * bulbScale
                let usable = max(1, width - inset * 2)
                for i in 0..<count {
                    let frac = count == 1 ? 0.5 : CGFloat(i) / CGFloat(count - 1)
                    let x = inset + usable * frac
                    let (y, slopeAngle) = wirePointAndSlope(at: x)
                    let color = Self.bulbColors[i % Self.bulbColors.count]

                    // Alternating warm twinkle wave: even/odd groups crossfade smoothly
                    // between bright lit bulbs (with lush halo) and soft dim glass bulbs.
                    let groupPhase: Double = (i % 2 == 0) ? 0.0 : .pi
                    let wave = 0.5 + 0.5 * sin(t * 2.4 + groupPhase + Double(i) * 0.32)
                    let intensity: Double = reduceMotion ? 0.92 : (0.28 + 0.72 * pow(wave, 1.35))

                    // Slight hand-strung tilt following the wire + subtle alternating angle
                    let handTilt: CGFloat = (i % 2 == 0 ? 0.14 : -0.14)
                    let tilt = slopeAngle + handTilt

                    var bulbCtx = context
                    bulbCtx.translateBy(x: x, y: y)
                    bulbCtx.rotate(by: Angle(radians: Double(tilt)))

                    // Outer soft glowing bloom halo (two concentric fills instead of
                    // 24 per-frame RadialGradients keeps 120Hz scrolling smooth).
                    let haloRadius: CGFloat = (12.0 + 10.0 * CGFloat(intensity)) * bulbScale
                    let outerRect = CGRect(
                        x: bulbCenter.x - haloRadius,
                        y: bulbCenter.y - haloRadius,
                        width: haloRadius * 2,
                        height: haloRadius * 2
                    )
                    let innerRadius = haloRadius * 0.56
                    let innerRect = CGRect(
                        x: bulbCenter.x - innerRadius,
                        y: bulbCenter.y - innerRadius,
                        width: innerRadius * 2,
                        height: innerRadius * 2
                    )
                    bulbCtx.fill(Path(ellipseIn: outerRect), with: .color(color.opacity(0.16 * intensity)))
                    bulbCtx.fill(Path(ellipseIn: innerRect), with: .color(color.opacity(0.38 * intensity)))

                    bulbCtx.fill(socketPath, with: .color(Color(red: 0.16, green: 0.21, blue: 0.17)))
                    bulbCtx.fill(bulbPath, with: .color(color.opacity(0.45 + 0.55 * intensity)))

                    if intensity > 0.42 {
                        bulbCtx.fill(
                            corePath,
                            with: .color(Color.white.opacity(0.82 * ((intensity - 0.35) / 0.65)))
                        )
                    }

                    bulbCtx.fill(glintPath, with: .color(Color.white.opacity(0.55)))
                }
            }
        }
        .frame(height: (swagDepth + 28) * bulbScale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
