import SwiftUI
import UIKit

/// Artwork-tinted stream results sheet for iPhone. Pulls its ambient color wash
/// and blurred top header backdrop directly from the title's artwork, with live
/// version filtering, server filter pills, and translucent stream cards.
struct MobileStreamPickerBoard: View {
    let heading: MediaStreamHeading
    let statuses: [StreamServerStatus]
    let sources: [MediaPlaybackSource]
    let loading: Bool
    let error: String?
    @Binding var filter: String?
    let choose: (MediaPlaybackSource) -> Void
    var onRefresh: (() -> Void)? = nil
    let cancel: () -> Void

    @State private var searchQuery = ""
    @State private var artworkTint: Color? = nil

    private var filteredSources: [MediaPlaybackSource] {
        let byServer = sources.filter { filter == nil || $0.group == filter }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return byServer }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return byServer.filter { source in
            let haystack = Self.searchableText(for: source)
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    private var sections: [MediaStreamSection] {
        MediaStreamSection.sections(of: filteredSources)
    }

    private var shownStatuses: [StreamServerStatus] {
        statuses.filter { filter == nil || $0.name == filter }
    }

    private func brand(forName name: String) -> MediaServerBrand? {
        statuses.first(where: { $0.name == name })?.brand
    }

    private func brand(for source: MediaPlaybackSource) -> MediaServerBrand? {
        if let serverID = source.serverID,
           let match = statuses.first(where: { $0.id == serverID })?.brand {
            return match
        }
        return brand(forName: source.group)
    }

    private var baseTint: Color {
        artworkTint ?? Color(red: 0.09, green: 0.10, blue: 0.13)
    }

    var body: some View {
        ZStack(alignment: .top) {
            backgroundLayer

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    rows
                }
                .padding(.bottom, 32)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .foregroundStyle(.white)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { cancel() }
        .onAppear {
            if let url = heading.backdrop, let known = MobileArtworkTint.known(url) {
                artworkTint = known
            }
        }
        .task(id: heading.backdrop) {
            guard let url = heading.backdrop else { return }
            if let known = MobileArtworkTint.known(url) {
                artworkTint = known
                return
            }
            let extracted = await MobileArtworkTint.tint(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                artworkTint = extracted
            }
        }
        .task { await StreamBadgeStore.shared.refresh() }
    }

    // MARK: - Ambient Artwork Background & Soft Backdrop Header

    private var backgroundLayer: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [
                    baseTint,
                    baseTint.opacity(0.92),
                    Color.black.opacity(0.55)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .background(baseTint)
            .ignoresSafeArea()

            if let backdrop = heading.backdrop {
                LineupArtView(url: backdrop, width: 1200) { image in
                    if let image {
                        image
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 240)
                .clipped()
                .opacity(0.40)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white.opacity(0.75), location: 0.45),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading.title)
                        .font(.inter(24, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = heading.subtitle {
                        Text(subtitle)
                            .font(.inter(14, .medium))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("lineup.streams.cancel")
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    if loading || shownStatuses.contains(where: \.isWaiting) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white.opacity(0.75))
                    }
                    Text(versionCountLabel)
                        .font(.inter(14, .medium))
                        .foregroundStyle(.white.opacity(0.68))
                }
                Spacer(minLength: 8)
                if let onRefresh {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(loading)
                    .opacity(loading ? 0.5 : 1)
                    .accessibilityLabel("Refresh versions")
                }
            }

            filterSearchBar

            if statuses.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterButton(nil, title: "All", count: sources.count)
                        ForEach(statuses) { status in
                            filterButton(status.name, title: status.name,
                                         count: sources.filter { $0.group == status.name }.count,
                                         brand: status.brand,
                                         waiting: status.isWaiting)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var versionCountLabel: String {
        let count = filteredSources.count
        if count == 0 && (loading || shownStatuses.contains(where: \.isWaiting)) {
            return "Finding versions…"
        }
        return count == 1 ? "1 version" : "\(count) versions"
    }

    private var filterSearchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.56))
            TextField(
                "",
                text: $searchQuery,
                prompt: Text("Filter versions").foregroundStyle(.white.opacity(0.46))
            )
            .font(.inter(15, .medium))
            .foregroundStyle(.white)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Color.black.opacity(0.32), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.9))
    }

    private func filterButton(_ value: String?, title: String, count: Int,
                              brand: MediaServerBrand? = nil, waiting: Bool = false) -> some View {
        let active = filter == value
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeOut(duration: 0.16)) { filter = value }
        } label: {
            HStack(spacing: 6) {
                if let brand {
                    MediaServerLogo(brand: brand)
                        .frame(width: 15, height: 15)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.inter(13, active ? .bold : .semibold))
                    .foregroundStyle(active ? .white : .white.opacity(0.84))
                    .lineLimit(1)
                if waiting {
                    ProgressView().controlSize(.mini).tint(LineupStyle.highlight)
                } else {
                    Text("\(count)")
                        .font(.interDigits(11, .heavy))
                        .foregroundStyle(active ? LineupStyle.highlight : .white.opacity(0.56))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            active ? LineupStyle.highlight.opacity(0.16) : Color.white.opacity(0.08),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
                active ? LineupStyle.highlight.opacity(0.20) : Color.black.opacity(0.28),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    active ? LineupStyle.highlight.opacity(0.68) : Color.white.opacity(0.14),
                    lineWidth: active ? 1 : 0.8
                )
            )
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    // MARK: - Stream Cards

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(sections) { section in
                if sections.count > 1 {
                    HStack(spacing: 6) {
                        if let brand = brand(forName: section.title) {
                            MediaServerLogo(brand: brand)
                                .frame(width: 15, height: 15)
                                .accessibilityHidden(true)
                        }
                        Text(section.title.uppercased())
                            .font(.inter(11.5, .heavy))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                }

                ForEach(section.sources) { source in
                    MobileStreamResultCard(
                        source: source,
                        brand: brand(for: source),
                        showGroupFooter: statuses.count > 1 && sections.count <= 1,
                        onPlay: { choose(source) }
                    )
                    .accessibilityIdentifier("lineup.streams.result.\(source.id)")
                }
            }

            if sections.isEmpty, !loading, !shownStatuses.contains(where: \.isWaiting) {
                Text(searchQuery.isEmpty
                     ? (error ?? "No versions found. Try refreshing or another source above.")
                     : "No versions match \"\(searchQuery)\".")
                    .font(.inter(14.5, .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.85)
                    )
            }

            ForEach(shownStatuses.filter { !$0.isGood }) { status in
                HStack(alignment: .top, spacing: 10) {
                    if status.isWaiting {
                        ProgressView().tint(.white.opacity(0.75))
                    } else {
                        Image(systemName: status.symbol).foregroundStyle(.white.opacity(0.65))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if let brand = status.brand {
                                MediaServerLogo(brand: brand)
                                    .frame(width: 14, height: 14)
                                    .accessibilityHidden(true)
                            }
                            Text(status.name).font(.inter(14, .semibold)).foregroundStyle(.white)
                        }
                        Text(status.detail).font(.inter(13)).foregroundStyle(.white.opacity(0.68))
                            .fixedSize(horizontal: false, vertical: true)
                        if let tried = status.tried {
                            Text(tried).font(.inter(12)).foregroundStyle(.white.opacity(0.55))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.85)
                )
            }

            if loading && statuses.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().tint(.white.opacity(0.8))
                    Text("Finding versions…").font(.inter(15, .medium))
                }
                .foregroundStyle(.white.opacity(0.72))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.85)
                )
            }
        }
        .padding(.horizontal, 16)
    }

    private static func searchableText(for source: MediaPlaybackSource) -> String {
        var parts: [String] = [
            source.releaseName,
            source.group,
            source.quality ?? "",
            source.sourceTag ?? "",
            source.videoCodec ?? "",
            source.audioCodec ?? "",
            source.audioChannels ?? "",
            source.formattedSize ?? "",
            source.formattedBitrate ?? "",
            source.dynamicRangeTags.joined(separator: " ")
        ]
        if let lines = source.formatterLines {
            parts.append(contentsOf: lines.name)
            parts.append(contentsOf: lines.description)
        }
        return parts.joined(separator: " ").lowercased()
    }
}

