import XCTest

@MainActor final class SpectrumTests: LabTestCase {
    private var pixel: String { element("Spectrum pixel").label }
    private var channel: String { element("Spectrum channel").label }
    private var plot: XCUIElement { element("Spectrum plot") }

    private func start() {
        launch()
        press("Spectrum")
        reading("41 of 81", "350, 250", 61632, "580 nm")
        XCTAssertTrue(app.staticTexts["RGB8  227  197  0"].exists)
    }

    private func reading(_ band: String, _ position: String, _ code: Int, _ axis: String) {
        let expected = NSPredicate(format: "label == %@", "Channel " + band)
        XCTAssertTrue(app.staticTexts.matching(expected).firstMatch.waitForExistence(timeout: 15), band)
        XCTAssertEqual(pixel, "Pixel (\(position))")
        XCTAssertEqual(element("Spectrum value").label, "UInt16 \(code)")
        XCTAssertEqual(plot.value as? String, "\(axis), \(code) of 65535")
        let normalized = String(format: "%.6f", Double(code) / 65535)
        XCTAssertTrue(app.staticTexts["Normalized " + normalized].exists)
    }

    private func choose(_ name: String) {
        press("Choose sample")
        press(name)
    }

    private func studio(_ band: String? = nil) {
        ready()
        let details = band.map { "Band \($0) | Raw samples in gray" } ??
            "81 channels to 81 spectral samples | D50 to sRGB v4"
        XCTAssertTrue(app.staticTexts[details].waitForExistence(timeout: 12), details)
        XCTAssertTrue(app.buttons["Studio"].firstMatch.isSelected)
        XCTAssertTrue(app.buttons["Source"].firstMatch.isSelected)
    }

    private func endpoint(_ count: Int, first: Bool = false) {
        let slider = app.sliders["Spectral channel"].firstMatch
        reveal(slider)
        slider.adjust(toNormalizedSliderPosition: first ? 0 : 1)
        // An endpoint swipe can land one step short on a narrow slider.
        if channel == "Channel \(first ? 2 : count - 1) of \(count)" {
            step(first ? "Decrement" : "Increment")
        }
        XCTAssertEqual(channel, "Channel \(first ? 1 : count) of \(count)")
    }

    private func step(_ direction: String) {
        let control = element("Spectrum stepper")
        reveal(control)
        let button = control.buttons["Spectrum stepper-" + direction].firstMatch
        if button.exists {
            button.tap()
        } else {
            let side = direction == "Decrement" ? 0.25 : 0.75
            control.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.5)).tap()
        }
    }

    private func openBand(_ name: String, _ band: String, _ position: String, _ code: Int, _ axis: String) {
        choose(name)
        reading(band, position, code, axis)
        press("Open in Studio")
        studio(band)
    }

    func testComposite() {
        start()
        press("Open composite")
        studio()
    }

    func testRef() {
        start()
        openBand("36-band cows", "21 of 36", "350, 250", 62402, "580 nm")
    }

    func testHybrid() {
        start()
        openBand("8-channel icon", "4 of 8", "54, 37", 14470, "Ch 4")
    }

    func testOverprint() {
        start()
        choose("6-channel overprint")
        studio("6 of 6")
    }

    func testShirt() {
        start()
        choose("5-channel shirt")
        studio("5 of 5")
    }

    func testSpectrum() {
        start()
        press("Fine-tune pixel")
        let column = app.steppers["Column 350"].firstMatch
        reveal(column)
        column.buttons.element(boundBy: 1).tap()
        reading("41 of 81", "351, 250", 58558, "580 nm")
        press("Hide pixel controls")
        element("Spectrum composite").coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.595)).tap()
        let selected = pixel
        XCTAssertNotEqual(selected, "Pixel (351, 250)")
        element("Spectrum band").coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.33)).tap()
        let probed = pixel
        XCTAssertNotEqual(probed, selected)
        endpoint(81, first: true)
        endpoint(81)
        step("Decrement")
        XCTAssertEqual(channel, "Channel 80 of 81")
        reveal(plot)
        plot.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
        XCTAssertNotEqual(channel, "Channel 80 of 81")
        XCTAssertEqual(pixel, probed)
        capture("Selected pixel and trace")

        openBand("36-band cows", "21 of 36", "350, 250", 62402, "580 nm")
        press("Spectrum")
        endpoint(36)
        reading("36 of 36", "350, 250", 2932, "730 nm")
        openBand("8-channel icon", "4 of 8", "54, 37", 14470, "Ch 4")
        press("Spectrum")
        endpoint(8)
        reading("8 of 8", "54, 37", 2894, "Ch 8")
        choose("81-band cows")
        reading("41 of 81", "350, 250", 61632, "580 nm")
        press("Open in Studio")
        studio("41 of 81")
        press("Spectrum")
        endpoint(81)
        reading("81 of 81", "350, 250", 4330, "780 nm")
        press("Open in Studio")
        studio("81 of 81")
    }

    func testBands() {
        start()
        press("Open composite")
        studio()
        let toggle = app.switches["Inspect one channel"].firstMatch
        reveal(toggle)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        studio("1 of 81")
        let slider = app.sliders["TIFF channel"].firstMatch
        reveal(slider)
        slider.adjust(toNormalizedSliderPosition: 0.5)
        ready()
        let band = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Band '")).firstMatch
        let middle = Int(band.label.split(separator: " ").dropFirst().first ?? "") ?? -1
        // XCTest drags by screen coordinates. Use discrete steps to verify the exact midpoint.
        guard (37...45).contains(middle) else { return XCTFail(band.label) }
        for current in stride(from: middle, to: 41, by: middle < 41 ? 1 : -1) {
            studio("\(current) of 81")
            let stepper = app.steppers["Channel \(current) of 81"].firstMatch
            stepper.buttons.element(boundBy: current < 41 ? 1 : 0).tap()
        }
        studio("41 of 81")
        slider.adjust(toNormalizedSliderPosition: 1)
        ready()
        if band.label.hasPrefix("Band 80 ") {
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        }
        studio("81 of 81")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        studio()
        XCTAssertFalse(slider.exists)
    }

    func testPlot() {
        start()
        reveal(plot)
        let left = plot.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.45))
        left.tap()
        let tapped = channel
        XCTAssertNotEqual(tapped, "Channel 41 of 81")
        left.press(forDuration: 0.12, thenDragTo: plot.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.45)))
        let dragged = channel
        XCTAssertNotEqual(dragged, tapped)
        let bottom = plot.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.77))
        bottom.press(forDuration: 0.1, thenDragTo: plot.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.18)))
        XCTAssertEqual(channel, dragged)
    }
}
