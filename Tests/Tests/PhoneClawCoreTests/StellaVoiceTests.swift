import XCTest
@testable import PhoneClawCore

final class StellaVoiceTests: XCTestCase {
    private typealias C = StellaVoice.Candidate

    func testPinnedVoiceWinsOverOtherPremiumVoices() {
        let installed = [
            C(identifier: "com.apple.voice.premium.en-US.Aaron", language: "en-US", qualityRank: 2),
            C(identifier: "com.apple.voice.enhanced.en-US.Zoe", language: "en-US", qualityRank: 1),
        ]
        XCTAssertEqual(StellaVoice.choose(language: "en-US", installed: installed),
                       "com.apple.voice.enhanced.en-US.Zoe",
                       "an installed pinned voice beats an unpinned premium one")
    }

    func testPinOrderIsRespected() {
        let installed = StellaVoice.canonical.reversed().map { C(identifier: $0, language: "en-US", qualityRank: 2) }
        XCTAssertEqual(StellaVoice.choose(language: "en-US", installed: installed), StellaVoice.canonical.first)
    }

    func testWithoutPinsBestQualityThenStableIdentifier() {
        let installed = [
            C(identifier: "b.enhanced", language: "en-GB", qualityRank: 1),
            C(identifier: "z.premium", language: "en-AU", qualityRank: 2),
            C(identifier: "a.premium", language: "en-US", qualityRank: 2),
            C(identifier: "x.default", language: "en-US", qualityRank: 0),
        ]
        XCTAssertEqual(StellaVoice.choose(language: "en-US", installed: installed), "a.premium")
        // Same answer regardless of listing order: Stella never changes voice between launches.
        XCTAssertEqual(StellaVoice.choose(language: "en-US", installed: installed.reversed()), "a.premium")
    }

    func testDefaultOnlyFallsBackToSystemVoice() {
        let installed = [C(identifier: "x.default", language: "en-US", qualityRank: 0)]
        XCTAssertNil(StellaVoice.choose(language: "en-US", installed: installed))
    }

    func testOtherLanguagesNeverGetAnEnglishPin() {
        let installed = [
            C(identifier: StellaVoice.canonical[0], language: "en-US", qualityRank: 2),
            C(identifier: "ja.enhanced", language: "ja-JP", qualityRank: 1),
        ]
        XCTAssertEqual(StellaVoice.choose(language: "ja-JP", installed: installed), "ja.enhanced")
    }
}
