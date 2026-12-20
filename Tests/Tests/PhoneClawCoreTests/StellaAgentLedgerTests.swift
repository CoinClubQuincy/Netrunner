import XCTest
@testable import PhoneClawCore

final class StellaAgentLedgerTests: XCTestCase {
    func testSubmittedObjectiveIsInFlightUntilTerminal() {
        var l = StellaAgentLedger()
        l.submitted(id: "o1", title: "Diagnose deploy")
        XCTAssertEqual(l.activeCount(runningSessions: 0), 1)
        l.observed(id: "o1", state: "awaiting_approval", terminal: false)
        XCTAssertTrue(l.summary(runningSessions: 0).contains("awaiting approval"))
        l.observed(id: "o1", state: "succeeded", terminal: true)
        XCTAssertEqual(l.activeCount(runningSessions: 0), 0)
        XCTAssertEqual(l.summary(runningSessions: 0), "Nothing is running in the background.")
    }

    func testResubmitDoesNotDuplicateAndUnknownIdsAreIgnored() {
        var l = StellaAgentLedger()
        l.submitted(id: "o1", title: "A")
        l.submitted(id: "o1", title: "A")
        l.observed(id: "zz", state: "running", terminal: false)
        XCTAssertEqual(l.objectives.count, 1)
    }

    func testCountIncludesRunningSessionsAndIsBounded() {
        var l = StellaAgentLedger()
        for i in 0..<30 { l.submitted(id: "o\(i)", title: "T\(i)") }
        XCTAssertEqual(l.objectives.count, StellaAgentLedger.capacity)
        XCTAssertEqual(l.objectives.first?.id, "o10", "oldest entries drop first")
        XCTAssertEqual(l.activeCount(runningSessions: 2), StellaAgentLedger.capacity + 2)
        XCTAssertTrue(StellaAgentLedger().summary(runningSessions: 2).contains("2 agent sessions"))
    }

    func testLedgerSurvivesRelaunchEncoding() throws {
        var l = StellaAgentLedger()
        l.submitted(id: "o1", title: "Keep me")
        let back = try JSONDecoder().decode(StellaAgentLedger.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(back, l)
    }
}
