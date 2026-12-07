import XCTest
@testable import PhoneClawGateway

/// Opt-in (NETRUNNER_LIVE_GATEWAY=1): the phone's exact HTTP path against the installed
/// gateway on this Mac. Pairs through GatewayChannel v1 (owner compares the code and clicks
/// Allow once), then drives a plan in Board step mode: each card is one durable attempt and one
/// sealed /v1/chat/completions request in build or evaluate mode on the registered sandbox.
/// NETRUNNER_PHASE=1 stops after the first failed evaluation with the next attempt started
/// but not sent (app killed mid-run). NETRUNNER_PHASE=2 reopens the same run log (app
/// relaunch, possibly after a gateway restart), sends the pending attempt and finishes.
final class LiveGatewayHTTPTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var base: URL { URL(string: env["NETRUNNER_GATEWAY"] ?? "http://127.0.0.1:18080")! }
    var workspace: String { env["NETRUNNER_LIVE_WORKSPACE"] ?? NSHomeDirectory() + "/code/netrunner-sandbox/slug" }
    let ops = ["swift test", "swift build"]

    static let graphID = UUID(uuidString: "00000000-0000-4000-8000-0000000051A7")!
    static func plan() -> NetRunnerGoalGraph {
        var g = NetRunnerGoalGraph.initial(title: "Slug (sandbox)")
        g.id = graphID
        g.nodes[0].plan = "Run swift test and report which tests fail right now. Do not change anything."
        g.nodes[0].acceptance = "The current failing tests are named from an actual swift test run."
        g.nodes[1].plan = "Implement slugify(_:) in Sources/Slug/Slug.swift so the tests in Tests/SlugTests pass. Run swift test to confirm."
        g.nodes[1].acceptance = "swift test passes."
        g.nodes[2].plan = "Independently verify Sources/Slug/Slug.swift. Run swift test and read the code."
        // Requirement known only to the evaluator, so a correction loop is exercised.
        g.nodes[2].acceptance = "swift test passes AND by reading the code: accented letters fold to ASCII (\"Café Déjà\" -> \"cafe-deja\") AND results are capped at 20 characters, cut at a hyphen boundary with no trailing hyphen (\"The quick brown fox jumps over\" -> \"the-quick-brown-fox\"). Fail if any is not true. Quote the swift test summary line as evidence."
        g.nodes[3].acceptance = "swift test passes in the workspace and slugify is implemented without hard-coding test strings. Quote the swift test summary line."
        return g
    }

    /// One sealed chat request, the way the phone sends it; returns the inner status and the
    /// streamed text.
    func chat(_ client: GatewayClient, body: [String: Any], timeout: TimeInterval) async throws -> (Int, String) {
        var text = ""
        do {
            for try await frame in client.stream("POST", "/v1/chat/completions",
                                                 body: try JSONSerialization.data(withJSONObject: body), timeout: timeout) {
                text += String(decoding: frame, as: UTF8.self)
            }
        } catch GatewayClientError.rejected(let code, let message) {
            return (code, message)
        } catch GatewayClientError.refusedUnverified(let code, let message) {
            return (code, message)
        }
        return (200, text)
    }

    /// Pairs once (owner compares the code and clicks Allow), then reuses the saved credential.
    func client(evidence: URL) async throws -> GatewayClient {
        let file = evidence.appendingPathComponent(".pair-credential")
        if let saved = try? String(contentsOf: file, encoding: .utf8), let creds = GatewayCredentials(encoded: saved), !creds.expired {
            return GatewayClient(root: base, credentials: creds)
        }
        let pairing = try await GatewayPairing.begin(root: base, deviceName: "NetRunner Mac acceptance")
        print(">>> On the Mac, allow the pairing only if it shows code \(pairing.code) (140 s)")
        let creds = try await pairing.finish()
        FileManager.default.createFile(atPath: file.path, contents: Data(creds.encoded().utf8), attributes: [.posixPermissions: 0o600])
        return GatewayClient(root: base, credentials: creds)
    }

    func testPhonePathAgainstInstalledGateway() async throws {
        try XCTSkipUnless(env["NETRUNNER_LIVE_GATEWAY"] == "1", "live gateway test is opt-in")
        let phase = env["NETRUNNER_PHASE"] ?? "all"
        let evidence = URL(fileURLWithPath: try XCTUnwrap(env["NETRUNNER_EVIDENCE_DIR"]))
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        let gateway = try await client(evidence: evidence)
        let log = evidence.appendingPathComponent("run.jsonl")
        let transcriptURL = evidence.appendingPathComponent("transcript.txt")
        func note(_ s: String) {
            let h = (try? FileHandle(forWritingTo: transcriptURL)) ?? {
                FileManager.default.createFile(atPath: transcriptURL.path, contents: nil); return try! FileHandle(forWritingTo: transcriptURL) }()
            h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close()
        }
        // The app saves the plan (card and link ids) with the run; reopen with the same ids.
        var g = Self.plan()
        let idsFile = evidence.appendingPathComponent("graph-ids.json")
        if let data = try? Data(contentsOf: idsFile),
           let saved = try? JSONDecoder().decode([String: [UUID]].self, from: data),
           let nodeIDs = saved["nodes"], let edgeIDs = saved["edges"],
           nodeIDs.count == g.nodes.count, edgeIDs.count == g.edges.count {
            let remap = Dictionary(uniqueKeysWithValues: zip(g.nodes.map(\.id), nodeIDs))
            for i in g.nodes.indices { g.nodes[i].id = nodeIDs[i] }
            for i in g.edges.indices {
                g.edges[i].id = edgeIDs[i]; g.edges[i].from = remap[g.edges[i].from]!; g.edges[i].to = remap[g.edges[i].to]!
            }
        } else {
            try JSONEncoder().encode(["nodes": g.nodes.map(\.id), "edges": g.edges.map(\.id)]).write(to: idsFile)
        }
        let run = try NetRunnerGraphRun(graph: g, budget: .init(maxVisits: 12, maxLoops: 3), logURL: log)
        note("===== phase \(phase) opened run: status=\(run.state.status.rawValue) events=\(run.events.count) pending=\(run.state.pendingAttempt.map { id in g.nodes.first { $0.id == id }?.title ?? "?" } ?? "none")")

        // A key the Mac never paired is refused (authenticated path really enforced).
        let stranger = GatewayCredentials(macID: gateway.credentials.macID, deviceID: gateway.credentials.deviceID,
                                          macPublicKey: gateway.credentials.macPublicKey,
                                          deviceKey: .init(), expiresAt: gateway.credentials.expiresAt)
        let (bad, _) = try await chat(GatewayClient(root: base, credentials: stranger),
                                      body: ["model": "claude/claude-code", "messages": []], timeout: 10)
        XCTAssertEqual(bad, 401, "gateway refuses an unpaired caller")

        // Fresh Claude Code sessions per run, kept across phases (the app keeps them per plan).
        let sessionsFile = evidence.appendingPathComponent("sessions.txt")
        if !FileManager.default.fileExists(atPath: sessionsFile.path) {
            try (UUID().uuidString + "\n" + UUID().uuidString).write(to: sessionsFile, atomically: true, encoding: .utf8)
        }
        let ids = try String(contentsOf: sessionsFile, encoding: .utf8).split(separator: "\n").map(String.init)
        let execSession = ids[0], evalSession = ids[1]
        var sends = 0
        func send(_ node: NetRunnerGraphNode) async throws -> NetRunnerNodeResult {
            let evaluator = node.role == .evaluator || node.kind == .end
            let visit = run.cards[node.id]?.visits ?? 1
            let prior = run.events.last(where: { $0.kind == .attemptFinished && $0.result?.outcome == .failure })?.result?.evidence
            let prompt = NetRunnerCardDispatch.prompt(graph: g, node: node, visit: visit, priorFailure: node.role == .executor ? prior : nil)
            let mode = node.role == .executor && node.kind == .middle ? "build" : "evaluate"
            let body: [String: Any] = ["model": "claude/claude-code", "stream": true,
                                       "messages": [["role": "user", "content": prompt]],
                                       "netrunner_session": evaluator ? evalSession : execSession,
                                       "netrunner_workdir": workspace, "netrunner_mode": mode, "netrunner_operations": ops]
            // Same as the app: a durable "sent" marker before the request leaves.
            try run.markDispatched(note: mode)
            let t0 = Date()
            let (code, raw) = try await chat(gateway, body: body, timeout: 900)
            sends += 1
            let c = Collector(); c.feed(raw + "\n")
            note("\n===== \(node.title) [\(mode)] visit \(visit) HTTP \(code) \(Int(Date().timeIntervalSince(t0)))s\n--- reply\n\(c.text)")
            guard code == 200, let r = NetRunnerCardDispatch.result(from: c.text) else {
                throw NSError(domain: "no RESULT line (HTTP \(code))", code: 1)
            }
            return r
        }

        // After relaunch a started-but-unsent card shows "Awaiting result" (reconcileRequired);
        // the owner's Send dispatches that same attempt. No second attempt is started.
        while run.state.status == .running || (run.state.status == .reconcileRequired && run.state.pendingAttempt != nil) {
            let node: NetRunnerGraphNode
            if let pending = run.state.pendingAttempt, let n = g.nodes.first(where: { $0.id == pending }) {
                // Sent before the interruption with no result: outcome unknown, never re-sent blindly.
                if run.state.pendingDispatched { note("===== '\(n.title)' was sent and its result lost: reconcile required, not re-sent"); break }
                node = n
            }
            else { guard let n = try run.beginNextAttempt() else { break }; node = n }
            let failedEvals = run.events.filter { $0.kind == .attemptFinished && $0.result?.outcome == .failure }.count
            if phase == "1", failedEvals >= 1 {
                note("===== phase 1 stop: attempt at '\(node.title)' started and journaled, not sent (simulated app kill)")
                break
            }
            try run.reconcile(try await send(node))
        }
        let started = run.events.filter { $0.kind == .attemptStarted || $0.kind == .endCheck }.count
        let source = (try? String(contentsOfFile: workspace + "/Sources/Slug/Slug.swift", encoding: .utf8)) ?? ""
        let summary = "phase=\(phase) status=\(run.state.status.rawValue) route=\(run.state.route.compactMap { id in g.nodes.first { $0.id == id }?.title }) loops=\(run.state.loops) visits=\(run.state.totalVisits) attemptsStarted=\(started) sendsThisPhase=\(sends)"
        note("\n" + summary)
        try (summary + "\n\n" + source).write(to: evidence.appendingPathComponent("summary-phase-\(phase).txt"), atomically: true, encoding: .utf8)
        print(summary)
        if phase != "1" {
            XCTAssertEqual(run.state.status, .accepted, "run ends at the protected end condition")
            XCTAssertGreaterThanOrEqual(run.state.loops, 1, "a failed evaluation returned to the middle plan")
        }
    }
}
