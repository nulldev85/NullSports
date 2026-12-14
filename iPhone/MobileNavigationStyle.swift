import SwiftUI
import UIKit

enum MobileNavigationStyle {
    /// Device-local: this choice changes only the iPhone's bottom tab bar.
    static let glassKey = "lineup.appearance.navigationGlass"
    static let transitionDuration: TimeInterval = 0.42
    static let transitionAnimation = Animation.spring(response: 0.40, dampingFraction: 0.86)

    static var supportsGlass: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
}

/// Keep the existing tag values: Settings links and saved tab state use them.
enum MobileNavigationTab: Int, CaseIterable, Identifiable {
    case sports = 0, guide = 1, library = 2, search = 4, settings = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .sports: "Sports"
        case .guide: "TV Guide"
        case .library: "Library"
        case .search: "Search"
        case .settings: "Settings"
        }
    }

    func icon(selected: Bool) -> Image {
        switch self {
        case .sports: Image(selected ? "Tab-Live-Selected" : "Tab-Live")
        case .guide: Image(selected ? "Tab-Guide-Selected" : "Tab-Guide")
        case .library: Image(systemName: selected ? "play.square.stack.fill" : "play.square.stack")
        case .search: Image(systemName: "magnifyingglass")
        case .settings: Image(selected ? "Tab-Account-Selected" : "Tab-Account")
        }
    }
}

private struct MobileUsesLineupNavigationKey: EnvironmentKey {
    static let defaultValue = false
}

private struct MobileTabNavigationKey: EnvironmentKey {
    static let defaultValue: MobileTabNavigation? = nil
}

private struct MobileNativeTabBarLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var mobileUsesVerticalBars: Bool {
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        return false
    }

    fileprivate var mobileTabNavigation: MobileTabNavigation? {
        get { self[MobileTabNavigationKey.self] }
        set { self[MobileTabNavigationKey.self] = newValue }
    }
    var mobileUsesLineupNavigation: Bool {
        get { self[MobileUsesLineupNavigationKey.self] }
        set { self[MobileUsesLineupNavigationKey.self] = newValue }
    }
    var mobileUsesNativeTabBarLayout: Bool {
        get { self[MobileNativeTabBarLayoutKey.self] }
        set { self[MobileNativeTabBarLayoutKey.self] = newValue }
    }
}

enum MobileLineupNavigationLayout {
    static let sideMargin: CGFloat = 20
    static let padding: CGFloat = 4
    static let itemHeight: CGFloat = 54

    static func bottomGap(safeAreaBottom: CGFloat) -> CGFloat {
        // Match the reference's floating placement on home-indicator phones,
        // with a smaller edge margin when there is no home indicator.
        safeAreaBottom > 0 ? 20 : 8
    }

    static func compactTop(windowBottom: CGFloat, safeAreaBottom: CGFloat) -> CGFloat {
        windowBottom - bottomGap(safeAreaBottom: safeAreaBottom) - itemHeight - 2 * padding
    }
}

/// A floating capsule around the icons and labels. It shares the
/// native bar's destinations and selection; button actions remain immediate.
struct MobileLineupNavigationBar: View {
    @Binding var selection: Int
    var navigation: MobileTabNavigation? = nil
    var compact = false
    var liquidGlass = false
    let activate: (MobileNavigationTab) -> Void
    @AppStorage(MobileNavigationOrder.storageKey) private var savedOrder = MobileNavigationOrder.defaultValue
    @AppStorage(LineupFontChoice.storageKey) private var fontChoiceRaw = LineupFontChoice.sfRounded.rawValue
    @AppStorage(LineupHolidayTheme.enabledKey) private var christmasEnabled = false
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var compactBloomSettled = false

