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
    func perform(_ handoff: StellaHandoff) -> StellaAgentReceipt {
        StellaAgentReceipt(agent: id, handoffID: handoff.id, summary: "published build 1.4.0",
                           claims: handoff.acceptance)
    }
}

// MARK: scenarios

@main
enum StellaContextBenchMain {
    static func main() throws {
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
            let c = StellaCoordinator(store: s, planner: FixturePlanner(), supervisor: FixtureSupervisor(requireOwner: true), agents: [FixtureAgent()])
            let r = c.handle("publish the OTA build for the Duo", scope: nr, now: at(0))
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
            let ok = StellaCoordinator(store: s, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
                .handle("publish the OTA build for the Duo", scope: nr, now: at(0))
            b.check("agent claim + independent verification → DONE_VERIFIED", "outcome reconciliation", expected: "DONE_VERIFIED", actual: ok.status?.rawValue ?? "-")
            let s2 = StellaTruthStore()
            let unverified = StellaCoordinator(store: s2, planner: FixturePlanner(), supervisor: FixtureSupervisor(verifiedValue: nil), agents: [FixtureAgent()])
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
            let c = StellaCoordinator(store: r, planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
            let res = c.handle("deploy the gateway build now", scope: nr, now: at(1))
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
        // 16. Clarifying questions for ambiguous requests.
        do {
            let r = StellaCoordinator(store: StellaTruthStore(), planner: FixturePlanner(), supervisor: FixtureSupervisor(), agents: [FixtureAgent()])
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
