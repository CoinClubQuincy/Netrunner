import XCTest
@testable import PhoneClawCore

/// Regression for the 11-29 device finding: a saved turn whose reply was cut off
/// (app locked mid-generation) showed as a blank bubble.
final class InterruptedReplyRepairTests: XCTestCase {
    func testEmptyAndCursorOnlyRepliesAreBlank() {
        XCTAssertTrue(InterruptedReply.isBlank(isAssistant: true, content: "", hasSkill: false, hasMedia: false))
        XCTAssertTrue(InterruptedReply.isBlank(isAssistant: true, content: " ▍\n", hasSkill: false, hasMedia: false))
    }

    func testRealRepliesSkillCardsAndUserTurnsAreKept() {
        XCTAssertFalse(InterruptedReply.isBlank(isAssistant: true, content: "Four.", hasSkill: false, hasMedia: false))
        XCTAssertFalse(InterruptedReply.isBlank(isAssistant: true, content: "", hasSkill: true, hasMedia: false))
        XCTAssertFalse(InterruptedReply.isBlank(isAssistant: true, content: "", hasSkill: false, hasMedia: true))
        XCTAssertFalse(InterruptedReply.isBlank(isAssistant: false, content: "", hasSkill: false, hasMedia: false))
    }

    private typealias Turn = (role: String, text: String)
    private func seen(_ turns: [Turn]) -> [String] {
        InterruptedReply.modelHistory(turns, isUser: { $0.role == "user" },
                                      isAssistant: { $0.role == "assistant" }, content: { $0.text }).map(\.text)
    }

    func testModelHistoryDropsInterruptedExchangesOnly() {
        let note = InterruptedReply.note
        let history: [Turn] = [
            ("user", "ARE YOU WORKING"), ("assistant", note),
            ("user", "HELLO STELLA"), ("assistant", "Hello! How can I help you today?"),
            ("user", "Summarize that in three points."), ("assistant", note),
            ("user", "What information can you recall"),
        ]
        XCTAssertEqual(seen(history), ["HELLO STELLA", "Hello! How can I help you today?", "What information can you recall"])
    }

    func testModelHistoryKeepsRepliesThatMerelyMentionTheNote() {
        let history: [Turn] = [("user", "Recall?"), ("assistant", "The previous response said \(InterruptedReply.note)")]
        XCTAssertEqual(seen(history).count, 2)
    }
}
