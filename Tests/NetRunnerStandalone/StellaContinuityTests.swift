import Foundation

actor TestMCP: StellaMCPExchange {
    nonisolated let connection: StellaConnection
    private var broken = false
    private(set) var calls = 0
    init(_ connection: StellaConnection) { self.connection = connection }
    func failNextRefresh() { broken = true }
    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data {
        let params = try JSONSerialization.jsonObject(with: Data(paramsJSON.utf8)) as! [String: Any]
        var result: [String: Any]
        if method == "tools/list" {
            if broken && params["cursor"] != nil { throw StellaContinuityError.transport }
            let name = params["cursor"] == nil ? "mail.search" : "mail.send"
            result = ["tools": [["name": name, "description": "Mail capability", "inputSchema": ["type": "object"]]]]
            if params["cursor"] == nil { result["nextCursor"] = "second" }
        } else {
            calls += 1; result = ["content": [["type": "text", "text": "reported result"]]]
        }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "result": result])
    }
}
struct TestStream: StellaTaskTransport {
    let connection: StellaConnection
    let label: String
    let count: Int
    func execute(_ task: StellaDelegatedTask, attemptID: UUID,
                 receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt {
        for i in 0..<count {
            try Task.checkCancellation()
            try await receive(.init(text: "\(label)-\(i)\n"))
            try await Task.sleep(for: .milliseconds(15))
        }
        return .init(remoteID: label, summary: "handler complete")
    }
}
@main @MainActor struct StellaContinuityTests {
    static var passed = 0
    static func check(_ value: Bool, _ label: String) {
        guard value else { fatalError("FAILED: \(label)") }
        passed += 1; print("PASS: \(label)")
    }
    static func rejects(_ expected: StellaContinuityError, _ label: String, _ work: () async throws -> Void) async throws {
        do { try await work(); fatalError("FAILED: \(label)") }
        catch let error as StellaContinuityError { check(error == expected, label) }
    }
    static func wait(_ streams: StellaDelegatedStreams, id: UUID, state: StellaStreamState) async throws -> StellaStreamRecord {
        for _ in 0..<200 {
            if let row = await streams.records(project: "XDC", account: "work").first(where: { $0.id == id && $0.state == state }) { return row }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw StellaContinuityError.incomplete
    }
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try StellaAuthorityLedger(url: dir.appendingPathComponent("authority.json"))
        let streamURL = dir.appendingPathComponent("streams.json")
        let streams = try StellaDelegatedStreams(ledger: ledger, url: streamURL, maxConcurrent: 2)
        let directory = StellaCapabilityDirectory()
        let work = StellaConnection(id: "gmail-work", project: "XDC", account: "work", endpoint: "https://example.invalid/mcp")
        let personal = StellaConnection(id: "gmail-private", project: "Personal", account: "private", endpoint: "https://example.invalid/mcp")
        let remote = StellaConnection(id: "mac", project: "XDC", account: "work", endpoint: "https://example.invalid/code")
        let mcp = TestMCP(work), other = TestMCP(personal)
        let a = StellaMCPDirectoryAdapter(exchange: mcp), b = StellaMCPDirectoryAdapter(exchange: other)
        let all = await directory.refreshAll([a, b])
        check(all.count == 2 && all.allSatisfy { $0.succeeded && $0.count == 2 }, "parallel paginated discovery of two providers")
        check(await directory.search(project: "XDC", account: "work", query: "mail").count == 2, "scoped search returns both pages")
        check(await directory.search(project: "XDC", account: "private", query: "mail").isEmpty, "cross-account catalog isolation")
        check(await directory.search(project: "XDC", account: "work", query: "send", limit: 1).first?.name == "mail.send", "bounded ranked tool discovery")
        check(await mcp.calls == 0, "discovery performs no tools/call")
        await mcp.failNextRefresh()
        try await rejects(.transport, "failed page is not silently accepted") { _ = try await directory.refresh(a) }
        let counts = await directory.counts(project: "XDC", account: "work")
        check(counts.fresh == 0 && counts.stale == 2, "partial refresh preserves stale catalog without offering it for dispatch")
        check(await directory.search(project: "XDC", account: "work", query: "").isEmpty, "stale capabilities excluded")
        check(await directory.search(project: "Personal", account: "private", query: "").count == 2, "unrelated provider remains available")
        func task(_ name: String, resources: [String], connection: StellaConnection = remote) -> StellaDelegatedTask {
            .init(connection: connection, capability: name, argumentsJSON: "{\"prompt\":\"test only\"}", resources: resources)
        }
        func prepare(_ task: StellaDelegatedTask) async throws -> (StellaAuthorityRecord, UUID) {
            let id = UUID()
            let action = StellaAction(intentID: id, intentKey: id.uuidString, project: task.connection.project, account: task.connection.account, operation: task.capability, destination: task.connection.endpoint, payload: try task.canonicalPayload())
            let record = try await ledger.propose(action)
            let token = try await ledger.approveFromOwner(record.id, revision: record.revision, displayedAction: action)
            return (record, token)
        }
        let t1 = task("code.stream", resources: ["repo:A"]), t2 = task("code.stream", resources: ["repo:B"])
        let (r1, token1) = try await prepare(t1), (r2, token2) = try await prepare(t2)
        let adapter1 = TestStream(connection: remote, label: "one", count: 80)
        let adapter2 = TestStream(connection: remote, label: "two", count: 12)
        try await rejects(.scope, "wrong adapter identity rejected") { _ = try await streams.start(record: r1, token: token1, task: t1, transport: TestStream(connection: personal, label: "bad", count: 1)) }
        let id1 = try await streams.start(record: r1, token: token1, task: t1, transport: adapter1)
        let overlap = task("code.other", resources: ["repo:A"])
        let (ro, to) = try await prepare(overlap)
        try await rejects(.blocked, "overlapping resource claim blocks another task") { _ = try await streams.start(record: ro, token: to, task: overlap, transport: adapter1) }
        let id2 = try await streams.start(record: r2, token: token2, task: t2, transport: adapter2)
        let t3 = task("code.third", resources: ["repo:C"]), (r3, token3) = try await prepare(t3)
        try await rejects(.capacity, "concurrency limit enforced") { _ = try await streams.start(record: r3, token: token3, task: t3, transport: adapter2) }
        try await rejects(.duplicate, "duplicate stream start rejected") { _ = try await streams.start(record: r1, token: token1, task: t1, transport: adapter1) }
        try await Task.sleep(for: .milliseconds(70))
        let running = await streams.records(project: "XDC", account: "work")
        check(running.count == 2 && running.allSatisfy { $0.state == .streaming && $0.sequence > 0 }, "two streams progress concurrently")
        check(running[0].tail.contains("one-") && !running[0].tail.contains("two-") && running[1].tail.contains("two-"), "stream transcripts remain separate")
        try await streams.stop(id1)
        let stopped = try await wait(streams, id: id1, state: .unknown)
        check(stopped.state == .unknown, "stopping one stream does not claim remote cancellation")
        let returned = try await wait(streams, id: id2, state: .awaitingVerification)
        check(returned.sequence == 12 && returned.receipt?.remoteID == "two", "other stream completes independently")
        try await rejects(.blocked, "unknown execution retains resource claim") { _ = try await streams.start(record: ro, token: to, task: overlap, transport: adapter1) }
        let evidence = StellaEvidence(source: "independent-test-reader", account: "work", externalID: "remote:two", action: r2.action, observedAt: Date(), outcome: .effectObserved)
        check(try await streams.reconcile(id2, evidence: evidence) == .verified, "independent evidence verifies stream outcome")
        let reopened = try StellaDelegatedStreams(ledger: ledger, url: streamURL, maxConcurrent: 2)
        check(await reopened.records(project: "XDC", account: "work").contains(where: { $0.id == id2 && $0.state == .verified }), "verified state survives reload")
        check(await reopened.records(project: "XDC", account: "private").isEmpty, "stream context isolated by account")
        let mcpTask = task("mail.send", resources: ["mail:work"], connection: work)
        let (mr, mt) = try await prepare(mcpTask)
        let mid = try await streams.start(record: mr, token: mt, task: mcpTask, transport: a)
        _ = try await wait(streams, id: mid, state: .awaitingVerification)
        check(await mcp.calls == 1, "approved MCP tool invoked exactly once in test transport")
        _ = try await ledger.ingest(.init(project: "XDC", account: "work", subject: "release", metric: "state", scope: "candidate", asOf: "today", value: "ready", source: "agent1", observedAt: Date()))
        _ = try await ledger.ingest(.init(project: "XDC", account: "work", subject: "release", metric: "state", scope: "candidate", asOf: "today", value: "blocked", source: "agent2", observedAt: Date()))
        let context = StellaContinuityContext(ledger: ledger, directory: directory, streams: streams)
        let snapshot = await context.snapshot(project: "XDC", account: "work", query: "mail", consumer: "chat")
        check(snapshot.conflictingFacts.count == 2, "continuity context preserves evidence conflict")
        check(snapshot.streams.contains(where: { $0.id == id1 && $0.state == .unknown }), "continuity context includes interrupted work")
        check(snapshot.capabilities.isEmpty, "context excludes stale tools")
        print("\(passed) continuity checks passed.")
    }
}
