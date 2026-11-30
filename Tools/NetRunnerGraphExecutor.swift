import Foundation

// Bounded executable traversal of a NetRunnerGoalGraph (roadmap M5.06–M5.08, M6.05).
// - The approved end condition is frozen at start; a run refuses to continue if it changes.
// - Every attempt and edge is an append-only durable event (JSON lines).
// - Resume rebuilds position from events. An attempt with no recorded outcome is
//   `unknown`; the node is not re-run unless the caller declares it idempotent.
// - Finite: visit and loop budgets stop the run; agents cannot extend them.

enum NetRunnerNodeOutcome: String, Codable, Sendable { case success, failure }

struct NetRunnerNodeResult: Codable, Equatable, Sendable {
    var outcome: NetRunnerNodeOutcome
    var evidence: String
}

enum NetRunnerRunStatus: String, Codable, Sendable {
    case running, accepted, blocked, budgetExhausted, reconcileRequired, endConditionChanged
}

struct NetRunnerRunEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case started, attemptStarted, attemptFinished, edge, endCheck, finished }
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
    var maxLoops: Int = 4
}

/// Position derived purely from the event log; the UI's Board and Map render this.
struct NetRunnerRunState: Equatable, Sendable {
    var current: UUID?
    var visits: [UUID: Int] = [:]
    var totalVisits = 0
    var loops = 0
    var route: [UUID] = []
    var status: NetRunnerRunStatus = .running
    var pendingAttempt: UUID?
    var lastResult: NetRunnerNodeResult?
    var endHash: String?
}

enum NetRunnerCardStatus: String, Sendable { case waiting, running, passed, failed, accepted, blocked }

struct NetRunnerCardState: Equatable, Sendable {
    var status: NetRunnerCardStatus = .waiting
    var visits = 0
    var evidence = ""
}

final class NetRunnerGraphRun: @unchecked Sendable {
    let graph: NetRunnerGoalGraph
    let budget: NetRunnerRunBudget
    let logURL: URL
    private(set) var events: [NetRunnerRunEvent] = []
    private let clock: () -> Date