    var body: some View {
        let needsGlassBloom = liquidGlass && compact && !reduceMotion && !compactBloomSettled
        let activeFont = LineupFontChoice(rawValue: fontChoiceRaw) ?? .sfRounded
        HStack(spacing: 0) {
            ForEach(compact ? [.sports] : MobileNavigationOrder.tabs(in: savedOrder)) { tab in
                let selected = selection == tab.rawValue
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    activate(tab)
                } label: {
                    VStack(spacing: 3) {
                        tab.icon(selected: compact || selected)
                            .renderingMode(.template).resizable().scaledToFit()
                            .frame(width: compact ? 28 : 25, height: compact ? 28 : 24)
                            .foregroundStyle(!liquidGlass && (compact || selected) ? LineupStyle.highlight : (selected ? Color.white : LineupPresentationStyle.secondary))
                        if !compact {
                            Text(tab.title)
                                .font(activeFont.font(size: labelSize, weight: .semibold, digits: false))
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(!liquidGlass && selected ? LineupStyle.highlight
                                    : (selected ? LineupPresentationStyle.text : LineupPresentationStyle.secondary))
                        }
                    }
                    .foregroundStyle(compact || selected ? LineupPresentationStyle.text : LineupPresentationStyle.secondary)
                    .frame(maxWidth: .infinity, minHeight: MobileLineupNavigationLayout.itemHeight)
                    .background {
                        if selected && !compact && liquidGlass {
                            Capsule().fill(LineupPanelStyle.well)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(MobileNavigationButtonStyle())
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("lineup.navigation.tab.\(tab.rawValue)")
            }
        }
        .frame(width: compact ? MobileLineupNavigationLayout.itemHeight : nil)
        .padding(MobileLineupNavigationLayout.padding)
        .clipShape(Capsule())
        .modifier(MobileNavigationSurface(liquidGlass: liquidGlass))
        .overlay(alignment: .top) {
            if christmasEnabled && !compact {
                LineupChristmasLightsString(bulbCount: 11, swagDepth: 4.5, bulbScale: 0.82)
                    .padding(.horizontal, 14)
                    .offset(y: -3)
            }
        }
        .scaleEffect(x: needsGlassBloom ? 1.30 : 1, y: needsGlassBloom ? 0.94 : 1, anchor: .leading)
        .background(MobileLineupNavigationBoundary(navigation: navigation).allowsHitTesting(false))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MobileLineupNavigationLayout.sideMargin)
        .onAppear {
            if liquidGlass && compact && !reduceMotion {
                compactBloomSettled = false
                withAnimation(MobileNavigationStyle.transitionAnimation) {
                    compactBloomSettled = true
                }
            } else {
                compactBloomSettled = true
            }
        }
        .onChange(of: compact) { _, isNowCompact in
            if !isNowCompact { compactBloomSettled = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main navigation")
        .accessibilityIdentifier("lineup.navigation.custom")
        .accessibilityAction(named: "Show all tabs") { navigation?.expand() }
    }
}

private struct MobileNavigationSurface: ViewModifier {
    let liquidGlass: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), liquidGlass {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(LineupPresentationStyle.card, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.16), LineupPresentationStyle.divider, .white.opacity(0.035)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8).allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.28), radius: 16, x: 0, y: 8)
        }
    }
}

private struct MobileNavigationButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Use the existing native containers so a tab tap returns home without
/// replacing the tab's controllers, view models, or active playback session.
@MainActor
final class MobileTabNavigation: ObservableObject {
    weak var tabs: UITabBarController?
    @Published private(set) var windowBottomInset: CGFloat = 0
    @Published private(set) var isCompact = false
    var order = MobileNavigationTab.allCases
    fileprivate weak var bottomBoundary: UIView?
    fileprivate var showsCustomNavigation = false
    fileprivate var keepsNativeBarLayout = false
    fileprivate var currentSelection = 0
    private let contentInsets = MobileNavigationContentInsets()
    private var insetsUpdateScheduled = false
    private var windowMetricsUpdateScheduled = false
    private var scrollUpdateScheduled = false
    private var scrollInteractionEnabled = true
    let scrollObservation = MobileNavigationScrollObserver()
    private struct Home {
        weak var probe: MobileTabHomeRegistration.Probe?
    }
    private var homes: [Int: Home] = [:]
    private var pendingHomes: Set<Int> = []

