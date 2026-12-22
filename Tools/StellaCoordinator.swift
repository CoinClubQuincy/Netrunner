import Foundation

// Stella as the conversational control plane: she routes between the planning system, the
// Intelligence Object (StellaTruthStore), a supervisor and execution agents, and labels every
// statement by where it came from. She does not originate authoritative facts: anything she
// says that no connected system established is labelled INFERENCE, RECOMMENDATION or UNKNOWN.
//
//   request → Intelligence Object (context) → planner (objective, plan) → supervisor (authority,
//   agent) → agent (bounded work + evidence) → supervisor (evaluate) → Intelligence Object
//   (record) → Stella (explain the verified outcome)

enum StellaStatementLabel: String, Codable, Sendable {
    case retrievedFact = "RETRIEVED FACT"
    case supervisorDecision = "SUPERVISOR DECISION"
    case agentResult = "AGENT RESULT"
    case inference = "INFERENCE"
    case recommendation = "RECOMMENDATION"
    case unknown = "UNKNOWN"
    case question = "QUESTION"
}

struct StellaStatement: Equatable, Sendable {
    let label: StellaStatementLabel
    let text: String
    var rendered: String { "[\(label.rawValue)] \(text)" }
}

/// The planning system: turns a request plus current context into an intent, or asks.
protocol StellaPlanner: Sendable {
    func plan(request: String, scope: StellaScope, context: String) -> StellaPlanResult
}

enum StellaPlanResult: Sendable {
    case intent(StellaIntent, steps: [String])
    case needsClarification(String)
}

/// The supervisor: authority, routing and acceptance of results.
protocol StellaSupervisor: Sendable {
    func authorize(_ intent: StellaIntent, handoff: StellaHandoff) -> StellaSupervision
    /// Independently checks the effect an agent claims. Returns observations made by the
    /// supervisor's own verifier (never a copy of the agent's claim).
    func verify(_ intent: StellaIntent, receipt: StellaAgentReceipt) -> [StellaVerifiedObservation]
}

enum StellaSupervision: Sendable {
    case approved(agent: String, allowedTools: [String])
    case needsOwnerApproval(String)   // e.g. biometric approval for a consequential action
    case refused(String)
}

struct StellaVerifiedObservation: Sendable {
    let subject: String
    let attribute: String
    let value: String
    let source: String
    let evidence: StellaEvidenceClass
}

/// Execution agents and tools: bounded operations that return a receipt with claimed effects.
protocol StellaAgent: Sendable {
    var id: String { get }
    func perform(_ handoff: StellaHandoff) async throws -> StellaAgentReceipt
}

struct StellaAgentReceipt: Sendable {
    let agent: String
    let handoffID: UUID
    let summary: String
    let claims: [StellaAcceptance]   // what the agent says it achieved
}

struct StellaCoordinationResult: Sendable {
    let statements: [StellaStatement]
    let intent: StellaIntent?
    let status: StellaIntentStatus?
    let handoff: StellaHandoff?
    var transcript: String { statements.map(\.rendered).joined(separator: "\n") }
}

final class StellaCoordinator: @unchecked Sendable {
    let store: StellaTruthStore
    let planner: StellaPlanner
    let supervisor: StellaSupervisor
    let agents: [String: StellaAgent]
    let prohibited: [String]

