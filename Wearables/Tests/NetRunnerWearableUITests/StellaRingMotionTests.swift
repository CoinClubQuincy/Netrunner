import XCTest
@testable import NetRunnerWearableUI

final class StellaRingMotionTests: XCTestCase {
    private func m(_ a: StellaActivity, _ level: Double = 0, reduce: Bool = false) -> StellaRingMotion {
        StellaRingMotion.motion(for: a, level: level, reduceMotion: reduce)
    }

    func testReadyIsCalm() {
        let r = m(.ready, 1)
        XCTAssertEqual(r.spin, 0)
        XCTAssertEqual(r.ripple, 0)
    }

    func testEachStateIsVisuallyDistinct() {
        let all = StellaActivity.allCases.map { m($0, 0.5) }
        XCTAssertEqual(Set(all.map { "\($0)" }).count, all.count, "every state reads differently")
    }

    func testThinkingAndExecutingOrbitSpeakingAndListeningRipple() {
        XCTAssertGreaterThan(m(.thinking).spin, 0)
        XCTAssertGreaterThan(m(.executing).spin, 0)
        XCTAssertGreaterThan(m(.speaking).ripple, 0)
        XCTAssertGreaterThan(m(.listening).ripple, 0)
    }

    func testAudioLevelDrivesSpeechAndIsClamped() {
        XCTAssertGreaterThan(m(.speaking, 1).ripple, m(.speaking, 0).ripple)
        XCTAssertGreaterThan(m(.listening, 1).scale, m(.listening, 0).scale)
        XCTAssertEqual(m(.speaking, 5), m(.speaking, 1))
        XCTAssertEqual(m(.speaking, -3), m(.speaking, 0))
        XCTAssertEqual(m(.speaking, .nan), m(.speaking, 0))
    }

    func testReduceMotionStopsAllMotion() {
        for a in StellaActivity.allCases {
            XCTAssertEqual(m(a, 1, reduce: true), .still)
        }
    }
}
