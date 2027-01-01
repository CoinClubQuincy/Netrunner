import XCTest

/// Duo workstation interactions on a simulator, model-free (NetRunner N04/N06/N07/N08;
/// evidence/INTERACTION-VERIFICATION.md). The layout switch is driven by rotation: an iPhone is
/// compact in portrait and two-column (medium) in landscape, the same window-size path a
/// fold/unfold takes. Debug-simulator seams, all inert in release builds:
/// - `-NRLayoutPreview YES`: past model setup without a local model.
/// - `-NRDuoSeedPlans YES`: two unsaved sample plans (plan terminals, Board and Map).
/// - `-NRTestSpeechText <words>`: stands in for microphone + ASR; each capture yields "<words> <n>".
/// - `-NRDuoSeedQuickhack <name>`: one saved Quickhack with two revisions.
final class DuoInteractionTests: NRJourney {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private var probe: XCUIElement { app.staticTexts["duo.diag.probe"] }
    private var draft: XCUIElement { app.staticTexts["stella.reviewDraft"] }

    private func value(_ key: String) -> String {
        for part in probe.label.split(separator: " ") where part.hasPrefix(key + "=") {
            return String(part.dropFirst(key.count + 1))
        }
        return ""
    }

    private func rotate(_ o: UIDeviceOrientation, _ label: String) {
        XCUIDevice.shared.orientation = o
        sleep(2)
        log.append("\(label): \(probe.label)")
        step(label)
    }

    /// The workspace beside Stella is a persisted selection (run 20261207-185656: an earlier test
    /// left Cyberdeck selected, so Multi-Terminal was not on screen). Select it explicitly.
    private func showMultiTerminal() {
        let tab = app.buttons["nav.tab.Multi-Terminal"]
        if tab.waitForExistence(timeout: 5), !tab.isSelected { tab.tap(); sleep(1) }
        step("multi-terminal")
    }

