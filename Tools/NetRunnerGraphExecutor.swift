import Foundation

// Bounded executable traversal of a NetRunnerGoalGraph (roadmap M5.06–M5.08, M6.05).
// - The approved end condition is frozen at start; a run refuses to continue if it changes.
//   Middle plans may be revised between steps; the run follows the current links.
// - Every attempt, outcome and edge is an append-only durable event (JSON lines), written
//   to disk before it counts. A failed write stops the run (fail closed).
// - Resume rebuilds position from events. An attempt with no recorded outcome is
//   `unknown`; the node is not re-run unless the caller declares it idempotent. A recorded
//   outcome whose edge was not yet taken is advanced on resume, never re-run.
// - Only an explicit NetRunnerKnownFailure counts as failure; any other error leaves the
//   outcome unknown for reconciliation.
// - One runner per log at a time (advisory file lock).
// - Finite: visit budget and feedback-loop budget stop the run; agents cannot extend them.

enum NetRunnerNodeOutcome: String, Codable, Sendable { case success, failure }

struct NetRunnerNodeResult: Codable, Equatable, Sendable {
    var outcome: NetRunnerNodeOutcome
    var evidence: String
}

/// Thrown by a node runner only when it knows the work did not take effect.
struct NetRunnerKnownFailure: Error, Sendable {
    var evidence: String
}

enum NetRunnerRunStatus: String, Codable, Sendable {
    case running, accepted, blocked, budgetExhausted, reconcileRequired, endConditionChanged, journalFailed
}

struct NetRunnerRunEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case started, attemptStarted, attemptFinished, edge, endCheck, finished, dispatched, expertPlan }
    var seq: Int
    var at: Date
    var kind: Kind
    var node: UUID?
    var edge: UUID?
    var result: NetRunnerNodeResult?
    var status: NetRunnerRunStatus?
    var note: String?
}

struct NetRunnerRunBudget: Codable, Equatable, Sendable {
    var maxVisits: Int = 24
    /// Failure and reassess traversals (feedback loops), wherever they occur in the graph.
    var maxLoops: Int = 4
}

/// Position derived purely from the event log; the UI's Board and Map render this.
struct NetRunnerRunState: Equatable, Sendable {
    var current: UUID?
    var visits: [UUID: Int] = [:]
    var totalVisits = 0
    var loops = 0
    var route: [UUID] = []
    var traversed: [UUID] = []
    var status: NetRunnerRunStatus = .running
    var pendingAttempt: UUID?
    /// The pending attempt's request left this device (a `dispatched` event was saved first).
    /// False: started but never sent, safe to send. True: outcome unknown, reconcile first.
    var pendingDispatched = false
    /// Sends recorded for the pending attempt (more than one only after an explicit resend).
    var pendingSends = 0
    var lastResult: NetRunnerNodeResult?
    /// Outcome recorded but its edge not yet taken (crash between the two writes).
    var unadvanced: UUID?
    var endHash: String?
}

enum NetRunnerCardStatus: String, Sendable { case waiting, running, passed, failed, accepted, blocked }

struct NetRunnerCardState: Equatable, Sendable {
    var status: NetRunnerCardStatus = .waiting
    var visits = 0
    var evidence = ""
}

final class NetRunnerGraphRun: @unchecked Sendable {
    private(set) var graph: NetRunnerGoalGraph
    let budget: NetRunnerRunBudget
    let logURL: URL
    private(set) var events: [NetRunnerRunEvent] = []
    private(set) var journalFailed = false
    private let clock: () -> Date
    private var lockFD: Int32 = -1

    enum RunError: Error, Equatable { case invalidGraph, logCorrupt, graphMismatch, journalWrite, busy }

