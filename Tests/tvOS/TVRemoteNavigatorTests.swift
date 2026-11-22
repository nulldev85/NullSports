#if os(tvOS)
import UIKit
import XCTest
@testable import Lineup

@MainActor
final class TVRemoteNavigatorTests: XCTestCase {
    private final class TestFocusHostController: UIViewController, TVRemoteFocusHost {
        weak var pendingRemoteFocusTarget: (any UIFocusEnvironment)?

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            if let target = pendingRemoteFocusTarget {
                return [target]
            }
            return super.preferredFocusEnvironments
        }
    }

    func testDirectionalFocusAndActivationWorkOnRealUIFocusSystem() throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else {
            throw XCTSkip("No UIWindowScene available in test host")
        }

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let host = TestFocusHostController()
        let topLeft = UIButton(type: .system)
        let topRight = UIButton(type: .system)
        let bottomLeft = UIButton(type: .system)
        let bottomRight = UIButton(type: .system)

        topLeft.frame = CGRect(x: 120, y: 120, width: 260, height: 120)
        topRight.frame = CGRect(x: 520, y: 120, width: 260, height: 120)
        bottomLeft.frame = CGRect(x: 120, y: 360, width: 260, height: 120)
        bottomRight.frame = CGRect(x: 520, y: 360, width: 260, height: 120)

        var activated = ""
        topLeft.addAction(UIAction { _ in activated = "topLeft" }, for: .primaryActionTriggered)
        topRight.addAction(UIAction { _ in activated = "topRight" }, for: .primaryActionTriggered)
        bottomLeft.addAction(UIAction { _ in activated = "bottomLeft" }, for: .primaryActionTriggered)
        bottomRight.addAction(UIAction { _ in activated = "bottomRight" }, for: .primaryActionTriggered)

        for button in [topLeft, topRight, bottomLeft, bottomRight] {
            host.view.addSubview(button)
        }

        host.pendingRemoteFocusTarget = topLeft
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let focusSystem = try XCTUnwrap(UIFocusSystem(for: window))
        focusSystem.requestFocusUpdate(to: host)
        focusSystem.updateFocusIfNeeded()
        host.pendingRemoteFocusTarget = nil

        XCTAssertEqual(focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }, ObjectIdentifier(topLeft))

        // Move Right -> topRight
        XCTAssertTrue(TVRemoteNavigator.moveFocus(.right, in: window))
        XCTAssertEqual(focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }, ObjectIdentifier(topRight))

        // Move Down -> bottomRight
        XCTAssertTrue(TVRemoteNavigator.moveFocus(.down, in: window))
        XCTAssertEqual(focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }, ObjectIdentifier(bottomRight))

        // Activate bottomRight
        XCTAssertTrue(TVRemoteNavigator.activateFocusedItem(in: window, registeredSelect: { false }))
        XCTAssertEqual(activated, "bottomRight")

        // Move Left -> bottomLeft
        XCTAssertTrue(TVRemoteNavigator.moveFocus(.left, in: window))
        XCTAssertEqual(focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }, ObjectIdentifier(bottomLeft))

        // Move Up -> topLeft
        XCTAssertTrue(TVRemoteNavigator.moveFocus(.up, in: window))
        XCTAssertEqual(focusSystem.focusedItem.map { ObjectIdentifier($0 as AnyObject) }, ObjectIdentifier(topLeft))

        window.isHidden = true
    }
}
#endif
