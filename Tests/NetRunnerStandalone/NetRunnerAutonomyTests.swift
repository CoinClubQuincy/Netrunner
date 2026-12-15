import Foundation

// Standalone regression suite for the persistent-autonomy pillar: event-sourced task ledger,
// transition validation, idempotent terminal states + secret-free receipts, restart recovery,
// and transition-derived notifications. Device-agnostic (no connectivity input).
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerAutonomy.swift.

@main
enum NetRunnerAutonomyTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }
    static let t0 = Date(timeIntervalSince1970: 1_000)

    static func main() {
        happyLifecycleNoConnectivity()
        approvalPauseAndResume()
        invalidTransitionsRejected()
        terminalIsIdempotent()
        restartRecovery()
        receiptsCarryNoSecret()
        print("\nAll \(passed) NetRunner autonomy checks passed.")
    }

    static func happyLifecycleNoConnectivity() {
        // A full task lifecycle runs with NO device-connected parameter anywhere.
        var l = HostTaskLedger()
        try! l.apply("t1", .enqueue, at: t0)
        try! l.apply("t1", .start, at: t0)
        let notes = try! l.apply("t1", .succeed, at: t0)
        require(l.states["t1"] == .succeeded, "autonomy: task reaches succeeded independent of the device")
        require(notes == [TaskNotification(taskID: "t1", kind: .completed)], "autonomy: completion notification emitted")
        require(l.receipts["t1"]?.outcome == "succeeded", "autonomy: completion receipt recorded")
    }

    static func approvalPauseAndResume() {
        var l = HostTaskLedger()
        try! l.apply("t2", .enqueue, at: t0)
        try! l.apply("t2", .start, at: t0)
        let notes = try! l.apply("t2", .awaitAuthorization, at: t0)
        require(l.states["t2"] == .awaitingAuthorization, "autonomy: task can pause for approval")
        require(notes == [TaskNotification(taskID: "t2", kind: .needsApproval)], "autonomy: approval-needed notification")
        try! l.apply("t2", .authorize, at: t0)
        require(l.states["t2"] == .running, "autonomy: authorization resumes the task")
    }

    static func invalidTransitionsRejected() {
        var l = HostTaskLedger()
        var threw = false
        do { try l.apply("t3", .start, at: t0) } catch { threw = true }   // start before enqueue
        require(threw, "autonomy: start before enqueue rejected")
        require(l.states["t3"] == nil, "autonomy: no state created by a rejected transition")

        try! l.apply("t3", .enqueue, at: t0)
        var threw2 = false
        do { try l.apply("t3", .succeed, at: t0) } catch { threw2 = true } // succeed before running
        require(threw2, "autonomy: succeed before running rejected")
    }

    static func terminalIsIdempotent() {
        var l = HostTaskLedger()
        try! l.apply("t4", .enqueue, at: t0); try! l.apply("t4", .start, at: t0); try! l.apply("t4", .succeed, at: t0)
        var threw = false
        do { try l.apply("t4", .succeed, at: t0) } catch { threw = true }  // re-complete is refused
        require(threw, "autonomy: a terminal task refuses further events")
        require(l.receipts["t4"]?.at == t0, "autonomy: the original receipt is unchanged")
    }

    static func restartRecovery() {
        var l = HostTaskLedger()
        try! l.apply("a", .enqueue, at: t0); try! l.apply("a", .start, at: t0)   // mid-run
        try! l.apply("b", .enqueue, at: t0); try! l.apply("b", .start, at: t0); try! l.apply("b", .awaitAuthorization, at: t0)
        try! l.apply("c", .enqueue, at: t0); try! l.apply("c", .start, at: t0); try! l.apply("c", .succeed, at: t0)
        // Simulate a host restart: state is rebuilt from the durable log, then reconciled.
        l.recoverAfterRestart()
        require(l.states["a"] == .interrupted, "recovery: mid-run task flagged interrupted (resumable, not lost)")
        require(l.states["b"] == .awaitingAuthorization, "recovery: approval pause preserved")
        require(l.states["c"] == .succeeded, "recovery: completed task preserved")
        // An interrupted task resumes.
        try! l.apply("a", .start, at: t0)
        require(l.states["a"] == .running, "recovery: interrupted task resumes")
    }

    static func receiptsCarryNoSecret() {
        // The receipt type only has id/outcome/at — structurally it cannot carry secrets.
        var l = HostTaskLedger()
        try! l.apply("t5", .enqueue, at: t0); try! l.apply("t5", .start, at: t0)
        try! l.apply("t5", .fail(reason: "network down"), at: t0)
        let r = l.receipts["t5"]!
        require(r.taskID == "t5" && r.outcome == "failed", "autonomy: failure receipt records outcome, not the reason text")
    }
}
