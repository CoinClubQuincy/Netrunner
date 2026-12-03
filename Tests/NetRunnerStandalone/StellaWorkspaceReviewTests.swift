import Foundation

@main struct StellaWorkspaceReviewTests {
    static func main() throws {
        var n = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); n += 1; print("PASS: \(label)") }
        let graph = UUID(), node = UUID(), session = UUID(), start = Date(timeIntervalSince1970: 42)
        func binding(graphJSON: String = "graph-v1", sessionID: UUID? = nil, mac: String = "mac-1", workspace: String = "/repo", operations: [String] = ["swift test"], grant: String = "grant-1", revision: Int = 1, attempt: Int = 2, objective: String = "Build") -> StellaCardReviewBinding {
            .init(graphID: graph, nodeID: node, runStartedAt: start, attemptSequence: attempt, graphJSON: graphJSON, sessionID: sessionID ?? session, macID: mac, workspace: workspace, operations: operations, grantID: grant, policyRevision: revision, objective: objective)
        }
        func plan(_ feasibility: String = "feasible", conflicts: [String] = [], prerequisites: [String] = [], verification: [String] = ["Independent tests"]) throws -> StellaCardExpertPlan {
            let json: [String: Any] = ["feasibility": feasibility, "rationale": "Read current code", "steps": ["Edit scoped code"], "prerequisites": prerequisites, "conflicts": conflicts, "risks": ["Regression"], "verification": verification, "evidence": ["test fixture"]]
            return try .decode(String(decoding: JSONSerialization.data(withJSONObject: json), as: UTF8.self))
        }
        let b = binding(), p = try plan(), review = StellaCardReview(binding: b, plan: p)
        check(p.canReviewForExecution, "complete specialist proposal eligible for owner review")
        check(!(try plan("blocked")).canReviewForExecution, "blocked specialist refuses execution")
        check(!(try plan("impossible")).canReviewForExecution, "impossible specialist refuses execution")
        check(!(try plan("needsChanges")).canReviewForExecution, "changed prerequisites require replanning")
        check(!(try plan("uncertain")).canReviewForExecution, "uncertain proposal blocked")
        check(!(try plan(conflicts: ["Other agent working"])).canReviewForExecution, "unresolved conflict blocks")
        check(!(try plan(prerequisites: ["Permission"])).canReviewForExecution, "unresolved prerequisite blocks")
        check(!(try plan(verification: [])).canReviewForExecution, "independent verification required")
        check(try StellaCardReview.decodeRecord(review.encoded()) == review, "exact proposal survives journal round trip")
        check(try review.executionPrompt(current: b).contains("Reviewed proposal"), "execution uses reviewed specialist plan")
        for (other, label) in [(binding(graphJSON: "graph-v2"), "changed graph"), (binding(sessionID: UUID()), "changed session"), (binding(mac: "mac-2"), "changed Mac"), (binding(workspace: "/other"), "changed workspace"), (binding(operations: ["different"]), "changed operations"), (binding(grant: "grant-2"), "changed grant"), (binding(revision: 2), "changed policy"), (binding(attempt: 3), "new attempt"), (binding(objective: "Different"), "changed objective")] {
            do { _ = try review.executionPrompt(current: other); fatalError("Unexpected permission") } catch StellaWorkspaceError.stale { check(true, label + " invalidates review") }
        }
        do { _ = try StellaCardExpertPlan.decode("RESULT: PASS"); fatalError("Expected invalid") } catch StellaWorkspaceError.invalidProposal { check(true, "handler verdict cannot substitute for plan") }
        do { _ = try StellaCardExpertPlan.decode("{\"feasibility\":\"feasible\"}"); fatalError("Expected invalid") } catch StellaWorkspaceError.invalidProposal { check(true, "partial proposal rejected") }
        check(StellaCardReview.planningPrompt(b).contains("READ-ONLY SPECIALIST PLANNING ONLY"), "planning prompt does not authorize build")
        var stream = StellaStreamCompletion()
        check(!stream.accept("data: {\"choices\":[]}"), "ordinary delta not completion")
        do { try stream.requireComplete(); fatalError("Unexpected complete") } catch StellaWorkspaceError.incompleteStream { check(true, "EOF without marker rejected") }
        check(stream.accept("data: [DONE]"), "completion marker recognized")
        try stream.requireComplete(); check(true, "complete stream accepted")
        print("\(n) workspace checks passed.")
    }
}