    init() {
        scrollObservation.onChange = { [weak self] compact in
            // Animate presentation while the native glass layout stays fixed.
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : MobileNavigationStyle.transitionAnimation) {
                self?.isCompact = compact
            }
        }
    }

    func expand() { scrollObservation.expand() }

    fileprivate func requestScrollObservationUpdate(enabled: Bool) {
        scrollInteractionEnabled = enabled
        guard !scrollUpdateScheduled else { return }
        scrollUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollUpdateScheduled = false
            self.scrollObservation.update(tabs: self.tabs, selection: self.currentSelection,
                                          enabled: self.scrollInteractionEnabled)
        }
    }

    fileprivate func detachScrollObservation() { scrollObservation.detach() }

    fileprivate func requestWindowMetrics(from view: UIView) {
        guard let window = view.window, !windowMetricsUpdateScheduled else { return }
        windowMetricsUpdateScheduled = true
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self else { return }
            self.windowMetricsUpdateScheduled = false
            guard let window else { return }
            let bottom = window.safeAreaInsets.bottom
            if abs(self.windowBottomInset - bottom) > 0.5 { self.windowBottomInset = bottom }
        }
    }

    fileprivate func requestContentInsetsUpdate() {
        guard !insetsUpdateScheduled else { return }
        insetsUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.insetsUpdateScheduled = false
            guard self.showsCustomNavigation || self.keepsNativeBarLayout else {
                self.contentInsets.restore(); return
            }
            // The Guide already owns its measured scroller margins.
            guard self.currentSelection != MobileNavigationTab.guide.rawValue,
                  let tabs = self.tabs,
                  let index = self.order.firstIndex(where: { $0.rawValue == self.currentSelection }),
                  tabs.selectedIndex == index,
                  let controller = tabs.selectedViewController else { return }
            if self.keepsNativeBarLayout, let window = tabs.tabBar.window {
                // Keep the same clearance in both glass states, including
                // devices where the compact control is taller than the bar.
                let nativeTop = tabs.tabBar.convert(tabs.tabBar.bounds, to: window).minY
                let compactTop = MobileLineupNavigationLayout.compactTop(
                    windowBottom: window.bounds.maxY, safeAreaBottom: window.safeAreaInsets.bottom)
                self.contentInsets.apply(to: controller, above: min(nativeTop, compactTop), in: window) { [weak self] in
                    self?.requestContentInsetsUpdate()
                }
                return
            }
            guard let boundary = self.bottomBoundary, boundary.window != nil else { return }
            self.contentInsets.apply(to: controller, above: boundary) { [weak self] in
                self?.requestContentInsetsUpdate()
            }
        }
    }

    fileprivate func register(_ probe: MobileTabHomeRegistration.Probe, for tab: MobileNavigationTab) {
        homes[tab.rawValue] = Home(probe: probe)
        guard pendingHomes.contains(tab.rawValue) else { return }
        // A lazily loaded tab can register after selection. Reset after its
        // SwiftUI update finishes, without retaining the view's state here.
        DispatchQueue.main.async { [weak self, weak probe] in
            guard let self, let probe, self.homes[tab.rawValue]?.probe === probe,
                  self.pendingHomes.remove(tab.rawValue) != nil else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { probe.reset?() }
        }
    }

    func activate(_ tab: MobileNavigationTab, selection: () -> Void) {
        guard let index = order.firstIndex(of: tab) else { return }
        expand()
        let reselection = tabs?.selectedIndex == index
        let home = homes[tab.rawValue]?.probe
        if home == nil { pendingHomes.insert(tab.rawValue) }
        else { pendingHomes.remove(tab.rawValue) }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selection()
            // Broadcast directly so every tab's `.mobileTabHome(...)` resets back to
            // its root page once, even when SwiftUI's TabView hosting boundary drops
            // the environment reference.
            NotificationCenter.default.post(name: .lineupReturnToTabHome, object: tab.rawValue)
        }
        guard let tabs, let controllers = tabs.viewControllers, controllers.indices.contains(index) else { return }
        // Commit immediately; SwiftUI's binding update reconciles the same
        // selection on its next render, without animating the entire page.
        if tabs.selectedIndex != index { tabs.selectedIndex = index }
        currentSelection = tab.rawValue
        requestContentInsetsUpdate()
        if home == nil {
            Self.returnHome(in: controllers[index], animated: reselection && tabs.viewIfLoaded?.window != nil
                            && !UIAccessibility.isReduceMotionEnabled)
        } else {
            // SwiftUI owns its path. A direct UIKit pop does not clear it.
            DispatchQueue.main.async { [weak self] in
                guard self?.tabs?.selectedIndex == index else { return }
                Self.returnHome(in: controllers[index], animated: false, pop: false)
            }
        }
    }

    private static func returnHome(in controller: UIViewController, animated: Bool, pop: Bool = true) {
        if let navigation = controller as? UINavigationController {
            if pop && navigation.viewControllers.count > 1 {
                navigation.popToRootViewController(animated: animated && navigation.transitionCoordinator == nil)
            }
            if let root = navigation.viewControllers.first?.viewIfLoaded { scrollHome(in: root, animated: animated) }
            return
        }
        if controller.children.isEmpty {
            if let view = controller.viewIfLoaded { scrollHome(in: view, animated: animated) }
        } else {
            for child in controller.children { returnHome(in: child, animated: animated, pop: pop) }
        }
    }

    @discardableResult
    private static func scrollHome(in view: UIView, animated: Bool) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        if let scroll = view as? UIScrollView, scroll.scrollsToTop,
           scroll.bounds.height > 0, scroll.contentSize.height > scroll.bounds.height + 1 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top),
                                    animated: animated)
            return true
        }
        for child in view.subviews {
            if scrollHome(in: child, animated: animated) { return true }
        }
        return false
    }
}

