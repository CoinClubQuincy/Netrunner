import XCTest

/// Golden Journey 06 (C6) — contextual greeting on open (simulator, deterministic lane: no model
/// output involved). Open, unlock, read Stella's greeting; check it against what the app itself
/// shows (the number of plans on the Cyberdeck Board, the pairing clause), then tap greeting
/// items and confirm each opened the exact place. No project names are hard-coded: titles are
/// read from the greeting and looked up on the destination screen.
final class GoldenJourney6GreetingTests: NRJourney {
    private let numberWords = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]

    func testGreetingReflectsRealStateAndOpensPlaces() {
        launch(["-netrunner.quickhack.enabled", "YES", "-NRNewConversation", "YES"])
        unlock()

        let greeting = app.staticTexts["stella.greeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 20), "Stella greets on open")
        let sentence = greeting.label
        log.append("greeting: " + sentence)
        XCTAssertTrue(sentence.hasPrefix("Ready when you are."), "greeting opens with the spec line")
        step("greeting")

        // Plan count as the greeting states it (absent clause = no plans).
        let claimed = planCount(in: sentence)
        log.append("greeting plan count: \(claimed.map(String.init) ?? "none stated")")
        if claimed != nil {
            XCTAssertTrue(sentence.contains("is paired.") || sentence.contains("No Mac is paired."),
                          "with plans on the Board the greeting states the Mac pairing")
        }
        if sentence.contains("is paired."), !sentence.contains("No Mac is paired.") {
            XCTAssertTrue(sentence.contains("Your Mac “"), "a paired Mac is named")
        }

        // Items read now, before navigating away.
        let boardItem = app.buttons["stella.greeting.board"].firstMatch
        let terminalItem = app.buttons["stella.greeting.terminal"].firstMatch
        let quickhackItem = app.buttons["stella.greeting.quickhacks"]
        XCTAssertTrue(quickhackItem.exists, "Quickhack mode on: the library is offered")
        let boardTitle = boardItem.exists ? boardItem.label : nil
        let terminalTitle = terminalItem.exists ? terminalItem.label : nil
        log.append("items: board=\(boardTitle ?? "-") terminal=\(terminalTitle ?? "-") quickhacks=\(quickhackItem.exists)")

        // Cross-check the count against the Board itself: one "Edit" per plan column.
        openBoard()
        let empty = app.staticTexts["No saved plans"]
        let columns = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'board.column.'"))
        let shown = empty.exists ? 0 : columns.count
        log.append("board plan columns: \(shown)")
        XCTAssertEqual(claimed ?? 0, shown, "greeting plan count matches the Board")
        step("board count")
        backToStella()

        if let title = boardTitle {
            XCTAssertTrue(app.buttons["stella.greeting.board"].firstMatch.waitForExistence(timeout: 10))
            app.buttons["stella.greeting.board"].firstMatch.tap()
            XCTAssertTrue(app.buttons["Board"].waitForExistence(timeout: 10), "Cyberdeck opened")
            let plan = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
            var opened = false
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, !opened {
                opened = app.buttons["Board"].isSelected && onScreen(plan)
                if !opened { usleep(300_000) }
            }
            XCTAssertTrue(opened, "board item opens that plan on the Board")
            step("board item")
            backToStella()
        }

        if terminalTitle != nil {
            XCTAssertTrue(app.buttons["stella.greeting.terminal"].firstMatch.waitForExistence(timeout: 10))
            app.buttons["stella.greeting.terminal"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Multi-Terminal"].waitForExistence(timeout: 10),
                          "terminal item opens Multi-Terminal")
            step("terminal item")
            backToStella()
        }

        XCTAssertTrue(app.buttons["stella.greeting.quickhacks"].waitForExistence(timeout: 10))
        app.buttons["stella.greeting.quickhacks"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["quickhack.create"].waitForExistence(timeout: 10),
                      "Quickhacks item opens the hexagon library")
        step("quickhack item")
    }

    /// "Three plans are on the Board" → 3; nil when the greeting states no plan count.
    private func planCount(in sentence: String) -> Int? {
        let lower = sentence.lowercased()
        guard let range = lower.range(of: #"([a-z0-9]+) plans? (is|are) on the board"#, options: .regularExpression)
        else { return nil }
        let word = String(lower[range].split(separator: " ").first ?? "")
        return numberWords.firstIndex(of: word) ?? Int(word)
    }

    /// Work screens show the navigation button in their bar; the drawer's first row is Stella.
    private func backToStella() {
        // The drawer's Stella row by id: "Stella" alone also matches the header's page
        // toggle (run 30), and XCUITest taps on the system Switch screen menu are not
        // reliably delivered (runs 34-35; the menu itself is checked in openScreen uses).
        let nav = app.buttons["Open navigation"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10))
        nav.tap()
        let stella = app.buttons["drawer.Stella"]
        XCTAssertTrue(stella.waitForExistence(timeout: 5))
        stella.tap()
        XCTAssertTrue(app.staticTexts["stella.greeting"].waitForExistence(timeout: 10), "greeting shows again")
    }
}
