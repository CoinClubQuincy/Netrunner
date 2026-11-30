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
}
