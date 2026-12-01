import XCTest
@testable import PhoneClawCore

final class GuardedSkillRouterTests: XCTestCase {
    private let enabledSkills: Set<String> = ["calendar", "reminders", "translate"]

    func testCalendarMeetingWithRelativeTimeRoutesToCalendar() {
        let decision = GuardedSkillRouter.route(
            for: "明天下午两点产品评审会",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertEqual(decision?.action, .useSkill)
        XCTAssertEqual(decision?.skillID, "calendar")
        XCTAssertEqual(decision?.reason, "calendar_intent_time")
    }

    func testDirectAnswerQuestionBlocksSkillRouting() {
        let decision = GuardedSkillRouter.route(
            for: "解释一下什么是本地模型",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertEqual(decision?.action, .answerDirectly)
        XCTAssertNil(decision?.skillID)
        XCTAssertEqual(decision?.reason, "direct_answer")
    }

    func testTellMeAboutDoesNotSuppressExplicitOperationalRequests() {
        XCTAssertNil(GuardedSkillRouter.route(
            for: "Tell me about the current system status on my iPhone.",
            enabledSkillIDs: ["stella-system"]
        ))
    }

    func testExplanatoryQuestionAboutStellaAnswersDirectly() {
        // Regression 11-29: this routed to stella-system-inspect in the simulator.
        for q in ["Tell me about \"Stella\" in NetRunner and what it depends on.",
                  "Give me a concrete example.",
                  "What does Cyberdeck do?",
                  "How does Stella decide which model to use?"] {
            XCTAssertEqual(GuardedSkillRouter.route(for: q.lowercased(), enabledSkillIDs: ["stella-system"])?.action,
                           .answerDirectly, q)
        }
    }

    func testExplanatoryPhrasingWithLiveStateStillRoutes() {
        for q in ["Tell me about my phone storage.", "Describe the current network.", "What does my calendar look like?"] {
            XCTAssertNotEqual(GuardedSkillRouter.route(for: q.lowercased(), enabledSkillIDs: ["stella-system", "calendar"])?.action,
                              .answerDirectly, q)
        }
    }

    func testReminderWithTimeRoutesToReminders() {
        let decision = GuardedSkillRouter.route(
            for: "明天上午提醒我给客户发材料",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertEqual(decision?.action, .useSkill)
        XCTAssertEqual(decision?.skillID, "reminders")
        XCTAssertEqual(decision?.reason, "reminder_intent")
    }

    func testTranslateRequestRoutesToTranslate() {
        let decision = GuardedSkillRouter.route(
            for: "把这句话翻译成英文",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertEqual(decision?.action, .useSkill)
        XCTAssertEqual(decision?.skillID, "translate")
        XCTAssertEqual(decision?.reason, "translate_intent")
    }

    func testMeetingWithoutTimeOrVerbDoesNotRoute() {
        let decision = GuardedSkillRouter.route(
            for: "产品评审会",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertNil(decision)
    }

    func testOrdinaryChatDoesNotRoute() {
        let decision = GuardedSkillRouter.route(
            for: "今天心情不错",
            enabledSkillIDs: enabledSkills
        )

        XCTAssertNil(decision)
    }

    func testDisabledSkillDoesNotRoute() {
        let decision = GuardedSkillRouter.route(
            for: "明天下午两点产品评审会",
            enabledSkillIDs: ["reminders", "translate"]
        )

        XCTAssertNil(decision)
    }

    func testCanonicalSkillMappingIsApplied() {
        let decision = GuardedSkillRouter.route(
            for: "明天下午两点产品评审会",
            enabledSkillIDs: ["calendar_v2"],
            canonicalSkillID: { raw in raw == "calendar" ? "calendar_v2" : raw }
        )

        XCTAssertEqual(decision?.action, .useSkill)
        XCTAssertEqual(decision?.skillID, "calendar_v2")
    }

    // Run 24 live-model lane: routing errors before the model ran.
    func testDraftingAnEmailToAnAddressIsCommunicationsNotContacts() {
        let skills: Set<String> = ["contacts", "stella-communications"]
        for text in ["Draft an email to alice@example.com saying the demo moved to Friday.",
                     "Write a text message to Sam that I'm late.",
                     "Send a message to bob@example.com about lunch."] {
            let d = GuardedSkillRouter.route(for: text, enabledSkillIDs: skills)
            XCTAssertEqual(d?.skillID, "stella-communications", text)
        }
        // Editing a contact's email stays a contacts request.
        XCTAssertEqual(GuardedSkillRouter.route(for: "Update Alice's contact email to alice@example.com",
                                                enabledSkillIDs: skills)?.skillID, "contacts")
        // A commit message is not a message to someone.
        XCTAssertNotEqual(GuardedSkillRouter.route(for: "Write a commit message for this change",
                                                   enabledSkillIDs: skills)?.skillID, "stella-communications")
    }

    func testRememberWithoutATimeStaysInTheConversation() {
        let skills: Set<String> = ["reminders"]
        for text in ["Remember this code word: falcon. Just reply ok.", "Keep in mind that my project is Eden."] {
            let d = GuardedSkillRouter.route(for: text, enabledSkillIDs: skills)
            XCTAssertEqual(d?.action, .answerDirectly, text)
        }
        XCTAssertEqual(GuardedSkillRouter.route(for: "Remind me tomorrow at 9am to call Sam",
                                                enabledSkillIDs: skills)?.skillID, "reminders")
    }

    func testConfirmedCallReplyIsThePayloadText() {
        XCTAssertEqual(PendingConfirmationText.reply(from: #"{"success":true,"result":"Draft opened for alice@example.com."}"#),
                       "Draft opened for alice@example.com.")
        XCTAssertEqual(PendingConfirmationText.reply(from: #"{"success":false,"error":"Not done."}"#), "Not done.")
        XCTAssertEqual(PendingConfirmationText.reply(from: "plain"), "plain")
        XCTAssertEqual(QuickDialogueAct.loadedQuickhackReply("Yes, open the draft."), .run)
        XCTAssertEqual(QuickDialogueAct.loadedQuickhackReply("No, don't send it."), .decline)
    }
}
