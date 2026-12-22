import XCTest

/// Stella's ring as a Live Activity (simulator). Each state is held by the Debug-simulator
/// fixture (`-NRRingDemo <state>`) and photographed where iOS shows it: the Dynamic Island,
/// compact and expanded, and the Lock Screen. The last journey checks the ring against a real
/// turn instead of the fixture.
///
/// What this proves: the app starts the activity, iOS renders each state, and each carries its
/// spoken label. What it does not prove: anything about a physical phone. Where iOS shows a
/// Live Activity on the Duo is a device check.
final class StellaRingTests: NRJourney {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private var ringElements: XCUIElementQuery {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Stella, "))
    }

    /// The ring's spoken label as iOS is presenting it now, or nil when it is not on screen.
    private func ringLabel(timeout: TimeInterval) -> String? {
        let first = ringElements.firstMatch
        return first.waitForExistence(timeout: timeout) ? first.label : nil
    }

    /// A photograph of the whole screen (the app is in the background for most of these).
    private func screen(_ name: String) {
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        log.append("\(ms)ms \(name)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = String(format: "%03d-", log.count) + name.replacingOccurrences(of: " ", with: "-")
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func attachSystemTree(_ name: String) {
        let tree = XCTAttachment(string: springboard.debugDescription)
        tree.name = name
        tree.lifetime = .keepAlways
        add(tree)
    }

    private func pressLockButton() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
    }

    private func photograph(_ state: String, label: String) {
        launch(["-NRRingDemo", state, "-NRNewConversation", "YES"])
        unlock()
        sleep(state == "idle" ? 4 : 2)   // the fixture reaches the state while the app is frontmost

        XCUIDevice.shared.press(.home)
        guard let island = ringLabel(timeout: 20) else {
            screen("\(state) no ring")
            attachSystemTree("system-tree-\(state)")
            XCTFail("iOS shows Stella's ring after leaving the app (\(state))")
            return
        }
        log.append("after leaving the app: " + island)
        XCTAssertTrue(island.hasPrefix("Stella, \(label)."), "the ring reads “\(label)”; it reads: \(island)")
        screen("\(state) compact")

        ringElements.firstMatch.press(forDuration: 1.2)
        sleep(1)
        log.append("expanded: " + (ringLabel(timeout: 5) ?? "not found"))
        screen("\(state) expanded")
        XCUIDevice.shared.press(.home)
        sleep(1)

        pressLockButton()
        sleep(2)
        pressLockButton()
        sleep(2)
        let locked = ringLabel(timeout: 10)
        log.append("lock screen: " + (locked ?? "not found"))
        screen("\(state) lock screen")
        if locked == nil { attachSystemTree("system-tree-lock-\(state)") }
        XCTAssertTrue(locked?.hasPrefix("Stella, \(label).") == true,
                      "the Lock Screen shows the ring reading “\(label)”; it shows: \(locked ?? "no ring")")

        // Leave the Lock Screen (the simulator has no passcode) and close the app.
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
        bottom.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        app.terminate()
    }

    func testRingShowsListening() { photograph("listening", label: "Listening") }
    func testRingShowsThinking() { photograph("processing", label: "Thinking") }
    func testRingShowsSpeaking() { photograph("speaking", label: "Speaking") }
    func testRingShowsInterrupted() { photograph("interrupted", label: "Interrupted") }
    func testRingShowsBackgroundWork() { photograph("agentWorking", label: "Working") }
    func testRingShowsApprovalNeeded() { photograph("waitingForApproval", label: "Approval needed") }
    func testRingShowsDone() { photograph("completed", label: "Done") }
    func testRingShowsNeedsAttention() { photograph("error", label: "Needs attention") }
    func testRingShowsReadyAtRest() { photograph("idle", label: "Ready") }

    /// No fixture: a real question, and the ring read from iOS while Stella works and after
    /// she answers. The labels come from the same state the console shows.
    func testRingFollowsARealTurn() {
        launch(["-NRNewConversation", "YES"])
        unlock()
        waitIdle(240)

        pasteMessage("In one short sentence, what can you help with?")
        send()
        XCUIDevice.shared.press(.home)
        guard let during = ringLabel(timeout: 20) else {
            screen("real turn no ring")
            attachSystemTree("system-tree-real-turn")
            XCTFail("iOS shows Stella's ring while she works on a real question")
            return
        }
        log.append("while working: " + during)
        screen("real turn working")
        XCTAssertTrue(["Thinking", "Speaking", "Done", "Ready"].contains { during.hasPrefix("Stella, \($0).") },
                      "the ring reads a state a turn can be in; it reads: \(during)")

        app.activate()
        waitIdle(240)
        step("real turn answered")
        XCTAssertFalse(lastResponseText.trimmingCharacters(in: .whitespaces).isEmpty, "Stella answered")
        XCUIDevice.shared.press(.home)
        let after = ringLabel(timeout: 20) ?? "no ring"
        log.append("after the answer: " + after)
        screen("real turn after")
        XCTAssertTrue(["Done", "Ready"].contains { after.hasPrefix("Stella, \($0).") },
                      "after the answer the ring reads Done or Ready; it reads: \(after)")
        app.terminate()
    }
}