// MARK: - Translucent Tinted Stream Card

private struct MobileStreamResultCard: View {
    let source: MediaPlaybackSource
    var brand: MediaServerBrand? = nil
    var showGroupFooter: Bool = false
    let onPlay: () -> Void

    @AppStorage(MediaStreamRow.serverFormatKey) private var serverFormat = true
    @AppStorage(MediaStreamRow.badgesAboveKey) private var badgesAbove = false

    private var detail: String {
        [source.quality, source.dynamicRangeTags.isEmpty ? nil : source.dynamicRangeTags.joined(separator: " / "),
         source.sourceTag, source.videoCodec, source.bitDepth, source.audioCodec,
         source.hasAtmos ? "Atmos" : nil, source.audioChannels, source.formattedSize, source.formattedBitrate,
         source.rankLabel, source.isInstant ? "Instant" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                VStack(alignment: .leading, spacing: 5) {
                    if badgesAbove { badgeRow }
                    if serverFormat, let lines = source.formatterLines {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(lines.name.enumerated()), id: \.offset) { line in
                                Text(line.element)
                                    .font(.inter(16, .semibold))
                                    .foregroundStyle(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.trailing, 28)

                        if !lines.description.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(lines.description.enumerated()), id: \.offset) { line in
                                    Text(line.element)
                                        .font(.inter(13, .regular))
                                        .foregroundStyle(.white.opacity(0.76))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.top, 2)
                        }

                        if let measures = Self.measures(of: source, besides: lines.name + lines.description) {
                            Text(measures)
                                .font(.interDigits(13, .semibold))
                                .foregroundStyle(.white.opacity(0.84))
                                .padding(.top, 2)
                        }
                    } else {
                        lineupLines
                            .padding(.trailing, 28)
                    }

                    if !badgesAbove { badgeRow }

                    if showGroupFooter {
                        HStack(spacing: 5) {
                            if let brand {
                                MediaServerLogo(brand: brand)
                                    .frame(width: 13, height: 13)
                                    .accessibilityHidden(true)
                            }
                            Text(source.group)
                                .font(.inter(11.5, .semibold))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(MobileStreamCardStyle())

            Menu {
                Button("Play Stream", systemImage: "play.fill", action: onPlay)
                if let url = source.directURL {
                    Button("Copy Stream URL", systemImage: "link") {
                        UIPasteboard.general.string = url.absoluteString
                    }
                }
                Button("Copy Release Name", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = source.releaseName
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .rotationEffect(.degrees(90))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .padding(.top, 8)
            .padding(.trailing, 6)
            .accessibilityLabel("Stream options")
        }
        .background(
            Color.white.opacity(0.075),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.85)
        )
    }

    static func measures(of source: MediaPlaybackSource, besides lines: [String]) -> String? {
        let size = source.formattedSize
        if let size, lines.contains(where: { $0.contains(size) }) { return nil }
        let parts = [size, source.formattedBitrate].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var badgeRow: some View {
        let badges = StreamBadgeStore.shared.badges(for: source)
        if !badges.isEmpty {
            BadgeFlow(spacing: MediaStreamStyle.badgeGap) {
                ForEach(badges, id: \.self) { StreamBadgeChip(badge: $0) }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var lineupLines: some View {
        Text(source.isVOD ? source.group : source.releaseName)
            .font(.inter(16, .semibold))
            .foregroundStyle(.white)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        if source.isVOD {
            Text(source.releaseName)
                .font(.inter(13))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
        }
        if !detail.isEmpty {
            Text(detail)
                .font(.inter(13))
                .foregroundStyle(.white.opacity(0.76))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MobileStreamCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed ? Color.white.opacity(0.08) : .clear,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