    private func start(_ extra: [String] = []) {
        XCUIDevice.shared.orientation = .portrait
        launch(["-NRLayoutPreview", "YES", "-NRDuoSeedPlans", "YES", "-NRNewConversation", "YES",
                "-nr.duo.diagnostics", "YES", "-nr.duo.layoutOverride", "auto"] + extra)
        unlock()
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "layout diagnostics probe")
        log.append("start: \(probe.label)")
    }

    private var voices: XCUIElementQuery { app.buttons.matching(identifier: "terminal.voice") }

    /// Speaks into terminal `i` (start, then stop) and returns its accessibility label.
    @discardableResult
    private func speak(into i: Int) -> String {
        let mic = voices.element(boundBy: i)
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "terminal \(i) microphone")
        let name = mic.label
        mic.tap()
        let stop = voices.element(boundBy: i)
        XCTAssertTrue(stop.label.hasPrefix("Stop speaking"), "terminal \(i) is listening: \(stop.label)")
        stop.tap()
        return name
    }

    // MARK: Items 1, 8 · per-terminal voice routing; commentary never sends

    func testTerminalVoiceGoesToStellaReviewAddressedToThatTerminal() {
        start(["-NRTestSpeechText", "check status"])
        rotate(.landscapeLeft, "two-column")
        showMultiTerminal()
        XCTAssertNotEqual(value("mode"), "compact", probe.label)
        XCTAssertTrue(voices.firstMatch.waitForExistence(timeout: 10), "terminal microphones")
        XCTAssertGreaterThanOrEqual(voices.count, 2, "two terminals that can be spoken to")
        let views = value("stellaViews")

        let first = speak(into: 0)
        XCTAssertTrue(draft.waitForExistence(timeout: 5), "the words are in Stella's review box")
        XCTAssertTrue(draft.label.contains("check status 1"), draft.label)
        let second = speak(into: 1)
        sleep(1)
        let lines = draft.label.components(separatedBy: "\n")
        log.append("draft: \(draft.label) · mics: \(first) / \(second)")
        step("two terminals spoken to")
        XCTAssertEqual(lines.count, 2, "the second terminal's words were added, the first kept: \(lines)")
        let one = lines.first { $0.hasSuffix("check status 1") } ?? ""
        let two = lines.first { $0.hasSuffix("check status 2") } ?? ""
        XCTAssertTrue(one.hasPrefix("For ") && two.hasPrefix("For "), "each line is addressed")
        func tag(_ s: String) -> String { s.components(separatedBy: "[").dropFirst().first?.components(separatedBy: "]").first ?? "" }
        XCTAssertFalse(tag(one).isEmpty)
        XCTAssertNotEqual(tag(one), tag(two), "each line names its own terminal's session")
        // Never sent: no user turn, and the words wait in review across a fold and unfold.
        XCTAssertEqual(value("user"), "0", "nothing was sent")
        rotate(.portrait, "folded")
        rotate(.landscapeLeft, "unfolded")
        XCTAssertEqual(draft.label.components(separatedBy: "\n").count, 2, "the review box kept both lines")
        XCTAssertEqual(value("user"), "0", "still nothing sent")
        XCTAssertEqual(value("stellaViews"), views, "Stella's view was not rebuilt")
    }

    // MARK: Item 7 · fold/unfold during a terminal's speech capture

    func testFoldDuringTerminalCaptureKeepsTheCapture() {
        start(["-NRTestSpeechText", "fold check"])
        rotate(.landscapeLeft, "two-column")
        showMultiTerminal()
        XCTAssertTrue(voices.firstMatch.waitForExistence(timeout: 10))
        let mic = voices.element(boundBy: 0)
        mic.tap()
        XCTAssertTrue(voices.element(boundBy: 0).label.hasPrefix("Stop speaking"), "listening")
        let views = value("stellaViews")
        rotate(.portrait, "folded while listening")
        rotate(.landscapeLeft, "unfolded while listening")
        // The same terminal still owns the running capture after its view was rebuilt.
        let again = voices.element(boundBy: 0)
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertTrue(again.label.hasPrefix("Stop speaking"), "the capture survived the fold: \(again.label)")
        again.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(draft.label.contains("fold check 1"), draft.label)
        XCTAssertEqual(value("user"), "0")
        XCTAssertEqual(value("stellaViews"), views)
        step("routed after fold")
    }

    // MARK: Items 3, 4 · dividers persist; fullscreen restores the exact arrangement

    // Type-agnostic: the row divider is adjustable (VoiceOver), so its element type can vary.
    private var rowDivider: XCUIElement { app.descendants(matching: .any).matching(identifier: "duo.divider.row").firstMatch }
    private var columnDivider: XCUIElement { app.descendants(matching: .any).matching(identifier: "duo.divider.column").firstMatch }

    private func drag(_ e: XCUIElement, dx: CGFloat, dy: CGFloat) {
        let from = e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.2, thenDragTo: from.withOffset(CGVector(dx: dx, dy: dy)))
        sleep(1)
    }

    func testDividersPersistAndFullscreenRestoresTheArrangement() {
        start()
        rotate(.landscapeLeft, "two-column")
        showMultiTerminal()
        XCTAssertTrue(columnDivider.waitForExistence(timeout: 10), "Stella divider")
        XCTAssertTrue(rowDivider.waitForExistence(timeout: 10), "terminal divider")
        let column0 = columnDivider.frame.midX
        let row0 = rowDivider.frame.midY
        drag(columnDivider, dx: 60, dy: 0)
        drag(rowDivider, dx: 0, dy: 40)
        let column1 = columnDivider.frame.midX
        let row1 = rowDivider.frame.midY
        log.append("column \(column0) -> \(column1) · row \(row0) -> \(row1)")
        step("dragged")
        XCTAssertGreaterThan(column1 - column0, 20, "the Stella divider moved")
        XCTAssertGreaterThan(row1 - row0, 20, "the terminal divider moved")
        let stacked = app.buttons.matching(identifier: "terminal.fullscreen").count

        // Fullscreen and back: same terminals, same heights.
        app.buttons.matching(identifier: "terminal.fullscreen").element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["terminal.restore"].waitForExistence(timeout: 5), "fullscreen")
        XCTAssertFalse(rowDivider.exists, "one terminal, no divider")
        rotate(.portrait, "folded while fullscreen")
        rotate(.landscapeLeft, "unfolded while fullscreen")
        XCTAssertTrue(app.buttons["terminal.restore"].waitForExistence(timeout: 5), "still fullscreen after fold")
        app.buttons["terminal.restore"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons.matching(identifier: "terminal.fullscreen").count, stacked)
        XCTAssertEqual(rowDivider.frame.midY, row1, accuracy: 2, "same heights after restore")
        XCTAssertEqual(columnDivider.frame.midX, column1, accuracy: 2, "Stella width kept")
        step("restored")

        // Relaunch: both dividers where the owner left them.
        app.terminate()
        start()
        rotate(.landscapeLeft, "relaunched two-column")
        showMultiTerminal()
        XCTAssertTrue(rowDivider.waitForExistence(timeout: 10))
        XCTAssertEqual(columnDivider.frame.midX, column1, accuracy: 2, "Stella divider survives relaunch")
        XCTAssertEqual(rowDivider.frame.midY, row1, accuracy: 2, "terminal heights survive relaunch")
    }

    // MARK: Item 5 · compact Board card opens on the Map

    func testCompactBoardCardOpensTheCardOnTheMap() {
        start()
        XCTAssertEqual(value("mode"), "compact", probe.label)
        openBoard()
        let card = app.buttons.matching(identifier: "board.card").element(boundBy: 1)
        XCTAssertTrue(card.waitForExistence(timeout: 10), "a Board card")
        step("board")
        card.tap()
        let inspector = app.descendants(matching: .any)["map.inspector"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "the Map opened with the card selected")
        XCTAssertTrue(app.buttons["Map"].isSelected, "the Map replaced the Board")
        XCTAssertTrue(app.staticTexts["Execution plan"].exists, "the tapped card is the selected node")
        step("card on map")
        // Back on the Board, the tapped card's plan is the selected column.
        app.buttons["Board"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["board.column.Duo seed Alpha"].waitForExistence(timeout: 5))
    }

    // MARK: Item 6 · Quickhacks library, selected workflow, activation runs nothing

    func testQuickhackSelectionAndActivationRunNothing() {
        let name = "Duo seed check"
        start(["-netrunner.quickhack.enabled", "YES", "-NRResetQuickhacks", "YES", "-NRDuoSeedQuickhack", name])
        rotate(.landscapeLeft, "two-column")
        openScreen("Quickhacks")
        let hex = app.buttons[name]
        XCTAssertTrue(hex.waitForExistence(timeout: 15), "the seeded Quickhack is in the library")
        hex.tap()
        let workflow = app.descendants(matching: .any)["quickhack.selectedWorkflow"]
        if workflow.waitForExistence(timeout: 3) {
            // Expanded: workflow beside the library, with its revision history.
            XCTAssertTrue(app.staticTexts["REVISION HISTORY"].exists)
            step("selected workflow beside library")
        } else {
            step("inspect sheet")
        }
        let activate = app.buttons["quickhack.activate"]
        XCTAssertTrue(activate.waitForExistence(timeout: 5), "Activate")
        activate.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "back in Stella")
        let deadline = Date().addingTimeInterval(20)
        var loaded = ""
        while Date() < deadline {
            loaded = lastResponseText
            if loaded.contains("is loaded") { break }
            usleep(300_000)
        }
        log.append("loaded: " + String(loaded.prefix(200)))
        step("activated")
        XCTAssertTrue(loaded.contains("\(name) is loaded (revision 2)"), "activation loads revision 2 into Stella")
        XCTAssertFalse(loaded.contains("Ran '"), "activation alone runs nothing")
        XCTAssertEqual(value("user"), "0", "no request was sent")
    }
}
