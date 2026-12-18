#if DEBUG
import Foundation

// Persistent operational intelligence pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the reconciliation layer over the durable NRWorkAssignment phase machine. Proves requirement
// #2: Stella recovers existing operations rather than duplicating them, reclaims interrupted/expired work
// for reconciliation instead of silently reissuing it, and treats an objective as complete ONLY when a
// verified attempt exists (verify-before-complete).
enum NetRunnerOperationalIntelligenceSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let oid = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let O = NetRunnerOperationalIntelligence.self
        func mk(_ task: UUID, _ phase: NRWorkPhase, lease: Date? = nil) -> NRWorkAssignment {
            var a = NRWorkAssignment(objectID: oid, taskID: task, taskRevision: 1,
                                     objective: "obj", acceptance: "verified", requiredCapabilities: [])
            a.phase = phase; a.leaseUntil = lease; return a
        }
        let t = UUID()

        // No existing work -> safe to start a new operation.
        guard O.reconcile(objectiveTaskID: t, existing: [], now: now) == .createNew else {
            return .init(ok: false, summary: "OPS createNew wrong")
        }
        // An in-flight operation with a live lease -> resume, never duplicate.
        guard O.reconcile(objectiveTaskID: t, existing: [mk(t, .dispatched, lease: now.addingTimeInterval(120))], now: now) == .resumeExisting(taskID: t) else {
            return .init(ok: false, summary: "OPS resume-existing wrong (would duplicate)")
        }
        // An expired/interrupted operation -> reclaim for reconciliation, not auto-reissue.
        guard O.reconcile(objectiveTaskID: t, existing: [mk(t, .dispatched, lease: now.addingTimeInterval(-1))], now: now) == .reclaimStale(taskID: t),
              O.reconcile(objectiveTaskID: t, existing: [mk(t, .blocked)], now: now) == .reclaimStale(taskID: t) else {
            return .init(ok: false, summary: "OPS reclaim-stale wrong")
        }
        // Verify-before-complete: a verified attempt means complete; it beats a dangling in-flight attempt.
        guard O.reconcile(objectiveTaskID: t, existing: [mk(t, .claimed, lease: now.addingTimeInterval(120)), mk(t, .verified)], now: now) == .alreadyComplete(taskID: t),
              O.isComplete(mk(t, .verified)), !O.isComplete(mk(t, .evaluating)) else {
            return .init(ok: false, summary: "OPS verify-before-complete wrong")
        }
        // Outstanding objectives: non-verified tasks only, deduped; a task with any verified attempt is done.
        let ta = UUID(), tb = UUID()
        let outstanding = O.outstanding([mk(ta, .dispatched, lease: now), mk(ta, .ready), mk(tb, .claimed, lease: now), mk(tb, .verified)])
        guard outstanding == [ta] else { return .init(ok: false, summary: "OPS outstanding wrong") }

        return .init(ok: true, summary: "OPS PASS recover-not-duplicate+verify-before-complete")
        #else
        return .init(ok: false, summary: "OPS simulator only")
        #endif
    }
}
#endif
