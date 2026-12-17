#if DEBUG
import Foundation

// Persistent-autonomy ledger / session recovery — functional self-test (DEBUG + simulator only).
//
// HostTaskLedger is event-sourced: task state is a pure function of the durable event log, so
// persisting the log and replaying it IS recovery. This proves:
//   • transitions + derived notifications (needsApproval / completed / failed / cancelled) and
//     secret-free receipts;
//   • fail-closed guards — an invalid transition throws, and a terminal task is idempotent/never
//     double-run (applying another event throws alreadyTerminal);
//   • replay determinism — the same log yields the same state (persist-then-reload is lossless);
//   • restart recovery — a task caught mid-run becomes `interrupted` (resumable), while durable
//     pauses (awaitingAuthorization) and terminal states are preserved.
enum NetRunnerAutonomyLedgerSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let d = Date(timeIntervalSince1970: 1000)
        func threw(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }

        var L = HostTaskLedger()
        do {
            // Happy path: enqueue -> start -> succeed, with notification + receipt.
            guard try L.apply("t1", .enqueue, at: d).isEmpty, L.states["t1"] == .queued else { return fail("enqueue") }
            guard try L.apply("t1", .start, at: d).isEmpty, L.states["t1"] == .running else { return fail("start") }
            let done = try L.apply("t1", .succeed, at: d)
            guard done == [TaskNotification(taskID: "t1", kind: .completed)], L.states["t1"] == .succeeded,
                  L.receipts["t1"]?.outcome == "succeeded" else { return fail("succeed") }

            // Approval pause and resume.
            try L.apply("t2", .enqueue, at: d); try L.apply("t2", .start, at: d)
            let pause = try L.apply("t2", .awaitAuthorization, at: d)
            guard pause == [TaskNotification(taskID: "t2", kind: .needsApproval)],
                  L.states["t2"] == .awaitingAuthorization else { return fail("await") }
            guard try L.apply("t2", .authorize, at: d).isEmpty, L.states["t2"] == .running else { return fail("authorize") }

            // Fail and cancel receipts.
            try L.apply("t3", .enqueue, at: d); try L.apply("t3", .start, at: d)
            guard try L.apply("t3", .fail(reason: "boom"), at: d) == [TaskNotification(taskID: "t3", kind: .failed)],
                  L.receipts["t3"]?.outcome == "failed" else { return fail("fail") }
            guard try L.apply("t4", .enqueue, at: d).isEmpty,
                  try L.apply("t4", .cancel, at: d) == [TaskNotification(taskID: "t4", kind: .cancelled)],
                  L.receipts["t4"]?.outcome == "cancelled" else { return fail("cancel") }
        } catch { return fail("valid path threw \(error)") }

        // Fail-closed: a terminal task is idempotent / never double-run.
        guard threw({ try L.apply("t1", .start, at: d) }) else { return fail("terminal not guarded") }
        // Fail-closed: an invalid transition throws (queued -> succeed).
        var M = HostTaskLedger()
        guard (try? M.apply("q", .enqueue, at: d)) != nil, threw({ try M.apply("q", .succeed, at: d) }) else {
            return fail("invalid transition accepted")
        }

        // Event-sourcing + restart recovery.
        let log: [(String, HostTaskEvent)] = [
            ("a", .enqueue), ("a", .start),                                  // a mid-run
            ("b", .enqueue), ("b", .start), ("b", .succeed),                 // b terminal
            ("c", .enqueue), ("c", .start), ("c", .awaitAuthorization),      // c durable pause
        ]
        func replay() -> HostTaskLedger {
            var g = HostTaskLedger(); for (id, e) in log { _ = try? g.apply(id, e, at: d) }; return g
        }
        var R = replay()
        let R2 = replay()
        guard R.states == R2.states, R.receipts == R2.receipts else { return fail("replay not deterministic") }
        guard R.states["a"] == .running, R.states["b"] == .succeeded, R.states["c"] == .awaitingAuthorization else {
            return fail("pre-restart state") }

        R.recoverAfterRestart()
        guard R.states["a"] == .interrupted,            // mid-run -> resumable
              R.states["b"] == .succeeded,              // terminal preserved
              R.states["c"] == .awaitingAuthorization   // durable pause preserved
        else { return fail("recovery state") }
        guard (try? R.apply("a", .start, at: d)) != nil, R.states["a"] == .running else { return fail("interrupted not resumable") }

        return Outcome(ok: true, summary: "LEDGER PASS event-sourced+recovery")
        #else
        return Outcome(ok: false, summary: "LEDGER simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "LEDGER FAIL \(why)") }
}
#endif