/// Root-owned SwiftUI resets also handle destination-based NavigationLinks,
/// which are not represented in a bound NavigationPath.
private struct MobileTabHomeRegistration: UIViewRepresentable {
    let tab: MobileNavigationTab
    let reset: () -> Void
    @Environment(\.mobileTabNavigation) private var navigation

    final class Probe: UIView {
        var reset: (() -> Void)?
    }
    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }
    func updateUIView(_ probe: Probe, context: Context) {
        probe.reset = reset
        navigation?.register(probe, for: tab)
    }
}

/// A measurable UIKit boundary for nested Guide scrollers. SwiftUI preference
/// values do not reliably cross TabView/NavigationStack hosting boundaries.
struct MobileLineupNavigationBoundary: UIViewRepresentable {
    /// Sent by the boundary's window when its physical coverage changes.
    /// A nested scroll viewport can stay the same size while this bar moves.
    static let geometryDidChange = Notification.Name("Lineup.navigationBoundaryGeometryDidChange")
    var navigation: MobileTabNavigation? = nil
    final class Boundary: UIView {
        weak var navigation: MobileTabNavigation?
        private weak var reportedWindow: UIWindow?
        private var reportedFrame: CGRect?
        private var geometryReportScheduled = false

        func requestGeometryReport() {
            guard !geometryReportScheduled else { return }
            geometryReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.geometryReportScheduled = false
                self.reportGeometry()
            }
        }

        private func reportWindowChange() {
            if reportedWindow !== window {
                let previous = reportedWindow
                reportedWindow = window
                reportedFrame = nil
                if let previous {
                    NotificationCenter.default.post(name: MobileLineupNavigationBoundary.geometryDidChange, object: previous)
                }
            }
        }

        private func reportGeometry() {
            reportWindowChange()
            guard let window, bounds.height > 0 else { return }
            let frame = convert(bounds, to: window)
            guard reportedFrame != frame else { return }
            reportedFrame = frame
            NotificationCenter.default.post(name: MobileLineupNavigationBoundary.geometryDidChange, object: window)
        }

        private func report() {
            if window != nil { navigation?.bottomBoundary = self }
            navigation?.requestContentInsetsUpdate()
            requestGeometryReport()
        }
        // Origin-only placement changes do not require layoutSubviews. This
        // includes the home-indicator adjustment after native glass is hidden.
        override var frame: CGRect { didSet { if frame != oldValue { requestGeometryReport() } } }
        override var bounds: CGRect { didSet { if bounds != oldValue { requestGeometryReport() } } }
        override var center: CGPoint { didSet { if center != oldValue { requestGeometryReport() } } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Notify removal while this view is still alive. A queued weak
            // callback alone can disappear when SwiftUI dismantles the bar.
            reportWindowChange()
            report()
        }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); report() }
    }
    func makeUIView(context: Context) -> Boundary {
        let view = Boundary()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Boundary, context: Context) {
        view.navigation = navigation
        if view.window != nil { navigation?.bottomBoundary = view }
        navigation?.requestContentInsetsUpdate()
        view.requestGeometryReport()
    }

    static func dismantleUIView(_ view: Boundary, coordinator: ()) {
        if view.navigation?.bottomBoundary === view { view.navigation?.bottomBoundary = nil }
        view.navigation?.requestContentInsetsUpdate()
        view.navigation = nil
    }

    static func find(in view: UIView) -> Boundary? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if let boundary = view as? Boundary, boundary.bounds.height > 0 { return boundary }
        for child in view.subviews {
            if let boundary = find(in: child) { return boundary }
        }
        return nil
    }
}

