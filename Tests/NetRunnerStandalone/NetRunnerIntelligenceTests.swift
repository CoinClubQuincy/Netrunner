import Foundation

@main struct NetRunnerIntelligenceTests {
    static func main() async throws {
        let id = UUID(), rid = UUID()
        let empty = NRIntelligenceSnapshot(schema: 1, objectID: id, revision: 0, records: [])
        let r = NRIntelligenceRecord(id: rid, kind: .cyberdeck, revision: 1, title: "Build", content: "Review evidence", related: [], provenance: "owner")
        let first = try empty.applying([r], expectedRevision: 0)
        precondition(first.projection(.cyberdeck) == [r])
        precondition(first.projection(.quickhack).isEmpty)
        precondition(first.search("evidence") == [r])
        do { _ = try first.applying([r], expectedRevision: 0); fatalError("stale write") } catch NRIntelligenceError.conflict {}
        do { _ = try first.applying([r], expectedRevision: 1); fatalError("stale record") } catch NRIntelligenceError.conflict {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(empty).write(to: url)
        let source = NRLocalIntelligenceSource(url: url, objectID: id)
        try await source.commit(first, replacing: empty)
        let read = try await source.read()
        precondition(read == first)
        do { try await source.commit(first, replacing: empty); fatalError("duplicate write") } catch NRIntelligenceError.conflict {}
        let wrong = NRLocalIntelligenceSource(url: url, objectID: UUID())
        do { _ = try await wrong.read(); fatalError("wrong object") } catch NRIntelligenceError.wrongObject {}
        let duplicate = NRIntelligenceSnapshot(schema: 1, objectID: id, revision: 1, records: [r,r])
        do { try duplicate.validate(); fatalError("duplicate ID") } catch NRIntelligenceError.invalid {}
        let task = NRIntelligenceRecord(id: UUID(), kind: .task, revision: 1, title: "Task", content: "Work", related: [], provenance: "owner")
        let agent = NRIntelligenceRecord(id: UUID(), kind: .agent, revision: 1, title: "Agent", content: "", related: [], provenance: "owner")
        let evaluator = NRIntelligenceRecord(id: UUID(), kind: .agent, revision: 1, title: "Evaluator", content: "", related: [], provenance: "owner")
        let proof = NRIntelligenceRecord(id: UUID(), kind: .evidence, revision: 1, title: "Proof", content: "Observed", related: [task.id], provenance: "review")
        let work = try first.applying([task, agent, evaluator, proof], expectedRevision: 1)
        let assignment = NRWorkAssignment(objectID: id, taskID: task.id, taskRevision: 1, objective: "Build", acceptance: "Tests pass", requiredCapabilities: ["build"])
        let now = Date()
        do { _ = try assignment.claim(agent: agent.id, capabilities: [], snapshot: work, now: now, leaseSeconds: 60); fatalError("missing capability") } catch NRIntelligenceError.conflict {}
        let claimed = try assignment.claim(agent: agent.id, capabilities: ["build"], snapshot: work, now: now, leaseSeconds: 60)
        let attempt = claimed.attemptID!
        do { _ = try claimed.dispatched(attempt: attempt, snapshot: work, now: now.addingTimeInterval(61)); fatalError("expired lease") } catch NRIntelligenceError.conflict {}
        let dispatched = try claimed.dispatched(attempt: attempt, snapshot: work, now: now)
        let interrupted = try dispatched.interrupted(attempt: attempt)
        precondition(interrupted.phase == .unknown)
        let evaluating = try dispatched.awaitingEvaluation(attempt: attempt)
        do { _ = try evaluating.verified(attempt: attempt, evaluator: agent.id, evidence: [proof.id], snapshot: work); fatalError("self evaluation") } catch NRIntelligenceError.conflict {}
        do { _ = try evaluating.verified(attempt: attempt, evaluator: evaluator.id, evidence: [], snapshot: work); fatalError("missing evidence") } catch NRIntelligenceError.conflict {}
        let verified = try evaluating.verified(attempt: attempt, evaluator: evaluator.id, evidence: [proof.id], snapshot: work)
        precondition(verified.phase == .verified)
        print("Intelligence source and assignment checks passed")
    }
}
