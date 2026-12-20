import XCTest
@testable import PhoneClawCore

final class StellaCommentaryTurnTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func testSilenceBeforeAnyWordsNeverEndsTheTurn() {
        let turn = StellaCommentaryTurn()
        XCTAssertFalse(turn.turnIsOver(at: t0.addingTimeInterval(30)))
    }

    func testTurnEndsAfterSilenceFollowingWords() {
        var turn = StellaCommentaryTurn()
        turn.heard("what happened", at: t0)
        XCTAssertFalse(turn.turnIsOver(at: t0.addingTimeInterval(1.0)))
        XCTAssertTrue(turn.turnIsOver(at: t0.addingTimeInterval(StellaCommentaryTurn.endOfTurnSilence)))
    }

    func testNewWordsRestartTheSilenceWindow() {
        var turn = StellaCommentaryTurn()
        turn.heard("what happened", at: t0)
        turn.heard("what happened with the deploy", at: t0.addingTimeInterval(1.0))
        XCTAssertFalse(turn.turnIsOver(at: t0.addingTimeInterval(1.5)))
        XCTAssertTrue(turn.turnIsOver(at: t0.addingTimeInterval(2.4)))
    }

    func testRepeatedIdenticalPartialsDoNotRestartTheWindow() {
        var turn = StellaCommentaryTurn()
        turn.heard("status", at: t0)
        turn.heard(" status ", at: t0.addingTimeInterval(1.0))
        XCTAssertTrue(turn.turnIsOver(at: t0.addingTimeInterval(1.3)))
    }

    func testRelistenOnlyWhenOpenIdleAndStellaJustStopped() {
        XCTAssertTrue(StellaCommentaryTurn.shouldRelisten(open: true, wasSpeaking: true, nowSpeaking: false, generating: false, recording: false))
        XCTAssertFalse(StellaCommentaryTurn.shouldRelisten(open: false, wasSpeaking: true, nowSpeaking: false, generating: false, recording: false))
        XCTAssertFalse(StellaCommentaryTurn.shouldRelisten(open: true, wasSpeaking: true, nowSpeaking: false, generating: true, recording: false))
        XCTAssertFalse(StellaCommentaryTurn.shouldRelisten(open: true, wasSpeaking: true, nowSpeaking: false, generating: false, recording: true))
        XCTAssertFalse(StellaCommentaryTurn.shouldRelisten(open: true, wasSpeaking: false, nowSpeaking: false, generating: false, recording: false))
    }
}