    static func endHash(_ graph: NetRunnerGoalGraph) -> String {
        let end = graph.nodes.first { $0.kind == .end }
        let text = (end?.title ?? "") + "\u{1F}" + (end?.acceptance ?? "")
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    init(graph: NetRunnerGoalGraph, budget: NetRunnerRunBudget = .init(), logURL: URL, clock: @escaping () -> Date = Date.init) throws {
        do { try graph.validate() } catch { throw RunError.invalidGraph }
        self.graph = graph
        self.budget = budget
        self.logURL = logURL
        self.clock = clock
        if FileManager.default.fileExists(atPath: logURL.path) {
            let text = try String(contentsOf: logURL, encoding: .utf8)
            let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970
            for (i, line) in text.split(separator: "\n").enumerated() {
                guard let e = try? d.decode(NetRunnerRunEvent.self, from: Data(line.utf8)), e.seq == i + 1 else { throw RunError.logCorrupt }
                events.append(e)
            }
            // The log names cards by id: a plan rebuilt with fresh ids cannot replay it.
            if let first = events.first, first.kind == .started,
               first.node != graph.nodes.first(where: { $0.kind == .start })?.id { throw RunError.graphMismatch }
            if let first = events.first, first.kind == .started, first.note != Self.endHash(graph) + "|" + graph.id.uuidString {
                // Same log, different graph or changed end condition: never silently continue.
                guard first.note?.hasSuffix(graph.id.uuidString) == true else { throw RunError.graphMismatch }
                if events.last?.status != .endConditionChanged {
                    try append(.init(seq: 0, at: clock(), kind: .finished, status: .endConditionChanged, note: "approved end condition changed"))
                }
            }
        }
        if events.isEmpty {
            let start = graph.nodes.first { $0.kind == .start }!.id
            try append(.init(seq: 0, at: clock(), kind: .started, node: start, note: Self.endHash(graph) + "|" + graph.id.uuidString))
        }
    }

    deinit { releaseLock() }

    // MARK: Durable log

    /// Writes the event to disk first; only a durable event changes state.
    private func append(_ event: NetRunnerRunEvent) throws {
        var e = event
        e.seq = events.count + 1
        e.at = Date(timeIntervalSince1970: (e.at.timeIntervalSince1970 * 1000).rounded() / 1000)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .millisecondsSince1970; enc.outputFormatting = .sortedKeys
        do {
            var line = try enc.encode(e)
            line.append(0x0A)
            if FileManager.default.fileExists(atPath: logURL.path) {
                let h = try FileHandle(forWritingTo: logURL)
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: line)
                try h.synchronize()
            } else {
                try line.write(to: logURL, options: NRDataProtection.writeOptions(.appendable))
            }
        } catch {
            journalFailed = true
            throw RunError.journalWrite
        }
        events.append(e)
    }

    // MARK: Exclusive runner

