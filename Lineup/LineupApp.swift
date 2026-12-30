import SwiftUI
import UIKit

@main
struct LineupApp: App {
    #if os(iOS)
    /// Only for which ways the screen may turn; see `MobileScreenLock`.
    @UIApplicationDelegateAdaptor(LineupAppDelegate.self) private var appDelegate
    #endif
    @State private var library = SportsLibrary()
    @State private var media = MediaLibrary()
    #if os(iOS)
    @State private var audiobookPlayer = MobileAudiobookPlayer.shared
    @State private var siloDownloads = MobileSiloDownloadManager.shared
    #endif
    @StateObject private var cloud = CloudSettingsSync.shared
    @StateObject private var reminders = GameReminders.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LineupFontChoice.storageKey) private var fontChoiceRaw = LineupFontChoice.sfRounded.rawValue

    init() {
        LineupFonts.registerBundledFonts()
        forgetThemeChoice()
        LineupRetiredChristmasTheme.putBack()
        // Subtitle files a run that ended mid-title left behind.
        let launched = Date()
        Task.detached(priority: .utility) { OnlineSubtitleFiles.removeLeftovers(before: launched) }
        #if os(tvOS)
        applyLineupTabBarTheme()
        PlaybackJournal.shared.appLaunched()
        #else
        // Apple's daily report on how the app ran, for Diagnostics.
        MobileDeviceReports.shared.start()
        Self.applyUIKitFontAppearance()
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func applyUIKitFontAppearance() {
        let navTitle = roundedUIFont(17, .heavy)
        let navLargeTitle = roundedUIFont(34, .heavy)
        let tabFont = roundedUIFont(10, .semibold)

        UINavigationBar.appearance().titleTextAttributes = [.font: navTitle]
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: navLargeTitle]
        UITabBarItem.appearance().setTitleTextAttributes([.font: tabFont], for: .normal)
        UITabBarItem.appearance().setTitleTextAttributes([.font: tabFont], for: .selected)
        UISearchTextField.appearance().font = roundedUIFont(17, .regular)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: roundedUIFont(13, .semibold)], for: .normal)
        UIBarButtonItem.appearance().setTitleTextAttributes([.font: roundedUIFont(17, .semibold)], for: .normal)

        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithOpaqueBackground()
        navigationAppearance.backgroundColor = UIColor(LineupStyle.background)
        navigationAppearance.titleTextAttributes = [.font: navTitle, .foregroundColor: UIColor.white]
        navigationAppearance.largeTitleTextAttributes = [.font: navLargeTitle, .foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navigationAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navigationAppearance
        UINavigationBar.appearance().compactAppearance = navigationAppearance

        // Push the new font live to any UINavigationBar and UITabBar already on screen
        // (including Apple's Liquid Glass native tab bar) so switching fonts in Settings
        // updates chrome immediately without restarting the app.
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows {
            updateLiveChromeFonts(in: window, navAppearance: navigationAppearance, tabFont: tabFont)
        }
    }

    @MainActor
    private static func updateLiveChromeFonts(in view: UIView, navAppearance: UINavigationBarAppearance, tabFont: UIFont) {
        if let navBar = view as? UINavigationBar {
            navBar.standardAppearance = navAppearance
            navBar.scrollEdgeAppearance = navAppearance
            navBar.compactAppearance = navAppearance
            navBar.setNeedsLayout()
        } else if let tabBar = view as? UITabBar {
            if let items = tabBar.items {
                for item in items {
                    item.setTitleTextAttributes([.font: tabFont], for: .normal)
                    item.setTitleTextAttributes([.font: tabFont], for: .selected)
                }
            }
            let appearance = tabBar.standardAppearance.copy()
            for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
                var normal = layout.normal.titleTextAttributes
                normal[.font] = tabFont
                layout.normal.titleTextAttributes = normal
                var selected = layout.selected.titleTextAttributes
                selected[.font] = tabFont
                layout.selected.titleTextAttributes = selected
            }
            tabBar.standardAppearance = appearance
            tabBar.scrollEdgeAppearance = appearance
            tabBar.setNeedsLayout()
        }
        for subview in view.subviews {
            updateLiveChromeFonts(in: subview, navAppearance: navAppearance, tabFont: tabFont)
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            #if os(tvOS)
            TVRemoteFocusRoot {
                rootContent
            }
            .ignoresSafeArea()
            #else
            rootContent
            #endif
        }
    }

    private var rootContent: some View {
        let activeFontChoice = LineupFontChoice(rawValue: fontChoiceRaw) ?? .sfRounded
        return RootView()
            .environment(library)
                .environment(media)
                #if os(iOS)
                .environment(audiobookPlayer)
                .environment(siloDownloads)
                #endif
                .environmentObject(reminders)
                .environmentObject(cloud)
                .environmentObject(library.refreshProgress)
                // The app's active face for everything that never asked for a font of its own
                // -- form rows, field text, a progress view's label.
                .environment(\.font, activeFontChoice.font(style: .body, weight: nil, digits: false))
                .fontDesign(activeFontChoice.fontDesign)
                #if os(iOS)
                .onChange(of: fontChoiceRaw) { _, _ in
                    Self.applyUIKitFontAppearance()
                }
                #endif
                .preferredColorScheme(.dark)
                // Settings sync as the app comes to the front and after every
                // change made here. While it stays open, a look every ten
                // minutes picks up a change made on another device.
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await cloud.sync()
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(600)) } catch { return }
                        await cloud.sync()
                    }
                }
                // What was watched on another device, through the media
                // server: as the app comes to the front, then every five
                // minutes while it stays there.
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    if ExternalPlaybackTracker.shared.hasPendingSession {
                        await ExternalPlaybackTracker.shared.handleReturn(media: media)
                    } else {
                        await media.refreshServerProgress()
                    }
                    #if os(iOS)
                    await siloDownloads.reconcileAllServers(media: media)
                    #endif
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(300)) } catch { return }
                        await media.refreshServerProgress()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: CloudSettingsSync.imported)) { _ in
                    Task {
                        await library.restoreCloudSettings()
                        await media.restoreCloudSettings()
                        reminders.restore()
                    }
                }
                .onChange(of: library.gamesRevision, initial: true) {
                    reminders.updateGames(library.gamesByLeague.values.flatMap { $0 }, followedTeams: library.followedTeams)
                }
                .onChange(of: library.followedTeams) {
                    reminders.updateFollowedTeams(library.followedTeams)
                }
                .task { await media.prepareProviderVOD() }
                #if os(tvOS)
                // "It stopped and went back to the menu" is often the screen
                // saver, Home or the television sleeping rather than the
                // player, so the playback log says when the app left the
                // front and came back.
                .onChange(of: scenePhase) { _, phase in
                    PlaybackJournal.shared.appInFront(phase != .background)
                    switch phase {
                    case .active: PlaybackJournal.shared.note("App back in front")
                    case .inactive: PlaybackJournal.shared.note("App covered: the screen saver, or the TV's own menus")
                    case .background: PlaybackJournal.shared.note("App sent to the background: Home, or the TV went to sleep")
                    @unknown default: break
                    }
                }
                #endif
    }
}

