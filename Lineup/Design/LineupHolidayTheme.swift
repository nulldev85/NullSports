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
        UserDefaults.standard.bool(forKey: enabledKey)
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
    var paused: Bool = false
    var flakeCount: Int = 38

    private struct Flake {
        let xFraction: Double
        let yPhase: Double
        let speed: Double
        let radius: CGFloat
        let opacity: Double
        let driftAmp: Double
        let driftFreq: Double
    }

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
            let depth = Double(i % 3) // 0 = far, 1 = mid, 2 = near
            let radius: CGFloat = depth == 0 ? 1.5 : (depth == 1 ? 2.4 : 3.5)
            let speed = depth == 0 ? 0.022 : (depth == 1 ? 0.036 : 0.052)
            let opacity = depth == 0 ? 0.24 : (depth == 1 ? 0.40 : 0.56)
            generated.append(Flake(
                xFraction: nextUnit(),
                yPhase: nextUnit(),
                speed: speed * (0.85 + nextUnit() * 0.30),
                radius: radius * CGFloat(0.85 + nextUnit() * 0.30),
                opacity: opacity * (0.8 + nextUnit() * 0.2),
                driftAmp: (8 + depth * 6) * (0.7 + nextUnit() * 0.6),
                driftFreq: 0.45 + nextUnit() * 0.55
            ))
        }
        self.flakes = generated
    }

    var body: some View {
        if !reduceMotion && !paused {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let height = Double(size.height)
                    let width = Double(size.width)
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
                        context.fill(
                            Path(ellipseIn: rect),
                            with: .color(Color.white.opacity(flake.opacity))
                        )
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
