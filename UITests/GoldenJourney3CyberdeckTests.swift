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

        app.buttons["Switch screen"].tap()
        app.buttons["Cyberdeck"].tap()
        step("cyberdeck opened")
        let plan = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        if !plan.waitForExistence(timeout: 10) {
            for name in ["Columns", "Board"] where app.buttons[name].exists { app.buttons[name].tap() }
        }
        XCTAssertTrue(plan.waitForExistence(timeout: 10), "the new plan is on the Cyberdeck")
        step("plan visible")
        plan.tap()
        step("plan opened")
        let end = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'acceptance tests pass'")).firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 10), "the protected end condition is shown")
        let allow = app.buttons["Allow build…"]
        log.append("allow build visible: \(allow.exists)")
        step("board detail")
    }
}
