import XCTest

/// Golden Journey 04 — Quickhacks (simulator): create a Quickhack by talking to Stella, modify
/// it (new revision), find it in the hexagon library, inspect it, activate it into the same
/// Stella conversation, and see the real local check results.
final class GoldenJourney4QuickhackTests: NRJourney {
    func testQuickhackLifecycle() {
        launch(["-netrunner.quickhack.enabled", "YES", "-NRResetQuickhacks", "YES", "-NRNewConversation", "YES"])
        unlock()
        waitIdle(240)
        let name = "Morning check \(Int(Date().timeIntervalSince1970) % 10000)"

        // Lanes: [model] = natural phrasing the app does not route, so the live model must call
        // the tool; [app] = unambiguous command carried out by the app (route.deterministic).
        // [model] create
        let (created, _, _) = ask("I'd like a new Quickhack named \(name) that looks at free storage and the network.", timeout: 240)
        XCTAssertTrue(created.contains("Saved Quickhack"), "Stella saves the Quickhack")
        step("created")

        // [model] modify
        let (modified, _, _) = ask("Modify the \(name) Quickhack to also check the clock.", timeout: 240)
        XCTAssertTrue(modified.lowercased().contains("revision 2"), "modifying saves revision 2")
        step("modified")

        openScreen("Quickhacks")
        let hex = app.buttons[name]
        XCTAssertTrue(hex.waitForExistence(timeout: 10), "the Quickhack is in the hexagon library")
        step("library")
        // A lone tile in a List row reports the whole row as its frame (SwiftUI), so its
        // centre is empty space; tap the tile itself (leading 96-pt hexagon). Ledger: VoiceOver
        // defect for the one-item library.
        if hex.isHittable { hex.tap() }
        else { hex.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 85, dy: hex.frame.height / 2)).tap() }
        let activate = app.buttons["quickhack.activate"]
        XCTAssertTrue(activate.waitForExistence(timeout: 5), "inspect sheet")
        XCTAssertTrue(app.staticTexts["Clock and time zone"].exists, "inspect shows the modified checks")
        step("inspect")

        let before = lastResponseText
        activate.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "back in Stella")
        var loaded = ""
        let loadDeadline = Date().addingTimeInterval(20)
        while Date() < loadDeadline {
            loaded = lastResponseText
            if loaded != before, loaded.contains("is loaded") { break }
            usleep(300_000)
        }
        log.append("  loaded: " + String(loaded.prefix(200)))
        XCTAssertTrue(loaded.contains("\(name) is loaded (revision 2)"), "activation opens the Quickhack in Stella")
        XCTAssertFalse(loaded.contains("Ran '"), "activation alone runs nothing")
        step("loaded in Stella")

        let (reply, _, _) = ask("Run it.", timeout: 240)
        log.append("  run reply: " + String(reply.prefix(240)))
        XCTAssertTrue(reply.contains("Ran '\(name)' revision 2"), "confirmation runs revision 2")
        XCTAssertTrue(reply.contains("Clock:"), "run reports each check")
        XCTAssertTrue(reply.contains("GB free"), "storage is reported in plain words")
        XCTAssertFalse(reply.contains("{\""), "results are plain words, not JSON")
        step("activated")

        // Run by voice: executes now (tool action=run).
        // [app] run by exact command
        let (ran, _, _) = ask("Run the \(name) Quickhack.", timeout: 240)
        log.append("  voice run reply: " + String(ran.prefix(200)))
        XCTAssertTrue(ran.contains("Ran '\(name)' revision 2") || ran.lowercased().contains("all checks passed"),
                      "run by voice executes the Quickhack")
        XCTAssertFalse(ran.contains("Nothing was run"), "no unbacked claim")
        step("run by voice")

        // Activate by voice: loads only, same as the library button; "No" leaves it unrun.
        // [app] activate by exact command
        let (spoken, _, _) = ask("Activate the \(name) Quickhack.", timeout: 240)
        log.append("  voice activation reply: " + String(spoken.prefix(200)))
        XCTAssertTrue(spoken.contains("is loaded"), "activation by voice loads the Quickhack")
        XCTAssertFalse(spoken.contains("Ran '"), "activation by voice runs nothing")
        let (declined, _, _) = ask("No.", timeout: 60)
        XCTAssertTrue(declined.contains("was not run"), "declining a loaded Quickhack runs nothing")
        step("activated by voice")

        // Restore revision 1 (storage + network) by voice: saved as revision 3, history kept.
        // [app] restore by exact command
        let (restored, _, _) = ask("Restore the \(name) Quickhack to revision 1.", timeout: 240)
        log.append("  restore reply: " + String(restored.prefix(200)))
        XCTAssertTrue(restored.contains("as revision 3"), "restore saves revision 1 as revision 3")
        XCTAssertFalse(restored.contains("Nothing was run for this reply"), "no unbacked claim")
        step("restored")

        // [model] natural run request: the live model must choose action=run.
        let (natural, _, _) = ask("Can you run my \(name) Quickhack for me now?", timeout: 240)
        log.append("  natural run reply: " + String(natural.prefix(200)))
        XCTAssertTrue(natural.contains("Ran '\(name)' revision 3") || natural.lowercased().contains("all checks passed"),
                      "model runs the Quickhack from a natural request")
        XCTAssertFalse(natural.contains("Nothing was run"), "no unbacked claim")

    }
}
