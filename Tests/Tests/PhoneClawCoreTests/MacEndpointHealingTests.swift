import XCTest
@testable import PhoneClawCore

final class MacEndpointHealingTests: XCTestCase {
    let old = URL(string: "http://172.16.20.10:18080")!
    let new = URL(string: "http://192.168.50.20:18080")!
    let other = URL(string: "http://192.168.50.30:18080")!

    func testStoredAddressThatAnswersIsKeptWithoutBrowsing() async {
        var browsed = false
        let out = await MacEndpointHealing.resolve(stored: old, check: { _ in .verified },
                                                   candidates: { browsed = true; return [self.new] })
        XCTAssertEqual(out, .init(root: old, healed: nil))
        XCTAssertFalse(browsed)
    }

    func testRejectedTokenIsNotHealedAway() async {
        let out = await MacEndpointHealing.resolve(stored: old, check: { _ in .rejected }, candidates: { [self.new] })
        XCTAssertEqual(out, .init(root: old, healed: nil))
    }

    func testStaleAddressHealsToTheMacThatAcceptsTheToken() async {
        let out = await MacEndpointHealing.resolve(
            stored: old,
            check: { $0 == self.new ? .verified : ($0 == self.other ? .rejected : .unreachable) },
            candidates: { [self.other, self.new] })
        XCTAssertEqual(out, .init(root: new, healed: new))
    }

    func testNothingFoundKeepsStoredSoTheCallerReportsUnreachable() async {
        let out = await MacEndpointHealing.resolve(stored: old, check: { _ in .unreachable }, candidates: { [] })
        XCTAssertEqual(out, .init(root: old, healed: nil))
    }

    func testMissingStoredAddressUsesDiscovery() async {
        let out = await MacEndpointHealing.resolve(stored: nil, check: { _ in .verified }, candidates: { [self.new] })
        XCTAssertEqual(out, .init(root: new, healed: new))
    }
}
