import XCTest

/// Golden Journey 03b — Cyberdeck card voice (ledger 3.03, spec C7): every Board card has its
/// own microphone. Creates a plan through Stella, opens a middle card's microphone, provides
/// a new instruction, reviews it, saves, and checks the card shows it after a relaunch. Also
/// adds a step and checks the protected end condition asks for confirmation.
///
/// The simulator has no speech recognizer, so the instruction arrives through the sheet's
/// Paste button (the same route J3 uses for Stella's message); speech itself is certified on
/// the iPhone.
final class GoldenJourney3bCardVoiceTests: NRJourney {
    func testEditBoardCardByVoice() {
        launch()
        unlock()
        waitIdle(240)
        let stamp = Int(Date().timeIntervalSince1970) % 100000
        let title = "Card Voice \(stamp)"
        let (reply, _, total) = ask("Make a Cyberdeck plan called \(title). Start: open the notes folder. Steps: collect the notes, then summarise them. Evaluation: an independent check reads every summary. Done when: every note has a summary.", timeout: 240)
        log.append(String(format: "plan turn %.1fs", total))
        XCTAssertTrue(reply.lowercased().contains("board") || reply.contains(title) || reply.lowercased().contains("saved"),
                      "Stella reports the saved plan")

        // Stella opens the plan on the Board (C1).
        let column = app.descendants(matching: .any).matching(identifier: "board.column." + title).firstMatch
        XCTAssertTrue(column.waitForExistence(timeout: 30), "the plan's Board column is shown")
        step("board column")

        // Cards in plan order: start, steps…, evaluation, end. Index 1 is the first middle step.
        let mics = column.buttons.matching(identifier: "card.mic")
        XCTAssertGreaterThanOrEqual(mics.count, 4, "every card has its own microphone")
        let stepMic = mics.element(boundBy: 1)
        XCTAssertTrue(stepMic.label.hasPrefix("Edit ") && stepMic.label.hasSuffix(" by voice"), "mic label names its card")
        log.append("step mic: " + stepMic.label)
        stepMic.tap()

        let save = app.buttons["card.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "the card's voice sheet opens")
        XCTAssertTrue(app.descendants(matching: .any)["card.current"].exists, "the current instruction is shown")
        XCTAssertFalse(save.isEnabled, "nothing to save before a new instruction")
        step("card sheet")

        let newText = "Gather notes \(stamp) from every folder"
        provide(newText)
        XCTAssertTrue(reviewText(newText).waitForExistence(timeout: 5), "the new instruction is shown for review")
        step("reviewed")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(waitGone(save, 10), "the sheet closes after saving")
        let edited = column.staticTexts.matching(NSPredicate(format: "label == %@", newText)).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 10), "the card shows the new instruction")
        step("card saved")

        // Add a step by voice: it lands before the independent evaluation.
        let before = column.buttons.matching(identifier: "card.mic").count
        let add = column.buttons["board.addStep"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Add step entry")
        add.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let added = "File summaries \(stamp) by date"
        provide(added)
        save.tap()
        XCTAssertTrue(waitGone(save, 10))
        XCTAssertTrue(column.staticTexts.matching(NSPredicate(format: "label == %@", added)).firstMatch.waitForExistence(timeout: 10),
                      "the added step is on the Board")
        XCTAssertEqual(column.buttons.matching(identifier: "card.mic").count, before + 1, "one more card")
        step("step added")

        // The protected end condition is never changed silently.
        let endMic = column.buttons.matching(identifier: "card.mic").element(boundBy: before)
        endMic.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        provide("Some notes have a summary")
        save.tap()
        let warning = app.alerts["This changes the protected end condition"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5), "editing the end condition asks for confirmation")
        step("end confirmation")
        warning.buttons["Cancel"].tap()
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(save, 10))
        XCTAssertTrue(column.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'every note has a summary'")).firstMatch.exists,
                      "the end condition is unchanged after Cancel")

        // Survives relaunch: read back from the plan store.
        app.terminate()
        launch()
        unlock()
        openScreen("Cyberdeck")
        let board = app.buttons["Board"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        board.tap()
        let column2 = app.descendants(matching: .any).matching(identifier: "board.column." + title).firstMatch
        XCTAssertTrue(column2.waitForExistence(timeout: 15), "the plan is on the Board after relaunch")
        XCTAssertTrue(column2.staticTexts.matching(NSPredicate(format: "label == %@", newText)).firstMatch.waitForExistence(timeout: 10),
                      "the edited card survives relaunch")
        XCTAssertTrue(column2.staticTexts.matching(NSPredicate(format: "label == %@", added)).firstMatch.exists,
                      "the added step survives relaunch")
        step("after relaunch")
    }

    /// Types nothing: the instruction goes on the simulator pasteboard and in through the
    /// sheet's Paste button, then shows in the spoken field for review.
    private func provide(_ text: String) {
        UIPasteboard.general.string = text
        let paste = app.buttons["Paste instruction"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "Paste instruction")
        for _ in 0..<3 {
            paste.tap()
            if reviewText(text).waitForExistence(timeout: 3) { return }
            UIPasteboard.general.string = text
        }
        XCTFail("pasted instruction did not appear for review")
    }

    /// The draft in the spoken field (selectable text may not report as a static text).
    private func reviewText(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
    }

    private func waitGone(_ e: XCUIElement, _ timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline { if !e.exists { return true }; usleep(250_000) }
        return false
    }
}
