import SwiftUI

/// Caches lazily-fetched preview poster URLs for VOD provider folders and
/// server collections so scrolling Library rows stays instant and 60fps.
@MainActor
final class FolderPosterPreviewCache {
    static let shared = FolderPosterPreviewCache()
    private var entries: [String: [URL]] = [:]
    private var inFlight: [String: Task<[URL], Never>] = [:]

    func cached(for key: String) -> [URL]? {
        entries[key]
    }

    func load(key: String, fetch: @escaping @MainActor () async -> [URL]) async -> [URL] {
        if let saved = entries[key] { return saved }
        if let running = inFlight[key] { return await running.value }
        let task = Task<[URL], Never> { @MainActor in
            let urls = await fetch()
            if !urls.isEmpty {
                entries[key] = urls
            }
            return urls
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }
}

/// A lush, layered fanned poster stack for VOD and Collection folder cards.
/// Displays up to 7 miniature posters fanned symmetrically from the center
/// outward with depth scaling, soft shadows, and a subtle ambient glow.
struct FolderPosterFan: View {
    let urls: [URL]
    let symbol: String
    var fallbackArtworkURL: URL? = nil
    var cornerRadius: CGFloat = 12

    private struct Slot {
        let index: Int
        let xFraction: CGFloat
        let yOffset: CGFloat
        let angle: Double
        let scale: CGFloat
        let opacity: Double
        let zIndex: Double
    }

    // Center hero first, then symmetric pairs fanning outward up to 7 posters.
    private static let slots: [Slot] = [
        Slot(index: 0, xFraction:  0.00, yOffset:  4, angle:   0, scale: 1.00, opacity: 1.00, zIndex: 10),
        Slot(index: 1, xFraction: -0.21, yOffset:  8, angle:  -6, scale: 0.89, opacity: 0.92, zIndex:  8),
        Slot(index: 2, xFraction:  0.21, yOffset:  8, angle:   6, scale: 0.89, opacity: 0.92, zIndex:  8),
        Slot(index: 3, xFraction: -0.39, yOffset: 13, angle: -11, scale: 0.79, opacity: 0.80, zIndex:  6),
        Slot(index: 4, xFraction:  0.39, yOffset: 13, angle:  11, scale: 0.79, opacity: 0.80, zIndex:  6),
        Slot(index: 5, xFraction: -0.54, yOffset: 19, angle: -16, scale: 0.69, opacity: 0.66, zIndex:  4),
        Slot(index: 6, xFraction:  0.54, yOffset: 19, angle:  16, scale: 0.69, opacity: 0.66, zIndex:  4),
    ]

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let shown = Array(urls.prefix(Self.slots.count))

            ZStack {
                // Deep dark studio well + subtle accent radial glow.
                LinearGradient(
                    colors: [
                        Color(red: 0.085, green: 0.09, blue: 0.115),
                        Color(red: 0.045, green: 0.048, blue: 0.065)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [
                        LineupStyle.highlight.opacity(shown.isEmpty ? 0.22 : 0.20),
                        LineupStyle.highlight.opacity(0.06),
                        .clear
                    ],
                    center: UnitPoint(x: 0.5, y: 0.92),
                    startRadius: 4,
                    endRadius: max(w, h) * 0.75
                )

                if !shown.isEmpty {
                    let posterH = h * 0.88
                    let posterW = posterH * (2.0 / 3.0)
                    let posterRadius = max(5, posterW * 0.10)

                    // Render outer-to-inner so depth stacking is crisp.
                    ForEach(Self.slots.prefix(shown.count).reversed(), id: \.index) { slot in
                        posterTile(url: shown[slot.index], width: posterW, height: posterH, radius: posterRadius)
                            .scaleEffect(slot.scale)
                            .opacity(slot.opacity)
                            .rotationEffect(.degrees(slot.angle), anchor: .bottom)
                            .offset(x: w * slot.xFraction, y: slot.yOffset)
                            .shadow(color: .black.opacity(slot.index == 0 ? 0.65 : 0.45),
                                    radius: slot.index == 0 ? 10 : 6, y: 4)
                            .zIndex(slot.zIndex)
                    }

                    // Soft bottom grounding vignette so the fan sits naturally in the well.
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.58),
                            .init(color: Color.black.opacity(0.46), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                } else if let fallbackArtworkURL {
                    LineupArtView(url: fallbackArtworkURL, width: 480) { image in
                        if let image {
                            image.resizable().scaledToFill()
                                .frame(width: w, height: h)
                                .clipped()
                        } else {
                            emptyEmblem(size: min(w, h))
                        }
                    }
                } else {
                    emptyEmblem(size: min(w, h))
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
            )
        }
    }

    private func posterTile(url: URL, width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            Color(red: 0.12, green: 0.13, blue: 0.16)
            LineupArtView(url: url, width: 220) { image in
                if let image {
                    image.resizable().scaledToFill()
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
    }

    private func emptyEmblem(size: CGFloat) -> some View {
        let circleSize = max(48, size * 0.48)
        return ZStack {
            Circle()
                .fill(LineupStyle.highlight.opacity(0.14))
                .frame(width: circleSize, height: circleSize)
                .overlay(
                    Circle().strokeBorder(LineupStyle.highlight.opacity(0.40), lineWidth: 1)
                )
            Image(systemName: symbol)
                .font(.system(size: circleSize * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(LineupStyle.highlight)
        }
    }
}