/// Lineup has one look now, and no theme to choose. The choice a device
/// made when there were several is forgotten rather than left behind.
private func forgetThemeChoice() {
    UserDefaults.standard.removeObject(forKey: "lineup.appearance.theme")
}

#if os(tvOS)
func applyLineupTabBarTheme() {
    // Navigation is app chrome, not part of a content theme. Keeping it white
    // prevents an old palette from lingering in the long-lived tab bar and
    // lets the filled symbol carry selection without another accent competing.
    let selectedColor = UIColor.white
    let normalColor = UIColor.white.withAlphaComponent(0.62)
    let bars = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .flatMap { window in allTabBars(in: window) }
    // The tab bar is UIKit, so it keeps the system font unless it is handed
    // another one -- and it is the one piece of chrome on screen, so a guessed
    // point size would be the most visible mistake in the app. The size is
    // read off a label tvOS has already laid out and only the family is
    // changed; with no bar on screen yet, nothing is set and the labels are
    // restyled on the pass that follows the first layout.
    let titleFont = tabBarTitleFont(in: bars)
    let appearance = UITabBarAppearance()
    appearance.configureWithOpaqueBackground()
    appearance.backgroundColor = UIColor(LineupStyle.background)
    #if os(tvOS)
    // No plate behind the tab the remote is on, and none behind the chosen
    // one: as everywhere in the app, what is focused rises -- a little
    // larger, a shadow under it -- rather than having something drawn round
    // it. The chosen tab is the bright one.
    appearance.selectionIndicatorTintColor = .clear
    appearance.selectionIndicatorImage = UIImage()
    let lift = NSShadow()
    lift.shadowColor = UIColor.black.withAlphaComponent(0.55)
    lift.shadowOffset = CGSize(width: 0, height: 4)
    lift.shadowBlurRadius = 10
    #else
    appearance.selectionIndicatorTintColor = UIColor.white.withAlphaComponent(0.12)
    #endif
    for item in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
        for (state, color) in [(item.normal, normalColor), (item.disabled, normalColor.withAlphaComponent(0.45)),
                               (item.selected, selectedColor), (item.focused, selectedColor)] {
            state.iconColor = color
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let titleFont { attributes[.font] = titleFont }
            #if os(tvOS)
            if state === item.focused {
                if let titleFont { attributes[.font] = titleFont.withSize(titleFont.pointSize * 1.12) }
                attributes[.shadow] = lift
            }
            #endif
            state.titleTextAttributes = attributes
        }
    }
    UITabBar.appearance().standardAppearance = appearance
    UITabBar.appearance().scrollEdgeAppearance = appearance
    UITabBar.appearance().unselectedItemTintColor = normalColor
    // The appearance proxy above only reaches bars built after this point, and
    // the tab bar is the one piece of chrome that outlives a theme switch --
    // it sits above the part of the tree that is rebuilt, so nothing else is
    // going to repaint it. Assigning an appearance to a bar already on screen
    // does not redraw it either; it is picked up at the next layout pass, so
    // one is asked for here rather than waiting for something else to cause
    // it. Without this the bar keeps the old palette until the view is
    // disturbed for an unrelated reason.
    bars.forEach { bar in
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.unselectedItemTintColor = normalColor
        if let titleFont {
            for label in tabBarLabels(in: bar) {
                label.font = titleFont.withSize(label.font.pointSize)
            }
        }
        bar.setNeedsLayout()
        bar.layoutIfNeeded()
    }
}

private func allTabBars(in view: UIView) -> [UITabBar] {
    (view as? UITabBar).map { [$0] } ?? view.subviews.flatMap { allTabBars(in: $0) }
}

private func tabBarLabels(in view: UIView) -> [UILabel] {
    (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { tabBarLabels(in: $0) }
}

/// The app's rounded face at whatever size tvOS is drawing tab titles at, or nothing when there
/// is no bar on screen to measure -- in which case the system font stays, which
/// is the right answer over a wrong size.
private func tabBarTitleFont(in bars: [UITabBar]) -> UIFont? {
    let sizes = bars.flatMap { tabBarLabels(in: $0) }.map(\.font.pointSize)
    guard let size = sizes.max() else { return nil }
    let base = UIFont.systemFont(ofSize: size, weight: .semibold)
    return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
}
#endif

/// The app's active face, for the places UIKit draws text itself.
func roundedUIFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    LineupFontChoice.current.uiFont(size: size, weight: weight)
}
