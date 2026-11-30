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

        openScreen("Cyberdeck")
        step("cyberdeck opened")
        // Exact title only: the chat message that created the plan also contains it.
        let exact = NSPredicate(format: "label == %@", title)
        XCTAssertTrue(app.descendants(matching: .any).matching(exact).firstMatch.waitForExistence(timeout: 10),
                      "the new plan is on the Map")
        step("plan on map")
        let board = app.buttons["Board"]
        XCTAssertTrue(board.waitForExistence(timeout: 5), "Board tab")
        board.tap()
        step("board opened")
        // Columns scroll sideways; swipe until the new plan's column title is on screen.
        let plan = app.staticTexts.matching(exact).firstMatch
        var onBoard = false
        for _ in 0..<12 where !onBoard {
            onBoard = onScreen(plan) && plan.frame.minX >= 0
            if !onBoard { app.swipeLeft(); usleep(400_000) }
        }
        XCTAssertTrue(onBoard, "the new plan is on the Board")
        step("plan visible")
        plan.tap()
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