private struct MobileNavigationChrome: ViewModifier {
    @Binding var selection: Int
    let liquidGlass: Bool
    let fullscreen: Bool
    @StateObject private var navigation = MobileTabNavigation()
    @Environment(MobileAudiobookPlayer.self) private var injectedAudiobookPlayer: MobileAudiobookPlayer?
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MobileNavigationOrder.storageKey) private var savedOrder = MobileNavigationOrder.defaultValue

    private var audiobookPlayer: MobileAudiobookPlayer { injectedAudiobookPlayer ?? .shared }

    func body(content: Content) -> some View {
        let glass = liquidGlass && MobileNavigationStyle.supportsGlass
        let showCustomBar = !verticalBars && (!glass || navigation.isCompact) && !fullscreen
        let showMiniPlayer = audiobookPlayer.hasActiveBook && !audiobookPlayer.isExpanded && !fullscreen
        content
            .environment(\.mobileUsesLineupNavigation, !verticalBars && (!glass || navigation.isCompact))
            .environment(\.mobileUsesNativeTabBarLayout, (verticalBars || glass) && !fullscreen)
            .environment(\.mobileTabNavigation, navigation)
            // Glass compaction fades the bar without changing its layout.
            // Removing UIKit's reservation resizes/re-anchors a SwiftUI List.
            .toolbar((verticalBars || glass) && !fullscreen ? .visible : .hidden, for: .tabBar)
            .background(MobileTabBarAppearance(liquidGlass: glass, navigation: navigation,
                                              order: MobileNavigationOrder.tabs(in: savedOrder),
                                              selection: selection, fullscreen: fullscreen,
                                              active: scenePhase == .active, compact: navigation.isCompact,
                                              verticalBars: verticalBars)
                .frame(width: 0, height: 0).allowsHitTesting(false))
            // UIKit's navigation container owns the measured reservation.
            // A second outer SwiftUI inset would count the same panel twice.
            // Extend only the floating overlay into the bottom container area.
            // Page clearance still comes from the actual capsule boundary.
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if showCustomBar {
                        MobileLineupNavigationBar(selection: $selection, navigation: navigation,
                                                  compact: navigation.isCompact, liquidGlass: glass) { tab in
                            navigation.activate(tab) { selection = tab.rawValue }
                        }
                        .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .padding(.bottom, MobileLineupNavigationLayout.bottomGap(safeAreaBottom: navigation.windowBottomInset))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(.container, edges: .bottom)
                // Keep the animation outside the conditional so the glass
                // control also animates when it appears and disappears.
                .animation(reduceMotion ? nil : MobileNavigationStyle.transitionAnimation, value: navigation.isCompact)
            }
            // Persistent Audiobook Mini-Player sits cleanly 8pt directly above
            // the navigation bar without disturbing the bar's own layout/animation.
            .overlay(alignment: .bottom) {
                let miniBottom: CGFloat = showCustomBar
                    ? (MobileLineupNavigationLayout.bottomGap(safeAreaBottom: navigation.windowBottomInset)
                       + MobileLineupNavigationLayout.itemHeight + 2 * MobileLineupNavigationLayout.padding + 8)
                    : (navigation.windowBottomInset + 56)
                ZStack {
                    if showMiniPlayer {
                        MobileAudiobookMiniPlayer(liquidGlass: glass)
                            .padding(.horizontal, MobileLineupNavigationLayout.sideMargin)
                            .padding(.bottom, miniBottom)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .ignoresSafeArea(.container, edges: .bottom)
                            .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: showMiniPlayer)
            }
    }
}

private struct MobileNativeTabBarVisibility: ViewModifier {
    @Environment(\.mobileUsesVerticalBars) private var verticalBars
    let liquidGlass: Bool
    let fullscreen: Bool
    func body(content: Content) -> some View {
        content.toolbar((verticalBars || (liquidGlass && MobileNavigationStyle.supportsGlass)) && !fullscreen
                        ? .visible : .hidden, for: .tabBar)
    }
}

