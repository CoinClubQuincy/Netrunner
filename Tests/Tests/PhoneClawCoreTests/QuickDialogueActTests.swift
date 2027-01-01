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

    func testExecutionIntentBypassesPlanning() {
        for command in [
            "Deploy the reviewed candidate now",
            "Push the fix and test it",
            "Keep working on the app",
            "Execute this workflow",
            "Write the code right now"
        ] {
            XCTAssertTrue(QuickDialogueAct.isExecutionIntent(command), command)
        }

        XCTAssertFalse(
            QuickDialogueAct.isExecutionIntent("Make a plan called Release checklist. Deploy the app."),
            "explicit plan requests must retain the planner"
        )
        XCTAssertFalse(QuickDialogueAct.isExecutionIntent("What does the deployment workflow do?"))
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

    func testLoadedQuickhackReply() {
        for t in ["Run it.", "yes", "Go", "Yes, run it", "OK do it"] {
            XCTAssertEqual(QuickDialogueAct.loadedQuickhackReply(t), .run, t)
        }
        for t in ["No", "don't run it", "cancel", "wait"] {
            XCTAssertEqual(QuickDialogueAct.loadedQuickhackReply(t), .decline, t)
        }
        for t in ["What does the network check do?", "Add the clock check to it and then tell me what it does"] {
            XCTAssertEqual(QuickDialogueAct.loadedQuickhackReply(t), .other, t)
        }
    }

    func testQuickhackCommandRouting() {
        let saved = ["Morning check", "Chronicle"]
        XCTAssertEqual(QuickDialogueAct.quickhackCommand("Activate the Morning check Quickhack.", saved: saved), .activate("Morning check"))
        XCTAssertEqual(QuickDialogueAct.quickhackCommand("run chronicle", saved: saved), .run("Chronicle"))
        XCTAssertEqual(QuickDialogueAct.quickhackCommand("Stella, run the morning check quickhack", saved: saved), .run("Morning check"))
        XCTAssertEqual(QuickDialogueAct.quickhackCommand("Restore the Morning check Quickhack to revision 1.", saved: saved), .restore("Morning check", 1))
        XCTAssertEqual(QuickDialogueAct.quickhackCommand("Create a Quickhack called Evening sweep that checks free storage and the network.", saved: saved),
                       .create("Evening sweep", ["free storage", "network"]))
        // Not unambiguous: unknown name, unknown check, natural phrasing, existing name.
        XCTAssertNil(QuickDialogueAct.quickhackCommand("Run the deploy script", saved: saved))
        XCTAssertNil(QuickDialogueAct.quickhackCommand("Create a Quickhack called Scan that checks nearby Bluetooth devices and the weather", saved: saved))
        XCTAssertNil(QuickDialogueAct.quickhackCommand("Could you maybe run my morning routine?", saved: saved))
        XCTAssertNil(QuickDialogueAct.quickhackCommand("Create a Quickhack called Chronicle that checks storage", saved: saved))
        XCTAssertNil(QuickDialogueAct.quickhackCommand("Open Cyberdeck", saved: saved))
    }

    func testSavedQuickhackClaimIsCaught() {
        XCTAssertTrue(QuickDialogueAct.claimsExecution("Saved Quickhack 'Morning check 1116' (revision 1) with 2 check(s). Nothing ran."))
        XCTAssertTrue(QuickDialogueAct.claimsExecution("Saved 'Morning check' as revision 2: phone.storage."))
    }

    func testRecordedToolCallIsReplayed() {
        let stored = #"{"phoneclaw_tool_request":{"arguments":{"action":"create","name":"Morning check"},"tool":"stella-quickhack"},"result":"Saved","success":true}"#
        let call = QuickDialogueAct.recordedToolCall(in: stored)
        XCTAssertEqual(call, #"{"arguments":{"action":"create","name":"Morning check"},"name":"stella-quickhack"}"#)
        XCTAssertNil(QuickDialogueAct.recordedToolCall(in: "plain text result"))
    }
}
