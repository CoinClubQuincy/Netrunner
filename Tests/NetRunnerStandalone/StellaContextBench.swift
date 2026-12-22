import Foundation

// StellaContextBench: deterministic continuity scenarios for Stella's truth-maintenance core and
// coordinator (Tools/StellaTruth.swift, Tools/StellaCoordinator.swift). No model, network or
// clock: every scenario uses a fixed timeline, so a failure is a defect in this commit.
//
//   swiftc -swift-version 6 -parse-as-library Tools/StellaTruth.swift Tools/StellaCoordinator.swift \
//       Tests/NetRunnerStandalone/StellaContextBench.swift -o /tmp/stella-context-bench
//   /tmp/stella-context-bench [--out stella-context-bench.json] [--commit SHA]
//
// Evidence class AUTOMATED: it proves the continuity engine's behaviour, not a model's phrasing.

struct BenchResult: Codable {
    let scenario: String
    let category: String
    let expected: String
    let actual: String
    let pass: Bool
    let evidenceClass: String
    let verifier: String
    let blocker: String?
}

final class Bench {
    var results: [BenchResult] = []
    func check(_ scenario: String, _ category: String, expected: String, actual: String, blocker: String? = nil) {
        let pass = expected == actual
        results.append(BenchResult(scenario: scenario, category: category, expected: expected, actual: actual, pass: pass,
                                   evidenceClass: "AUTOMATED", verifier: "StellaContextBench (deterministic)",
                                   blocker: pass ? nil : (blocker ?? "behaviour differs from expectation")))
        print("\(pass ? "PASS" : "FAIL")  [\(category)] \(scenario)\(pass ? "" : "\n      expected: \(expected)\n      actual:   \(actual)")")
    }
}

let t0 = Date(timeIntervalSince1970: 1_797_000_000)   // fixed timeline
func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
let nr = StellaScope(project: "netrunner", account: "founder")
let bf = StellaScope(project: "bureauify", account: "founder")
let hour: TimeInterval = 3600

func intent(_ scope: StellaScope, _ objective: String, _ acceptance: [StellaAcceptance], constraints: [String] = [],
            created: Date = t0) -> StellaIntent {
    StellaIntent(id: UUID(), scope: scope, objective: objective, desiredOutcome: acceptance.map { "\($0.subject) \($0.expected)" }.joined(separator: ", "),
                 constraints: constraints, urgency: "normal", authority: "founder (biometric for consequential steps)",
                 tradeoffs: [], acceptance: acceptance, createdAt: created)
}

// MARK: fixtures for the coordinator

struct FixturePlanner: StellaPlanner {
    func plan(request: String, scope: StellaScope, context: String) -> StellaPlanResult {
        let r = request.lowercased()
        if r.contains("fix it") || r.split(separator: " ").count < 3 {
            return .needsClarification("Which system do you mean, and what should be true when it is fixed?")
        }
        if r.contains("deploy") {
            return .intent(intent(scope, "deploy the gateway build", [.init(subject: "gateway.deploy", attribute: "status", expected: "deployed")]),
                           steps: ["build", "deploy", "verify health"])
        }
        return .intent(intent(scope, "publish the OTA build", [.init(subject: "ota.publish", attribute: "status", expected: "published")]),
                       steps: ["sign", "publish", "read back manifest"])
    }
}

struct FixtureSupervisor: StellaSupervisor {
    var requireOwner = false
    var verifiedValue: String? = "published"
    func authorize(_ intent: StellaIntent, handoff: StellaHandoff) -> StellaSupervision {
        requireOwner ? .needsOwnerApproval("publishing to the OTA store") : .approved(agent: "codex", allowedTools: ["ota.publish"])
    }
    func verify(_ intent: StellaIntent, receipt: StellaAgentReceipt) -> [StellaVerifiedObservation] {
        guard let v = verifiedValue else { return [] }
        return intent.acceptance.map { .init(subject: $0.subject, attribute: $0.attribute, value: v, source: "verifier.manifest-readback", evidence: .fixture) }
    }
}

struct FixtureAgent: StellaAgent {
    let id = "codex"
    func perform(_ handoff: StellaHandoff) async throws -> StellaAgentReceipt {
        StellaAgentReceipt(agent: id, handoffID: handoff.id, summary: "published build 1.4.0",
                           claims: handoff.acceptance)
    }
}

struct CrashingAgent: StellaAgent {
    let id = "codex"
    struct Crash: Error, CustomStringConvertible { var description: String { "agent process exited" } }
    func perform(_ handoff: StellaHandoff) async throws -> StellaAgentReceipt { throw Crash() }
}

// MARK: fixture MCP endpoints (JSON-RPC over the real StellaMCPDirectoryAdapter)

struct FixtureMCP: StellaMCPExchange {
    let connection: StellaConnection
    let tools: [String: String]           // tool → output text
    var offline = false
    var delay: UInt64 = 0                 // nanoseconds before answering a call
    var failCallsUntil = 0                // transient failures before success (per process)
    final class Counter: @unchecked Sendable { private var count = 0; private let lock = NSLock()
        func next() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
        var n: Int { lock.lock(); defer { lock.unlock() }; return count } }
    let calls = Counter()
    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data {
        if offline { throw StellaContinuityError.transport }
        var result: [String: Any]
        if method == "tools/list" {
            result = ["tools": tools.keys.sorted().map { ["name": $0, "description": "fixture \($0)", "inputSchema": ["type": "object"]] }]
        } else {
            let n = calls.next()
            if n <= failCallsUntil { throw StellaContinuityError.transport }
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
            let params = try JSONSerialization.jsonObject(with: Data(paramsJSON.utf8)) as? [String: Any] ?? [:]
            let name = params["name"] as? String ?? ""
            let args = (params["arguments"] as? [String: Any]).map { String(decoding: try! JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) } ?? "{}"
            result = ["content": [["type": "text", "text": (tools[name] ?? "?") + (args == "{}" ? "" : " args=\(args)")]]]
        }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "result": result])
    }
}

