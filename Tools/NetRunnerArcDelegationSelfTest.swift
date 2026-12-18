#if DEBUG
import Foundation

// AIP 0.1 client conformance — governance + canonicalization self-test (DEBUG + simulator only).
//
// Proves the deterministic half of the Stella -> ARC governed objective-delegation path against the
// canonical interop/aip contract: byte-exact canonical JSON and acceptance digests (R1), the
// effect ordering, and exact-hash approvals that never raise authority (R4). The live objective
// round-trip against the reference runtime is covered by the Mac-package integration test
// (AIPReferenceRuntimeTests); reaching a real ARC runtime is endpoint acceptance. Golden digests
// were produced by the spec's own Python `canonical`/`sha` so parity is to the protocol, not to us.
enum NetRunnerArcDelegationSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        typealias AIP = NetRunnerAIP

        // R1 — canonical JSON is byte-identical to the spec's Python canonicalization.
        let report = AIP.AcceptanceCriterion(id: "report",
            detail: "A Markdown report exists and names at least one agency.",
            kind: .artifact, mediaType: "text/markdown", contains: "Agency")
        let req = AIP.ObjectiveRequest(clientRequestID: "0b9c7e2a-6a51-4d3e-9a8a-3f1d2c4b5a69",
            title: "Weekly spending report", intent: "Produce a weekly report of federal spending changes.",
            acceptance: [report], maxEffect: .record)
        let expectedCanon = "[{\"check\":{\"contains\":\"Agency\",\"kind\":\"artifact\",\"media_type\":\"text/markdown\"},\"description\":\"A Markdown report exists and names at least one agency.\",\"id\":\"report\"}]"
        guard AIP.canonical(req.acceptanceJSON) == expectedCanon else { return fail("canonical JSON mismatch") }
        guard req.acceptanceDigest == "sha256:8d2a870f4fb887a2cdb5341fded929a6804f7d1ca847540706e8b01216248261" else {
            return fail("acceptance digest mismatch")
        }
        // Two-criterion (adds a capability/publish check) — a different fixed digest.
        let published = AIP.AcceptanceCriterion(id: "published", detail: "The report is published.",
                                                kind: .capability, capability: "files.publish")
        let req2 = AIP.ObjectiveRequest(clientRequestID: "c2", title: "t", intent: "i",
                                        acceptance: [report, published], maxEffect: .consequential)
        guard req2.acceptanceDigest == "sha256:27e8c78cccb447c350a0f6eeee29f5f385359eee1a72ed527aa9c092767b591a" else {
            return fail("two-criterion digest mismatch")
        }

        // String escaping matches json.dumps(ensure_ascii=False): quote/backslash/newline escaped, non-ASCII literal.
        guard AIP.canonical(.string("a\"\\\n€")) == "\"a\\\"\\\\\\n€\"" else { return fail("string escape mismatch") }

        // Effect ordering (increasing strength).
        guard AIP.Effect.observe < .record, AIP.Effect.record < .mutate,
              AIP.Effect.mutate < .consequential, AIP.Effect.consequential < .destructive else {
            return fail("effect ordering")
        }

        // R4 — exact-hash approvals, authority never raised.
        let hash = "sha256:" + String(repeating: "9", count: 64)
        let publish = AIP.ApprovalAction(capability: "files.publish", effect: .consequential, summary: "Publish report.md", requestHash: hash)
        // Approving a consequential action under max_effect=record is refused (not approved).
        guard AIP.decideApproval(publish, maxEffect: .record, choice: .approve) == .failure(.aboveAuthority) else {
            return fail("approve above authority must be refused")
        }
        // At/below authority: approved, bound to the EXACT request hash.
        guard case .success(let okDecision) = AIP.decideApproval(publish, maxEffect: .consequential, choice: .approve),
              okDecision.decision == "approve", okDecision.requestHash == hash else { return fail("approve at authority") }
        let record = AIP.ApprovalAction(capability: "files.write", effect: .record, summary: "Write report.md", requestHash: hash)
        guard case .success = AIP.decideApproval(record, maxEffect: .mutate, choice: .approve) else { return fail("approve below authority") }
        // Denial is always allowed — even for an action above authority — and carries the exact hash.
        guard case .success(let denied) = AIP.decideApproval(publish, maxEffect: .record, choice: .deny),
              denied.decision == "deny", denied.requestHash == hash else { return fail("deny always allowed") }
        // A malformed request hash is rejected for both choices.
        let bad = AIP.ApprovalAction(capability: "x", effect: .record, summary: "s", requestHash: "nope")
        guard AIP.decideApproval(bad, maxEffect: .destructive, choice: .approve) == .failure(.malformedHash),
              AIP.decideApproval(bad, maxEffect: .destructive, choice: .deny) == .failure(.malformedHash) else {
            return fail("malformed hash must be rejected")
        }

        // Objective-request well-formedness.
        guard req.isWellFormed else { return fail("valid request not well-formed") }
        let emptyIntent = AIP.ObjectiveRequest(clientRequestID: "ok", title: "t", intent: "",
                                               acceptance: [report], maxEffect: .observe)
        guard !emptyIntent.isWellFormed else { return fail("empty intent accepted") }
        let badIters = AIP.ObjectiveRequest(clientRequestID: "ok", title: "t", intent: "i",
                                            acceptance: [report], maxEffect: .observe, maxIterations: 0)
        guard !badIters.isWellFormed else { return fail("out-of-range iterations accepted") }

        // Objective authoring: a valid spec builds (digest a pure function of acceptance), an
        // ill-formed one is refused before anything is submitted.
        let spec = AIP.ObjectiveSpec(title: "Weekly report", intent: "Produce a report.",
                                     acceptance: [report], maxEffect: .record)
        guard case .success(let built) = AIP.build(spec), built.acceptanceDigest == req.acceptanceDigest else {
            return fail("spec build / digest parity")
        }
        let badSpec = AIP.ObjectiveSpec(title: "", intent: "i", acceptance: [report], maxEffect: .record)
        guard case .failure(.malformed) = AIP.build(badSpec) else { return fail("malformed spec must be refused") }

        // inc67 — cross-surface delegation: each surface composes a conformant ObjectiveSpec through
        // the one authoring path and pins the effect ceiling it is allowed to authorize.
        typealias Surfaces = NetRunnerAIPObjectives
        // Cyberdeck observation plan: read-only (.observe); at least one remote operation required.
        guard case .success(let cyber) = Surfaces.fromCyberdeckPlan(
                name: "Evening sweep", remoteOperations: ["arc.status"], acceptance: [report]),
              cyber.maxEffect == .observe else { return fail("cyberdeck surface ceiling") }
        guard Surfaces.fromCyberdeckPlan(name: "x", remoteOperations: [], acceptance: [report]) == .failure(.emptyInput) else {
            return fail("cyberdeck empty operations must be refused")
        }
        // Agent planning: effect follows mode; an unrecognized mode is refused, not defaulted.
        guard case .success(let plan) = Surfaces.fromAgentPlanning(mode: "plan", objective: "Outline.", acceptance: [report]),
              plan.maxEffect == .observe,
              case .success(let evalSpec) = Surfaces.fromAgentPlanning(mode: "evaluate", objective: "Check.", acceptance: [report]),
              evalSpec.maxEffect == .record,
              case .success(let buildSpec) = Surfaces.fromAgentPlanning(mode: "build", objective: "Build.", acceptance: [report]),
              buildSpec.maxEffect == .mutate else { return fail("agent surface ceilings") }
        guard Surfaces.fromAgentPlanning(mode: "deploy", objective: "Ship.", acceptance: [report]) == .failure(.unknownMode) else {
            return fail("agent unknown mode must be refused")
        }
        // Authorized CLI: running a command is always consequential (requires exact-hash approval).
        guard case .success(let cli) = Surfaces.fromAuthorizedCLI(command: "generate-report", acceptance: [report]),
              cli.maxEffect == .consequential else { return fail("cli surface ceiling") }

        return Outcome(ok: true, summary: "AIP PASS canon+digest+R4+build+surfaces")
        #else
        return Outcome(ok: false, summary: "AIP simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "AIP FAIL \(why)") }
}
#endif
