import XCTest
@testable import PhoneClawCore

/// Single-pass turns: follow-up classification without a model probe.
final class QuickDialogueActTests: XCTestCase {
    func act(_ s: String) -> String { QuickDialogueAct.classify(s).act }

    func testRefreshAndCorrection() {
        XCTAssertEqual(act("check again"), "refresh_result")
        XCTAssertEqual(act("Refresh it"), "refresh_result")
        XCTAssertEqual(act("No, tomorrow instead"), "correct_parameters")
        XCTAssertEqual(act("actually make it 6pm"), "correct_parameters")
        XCTAssertTrue(QuickDialogueAct.classify("check again").executeTool)
    }

    func testContinueExplainVerify() {
        XCTAssertEqual(act("and tomorrow?"), "continue_task")
        XCTAssertEqual(act("What about Friday?"), "continue_task")
        XCTAssertEqual(act("why?"), "explain_last_result")
        XCTAssertEqual(act("Are you sure?"), "verify_last_result")
        XCTAssertFalse(QuickDialogueAct.classify("why?").executeTool)
    }

    func testCancelAndSmallTalk() {
        XCTAssertEqual(act("never mind"), "cancel_or_reject")
        XCTAssertEqual(act("Thanks!"), "chitchat")
        XCTAssertEqual(act("hey"), "chitchat")
    }

    func testUnrelatedRequestIsNewTaskNotPrevious() {
        let d = QuickDialogueAct.classify("Tell me a joke about cats and dogs at the park")
        XCTAssertEqual(d.act, "new_task")
        XCTAssertFalse(d.targetsPrevious)
        // Long sentences starting with "and" are not treated as short follow-ups.
        XCTAssertEqual(act("and then I want you to write a long story about a dragon who learns to code"), "new_task")
    }

    func testPlanRequestOwnsTurn() {
        XCTAssertTrue(QuickDialogueAct.planRequestOwnsTurn("Make a Cyberdeck plan called Task Library. Steps: implement the task model."))
        XCTAssertTrue(QuickDialogueAct.planRequestOwnsTurn("Create a plan called Health sync. Start: read the steps table."))
        XCTAssertFalse(QuickDialogueAct.planRequestOwnsTurn("How many steps did I take today?"))
        XCTAssertFalse(QuickDialogueAct.planRequestOwnsTurn("What's on my calendar tomorrow?"))
    }

    func testClaimsExecution() {
        for claim in ["Activated 'Morning check'.", "I've sent the email to Alice.", "Done. Created the reminder.",
                      "The event has been scheduled for 3 pm.", "I ran the checks and all passed.",
                      "I have successfully deleted the contact."] {
            XCTAssertTrue(QuickDialogueAct.claimsExecution(claim), claim)
        }
        for plain in ["Two plus two is four.", "I can run that check if you ask me to.",
                      "You just called your project Eden.", "Would you like me to send it?",
                      "A KV cache stores attention keys and values.", "Sent messages appear in your outbox."] {
            XCTAssertFalse(QuickDialogueAct.claimsExecution(plain), plain)
        }
    }
}
