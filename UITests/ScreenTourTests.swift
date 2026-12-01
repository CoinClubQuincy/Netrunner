import XCTest

/// Screen tour for the polish pass: visits each screen once and attaches a screenshot.
/// Deterministic lane (no model turns). It asserts only that each screen opened.
final class ScreenTourTests: NRJourney {
    func testTour() {
        launch(["-netrunner.quickhack.enabled", "YES", "-NRNewConversation", "YES"])
        unlock()
        XCTAssertTrue(app.staticTexts["stella.greeting"].waitForExistence(timeout: 20))
        step("stella")

        openScreen("Multi-Terminal")
        sleep(1); step("multi-terminal")

        openBoard()
        sleep(1); step("board")
        app.buttons["Map"].tap()
        sleep(2); step("map")
        app.buttons["Observation runs"].firstMatch.tap()
        sleep(2); step("runs")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        drawer("Settings")
        sleep(1); step("settings")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        drawer("Quickhacks")
        XCTAssertTrue(app.descendants(matching: .any)["quickhack.create"].waitForExistence(timeout: 10))
        sleep(1); step("quickhacks")
        app.buttons["Close"].firstMatch.tap()
        sleep(1)

        drawer("History")
        sleep(1); step("history")
    }

    private func drawer(_ row: String) {
        let nav = app.buttons["Open navigation"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10), "navigation button for \(row)")
        nav.tap()
        let item = app.buttons["drawer." + row]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "drawer row \(row)")
        sleep(1); step("drawer-" + row)
        item.tap()
    }
}
