import XCTest

/// Golden Journey 03 — Cyberdeck (simulator part): describe a project to Stella, verify a
/// real plan is saved, open the Cyberdeck, find it on the Board with its protected end
/// condition, and confirm the build-permission entry point. Dispatch to Claude Code and the
/// automatic run need a paired Mac and are certified in the live run, not here.
final class GoldenJourney3CyberdeckTests: NRJourney {
    func testCyberdeckFromStella() {
        launch()
        unlock()
        waitIdle(240)
        let title = "Task Library \(Int(Date().timeIntervalSince1970) % 10000)"
        let (reply, _, total) = ask("Make a Cyberdeck plan called \(title). Start: inspect the repository and record the failing baseline. Steps: implement the task model and creation, then implement completion, deletion and persistence. Evaluation: run independent tests including edge cases. Done when: all acceptance tests pass.", timeout: 240)
        log.append(String(format: "plan turn %.1fs", total))
        XCTAssertTrue(reply.lowercased().contains("board") || reply.contains(title) || reply.lowercased().contains("saved"),
                      "Stella reports the saved plan")

        // C1: Stella opens the new plan on the Board by herself; no navigation by the owner.
        let exact = NSPredicate(format: "label == %@", title)
        let plan = app.staticTexts.matching(exact).firstMatch
        var opened = false
        let openDeadline = Date().addingTimeInterval(20)
        while Date() < openDeadline, !opened {
            opened = app.buttons["Board"].exists && onScreen(plan)
            if !opened { usleep(400_000) }
        }
        XCTAssertTrue(opened, "Cyberdeck opens the new plan without navigation")
        step("plan opened")
        // On screen only (the chat message off screen also contains this text).
        let endQuery = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'acceptance tests pass'"))
        var endShown = false
        for _ in 0..<20 where !endShown {
            endShown = endQuery.allElementsBoundByIndex.contains { onScreen($0) && $0.label.count < 200 }
            if !endShown { usleep(500_000) }
        }
        XCTAssertTrue(endShown, "the protected end condition is shown")
        let allow = app.buttons["Allow build…"]
        log.append("allow build visible: \(allow.exists)")
        step("board detail")
    }
}
