import XCTest

/// Diagnostic, not a journey: relaunch into the existing conversation and ask one question.
final class DiagnosticAskTests: NRJourney {
    func testAskAfterRelaunch() {
        launch()
        unlock()
        waitIdle(420)
        let (reply, first, total) = ask(ProcessInfo.processInfo.environment["NR_ASK"] ?? "What is my project called?")
        log.append(String(format: "first %.1fs total %.1fs reply: %@", first, total, String(reply.prefix(300))))
    }
}