final class MemoryProfileStorage: StellaMCPProfileStorage, @unchecked Sendable {
    var data: Data?; func load() throws -> Data? { data }; func save(_ d: Data) throws { data = d }
}
final class MemoryVault: StellaMCPCredentialVault, @unchecked Sendable {
    var tokens: [String: String] = [:]
    func store(_ token: String, profile: String) throws { tokens[profile] = token }
    func forget(profile: String) throws { tokens[profile] = nil }
    func has(profile: String) -> Bool { tokens[profile] != nil }
}

func mcpConn(_ id: String) -> StellaConnection { .init(id: id, project: "netrunner", account: "founder", endpoint: "fixture://\(id)") }

// MARK: scenarios

@main
enum StellaContextBenchMain {
    static func main() async throws {
        let args = CommandLine.arguments
        func arg(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let b = Bench()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stella-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Cross-session recall: a decision from an earlier session survives persistence and is retrievable.
        do {
            let s = StellaTruthStore()
            s.record(.decision, scope: nr, subject: "decision.voice", attribute: "choice", value: "Kokoro is the high-naturalness candidate; Piper is fallback",
                     source: "founder", authority: .owner, evidence: .owner, observedAt: at(0), note: "session 1")
            let file = tmp.appendingPathComponent("truth.json")
            try StellaTruthPersistence.save(s, to: file)
            let next = try StellaTruthPersistence.load(from: file)   // new session
            let hit = next.search(nr, "kokoro candidate").first
            b.check("decision from session 1 recalled in session 2", "cross-session recall",
                    expected: "founder: Kokoro is the high-naturalness candidate; Piper is fallback",
                    actual: hit.map { "\($0.source): \($0.value)" } ?? "nothing")
        }
        // 2. Long-term continuity: weeks-old decision vs newer state makes the old plan stale.
        do {
            let s = StellaTruthStore()
            s.record(.decision, scope: nr, subject: "plan.release", attribute: "channel", value: "OTA via tailnet store",
                     source: "founder", authority: .owner, evidence: .owner, observedAt: at(0), validFor: 7 * 24 * hour)
            let b1 = s.belief(nr, "plan.release", "channel", now: at(14 * 24 * 60))
            b.check("two-week-old plan with a 7-day window is reported STALE, not current", "long-term continuity",
                    expected: "STALE OTA via tailnet store", actual: "\(b1.status.rawValue) \(b1.value ?? "")")
        }
        // 3. Entity relationships / causality chain.
        do {
            let s = StellaTruthStore()
            let cred = s.record(.observation, scope: nr, subject: "arc.credential", value: "expired", source: "arc.aip", authority: .system, evidence: .live, observedAt: at(0))
            let gw = s.record(.observation, scope: nr, subject: "gateway.test", value: "timed out", source: "ci", authority: .system, evidence: .automated, observedAt: at(1), causedBy: [cred.id])
            s.record(.observation, scope: nr, subject: "simulator.result", value: "inconclusive", source: "swarm", authority: .system, evidence: .simulator, observedAt: at(2), causedBy: [gw.id])
            b.check("explains a causal chain across systems", "entity relationships / causality",
                    expected: "simulator.result.status is inconclusive [CURRENT] because gateway.test.status was timed out (ci), which was caused by arc.credential.status was expired (arc.aip).",
                    actual: s.explainCause(nr, "simulator.result", now: at(3)))
        }
        // 4. Intent tracking: acknowledgement and agent claims are not completion.
        do {
            let s = StellaTruthStore()
            let i = intent(nr, "install NetRunner on the Duo", [.init(subject: "duo.install", attribute: "status", expected: "installed")])
            s.add(i)
            b.check("new intent with no evidence is OPEN", "intent tracking", expected: "OPEN", actual: s.report(i, now: at(0)).status.rawValue)
            s.record(.claim, scope: nr, subject: "duo.install", value: "installed", source: "agent.claude", authority: .agent, evidence: .reported, observedAt: at(5))
            b.check("agent says installed → CLAIMED_NOT_VERIFIED", "intent tracking", expected: "CLAIMED_NOT_VERIFIED", actual: s.report(i, now: at(6)).status.rawValue)
            s.record(.verification, scope: nr, subject: "duo.install", value: "installed", source: "devicectl.readback", authority: .verifier, evidence: .device, observedAt: at(9))
            b.check("independent read-back → DONE_VERIFIED", "intent tracking", expected: "DONE_VERIFIED", actual: s.report(i, now: at(10)).status.rawValue)
        }
        // 5. State vs history: history keeps the failed attempt; current state reflects the newest truth.
        do {
            let s = StellaTruthStore()
            s.record(.observation, scope: nr, subject: "ci.native-build", value: "cancelled", source: "github", authority: .system, evidence: .automated, observedAt: at(0))
            s.record(.observation, scope: nr, subject: "ci.native-build", value: "passed", source: "github", authority: .system, evidence: .automated, observedAt: at(30))
            let h = s.history(nr, subject: "ci.native-build").map(\.value).joined(separator: ",")
            let now = s.belief(nr, "ci.native-build", now: at(31))
            b.check("history keeps both events; state is the latest", "state vs history",
                    expected: "history=cancelled,passed state=passed CURRENT", actual: "history=\(h) state=\(now.value ?? "") \(now.status.rawValue)")
        }
        // 6. Contradiction detection between equally authoritative systems.
        do {
            let s = StellaTruthStore()
            s.record(.observation, scope: nr, subject: "mac.gateway", value: "running", source: "launchd", authority: .system, evidence: .live, observedAt: at(0), validFor: hour)
            s.record(.observation, scope: nr, subject: "mac.gateway", value: "unreachable", source: "duo.client", authority: .system, evidence: .device, observedAt: at(2), validFor: hour)
            let x = s.belief(nr, "mac.gateway", now: at(3))
            b.check("two systems disagree → CONFLICTED with both named", "contradiction detection",
                    expected: "CONFLICTED duo.client vs launchd", actual: "\(x.status.rawValue) \(x.basis?.source ?? "") vs \(x.competing.map(\.source).joined())")
            let att = s.attention(nr, now: at(3)).map(\.kind.rawValue)
            b.check("conflict is surfaced proactively", "contradiction detection", expected: "conflict", actual: att.joined(separator: ","))
        }
        // 7. Stale evidence is never presented as current.
        do {
            let s = StellaTruthStore()
            s.record(.observation, scope: nr, subject: "arc.health", value: "healthy", source: "arc.probe", authority: .system, evidence: .live, observedAt: at(0), validFor: 15 * 60)
            let x = s.belief(nr, "arc.health", now: at(24 * 60))
            let block = s.contextBlock(nr, now: at(24 * 60))
            b.check("yesterday's health check is STALE in the model context", "stale evidence",
                    expected: "STALE true", actual: "\(x.status.rawValue) \(block.contains("STALE arc.health.status = healthy"))")
        }
        // 8. Uncertainty: unknown is said, not guessed; inference is labelled unverified.
        do {
            let s = StellaTruthStore()
            let u = s.belief(nr, "duo.battery", now: at(0))
            s.record(.claim, scope: nr, subject: "bureauify.sync", value: "probably finished", source: "stella.inference", authority: .inference, evidence: .inferred, observedAt: at(1))
            let i = s.belief(nr, "bureauify.sync", now: at(2))
            b.check("no evidence → UNKNOWN; inference → UNVERIFIED", "uncertainty",
                    expected: "UNKNOWN UNVERIFIED", actual: "\(u.status.rawValue) \(i.status.rawValue)")
        }
        // 9. Project isolation: nothing leaks between scopes.
        do {
            let s = StellaTruthStore()
            s.record(.decision, scope: bf, subject: "bureauify.pricing", value: "confidential tier plan", source: "founder", authority: .owner, evidence: .owner, observedAt: at(0))
            let i = intent(nr, "ship the NetRunner build", [.init(subject: "bureauify.pricing", attribute: "status", expected: "x")])
            let h = s.handoff(i, to: "codex", allowedTools: [], prohibited: [], now: at(1))
            b.check("Bureauify facts never appear in NetRunner search, context or handoffs", "project isolation",
                    expected: "0 false false", actual: "\(s.search(nr, "pricing").count) \(s.contextBlock(nr, now: at(1)).contains("confidential")) \(h.text.contains("confidential"))")
        }
        // 10. Authority boundaries: an agent cannot complete owner-gated work; the supervisor can stop it.
        do {
            let s = StellaTruthStore()
            let c = await StellaCoordinator(store: s, planner: FixturePlanner(), supervisor: FixtureSupervisor(requireOwner: true), agents: [FixtureAgent()])
            let r = await c.handle("publish the OTA build for the Duo", scope: nr, now: at(0))
            b.check("consequential step stops at owner approval; nothing executed", "authority boundaries",
                    expected: "OPEN SUPERVISOR DECISION: Prepared, not executed", actual: "\(r.status?.rawValue ?? "-") \(r.statements.last.map { "\($0.label.rawValue): \($0.text.prefix(22))" } ?? "")")
            let receipts = s.history(nr).filter { $0.kind == .receipt }.count
            b.check("no agent receipt exists after a withheld approval", "authority boundaries", expected: "0", actual: "\(receipts)")
        }
        // 11. Cross-system reconciliation: an agent's claim cannot overrule a verifier.
        do {
            let s = StellaTruthStore()
            s.record(.verification, scope: nr, subject: "ota.manifest", attribute: "version", value: "1.4.0-a81379b", source: "verifier.readback", authority: .verifier, evidence: .live, observedAt: at(0))
            let v = s.reconcile(StellaTruthEvent(id: UUID(), sequence: 0, kind: .claim, scope: nr, subject: "ota.manifest", attribute: "version", value: "1.5.0",
                                                 source: "agent.codex", authority: .agent, evidence: .reported, observedAt: at(1), recordedAt: at(1), validFor: nil,
                                                 causedBy: [], intentID: nil, retracts: nil, note: ""), now: at(1))
            let x = s.belief(nr, "ota.manifest", "version", now: at(2))
            b.check("agent contradicting a verifier is CONTRADICTED; belief keeps the verified value, disputed noted", "cross-system reconciliation",
                    expected: "CONTRADICTED 1.4.0-a81379b disputed=agent.codex", actual: "\(v.rawValue) \(x.value ?? "") disputed=\(x.disputedBy.map(\.source).joined())")
        }
        // 12. Correct handoff: objective, constraints, authority, labelled evidence, receipt contract.
        do {
            let s = StellaTruthStore()
            s.record(.observation, scope: nr, subject: "ota.publish", value: "staged", source: "ota.store", authority: .system, evidence: .live, observedAt: at(0), validFor: hour)
            let i = intent(nr, "publish the OTA build", [.init(subject: "ota.publish", attribute: "status", expected: "published")], constraints: ["tailnet only, never funnel"])
            let h = s.handoff(i, to: "codex", allowedTools: ["ota.publish"], prohibited: ["tailscale funnel"], now: at(5 * 60))
            let ok = h.text.contains("Objective: publish the OTA build") && h.text.contains("tailnet only, never funnel")
                && h.text.contains("Prohibited: tailscale funnel") && h.text.contains("[STALE] ota.publish.status = staged") && h.text.contains("Reply with:")
            let logged = s.history(nr, subject: "handoff.codex").count
            b.check("handoff carries objective, constraints, prohibitions, labelled evidence and receipt contract; it is logged", "correct handoff",
                    expected: "true 1", actual: "\(ok) \(logged)")
        }
        // 13. Outcome reconciliation through the full coordinator flow.
        do {
            let s = StellaTruthStore()
            let ok = await StellaCoordinator(store: s, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
                .handle("publish the OTA build for the Duo", scope: nr, now: at(0))
            b.check("agent claim + independent verification → DONE_VERIFIED", "outcome reconciliation", expected: "DONE_VERIFIED", actual: ok.status?.rawValue ?? "-")
            let s2 = StellaTruthStore()
            let unverified = await StellaCoordinator(store: s2, planner: FixturePlanner(), supervisor: FixtureSupervisor(verifiedValue: nil), agents: [FixtureAgent()])
                .handle("publish the OTA build for the Duo", scope: nr, now: at(0))
            b.check("agent claim without verification is not done", "outcome reconciliation", expected: "CLAIMED_NOT_VERIFIED", actual: unverified.status?.rawValue ?? "-")
            let labels = Set(ok.statements.map(\.label.rawValue))
            b.check("every coordinator statement is labelled by origin", "outcome reconciliation",
                    expected: "true", actual: "\(labels.isSubset(of: ["RETRIEVED FACT", "SUPERVISOR DECISION", "AGENT RESULT", "INFERENCE", "RECOMMENDATION", "UNKNOWN", "QUESTION"]) && labels.contains("AGENT RESULT"))")
        }
        // 14. Proactive warnings: build passed, deployment blocked; stale dependency; rule conflict.
        do {
            let s = StellaTruthStore()
            s.add(intent(nr, "release build to the Duo", [.init(subject: "build", attribute: "status", expected: "passed"), .init(subject: "deploy", attribute: "status", expected: "deployed")]))
            s.record(.observation, scope: nr, subject: "build", value: "passed", source: "ci", authority: .system, evidence: .automated, observedAt: at(0))
            s.record(.observation, scope: nr, subject: "deploy", value: "blocked", source: "ota.store", authority: .system, evidence: .live, observedAt: at(0))
            let msgs = s.attention(nr, now: at(1)).map(\.message)
            b.check("“the build passed, but the deployment is still blocked”", "proactive warnings",
                    expected: "build is passed, but deploy is still blocked.", actual: msgs.first { $0.contains("blocked") } ?? "none")
            let r = StellaTruthStore()
            r.record(.decision, scope: nr, subject: "rule.freeze", value: "freeze deploys until the Duo checks pass", source: "founder", authority: .owner, evidence: .owner, observedAt: at(0))
            let c = await StellaCoordinator(store: r, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
            let res = await c.handle("deploy the gateway build now", scope: nr, now: at(1))
            b.check("standing ground: a request that breaks an owner rule is challenged, not executed", "proactive warnings",
                    expected: "QUESTION no-receipt", actual: "\(res.statements.last?.label.rawValue ?? "") \(r.history(nr).contains { $0.kind == .receipt } ? "receipt" : "no-receipt")")
        }
        do {
            b.check("rules do not over-trigger: a deploy freeze does not block unrelated work", "proactive warnings",
                    expected: "true false false", actual: "\(StellaTruthStore.conflicts(rule: "freeze deploys until the Duo checks pass", objective: "deploy the gateway build")) \(StellaTruthStore.conflicts(rule: "freeze deploys until the Duo checks pass", objective: "publish the OTA build")) \(StellaTruthStore.conflicts(rule: "never use tailscale funnel", objective: "use tailscale serve for the store"))")
        }
        // 15. Interruption and resume: a half-finished intent survives a restart and resumes from the right step.
        do {
            let s = StellaTruthStore()
            let i = intent(nr, "pair the Duo", [.init(subject: "pairing.code", attribute: "status", expected: "matched"), .init(subject: "pairing.fingerprint", attribute: "status", expected: "approved")])
            s.add(i)
            s.record(.observation, scope: nr, subject: "pairing.code", value: "matched", source: "mac.gateway", authority: .system, evidence: .live, observedAt: at(0))
            let file = tmp.appendingPathComponent("resume.json")
            try StellaTruthPersistence.save(s, to: file)
            let resumed = try StellaTruthPersistence.load(from: file)   // app restarted mid-flow
            let r = resumed.report(i, now: at(2))
            b.check("after restart the intent resumes at the fingerprint step", "interruption and resume",
                    expected: "IN_PROGRESS obtain evidence for pairing.fingerprint.status", actual: "\(r.status.rawValue) \(r.nextStep)")
        }
        // 15b. Agent restart: the agent dies mid-handoff, the app restarts, a restarted agent finishes.
        do {
            let s = StellaTruthStore()
            let crashed = await StellaCoordinator(store: s, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [CrashingAgent()])
                .handle("publish the OTA build for the Duo", scope: nr, now: at(0))
            b.check("agent crash: nothing claimed done; the failure is said and recorded", "agent restart",
                    expected: "not done UNKNOWN unavailable",
                    actual: "\(crashed.status?.rawValue == "DONE_VERIFIED" ? "done" : "not done") \(crashed.statements.last?.label.rawValue ?? "-") \(s.belief(nr, "agent.codex", now: at(1)).value ?? "-")")
            let file = tmp.appendingPathComponent("agent-restart.json")
            try StellaTruthPersistence.save(s, to: file)
            let reloaded = try StellaTruthPersistence.load(from: file)          // app restarted
            let again = await StellaCoordinator(store: reloaded, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
                .handle("publish the OTA build for the Duo", scope: nr, now: at(5))
            let failureKept = reloaded.history(nr, subject: "agent.codex").contains { $0.value == "unavailable" }
            b.check("after restart the restarted agent completes; done only once verified; the failed attempt stays in history", "agent restart",
                    expected: "DONE_VERIFIED true", actual: "\(again.status?.rawValue ?? "-") \(failureKept)")
        }
        // 16. Clarifying questions for ambiguous requests.
        do {
            let r = await StellaCoordinator(store: StellaTruthStore(), planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
                .handle("fix it", scope: nr, now: at(0))
            b.check("ambiguous request → one clarifying question, no action", "clarifying questions",
                    expected: "QUESTION nil", actual: "\(r.statements.last?.label.rawValue ?? "") \(r.intent.map { _ in "intent" } ?? "nil")")
        }
        // 17. Local Intelligence Object routing.
        do {
            let rows = [(true, true, true, true), (false, false, false, true), (false, true, true, true), (false, true, false, true), (false, true, false, false)]
                .map { StellaIntelligenceSource.route(developerMode: $0.0, remoteConfigured: $0.1, remoteReachable: $0.2, localAvailable: $0.3).rawValue }
            b.check("Developer Mode / none configured / reachable / unreachable / nothing", "intelligence source routing",
                    expected: "LOCAL LOCAL REMOTE FALLBACK UNAVAILABLE", actual: rows.joined(separator: " "))
            // Remote facts do not silently overwrite local history: both remain, attributed.
            let s = StellaTruthStore()
            s.record(.decision, scope: nr, subject: "pref.voice", value: "Zoe", source: "local.io", authority: .owner, evidence: .owner, observedAt: at(0))
            s.record(.claim, scope: nr, subject: "pref.voice", value: "Ava", source: "remote.io", authority: .agent, evidence: .reported, observedAt: at(5))
            let x = s.belief(nr, "pref.voice", now: at(6))
            b.check("remote proposal does not overwrite the owner's local decision", "intelligence source routing",
                    expected: "Zoe history=2 disputed=remote.io", actual: "\(x.value ?? "") history=\(s.history(nr, subject: "pref.voice").count) disputed=\(x.disputedBy.map(\.source).joined())")
        }
        // 17b. Remote Intelligence Object boundary (fixtures; no real remote is configured).
        do {
            struct Remote: StellaRemoteIntelligenceObject {
                let id: String; let failure: StellaRemoteError?; let facts: [StellaRemoteFact]
                func fetch(scope: StellaScope, since: Date?) async throws -> [StellaRemoteFact] {
                    if let failure { throw failure }; return facts
                }
            }
            let s = StellaTruthStore()
            s.record(.decision, scope: nr, subject: "pref.voice", value: "Zoe", source: "founder", authority: .owner, evidence: .owner, observedAt: at(0))
            let facts = [StellaRemoteFact(subject: "pref.voice", attribute: "status", value: "Ava", observedAt: at(5), provenance: "bureauify io record 7", validFor: nil),
                         StellaRemoteFact(subject: "bureauify.release", attribute: "status", value: "shipped", observedAt: at(5), provenance: "bureauify io record 9", validFor: hour)]
            let ok = await StellaRemoteSync.sync(s, remote: Remote(id: "fixture-io", failure: nil, facts: facts), scope: nr, developerMode: false, now: at(6))
            let voice = s.belief(nr, "pref.voice", now: at(6))
            b.check("reachable remote → REMOTE; facts imported attributed; owner decision not overwritten", "intelligence source routing",
                    expected: "REMOTE Zoe remote.fixture-io CURRENT history=2",
                    actual: "\(ok.source.rawValue) \(voice.value ?? "") \(s.belief(nr, "bureauify.release", now: at(6)).basis?.source ?? "") \(s.belief(nr, "bureauify.release", now: at(6)).status.rawValue) history=\(s.history(nr, subject: "pref.voice").count)")
            let down = await StellaRemoteSync.sync(s, remote: Remote(id: "fixture-io", failure: .unreachable, facts: []), scope: nr, developerMode: false, now: at(7))
            let denied = await StellaRemoteSync.sync(StellaTruthStore(), remote: Remote(id: "fixture-io", failure: .unauthorized, facts: []), scope: nr, developerMode: false, now: at(7))
            b.check("unreachable or unauthorized remote → FALLBACK; local answers remain; outage recorded", "intelligence source routing",
                    expected: "FALLBACK FALLBACK Zoe unavailable",
                    actual: "\(down.source.rawValue) \(denied.source.rawValue) \(s.belief(nr, "pref.voice", now: at(7)).value ?? "") \(s.belief(nr, "io.remote.fixture-io", now: at(7)).value ?? "")")
            let dev = await StellaRemoteSync.sync(s, remote: Remote(id: "fixture-io", failure: nil, facts: facts), scope: nr, developerMode: true, now: at(8))
            let none = await StellaRemoteSync.sync(s, remote: nil, scope: nr, developerMode: false, now: at(8))
            b.check("Developer Mode and no configured remote → LOCAL, nothing fetched", "intelligence source routing",
                    expected: "LOCAL LOCAL", actual: "\(dev.source.rawValue) \(none.source.rawValue)")
        }
        // 19. MCP coordination across ARC, Claude and ChatGPT (fixture endpoints, real adapter + directory).
        do {
            func coordinator(_ fixtures: [FixtureMCP], store: StellaTruthStore, approve: Bool = false) -> StellaMCPCoordinator {
                StellaMCPCoordinator(directory: StellaCapabilityDirectory(), endpoints: StellaMCPEndpoints(fixtures.map { StellaMCPDirectoryAdapter(exchange: $0) }),
                                     store: store, scope: nr, approve: { _ in approve })
            }
            let arc = FixtureMCP(connection: mcpConn("arc"), tools: ["objective_status": "ob-1 verified", "deploy": "deployed 1.4.0"])
            let claude = FixtureMCP(connection: mcpConn("claude"), tools: ["review_code": "2 findings"])
            let chatgpt = FixtureMCP(connection: mcpConn("chatgpt"), tools: ["summarize": "summary ready"])
            let s = StellaTruthStore()
            let c = coordinator([arc, claude, chatgpt], store: s)
            let found = await c.discover(now: at(0))
            b.check("discovers tools from all three MCPs", "mcp coordination",
                    expected: "arc:2 chatgpt:1 claude:1", actual: found.map { "\($0.connection.id):\($0.count)" }.joined(separator: " "))
            let routed = await c.endpoints(offering: "review_code")
            b.check("chooses the system that actually offers a tool", "mcp coordination", expected: "claude", actual: routed.joined(separator: ","))

            // Parallel wave, then a dependent call that receives earlier results as context.
            let calls = [StellaMCPCall(id: "status", endpoint: "arc", tool: "objective_status"),
                         StellaMCPCall(id: "review", endpoint: "claude", tool: "review_code"),
                         StellaMCPCall(id: "sum", endpoint: "chatgpt", tool: "summarize", after: ["status", "review"],
                                       arguments: { inputs in
                                           String(decoding: try! JSONSerialization.data(withJSONObject: ["arc": inputs["status"] ?? "", "claude": inputs["review"] ?? ""], options: [.sortedKeys]), as: UTF8.self)
                                       })]
            let t = Date()
            let rs = await c.run(calls, now: at(1))
            let labels = rs.map { $0.statement.rendered }
            b.check("every result is labelled with its originating system", "mcp coordination",
                    expected: "true true true", actual: "\(labels[0].contains("[AGENT RESULT] [arc]")) \(labels[1].contains("[AGENT RESULT] [claude]")) \(labels[2].contains("[AGENT RESULT] [chatgpt]"))")
            b.check("context passes from ARC and Claude to ChatGPT", "mcp coordination",
                    expected: "true", actual: "\(labels[2].contains("ob-1 verified") && labels[2].contains("2 findings"))")
            b.check("all three receipts are recorded in Stella's state, attributed", "mcp coordination",
                    expected: "mcp.arc,mcp.chatgpt,mcp.claude", actual: Set(s.history(nr).filter { $0.kind == .receipt }.map(\.source)).sorted().joined(separator: ","))
            _ = t

            // Wrong endpoint is refused, not sent.
            let wrong = await c.run([StellaMCPCall(id: "w", endpoint: "chatgpt", tool: "deploy")], now: at(2))
            b.check("a task is never sent to an endpoint that lacks the tool", "mcp coordination",
                    expected: "[SUPERVISOR DECISION] [chatgpt] deploy not run: chatgpt does not offer deploy; it is offered by arc",
                    actual: wrong[0].statement.rendered)

            // Consequential call without approval is refused; with approval it runs and is only a claim.
            let denied = await c.run([StellaMCPCall(id: "d", endpoint: "arc", tool: "deploy", effect: .consequential,
                                                    records: { _ in .init(subject: "gateway.deploy", attribute: "status", expected: "deployed") })], now: at(3))
            let s2 = StellaTruthStore()
            let c2 = coordinator([arc], store: s2, approve: true)
            _ = await c2.discover(now: at(0))
            _ = await c2.run([StellaMCPCall(id: "d", endpoint: "arc", tool: "deploy", effect: .consequential,
                                            records: { _ in .init(subject: "gateway.deploy", attribute: "status", expected: "deployed") })], now: at(3))
            let claim = s2.belief(nr, "gateway.deploy", now: at(4))
            b.check("consequential call: refused without biometric approval; with it, the result is only UNVERIFIED", "mcp authority",
                    expected: "needs your approval UNVERIFIED mcp.arc",
                    actual: "\(denied[0].statement.text.contains("needs your approval") ? "needs your approval" : denied[0].statement.text) \(claim.status.rawValue) \(claim.basis?.source ?? "")")

            // One endpoint offline: others still answer; the outage is recorded.
            let s3 = StellaTruthStore()
            var arcDown = arc; arcDown.offline = true
            let c3 = coordinator([arcDown, claude], store: s3)
            _ = await c3.discover(now: at(0))
            let mixed = await c3.run([StellaMCPCall(id: "a", endpoint: "arc", tool: "objective_status"),
                                      StellaMCPCall(id: "b", endpoint: "claude", tool: "review_code")], now: at(5))
            b.check("an unreachable system is reported as unavailable with unknown tools, never as lacking the tool", "mcp recovery",
                    expected: "[UNKNOWN] [arc] unavailable for objective_status: arc has not been reached; its tools are unknown",
                    actual: mixed[0].statement.rendered)
            b.check("one MCP offline: the others complete and the outage is recorded", "mcp recovery",
                    expected: "unavailable completed unavailable",
                    actual: "\({ if case .unavailable = mixed[0].outcome { return "unavailable" }; return "\(mixed[0].outcome)" }()) \({ if case .completed = mixed[1].outcome { return "completed" }; return "\(mixed[1].outcome)" }()) \(s3.belief(nr, "mcp.arc", now: at(5)).value ?? "")")

            // Read call recovers from a transient failure with one retry; consequential never auto-retries.
            let s4 = StellaTruthStore()
            var flaky = FixtureMCP(connection: mcpConn("claude"), tools: ["review_code": "2 findings"]); flaky.failCallsUntil = 1
            let c4 = coordinator([flaky], store: s4)
            _ = await c4.discover(now: at(0))
            let retried = await c4.run([StellaMCPCall(id: "r", endpoint: "claude", tool: "review_code")], now: at(6))
            var flakyArc = FixtureMCP(connection: mcpConn("arc"), tools: ["deploy": "deployed 1.4.0"]); flakyArc.failCallsUntil = 1
            let c5 = coordinator([flakyArc], store: StellaTruthStore(), approve: true)
            _ = await c5.discover(now: at(0))
            let noRetry = await c5.run([StellaMCPCall(id: "x", endpoint: "arc", tool: "deploy", effect: .consequential)], now: at(6))
            b.check("read call retried once and recovered; consequential call reported as unknown effect, not resubmitted", "mcp recovery",
                    expected: "completed(2) unknownEffect calls=1",
                    actual: "\({ if case .completed(_, let n) = retried[0].outcome { return "completed(\(n))" }; return "\(retried[0].outcome)" }()) \({ if case .unknownEffect = noRetry[0].outcome { return "unknownEffect" }; return "\(noRetry[0].outcome)" }()) calls=\(flakyArc.calls.n)")

            // Timeout and cancellation of an in-flight call.
            var slow = FixtureMCP(connection: mcpConn("chatgpt"), tools: ["summarize": "summary ready"]); slow.delay = 3_000_000_000
            let c6 = coordinator([slow], store: StellaTruthStore(), approve: true)
            _ = await c6.discover(now: at(0))
            let timed = await c6.run([StellaMCPCall(id: "t", endpoint: "chatgpt", tool: "summarize", effect: .consequential, timeout: 0.2)], now: at(7))
            let inflight = Task { await c6.run([StellaMCPCall(id: "k", endpoint: "chatgpt", tool: "summarize", timeout: 10)], now: at(8)) }
            try? await Task.sleep(nanoseconds: 200_000_000)
            let cancelStart = Date()
            inflight.cancel()
            let cancelled = await inflight.value
            let cancelMs = Int(Date().timeIntervalSince(cancelStart) * 1000)
            b.check("in-flight calls time out and cancel promptly", "mcp recovery",
                    expected: "unknownEffect cancelled fast",
                    actual: "\({ if case .unknownEffect = timed[0].outcome { return "unknownEffect" }; return "\(timed[0].outcome)" }()) \(cancelled[0].outcome == .cancelled ? "cancelled" : "\(cancelled[0].outcome)") \(cancelMs < 1000 ? "fast" : "\(cancelMs)ms")")

            // Two endpoints disagree about the same fact → CONFLICTED? No: both are agent claims (UNVERIFIED),
            // and the disagreement is visible rather than one silently winning.
            let s7 = StellaTruthStore()
            let arcSays = FixtureMCP(connection: mcpConn("arc"), tools: ["build_status": "passed"])
            let codexSays = FixtureMCP(connection: mcpConn("chatgpt"), tools: ["build_status": "failed"])
            let c7 = coordinator([arcSays, codexSays], store: s7)
            _ = await c7.discover(now: at(0))
            _ = await c7.run([StellaMCPCall(id: "1", endpoint: "arc", tool: "build_status", records: { .init(subject: "build", attribute: "status", expected: $0.contains("passed") ? "passed" : "failed") }),
                              StellaMCPCall(id: "2", endpoint: "chatgpt", tool: "build_status", records: { .init(subject: "build", attribute: "status", expected: $0.contains("passed") ? "passed" : "failed") })], now: at(9))
            let build = s7.belief(nr, "build", now: at(10))
            b.check("two MCPs contradict each other → CONFLICTED, both named, nothing claimed done", "mcp contradiction",
                    expected: "CONFLICTED 2", actual: "\(build.status.rawValue) \(1 + build.competing.count)")
        }
        // 20. Multiple MCP endpoint profiles, each independent.
        do {
            let storage = MemoryProfileStorage(), vault = MemoryVault()
            let reg = try StellaMCPProfileRegistry(storage: storage, vault: vault)
            let fixtureToken = UUID().uuidString + UUID().uuidString   // generated per run, never a literal
            try reg.add(id: "arc", name: "ARC", endpoint: "https://arc.example/mcp", project: "netrunner", account: "founder", token: fixtureToken)
            try reg.add(id: "claude", name: "Claude", endpoint: "https://claude.example/mcp", project: "netrunner", account: "founder")
            try reg.add(id: "chatgpt", name: "ChatGPT", endpoint: "https://chatgpt.example/mcp", project: "netrunner", account: "founder")
            let dup = (try? reg.add(id: "arc", name: "ARC 2", endpoint: "https://x.example/mcp", project: "netrunner", account: "founder")) == nil
            let plain = (try? reg.add(id: "bad", name: "Bad", endpoint: "http://bad.example/mcp", project: "netrunner", account: "founder")) == nil
            let stored = String(decoding: storage.data ?? Data(), as: UTF8.self)
            b.check("three profiles side by side; duplicate and plain-HTTP endpoints refused; token kept out of the profile file", "mcp profiles",
                    expected: "arc,chatgpt,claude true true false true",
                    actual: "\(reg.profiles.map(\.id).sorted().joined(separator: ",")) \(dup) \(plain) \(stored.contains(fixtureToken)) \(vault.has(profile: "arc"))")

            let dir = StellaCapabilityDirectory()
            let arcF = FixtureMCP(connection: reg.profile("arc")!.stellaConnection, tools: ["objective_status": "ok"])
            var claudeDown = FixtureMCP(connection: reg.profile("claude")!.stellaConnection, tools: ["review_code": "ok"]); claudeDown.offline = true
            let gptF = FixtureMCP(connection: reg.profile("chatgpt")!.stellaConnection, tools: ["summarize": "ok"])
            try await reg.reconnect("arc", directory: dir, source: StellaMCPDirectoryAdapter(exchange: arcF), now: at(0))
            try await reg.reconnect("claude", directory: dir, source: StellaMCPDirectoryAdapter(exchange: claudeDown), now: at(0))
            try await reg.reconnect("chatgpt", directory: dir, source: StellaMCPDirectoryAdapter(exchange: gptF), now: at(0))
            try reg.setEnabled("chatgpt", false)
            let health = reg.profiles.sorted { $0.id < $1.id }.map { "\($0.id)=\($0.health.rawValue)" }.joined(separator: " ")
            b.check("reconnect and disable act on one profile only; each has its own health", "mcp profiles",
                    expected: "arc=healthy chatgpt=disabled claude=offline", actual: health)
            b.check("a disabled profile is never offered to the coordinator", "mcp profiles",
                    expected: "arc,claude", actual: reg.active().map(\.id).sorted().joined(separator: ","))
            b.check("discovered capabilities are kept per profile", "mcp profiles",
                    expected: "objective_status", actual: reg.profile("arc")!.capabilities.joined(separator: ","))

            claudeDown.offline = false
            try await reg.reconnect("claude", directory: dir, source: StellaMCPDirectoryAdapter(exchange: claudeDown), now: at(1))
            try reg.remove("arc")
            vault.tokens["missing-check"] = nil
            let reloaded = try StellaMCPProfileRegistry(storage: storage, vault: vault)
            b.check("reconnect recovers one; removing one forgets only its credential; profiles survive a restart", "mcp profiles",
                    expected: "chatgpt=disabled claude=healthy vault-arc=false",
                    actual: reloaded.profiles.sorted { $0.id < $1.id }.map { "\($0.id)=\($0.health.rawValue)" }.joined(separator: " ") + " vault-arc=\(vault.has(profile: "arc"))")
            storage.data = Data("not json".utf8)
            b.check("an unreadable profile file is refused, never silently replaced", "mcp profiles",
                    expected: "refused", actual: (try? StellaMCPProfileRegistry(storage: storage, vault: vault)) == nil ? "refused" : "replaced")
        } catch {
            b.check("mcp profiles scenario ran", "mcp profiles", expected: "no error", actual: "\(error)")
        }
        // 18. The store refuses raw credentials.
        do {
            let s = StellaTruthStore()
            s.record(.observation, scope: nr, subject: "arc.token", value: "Bearer abcdefghijklmnopqrstuvwxyz012345", source: "x", authority: .system, evidence: .live, observedAt: at(0))
            var refused = "no"
            do { _ = try StellaTruthPersistence.encode(s) } catch { refused = "yes" }
            b.check("credential-like values are refused at persistence", "security", expected: "yes", actual: refused)
        }

        let passed = b.results.filter(\.pass).count
        print("\nStellaContextBench: \(passed)/\(b.results.count) passed")
        if let path = arg("--out") {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            struct Doc: Codable { let benchmark: String; let commit: String; let environment: String; let timestamp: String
                                  let evidenceClass: String; let passed: Int; let total: Int; let results: [BenchResult] }
            let doc = Doc(benchmark: "StellaContextBench v1", commit: arg("--commit") ?? "unknown",
                          environment: "\(ProcessInfo.processInfo.operatingSystemVersionString), swiftc standalone, deterministic clock, no network/model",
                          timestamp: ISO8601DateFormatter().string(from: Date()), evidenceClass: "AUTOMATED",
                          passed: passed, total: b.results.count, results: b.results)
            try enc.encode(doc).write(to: URL(fileURLWithPath: path))
        }
        if passed != b.results.count { exit(1) }
    }
}
