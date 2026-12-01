import SwiftUI

/// Keep the ordinary poster visible during a provider request and on failure.
/// Both downloads go through the same bounded, off-main artwork cache, and the
/// fallback view keeps a stable identity even when a BetterPosters URL arrives
/// asynchronously so an in-flight download is never torn down mid-flight.
/// The poster each card first showed this session, by card. A card scrolled
/// off and back is drawn afresh, and drew its ordinary poster before its
/// rated one again; a title matched to a server changed address too. Kept,
/// it shows that one poster, and only that one, every time.
@MainActor
enum MobilePosterSettle {
    private static var kept: [String: (url: URL, backup: URL?)] = [:]

    static func poster(for key: String) -> (url: URL, backup: URL?)? { kept[key] }

    static func keep(_ url: URL, backup: URL?, for key: String) {
        guard kept[key] == nil else { return }
        if kept.count > 600 { kept.removeAll() }
        kept[key] = (url, backup)
    }
}

struct MobileRatedPoster<Content: View>: View {
    let url: URL?
    let fallback: URL?
    var secondaryFallback: URL? = nil
    let pixels: Int
    /// Names the card, so the poster it first shows is the one it keeps.
    var settleKey: String? = nil
    private let content: (Image?, Bool) -> Content

    init(url: URL?, fallback: URL?, secondaryFallback: URL? = nil, pixels: Int,
         @ViewBuilder content: @escaping (Image?) -> Content) {
        self.url = url
        self.fallback = fallback
        self.secondaryFallback = secondaryFallback
        self.pixels = pixels
        self.content = { image, _ in content(image) }
    }

    init(url: URL?, fallback: URL?, secondaryFallback: URL? = nil, pixels: Int, settleKey: String? = nil,
         @ViewBuilder content: @escaping (Image?, Bool) -> Content) {
        self.url = url
        self.fallback = fallback
        self.secondaryFallback = secondaryFallback
        self.pixels = pixels
        self.settleKey = settleKey
        self.content = content
    }

    var body: some View {
        if let settleKey, let kept = MobilePosterSettle.poster(for: settleKey) {
            MobileLibraryArtView(url: kept.url, fallbackURL: kept.backup, pixels: pixels) { image, loading in
                content(image, image == nil && loading)
            }
        } else {
            MobileLibraryArtView(url: fallback, fallbackURL: secondaryFallback, pixels: pixels) { ordinary, ordinaryLoading in
                if let url, url != fallback {
                    MobileLibraryArtView(url: url, pixels: pixels) { rated, ratedLoading in
                        // The rated poster when there is one, without the
                        // ordinary one showing first: that was a change.
                        let resolved = rated ?? (settleKey != nil && ratedLoading ? nil : ordinary)
                        content(resolved, resolved == nil && (ordinaryLoading || ratedLoading))
                            .background {
                                if rated != nil { settle(url, backup: nil) }
                                else if resolved != nil { settle(fallback, backup: secondaryFallback) }
                            }
                    }
                } else {
                    content(ordinary, ordinary == nil && ordinaryLoading)
                        .background {
                            if ordinary != nil { settle(fallback, backup: secondaryFallback) }
                        }
                }
            }
        }
    }

    private func settle(_ shown: URL?, backup: URL?) -> some View {
        Color.clear.onAppear {
            guard let settleKey else { return }
            if let shown { MobilePosterSettle.keep(shown, backup: backup, for: settleKey) }
            else if let backup { MobilePosterSettle.keep(backup, backup: nil, for: settleKey) }
        }
    }
}

struct MobileBetterPostersSettings: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    @State private var template = ""

    var body: some View {
        List {
            Section {
                Link("Open Official Configurator", destination: URL(string: "https://btttr.cc/configure")!)
                TextField("Poster URL", text: $template, axis: .vertical)
                    .font(.inter(.footnote)).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save Style") { media.betterPostersTemplate = template; dismiss() }
                    .disabled(!MobileBetterPosters.validTemplate(template))
                Button("Use Default Style") {
                    media.betterPostersTemplate = MobileBetterPosters.defaultTemplate
                    template = MobileBetterPosters.defaultTemplate
                }
            } header: { Text("BetterPosters").lineupSettingsHeader() }
              footer: { Text("Choose ‘AIOMetadata / Other Addon’ on the official configurator, then paste Your Poster URL here with {imdb_id} intact. No API key or account is required. Poster quality tags describe the title's releases, not the stream selected in Lineup; leave them off for playback accuracy.").lineupSettingsFooter() }
              .lineupSettingsRows()
            if !template.isEmpty && !MobileBetterPosters.validTemplate(template) {
                Section {
                    Text("Use an HTTPS poster URL from btttr.cc containing {imdb_id}. Addon manifest URLs cannot be used as poster images.")
                        .font(.inter(.footnote)).foregroundStyle(LineupPanelStyle.quiet)
                }.lineupSettingsRows()
            }
            Section {
                Link("Artwork provided by BetterPosters", destination: URL(string: "https://btttr.cc")!)
            }.lineupSettingsRows()
        }
        .lineupSettingsList().navigationTitle("Poster Style").navigationBarTitleDisplayMode(.inline)
        .onAppear { template = media.betterPostersTemplate }
    }
}
