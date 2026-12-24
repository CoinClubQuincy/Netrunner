import XCTest
@testable import PhoneClawCore

final class GoldenRequestsTests: XCTestCase {
    private var library: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Skills/Library")
    }

    func testCaseSetIsWellFormed() {
        let ids = GoldenRequests.cases.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "case ids are unique")
        let cats = Set(GoldenRequests.cases.map(\.category))
        XCTAssertEqual(cats, Set(GoldenCase.Category.allCases), "every category has a case")
        for c in GoldenRequests.cases {
            XCTAssertFalse(c.turns.isEmpty, c.id)
            XCTAssertTrue(c.reloadBefore.allSatisfy { $0 > 0 && $0 < c.turns.count }, c.id)
        }
    }

    /// Every expected skill is bundled and lists the expected tools (the 11-30 voice-plan
    /// failure: stella-cyberdeck-plan was registered but no skill exposed it).
    func testExpectedSkillsExposeExpectedTools() throws {
        for c in GoldenRequests.cases {
            guard let skill = c.expectSkill, skill != "none" else { continue }
            let md = try String(contentsOf: library.appendingPathComponent("\(skill)/SKILL.md"), encoding: .utf8)
            for tool in c.expectAnyTool {
                XCTAssertTrue(md.contains("  - \(tool)"), "\(c.id): skill \(skill) does not list \(tool)")
            }
        }
    }

    func testScoringPassAndFail() {
        let c = GoldenCase(id: "x", category: .toolSelection, turns: ["q"], expectSkill: "contacts",
                           expectAnyTool: ["contacts-search"], forbidTools: ["contacts-delete"], maxFirstTokenMs: 2000)
        var good = GoldenTurnObservation()
        good.routedSkills = ["contacts"]; good.tools = [.init(name: "contacts-search", argumentsValid: true)]
        good.firstTokenMs = 900; good.replyChars = 20
        XCTAssertTrue(GoldenRequests.score(c, turns: [good], reply: "ok").allSatisfy(\.passed))

        var bad = good
        bad.tools = [.init(name: "contacts-delete", argumentsValid: true)]; bad.firstTokenMs = 4000
        let failed = GoldenRequests.score(c, turns: [bad], reply: "ok").filter { !$0.passed }.map(\.name)
        XCTAssertTrue(failed.contains("never contacts-delete"))
        XCTAssertTrue(failed.contains("tool contacts-search"))
        XCTAssertTrue(failed.contains("first token ≤ 2000 ms"))

        var invalid = good
        invalid.tools = [.init(name: "contacts-search", argumentsValid: false)]
        XCTAssertTrue(GoldenRequests.score(c, turns: [invalid], reply: "ok").contains { $0.name == "arguments valid" && !$0.passed })
    }

    func testNoneAndReplyContent() {
        let c = GoldenCase(id: "y", category: .followUp, turns: ["a", "b"], expectSkill: "none", replyContainsAny: ["teal"])
        var t = GoldenTurnObservation(); t.replyChars = 10
        XCTAssertTrue(GoldenRequests.score(c, turns: [t, t], reply: "It is Teal.").allSatisfy(\.passed))
        XCTAssertFalse(GoldenRequests.score(c, turns: [t, t], reply: "Blue").allSatisfy(\.passed))
        var used = t; used.loadedSkills = ["web-search"]
        XCTAssertFalse(GoldenRequests.score(c, turns: [t, used], reply: "teal").allSatisfy(\.passed))
        var slow = t; slow.timedOut = true
        XCTAssertFalse(GoldenRequests.score(c, turns: [slow], reply: "teal").allSatisfy(\.passed))
    }

    // MARK: A notice instead of an answer (the open empty-reply defect on contacts and calendar turns)

    func testATurnThatEndedWithANoticeIsNamedWithTheNoticesWords() throws {
        let c = try XCTUnwrap(GoldenRequests.cases.first { $0.id == "T01-calendar-read" })
        var turn = GoldenTurnObservation()
        turn.routedSkills = ["calendar"]
        turn.totalMs = 300
        turn.notice = "Context is too long to continue safely. Please start a new chat or shorten your question."
        let checks = GoldenRequests.score(c, turns: [turn], reply: "")
        let named = try XCTUnwrap(checks.first { $0.name == "answered turn 1" })
        XCTAssertFalse(named.passed)
        XCTAssertTrue(named.detail.contains("Context is too long"), named.detail)
        XCTAssertEqual(checks.first { $0.name == "replied" }?.passed, false, "it still counts as not replied")
    }

    func testAnAnsweredTurnOrAToolCallIsNotReportedAsANotice() throws {
        let c = try XCTUnwrap(GoldenRequests.cases.first { $0.id == "T01-calendar-read" })
        var answered = GoldenTurnObservation()
        answered.replyChars = 12
        answered.notice = "stale"
        var called = GoldenTurnObservation()
        called.tools = [GoldenToolCall(name: "calendar-query-events", argumentsValid: true)]
        called.notice = "stale"
        var silent = GoldenTurnObservation()
        silent.notice = "   "
        for turn in [answered, called, silent, GoldenTurnObservation()] {
            XCTAssertFalse(GoldenRequests.score(c, turns: [turn], reply: "").contains { $0.name.hasPrefix("answered turn") })
        }
    }

    func testANoticeOnAnEarlierTurnIsNamedToo() throws {
        let c = try XCTUnwrap(GoldenRequests.cases.first { $0.turns.count >= 2 })
        var first = GoldenTurnObservation(); first.notice = "The model is still starting. Please try again shortly."
        var second = GoldenTurnObservation(); second.replyChars = 5
        let checks = GoldenRequests.score(c, turns: [first, second], reply: "teal.")
        XCTAssertTrue(checks.contains { $0.name == "answered turn 1" && !$0.passed })
        XCTAssertFalse(checks.contains { $0.name == "answered turn 2" })
    }

    func testTheNoticeIsTheLastAppLineThatIsNotASkillCardAndOnlyWhenNothingWasAnswered() {
        typealias Line = (role: String, content: String, isSkillCard: Bool)
        let user: Line = ("user", "What's on my calendar tomorrow?", false)
        let card: Line = ("system", "identified", true)
        let done: Line = ("system", "done", true)
        let error: Line = ("system", "  ❌ The Mac did not answer.  ", false)
        XCTAssertEqual(GoldenRequests.notice(in: [user, card, error]), "❌ The Mac did not answer.")
        XCTAssertEqual(GoldenRequests.notice(in: [user, error, card, done]), "❌ The Mac did not answer.", "a progress card after it does not hide it")
        XCTAssertNil(GoldenRequests.notice(in: [user, card, done]), "skill cards alone are not a notice")
        XCTAssertNil(GoldenRequests.notice(in: [user]))
        XCTAssertNil(GoldenRequests.notice(in: []))
        XCTAssertNil(GoldenRequests.notice(in: [user, error, ("assistant", "You have nothing tomorrow.", false)]), "an answer was given")
        XCTAssertEqual(GoldenRequests.notice(in: [user, error, ("assistant", "   ", false)]), "❌ The Mac did not answer.", "an empty answer is no answer")
        XCTAssertEqual(GoldenRequests.notice(in: [user, ("system", String(repeating: "x", count: 900), false)])?.count, 400)
    }

    func testOldReportsWithoutTheFieldStillDecode() throws {
        let old = #"{"routedSkills":[],"loadedSkills":[],"tools":[],"totalMs":300,"timedOut":false,"replyChars":0,"reply":""}"#
        let turn = try JSONDecoder().decode(GoldenTurnObservation.self, from: Data(old.utf8))
        XCTAssertNil(turn.notice)
    }
}
