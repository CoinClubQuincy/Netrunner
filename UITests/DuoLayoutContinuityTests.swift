import XCTest

/// Foldable ("Duo") continuity: switching between the one-column (compact) and two-column
/// (medium / expanded) layouts while a conversation is generating and terminals are arranged
/// must not restart, duplicate or lose anything.
///
/// How the layout switch is driven: rotation. On an iPhone simulator, portrait (440 pt) is
/// compact and landscape (~832 x 419 pt inside the safe areas) is two-column (medium), so
/// rotating is a real window size change through the same code path a fold/unfold takes (the
/// layout follows the window size only). It is reliable in XCUITest, unlike dragging a Stage
/// Manager window edge. On an iPad mini, portrait is medium and landscape expanded, so the same
/// test checks the medium <-> expanded switch.
///
/// Evidence comes from the temporary layout diagnostics (`-nr.duo.diagnostics YES`): one probe
/// line with the layout mode, the number of times Stella's conversation view was created, the
/// session and the user/reply turn counts.
final class DuoLayoutContinuityTests: NRJourney {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private var probe: XCUIElement { app.staticTexts["duo.diag.probe"] }

    private func value(_ key: String) -> String {
        for part in probe.label.split(separator: " ") where part.hasPrefix(key + "=") {
            return String(part.dropFirst(key.count + 1))
        }
        return ""
    }

    private func int(_ key: String) -> Int { Int(value(key)) ?? -1 }

    /// Whether Stella and the workspace should sit side by side now: a phone is one column in
    /// portrait and two (medium) in landscape; an iPad (shortest side 764 pt or more: two columns
    /// plus the workspace sidebar rail, R-DUO-2) is two
    /// columns in both orientations (medium in portrait, expanded in landscape).
    private var expectTwoColumn: Bool {
        let f = app.windows.firstMatch.frame
        if min(f.width, f.height) >= 764 { return true }
        return XCUIDevice.shared.orientation.isLandscape
    }

    private var twoColumn: Bool { !value("mode").isEmpty && value("mode") != "compact" }

    private func rotate(_ o: UIDeviceOrientation, _ label: String) {
        XCUIDevice.shared.orientation = o
        // Let the window settle (rotation animation + one layout pass).
        sleep(2)
        log.append("\(label): \(probe.label)")
        step(label)
    }

