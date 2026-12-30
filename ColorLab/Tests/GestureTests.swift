import XCTest

@MainActor final class GestureTests: LabTestCase {
    private var comparison: XCUIElement { element("Source and edited comparison") }

    private func mark(_ step: String) {
        print("STEP", Date().timeIntervalSince1970, step)
        fflush(nil)
    }

    private func tap(_ label: String) {
        let action = element(label)
        ready(action)
        mark(label)
        action.tap()
    }

    private func adjust(_ values: [CGFloat]) {
        let slider = app.sliders["Exposure"].firstMatch
        reveal(slider, fullyVisible: true)
        for value in values {
            let before = slider.value as? String
            mark("slider \(value)")
            slider.adjust(toNormalizedSliderPosition: value)
            ready()
            XCTAssertNotEqual(slider.value as? String, before)
        }
    }

    private func sheet(_ label: String, action: String) {
        tap("Share")
        tap(label)
        let option = element(action)
        if !option.waitForExistence(timeout: 4), element("View More").exists {
            tap("View More")
        }
        XCTAssertTrue(option.waitForExistence(timeout: 10), action)
        mark(label + " dismiss")
        if app.buttons["Close"].firstMatch.exists {
            press("Close")
        } else {
            // Outside both the compact bottom sheet and the iPad toolbar popover.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.18)).tap()
        }
        XCTAssertTrue(option.waitForNonExistence(timeout: 10))
        ready()
    }

    func testGestures() {
        launch()
        ready()
        mark("PROFILE BEGIN")
        for _ in 0..<2 {
            tap("Appearance and project links")
            tap("System")
        }
        ready(comparison)
        let original = comparison.value as? String
        mark("Compare drag")
        let left = comparison.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.51))
        let right = comparison.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.52))
        left.press(forDuration: 0.1, thenDragTo: right)
        XCTAssertNotEqual(comparison.value as? String, original)
        adjust([0.8, 0.2, 0.5])
        for name in ["Delta", "Edit", "Compare"] {
            tap(name)
            ready()
            XCTAssertTrue(app.buttons[name].firstMatch.isSelected)
        }
        sheet("Adjustment ICC link", action: "Save to Files")
        sheet("Edited PNG", action: "Copy")
        tap("Appearance and project links")
        tap("XNU Image Tools")
        // iOS may suspend the app before XCTest observes the browser handoff.
        if !app.wait(for: .runningBackground, timeout: 5) {
            XCTAssertTrue(app.wait(for: .runningBackgroundSuspended, timeout: 5))
        }
        app.activate()
        ready()
        mark("PROFILE END")
    }

    func testLarge() {
        launch()
        ready()
        mark("PROFILE BEGIN")
        ready(comparison)
        let original = comparison.value as? String
        XCTAssertEqual(original, "50 percent source")
        let start = comparison.coordinate(withNormalizedOffset: CGVector(dx: 0.31, dy: 0.8))
        let end = comparison.coordinate(withNormalizedOffset: CGVector(dx: 0.31, dy: 0.16))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertEqual(comparison.value as? String, original)
        for name in ["1920", "TIFF", "Float32", "65"] {
            let control = app.buttons[name].firstMatch
            reveal(control)
            tap(name)
            ready()
            XCTAssertTrue(control.isSelected, name)
        }
        adjust([0.72, 0.3, 0.5])
        mark("PROFILE END")
    }
}
