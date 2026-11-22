#if os(tvOS)
import UIKit

/// Public-API tvOS focus & navigation engine driven by commands from the iPhone remote.
/// Uses `UIFocusSystem`, `UIFocusItemContainer`, `UIScrollView`, and `UINavigationController`
/// directly so directional movement, selection, hold-menu, and back work across SwiftUI & UIKit.
@MainActor
enum TVRemoteNavigator {
    private struct DiscoveredItem {
        let item: any UIFocusItem
        let rect: CGRect
    }

    static func moveFocus(_ direction: TVRemoteNavAction) {
        guard let window = activeKeyWindow(),
              let focusSystem = UIFocusSystem(for: window),
              let rootVC = window.rootViewController else { return }

        let topVC = topmostViewController(from: rootVC)
        let currentItem = focusSystem.focusedItem
        let currentRect = currentItem.flatMap { windowRect(of: $0, in: window) }

        if moveWithinVisibleTree(
            rootView: topVC.view,
            window: window,
            focusSystem: focusSystem,
            currentItem: currentItem,
            currentRect: currentRect,
            direction: direction
        ) {
            return
        }

        // No candidate was materialized yet in this direction — nudge any enclosing
        // scroll view in that direction so lazy SwiftUI rows/shelves load, then focus.
        if let scrollView = enclosingScrollView(for: currentItem, in: topVC.view, direction: direction) {
            nudge(scrollView, direction: direction)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(160))
                let updatedCurrent = focusSystem.focusedItem
                let updatedRect = updatedCurrent.flatMap { windowRect(of: $0, in: window) }
                _ = moveWithinVisibleTree(
                    rootView: topVC.view,
                    window: window,
                    focusSystem: focusSystem,
                    currentItem: updatedCurrent,
                    currentRect: updatedRect,
                    direction: direction
                )
            }
        }
    }

    static func activateFocusedItem(registeredSelect: () -> Bool) {
        if registeredSelect() { return }

        guard let window = activeKeyWindow(),
              let focusSystem = UIFocusSystem(for: window),
              let current = focusSystem.focusedItem else { return }

        if let control = current as? UIControl, control.isEnabled {
            control.sendActions(for: .primaryActionTriggered)
            return
        }
        if let textField = current as? UITextField {
            textField.becomeFirstResponder()
            return
        }
        if let searchBar = current as? UISearchBar {
            searchBar.becomeFirstResponder()
            return
        }
        if let view = current as? UIView {
            if view.accessibilityActivate() { return }
            if let control = firstControl(in: view), control.isEnabled {
                control.sendActions(for: .primaryActionTriggered)
                return
            }
        }
        if let object = current as? NSObject {
            _ = object.accessibilityActivate()
        }
    }

    static func performBack(onBackToTabs: (() -> Void)?) {
        guard let window = activeKeyWindow(),
              let rootVC = window.rootViewController else {
            onBackToTabs?()
            return
        }

        let topVC = topmostViewController(from: rootVC)

        // 1. Dismiss any modal / fullScreenCover / choice sheet first.
        if topVC !== rootVC {
            topVC.dismiss(animated: true)
            return
        }

        // 2. Pop the active navigation stack if a pushed detail/browse screen is open.
        if let nav = activeNavigationController(in: rootVC), nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
            return
        }

        // 3. Otherwise jump focus up to the top tab bar (matching .tvBackToTabs()).
        onBackToTabs?()
    }

    // MARK: - Focus Tree Discovery

    private static func moveWithinVisibleTree(
        rootView: UIView,
        window: UIWindow,
        focusSystem: UIFocusSystem,
        currentItem: (any UIFocusItem)?,
        currentRect: CGRect?,
        direction: TVRemoteNavAction
    ) -> Bool {
        let candidates = discoverFocusableItems(in: rootView, window: window, excluding: currentItem)
        let boxes = candidates.enumerated().map { TVRemoteFocusBox(id: $0.offset, rect: $0.element.rect) }
        guard let bestIndex = TVRemoteFocusGeometry.bestCandidate(
            from: currentRect,
            direction: direction,
            in: boxes
        ) else {
            return false
        }

        let target = candidates[bestIndex]

        // Ensure target is scrolled into view if it lives inside a UIScrollView
        if let view = target.item as? UIView, let scrollView = nearestScrollView(containing: view) {
            let localRect = scrollView.convert(target.rect, from: window)
            if !scrollView.bounds.contains(localRect) {
                scrollView.scrollRectToVisible(localRect.insetBy(dx: -40, dy: -40), animated: true)
            }
        }

        focusSystem.requestFocusUpdate(to: target.item)
        focusSystem.updateFocusIfNeeded()
        let afterID = focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }
        let beforeID = currentItem.map { ObjectIdentifier($0 as AnyObject) }
        return afterID != beforeID
    }

    private static func discoverFocusableItems(
        in rootView: UIView,
        window: UIWindow,
        excluding currentItem: (any UIFocusItem)?
    ) -> [DiscoveredItem] {
        var results: [DiscoveredItem] = []
        var visitedItems = Set<ObjectIdentifier>()
        var visitedContainers = Set<ObjectIdentifier>()
        let currentID = currentItem.map { ObjectIdentifier($0 as AnyObject) }
        let expandedWindow = window.bounds.insetBy(dx: -500, dy: -500)

        func record(_ item: any UIFocusItem, rect: CGRect) {
            let oid = ObjectIdentifier(item as AnyObject)
            guard oid != currentID, visitedItems.insert(oid).inserted else { return }
            guard item.canBecomeFocused else { return }
            guard rect.width >= 2, rect.height >= 2, rect.intersects(expandedWindow) else { return }
            results.append(DiscoveredItem(item: item, rect: rect))
        }

        func inspectContainer(of environment: any UIFocusEnvironment) {
            let envOID = ObjectIdentifier(environment as AnyObject)
            guard visitedContainers.insert(envOID).inserted else { return }
            guard let container = environment.focusItemContainer else { return }
            let space = container.coordinateSpace
            let searchRect = window.coordinateSpace.convert(expandedWindow, to: space)
            guard searchRect.width.isFinite, searchRect.height.isFinite, !searchRect.isNull else { return }
            for item in container.focusItems(in: searchRect) {
                if let view = item as? UIView {
                    guard !view.isHidden, view.alpha > 0.01 else { continue }
                }
                let frame = item.frame
                guard frame.width >= 2, frame.height >= 2 else { continue }
                let winRect = space.convert(frame, to: window.coordinateSpace)
                record(item, rect: winRect)
                if item.focusItemContainer != nil {
                    inspectContainer(of: item)
                }
            }
        }

        func walk(view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if view.canBecomeFocused {
                let winRect = view.convert(view.bounds, to: window)
                record(view, rect: winRect)
            }
            inspectContainer(of: view)
            for subview in view.subviews {
                walk(view: subview)
            }
        }

        walk(view: rootView)
        return results
    }

    private static func windowRect(of item: any UIFocusItem, in window: UIWindow) -> CGRect? {
        if let view = item as? UIView {
            guard view.window === window else { return nil }
            return view.convert(view.bounds, to: window)
        }
        if let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace {
            return space.convert(item.frame, to: window.coordinateSpace)
        }
        return nil
    }

    // MARK: - Scroll & Controller Helpers

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
    }

    private static func topmostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    private static func activeNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController, nav.view.window != nil, !nav.view.isHidden, nav.view.alpha > 0.01 {
            if nav.viewControllers.count > 1 { return nav }
        }
        for child in controller.children.reversed() {
            guard !child.view.isHidden, child.view.alpha > 0.01 else { continue }
            if let found = activeNavigationController(in: child) {
                return found
            }
        }
        return nil
    }

    private static func firstControl(in view: UIView) -> UIControl? {
        if let control = view as? UIControl { return control }
        for subview in view.subviews where !subview.isHidden && subview.alpha > 0.01 {
            if let found = firstControl(in: subview) { return found }
        }
        return nil
    }

    private static func nearestScrollView(containing view: UIView) -> UIScrollView? {
        var current = view.superview
        while let candidate = current {
            if let scroll = candidate as? UIScrollView { return scroll }
            current = candidate.superview
        }
        return nil
    }

    private static func enclosingScrollView(
        for item: (any UIFocusItem)?,
        in rootView: UIView,
        direction: TVRemoteNavAction
    ) -> UIScrollView? {
        if let view = item as? UIView {
            var current = view.superview
            while let candidate = current {
                if let scroll = candidate as? UIScrollView, canScroll(scroll, direction: direction) {
                    return scroll
                }
                current = candidate.superview
            }
        }
        return findScrollableView(in: rootView, direction: direction)
    }

    private static func findScrollableView(in view: UIView, direction: TVRemoteNavAction) -> UIScrollView? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if let scroll = view as? UIScrollView, canScroll(scroll, direction: direction) {
            return scroll
        }
        for subview in view.subviews {
            if let found = findScrollableView(in: subview, direction: direction) {
                return found
            }
        }
        return nil
    }

    private static func canScroll(_ scroll: UIScrollView, direction: TVRemoteNavAction) -> Bool {
        let inset = scroll.adjustedContentInset
        let minX = -inset.left
        let maxX = max(minX, scroll.contentSize.width - scroll.bounds.width + inset.right)
        let minY = -inset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)

        switch direction {
        case .up: return scroll.contentOffset.y > minY + 4
        case .down: return scroll.contentOffset.y < maxY - 4
        case .left: return scroll.contentOffset.x > minX + 4
        case .right: return scroll.contentOffset.x < maxX - 4
        default: return false
        }
    }

    private static func nudge(_ scroll: UIScrollView, direction: TVRemoteNavAction) {
        let inset = scroll.adjustedContentInset
        let minX = -inset.left
        let maxX = max(minX, scroll.contentSize.width - scroll.bounds.width + inset.right)
        let minY = -inset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)

        var offset = scroll.contentOffset
        switch direction {
        case .up:
            offset.y = max(minY, offset.y - max(180, scroll.bounds.height * 0.42))
        case .down:
            offset.y = min(maxY, offset.y + max(180, scroll.bounds.height * 0.42))
        case .left:
            offset.x = max(minX, offset.x - max(220, scroll.bounds.width * 0.42))
        case .right:
            offset.x = min(maxX, offset.x + max(220, scroll.bounds.width * 0.42))
        default:
            return
        }
        scroll.setContentOffset(offset, animated: true)
    }
}
#endif