    enum RunError: Error, Equatable { case invalidGraph, logCorrupt, graphMismatch }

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
            if let first = events.first, first.kind == .started, first.note != Self.endHash(graph) + "|" + graph.id.uuidString {
                // Same log, different graph or changed end condition: never silently continue.
                if first.note?.hasSuffix(graph.id.uuidString) == true {
                    if events.last?.status != .endConditionChanged {
                        append(.init(seq: 0, at: clock(), kind: .finished, status: .endConditionChanged, note: "approved end condition changed"))
                    }
                } else { throw RunError.graphMismatch }
            }
        }
        if events.isEmpty {
            let start = graph.nodes.first { $0.kind == .start }!.id
            append(.init(seq: 0, at: clock(), kind: .started, node: start, note: Self.endHash(graph) + "|" + graph.id.uuidString))
        }
    }

    private func append(_ event: NetRunnerRunEvent) {
        var e = event
        e.seq = events.count + 1
        e.at = Date(timeIntervalSince1970: (e.at.timeIntervalSince1970 * 1000).rounded() / 1000)
        events.append(e)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .millisecondsSince1970; enc.outputFormatting = .sortedKeys
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(line); try? h.synchronize(); try? h.close()
        } else {
            try? line.write(to: logURL, options: .atomic)
        }
    }

    var state: NetRunnerRunState {
        var s = NetRunnerRunState()
        for e in events {
            switch e.kind {
            case .started:
                s.current = e.node; s.endHash = e.note
            case .attemptStarted, .endCheck:
                s.pendingAttempt = e.node
                if let n = e.node {
                    s.visits[n, default: 0] += 1
                    s.totalVisits += 1
                    if s.visits[n]! > 1 && graph.nodes.first(where: { $0.id == n })?.kind == .start { s.loops += 1 }
                    s.route.append(n)
                }
            case .attemptFinished:
                s.pendingAttempt = nil; s.lastResult = e.result
            case .edge:
                if let to = graph.edges.first(where: { $0.id == e.edge })?.to { s.current = to }
            case .finished:
                s.status = e.status ?? .blocked; s.pendingAttempt = nil
            }
        }
        if s.pendingAttempt != nil && s.status == .running { s.status = .reconcileRequired }
        return s
    }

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

    /// Record the real outcome of an attempt whose result was lost (crash/disconnect).
    func reconcile(_ result: NetRunnerNodeResult) {
        guard let pending = state.pendingAttempt else { return }
        append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: pending, result: result, note: "reconciled"))
        advance(from: pending, result: result)
    }

    private func advance(from node: UUID, result: NetRunnerNodeResult) {
        let kind = graph.nodes.first { $0.id == node }!.kind
        if kind == .end && result.outcome == .success {
            append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .accepted, note: "end condition met"))
            return
        }
        guard let edge = nextEdge(from: node, outcome: result.outcome, kind: kind) else {
            append(.init(seq: 0, at: clock(), kind: .finished, node: node, status: .blocked, note: "no \(result.outcome.rawValue) route from \(node)"))
            return
        }
        append(.init(seq: 0, at: clock(), kind: .edge, node: node, edge: edge.id))
    }

    /// Step mode (Board): durably starts the attempt at the current node and returns it.
    /// Its result is then recorded with `reconcile(_:)`, so a result lost to a crash and an
    /// owner verdict take the same path. Nil when the run is not running or a budget stops it.
    @discardableResult
    func beginNextAttempt() -> NetRunnerGraphNode? {
        let s = state
        guard s.status == .running, s.pendingAttempt == nil else { return nil }
        guard let current = s.current, let node = graph.nodes.first(where: { $0.id == current }) else {
            append(.init(seq: 0, at: clock(), kind: .finished, status: .blocked, note: "lost position"))
            return nil
        }
        let wouldLoop = node.kind == .start && (s.visits[current] ?? 0) >= 1
        if s.totalVisits >= budget.maxVisits || (wouldLoop && s.loops >= budget.maxLoops) {
            append(.init(seq: 0, at: clock(), kind: .finished, node: current, status: .budgetExhausted,
                         note: "visits \(s.totalVisits)/\(budget.maxVisits), loops \(s.loops)/\(budget.maxLoops)"))
            return nil
        }
        append(.init(seq: 0, at: clock(), kind: node.kind == .end ? .endCheck : .attemptStarted, node: current))
        return node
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
            case .attemptFinished:
                out[n, default: .init()].status = e.result?.outcome == .success ? .passed : .failed
                out[n]!.evidence = e.result?.evidence ?? ""
            case .finished:
                if e.status == .accepted { out[n, default: .init()].status = .accepted }
                else if e.status != nil, out[n]?.status != .failed { out[n, default: .init()].status = .blocked }
            case .started, .edge:
                break
            }
        }
        return out
    }

    /// Runs until accepted, blocked, out of budget, or an attempt needs reconciliation.
    /// `run` performs a middle/start node; `check` evaluates the frozen end condition.
    @discardableResult
    func execute(idempotent: Set<UUID> = [],
                 run: (NetRunnerGraphNode) async throws -> NetRunnerNodeResult,
                 check: (NetRunnerGraphNode) async throws -> NetRunnerNodeResult) async -> NetRunnerRunStatus {
        if let pending = state.pendingAttempt, state.status == .reconcileRequired {
            guard idempotent.contains(pending) else { return .reconcileRequired }
            append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: pending,
                         result: .init(outcome: .failure, evidence: "interrupted; idempotent re-entry"), note: "abandoned"))
            if let edge = graph.edges.first(where: { $0.to == pending }) {
                append(.init(seq: 0, at: clock(), kind: .edge, node: edge.from, edge: edge.id, note: "re-enter after interruption"))
            }
        }
        while state.status == .running {
            guard let node = beginNextAttempt() else { break }
            let current = node.id
            if node.kind == .end {
                // endCheck counts as a visit for budget purposes
                let result: NetRunnerNodeResult
                do { result = try await check(node) } catch { result = .init(outcome: .failure, evidence: String(describing: error)) }
                append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: current, result: result))
                advance(from: current, result: result)
                continue
            }
            let result: NetRunnerNodeResult
            do { result = try await run(node) } catch { result = .init(outcome: .failure, evidence: String(describing: error)) }
            append(.init(seq: 0, at: clock(), kind: .attemptFinished, node: current, result: result))
            advance(from: current, result: result)
        }
        return state.status
    }
}