private struct MobileExpandedNavigation: ViewModifier {
    @Environment(\.mobileTabNavigation) private var navigation
    func body(content: Content) -> some View {
        content.onAppear { navigation?.expand() }
    }
}

extension View {
    func mobileExpandNavigationOnAppear() -> some View { modifier(MobileExpandedNavigation()) }

    func mobileTabHome(_ tab: MobileNavigationTab, reset: @escaping () -> Void) -> some View {
        background(MobileTabHomeRegistration(tab: tab, reset: reset)
            .frame(width: 0, height: 0).allowsHitTesting(false))
        .onReceive(NotificationCenter.default.publisher(for: .lineupReturnToTabHome)) { note in
            guard (note.object as? Int) == tab.rawValue else { return }
            reset()
        }
    }
    /// State the visibility on each destination too: its NavigationStack owns
    /// the toolbar preference, including after a push or return from a player.
    func mobileNativeTabBar(liquidGlass: Bool, fullscreen: Bool = false) -> some View {
        modifier(MobileNativeTabBarVisibility(liquidGlass: liquidGlass, fullscreen: fullscreen))
    }

    func mobileNavigationChrome(selection: Binding<Int>, liquidGlass: Bool,
                                fullscreen: Bool = false) -> some View {
        modifier(MobileNavigationChrome(selection: selection, liquidGlass: liquidGlass, fullscreen: fullscreen))
    }
}

