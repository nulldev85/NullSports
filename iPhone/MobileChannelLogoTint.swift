import SwiftUI
import UIKit

/// A subdued channel-row color derived from the same cached artwork used for
/// the visible channel logo. This keeps the Guide's IPTV rows tied to their
/// actual artwork without doing image work in the scrolling/render path.
struct MobileChannelLogoTint: View {
    let url: URL?
    let width: CGFloat
    let fallback: Color

    @State private var resolved: ResolvedTint?

    private var pixelSize: Int { LineupArt.pixels(for: width) }
    private var requestKey: String { "\(url?.absoluteString ?? "no-logo")|\(pixelSize)" }

    /// A colour already worked out is there on the first frame. Every cell
    /// used to start on the fallback and ask a background task for its
    /// colour, so a row scrolling into the Guide drew grey, then tinted a
    /// frame or two later -- eight tasks and eight redraws a row for answers
    /// already in hand.
    init(url: URL?, width: CGFloat, fallback: Color) {
        self.url = url
        self.width = width
        self.fallback = fallback
        let key = "\(url?.absoluteString ?? "no-logo")|\(LineupArt.pixels(for: width))"
        _resolved = State(initialValue: ChannelLogoTintKnown.shared.color(key).map {
            ResolvedTint(key: key, value: $0)
        })
    }

    var body: some View {
        Rectangle()
            .fill(displayColor)
            .task(id: requestKey) {
                let key = requestKey
                guard let url else {
                    resolved = ResolvedTint(key: key, value: nil)
                    return
                }
                if let known = ChannelLogoTintKnown.shared.color(key) {
                    if resolved?.key != key || resolved?.value != known {
                        resolved = ResolvedTint(key: key, value: known)
                    }
                    return
                }
                let tint = await ChannelLogoTintCache.shared.tint(for: url, pixels: pixelSize)
                guard !Task.isCancelled else { return }
                resolved = ResolvedTint(key: key, value: tint)
            }
    }

    private var displayColor: Color {
        let key = requestKey
        let value: UInt32
        if let resolved, resolved.key == key, let held = resolved.value {
            value = held
        } else if let known = ChannelLogoTintKnown.shared.color(key) {
            // This view kept its place while its channel changed, or its own
            // task has not run yet: the colour is still in hand.
            value = known
        } else {
            return fallback
        }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }

    /// Works a logo's colour out before its row is drawn. The logo itself is
    /// made by then, or is made here at the same size.
    static func prepare(_ url: URL, width: CGFloat) async {
        _ = await ChannelLogoTintCache.shared.tint(for: url, pixels: LineupArt.pixels(for: width))
    }

    private struct ResolvedTint {
        let key: String
        let value: UInt32?
    }
}

/// The colours worked out so far, readable from a view as it is made, without
/// waiting on the cache's actor. The cache writes it and takes from it.
private final class ChannelLogoTintKnown: @unchecked Sendable {
    static let shared = ChannelLogoTintKnown()
    private var colors: [String: UInt32] = [:]
    private let lock = NSLock()

    func color(_ key: String) -> UInt32? {
        lock.lock(); defer { lock.unlock() }
        return colors[key]
    }

    func set(_ color: UInt32?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        colors[key] = color
    }
}

/// Keeps only compact colors in memory. Image requests and decodes are shared
/// with LineupArt, whose cache already backs the logos next to these rows.
private actor ChannelLogoTintCache {
    static let shared = ChannelLogoTintCache()

    private var colors: [String: UInt32] = [:]
    private var insertionOrder: [String] = []
    private var tasks: [String: Task<UInt32?, Never>] = [:]

    func tint(for url: URL, pixels: Int) async -> UInt32? {
        let key = "\(url.absoluteString)|\(pixels)"
        if let color = colors[key] { return color }

        let task: Task<UInt32?, Never>
        if let existing = tasks[key] {
            task = existing
        } else {
            let started = Task.detached(priority: .utility) { () -> UInt32? in
                guard let image = await LineupArt.load(url, pixels: pixels) else { return nil }
                return ChannelLogoTintSampler.sample(image)
            }
            tasks[key] = started
            task = started
        }

        let color = await task.value
        tasks[key] = nil
        guard let color else { return nil }
        if colors[key] == nil {
            colors[key] = color
            insertionOrder.append(key)
            ChannelLogoTintKnown.shared.set(color, for: key)
        }
        if insertionOrder.count > 512 {
            let expired = insertionOrder.removeFirst()
            colors[expired] = nil
            ChannelLogoTintKnown.shared.set(nil, for: expired)
        }
        return color
    }
}

