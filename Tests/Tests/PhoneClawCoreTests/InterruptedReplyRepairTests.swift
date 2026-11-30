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
}