    private func acquireLock() throws {
        guard lockFD < 0 else { return }
        let fd = open(logURL.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw RunError.journalWrite }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw RunError.busy }
        lockFD = fd
    }

    private func releaseLock() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }

    private func exclusively<T>(_ body: () throws -> T) throws -> T {
        if lockFD >= 0 { return try body() }
        try acquireLock()
        defer { releaseLock() }
        return try body()
    }

    /// Follow plan edits between steps. The end condition must not change.
    func update(graph newGraph: NetRunnerGoalGraph) throws {
        guard newGraph.id == graph.id else { throw RunError.graphMismatch }
        do { try newGraph.validate() } catch { throw RunError.invalidGraph }
        let changedEnd = Self.endHash(newGraph) != Self.endHash(graph)
        graph = newGraph
        if changedEnd, state.status == .running || state.status == .reconcileRequired {
            try exclusively {
                try append(.init(seq: 0, at: clock(), kind: .finished, status: .endConditionChanged, note: "approved end condition changed"))
            }
        }
    }

    // MARK: State

    private func isFeedback(_ edgeID: UUID?) -> Bool {
        guard let c = graph.edges.first(where: { $0.id == edgeID })?.condition else { return false }
        return c == .failure || c == .reassess
    }

    var state: NetRunnerRunState {
        var s = NetRunnerRunState()
        for e in events {
            switch e.kind {
            case .started:
                s.current = e.node; s.endHash = e.note
            case .attemptStarted, .endCheck:
                s.pendingAttempt = e.node
                s.pendingDispatched = false; s.pendingSends = 0
                s.unadvanced = nil
                if let n = e.node {
                    s.visits[n, default: 0] += 1
                    s.totalVisits += 1
                    s.route.append(n)
                }
            case .expertPlan:
                break // a proposal changes neither traversal nor execution state
            case .dispatched:
                if e.node != nil, e.node == s.pendingAttempt { s.pendingDispatched = true; s.pendingSends += 1 }
            case .attemptFinished:
                s.pendingAttempt = nil; s.pendingDispatched = false; s.pendingSends = 0
                s.lastResult = e.result; s.unadvanced = e.node
            case .edge:
                s.unadvanced = nil
                if let id = e.edge {
                    s.traversed.append(id)
                    if isFeedback(id) { s.loops += 1 }
                    if let to = graph.edges.first(where: { $0.id == id })?.to { s.current = to }
                }
            case .finished:
                s.status = e.status ?? .blocked; s.pendingAttempt = nil; s.unadvanced = nil
                s.pendingDispatched = false; s.pendingSends = 0
            }
        }
        if s.pendingAttempt != nil && s.status == .running { s.status = .reconcileRequired }
        if journalFailed { s.status = .journalFailed }
        return s
    }

    /// Per-card status for the Board and Map, derived only from the event log.
    var cards: [UUID: NetRunnerCardState] {
        var out: [UUID: NetRunnerCardState] = [:]
        for e in events {
            guard let n = e.node else { continue }
            switch e.kind {
            case .attemptStarted, .endCheck:
                out[n, default: .init()].visits += 1
                out[n]!.status = .running
                out[n]!.evidence = ""
            case .attemptFinished:
                out[n, default: .init()].status = e.result?.outcome == .success ? .passed : .failed
                out[n]!.evidence = e.result?.evidence ?? ""
            case .finished:
                if e.status == .accepted { out[n, default: .init()].status = .accepted }
                else if e.status != nil, out[n]?.status != .failed { out[n, default: .init()].status = .blocked }
            case .started, .edge, .dispatched, .expertPlan:
                break
            }
        }
        return out
    }

    // MARK: Traversal

    private func nextEdge(from node: UUID, outcome: NetRunnerNodeOutcome, kind: NetRunnerGraphKind) -> NetRunnerGraphEdge? {
        let out = graph.edges.filter { $0.from == node }
        let order: [NetRunnerGraphCondition]
        switch (kind, outcome) {
        case (.end, .failure): order = [.reassess, .failure]
        case (_, .success): order = [.success, .advance, .dependency]
        case (_, .failure): order = [.failure, .reassess]
        }
        for c in order { if let e = out.first(where: { $0.condition == c }) { return e } }
        return nil
    }

    private func advance(from node: UUID, result: NetRunnerNodeResult) throws {
        guard let kind = graph.nodes.first(where: { $0.id == node })?.kind else {
            try append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .blocked, note: "card removed from the plan"))
            return
        }
        if kind == .end && result.outcome == .success {
            try append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .accepted, note: "end condition met"))
            return
        }
        guard let edge = nextEdge(from: node, outcome: result.outcome, kind: kind) else {
            try append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .blocked, note: "no \(result.outcome.rawValue) route from \(node)"))
            return
        }
        if isFeedback(edge.id), state.loops >= budget.maxLoops {
            try append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .budgetExhausted,
                             note: "loops \(state.loops)/\(budget.maxLoops)"))
            return
        }
        try append(.init(seq: 0, at: clock(), kind: .edge, node: node, edge: edge.id))
    }

    /// A crash after an outcome was saved but before its edge: take the edge now, never re-run.
    private func settleUnadvanced() throws {
        let s = state
        guard s.status == .running, let node = s.unadvanced, let result = s.lastResult else { return }
        try advance(from: node, result: result)
    }

    /// Record the real outcome of the attempt awaiting a result (owner verdict, or a result
    /// lost to a crash or disconnect), then follow the matching link.
    func reconcile(_ result: NetRunnerNodeResult) throws {
        try exclusively {
            guard let pending = state.pendingAttempt else { return }
            try append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: pending, result: result, note: "reconciled"))
            try advance(from: pending, result: result)
        }
    }

    /// Records, before the request is sent, that the pending attempt is leaving this device.
    /// If the write fails nothing may be sent. After a crash this separates "started, never
    /// sent" (safe to send) from "sent, outcome unknown" (reconcile, or an explicit resend).
    func markDispatched(note: String? = nil) throws {
        try exclusively {
            guard let pending = state.pendingAttempt else { throw RunError.busy }
            try append(.init(seq: 0, at: clock(), kind: .dispatched, node: pending, note: note))
        }
    }

    // Exact whole-graph snapshot used for review binding. The protected end-condition
    // hash retains its original semantics in traversal; authorization is stricter.
    static func reviewGraphJSON(_ graph: NetRunnerGoalGraph) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(graph)
        guard data.count <= 65_536 else { throw StellaWorkspaceError.blocked }
        return String(decoding: data, as: UTF8.self)
    }
    func reviewBinding(sessionID: UUID, macID: String, workspace: String, operations: [String],
                       grantID: String, policyRevision: Int, objective: String) throws -> StellaCardReviewBinding {
        guard !journalFailed, !state.pendingDispatched, let node = state.pendingAttempt,
              let start = events.first, start.kind == .started,
              let attempt = events.last(where: { $0.kind == .attemptStarted || $0.kind == .endCheck }), attempt.node == node,
              objective.utf8.count <= 24_576 else { throw StellaWorkspaceError.stale }
        return .init(graphID: graph.id, nodeID: node, runStartedAt: start.at, attemptSequence: attempt.seq,
                     graphJSON: try Self.reviewGraphJSON(graph), sessionID: sessionID, macID: macID,
                     workspace: workspace, operations: operations, grantID: grantID,
                     policyRevision: policyRevision, objective: objective)
    }
    func latestExpertReview() -> StellaCardReview? {
        guard let node = state.pendingAttempt, !state.pendingDispatched,
              let attempt = events.last(where: { $0.kind == .attemptStarted || $0.kind == .endCheck }),
              let proposal = events.last(where: { $0.kind == .expertPlan && $0.node == node && $0.seq > attempt.seq }),
              let note = proposal.note else { return nil }
        return try? StellaCardReview.decodeRecord(note)
    }
    private func validateReviewBinding(_ b: StellaCardReviewBinding) throws {
        let current = try reviewBinding(sessionID: b.sessionID, macID: b.macID, workspace: b.workspace,
                                        operations: b.operations, grantID: b.grantID, policyRevision: b.policyRevision, objective: b.objective)
        guard current == b else { throw StellaWorkspaceError.stale }
    }
    func recordExpertReview(_ proposal: StellaCardReview) throws {
        try exclusively {
            try validateReviewBinding(proposal.binding)
            try append(.init(seq: 0, at: clock(), kind: .expertPlan, node: proposal.binding.nodeID, note: try proposal.encoded()))
        }
    }
    // Only the trusted Board invokes this after displaying the complete proposal and
    // exact dispatch. Durable marker and approval binding share one journal event.
    func markReviewedDispatched(_ proposal: StellaCardReview, current: StellaCardReviewBinding) throws -> String {
        try exclusively {
            try validateReviewBinding(current)
            guard latestExpertReview() == proposal else { throw StellaWorkspaceError.stale }
            let prompt = try proposal.executionPrompt(current: current)
            try append(.init(seq: 0, at: clock(), kind: .dispatched, node: current.nodeID,
                             note: "owner-reviewed expert plan for attempt \(current.attemptSequence), grant \(current.grantID)"))
            return prompt
        }
    }

    /// Step mode (Board): durably starts the attempt at the current node and returns it.
    /// Nil when the run is not running, an attempt already awaits a result, or a budget stops it.
    @discardableResult
    func beginNextAttempt() throws -> NetRunnerGraphNode? {
        try exclusively { try startNext() }
    }

    private func startNext() throws -> NetRunnerGraphNode? {
        try settleUnadvanced()
        let s = state
        guard s.status == .running, s.pendingAttempt == nil else { return nil }
        guard let current = s.current, let node = graph.nodes.first(where: { $0.id == current }) else {
            try append(.init(seq: 0, at: clock(), kind: .finished, status: .blocked, note: "lost position"))
            return nil
        }
        if s.totalVisits >= budget.maxVisits {
            try append(.init(seq: 0, at: clock(), kind: .finished, node: current, status: .budgetExhausted,
                             note: "visits \(s.totalVisits)/\(budget.maxVisits)"))
            return nil
        }
        try append(.init(seq: 0, at: clock(), kind: node.kind == .end ? .endCheck : .attemptStarted, node: current))
        return node
    }

    /// Runs until accepted, blocked, out of budget, or an attempt needs reconciliation.
    /// `run` performs a start/middle node; `check` evaluates the frozen end condition.
    /// Throw NetRunnerKnownFailure for a known failure; any other error leaves the outcome unknown.
    @discardableResult
    func execute(idempotent: Set<UUID> = [],
                 run: (NetRunnerGraphNode) async throws -> NetRunnerNodeResult,
                 check: (NetRunnerGraphNode) async throws -> NetRunnerNodeResult) async -> NetRunnerRunStatus {
        do { try acquireLock() } catch { return .blocked }
        defer { releaseLock() }
        do {
            if let pending = state.pendingAttempt, state.status == .reconcileRequired {
                guard idempotent.contains(pending) else { return .reconcileRequired }
                try append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: pending,
                                 result: .init(outcome: .failure, evidence: "interrupted; idempotent re-entry"), note: "abandoned"))
                if let edge = graph.edges.first(where: { $0.to == pending }) {
                    try append(.init(seq: 0, at: clock(), kind: .edge, node: edge.from, edge: edge.id, note: "re-enter after interruption"))
                }
            }
            while state.status == .running {
                guard let node = try startNext() else { break }
                let result: NetRunnerNodeResult
                do {
                    result = node.kind == .end ? try await check(node) : try await run(node)
                } catch let known as NetRunnerKnownFailure {
                    result = .init(outcome: .failure, evidence: known.evidence)
                } catch {
                    // Outcome unknown: leave the attempt open for reconciliation.
                    return state.status
                }
                try append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: node.id, result: result))
                try advance(from: node.id, result: result)
            }
        } catch {
            return state.status
        }
        return state.status
    }
}

