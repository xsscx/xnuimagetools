#if targetEnvironment(simulator)
import XCTest

@MainActor final class PhotosTests: LabTestCase {
    private func start(format: String = "PNG", depth: String? = nil) {
        app.resetAuthorizationStatus(for: .photos)
        launch()
        ready()
        if format != "PNG" { select(format) }
        if let depth { select(depth) }
        select("Delta")
    }

    private func select(_ label: String) {
        let button = app.buttons[label].firstMatch
        reveal(button)
        button.tap()
        ready()
        XCTAssertTrue(button.isSelected, label)
    }

    private func requestSave(_ title: String, menu: Bool) {
        ready()
        let label = "Save \(title) to Photos"
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", label))
        if menu {
            press("Share")
        } else {
            reveal(buttons.firstMatch)
        }
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5), label)
        guard let save = buttons.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            return XCTFail("No visible \(label) action")
        }
        XCTAssertTrue(save.isEnabled)
        save.tap()
    }

    private func answerPermission(allow: Bool) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 5) else {
            if !allow { XCTFail("Expected an add-only Photos permission request") }
            return
        }
        let predicate = NSPredicate(format: allow ? "label BEGINSWITH 'Allow'" : "label CONTAINS 't Allow'")
        let choice = alert.buttons.matching(predicate).firstMatch
        XCTAssertTrue(choice.exists)
        choice.tap()
    }

    private func save(_ title: String, format: String, menu: Bool = true, first: Bool = true) {
        requestSave(title, menu: menu)
        if first { answerPermission(allow: true) }
        XCTAssertTrue(app.staticTexts["Saved to Photos"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["\(title) \(format) at 960 x 640 pixels."].firstMatch.exists)
        capture("\(title) \(format) saved via \(menu ? "Share" : "Export")")
        press("OK")
    }

    func testLab() {
        start()
        save("Delta 12x", format: "PNG")
    }

    func testLabDenied() {
        start()
        requestSave("Delta 12x", menu: true)
        answerPermission(allow: false)
        XCTAssertTrue(app.staticTexts["Photos access required"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Open Settings"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Saved to Photos"].firstMatch.exists)
        capture("Photos permission denied")
        press("Cancel")
    }

    func testLabFloat() {
        start(format: "TIFF", depth: "Float32")
        save("Delta 12x", format: "TIFF")
    }

    func testLab16() {
        start(format: "TIFF", depth: "16-bit")
        save("Delta 12x", format: "TIFF")
    }

    func testLabJPEG() {
        start(format: "JPEG")
        save("Delta 12x", format: "JPEG")
    }

    func testDelta() {
        start(format: "TIFF", depth: "Float32")
        save("Delta 12x", format: "TIFF")
        press("All previews")
        ready()
        XCTAssertTrue(app.buttons["Single preview"].firstMatch.exists)
        select("Delta")
        save("Delta 12x", format: "TIFF", menu: false, first: false)
        for (panel, title) in [("Edit", "Edited"), ("Source", "Source"), ("ICC", "ICC")] {
            select(panel)
            save(title, format: "TIFF", first: false)
        }
    }
}
#endif
