import XCTest

/// Founder-assisted step for the integrated engineering journey: pairs this simulator with the
/// NetRunner Gateway on this Mac. The owner approves the pop-up on the Mac (never automated).
/// Waits up to 15 minutes for that approval.
final class PairMacTests: NRJourney {
    func testPairThisMac() {
        launch(["-NROpenModels", "YES", "-NRTestBiometricConfirm", "YES"])
        unlock()
        let remote = app.buttons["settings.macRemote"]
        XCTAssertTrue(remote.waitForExistence(timeout: 20), "model settings opened")
        remote.tap()
        step("mac settings")
        let paired = app.staticTexts.matching(NSPredicate(format: "label == 'Connected'")).firstMatch
        if paired.waitForExistence(timeout: 5) { log.append("already paired: " + paired.label); step("already paired"); return }
        let mac = app.buttons["mac.unpaired"]
        XCTAssertTrue(mac.waitForExistence(timeout: 60), "this Mac was found on the LAN")
        log.append("pairing with: " + mac.label)
        mac.tap()
        let confirm = app.buttons["Connect"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Nearby Mac found: Connect? is asked")
        confirm.tap()
        step("connect requested — waiting for the owner to approve on the Mac")
        XCTAssertTrue(paired.waitForExistence(timeout: 900), "owner approved pairing on the Mac")
        log.append(paired.label)
        step("paired")
    }
}