// MARK: - Card dispatch to an agent session (Claude Code)

/// The task text sent to an agent for one card, and the strict reading of its reply.
enum NetRunnerCardDispatch {
    static func prompt(graph: NetRunnerGoalGraph, node: NetRunnerGraphNode, visit: Int, priorFailure: String?) -> String {
        let end = graph.nodes.first { $0.kind == .end }
        var lines = ["NetRunner plan: \(graph.title)",
                     "Card: \(node.title) (\(node.kind == .end ? "end condition check" : node.role.rawValue))" + (visit > 1 ? ", attempt \(visit)" : "")]
        if !node.plan.isEmpty { lines.append("Plan:\n" + node.plan) }
        if !node.acceptance.isEmpty { lines.append("Done when:\n" + node.acceptance) }
        if let end, end.id != node.id, !end.acceptance.isEmpty { lines.append("Overall end condition (do not weaken):\n" + end.acceptance) }
        if let priorFailure, !priorFailure.isEmpty { lines.append("The previous attempt failed with:\n" + priorFailure) }
        if node.role == .evaluator || node.kind == .end {
            lines.append("You are the independent evaluator. Check the actual state with evidence; do not take earlier claims on trust.")
        }
        // Live 12-18: a card "record the free space on the Board" FAILED because Claude Code had no
        // Board tool, though NetRunner itself records the reply there. Say what is recorded and where.
        lines.append("NetRunner records your reply on the Board for you: the lines just before your RESULT line become this card's evidence, "
                     + "and the full reply stays in the session transcript. To report or record a value on the Board, state it in those lines.")
        lines.append("End your reply with exactly one final line: RESULT: PASS, or RESULT: FAIL followed by the reason.")
        return lines.joined(separator: "\n\n")
    }

