import XCTest

@MainActor
class LabTestCase: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func launch(_ arguments: [String] = []) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }

    func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: label).firstMatch
    }

    func ready(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let enabled = NSPredicate(format: "exists == true AND enabled == true")
        let state = XCTNSPredicateExpectation(predicate: enabled, object: control)
        if !control.exists || !control.isEnabled {
            XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 25), .completed,
                           "Not ready: \(control)", file: file, line: line)
        }
    }

    func ready() {
        ready(app.buttons["Share"].firstMatch)
    }

    func press(_ label: String) {
        let button = app.buttons[label].firstMatch
        ready(button)
        button.tap()
    }

    // Drag near the scroll view edge to avoid moving a slider.
    func reveal(_ control: XCUIElement, fullyVisible: Bool = false) {
        ready(control)
        // A clipped slider can be hittable while its thumb is behind the pinned preview.
        let viewport = app.scrollViews.firstMatch
        let region = viewport.exists ? viewport : app
        func reachable() -> Bool {
            control.isHittable && (!fullyVisible || region.frame.contains(control.frame))
        }
        for _ in 0..<7 {
            if reachable() { return }
            let below = control.frame.midY > region.frame.midY
            let start = region.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: below ? 0.78 : 0.35))
            let end = region.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: below ? 0.35 : 0.78))
            start.press(forDuration: 0.08, thenDragTo: end)
        }
        XCTAssertTrue(reachable(), "Cannot reach \(control)")
    }

    func capture(_ name: String) {
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = name
        snapshot.lifetime = .keepAlways
        add(snapshot)
    }
}