    /// Unlocks with the diagnostics probe on and returns the Stella view count after unlock.
    private func start(_ extra: [String]) -> String {
        XCUIDevice.shared.orientation = .portrait
        launch(extra + ["-NRNewConversation", "YES", "-nr.duo.diagnostics", "YES", "-nr.duo.layoutOverride", "auto"])
        unlock()
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "layout diagnostics probe")
        log.append("start: \(probe.label)")
        let views = value("stellaViews")
        XCTAssertEqual(views, "1", "one Stella conversation view after unlock")
        return views
    }

    /// Model-independent: an unsent draft and the Multi-Terminal arrangement (count,
    /// fullscreen terminal) survive repeated compact <-> expanded switches, and Stella's view is
    /// never rebuilt. `-NRLayoutPreview` opens the workspace even on a simulator without a model.
    func testLayoutSwitchKeepsDraftAndTerminals() {
        let stellaViews = start(["-NRLayoutPreview", "YES"])
        let switches0 = int("switches")

        // 1. An unsent draft survives fold/unfold cycles (Stella's view state is kept).
        pasteMessage("Draft that must survive the fold.")
        for (i, o) in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait].enumerated() {
            rotate(o, "draft-cycle-\(i)")
            XCTAssertEqual(twoColumn, expectTwoColumn, "layout follows the window size: \(probe.label)")
            XCTAssertTrue(app.descendants(matching: .any)["stella.reviewDraft"].exists, "the draft is still in review")
            XCTAssertEqual(value("stellaViews"), stellaViews, "Stella's view was not rebuilt")
            XCTAssertEqual(int("user"), 0, "nothing was sent")
        }

        // 2. Terminal arrangement (count + fullscreen) survives fold/unfold.
        rotate(.landscapeLeft, "terminals-expanded")
        XCTAssertTrue(twoColumn, "two columns in landscape: \(probe.label)")
        // The workspace beside Stella is a persisted selection; another test may have left
        // Cyberdeck selected (run 20261207-185656).
        let multi = app.buttons["nav.tab.Multi-Terminal"]
        if multi.waitForExistence(timeout: 5), !multi.isSelected { multi.tap(); sleep(1) }
        let count = app.buttons["duo.terminalCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 5), "terminal count control")
        count.tap()
        let four = app.buttons["4 terminals"]
        XCTAssertTrue(four.waitForExistence(timeout: 5))
        four.tap()
        sleep(1)
        XCTAssertTrue(value("terms").hasSuffix("/4"), "four terminals wanted: \(probe.label)")
        let stacked = app.buttons.matching(identifier: "terminal.fullscreen").count
        log.append("stacked terminals: \(stacked) (\(probe.label))")
        XCTAssertEqual("\(stacked)/4", value("terms"), "the probe and the screen agree")
        step("terminals stacked")
        let full = app.buttons["terminal.fullscreen"].firstMatch
        XCTAssertTrue(full.waitForExistence(timeout: 5), "fullscreen control on a terminal")
        full.tap()
        XCTAssertTrue(app.buttons["terminal.restore"].waitForExistence(timeout: 5))
        step("terminal fullscreen")
        for (i, o) in [UIDeviceOrientation.portrait, .landscapeRight, .portrait, .landscapeLeft].enumerated() {
            rotate(o, "terminals-cycle-\(i)")
            XCTAssertTrue(value("terms").hasSuffix("/4"), "terminal count kept")
            XCTAssertEqual(value("stellaViews"), stellaViews, "Stella's view was not rebuilt")
        }
        XCTAssertTrue(app.buttons["terminal.restore"].waitForExistence(timeout: 5), "fullscreen terminal kept")
        app.buttons["terminal.restore"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons.matching(identifier: "terminal.fullscreen").count, stacked,
                       "restore brings back the same stacked terminals")
        step("terminals restored")
        // Back to compact: the draft is still there after everything.
        rotate(.portrait, "final-compact")
        XCTAssertTrue(app.descendants(matching: .any)["stella.reviewDraft"].exists, "the draft is still in review")
        XCTAssertGreaterThanOrEqual(int("switches") - switches0, expectedSwitchesFloor(9), "the layout really switched")
        XCTAssertEqual(value("stellaViews"), stellaViews)
    }

    /// Needs a local model: send one request and fold/unfold repeatedly while Stella generates.
    /// The request is sent once, one reply runs to its end, nothing restarts.
    func testLayoutSwitchDuringGeneration() throws {
        XCUIDevice.shared.orientation = .portrait
        launch(["-NRNewConversation", "YES", "-nr.duo.diagnostics", "YES", "-nr.duo.layoutOverride", "auto"])
        let auth = app.buttons["Authenticate with Face ID"]
        if auth.waitForExistence(timeout: 15) { auth.tap() }
        guard mic.waitForExistence(timeout: 45) else {
            step("no Stella (model setup shown)")
            throw XCTSkip("No local model on this simulator: Stella cannot generate, so this run cannot certify generation continuity.")
        }
        waitIdle(240)
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "layout diagnostics probe")
        let stellaViews = value("stellaViews")
        XCTAssertEqual(stellaViews, "1")
        let session = value("session")
        let switches0 = int("switches")
        pasteMessage("List the numbers from 1 to 30, one per line, then write the word DONE.")
        send()
        let busyDeadline = Date().addingTimeInterval(30)
        while Date() < busyDeadline, value("busy") != "1", int("replies") < 1 { usleep(250_000) }
        XCTAssertEqual(int("user"), 1, "one request sent")
        var busyDuringCycles = 0
        for i in 0..<8 {
            rotate(i % 2 == 0 ? .landscapeLeft : .portrait, "generating-cycle-\(i)")
            if value("busy") == "1" { busyDuringCycles += 1 }
            XCTAssertEqual(twoColumn, expectTwoColumn, probe.label)
            XCTAssertEqual(value("stellaViews"), stellaViews, "Stella's view was not rebuilt")
            XCTAssertEqual(value("session"), session, "same conversation")
            XCTAssertEqual(int("user"), 1, "the request was not sent again")
            XCTAssertLessThanOrEqual(int("replies"), int("user"), "no duplicate reply was started")
        }
        log.append("busy during \(busyDuringCycles) of 8 cycles")
        waitIdle(360)
        let reply = lastResponseText
        log.append("reply: " + String(reply.prefix(200)))
        step("reply finished")
        XCTAssertEqual(int("user"), 1)
        XCTAssertEqual(int("replies"), 1, "exactly one reply")
        XCTAssertTrue(reply.contains("DONE") || reply.contains("30"),
                      "the reply ran to its end (not cut off by a layout change)")
        XCTAssertGreaterThanOrEqual(int("switches") - switches0, expectedSwitchesFloor(8), "the layout really switched")
    }

    /// Phones switch layout on every rotation; an iPad stays expanded (no switches expected).
    private func expectedSwitchesFloor(_ phone: Int) -> Int {
        let f = app.windows.firstMatch.frame
        return min(f.width, f.height) >= 700 ? 0 : phone
    }
}
