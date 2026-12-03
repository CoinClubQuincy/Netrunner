import Foundation

// Requires the patched actual graph runner; intentionally separate from the
// 26 Foundation-only checks. Run on the checkout using netrunner_preflight.py.
@main struct StellaBoardJournalTests {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("run.jsonl")
        let graph = NetRunnerGoalGraph.initial(title: "Fixture")
        let r = try NetRunnerGraphRun(graph: graph, logURL: url)
        _ = try r.beginNextAttempt()
        try r.reconcile(.init(outcome: .success, evidence: "fixture start"))
        let node = try r.beginNextAttempt()
        precondition(node?.role == .executor)
        let binding = try r.reviewBinding(sessionID: UUID(), macID: "fixture", workspace: "/fixture", operations: ["swift test"], grantID: "fixture-grant", policyRevision: 1, objective: "Fixture objective")
        let plan = try StellaCardExpertPlan.decode("""
        {"feasibility":"feasible","rationale":"Read fixture","steps":["Build fixture"],"prerequisites":[],"conflicts":[],"risks":[],"verification":["Independent check"],"evidence":[]}
        """)
        let review = StellaCardReview(binding: binding, plan: plan)
        try r.recordExpertReview(review)
        precondition(!r.state.pendingDispatched && r.latestExpertReview() == review)
        let reopened = try NetRunnerGraphRun(graph: graph, logURL: url)
        precondition(!reopened.state.pendingDispatched && reopened.latestExpertReview() == review)
        let prompt = try reopened.markReviewedDispatched(review, current: binding)
        precondition(prompt.contains("Reviewed proposal") && reopened.state.pendingDispatched)
        do { _ = try reopened.markReviewedDispatched(review, current: binding); fatalError("Duplicate dispatch") }
        catch StellaWorkspaceError.stale { }
        let again = try NetRunnerGraphRun(graph: graph, logURL: url)
        precondition(again.state.pendingDispatched && again.latestExpertReview() == nil)
        print("PASS: board review journal survives relaunch, marks exact dispatch once, and blocks replay")
    }
}
