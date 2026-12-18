import Foundation

// Persistent operational intelligence (requirement #2): Stella must understand established objectives
// without being re-instructed, RECOVER existing operations rather than spawning duplicates, and VERIFY
// outcomes before declaring completion. The durable per-object work state already lives in the revision-
// bound NRWorkAssignment phase machine (ready -> claimed -> dispatched -> evaluating -> verified, plus
// interruption -> blocked/unknown). This file adds the reconciliation layer on top of it: given the work
// that already exists for an objective, decide what to do — resume it, reclaim a stale lease, recognise it
// is already complete, or (only then) create a new operation.
//
// Fail-closed against duplication: a new operation is proposed ONLY when nothing exists for the objective.
// An interrupted/expired operation is RECLAIMED for reconciliation, never silently reissued. Completion is
// recognised ONLY from the verified phase (verify-before-complete). Pure Foundation, independently testable.

enum NROperationDecision: Equatable, Sendable {
    case alreadyComplete(taskID: UUID)   // a verified operation exists — do not redo
    case resumeExisting(taskID: UUID)    // an in-flight (or queued) operation exists — continue it
    case reclaimStale(taskID: UUID)      // an operation exists but its lease expired or it was interrupted
    case createNew                       // nothing exists for this objective — safe to start one
}

enum NetRunnerOperationalIntelligence {

    // Verify-before-complete: an operation counts as complete ONLY when it reached the verified phase
    // (which itself required independent evidence + a distinct evaluator in NRWorkAssignment.verified).
    static func isComplete(_ assignment: NRWorkAssignment) -> Bool { assignment.phase == .verified }

    private static func hasLiveLease(_ a: NRWorkAssignment, now: Date) -> Bool {
        guard let until = a.leaseUntil else { return false }
        return until > now
    }

    // Decide what to do for an objective (identified by its task id), given every assignment currently
    // recorded for the owning object. Precedence: already-complete > resume live/queued > reclaim stale >
    // create new. This is what prevents duplicate operations and premature completion.
    static func reconcile(objectiveTaskID: UUID, existing: [NRWorkAssignment], now: Date) -> NROperationDecision {
        let forTask = existing.filter { $0.taskID == objectiveTaskID }

        if let verified = forTask.first(where: { $0.phase == .verified }) {
            return .alreadyComplete(taskID: verified.taskID)
        }
        // An in-flight operation whose lease is still valid — continue it, don't duplicate.
        if let live = forTask.first(where: {
            [.claimed, .dispatched, .evaluating].contains($0.phase) && hasLiveLease($0, now: now)
        }) {
            return .resumeExisting(taskID: live.taskID)
        }
        // In-flight but the lease expired, or it was interrupted (blocked/unknown) — must be reconciled,
        // never auto-reissued as a fresh duplicate.
        if let stale = forTask.first(where: {
            ([.claimed, .dispatched, .evaluating].contains($0.phase) && !hasLiveLease($0, now: now))
            || $0.phase == .blocked || $0.phase == .unknown
        }) {
            return .reclaimStale(taskID: stale.taskID)
        }
        // A queued-but-unclaimed operation already exists — resume it rather than queueing another.
        if let ready = forTask.first(where: { $0.phase == .ready }) {
            return .resumeExisting(taskID: ready.taskID)
        }
        return .createNew
    }

    // The objectives (task ids) that are NOT yet complete, given existing assignments — what Stella still
    // owes without re-instruction. Deterministic order (by task uuid string).
    static func outstanding(_ assignments: [NRWorkAssignment]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for a in assignments where a.phase != .verified {
            if seen.insert(a.taskID).inserted { result.append(a.taskID) }
        }
        // Remove any task that ALSO has a verified assignment (completed by another attempt).
        let verifiedTasks = Set(assignments.filter { $0.phase == .verified }.map(\.taskID))
        return result.filter { !verifiedTasks.contains($0) }.sorted { $0.uuidString < $1.uuidString }
    }
}
