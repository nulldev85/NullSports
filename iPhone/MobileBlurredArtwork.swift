import CoreImage
import SwiftUI
import UIKit

/// A picture blurred once, away from the screen, then drawn as a plain image.
///
/// A live blur is worked out again on every frame anything over or around it
/// moves. Behind the Library's hero -- which scrolls with the page and
/// stretches when it is pulled -- that was every frame of every scroll, and
/// the Library stuttered with it. Blurred ahead of time, the picture costs
/// what any picture does.
struct MobileBlurredArtwork: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                    .transition(.opacity)
            } else {
                Color.clear
            }
        }
        .animation(.easeOut(duration: 0.3), value: image != nil)
        .task(id: url) {
            image = await Self.blurred(url)
        }
        .accessibilityHidden(true)
    }

    nonisolated(unsafe) private static let cache = NSCache<NSURL, UIImage>()
    nonisolated(unsafe) private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The picture at a few dozen pixels across, softened past recognition.
    /// Drawn large, the small size is itself most of the blur.
    static func blurred(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        if let kept = cache.object(forKey: url as NSURL) { return kept }
        guard let source = await LineupArt.load(url, pixels: 160), let picture = source.cgImage else { return nil }
        let result = await Task.detached(priority: .utility) { () -> UIImage? in
            let input = CIImage(cgImage: picture)
            // Edges carried outward first, so the blur doesn't fade to
            // nothing at the picture's sides.
            let soft = input.clampedToExtent().applyingGaussianBlur(sigma: 9).cropped(to: input.extent)
            guard let output = context.createCGImage(soft, from: input.extent) else { return nil }
            return UIImage(cgImage: output)
        }.value
        if let result { cache.setObject(result, forKey: url as NSURL) }
        return result
    }
}

/// The colour a picture is mostly, made dark enough to sit behind white text:
/// the Library's page takes it from whichever title its hero is showing.
///
/// Worked out once per picture from the small copy the blurred backdrop
/// already loads, on a 24-pixel square, away from the screen.
enum MobileArtworkTint {
    nonisolated(unsafe) private static let cache = NSCache<NSURL, UIColor>()
    /// Kept for a picture with no colour to speak of, so it isn't measured again.
    private static let colourless = UIColor.clear

    /// The colour already worked out for a picture, without waiting: nil
    /// when it hasn't been yet, `.some(nil)` for a picture with none.
    static func known(_ url: URL?) -> Color?? {
        guard let url, let kept = cache.object(forKey: url as NSURL) else { return nil }
        return .some(kept == colourless ? nil : Color(uiColor: kept))
    }

    /// The colour of a title, whichever of its pictures it came from, so its
    /// page can open already in it.
    nonisolated(unsafe) private static let titles = NSCache<NSString, UIColor>()

    static func known(title key: String) -> Color?? {
        guard let kept = titles.object(forKey: key as NSString) else { return nil }
        return .some(kept == colourless ? nil : Color(uiColor: kept))
    }

    static func remember(_ tint: Color?, title key: String) {
        titles.setObject(tint.map { UIColor($0) } ?? colourless, forKey: key as NSString)
    }

    static func tint(_ url: URL?) async -> Color? {
        guard let url else { return nil }
        if let kept = cache.object(forKey: url as NSURL) {
            return kept == colourless ? nil : Color(uiColor: kept)
        }
        guard let source = await LineupArt.load(url, pixels: 160), let picture = source.cgImage else { return nil }
        let found = await Task.detached(priority: .utility) { measure(picture) }.value
        cache.setObject(found ?? colourless, forKey: url as NSURL)
        return found.map { Color(uiColor: $0) }
    }

    /// The most common strong hue, by how much of the picture is that hue and
    /// how vivid it is there, so a purple poster gives purple rather than the
    /// muddy average of everything in it.
    private static func measure(_ picture: CGImage) -> UIColor? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        let bins = 24
        var weight = [CGFloat](repeating: 0, count: bins)
        var red = [CGFloat](repeating: 0, count: bins)
        var green = [CGFloat](repeating: 0, count: bins)
        var blue = [CGFloat](repeating: 0, count: bins)
        var total: CGFloat = 0
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[start]) / 255, g = CGFloat(pixels[start + 1]) / 255, b = CGFloat(pixels[start + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b)
            guard high > 0.1 else { continue }
            let saturation = (high - low) / high
            let strength = saturation * saturation * high
            guard strength > 0.01 else { continue }
            var hue: CGFloat
            let span = high - low
            if high == r { hue = (g - b) / span }
            else if high == g { hue = 2 + (b - r) / span }
            else { hue = 4 + (r - g) / span }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bin = min(bins - 1, Int(hue * CGFloat(bins)))
            weight[bin] += strength
            red[bin] += r * strength; green[bin] += g * strength; blue[bin] += b * strength
            total += strength
        }
        // A black-and-white or grey picture keeps the plain page.
        guard total > CGFloat(side * side) * 0.012 else { return nil }

        // Neighbouring hues count together, so one colour split across two
        // bins isn't beaten by a smaller one sitting squarely in one.
        let best = (0..<bins).max { a, b in
            func around(_ i: Int) -> CGFloat {
                weight[i] + 0.5 * (weight[(i + bins - 1) % bins] + weight[(i + 1) % bins])
            }
            return around(a) < around(b)
        } ?? 0
        var w: CGFloat = 0, r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        for i in [(best + bins - 1) % bins, best, (best + 1) % bins] {
            w += weight[i]; r += red[i]; g += green[i]; b += blue[i]
        }
        guard w > 0 else { return nil }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r / w, green: g / w, blue: b / w, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // Deep, so the shelves' white text still reads on it, and never so
        // grey it looks like a mistake.
        return UIColor(hue: hue, saturation: min(0.82, max(0.5, saturation)), brightness: 0.27, alpha: 1)
    }
}
