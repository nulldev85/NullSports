import SwiftUI
#if os(iOS)
import UIKit
#endif

enum PlaybackOptionsTab: String, CaseIterable, Identifiable {
    case info = "Info", stats = "Stats", video = "Video", audio = "Audio"
    case subtitles = "Subtitles", chapters = "Chapters"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .stats: return "waveform.path.ecg"
        case .video: return "film"
        case .audio: return "waveform"
        case .subtitles: return "captions.bubble"
        case .chapters: return "list.bullet.rectangle"
        }
    }
}

struct PlaybackOptionRow: Identifiable {
    enum Style: Equatable {
        case standard, overview, toggle, action
    }

    let title: String
    var detail: String? = nil
    var selected = false
    var key: String? = nil
    var section: String? = nil
    var symbol: String? = nil
    var style: Style = .standard
    var action: (() -> Void)? = nil
    var id: String { key ?? title }
}

private struct PlaybackOptionGroup: Identifiable {
    let id: String
    let title: String?
    let rows: [PlaybackOptionRow]
}

struct PlaybackOptionsPanel: View {
    let tabs: [PlaybackOptionsTab]
    let close: () -> Void
    let rows: (PlaybackOptionsTab) -> [PlaybackOptionRow]
    @State private var tab: PlaybackOptionsTab

    /// Opens on its first tab: Info, unless a Library title's player keeps
    /// Info in More Like This instead.
    init(tabs: [PlaybackOptionsTab], close: @escaping () -> Void,
         rows: @escaping (PlaybackOptionsTab) -> [PlaybackOptionRow]) {
        self.tabs = tabs
        self.close = close
        self.rows = rows
        _tab = State(initialValue: tabs.first ?? .info)
    }
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Namespace private var iOSTabSelection
    @State private var dragDismissOffset: CGFloat = 0
    #endif
    #if os(tvOS)
    private enum FocusTarget: Hashable {
        case tab(PlaybackOptionsTab), row(String), close
    }
    @FocusState private var focus: FocusTarget?
    @State private var remoteModalID = UUID()
    #endif

    private var cornerRadius: CGFloat {
        #if os(tvOS)
        30
        #else
        28
        #endif
    }

    private var cardRadius: CGFloat {
        #if os(tvOS)
        20
        #else
        18
        #endif
    }

    private var sectionHeaderSize: CGFloat {
        #if os(tvOS)
        16
        #else
        11
        #endif
    }

    private var statLabelSize: CGFloat {
        #if os(tvOS)
        15
        #else
        9
        #endif
    }

