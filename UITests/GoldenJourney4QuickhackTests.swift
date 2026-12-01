import XCTest

/// Golden Journey 04 — Quickhacks (simulator): create a Quickhack by talking to Stella, modify
/// it (new revision), find it in the hexagon library, inspect it, activate it into the same
/// Stella conversation, and see the real local check results.
final class GoldenJourney4QuickhackTests: NRJourney {
    func testQuickhackLifecycle() {
        launch(["-netrunner.quickhack.enabled", "YES"])
        unlock()
        waitIdle(240)
        let name = "Morning check \(Int(Date().timeIntervalSince1970) % 10000)"

        let (created, _, _) = ask("Create a Quickhack called \(name) that checks free storage and the network.", timeout: 240)
        XCTAssertTrue(created.contains("Saved Quickhack"), "Stella saves the Quickhack")
        step("created")

        let (modified, _, _) = ask("Modify the \(name) Quickhack to also check the clock.", timeout: 240)
        XCTAssertTrue(modified.lowercased().contains("revision 2"), "modifying saves revision 2")
        step("modified")

        openScreen("Quickhack")
        let hex = app.buttons[name]
        XCTAssertTrue(hex.waitForExistence(timeout: 10), "the Quickhack is in the hexagon library")
        step("library")
        hex.tap()
        let activate = app.buttons["quickhack.activate"]
        XCTAssertTrue(activate.waitForExistence(timeout: 5), "inspect sheet")
        XCTAssertTrue(app.staticTexts["Clock and time zone"].exists, "inspect shows the modified checks")
        step("inspect")

        let before = lastResponseText
        activate.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "back in Stella")
        let deadline = Date().addingTimeInterval(240)
        var reply = ""
        while Date() < deadline {
            reply = lastResponseText
            if reply != before, reply.contains("Ran '"), mic.isEnabled, !mic.label.contains("Stop") { break }
            usleep(500_000)
        }
        log.append("  activation reply: " + String(reply.prefix(240)))
        XCTAssertTrue(reply.contains("Ran '\(name)' revision 2"), "activation runs revision 2 from Stella")
        XCTAssertTrue(reply.contains("Clock:"), "activation reports each check")
        XCTAssertFalse(reply.contains("{\""), "results are plain words, not JSON")
        step("activated")

        // Activate by voice: the tool path (the owner names the Quickhack in this turn).
        let (spoken, _, _) = ask("Activate the \(name) Quickhack.", timeout: 240)
        log.append("  voice activation reply: " + String(spoken.prefix(200)))
        XCTAssertTrue(spoken.contains("Ran '\(name)' revision 2") || spoken.lowercased().contains("all checks passed"),
                      "activation by voice runs the Quickhack")
        XCTAssertFalse(spoken.contains("Nothing was run"), "no unbacked claim")
        step("activated by voice")
    }
}
