import XCTest

/// Shared helpers for the NetRunner golden journeys (simulator). Each step saves a
/// screenshot attachment and appends a timed line to the journey log.
class NRJourney: XCTestCase {
    var app: XCUIApplication!
    var log: [String] = []
    var t0 = Date()

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        t0 = Date()
    }

    /// Journeys that don't certify Face ID use the debug-simulator test unlock, so an
    /// intermittent simulated Face ID can't fail an unrelated journey. Journey 1 passes
    /// realFaceID: true.
    ///
    /// Unattended runs (the swarm sets NR_ON_DEVICE_MODEL=1) pin the simulator's own on-device
    /// model for the launch, with the feature flag it loads under, so no journey can send a
    /// question to an account whatever model is saved in the app. A journey that names a
    /// model itself keeps its choice.
    func launch(_ extra: [String] = [], realFaceID: Bool = false) {
        var local: [String] = []
        if ProcessInfo.processInfo.environment["NR_ON_DEVICE_MODEL"] == "1" {
            local = ["-ENABLE_FOUNDATION_MODELS_INFERENCE_SERVICE", "YES"]
            if !extra.contains("-PhoneClaw.selectedModelID") {
                local += ["-PhoneClaw.selectedModelID", "foundation::system-language-model"]
            }
        }
        // The first launch of a test session installs the app. If a copy from an earlier session
        // is still alive, iOS relaunches it in the background as the install ends, without this
        // journey's launch arguments, and the session can end up driving that copy (2026-12-22,
        // two sessions in seven: created with one program argument, so no test unlock, and the
        // lock screen waited for a real Face ID match). One throwaway launch absorbs the
        // install; every later launch replaces a copy this session started itself.
        if !Self.installAbsorbed {
            Self.installAbsorbed = true
            app.launchArguments = []
            app.launch()
            app.terminate()
            log.append("first launch of the session: one launch and quit to absorb the install")
        }
        app.launchArguments = extra + local + (realFaceID ? [] : ["-NRTestUnlock", "YES"])
        app.launch()
        step("launched")
    }

    private static var installAbsorbed = false

    func step(_ name: String) {
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        log.append("\(ms)ms \(name)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = String(format: "%03d-", log.count) + name.replacingOccurrences(of: " ", with: "-")
        shot.lifetime = .keepAlways
        add(shot)
    }

    override func tearDown() {
        let a = XCTAttachment(string: log.joined(separator: "\n"))
        a.name = "journey-log"; a.lifetime = .keepAlways
        add(a)
    }

    /// Unlock: the runner script approves simulated Face ID while the test waits.
    func unlock() {
        let auth = app.buttons["lock.authenticate"]
        // A tap during the launch transition can be lost (run 26, J3b stayed locked): retry
        // while the lock screen is still up.
        for _ in 0..<4 {
            if auth.waitForExistence(timeout: 15) { auth.tap() }
            if app.buttons["stella.mic"].waitForExistence(timeout: 15) { break }
        }
        XCTAssertTrue(app.buttons["stella.mic"].waitForExistence(timeout: 30), "Stella is reachable after Face ID")
        step("unlocked")
    }

    var mic: XCUIElement { app.buttons["stella.mic"] }

    /// Waits until Stella is idle again (not generating, not transcribing).
    func waitIdle(_ timeout: TimeInterval = 180) {
        let deadline = Date().addingTimeInterval(timeout)
        let loading = app.staticTexts["Loading model"]
        while Date() < deadline {
            let label = mic.label
            if mic.exists, mic.isEnabled, !loading.exists,
               !label.contains("Stop"), !label.contains("Transcribing") { return }
            usleep(250_000)
        }
        XCTFail("Stella did not become idle within \(Int(timeout)) s")
    }

    /// Reads the newest reply from one snapshot of the whole screen, so a bubble that changes
    /// while streaming cannot fail the query mid-read. Uses the last "stella.response" node in
    /// screen order and every text beneath it.
    var lastResponseText: String {
        guard let root = try? app.snapshot() else { return "" }
        var last: XCUIElementSnapshot?
        func find(_ s: XCUIElementSnapshot) {
            if s.identifier == "stella.response" { last = s }
            s.children.forEach(find)
        }
        find(root)
        guard let node = last else { return "" }
        var parts: [String] = []
        func walk(_ s: XCUIElementSnapshot) {
            let v = (s.value as? String) ?? ""
            if !s.label.isEmpty { parts.append(s.label) } else if !v.isEmpty { parts.append(v) }
            s.children.forEach(walk)
        }
        walk(node)
        return parts.joined(separator: " ")
    }

    var responseCount: Int { app.descendants(matching: .any).matching(identifier: "stella.response").count }

    /// Types nothing: puts text on the simulator pasteboard and uses the in-app Paste button.
    func pasteMessage(_ text: String) {
        UIPasteboard.general.string = text
        let paste = app.buttons["Paste message"]
        XCTAssertTrue(paste.waitForExistence(timeout: 10))
        let draft = app.descendants(matching: .any)["stella.reviewDraft"]
        for _ in 0..<3 where !draft.exists {
            paste.tap()
            if draft.waitForExistence(timeout: 5) { break }
            UIPasteboard.general.string = text
        }
        XCTAssertTrue(draft.exists, "pasted text in review")
    }

    func send() {
        let s = app.buttons["stella.send"]
        XCTAssertTrue(s.waitForExistence(timeout: 10))
        s.tap()
    }

    /// Sends and returns (reply text, seconds to first reply text, seconds total).
    @discardableResult
    func ask(_ text: String, timeout: TimeInterval = 180) -> (String, Double, Double) {
        // Bubbles load lazily, so the visible count can stay the same; detect a new reply by
        // the last reply's text changing.
        let beforeText = lastResponseText
        pasteMessage(text)
        let start = Date()
        send()
        var first: Double = -1
        let deadline = start.addingTimeInterval(timeout)
        while Date() < deadline {
            let now = lastResponseText
            if first < 0, now != beforeText, !now.trimmingCharacters(in: .whitespaces).isEmpty {
                first = Date().timeIntervalSince(start)
            }
            if first >= 0, mic.isEnabled, !mic.label.contains("Stop") { break }
            usleep(200_000)
        }
        let total = Date().timeIntervalSince(start)
        let reply = lastResponseText
        log.append(String(format: "ask %.1fs first, %.1fs total: %@", first, total, String(text.prefix(50))))
        log.append("  reply: " + String(reply.prefix(160)))
        step("reply \(String(text.prefix(24)))")
        return (reply, first, total)
    }

    /// Opens a screen from the Stella header menu ("Switch screen"), retrying until the menu shows.
    func openScreen(_ title: String) {
        // Work screens' menu items carry ids; a bare title can also match other buttons
        // (e.g. the header's "Stella" page toggle, run 30).
        let byID = app.buttons["nav.screen." + title]
        let item = app.buttons[title]
        for _ in 0..<3 {
            app.buttons["Switch screen"].firstMatch.tap()
            // Menu items can report no activation point while plainly on screen (runs 33-34):
            // tap the item's frame centre once the menu has settled.
            for e in [byID, item] where e.waitForExistence(timeout: 3) {
                usleep(600_000)
                if e.isHittable { e.tap() } else { e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
                return
            }
        }
        XCTFail("could not open \(title) from the Switch screen menu")
    }

    /// Cyberdeck › Board, retried: a tap while the Switch screen menu is still closing is lost
    /// (run 24, J3b). Done when the Board's own content is showing.
    func openBoard() {
        openScreen("Cyberdeck")
        let board = app.buttons["Board"]
        XCTAssertTrue(board.waitForExistence(timeout: 10), "Board control")
        let shown = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'board.'")).firstMatch
        log.append("Board matches: \(app.buttons.matching(identifier: "Board").count) frame \(board.frame) hittable \(board.isHittable)")
        for _ in 0..<3 {
            board.tap()
            if shown.waitForExistence(timeout: 4) || app.staticTexts["No saved plans"].exists { return }
        }
        XCTFail("the Board did not open")
    }

    /// True when the element has a frame inside the window (no hittability query, which fails
    /// for elements scrolled off screen).
    func onScreen(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let f = e.frame, w = app.windows.firstMatch.frame
        return !f.isEmpty && w.intersects(f) && f.midX > w.minX && f.midX < w.maxX
    }
}
