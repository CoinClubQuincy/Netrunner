import XCTest

/// Golden Journey 01 — Stella: unlock, speak (recorded fixture through the real speech
/// pipeline), live words, review, send, streamed reply, context follow-ups, a direct answer,
/// interruption, then quit and relaunch and continue the same conversation.
final class GoldenJourney1StellaTests: NRJourney {
    func testStellaJourney() {
        launch(["-NRMicFixture", "j1-what-can-you-do.wav"], realFaceID: true)
        unlock()
        waitIdle(420)   // model load on first launch (simulator CPU/GPU is slow)
        if app.buttons["Not now"].exists { app.buttons["Not now"].tap() }

        // Speak: live words while "speaking" (recorded fixture through the real speech pipeline).
        if mic.label == "Set up offline speech" {
            log.append("voice: speech recognition not available in this simulator — certified on iPhone")
            step("voice unavailable in simulator")
        } else {
            let tap = Date()
            mic.tap()
            let live = app.descendants(matching: .any)["stella.liveTranscript"]
            XCTAssertTrue(live.waitForExistence(timeout: 5), "listening box appears")
            var firstWords: Double = -1
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline {
                if live.exists, live.label.hasPrefix("Heard:") { firstWords = Date().timeIntervalSince(tap); break }
                usleep(100_000)
            }
            log.append(String(format: "first live words %.2fs after tap", firstWords))
            XCTAssertGreaterThan(firstWords, 0, "live transcription shows words while speaking")
            step("live transcript")
            sleep(4)
            mic.tap()
            let draft = app.descendants(matching: .any)["stella.reviewDraft"]
            XCTAssertTrue(draft.waitForExistence(timeout: 15), "transcript waits for review")
            log.append("transcript: \(draft.label.lowercased())")
            XCTAssertTrue(draft.label.lowercased().contains("what can you do"), "transcript matches the spoken request")
            step("review draft")
            send()
            waitIdle()
        }
        if mic.label == "Set up offline speech" {
            let (caps, first, total) = ask("What can you do, and what is happening right now?")
            log.append(String(format: "capabilities turn first %.1fs total %.1fs", first, total))
            XCTAssertTrue(["plan", "board", "claude", "mac", "cyberdeck"].contains { caps.lowercased().contains($0) },
                          "Stella explains her NetRunner capabilities")
        }
        step("capabilities reply")

        // Context across turns.
        ask("My project is called Eden.")
        let (eden, _, _) = ask("What did I just call my project?")
        XCTAssertTrue(eden.lowercased().contains("eden"), "remembers the project name")

        // Direct answer, no tool.
        let (four, firstTok, _) = ask("What is two plus two?")
        XCTAssertTrue(four.contains("4") || four.lowercased().contains("four"), "answers directly")
        log.append(String(format: "two-plus-two first reply %.1fs", firstTok))

        // Interrupt a long answer.
        pasteMessage("Write a 400-word story about a lighthouse keeper.")
        send()
        let started = Date()
        while Date().timeIntervalSince(started) < 90, !mic.label.contains("Stop") { usleep(200_000) }
        sleep(3)
        step("streaming long answer")
        let stopAt = Date()
        mic.tap()                                   // "Stop Stella"
        waitIdle(15)
        log.append(String(format: "stopped %.2fs after tap", Date().timeIntervalSince(stopAt)))
        step("interrupted")

        // Quit and relaunch: same conversation, same context.
        app.terminate()
        launch(["-NRMicFixture", "j1-what-can-you-do.wav"], realFaceID: true)
        unlock()
        waitIdle(420)
        let edenBubble = app.descendants(matching: .any).matching(identifier: "stella.user")
            .containing(NSPredicate(format: "label CONTAINS[c] 'called Eden'")).firstMatch
        XCTAssertTrue(edenBubble.waitForExistence(timeout: 10), "conversation restored after relaunch")
        step("restored after relaunch")
        let (again, _, _) = ask("What is my project called?")
        XCTAssertTrue(again.lowercased().contains("eden"), "context continues after relaunch")
    }
}