    init(store: StellaTruthStore, planner: StellaPlanner, supervisor: StellaSupervisor, agents: [StellaAgent],
         prohibited: [String] = ["act outside the handoff scope", "use credentials not granted in the handoff",
                                 "report completion without evidence"]) {
        self.store = store; self.planner = planner; self.supervisor = supervisor
        self.agents = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) }); self.prohibited = prohibited
    }

    func handle(_ request: String, scope: StellaScope, now: Date) async -> StellaCoordinationResult {
        var said: [StellaStatement] = []
        // 1. Intelligence Object: what do we know, from where, and is it current?
        let context = store.contextBlock(scope, now: now)
        for b in store.state(scope, now: now) where b.status != .current {
            said.append(.init(label: b.status == .unknown ? .unknown : .retrievedFact,
                              text: "\(b.key) is \(b.status.rawValue): " + b.reasons.joined(separator: "; ")))
        }
        // 2. Planner: objective and plan, or a question.
        let intent: StellaIntent
        switch planner.plan(request: request, scope: scope, context: context) {
        case .needsClarification(let q):
            said.append(.init(label: .question, text: q))
            return .init(statements: said, intent: nil, status: nil, handoff: nil)
        case .intent(let i, let steps):
            intent = i
            store.add(i)
            said.append(.init(label: .recommendation, text: "Plan for “\(i.objective)”: " + steps.joined(separator: " → ")))
        }
        // Standing ground: owner rules and conflicting current state come before execution.
        let objections = store.attention(scope, now: now).filter { $0.kind == .ruleConflict || $0.kind == .conflict }
            .filter { $0.message.contains(intent.objective) || $0.kind == .conflict }
        if !objections.isEmpty {
            for o in objections { said.append(.init(label: .retrievedFact, text: o.message)) }
            said.append(.init(label: .question, text: "This conflicts with what is on record. Should I proceed anyway, change the plan, or keep the existing rule?"))
            return .init(statements: said, intent: intent, status: store.report(intent, now: now).status, handoff: nil)
        }
        // 3. Supervisor: authority and routing, with an exact handoff.
        let draft = store.handoff(intent, to: "supervisor", allowedTools: [], prohibited: prohibited, now: now)
        let agent: StellaAgent
        let handoff: StellaHandoff
        switch supervisor.authorize(intent, handoff: draft) {
        case .refused(let why):
            said.append(.init(label: .supervisorDecision, text: "Refused: \(why)"))
            return .init(statements: said, intent: intent, status: store.report(intent, now: now).status, handoff: draft)
        case .needsOwnerApproval(let what):
            said.append(.init(label: .supervisorDecision, text: "Prepared, not executed: \(what) needs your approval."))
            return .init(statements: said, intent: intent, status: store.report(intent, now: now).status, handoff: draft)
        case .approved(let agentID, let tools):
            guard let a = agents[agentID] else {
                said.append(.init(label: .unknown, text: "The supervisor chose \(agentID), which is not connected."))
                return .init(statements: said, intent: intent, status: store.report(intent, now: now).status, handoff: draft)
            }
            agent = a
            handoff = store.handoff(intent, to: agentID, allowedTools: tools, prohibited: prohibited, now: now)
            said.append(.init(label: .supervisorDecision, text: "Routed to \(agentID) with tools \(tools.joined(separator: ", "))."))
        }
        // 4. Agent: bounded work. Its claims are recorded as claims, never as facts.
        let receipt: StellaAgentReceipt
        do {
            receipt = try await agent.perform(handoff)
        } catch {
            store.record(.observation, scope: scope, subject: "agent.\(agent.id)", value: "unavailable", source: "stella",
                         authority: .system, evidence: .live, observedAt: now, validFor: 900, note: "\(error)")
            said.append(.init(label: .unknown, text: "\(agent.id) did not complete the work (\(error)). Nothing is recorded as done."))
            return .init(statements: said, intent: intent, status: store.report(intent, now: now).status, handoff: handoff)
        }
        let receiptEvent = store.record(.receipt, scope: scope, subject: "handoff.\(agent.id)", attribute: "receipt",
                                        value: receipt.summary, source: "agent.\(agent.id)", authority: .agent,
                                        evidence: .reported, observedAt: now, intentID: intent.id)
        for c in receipt.claims {
            _ = store.reconcile(StellaTruthEvent(id: UUID(), sequence: 0, kind: .claim, scope: scope, subject: c.subject,
                                                 attribute: c.attribute, value: c.expected, source: "agent.\(agent.id)",
                                                 authority: .agent, evidence: .reported, observedAt: now, recordedAt: now,
                                                 validFor: nil, causedBy: [receiptEvent.id], intentID: intent.id,
                                                 retracts: nil, note: receipt.summary), now: now)
        }
        said.append(.init(label: .agentResult, text: "\(agent.id): \(receipt.summary)"))
        // 5. Supervisor evaluates independently; 6. the Intelligence Object records the verified state.
        for o in supervisor.verify(intent, receipt: receipt) {
            store.record(.verification, scope: scope, subject: o.subject, attribute: o.attribute, value: o.value,
                         source: o.source, authority: .verifier, evidence: o.evidence, observedAt: now,
                         causedBy: [receiptEvent.id], intentID: intent.id)
        }
        // 7. Stella explains the verified outcome, labelled.
        let report = store.report(intent, now: now)
        for a in report.met {
            said.append(.init(label: .retrievedFact, text: "Verified: \(a.subject).\(a.attribute) = \(a.expected)."))
        }
        for (a, b) in report.unmet {
            said.append(.init(label: b.status == .unknown ? .unknown : .retrievedFact,
                              text: "Not verified: \(a.subject).\(a.attribute) is \(b.value ?? "unknown") [\(b.status.rawValue)]."))
        }
        said.append(.init(label: report.status == .done ? .supervisorDecision : .recommendation,
                          text: report.status == .done ? "Done, independently verified." : "Status \(report.status.rawValue). Next: \(report.nextStep)."))
        return .init(statements: said, intent: intent, status: report.status, handoff: handoff)
    }
}
