import SwiftUI
import Observation
import UIKit

/// What a stream list is for, drawn at its top.
struct MediaStreamHeading {
    let title: String
    let subtitle: String?
    let backdrop: URL?
}

/// One part of the stream list: the IPTV provider's copies, or one server's
/// streams, ranked by that server's score, highest first.
struct MediaStreamSection: Identifiable {
    let title: String
    let sources: [MediaPlaybackSource]
    var id: String { title }

    /// By where each stream comes from -- VOD first, then the servers in the
    /// order they answered -- and each ranked by its own server's score.
    /// Scores are never compared across servers: StreamNZB's run to the tens
    /// of thousands and AIOStreams' to the hundreds, so a list mixing them
    /// ranks nothing; it only puts one server above the other.
    static func sections(of sources: [MediaPlaybackSource]) -> [MediaStreamSection] {
        var order: [String] = []
        var grouped: [String: [MediaPlaybackSource]] = [:]
        for source in sources {
            if grouped[source.group] == nil { order.append(source.group) }
            grouped[source.group, default: []].append(source)
        }
        // The IPTV providers' copies first, then the media servers', then
        // what add-on servers found -- each kept in the order it answered.
        func rank(_ group: String) -> Int {
            let members = grouped[group] ?? []
            if members.contains(where: \.isVOD) { return 0 }
            return members.contains(where: \.isAddonResult) ? 2 : 1
        }
        return order.enumerated().sorted { a, b in
            let (left, right) = (rank(a.element), rank(b.element))
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element).map { group in
            MediaStreamSection(title: group, sources: MediaPlaybackSource.ranked(grouped[group] ?? []))
        }
    }
}

/// The stream list as it is drawn: the title it is for, a tab for each place
/// that was asked, and what they found -- each server's streams ranked by its
/// score, each row leading with what a stream is chosen by. Everything comes
/// from the picker, which does the asking; nothing here goes to a server.
struct MediaStreamBoard: View {
    let heading: MediaStreamHeading
    let statuses: [StreamServerStatus]
    let sources: [MediaPlaybackSource]
    let loading: Bool
    let error: String?
    @Binding var filter: String?
    let choose: (MediaPlaybackSource) -> Void
    var onRefresh: (() -> Void)? = nil

    @State private var ambientTint: Color? = nil
    #if os(tvOS)
    private enum FocusTarget: Hashable {
        case refresh
        case tab(String?)
        case source(String)
    }
    @FocusState private var focus: FocusTarget?
    @State private var remoteModalID = UUID()
    #endif

    private typealias Style = MediaStreamStyle

    private var baseTint: Color {
        ambientTint ?? LineupPresentationStyle.ground
    }

    private var visible: [MediaPlaybackSource] {
        guard let filter else { return sources }
        return sources.filter { $0.group == filter }
    }

    private var selectedStatus: StreamServerStatus? {
        filter.flatMap { name in statuses.first { $0.name == name } }
    }

