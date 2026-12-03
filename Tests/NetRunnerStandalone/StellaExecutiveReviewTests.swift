import Foundation

struct ReviewPlanner: StellaReadOnlyPlanner {
    let connection: StellaConnection
    let task: StellaDelegatedTask
    let feasibility: StellaExecutivePlan.Feasibility
    let conflicts: [String]
    func propose(brief: StellaExecutiveBrief, feedback: [String]) async throws -> StellaExecutivePlan {
        .init(feasibility: feasibility, rationale: feedback.last ?? "Independent plan", steps: ["Inspect", "Build"], prerequisites: [], risks: ["Regression"], conflicts: conflicts, verification: ["Read evidence"], evidence: ["fixture:1"], task: task)
    }
}
actor ReviewTransport: StellaTaskTransport {
    nonisolated let connection: StellaConnection
    var count = 0
    init(_ connection: StellaConnection) { self.connection = connection }
    func execute(_ task: StellaDelegatedTask, attemptID: UUID, receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt {
        count += 1; try await receive(.init(text: "fixture output")); return .init(remoteID: "fixture:execution", summary: "Returned")
    }
}
@main @MainActor struct StellaExecutiveReviewTests {
    static var count = 0
    static func check(_ ok: Bool, _ name: String) { precondition(ok, name); count += 1; print("PASS: \(name)") }
    static func rejects(_ error: StellaExecutiveError, _ name: String, _ f: () async throws -> Void) async throws {
        do { try await f(); fatalError("Unexpected success: \(name)") } catch let e as StellaExecutiveError { check(e == error, name) }
    }
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try StellaAuthorityLedger(url: dir.appendingPathComponent("ledger.json"))
        let streams = try StellaDelegatedStreams(ledger: ledger, url: dir.appendingPathComponent("streams.json"))
        let path = dir.appendingPathComponent("review.json")
        let reviews = try StellaExecutiveReview(ledger: ledger, streams: streams, url: path)
        let connection = StellaConnection(id: "fixture", project: "P", account: "A", endpoint: "https://example.invalid")
        let wrong = StellaConnection(id: "wrong", project: "P", account: "B", endpoint: "https://example.invalid")
        let task = StellaDelegatedTask(connection: connection, capability: "code.stream", argumentsJSON: "{}", resources: ["repo:one"])
        let planner = ReviewPlanner(connection: connection, task: task, feasibility: .feasible, conflicts: [])
        let blocked = ReviewPlanner(connection: connection, task: task, feasibility: .needsChanges, conflicts: ["Conflicting owner decision"])
        let transport = ReviewTransport(connection)
        func brief(_ id: UUID = UUID()) -> StellaExecutiveBrief { .init(id: id, intentKey: id.uuidString, project: "P", account: "A", objective: "Implement", context: "Scoped facts", constraints: ["No deployment"], acceptance: ["Tests pass"]) }
        let b = brief()
        try await rejects(.scope, "rejects wrong planning account") { _ = try await reviews.submit(b, planner: wrong) }
        let initial = try await reviews.submit(b, planner: connection)
        check(try await reviews.submit(b, planner: connection) == initial, "repeated brief is idempotent")
        try await rejects(.blocked, "unplanned brief cannot dispatch") { _ = try await reviews.approveAndDispatchFromOwner(initial, transport: transport) }
        let p1 = try await reviews.requestPlan(b.id, using: blocked)
        check(p1.state == .blocked && p1.plan?.conflicts.count == 1, "expert pushback and prerequisite change surfaced")
        try await rejects(.blocked, "blocked expert plan cannot dispatch") { _ = try await reviews.approveAndDispatchFromOwner(p1, transport: transport) }
        let p2 = try await reviews.requestPlan(b.id, using: planner, ownerFeedback: "Resolve prior decision")
        check(p2.state == .review && p2.revision == 2 && p2.history.count == 2, "owner discussion requests revised expert plan")
        let beforeCount = await transport.count; let beforeRecords = await ledger.records(); check(beforeCount == 0 && beforeRecords.isEmpty, "planning never dispatches or creates approval")
        try await rejects(.stale, "old review cannot authorize revised plan") { _ = try await reviews.approveAndDispatchFromOwner(p1, transport: transport) }
        try await rejects(.scope, "wrong execution account rejected") { _ = try await reviews.approveAndDispatchFromOwner(p2, transport: ReviewTransport(wrong)) }
        let op = try await reviews.approveAndDispatchFromOwner(p2, transport: transport)
        for _ in 0..<100 { if await streams.records(project: "P", account: "A").first?.state == .awaitingVerification { break }; try await Task.sleep(for: .milliseconds(10)) }
        let row = await streams.records(project: "P", account: "A").first
        check(row?.id == op && row?.state == .awaitingVerification, "approved expert plan delegates and awaits evidence")
        check(await transport.count == 1, "executor invoked once")
        try await rejects(.stale, "approval cannot be replayed") { _ = try await reviews.approveAndDispatchFromOwner(p2, transport: transport) }
        let reopened = try StellaExecutiveReview(ledger: ledger, streams: streams, url: path)
        let persisted = await reopened.list(project: "P", account: "A")
        check(persisted.first?.operationID == op && persisted.first?.history.count == 2, "review history and execution correlation persist")
        check(await reopened.list(project: "P", account: "B").isEmpty, "review context isolated by account")
        let second = brief(); _ = try await reviews.submit(second, planner: connection)
        let p3 = try await reviews.requestPlan(second.id, using: planner)
        let policy = try await ledger.proposePolicy("New constraint"); _ = try await ledger.applyPolicyFromOwner(policy)
        try await rejects(.stale, "changed policy invalidates reviewed plan") { _ = try await reviews.approveAndDispatchFromOwner(p3, transport: transport) }
        check(await transport.count == 1, "policy change does not trigger execution")
        check(StellaExecutiveIdentity.plannerPrompt(objective: "Build").contains("READ-ONLY PLANNING ONLY"), "planning prompt separates planning from execution")
        print("\(count) executive review checks passed.")
    }
}