/// Changes the existing native bar's background without replacing TabView,
/// adding gestures, or changing its selection, controllers or hit targets.
struct MobileTabBarAppearance: UIViewRepresentable {
    let liquidGlass: Bool
    var navigation: MobileTabNavigation? = nil
    var order = MobileNavigationTab.allCases
    var selection = 0
    var fullscreen = false
    var active = true
    // Keep this a value input: changing a property on the same navigation
    // object does not invalidate a UIViewRepresentable's unchanged inputs.
    var compact = false
    var verticalBars = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        // Side tabs float in their own capsule. The column around them is
        // left clear on every tab, so headers, the guide and the Library's
        // artwork and shelves read through to the screen's edge.
        probe.usesNativeAppearance = liquidGlass
        probe.clearsBackground = verticalBars
        let hidden = fullscreen || (!verticalBars && (!liquidGlass || compact))
        if probe.nativeBarShouldBeHidden != hidden {
            // Layout follow-ups must not turn an in-flight scroll animation
            // back into an immediate visibility change.
            probe.animatesNativeVisibility = context.transaction.animation != nil
                && !context.transaction.disablesAnimations && !reduceMotion && active && !fullscreen
        }
        probe.nativeBarShouldBeHidden = hidden
        // A vertical system bar supplies its own side inset. Both custom
        // reservations below are exclusively for horizontal bottom bars.
        probe.keepsNativeBarLayout = !verticalBars && liquidGlass && !fullscreen
        probe.scrollInteractionEnabled = !verticalBars && active && !fullscreen
        probe.navigation = navigation
        navigation?.order = order
        navigation?.currentSelection = selection
        navigation?.showsCustomNavigation = !verticalBars && (!liquidGlass || compact) && !fullscreen
        navigation?.keepsNativeBarLayout = probe.keepsNativeBarLayout
        probe.refresh()
    }

    static func dismantleUIView(_ probe: Probe, coordinator: ()) {
        probe.navigation?.detachScrollObservation()
    }

    final class Probe: UIView {
        var usesNativeAppearance = false
        var clearsBackground = false
        // Presentation visibility; compact glass still participates in layout.
        var nativeBarShouldBeHidden = true
        var keepsNativeBarLayout = false
        var animatesNativeVisibility = false
        var scrollInteractionEnabled = true
        weak var navigation: MobileTabNavigation?
        private weak var bar: UITabBar?
        private var barAlphaObservation: NSKeyValueObservation?
        private var isApplyingVisibility = false
        private let style = MobileTabBarStyle()
        private var visibilityUpdateScheduled = false

        deinit { barAlphaObservation?.invalidate() }

        private func observeBarAlpha(_ bar: UITabBar) {
            barAlphaObservation?.invalidate()
            // On iOS 26/27 Liquid Glass, hitting the bottom of a List/ScrollView
            // can trigger UIKit's scroll-edge pass and reset `tabBar.alpha` back
            // to 1 while our compact Sports circle is shown, overlapping both bars.
            // Re-enforce alpha = 0 whenever UIKit mutates it while hidden.
            barAlphaObservation = bar.observe(\.alpha, options: [.new]) { [weak self, weak bar] _, change in
                guard let newValue = change.newValue, newValue > 0.01 else { return }
                Task { @MainActor [weak self, weak bar] in
                    guard let self, let bar, !self.isApplyingVisibility,
                          self.nativeBarShouldBeHidden, bar.alpha > 0.01 else { return }
                    self.isApplyingVisibility = true
                    bar.layer.removeAllAnimations()
                    bar.alpha = 0
                    bar.isUserInteractionEnabled = false
                    bar.accessibilityElementsHidden = true
                    self.isApplyingVisibility = false
                }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
            // SwiftUI can attach this background before installing TabView's
            // controller. Try once after that initial layout has completed.
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Only discover the controller once. Layout and tab switches do
            // not walk the view hierarchy or recreate the glass material.
            if bar == nil { refresh() }
            requestNativeVisibilityUpdate()
            navigation?.requestWindowMetrics(from: self)
            navigation?.requestContentInsetsUpdate()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            requestNativeVisibilityUpdate()
            navigation?.requestWindowMetrics(from: self)
            navigation?.requestContentInsetsUpdate()
        }

        func refresh() {
            guard let window else { return }
            navigation?.requestWindowMetrics(from: self)
            if bar == nil || navigation?.tabs == nil {
                let tabs = Self.findTabController(in: window.rootViewController)
                navigation?.tabs = tabs
                bar = tabs?.tabBar
            }
            // UIKit can replace its floating tab bar during a visibility
            // transition. Keep styling and visibility on the live instance.
            if let current = navigation?.tabs?.tabBar, current !== bar {
                bar = current
                observeBarAlpha(current)
            } else if let bar, barAlphaObservation == nil {
                observeBarAlpha(bar)
            }
            guard let bar else { return }
            style.apply(to: bar, liquidGlass: usesNativeAppearance, clear: clearsBackground)
            requestNativeVisibilityUpdate()
            navigation?.requestScrollObservationUpdate(enabled: scrollInteractionEnabled)
            navigation?.requestContentInsetsUpdate()
        }

        private func requestNativeVisibilityUpdate() {
            guard !visibilityUpdateScheduled else { return }
            visibilityUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.visibilityUpdateScheduled = false
                guard self.window != nil, let tabs = self.navigation?.tabs else { return }
                // Reconcile after SwiftUI's toolbar/layout pass. In particular,
                // a glass appearance change following the compact animation
                // must not leave the expanded native bar hidden.
                let hidesLayout = self.nativeBarShouldBeHidden && !self.keepsNativeBarLayout
                if #available(iOS 26.0, *), tabs.isTabBarHidden != hidesLayout {
                    tabs.setTabBarHidden(hidesLayout,
                                         animated: self.animatesNativeVisibility && !UIAccessibility.isReduceMotionEnabled)
                }
                // Alpha & subtle leading contraction morph the Liquid Glass pill
                // smoothly into the compact Sports circle without releasing the
                // native safe-area layout reservation.
                let bar = tabs.tabBar
                bar.isUserInteractionEnabled = !self.nativeBarShouldBeHidden
                bar.accessibilityElementsHidden = self.nativeBarShouldBeHidden
                let opacity: CGFloat = self.nativeBarShouldBeHidden ? 0 : 1
                let shouldMorphTransform = self.keepsNativeBarLayout && !UIAccessibility.isReduceMotionEnabled
                let shiftX = -max(36, bar.bounds.width * 0.24)
                let targetTransform: CGAffineTransform = (self.nativeBarShouldBeHidden && shouldMorphTransform)
                    ? CGAffineTransform(translationX: shiftX, y: 0).scaledBy(x: 0.48, y: 1.0)
                    : .identity
                let needsUpdate = abs(bar.alpha - opacity) > 0.001 || bar.transform != targetTransform
                if needsUpdate {
                    // UIView.animate runs its animations block synchronously, so
                    // clear isApplyingVisibility right after the write rather than
                    // waiting for the spring completion (leaving no blind window
                    // for UIKit scroll-edge alpha resets).
                    self.isApplyingVisibility = true
                    if self.animatesNativeVisibility && !UIAccessibility.isReduceMotionEnabled {
                        UIView.animate(
                            withDuration: MobileNavigationStyle.transitionDuration,
                            delay: 0,
                            usingSpringWithDamping: 0.88,
                            initialSpringVelocity: 0.25,
                            options: [.beginFromCurrentState, .allowUserInteraction]
                        ) {
                            bar.alpha = opacity
                            bar.transform = targetTransform
                        }
                    } else {
                        UIView.performWithoutAnimation {
                            bar.layer.removeAllAnimations()
                            bar.alpha = opacity
                            bar.transform = targetTransform
                        }
                    }
                    self.isApplyingVisibility = false
                }
                self.navigation?.requestContentInsetsUpdate()
            }
        }

        private static func findTabController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = findTabController(in: child) { return tabs }
            }
            return nil
        }
    }
}