    var body: some View {
        ZStack {
            // 100% opaque solid base so the detail page behind the sheet can
            // never bleed through.
            Color.black.ignoresSafeArea()

            // Pinned full-screen artwork backdrop + ambient tint wash, staying
            // consistent and smooth while scrolling up or down.
            MediaStreamPinnedCanvas(url: heading.backdrop, tint: baseTint)
                .ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        if statuses.count > 1 { tabs }
                        list
                    }
                    .frame(maxWidth: Style.boardWidth, alignment: .leading)
                    .padding(.horizontal, Style.sideInset)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, Style.bottomInset)
                }
                #if os(tvOS)
                .onChange(of: focus) { _, target in
                    if case .source(let id)? = target {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            scrollProxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
                #endif
            }
        }
        .foregroundStyle(LineupPresentationStyle.text)
        // Badge packs older than a few hours are fetched again while the
        // streams are being found; until then the copy from last time draws.
        .task { await StreamBadgeStore.shared.refresh() }
        .task(id: heading.backdrop) {
            guard let url = heading.backdrop else {
                ambientTint = nil
                return
            }
            if let sampled = await MediaStreamArtworkTint.sample(url: url) {
                withAnimation(.easeInOut(duration: 0.35)) { ambientTint = sampled }
            }
        }
        #if os(tvOS)
        .onAppear {
            registerRemoteNavigator()
            if focus == nil {
                if let first = orderedSources.first {
                    focus = .source(first.id)
                } else if !orderedTabValues.isEmpty {
                    focus = .tab(nil)
                }
            }
        }
        .onChange(of: orderedSources.map(\.id)) { _, ids in
            registerRemoteNavigator()
            guard let first = ids.first else { return }
            if focus == nil {
                focus = .source(first)
            } else if case .source(let current)? = focus, !ids.contains(current) {
                focus = .source(first)
            }
        }
        .onChange(of: statuses.map(\.name)) { _, _ in
            registerRemoteNavigator()
        }
        .onChange(of: filter) { _, _ in
            registerRemoteNavigator()
        }
        .onDisappear {
            TVRemoteHost.shared.unregisterModalNavigator(id: remoteModalID)
        }
        #endif
    }

    #if os(tvOS)
    private func registerRemoteNavigator() {
        TVRemoteHost.shared.registerModalNavigator(
            id: remoteModalID,
            move: { handleRemoteMove($0) },
            select: { handleRemoteSelect() }
        )
    }

    private var orderedSources: [MediaPlaybackSource] {
        MediaStreamSection.sections(of: visible).flatMap(\.sources)
    }

    private var orderedTabValues: [String?] {
        guard statuses.count > 1 else { return [] }
        return [nil] + statuses.map { Optional($0.name) }
    }

    private func handleRemoteMove(_ direction: MoveCommandDirection) -> Bool {
        let items = orderedSources
        let tabValues = orderedTabValues
        switch focus {
        case .refresh?:
            switch direction {
            case .down:
                if !tabValues.isEmpty {
                    let activeTab = tabValues.contains(where: { $0 == filter }) ? filter : nil
                    focus = .tab(activeTab)
                } else if let first = items.first {
                    focus = .source(first.id)
                }
                return true
            case .left:
                if let lastTab = tabValues.last {
                    focus = .tab(lastTab)
                }
                return true
            default:
                return true
            }
        case .tab(let current)?:
            guard let idx = tabValues.firstIndex(where: { $0 == current }) else {
                if let first = items.first { focus = .source(first.id) }
                return true
            }
            switch direction {
            case .left:
                if idx > 0 { focus = .tab(tabValues[idx - 1]) }
                return true
            case .right:
                if idx + 1 < tabValues.count {
                    focus = .tab(tabValues[idx + 1])
                } else if onRefresh != nil {
                    focus = .refresh
                }
                return true
            case .up:
                if onRefresh != nil { focus = .refresh }
                return true
            case .down:
                if let first = items.first { focus = .source(first.id) }
                return true
            default:
                return true
            }
        case .source(let id)?:
            let ids = items.map(\.id)
            let idx = ids.firstIndex(of: id) ?? 0
            switch direction {
            case .up:
                if idx > 0 {
                    focus = .source(ids[idx - 1])
                } else if !tabValues.isEmpty {
                    let activeTab = tabValues.contains(where: { $0 == filter }) ? filter : nil
                    focus = .tab(activeTab)
                } else if onRefresh != nil {
                    focus = .refresh
                }
                return true
            case .down:
                if idx + 1 < ids.count {
                    focus = .source(ids[idx + 1])
                }
                return true
            default:
                return true
            }
        case nil:
            if let first = items.first {
                focus = .source(first.id)
            } else if !tabValues.isEmpty {
                let activeTab = tabValues.contains(where: { $0 == filter }) ? filter : nil
                focus = .tab(activeTab)
            } else if onRefresh != nil {
                focus = .refresh
            }
            return true
        }
    }

    private func handleRemoteSelect() -> Bool {
        switch focus {
        case .refresh?:
            onRefresh?()
            return true
        case .tab(let value)?:
            filter = value
            return true
        case .source(let id)?:
            if let match = orderedSources.first(where: { $0.id == id }) {
                choose(match)
                return true
            }
            return false
        case nil:
            return false
        }
    }
    #endif

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: Style.headerGap) {
                Text(heading.title)
                    .font(.inter(Style.titleSize, .bold))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let subtitle = heading.subtitle {
                    Text(subtitle)
                        .font(.inter(Style.subtitleSize))
                        .foregroundStyle(LineupPresentationStyle.text.opacity(0.75))
                        .lineLimit(1)
                }
                HStack(spacing: 12) {
                    if loading || statuses.contains(where: \.isWaiting) {
                        ProgressView().scaleEffect(0.75)
                    }
                    Text(versionSummary)
                        .font(.inter(22, .medium))
                        .foregroundStyle(LineupPresentationStyle.text.opacity(0.62))
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
            if let onRefresh {
                #if os(tvOS)
                let isFocused = focus == .refresh
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(isFocused ? 1 : 0.9))
                        .frame(width: 56, height: 56)
                        .background(Color.white.opacity(isFocused ? 0.24 : 0.12), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(isFocused ? 0.92 : 0.22),
                                                       lineWidth: isFocused ? 2.5 : 1))
                        .scaleEffect(isFocused ? LineupStyle.controlLift : 1)
                        .shadow(color: isFocused ? Color.white.opacity(0.22) : .clear, radius: isFocused ? 12 : 0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
                }
                .lineupFlatButton()
                .focused($focus, equals: .refresh)
                .accessibilityLabel("Refresh streams")
                #endif
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 14, y: 2)
        .padding(.top, Style.headerTop).padding(.bottom, Style.headerBottom)
    }

    private var versionSummary: String {
        let count = visible.count
        if count == 0 && (loading || statuses.contains(where: \.isWaiting)) {
            return "Finding versions…"
        }
        return count == 1 ? "1 version" : "\(count) versions"
    }

    // MARK: Tabs

    /// One tab for everything, then one for each place asked -- each server,
    /// and VOD -- saying how its search is going: still looking, how many it
    /// found, or that it has none.
    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Style.tabGap) {
                tab(nil, title: "All", mark: allMark)
                ForEach(statuses) { status in
                    tab(status.name, title: status.name, mark: status.mark, brand: status.brand)
                }
            }
            .padding(.vertical, Style.tabLift)
        }
        .scrollClipDisabled()
        .lineupFocusRegion()
        .padding(.bottom, Style.tabsBottom)
    }

    private var allMark: MediaStreamTab.Mark {
        sources.isEmpty && statuses.contains(where: \.isWaiting) ? .looking : .count(sources.count)
    }

    private func tab(_ value: String?, title: String, mark: MediaStreamTab.Mark,
                     brand: MediaServerBrand? = nil) -> some View {
        Button { filter = value } label: {
            MediaStreamTab(title: title, mark: mark, active: filter == value, brand: brand)
        }
        .lineupFlatButton()
        #if os(tvOS)
        .focused($focus, equals: .tab(value))
        #endif
    }

    // MARK: List

    @ViewBuilder
    private var list: some View {
        let shown = visible
        if shown.isEmpty {
            emptyState
        } else {
            let sections = MediaStreamSection.sections(of: shown)
            LazyVStack(alignment: .leading, spacing: Style.rowSpacing) {
                ForEach(sections) { section in
                    if sections.count > 1 {
                        sectionHeader(section, first: section.id == sections.first?.id)
                    }
                    ForEach(section.sources) { source in
                        row(source)
                    }
                }
            }
            if filter == nil { missingFooter }
        }
    }

    private func sectionHeader(_ section: MediaStreamSection, first: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if let brand = statuses.first(where: { $0.name == section.title })?.brand {
                MediaServerLogo(brand: brand)
                    .frame(width: Style.sectionSize + 2, height: Style.sectionSize + 2)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            }
            Text(section.title.uppercased())
                .font(.inter(Style.sectionSize, .heavy)).tracking(Style.eyebrowTracking)
            Spacer()
            Text("\(section.sources.count)")
                .font(.interDigits(Style.sectionSize, .heavy))
        }
        .foregroundStyle(Style.sectionCaption)
        .padding(.horizontal, Style.rowInsetH)
        .padding(.top, first ? 0 : Style.sectionGap - Style.rowSpacing)
    }

    @ViewBuilder
    private func row(_ source: MediaPlaybackSource) -> some View {
        let label = MediaStreamRow(source: source, tint: ambientTint)
        #if os(tvOS)
        let isFocused = focus == .source(source.id)
        let focusShape = RoundedRectangle(cornerRadius: Style.rowRadius, style: .continuous)
        Button { choose(source) } label: {
            label
                .environment(\.lineupTVSelectableFocused, isFocused)
                .environment(\.lineupLiftedByParent, true)
                .overlay {
                    if isFocused {
                        ZStack {
                            focusShape.fill(
                                LinearGradient(
                                    stops: [
                                        .init(color: Color.white.opacity(0.14), location: 0),
                                        .init(color: Color.white.opacity(0.04), location: 0.45),
                                        .init(color: .clear, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            focusShape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.95),
                                        Color.white.opacity(0.72),
                                        Color.white.opacity(0.44)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 3
                            )
                        }
                        .allowsHitTesting(false)
                    }
                }
                .scaleEffect(isFocused ? LineupStyle.cardLift : 1)
                .shadow(color: isFocused ? Color.white.opacity(0.20) : .clear, radius: isFocused ? 12 : 0)
                .lineupShadow(.lifted, on: isFocused)
                .animation(.spring(response: 0.24, dampingFraction: 0.8), value: isFocused)
        }
        .lineupFlatButton()
        .focused($focus, equals: .source(source.id))
        .zIndex(isFocused ? 10 : 0)
        .id(source.id)
        #else
        Button { choose(source) } label: { label }
            .lineupFlatButton()
        #endif
    }

    /// The places that added nothing, and why, under everything the others
    /// found -- so a server that should have had the title says how it was
    /// asked, without standing between the viewer and a stream.
    @ViewBuilder
    private var missingFooter: some View {
        let missing = statuses.filter { $0.tried != nil || $0.failure != nil }
        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: Style.lineGap * 2) {
                ForEach(missing) { status in
                    VStack(alignment: .leading, spacing: Style.lineGap) {
                        HStack(spacing: 6) {
                            if let brand = status.brand {
                                MediaServerLogo(brand: brand).frame(width: Style.noteSize, height: Style.noteSize)
                            }
                            Text(status.failure == nil ? "\(status.name) doesn't have this title"
                                                       : "\(status.name) didn't answer")
                                .font(.inter(Style.noteSize, .semibold))
                        }
                        if let why = status.tried ?? status.failure {
                            Text(why).font(.inter(Style.noteSize - 2)).lineLimit(2)
                                .foregroundStyle(LineupPresentationStyle.text.opacity(0.7))
                        }
                    }
                }
            }
            .foregroundStyle(LineupPresentationStyle.text.opacity(0.6))
            .padding(.horizontal, Style.rowInsetH)
            .padding(.top, Style.sectionGap)
        }
    }

    // MARK: Nothing to list (yet)

    @ViewBuilder
    private var emptyState: some View {
        if let error, sources.isEmpty {
            notice("exclamationmark.triangle", title: "Streams unavailable", detail: error)
        } else if let status = selectedStatus {
            switch status.phase {
            case .looking, .preparing:
                waiting("Asking \(status.name)…", detail: status.isPreparing ? status.detail : nil)
            case .notOnServer(let tried):
                notice("film.stack", title: "\(status.name) doesn't have this title", detail: tried)
            case .failed(let message):
                notice("wifi.exclamationmark", title: "\(status.name) didn't answer", detail: message)
            case .found:
                notice("play.slash", title: "No streams on \(status.name)", detail: nil)
            }
        } else if loading || statuses.contains(where: \.isWaiting) {
            waiting("Finding streams…", detail: asking)
        } else {
            notice("play.slash", title: "No streams found",
                   detail: statuses.count > 1 ? "None of your servers had a playable version of this title."
                                              : "Your server had no playable version of this title.")
        }
    }

    private var asking: String? {
        let names = statuses.map(\.name)
        return names.isEmpty ? nil : "Asking " + ListFormatter.localizedString(byJoining: names)
    }

    private func waiting(_ title: String, detail: String?) -> some View {
        VStack(spacing: Style.lineGap * 2) {
            ProgressView().controlSize(.large)
            Text(title).font(.inter(Style.noticeTitleSize, .semibold))
            if let detail {
                Text(detail).font(.inter(Style.noteSize))
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Style.noticeTop)
        .mediaFocusAnchor()
    }

    private func notice(_ symbol: String, title: String, detail: String?) -> some View {
        VStack(spacing: Style.lineGap * 2) {
            Image(systemName: symbol)
                .font(.system(size: Style.noticeSymbolSize, weight: .semibold, design: .rounded))
                .opacity(0.5)
            Text(title).font(.inter(Style.noticeTitleSize, .semibold))
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail).font(.inter(Style.noteSize))
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.6))
                    .multilineTextAlignment(.center).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Style.noticeTop)
        .mediaFocusAnchor()
    }
}