/// Samples a small, already-downscaled logo and turns its most common
/// saturated hue into a consistent dark row fill. Transparent padding and
/// white/black lettering do not overpower the brand color.
private enum ChannelLogoTintSampler {
    private static let side = 24
    private static let hueBins = 32

    static func sample(_ image: UIImage) -> UInt32? {
        guard let source = image.cgImage else { return nil }
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let rendered = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo) else {
                return false
            }
            context.interpolationQuality = .low
            let scale = min(CGFloat(side) / CGFloat(source.width), CGFloat(side) / CGFloat(source.height))
            let size = CGSize(width: CGFloat(source.width) * scale, height: CGFloat(source.height) * scale)
            context.draw(source, in: CGRect(x: (CGFloat(side) - size.width) / 2,
                                            y: (CGFloat(side) - size.height) / 2,
                                            width: size.width, height: size.height))
            return true
        }
        guard rendered else { return nil }

        var weights = [Double](repeating: 0, count: hueBins)
        var hueSin = [Double](repeating: 0, count: hueBins)
        var hueCos = [Double](repeating: 0, count: hueBins)
        var saturations = [Double](repeating: 0, count: hueBins)

        for offset in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Double(rgba[offset + 3]) / 255
            guard alpha >= 0.28 else { continue }
            let red = min(1, Double(rgba[offset]) / 255 / alpha)
            let green = min(1, Double(rgba[offset + 1]) / 255 / alpha)
            let blue = min(1, Double(rgba[offset + 2]) / 255 / alpha)
            let high = max(red, green, blue)
            let low = min(red, green, blue)
            let delta = high - low
            guard high > 0.08, high < 0.97, delta > 0 else { continue }
            let saturation = delta / high
            guard saturation >= 0.20 else { continue }

            let hue: Double
            if high == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6
            } else if high == green {
                hue = ((blue - red) / delta + 2) / 6
            } else {
                hue = ((red - green) / delta + 4) / 6
            }
            let normalizedHue = hue < 0 ? hue + 1 : hue
            let bin = min(hueBins - 1, Int(normalizedHue * Double(hueBins)))
            let weight = alpha * saturation
            weights[bin] += weight
            hueSin[bin] += sin(normalizedHue * 2 * .pi) * weight
            hueCos[bin] += cos(normalizedHue * 2 * .pi) * weight
            saturations[bin] += saturation * weight
        }

        guard let dominant = weights.indices.max(by: { weights[$0] < weights[$1] }),
              weights[dominant] > 0 else {
            // Most broadcast logos are white-on-transparent. Use the same
            // balanced neutral charcoal as the reference treatment.
            return 0x38383C
        }
        var hue = atan2(hueSin[dominant], hueCos[dominant]) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let sourceSaturation = saturations[dominant] / weights[dominant]
        let saturation = min(0.54, max(0.38, sourceSaturation * 0.62))
        return rgb(hue: hue, saturation: saturation, brightness: 0.35)
    }

    private static func rgb(hue: Double, saturation: Double, brightness: Double) -> UInt32 {
        let sector = hue * 6
        let chroma = brightness * saturation
        let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let offset = brightness - chroma
        let rgb: (Double, Double, Double)
        switch Int(sector) % 6 {
        case 0: rgb = (chroma, secondary, 0)
        case 1: rgb = (secondary, chroma, 0)
        case 2: rgb = (0, chroma, secondary)
        case 3: rgb = (0, secondary, chroma)
        case 4: rgb = (secondary, 0, chroma)
        default: rgb = (chroma, 0, secondary)
        }
        let red = UInt32(((rgb.0 + offset) * 255).rounded())
        let green = UInt32(((rgb.1 + offset) * 255).rounded())
        let blue = UInt32(((rgb.2 + offset) * 255).rounded())
        return (red << 16) | (green << 8) | blue
    }
}
