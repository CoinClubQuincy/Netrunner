#if DEBUG
import Foundation

// Agent delegation pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the revision-bound work-assignment state machine (NRWorkAssignment): the full
// ready -> claimed -> dispatched -> evaluating -> verified lifecycle, and the fail-closed guards
// that make delegated agent work safe (capability subset, lease bounds + expiry, attempt binding,
// an evaluator that is not the acting agent, and evidence that genuinely relates to the task).
// Coordination state only — never a grant of permission to act.
enum NetRunnerAgentDelegationSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let oid = UUID(), taskID = UUID(), agentID = UUID(), evaluatorID = UUID(), evidenceID = UUID()
        func rec(_ id: UUID, _ kind: NRIntelligenceKind, _ related: [UUID] = []) -> NRIntelligenceRecord {
            NRIntelligenceRecord(id: id, kind: kind, revision: 1, title: kind.rawValue,
                                 content: "c", related: related, provenance: "agent self-test")
        }
        let snap = NRIntelligenceSnapshot(schema: 1, objectID: oid, revision: 0, records: [
            rec(taskID, .task), rec(agentID, .agent), rec(evaluatorID, .agent), rec(evidenceID, .evidence, [taskID])
        ])
        let base = NRWorkAssignment(objectID: oid, taskID: taskID, taskRevision: 1,
                                    objective: "do the work", acceptance: "work verified",
                                    requiredCapabilities: ["ssh"])
        let now = Date()

        do {
            // Happy path.
            let claimed = try base.claim(agent: agentID, capabilities: ["ssh", "fs"],
                                         snapshot: snap, now: now, leaseSeconds: 300)
            guard claimed.phase == .claimed, let attempt = claimed.attemptID,
                  claimed.agentID == agentID, claimed.leaseUntil != nil else {
                return fail("claim did not transition")
            }
            let dispatched = try claimed.dispatched(attempt: attempt, snapshot: snap, now: now.addingTimeInterval(10))
            guard dispatched.phase == .dispatched else { return fail("dispatch did not transition") }
            let evaluating = try dispatched.awaitingEvaluation(attempt: attempt)
            guard evaluating.phase == .evaluating else { return fail("awaitingEvaluation did not transition") }
            let verified = try evaluating.verified(attempt: attempt, evaluator: evaluatorID,
                                                   evidence: [evidenceID], snapshot: snap)
            guard verified.phase == .verified, verified.evidenceIDs == [evidenceID] else {
                return fail("verify did not transition")
            }

            // Interruption transitions: claimed -> blocked, dispatched -> unknown.
            guard try claimed.interrupted(attempt: attempt).phase == .blocked,
                  try dispatched.interrupted(attempt: attempt).phase == .unknown else {
                return fail("interruption transitions")
            }

            // --- Fail-closed guards (each must throw .conflict) ---
            guard threw({ try base.claim(agent: agentID, capabilities: [], snapshot: snap, now: now, leaseSeconds: 300) })
                else { return fail("missing capability not rejected") }
            guard threw({ try base.claim(agent: agentID, capabilities: ["ssh"], snapshot: snap, now: now, leaseSeconds: 0) })
                else { return fail("bad lease (0s) not rejected") }
            guard threw({ try base.claim(agent: agentID, capabilities: ["ssh"], snapshot: snap, now: now, leaseSeconds: 99_999) })
                else { return fail("bad lease (too long) not rejected") }
            // An agent id not present in the snapshot.
            guard threw({ try base.claim(agent: UUID(), capabilities: ["ssh"], snapshot: snap, now: now, leaseSeconds: 300) })
                else { return fail("unknown agent not rejected") }
            // Wrong attempt token on dispatch.
            guard threw({ try claimed.dispatched(attempt: UUID(), snapshot: snap, now: now.addingTimeInterval(10)) })
                else { return fail("wrong attempt not rejected") }
            // Lease expired before dispatch.
            guard threw({ try claimed.dispatched(attempt: attempt, snapshot: snap, now: now.addingTimeInterval(400)) })
                else { return fail("expired lease not rejected") }
            // Evaluator must not be the acting agent.
            guard threw({ try evaluating.verified(attempt: attempt, evaluator: agentID, evidence: [evidenceID], snapshot: snap) })
                else { return fail("self-evaluation not rejected") }
            // Evidence must exist and relate to the task.
            guard threw({ try evaluating.verified(attempt: attempt, evaluator: evaluatorID, evidence: [UUID()], snapshot: snap) })
                else { return fail("unrelated evidence not rejected") }
            // Verify only from the evaluating phase.
            guard threw({ try claimed.verified(attempt: attempt, evaluator: evaluatorID, evidence: [evidenceID], snapshot: snap) })
                else { return fail("verify from wrong phase not rejected") }

            return Outcome(ok: true, summary: "AGENT PASS delegation-lifecycle")
        } catch {
            return fail("happy path threw \(error)")
        }
        #else
        return Outcome(ok: false, summary: "AGENT simulator only")
        #endif
    }

    private static func threw(_ body: () throws -> NRWorkAssignment) -> Bool {
        do { _ = try body(); return false }
        catch let e as NRIntelligenceError { return e == .conflict }
        catch { return false }
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "AGENT FAIL \(why)") }
}
#endif