/// Samples a deep, rich ambient tint from a title's backdrop artwork.
private enum MediaStreamArtworkTint {
    @MainActor
    static func sample(url: URL) async -> Color? {
        guard let image = await LineupArt.load(url, pixels: 48),
              let cg = image.cgImage else { return nil }
        let width = 12, height = 12
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rSum = 0.0, gSum = 0.0, bSum = 0.0, weightSum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let weight = 0.25 + sat * 1.4
            rSum += r * weight
            gSum += g * weight
            bSum += b * weight
            weightSum += weight
        }
        guard weightSum > 0 else { return nil }
        // Keep the tint dark, rich, and legible behind white stream cards.
        let r = min(max((rSum / weightSum) * 0.42, 0.06), 0.34)
        let g = min(max((gSum / weightSum) * 0.42, 0.06), 0.34)
        let b = min(max((bSum / weightSum) * 0.42, 0.06), 0.34)
        return Color(red: r, green: g, blue: b)
    }
}

/// Pinned, 100% opaque full-screen artwork backdrop + ambient tint wash for
/// the tvOS stream results sheet. Stays fixed while scrolling and composites
/// cleanly on the GPU with zero blur cost.
private struct MediaStreamPinnedCanvas: View {
    let url: URL?
    let tint: Color

    var body: some View {
        ZStack {
            tint
            GeometryReader { proxy in
                LineupArtView(url: url, width: MediaStreamStyle.backdropWidth) { image in
                    if let image {
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .opacity(0.42)
                    } else {
                        Color.clear
                    }
                }
            }
            // Rich atmospheric veil: lets the title's own artwork shine softly
            // behind the header and cards while keeping every stream legible.
            LinearGradient(
                stops: [
                    .init(color: tint.opacity(0.45), location: 0.0),
                    .init(color: tint.opacity(0.76), location: 0.42),
                    .init(color: tint.opacity(0.92), location: 0.78),
                    .init(color: Color.black.opacity(0.94), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [tint.opacity(0.68), tint.opacity(0.18), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The title's own wide picture behind the top of the list, fading smoothly
/// into the artwork-tinted ambient background.
struct MediaStreamBackdrop: View {
    let url: URL?
    var tint: Color = LineupPresentationStyle.ground

    var body: some View {
        Color.clear
            .frame(height: MediaStreamStyle.backdropHeight + MediaStreamStyle.backdropBleed)
            .frame(maxWidth: .infinity)
            .overlay {
                LineupArtView(url: url, width: MediaStreamStyle.backdropWidth) { image in
                    if let image {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
            }
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: tint.opacity(0.32), location: 0),
                    .init(color: tint.opacity(0.72), location: 0.55),
                    .init(color: tint, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .overlay {
                LinearGradient(colors: [tint.opacity(0.65), .clear],
                               startPoint: .leading, endPoint: .trailing)
            }
            // Up into the margin above the list -- the television's overscan,
            // the phone's bar -- so the picture runs to the top edge rather
            // than stopping a band short of it.
            .padding(.top, -MediaStreamStyle.backdropBleed)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A tab in the stream list: its name, then how its search went.
struct MediaStreamTab: View {
    enum Mark: Equatable {
        case count(Int)
        case looking
        case missing
        case failed
    }

    @Environment(\.isFocused) private var focused
    let title: String
    let mark: Mark
    let active: Bool
    /// The server's logo, ahead of its name.
    var brand: MediaServerBrand? = nil

    private typealias Style = MediaStreamStyle

    var body: some View {
        HStack(spacing: Style.tabInnerGap) {
            if let brand {
                MediaServerLogo(brand: brand).frame(width: Style.tabSize, height: Style.tabSize)
            }
            Text(title).font(.inter(Style.tabSize, .semibold)).lineLimit(1)
            markView
        }
        .padding(.horizontal, Style.tabPadH).padding(.vertical, Style.tabPadV)
        // Tinted-plate pill style matching iOS: translucent tinted interior with
        // crisp accent border when active, dark frosted plate when inactive.
        .foregroundStyle(active || focused ? Color.white : Color.white.opacity(0.78))
        .background(
            active ? LineupStyle.highlight.opacity(0.26) : Color.black.opacity(0.32),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                active ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(focused ? 0.45 : 0.16),
                lineWidth: active ? 2 : 1.5
            )
        )
        .opacity(quiet && !active ? 0.55 : 1)
        .lineupFocusLayer(focused && !active, in: Capsule(), lifts: false)
        .scaleEffect(focused ? LineupStyle.controlLift : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: focused)
    }

    /// A place that found nothing stays a tab -- it says why when chosen --
    /// but steps back from the ones with streams.
    private var quiet: Bool { mark == .missing || mark == .failed }

    @ViewBuilder
    private var markView: some View {
        switch mark {
        case .count(let count):
            Text("\(count)").font(.interDigits(Style.tabCountSize, .bold)).opacity(0.55)
        case .looking:
            ProgressView()
                .tint(active ? LineupStyle.onHighlight : LineupStyle.highlight)
                .scaleEffect(Style.tabSpinnerScale)
                .frame(width: Style.tabSpinner, height: Style.tabSpinner)
        case .missing:
            Text("—").font(.inter(Style.tabCountSize, .bold)).opacity(0.5)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: Style.tabCountSize - 3, weight: .bold, design: .rounded)).opacity(0.6)
        }
    }
}

/// One stream, read the way a stream is chosen: its resolution and range on
/// the left, what it is in a line, the release under that, where it is from
/// under that, and its size on the right, where every row's lines up.
struct MediaStreamRow: View {
    let source: MediaPlaybackSource
    var tint: Color? = nil
    /// Show a stream the way the server's formatter laid it out, where it
    /// lays one out, rather than as Lineup reads it.
    @AppStorage(MediaStreamRow.serverFormatKey) private var serverFormat = true

    static let serverFormatKey = "Lineup.streams.serverFormat.v1"
    static let badgesAboveKey = "Lineup.iPhone.streams.badgesAbove.v1"
    #if os(iOS)
    @AppStorage(MediaStreamRow.badgesAboveKey) private var badgesAbove = false
    #else
    private let badgesAbove = false
    #endif

    private typealias Style = MediaStreamStyle

    private var badges: [StreamBadge] { StreamBadgeStore.shared.badges(for: source) }

    var body: some View {
        Group {
            if serverFormat, let lines = source.formatterLines {
                #if os(tvOS)
                HStack(alignment: .top, spacing: Style.rowGap) {
                    formatted(lines)
                    measures
                }
                #else
                formatted(lines)
                #endif
            } else {
                lineupLayout
            }
        }
        .padding(.horizontal, Style.rowInsetH).padding(.vertical, Style.rowInsetV)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        .background {
            ZStack {
                Color.black.opacity(0.58)
                if let tint { tint.opacity(0.52) }
                Color.white.opacity(0.06)
            }
            .clipShape(RoundedRectangle(cornerRadius: Style.rowRadius, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: Style.rowRadius, style: .continuous)
            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        #else
        // A panel of its own, as every card on the phone is.
        .background(LineupPresentationStyle.card, in: RoundedRectangle(cornerRadius: Style.rowRadius, style: .continuous))
        #endif
        .foregroundStyle(LineupPresentationStyle.text)
        .accessibilityElement(children: .combine)
    }

    /// The formatter's own lines, exactly as it wrote them: its name in
    /// bold, then its description, then any badges.
    private func formatted(_ lines: (name: [String], description: [String])) -> some View {
        VStack(alignment: .leading, spacing: Style.lineGap) {
            if badgesAbove { badgeRow }
            ForEach(Array(lines.name.enumerated()), id: \.offset) { line in
                Text(line.element)
                    .font(.inter(Style.summarySize, .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(lines.description.enumerated()), id: \.offset) { line in
                Text(line.element)
                    .font(.inter(Style.formatLineSize))
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !badgesAbove { badgeRow }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var badgeRow: some View {
        let shown = badges
        if !shown.isEmpty {
            BadgeFlow(spacing: Style.badgeGap) {
                ForEach(shown, id: \.self) { StreamBadgeChip(badge: $0) }
            }
            .padding(.top, Style.lineGap)
        }
    }

    private var lineupLayout: some View {
        HStack(alignment: .center, spacing: Style.rowGap) {
            tile
            VStack(alignment: .leading, spacing: Style.lineGap) {
                if badgesAbove { badgeRow }
                Text(summary)
                    .font(.inter(Style.summarySize, .semibold))
                    .lineLimit(Style.summaryLines)
                    .fixedSize(horizontal: false, vertical: true)
                Text(source.releaseName)
                    .font(.inter(Style.releaseSize))
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.55))
                    .lineLimit(1).truncationMode(.middle)
                #if !os(tvOS)
                // A phone is too narrow for a column of sizes beside the
                // text, so they are a line of their own.
                if let measures = measuresLine {
                    Text(measures)
                        .font(.interDigits(Style.rateSize, .semibold))
                        .foregroundStyle(LineupPresentationStyle.text.opacity(0.8))
                }
                #endif
                origin
                if !badgesAbove { badgeRow }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(tvOS)
            measures
            #endif
        }
    }

    /// Resolution, large, with the dynamic range under it.
    private var tile: some View {
        VStack(spacing: Style.tileGap) {
            Text(source.quality ?? (source.isVOD ? "VOD" : "SD"))
                .font(.interDigits(Style.tileSize, .heavy))
                .lineLimit(1).minimumScaleFactor(0.7)
            if let range = dynamicRange {
                Text(range)
                    .font(.inter(Style.tileRangeSize, .heavy)).tracking(0.6)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .opacity(0.72)
            }
        }
        .padding(.horizontal, 6)
        .frame(width: Style.tileWidth, height: Style.tileHeight)
        .background(LineupPresentationStyle.text.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: Style.tileRadius, style: .continuous))
    }

    private var dynamicRange: String? {
        let tags = source.dynamicRangeTags
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }

    /// What it is, in one line: where it was mastered from, how it is
    /// encoded, how it sounds.
    private var summary: String {
        var parts: [String] = []
        if let tag = source.sourceTag { parts.append(tag) }
        if let codec = source.videoCodec {
            parts.append(source.bitDepth == "10-bit" ? codec + " 10-bit" : codec)
        }
        let audio = [source.audioCodec, source.audioChannels].compactMap { $0 }.joined(separator: " ")
        if source.hasAtmos {
            parts.append(audio.isEmpty ? "Atmos" : audio + " Atmos")
        } else if !audio.isEmpty {
            parts.append(audio)
        }
        if !parts.isEmpty { return parts.joined(separator: Style.separator) }
        if source.isVOD { return source.group }
        return source.containerLabel.map { $0 + " file" } ?? "Stream"
    }

    /// What a stream is chosen by beyond what it is: the server's ranking,
    /// which the list is in order of, and whether it plays at once. Its
    /// server is the section it is listed under. The add-on and indexer that
    /// found it are left out: they say nothing about which to pick.
    @ViewBuilder
    private var origin: some View {
        let rank = source.rankLabel
        if rank != nil || source.isInstant {
            HStack(spacing: Style.markGap) {
                if let rank {
                    Text(rank).tracking(1.2)
                        .font(.interDigits(Style.markSize + 1, .heavy))
                        .foregroundStyle(LineupPresentationStyle.text.opacity(0.9))
                        .fixedSize()
                }
                if source.isInstant {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                        Text("INSTANT").tracking(1.2)
                    }
                    .foregroundStyle(LineupPresentationStyle.text.opacity(0.85))
                    .fixedSize()
                }
            }
            .font(.inter(Style.markSize, .heavy))
            .foregroundStyle(LineupPresentationStyle.text.opacity(0.45))
        }
    }

    private var measuresLine: String? {
        let parts = [source.formattedSize, source.formattedBitrate].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: Style.separator)
    }

    /// Size over bitrate, right-aligned, so the column of them can be read
    /// down the list.
    @ViewBuilder
    private var measures: some View {
        let size = source.formattedSize
        let rate = source.formattedBitrate
        if size != nil || rate != nil {
            VStack(alignment: .trailing, spacing: Style.lineGap) {
                if let size {
                    Text(size).font(.interDigits(Style.sizeSize, .semibold))
                }
                if let rate {
                    Text(rate).font(.interDigits(Style.rateSize)).opacity(0.55)
                }
            }
            .lineLimit(1)
            .frame(width: Style.measureWidth, alignment: .trailing)
        }
    }
}

/// The stream list's measurements, one set per platform.
enum MediaStreamStyle {
    #if os(tvOS)
    static let boardWidth: CGFloat = 1480
    static let sideInset: CGFloat = 0
    static let bottomInset: CGFloat = 60
    static let backdropHeight: CGFloat = 640
    static let backdropBleed: CGFloat = 90
    static let backdropWidth: CGFloat = 1920
    static let headerTop: CGFloat = 36
    static let headerBottom: CGFloat = 30
    static let headerGap: CGFloat = 8
    static let eyebrowSize: CGFloat = 15
    static var caption: Color { LineupPresentationStyle.text.opacity(0.55) }
    static var sectionCaption: Color { LineupPresentationStyle.text.opacity(0.5) }
    static let eyebrowTracking: CGFloat = 2.2
    static let titleSize: CGFloat = 54
    static let subtitleSize: CGFloat = 24
    static let tabSize: CGFloat = 22
    static let tabCountSize: CGFloat = 19
    static let tabPadH: CGFloat = 22
    static let tabPadV: CGFloat = 11
    static let tabGap: CGFloat = 14
    static let tabInnerGap: CGFloat = 10
    static let tabSpinner: CGFloat = 22
    static let tabSpinnerScale: CGFloat = 0.5
    static let tabLift: CGFloat = 10
    static let tabsBottom: CGFloat = 22
    static let sectionSize: CGFloat = 15
    static let sectionGap: CGFloat = 34
    static let rowSpacing: CGFloat = 12
    static let rowRadius: CGFloat = 18
    static let rowInsetH: CGFloat = 22
    static let rowInsetV: CGFloat = 18
    static let rowGap: CGFloat = 24
    static let lineGap: CGFloat = 6
    static let tileWidth: CGFloat = 118
    static let tileHeight: CGFloat = 84
    static let tileRadius: CGFloat = 12
    static let tileGap: CGFloat = 2
    static let tileSize: CGFloat = 30
    static let tileRangeSize: CGFloat = 13
    static let summarySize: CGFloat = 25
    static let releaseSize: CGFloat = 19
    static let markSize: CGFloat = 14
    static let markGap: CGFloat = 12
    static let sizeSize: CGFloat = 25
    static let rateSize: CGFloat = 18
    static let measureWidth: CGFloat = 150
    static let noteSize: CGFloat = 20
    static let noticeTitleSize: CGFloat = 28
    static let noticeSymbolSize: CGFloat = 44
    static let noticeTop: CGFloat = 70
    static let separator = "  ·  "
    static let summaryLines = 1
    static let formatLineSize: CGFloat = 21
    static let badgeGap: CGFloat = 10
    static let badgeHeight: CGFloat = 36
    static let badgeImageHeight: CGFloat = 26
    static let badgeImageMaxWidth: CGFloat = 160
    static let badgeTextSize: CGFloat = 17
    #else
    static let boardWidth: CGFloat = .infinity
    static let sideInset: CGFloat = 16
    static let bottomInset: CGFloat = 28
    static let backdropHeight: CGFloat = 300
    static let backdropBleed: CGFloat = 240
    static let backdropWidth: CGFloat = 900
    static let headerTop: CGFloat = 8
    static let headerBottom: CGFloat = 16
    static let headerGap: CGFloat = 4
    static let eyebrowSize: CGFloat = 13
    static var caption: Color { LineupPanelStyle.caption }
    static var sectionCaption: Color { LineupPanelStyle.caption }
    static let eyebrowTracking: CGFloat = 0.4
    static let titleSize: CGFloat = 26
    static let subtitleSize: CGFloat = 14
    static let tabSize: CGFloat = 14
    static let tabCountSize: CGFloat = 12
    static let tabPadH: CGFloat = 14
    static let tabPadV: CGFloat = 8
    static let tabGap: CGFloat = 8
    static let tabInnerGap: CGFloat = 6
    static let tabSpinner: CGFloat = 14
    static let tabSpinnerScale: CGFloat = 0.6
    static let tabLift: CGFloat = 2
    static let tabsBottom: CGFloat = 14
    static let sectionSize: CGFloat = 14
    static let sectionGap: CGFloat = 22
    static let rowSpacing: CGFloat = 8
    static let rowRadius: CGFloat = 20
    static let rowInsetH: CGFloat = 12
    static let rowInsetV: CGFloat = 12
    static let rowGap: CGFloat = 12
    static let lineGap: CGFloat = 3
    static let tileWidth: CGFloat = 58
    static let tileHeight: CGFloat = 50
    static let tileRadius: CGFloat = 10
    static let tileGap: CGFloat = 1
    static let tileSize: CGFloat = 16
    static let tileRangeSize: CGFloat = 8
    static let summarySize: CGFloat = 15
    static let releaseSize: CGFloat = 12
    static let markSize: CGFloat = 9
    static let markGap: CGFloat = 8
    static let sizeSize: CGFloat = 14
    static let rateSize: CGFloat = 11
    static let measureWidth: CGFloat = 70
    static let noteSize: CGFloat = 13
    static let noticeTitleSize: CGFloat = 17
    static let noticeSymbolSize: CGFloat = 30
    static let noticeTop: CGFloat = 40
    static let separator = " · "
    static let summaryLines = 2
    static let formatLineSize: CGFloat = 13
    static let badgeGap: CGFloat = 6
    static let badgeHeight: CGFloat = 22
    static let badgeImageHeight: CGFloat = 16
    static let badgeImageMaxWidth: CGFloat = 90
    static let badgeTextSize: CGFloat = 11
    #endif
}

/// One badge from a pack: its picture, or its label in a chip coloured as
/// the pack says when there is no picture or the picture will not load.
struct StreamBadgeChip: View {
    let badge: StreamBadge
    @State private var image: UIImage?
    @State private var failed = false

    private typealias Style = MediaStreamStyle
    private static let pixels = LineupArt.pixels(for: MediaStreamStyle.badgeImageMaxWidth)

    init(badge: StreamBadge) {
        self.badge = badge
        _image = State(initialValue: LineupArt.ready(badge.imageURL, pixels: Self.pixels))
    }

    var body: some View {
        Group {
            if let image {
                let ratio = image.size.width / max(image.size.height, 1)
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: min(Style.badgeImageMaxWidth, Style.badgeImageHeight * ratio),
                           height: Style.badgeImageHeight)
                    .frame(height: Style.badgeHeight)
            } else if badge.imageURL != nil, !failed {
                Color.clear.frame(width: Style.badgeImageHeight * 2.5, height: Style.badgeHeight)
            } else {
                label
            }
        }
        .accessibilityLabel(badge.label)
        .task(id: badge.image) {
            guard image == nil, let url = badge.imageURL else { return }
            if let loaded = await LineupArt.load(url, pixels: Self.pixels) {
                image = loaded
            } else {
                failed = true
            }
        }
    }

    private var label: some View {
        Text(badge.label)
            .font(.inter(Style.badgeTextSize, .semibold))
            .lineLimit(1)
            .foregroundStyle(Self.color(badge.color) ?? .white)
            .padding(.horizontal, Style.badgeTextSize * 0.6)
            .frame(height: Style.badgeHeight)
            .background(Self.color(badge.background) ?? .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Self.color(badge.border) ?? .white.opacity(0.6), lineWidth: 1))
    }

    private static func color(_ text: String?) -> Color? {
        guard let text, let value = StreamBadgeColor(text) else { return nil }
        return Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
    }
}

extension MediaPlaybackSource {
    /// The server's formatter's own lines -- its name, then its description
    /// -- when it sent any: AIOStreams' in its own fields, and every other
    /// server's (Nullfin, a Jellyfin server with an addon) as a stream name
    /// written over several lines.
    var formatterLines: (name: [String], description: [String])? {
        func split(_ text: String?) -> [String] {
            (text ?? "").components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let info = aiostreams {
            let name = split(info.name), description = split(info.description)
            if !name.isEmpty || !description.isEmpty { return (name, description) }
        }
        // The provider's own copy is named by Lineup, not by a formatter.
        guard directURL == nil else { return nil }
        let lines = split(name)
        var description = Array(lines.dropFirst())
        for line in split(remux?.providerInfo?.description) where !description.contains(line) {
            description.append(line)
        }
        guard let first = lines.first, !description.isEmpty else { return nil }
        return ([first], description)
    }
}

/// A stream carries anywhere from two to seven badges. One row of them either
/// clips the last few or squeezes every badge until none of them read, so they
/// wrap onto as many lines as the width needs.
struct BadgeFlow: Layout {
    var spacing: CGFloat = 6
    var centered = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = wrap(subviews, within: proposal.width ?? .infinity)
        let height = lines.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? (lines.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in wrap(subviews, within: bounds.width) {
            var x = bounds.minX + (centered ? max(0, (bounds.width - line.width) / 2) : 0)
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func wrap(_ subviews: Subviews, within width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extended = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            if extended > width, !line.indices.isEmpty {
                lines.append(line)
                line = Line(indices: [index], width: size.width, height: size.height)
            } else {
                line.indices.append(index)
                line.width = extended
                line.height = max(line.height, size.height)
            }
        }
        if !line.indices.isEmpty { lines.append(line) }
        return lines
    }
}
