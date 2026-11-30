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
}