@MainActor
final class MobileTabBarStyle {
    private weak var bar: UITabBar?
    private var appliedGlass: Bool?
    private var appliedClear: Bool?
    private var nativeAppearance: UITabBarAppearance?
    private var nativeScrollEdgeAppearance: UITabBarAppearance?

    func apply(to bar: UITabBar, liquidGlass: Bool, clear: Bool = false) {
        let enabled = liquidGlass && MobileNavigationStyle.supportsGlass
        guard self.bar !== bar || appliedGlass != enabled || appliedClear != clear else { return }
        if self.bar !== bar {
            // Preserve UIKit's untouched appearance before applying the solid
            // option. Restore it for On so Apple owns all glass and selection
            // rendering, including the floating geometry and native animation.
            nativeAppearance = bar.standardAppearance.copy()
            nativeScrollEdgeAppearance = bar.scrollEdgeAppearance?.copy()
        }
        self.bar = bar
        appliedGlass = enabled
        appliedClear = clear

        if clear {
            // The side column on a wide screen: no slab behind the tabs, so
            // nothing interrupts a header or artwork beside them. The tabs'
            // own capsule and item styling are untouched.
            let appearance = nativeAppearance?.copy() as? UITabBarAppearance ?? UITabBarAppearance()
            appearance.configureWithTransparentBackground()
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
        } else if enabled {
            let appearance = nativeAppearance?.copy() as? UITabBarAppearance ?? UITabBarAppearance()
            Self.applyTabFont(to: appearance)
            bar.standardAppearance = appearance
            if let scrollEdge = nativeScrollEdgeAppearance?.copy() as? UITabBarAppearance {
                Self.applyTabFont(to: scrollEdge)
                bar.scrollEdgeAppearance = scrollEdge
            } else {
                bar.scrollEdgeAppearance = appearance
            }
        } else {
            let appearance = nativeAppearance?.copy() as? UITabBarAppearance ?? UITabBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = UIColor(LineupStyle.background)
            Self.applyTabFont(to: appearance)
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
        }
        let tabFont = roundedUIFont(10, .semibold)
        bar.items?.forEach {
            $0.setTitleTextAttributes([.font: tabFont], for: .normal)
            $0.setTitleTextAttributes([.font: tabFont], for: .selected)
        }
        bar.setNeedsLayout()
    }

    private static func applyTabFont(to appearance: UITabBarAppearance) {
        let tabFont = roundedUIFont(10, .semibold)
        for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            var normal = layout.normal.titleTextAttributes
            normal[.font] = tabFont
            layout.normal.titleTextAttributes = normal
            var selected = layout.selected.titleTextAttributes
            selected[.font] = tabFont
            layout.selected.titleTextAttributes = selected
        }
    }
}

/// The band across the top of a wide, upright screen -- the unfolded Duo --
/// where the clock and battery sit alone in the right-hand corner. Pages that
/// head themselves (Sports, the TV Guide) move their header up into it,
/// clear of that corner, rather than leave it empty above them.
enum MobileTopBand {
    /// Wide and upright, with the tabs along the foot.
    static func isOpen(_ size: CGSize, verticalBars: Bool) -> Bool {
        !verticalBars && size.width >= 560 && size.height > size.width
    }

    /// The right-hand corner kept clear for the clock and battery.
    static func clockCorner(_ width: CGFloat) -> CGFloat {
        max(170, width * 0.24)
    }
}

extension Notification.Name {
    static let lineupReturnToTabHome = Notification.Name("lineup.returnToTabHome")
}