    /// PASS/FAIL only from an explicit final RESULT line. Anything else returns nil, which
    /// leaves the card awaiting the owner's verdict; the reply is never guessed at.
    static func result(from reply: String) -> NetRunnerNodeResult? {
        let lines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let last = lines.last else { return nil }
        let marker = last.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
        guard marker.uppercased().hasPrefix("RESULT:") else { return nil }
        let verdict = marker.dropFirst(7).trimmingCharacters(in: .whitespaces)
        let summary = lines.dropLast().suffix(3).joined(separator: " ").prefix(240)
        // PASS may carry a reason after a separator ("PASS: df shows 9.6 GiB", "PASS - ...") but not
        // run into a word ("PASSWORD ..."): the character after PASS must not be a letter or digit.
        let upper = verdict.uppercased()
        let passBoundary = upper.dropFirst(4).first.map { !$0.isLetter && !$0.isNumber } ?? true
        if upper.hasPrefix("PASS"), passBoundary {
            return .init(outcome: .success, evidence: "claude: pass. " + summary)
        }
        if verdict.uppercased().hasPrefix("FAIL") {
            let reason = verdict.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: " :-—–."))
            return .init(outcome: .failure, evidence: "claude: fail. " + (reason.isEmpty ? String(summary) : reason))
        }
        return nil
    }
}

/// Automatic traversal under a build grant: what to do next. Pure, so it is tested without
/// the app. The runner only ever sends when this says `.send`; every other answer stops for
/// the owner with a plain reason, or begins the next attempt (no side effect).
enum NetRunnerAutoStep: Equatable {
    case send, beginNext, done
    case stop(String)

    static func next(status: NetRunnerRunStatus, hasPending: Bool, pendingSent: Bool, grantActive: Bool,
                     sends: Int, maxSends: Int, stopRequested: Bool) -> NetRunnerAutoStep {
        if stopRequested { return .stop("Automatic run stopped. Resume any time.") }
        switch status {
        case .accepted: return .done
        case .running, .reconcileRequired: break
        case .budgetExhausted: return .stop("Stopped: the run's step or loop budget is used up.")
        case .endConditionChanged: return .stop("Stopped: the end conditions changed. Review the plan and allow build again.")
        case .blocked: return .stop("Stopped: no path forward from this card.")
        case .journalFailed: return .stop("Stopped: the run log could not be saved.")
        }
        if !grantActive { return .stop("Build permission expired or was revoked. Renew it to continue.") }
        if hasPending && pendingSent {
            return .stop("This card was already sent and its result was lost. Check Multi-Terminal, then choose Passed or Failed, or Resend.")
        }
        if !hasPending { return status == .running ? .beginNext : .stop("Stopped: waiting for your decision.") }
        if sends >= maxSends { return .stop("Stopped: send limit reached.") }
        return .send
    }
}