    var body: some View {
        #if os(tvOS)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #else
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: cornerRadius,
            bottomTrailingRadius: cornerRadius,
            topTrailingRadius: 0,
            style: .continuous
        )
        #endif
        VStack(alignment: .leading, spacing: 0) {
            header
                .lineupFocusRegion()
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
            ScrollView {
                if tab == .stats || tab == .info || tab == .chapters {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in tabContent }
                } else {
                    tabContent
                }
            }
            .scrollIndicators(.hidden)
            .id(tab)
            .frame(maxHeight: panelHeight)
            .lineupFocusRegion()
            #if os(iOS)
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 1)
            HStack {
                Spacer(minLength: 0)
                Capsule()
                    .fill(Color.white.opacity(0.26))
                    .frame(width: 36, height: 4)
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
            .gesture(iOSDismissDragGesture)
            #endif
        }
        #if os(iOS)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        #endif
        .foregroundStyle(LineupStyle.mediaText)
        #if os(tvOS)
        .background {
            // No material: what little of it showed through was a blur of the
            // playing picture, made again for every frame of it.
            ZStack {
                shape.fill(Color(red: 0.055, green: 0.060, blue: 0.078).opacity(0.95))
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color.white.opacity(0.09), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 68)
                    Spacer(minLength: 0)
                }
            }
            .clipShape(shape)
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.08)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .clipShape(shape)
        .background { shape.fill(Color.black.opacity(0.95)).lineupShadow(.overlay) }
        #else
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(LineupPresentationStyle.ground.opacity(0.90))
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [LineupStyle.highlight.opacity(0.16), Color.white.opacity(0.04), .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 120)
                    Spacer(minLength: 0)
                }
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.06), Color.white.opacity(0.18)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
            }
            .clipShape(shape)
            .lineupShadow(.overlay)
            .ignoresSafeArea(edges: [.top, .horizontal])
        }
        .offset(y: min(0, dragDismissOffset))
        #endif
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.24, dampingFraction: 0.84), value: tab)
        #if os(tvOS)
        .defaultFocus($focus, .tab(tab), priority: .userInitiated)
        .onAppear {
            focus = .tab(tab)
            TVRemoteHost.shared.registerModalNavigator(
                id: remoteModalID,
                move: { handleRemoteMove($0) },
                select: { handleRemoteSelect() }
            )
            Task { @MainActor in
                await Task.yield()
                if focus == nil { focus = .tab(tab) }
            }
        }
        .onDisappear {
            TVRemoteHost.shared.unregisterModalNavigator(id: remoteModalID)
        }
        .onChange(of: focus) { _, target in
            if case .tab(let item)? = target { tab = item }
        }
        #endif
        .onChange(of: tabs) { _, available in
            guard !available.contains(tab) else { return }
            tab = .info
            #if os(tvOS)
            focus = .tab(.info)
            #endif
        }
    }

    #if os(tvOS)
    private func handleRemoteMove(_ direction: MoveCommandDirection) -> Bool {
        let navigableRows = rows(tab)
        switch focus {
        case .tab(let currentTab)?:
            guard let idx = tabs.firstIndex(of: currentTab) else { return false }
            switch direction {
            case .left:
                if idx > 0 { focus = .tab(tabs[idx - 1]) }
                return true
            case .right:
                if idx + 1 < tabs.count { focus = .tab(tabs[idx + 1]) }
                else { focus = .close }
                return true
            case .down:
                if let first = navigableRows.first { focus = .row(first.id) }
                return true
            default:
                return true
            }
        case .close?:
            switch direction {
            case .left:
                if let last = tabs.last { focus = .tab(last) }
                return true
            case .down:
                if let first = navigableRows.first { focus = .row(first.id) }
                return true
            default:
                return true
            }
        case .row(let id)?:
            let ids = navigableRows.map(\.id)
            let idx = ids.firstIndex(of: id) ?? 0
            switch direction {
            case .up:
                if idx > 0 { focus = .row(ids[idx - 1]) }
                else { focus = .tab(tab) }
                return true
            case .down:
                if idx + 1 < ids.count { focus = .row(ids[idx + 1]) }
                return true
            default:
                return true
            }
        case nil:
            focus = .tab(tab)
            return true
        }
    }

    private func handleRemoteSelect() -> Bool {
        switch focus {
        case .close?:
            close()
            return true
        case .row(let id)?:
            if let action = rows(tab).first(where: { $0.id == id })?.action {
                action()
                return true
            }
            return false
        case .tab(let selected)?:
            tab = selected
            return true
        case nil:
            return false
        }
    }
    #endif

    @ViewBuilder
    private var header: some View {
        #if os(tvOS)
        HStack(spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: headerTabSpacing) {
                    ForEach(tabs) { item in tabButton(item) }
                }
                .padding(.vertical, headerVerticalPadding)
                .padding(.leading, headerHorizontalPadding)
                .padding(.trailing, 8)
            }
            .scrollIndicators(.hidden)
            closeButton
                .padding(.trailing, headerCloseTrailingPadding)
        }
        #else
        HStack(spacing: 6) {
            // Every available tab sits side-by-side at once so nothing is hidden
            // off-screen behind an invisible horizontal scroll.
            HStack(spacing: 2) {
                ForEach(tabs) { item in iOSTabButton(item) }
            }
            .padding(3)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85)
            )

            closeButton
        }
        .padding(.horizontal, 12)
        .padding(.top, verticalSizeClass == .compact ? 6 : -8)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
        .gesture(iOSDismissDragGesture)
        #endif
    }

    #if os(iOS)
    private var iOSDismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if value.translation.height < 0 {
                    dragDismissOffset = value.translation.height
                }
            }
            .onEnded { value in
                if value.translation.height < -70 || value.predictedEndTranslation.height < -140 {
                    dragDismissOffset = 0
                    close()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        dragDismissOffset = 0
                    }
                }
            }
    }
    #endif

    private var headerTabSpacing: CGFloat {
        #if os(tvOS)
        12
        #else
        6
        #endif
    }

    private var headerVerticalPadding: CGFloat {
        #if os(tvOS)
        16
        #else
        8
        #endif
    }

    private var headerHorizontalPadding: CGFloat {
        #if os(tvOS)
        24
        #else
        14
        #endif
    }

    private var headerCloseTrailingPadding: CGFloat {
        #if os(tvOS)
        20
        #else
        10
        #endif
    }

    private var closeButton: some View {
        #if os(tvOS)
        let visualSize: CGFloat = 52
        let hitWidth: CGFloat = 56
        let hitHeight: CGFloat = 56
        let iconSize: CGFloat = 20
        let isFocused = focus == .close
        #else
        let visualSize: CGFloat = 30
        let hitWidth: CGFloat = 34
        let hitHeight: CGFloat = 34
        let iconSize: CGFloat = 12.5
        let isFocused = false
        #endif
        return Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: iconSize, weight: .bold, design: .rounded))
                .foregroundStyle(isFocused ? Color.white : Color.white.opacity(0.84))
                .frame(width: visualSize, height: visualSize)
                .background(isFocused ? Color.white.opacity(0.30) : Color.white.opacity(0.10), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .frame(width: hitWidth, height: hitHeight)
                .contentShape(Circle())
            #if os(tvOS)
                .scaleEffect(isFocused ? 1.08 : 1)
                .lineupShadow(.lifted, on: isFocused)
                .animation(.spring(response: 0.18, dampingFraction: 0.78), value: isFocused)
            #endif
        }
        #if os(tvOS)
        .lineupFlatButton()
        .focused($focus, equals: .close)
        #else
        .buttonStyle(PlaybackOptionsPressStyle(pressedScale: 0.88))
        #endif
        .accessibilityLabel("Close playback options")
    }

    private var panelHeight: CGFloat {
        #if os(iOS)
        // Two rows of stats, or about three of anything else, and the edge of
        // the next to say that it scrolls: the picture keeps the screen.
        verticalSizeClass == .compact ? 140 : 156
        #else
        560
        #endif
    }

    #if os(iOS)
    private func iOSTabButton(_ item: PlaybackOptionsTab) -> some View {
        let selected = tab == item
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                tab = item
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? LineupStyle.highlight : Color.white.opacity(0.58))
                Text(item.rawValue)
                    .font(.inter(10, selected ? .bold : .semibold))
                    .foregroundStyle(selected ? .white : Color.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 2)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LineupStyle.highlight.opacity(0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(LineupStyle.highlight.opacity(0.45), lineWidth: 1)
                        )
                        .matchedGeometryEffect(id: "iOSTabPill", in: iOSTabSelection)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PlaybackOptionsPressStyle(pressedScale: 0.94))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    #endif

    private func tabButton(_ item: PlaybackOptionsTab) -> some View {
        let selected = tab == item
        #if os(tvOS)
        let isFocused = focus == .tab(item)
        let iconSize: CGFloat = 19
        let hPad: CGFloat = 20
        let vPad: CGFloat = 12
        #else
        let isFocused = false
        let iconSize: CGFloat = 13
        let hPad: CGFloat = 12
        let vPad: CGFloat = 8
        #endif
        return Button { tab = item } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: iconSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected || isFocused ? LineupStyle.highlight : Color.white.opacity(0.55))
                Text(item.rawValue)
                    #if os(tvOS)
                    .font(.inter(21, selected || isFocused ? .bold : .semibold))
                    #else
                    .font(.inter(.subheadline, selected ? .bold : .semibold))
                    #endif
                    .foregroundStyle(selected || isFocused ? Color.white : Color.white.opacity(0.64))
                    .lineLimit(1)
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background {
                if isFocused {
                    Capsule().fill(Color.white.opacity(0.28))
                } else if selected {
                    Capsule().fill(Color.white.opacity(0.15))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                }
            }
            .contentShape(Capsule())
            #if os(tvOS)
            .scaleEffect(isFocused ? 1.06 : 1)
            .lineupShadow(.lifted, on: isFocused)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: isFocused)
            #endif
        }
        #if os(tvOS)
        .lineupFlatButton()
        .focused($focus, equals: .tab(item))
        #else
        .buttonStyle(PlaybackOptionsPressStyle(pressedScale: 0.94))
        #endif
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var tabContent: some View {
        let entries = rows(tab)
        if tab == .stats, entries.allSatisfy({ $0.action == nil }) {
            statsGrid(entries)
        } else {
            optionGroups(entries)
        }
    }

    // MARK: - Stats Telemetry Grid

    private func statsGrid(_ entries: [PlaybackOptionRow]) -> some View {
        let compact = entries.filter { !Self.isWideStat($0) }
        let wide = entries.filter { Self.isWideStat($0) }
        #if os(tvOS)
        let spacing: CGFloat = 16
        let padding: CGFloat = 24
        let columns = [
            GridItem(.flexible(), spacing: spacing),
            GridItem(.flexible(), spacing: spacing),
            GridItem(.flexible(), spacing: spacing)
        ]
        #else
        let spacing: CGFloat = 6
        let columns = [
            GridItem(.flexible(), spacing: spacing),
            GridItem(.flexible(), spacing: spacing),
            GridItem(.flexible(), spacing: spacing)
        ]
        #endif
        return VStack(alignment: .leading, spacing: spacing) {
            if !compact.isEmpty {
                LazyVGrid(columns: columns, spacing: spacing) {
                    ForEach(compact) { row in statTile(row) }
                }
            }
            #if os(tvOS)
            ForEach(wide) { row in statTile(row) }
            #else
            ForEach(wide) { row in statLine(row) }
            #endif
        }
        #if os(tvOS)
        .padding(padding)
        #else
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        #endif
    }

    private static func isWideStat(_ row: PlaybackOptionRow) -> Bool {
        let title = row.title.lowercased()
        if title == "formats" || title == "source" { return true }
        #if os(tvOS)
        return (row.detail?.count ?? 0) > 22
        #else
        return (row.detail?.count ?? 0) > 16
        #endif
    }

    #if os(iOS)
    /// A stat too long for a tile: its name and value on one line.
    private func statLine(_ row: PlaybackOptionRow) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 6) {
            if let symbol = row.symbol ?? Self.defaultStatSymbol(for: row.title) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.48))
            }
            Text(row.title.uppercased())
                .font(.inter(statLabelSize, .bold))
                .tracking(0.5)
                .foregroundStyle(Color.white.opacity(0.50))
                .fixedSize()
            Spacer(minLength: 8)
            Text(row.detail ?? "—")
                .font(.interDigits(.caption, .bold))
                .foregroundStyle(Color.white.opacity(0.96))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color.white.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
    #endif

    private func statTile(_ row: PlaybackOptionRow) -> some View {
        #if os(tvOS)
        let tileRadius: CGFloat = 18
        let hPad: CGFloat = 20
        let vPad: CGFloat = 16
        let lineSpacing: CGFloat = 8
        let markSpacing: CGFloat = 6
        let iconSize: CGFloat = 15
        let dotSize: CGFloat = 10
        #else
        let tileRadius: CGFloat = 12
        let hPad: CGFloat = 10
        let vPad: CGFloat = 7
        let lineSpacing: CGFloat = 3
        let markSpacing: CGFloat = 4
        let iconSize: CGFloat = 10
        let dotSize: CGFloat = 6
        #endif
        let tileShape = RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
        let statusTint = Self.statusColor(for: row)
        #if os(tvOS)
        let isFocused = focus == .row(row.id)
        #else
        let isFocused = false
        #endif
        let tile = VStack(alignment: .leading, spacing: lineSpacing) {
            HStack(spacing: markSpacing) {
                if let symbol = row.symbol ?? Self.defaultStatSymbol(for: row.title) {
                    Image(systemName: symbol)
                        .font(.system(size: iconSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(statusTint ?? Color.white.opacity(isFocused ? 0.78 : 0.48))
                }
                Text(row.title.uppercased())
                    .font(.inter(statLabelSize, .bold))
                    #if os(tvOS)
                    .tracking(0.8)
                    #else
                    .tracking(0.3)
                    .minimumScaleFactor(0.7)
                    #endif
                    .foregroundStyle(Color.white.opacity(isFocused ? 0.76 : 0.50))
                    .lineLimit(1)
            }
            HStack(spacing: markSpacing + 3) {
                if let statusTint {
                    Circle()
                        .fill(statusTint)
                        .frame(width: dotSize, height: dotSize)
                        .shadow(color: statusTint.opacity(0.75), radius: 5)
                }
                Text(row.detail ?? "—")
                    #if os(tvOS)
                    .font(.interDigits(24, .bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    #else
                    .font(.interDigits(.footnote, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    #endif
                    .foregroundStyle(Color.white.opacity(0.96))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(Color.white.opacity(isFocused ? 0.22 : 0.06), in: tileShape)
        .overlay(tileShape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        #if os(tvOS)
        return Button(action: {}) {
            tile
                .scaleEffect(isFocused ? 1.02 : 1)
                .animation(.spring(response: 0.16, dampingFraction: 0.8), value: isFocused)
        }
        .lineupFlatButton()
        .focused($focus, equals: .row(row.id))
        #else
        return tile
        #endif
    }

    private static func statusColor(for row: PlaybackOptionRow) -> Color? {
        guard row.title.lowercased() == "playback", let value = row.detail?.lowercased() else { return nil }
        if value == "playing" { return LineupStyle.positive }
        if value == "loading" || value == "reconnecting" { return LineupStyle.warning }
        return Color.white.opacity(0.45)
    }

    private static func defaultStatSymbol(for title: String) -> String? {
        switch title.lowercased() {
        case "playback": return "play.circle.fill"
        case "engine": return "cpu"
        case "resolution", "quality": return "sparkles.tv"
        case "source bitrate": return "gauge.with.dots.needle.67percent"
        case "formats": return "rectangle.badge.checkmark"
        case "source": return "server.rack"
        case "forward buffer": return "hourglass"
        case "dropped frames": return "exclamationmark.triangle"
        case "network throughput": return "arrow.down.circle"
        default: return nil
        }
    }

    // MARK: - Grouped Rows

    private func optionGroups(_ entries: [PlaybackOptionRow]) -> some View {
        let groups = Self.group(entries)
        #if os(tvOS)
        let firstActions = Array(entries.prefix(2).map(\.id))
        let groupSpacing: CGFloat = 20
        let outerPadding: CGFloat = 24
        #else
        let groupSpacing: CGFloat = 10
        #endif
        let cardShape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        return LazyVStack(alignment: .leading, spacing: groupSpacing) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    if let heading = group.title, !heading.isEmpty {
                        Text(heading.uppercased())
                            .font(.inter(sectionHeaderSize, .bold))
                            .tracking(0.9)
                            .foregroundStyle(Color.white.opacity(0.48))
                            .padding(.horizontal, 8)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                            #if os(tvOS)
                            rowView(row, firstActions: firstActions)
                            #else
                            rowView(row)
                            #endif
                            if index < group.rows.count - 1 {
                                Rectangle()
                                    .fill(Color.white.opacity(0.08))
                                    .frame(height: 1)
                                    .padding(.leading, 18)
                            }
                        }
                    }
                    .background(Color.white.opacity(0.055), in: cardShape)
                    .overlay(cardShape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                }
            }
        }
        #if os(tvOS)
        .padding(outerPadding)
        #else
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        #endif
    }

    private static func group(_ entries: [PlaybackOptionRow]) -> [PlaybackOptionGroup] {
        var groups: [PlaybackOptionGroup] = []
        for row in entries {
            if let last = groups.last, last.title == row.section {
                groups[groups.count - 1] = PlaybackOptionGroup(id: last.id, title: last.title, rows: last.rows + [row])
            } else {
                groups.append(PlaybackOptionGroup(id: "\(groups.count)-\(row.section ?? "default")",
                                                  title: row.section, rows: [row]))
            }
        }
        return groups
    }

    #if os(tvOS)
    @ViewBuilder
    private func rowView(_ row: PlaybackOptionRow, firstActions: [String]) -> some View {
        let isFocused = focus == .row(row.id)
        let control = Button(action: row.action ?? {}) {
            rowLabel(row, focused: isFocused)
        }
        .lineupFlatButton()
        .accessibilityAddTraits(row.selected ? [.isSelected] : [])
        let focusedControl = control.focused($focus, equals: .row(row.id))
        if row.id == firstActions.first {
            focusedControl.onMoveCommand { direction in
                // A full-width row is geometrically closer to the trailing tabs.
                if direction == .up { focus = .tab(tab) }
                if direction == .down, let next = firstActions.dropFirst().first { focus = .row(next) }
            }
        } else {
            focusedControl
        }
    }
    #else
    @ViewBuilder
    private func rowView(_ row: PlaybackOptionRow) -> some View {
        if let action = row.action {
            Button(action: action) {
                rowLabel(row, focused: false)
            }
            .buttonStyle(PlaybackOptionsRowPressStyle())
            .accessibilityAddTraits(row.selected ? [.isSelected] : [])
        } else {
            rowLabel(row, focused: false)
        }
    }
    #endif

    @ViewBuilder
    private func rowLabel(_ row: PlaybackOptionRow, focused: Bool) -> some View {
        #if os(tvOS)
        let hPad: CGFloat = 22
        let vPad: CGFloat = 15
        let minHeight: CGFloat = 62
        let iconSize: CGFloat = 20
        let iconFrame: CGFloat = 28
        let checkSize: CGFloat = 24
        let chevronSize: CGFloat = 16
        #else
        let hPad: CGFloat = 14
        // Words that run on need more air than a row with a height of its own.
        let vPad: CGFloat = row.style == .overview ? 9 : 3
        let minHeight: CGFloat = 40
        let checkSize: CGFloat = 16
        let chevronSize: CGFloat = 12
        #endif
        if row.style == .overview {
            Text(row.title)
                #if os(tvOS)
                .font(.inter(21, .regular))
                #else
                .font(.inter(.subheadline, .regular))
                #endif
                .foregroundStyle(Color.white.opacity(focused ? 0.96 : 0.82))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, hPad)
                .padding(.vertical, vPad)
                #if os(tvOS)
                .background {
                    if focused {
                        let highlightShape = RoundedRectangle(cornerRadius: cardRadius - 4, style: .continuous)
                        highlightShape
                            .fill(Color.white.opacity(0.18))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    }
                }
                .animation(.spring(response: 0.16, dampingFraction: 0.8), value: focused)
                #endif
        } else {
            let isToggle = row.style == .toggle || (row.action != nil && (row.detail == "On" || row.detail == "Off"))
            HStack(spacing: 14) {
                if let symbol = row.symbol {
                    #if os(tvOS)
                    Image(systemName: symbol)
                        .font(.system(size: iconSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(row.selected || focused ? LineupStyle.highlight : Color.white.opacity(0.62))
                        .frame(width: iconFrame, alignment: .center)
                    #else
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(row.selected ? LineupStyle.highlight : Color.white.opacity(0.78))
                        .frame(width: 28, height: 28)
                        .background(
                            row.selected ? LineupStyle.highlight.opacity(0.18) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    #endif
                }
                Text(row.title)
                    #if os(tvOS)
                    .font(.inter(22, row.selected || focused ? .bold : .semibold))
                    #else
                    .font(.inter(.subheadline, row.selected ? .bold : .semibold))
                    #endif
                    .foregroundStyle(focused || row.selected || row.action != nil || row.detail == nil
                                     ? Color.white.opacity(0.96) : Color.white.opacity(0.74))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                if isToggle, let detail = row.detail {
                    toggleBadge(detail)
                } else if let detail = row.detail {
                    Text(detail)
                        #if os(tvOS)
                        .font(.interDigits(20, .semibold))
                        #else
                        .font(.interDigits(.footnote, .semibold))
                        #endif
                        .foregroundStyle(focused || row.selected ? Color.white.opacity(0.94) : Color.white.opacity(0.58))
                        .multilineTextAlignment(.trailing)
                        .padding(.horizontal, tab == .chapters ? 12 : 0)
                        .padding(.vertical, tab == .chapters ? 5 : 0)
                        .background {
                            if tab == .chapters {
                                Capsule().fill(Color.white.opacity(row.selected || focused ? 0.18 : 0.09))
                            }
                        }
                }
                if row.selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: checkSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight)
                        .accessibilityHidden(true)
                } else if row.style == .action {
                    Image(systemName: "chevron.right")
                        .font(.system(size: chevronSize, weight: .bold, design: .rounded))
                        .foregroundStyle(focused ? Color.white.opacity(0.85) : Color.white.opacity(0.38))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background {
                let highlightShape = RoundedRectangle(cornerRadius: cardRadius - 4, style: .continuous)
                if focused {
                    highlightShape
                        .fill(Color.white.opacity(0.16))
                        .overlay(highlightShape.strokeBorder(Color.white.opacity(0.45), lineWidth: 1.5))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                } else if row.selected {
                    highlightShape
                        .fill(LineupStyle.highlight.opacity(0.15))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }
            }
            #if os(tvOS)
            .scaleEffect(focused ? 1.015 : 1)
            .animation(.spring(response: 0.16, dampingFraction: 0.8), value: focused)
            #endif
            .contentShape(Rectangle())
        }
    }

    private func toggleBadge(_ value: String) -> some View {
        let isOn = value.lowercased() == "on"
        return Text(value)
            #if os(tvOS)
            .font(.inter(17, .bold))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            #else
            .font(.inter(.caption, .bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            #endif
            .foregroundStyle(isOn ? LineupStyle.onHighlight : Color.white.opacity(0.68))
            .background(isOn ? LineupStyle.highlight : Color.white.opacity(0.12), in: Capsule())
    }
}

#if !os(tvOS)
private struct PlaybackOptionsPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

private struct PlaybackOptionsRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
            }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif

/// Chapter ticks do not take focus from the seek gesture or the remote.
struct PlaybackSeekTrack: View {
    let value: Double
    let duration: Double
    var reach: Double? = nil
    var chapters: [PlaybackChapter] = []
    var height: CGFloat
    var tint: Color = .white

    var body: some View {
        LineupProgressBar(value: value, reach: reach, height: height, track: .white.opacity(0.24), tint: tint)
            .overlay {
                if duration.isFinite, duration > 0, !chapters.isEmpty {
                    PlaybackChapterMarks(duration: duration, chapters: chapters, height: height).equatable()
                }
            }
    }
}

/// The chapters' places on a seek bar, drawn again only when they change
/// rather than each time the bar moves.
private struct PlaybackChapterMarks: View, Equatable {
    let duration: Double
    let chapters: [PlaybackChapter]
    let height: CGFloat

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.duration == rhs.duration && lhs.height == rhs.height && lhs.chapters == rhs.chapters
    }

    var body: some View {
        Canvas { context, size in
            let half = (height + 12) / 2
            var marks = Path()
            for chapter in chapters where chapter.start > 0 && chapter.start < duration {
                let x = size.width * (chapter.start / duration)
                marks.move(to: CGPoint(x: x, y: size.height / 2 - half))
                marks.addLine(to: CGPoint(x: x, y: size.height / 2 + half))
            }
            context.stroke(marks, with: .color(.black.opacity(0.65)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            context.stroke(marks, with: .color(.white.opacity(0.94)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .frame(height: height + 16)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension PlaybackOptionRow {
    static func chapterRows(_ chapters: [PlaybackChapter], position: Double,
                            clock: (Double) -> String, select: @escaping (Double) -> Void) -> [Self] {
        let current = chapters.last { $0.start <= position }?.start
        return chapters.enumerated().map { index, chapter in
            Self(title: chapter.label(at: index), detail: clock(chapter.start),
                 selected: chapter.start == current, key: "chapter-\(chapter.start)",
                 section: "Chapters", symbol: "bookmark.fill",
                 action: { select(chapter.start) })
        }
    }

    static func speedRows(_ current: Double, set: @escaping (Double) -> Void) -> [Self] {
        [0.5, 0.75, 1, 1.25, 1.5, 2].map { rate in
            Self(title: rate.formatted() + "× speed", selected: rate == current,
                 section: "Playback Speed", symbol: "gauge.with.needle",
                 action: { set(rate) })
        }
    }

    static func subtitleTiming(_ seconds: Double, set: @escaping (Double) -> Void) -> [Self] {
        [Self(title: "Earlier by 250 ms", section: "Timing", symbol: "gobackward", action: { set(seconds - 0.25) }),
         Self(title: "Later by 250 ms", section: "Timing", symbol: "goforward", action: { set(seconds + 0.25) }),
         Self(title: "Reset subtitle delay", detail: String(format: "%+.0f ms", seconds * 1_000),
              section: "Timing", symbol: "arrow.counterclockwise", action: { set(0) })]
    }

    static func metrics(buffer: Double?, dropped: Int?, network: Double?) -> [Self] {
        var rows: [Self] = []
        if let buffer, buffer.isFinite {
            rows.append(.init(title: "Forward buffer", detail: String(format: "%.1f s", buffer), symbol: "hourglass"))
        }
        if let dropped {
            rows.append(.init(title: "Dropped frames", detail: dropped.formatted(), symbol: "exclamationmark.triangle"))
        }
        if let network, network.isFinite {
            rows.append(.init(title: "Network throughput", detail: String(format: "%.1f Mbps", network), symbol: "arrow.down.circle"))
        }
        return rows
    }
}
