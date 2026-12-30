import XCTest

@MainActor final class PerformanceTests: LabTestCase {
    // Give Instruments time to attach only when the test runner requests it.
    private func checkpoint(_ message: String) {
        print(message)
        fflush(nil)
        if let seconds = ProcessInfo.processInfo.environment["LAB_PROFILE_SECONDS"].flatMap(UInt32.init) {
            sleep(seconds)
        }
    }

    private func select(_ title: String) {
        press(title)
        ready()
        XCTAssertTrue(app.buttons[title].firstMatch.isSelected, title)
    }

    private func openComposite() {
        launch(["--spectrum"])
        let composite = app.buttons["Open composite"].firstMatch
        ready(composite)
        reveal(composite)
        press("Open composite")
        ready()
        select("Delta")
    }

    private func cyclePanels() {
        select("Edit")
        select("Delta")
    }

    func testCache() {
        launch()
        ready()
        select("Delta")
        print("READY initial")
        select("Edit")
        print("READY edited")
        let exposure = app.sliders["Exposure"].firstMatch
        ready(exposure)
        reveal(exposure, fullyVisible: true)
        let initial = exposure.value as? String
        exposure.adjust(toNormalizedSliderPosition: 0.37)
        ready()
        XCTAssertNotEqual(exposure.value as? String, initial)
        print("READY exposure")
        reveal(app.buttons["33"].firstMatch)
        select("33")
        print("READY grid")
        reveal(app.buttons["Trilinear"].firstMatch)
        select("Trilinear")
        print("READY interpolation")
        select("Delta")
        print("READY delta")
        select("Edit")
        XCTAssertTrue(app.buttons["33"].firstMatch.isSelected)
        XCTAssertTrue(app.buttons["Trilinear"].firstMatch.isSelected)
        print("READY reused")
    }

    func testMemory() {
        app.launchEnvironment["MallocStackLogging"] = "1"
        openComposite()
        checkpoint("MEMORY READY 0")
        for round in 1...5 {
            cyclePanels()
            if round == 2 || round == 5 { checkpoint("MEMORY READY \(round)") }
        }
    }

    func testPanelTrace() {
        openComposite()
        checkpoint("PROFILE BEGIN")
        for _ in 0..<5 { cyclePanels() }
        checkpoint("PROFILE COMPLETE")
    }

    func testLaunch() {
        let options = XCTMeasureOptions()
        options.iterationCount = 4
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            self.app.launch()
        }
        ready()
    }

    private func measurePanels(iterations: Int) {
        let options = XCTMeasureOptions()
        options.iterationCount = iterations
        var round = 0
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)],
                options: options) {
            self.cyclePanels()
            print("COMPLETED Color", round)
            round += 1
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testPanels() {
        launch()
        ready()
        select("Delta")
        measurePanels(iterations: 4)
    }

    func testColor() {
        openComposite()
        checkpoint("READY Color")
        measurePanels(iterations: 6)
    }

    func testAttach() {
        app.activate()
        let studio = app.buttons["Studio"].firstMatch
        ready(studio)
        if !studio.isSelected { press("Studio") }
        ready()
        if !app.buttons["Delta"].firstMatch.isSelected { select("Delta") }
        checkpoint("ATTACH READY")
    }

    func testFull() {
        app.launchEnvironment["MallocStackLogging"] = "full"
        app.launchEnvironment["MallocStackLoggingNoCompact"] = "1"
        openComposite()
        checkpoint("MEMORY READY")
    }

    func testLite() {
        app.launchEnvironment["MallocStackLogging"] = "1"
        openComposite()
        checkpoint("MEMORY READY")
    }
}
