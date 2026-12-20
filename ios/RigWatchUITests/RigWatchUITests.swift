import XCTest

/// UI checks in the iPad Simulator. Screenshots are kept in the test results, and also written to
/// $SCREENSHOT_DIR when it is set (pass it as TEST_RUNNER_SCREENSHOT_DIR to xcodebuild).
final class RigWatchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // XCUITest's own landscape screenshots come out rotated; HOLD=N keeps the screen still for `simctl io screenshot`.
        if let hold = ProcessInfo.processInfo.environment["HOLD"].flatMap(UInt32.init) { sleep(hold) }
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// Two made-up PCs: split view, labels, vendor colours, history filter.
    func testDemoSplitDashboard() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-demo"])
        XCTAssertTrue(app.staticTexts["pcName-1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["pcName-2"].exists)
        XCTAssertEqual(app.staticTexts["pcName-1"].label, "Gaming PC")
        XCTAssertEqual(app.staticTexts["pcName-2"].label, "Workstation")
        sleep(3)
        shot(app, "01-split-landscape")
        for tile in ["CPU", "CPU temp", "GPU", "GPU temp", "RAM", "VRAM"] {
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "tile-\(tile)").count, 2, tile)
        }
        for tile in ["RAM", "VRAM"] { // GB with one decimal, not a percentage
            let label = app.descendants(matching: .any)["tile-\(tile)"].firstMatch.label
            XCTAssertNotNil(label.range(of: #"^V?RAM, \d+\.\d, of \d+ GB$"#, options: .regularExpression), label)
        }
        for gone in ["Network", "Storage"] {
            XCTAssertFalse(app.descendants(matching: .any)["tile-\(gone)"].exists, gone)
        }
        for metric in ["GPU", "Temps", "Network"] {
            app.buttons[metric].firstMatch.tap()
            sleep(1)
            shot(app, "02-history-\(metric.lowercased())")
        }
        app.buttons["1h"].firstMatch.tap()
        sleep(1)
        shot(app, "03-history-1h")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "04-split-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// The stats stop while the app is open: it must say so instead of "Live".
    func testFrozenStatsAreNotLive() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-demo", "-demoFreeze", "6"])
        XCTAssertTrue(app.staticTexts["Live"].firstMatch.waitForExistence(timeout: 10))
        let paused = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Paused'"))
        XCTAssertTrue(paused.firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Live"].exists)
        shot(app, "09-frozen")
    }

    /// Hide one PC: the other fills the screen with a graph per part, then both come back.
    func testFullScreenGraphs() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-demo"])
        XCTAssertTrue(app.staticTexts["pcName-1"].waitForExistence(timeout: 10))
        app.buttons["focusButton-1"].tap()
        XCTAssertTrue(app.otherElements["graph-GPU power"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["pcName-2"].exists)
        for id in ["graph-CPU", "graph-CPU temp", "graph-CPU power", "graph-GPU", "graph-GPU temp", "graph-RAM", "graph-VRAM",
                   "storageNetworkCard", "net-Download", "net-Upload"] {
            XCTAssertTrue(app.otherElements[id].exists, "\(id) missing")
        }
        sleep(3)
        shot(app, "07-fullscreen-landscape")
        // Switch to the other PC from the top bar
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH '2 ·'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["pcName-2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["pcName-1"].exists)
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "08-fullscreen-portrait")
        app.buttons["Both"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["pcName-1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["pcName-2"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testWelcomeAndAddressErrors() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-resetState"])
        XCTAssertTrue(app.buttons["addPCButton"].waitForExistence(timeout: 10))
        shot(app, "05-welcome")
        app.buttons["addPCButton"].tap()
        let field = app.textFields["addressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("bad host!")
        app.buttons["connectButton"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'address'")).firstMatch
            .waitForExistence(timeout: 5))
        shot(app, "06-pair-bad-address")
    }

    /// Real pairing with a PC. Set TEST_RUNNER_PAIR_ADDRESS to the PC's address; approve the code on the PC
    /// (popup, or `rigwatch-agent approve CODE`) within two minutes. TEST_RUNNER_PAIR_RESET=1 starts from nothing.
    func testPairWithRealPC() throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["PAIR_ADDRESS"], !address.isEmpty else {
            throw XCTSkip("PAIR_ADDRESS not set")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(env["PAIR_RESET"] == "1" ? ["-resetState"] : [])
        let add = app.buttons["addPCButton"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let field = app.textFields["addressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(address)
        app.buttons["connectButton"].tap()
        let code = app.staticTexts["pairCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 15), "no pairing code shown")
        shot(app, "10-pair-code-\(address)")
        print("PAIRING CODE: \(String(describing: code.value ?? "?"))")
        let done = app.buttons["pairDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 130), "the PC didn't approve in time")
        shot(app, "11-paired-\(address)")
        done.tap()
        XCTAssertTrue(app.staticTexts["status"].waitForExistence(timeout: 10) || app.otherElements["status"].exists)
        sleep(6)
        shot(app, "12-dashboard-after-\(address)")
    }
}
