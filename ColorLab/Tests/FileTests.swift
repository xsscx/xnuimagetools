import XCTest

@MainActor final class FileTests: LabTestCase {
    private let receiver = XCUIApplication(bundleIdentifier: "cx.srd.xnucolorlab.receiver")

    private static let folderName = "Lab-" + String(UUID().uuidString.prefix(8))
    private static var staged = false

    private func openReceiver(samples: Bool = false) {
        if samples && Self.staged { return }
        receiver.launchEnvironment = samples ? ["LAB_SAMPLES": Self.folderName] : [:]
        receiver.launch()
        XCTAssertTrue(receiver.staticTexts["Ready"].firstMatch.waitForExistence(timeout: 40))
        if samples {
            #if targetEnvironment(simulator)
            // Simulator Files can list the helper's container without opening it.
            receiver.buttons["Export samples"].firstMatch.tap()
            let save = receiver.buttons["Save"].firstMatch
            ready(save)
            save.tap()
            XCTAssertTrue(save.waitForNonExistence(timeout: 20))
            #endif
            Self.staged = true
        }
    }

    private func paste(_ label: String) -> String {
        ready()
        press("Share")
        press(label)
        openReceiver()
        let button = receiver.buttons["Paste"].firstMatch
        ready(button)
        button.tap()
        let result = receiver.staticTexts["Result"].firstMatch
        let checksum = NSPredicate(format: "label MATCHES '[0-9a-f]{64}'")
        let updated = XCTNSPredicateExpectation(predicate: checksum, object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 12), .completed, result.label)
        let value = result.label
        receiver.terminate()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let share = app.buttons["Share"].firstMatch
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: share)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed)
        return value
    }

    func testPaste() {
        launch()
        let profile = paste("Copy adjustment ICC")
        XCTAssertEqual(paste("Copy render report"), profile)
    }

    private func row(_ title: String) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func enterLocalFolder() {
        let marker = app.cells[Self.folderName + ", txt"].firstMatch
        let folder = row(Self.folderName)
        let local = row("On My iP")
        let browse = element("Browse")
        let search = app.searchFields.firstMatch
        for _ in 0..<10 {
            if marker.waitForExistence(timeout: 1) { return }
            if folder.exists && folder.isHittable {
                folder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                continue
            }
            #if !targetEnvironment(simulator)
            let receiverFolder = row("LabReceiver")
            if receiverFolder.exists && receiverFolder.isHittable {
                receiverFolder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                continue
            }
            #endif
            if local.exists && local.isHittable {
                local.tap()
            } else if app.frame.width < 600 && search.exists {
                // Compact Files sheets can start several levels inside Downloads.
                let origin = app.coordinate(withNormalizedOffset: .zero)
                origin.withOffset(CGVector(dx: 40, dy: search.frame.minY - 30)).tap()
            } else if browse.exists && browse.isHittable {
                browse.tap()
            }
        }
        XCTAssertTrue(marker.waitForExistence(timeout: 3), "Cannot find " + Self.folderName)
    }

    private func pick(_ filename: String) {
        // Files puts the extension in the cell identifier and dates and sizes in the label.
        // A previous .tiff export can have the same visible stem as the .tif input.
        let name = filename as NSString
        let file = app.cells["\(name.deletingPathExtension), \(name.pathExtension)"].firstMatch
        enterLocalFolder()
        guard file.waitForExistence(timeout: 8) else { return XCTFail("Missing file: " + filename) }
        // The thumbnail can change its hit area while Files generates a preview.
        // Use the cell's accessibility activation point and wait for the picker to close.
        let cancel = app.buttons["Cancel"].firstMatch
        let open = app.buttons["Open"].firstMatch
        file.tap()
        if !file.waitForNonExistence(timeout: 3), file.isHittable {
            if open.exists && open.isEnabled && open.isHittable {
                open.tap()
            } else {
                file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            }
        }
        XCTAssertTrue(file.waitForNonExistence(timeout: 12), "Files did not open " + filename)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 12), "Files did not dismiss for " + filename)
    }

    private func start() {
        openReceiver(samples: true)
        launch(["--spectrum"])
        ready(element("Spectrum channel"))
    }

    private func sample(_ filename: String, _ channels: Int, _ position: String, _ value: String) {
        press("Open TIFF from Files")
        pick(filename)
        let header = app.buttons["Choose sample"].firstMatch
        let selected = NSPredicate(format: "value == %@", filename)
        let changed = XCTNSPredicateExpectation(predicate: selected, object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed, filename)
        ready(element("Spectrum channel"))
        XCTAssertTrue(element("Spectrum channel").label.hasSuffix(" of \(channels)"))
        XCTAssertEqual(element("Spectrum pixel").label, "Pixel (\(position))")
        XCTAssertEqual(element("Spectrum value").label, value)
        XCTAssertTrue(element("Spectrum plot").exists)
    }

    func testBaseline() {
        openReceiver(samples: true)
        launch()
        ready()
        press("Files")
        pick("8-channel-icon.tif")
        let details = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '8 channels'")).firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 15))
    }

    func testContainer() {
        start()
        sample("81-band-cows.tif", 81, "300, 210", "UInt16 0")
        press("Open composite")
        ready()
        XCTAssertTrue(app.staticTexts["81 channels to 81 spectral samples | D50 to sRGB v4"].exists)
        XCTAssertTrue(app.buttons["Source"].firstMatch.isSelected)
    }

    func testImport() {
        start()
        sample("81-band-cows.tif", 81, "300, 210", "UInt16 0")
        element("Spectrum band").coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.6)).tap()
        let selected = element("Spectrum pixel").label
        XCTAssertNotEqual(selected, "Pixel (300, 210)")
        press("Open TIFF from Files")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 2) {
            cancel.tap()
        } else {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
            start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        }
        XCTAssertTrue(app.buttons["Open TIFF from Files"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Open TIFF from Files"].firstMatch.isHittable)
        XCTAssertEqual(element("Spectrum pixel").label, selected)
        press("Studio")
        press("Spectrum")
        ready(element("Spectrum pixel"))
        XCTAssertEqual(element("Spectrum pixel").label, selected)
        sample("8-channel-icon.tif", 8, "46, 32", "UInt16 0")
        let channel = element("Spectrum channel").label
        element("Spectrum stepper").coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        XCTAssertNotEqual(element("Spectrum channel").label, channel)
        sample("TiledBig.tif", 8, "46, 32", "UInt16 0")
        sample("FloatSensor81.tif", 81, "210, 300", "Float32 0.0")
        XCTAssertFalse(app.buttons["Open composite"].firstMatch.exists)
        sample("Signed32.tif", 8, "46, 32", "Int32 -32768")
        sample("5-channel-shirt.tif", 5, "540, 720", "UInt8 6")
        let stretch = app.switches["Stretch channel preview"].firstMatch
        reveal(stretch)
        stretch.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(stretch.value as? String, "1")
        XCTAssertEqual(element("Spectrum value").label, "UInt8 6")
        press("Open in Studio")
        ready()
        XCTAssertTrue(app.staticTexts["Band 1 of 5 | Raw samples in gray"].exists)
        press("Spectrum")
        ready(element("Spectrum value"))
        XCTAssertEqual(element("Spectrum value").label, "UInt8 6")
        press("Choose sample")
        press("81-band cows")
        XCTAssertTrue(app.staticTexts["UInt16 61632"].waitForExistence(timeout: 15))
    }

    private func saveToFiles(expectedStem: String? = nil) {
        let action = element("Save to Files")
        if !action.waitForExistence(timeout: 4), element("View More").exists { element("View More").tap() }
        ready(action)
        action.tap()
        let save = app.buttons["Save"].firstMatch
        ready(save)
        if let expectedStem {
            let filename = app.textFields.firstMatch
            XCTAssertTrue(filename.waitForExistence(timeout: 5))
            XCTAssertEqual(filename.value as? String, expectedStem)
        }
        #if !targetEnvironment(simulator)
        enterLocalFolder()
        #endif
        save.tap()
        // Keep earlier runs and any user files intact.
        let keep = app.buttons["Keep Both"].firstMatch
        if keep.waitForExistence(timeout: 2) { keep.tap() }
        XCTAssertTrue(save.waitForNonExistence(timeout: 15))
    }

    func testShare() {
        start()
        sample("81-band-cows.tif", 81, "300, 210", "UInt16 0")
        press("Share original TIFF")
        saveToFiles(expectedStem: "81-band-cows")
        XCTAssertEqual(element("Spectrum value").label, "UInt16 0")
    }

    func testFiles() {
        openReceiver(samples: true)
        launch()
        for kind in ["Adjustment ICC link", "Edited PNG", "Render report"] {
            ready()
            press("Share")
            let item = element(kind)
            ready(item)
            item.tap()
            saveToFiles()
        }
        ready()
    }
}
