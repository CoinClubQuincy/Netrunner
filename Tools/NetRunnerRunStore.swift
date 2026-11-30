import Foundation
import SwiftUI

// Live runs for the Board and Map (roadmap M6.03–M6.05). One durable event log per
// plan in Application Support; the screens render `NetRunnerGraphRun.cards`, never a
// separate copy of the state. Owner verdicts are local and take no external action.

@MainActor
final class NetRunnerRunStore: ObservableObject {
    static let shared = NetRunnerRunStore()
    @Published private(set) var revision = 0
    private var runs: [UUID: NetRunnerGraphRun] = [:]

    private static func directory() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerRuns", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }
    private static func logURL(_ graphID: UUID) throws -> URL {
        try directory().appendingPathComponent(graphID.uuidString + ".jsonl")
    }

    /// The current run for this plan, loaded from disk; nil if never started.
    /// If the saved plan was edited so the log no longer fits it, the run is shown as blocked
    /// (changed end condition) or not at all (different plan), never silently continued.
    func run(for graph: NetRunnerGoalGraph) -> NetRunnerGraphRun? {
        if let r = runs[graph.id] {
            if r.graph != graph { try? r.update(graph: graph) }
            return r
        }
        guard let url = try? Self.logURL(graph.id), FileManager.default.fileExists(atPath: url.path),
              let r = try? NetRunnerGraphRun(graph: graph, logURL: url) else { return nil }
        runs[graph.id] = r
        return r
    }

    /// Last refusal (Local Authority or storage), shown on the Board.
    @Published private(set) var notice: [UUID: String] = [:]

    func start(_ graph: NetRunnerGoalGraph) {
        // Local Authority decides and audits every run start; unavailable store fails closed.
        guard let authority = AuthorityRuntime.shared() else {
            notice[graph.id] = "Local Authority unavailable; runs are blocked."; return
        }
        do {
            if let block = try authority.gateway.checkLocal(capability: "plan.run", scope: graph.title, actor: "owner") {
                notice[graph.id] = "Blocked: " + block; return
            }
        } catch { notice[graph.id] = "Local Authority check failed; run not started."; return }
        notice[graph.id] = nil
        archive(graph.id)
        guard let url = try? Self.logURL(graph.id), let r = try? NetRunnerGraphRun(graph: graph, logURL: url) else { return }
        runs[graph.id] = r
        _ = try? r.beginNextAttempt()
        revision += 1
    }

    func next(_ graph: NetRunnerGoalGraph) {
        _ = try? run(for: graph)?.beginNextAttempt()
        revision += 1
    }

    /// Owner verdict for the card awaiting a result; the run advances along the plan's links.
    func verdict(_ graph: NetRunnerGoalGraph, passed: Bool) {
        guard let r = run(for: graph), r.state.pendingAttempt != nil else { return }
        try? r.reconcile(.init(outcome: passed ? .success : .failure, evidence: passed ? "owner: passed" : "owner: failed"))
        if r.state.status == .running { _ = try? r.beginNextAttempt() }
        revision += 1
    }

    // MARK: Claude Code dispatch

    /// Cards currently out with an agent.
    @Published private(set) var dispatching: Set<UUID> = []

    /// Executor work and evaluation use separate sessions, so Claude never grades its own work.
    private func session(for graph: NetRunnerGoalGraph, evaluator: Bool) throws -> NetRunnerAgentSession {
        let agents = NetRunnerAgentSessionStore.shared
        let key = "netrunner.run.session.\(graph.id.uuidString).\(evaluator ? "evaluator" : "executor")"
        if let id = UserDefaults.standard.string(forKey: key), let existing = agents.find(id) { return existing }
        let created = try agents.create(title: graph.title + (evaluator ? " · evaluator" : ""), workdir: nil)
        UserDefaults.standard.set(created.id.uuidString, forKey: key)
        return created
    }

    var macAvailable: Bool { NetRunnerAgentSessionStore.pairedMac() != nil }

    /// Sends the card awaiting a result to Claude Code on the paired Mac. An explicit
    /// RESULT: PASS/FAIL line records the verdict and advances; anything else (no result line,
    /// connection lost, refused) leaves the card awaiting the owner. The attempt was durably
    /// started before sending, so a crash mid-send is an unknown outcome, never a silent re-send.
    func dispatchToClaude(_ graph: NetRunnerGoalGraph) async {
        guard let r = run(for: graph), let pending = r.state.pendingAttempt,
              let node = r.graph.nodes.first(where: { $0.id == pending }), !dispatching.contains(pending) else { return }
        guard !NetRunnerNetworkPolicy.isolated else {
            notice[graph.id] = "Network isolation is on; the Mac session is an Extended environment. Nothing was sent."; return
        }
        guard macAvailable else { notice[graph.id] = "No paired Mac with a gateway token. Pair one in Settings."; return }
        guard let authority = AuthorityRuntime.shared() else { notice[graph.id] = "Local Authority unavailable; nothing was sent."; return }
        do {
            if let block = try authority.gateway.checkLocal(capability: "plan.dispatch.claude-code", scope: graph.title + " / " + node.title, actor: "owner") {
                notice[graph.id] = "Blocked: " + block; return
            }
            try await StellaAppLock.requireUnlocked()
        } catch { notice[graph.id] = "Not sent: \(error)"; return }

        let card = r.cards[pending] ?? NetRunnerCardState()
        let priorFailure = r.events.last(where: { $0.kind == .attemptFinished && $0.result?.outcome == .failure })?.result?.evidence
        let prompt = NetRunnerCardDispatch.prompt(graph: r.graph, node: node, visit: card.visits, priorFailure: priorFailure)
        let evaluator = node.role == .evaluator || node.kind == .end
        let session: NetRunnerAgentSession
        do { session = try self.session(for: graph, evaluator: evaluator) }
        catch { notice[graph.id] = "Could not open a Claude Code session: \(error)"; return }
        guard await StellaNativeConsent.ask(title: "Send this card to Claude Code on \(session.macName)?",
                                            detail: "Leaves this phone (Extended). Read-only plan mode.\nSession: \(session.title)\n\n\(prompt.prefix(700))") else {
            notice[graph.id] = "Not sent."; return
        }
        dispatching.insert(pending)
        notice[graph.id] = "Sent to \(session.title). Live transcript in Multi-Terminal."
        defer { dispatching.remove(pending); revision += 1 }
        do {
            let reply = try await NetRunnerAgentSessionStore.shared.send(session.id, prompt: prompt)
            // Still the same attempt? The owner may have decided while Claude worked.
            guard r.state.pendingAttempt == pending else { notice[graph.id] = "Claude replied after the card was decided; reply kept in the transcript."; return }
            if let result = NetRunnerCardDispatch.result(from: reply) {
                try r.reconcile(result)
                notice[graph.id] = nil
                if r.state.status == .running { _ = try r.beginNextAttempt() }
            } else {
                notice[graph.id] = "Claude's reply did not end with RESULT: PASS or FAIL. Read the transcript and decide with Passed or Failed."
            }
        } catch {
            notice[graph.id] = "Outcome unknown (\(error)). Check the transcript, then decide with Passed or Failed."
        }
    }

    /// Keeps the old log next to the new one for the record.
    func archive(_ graphID: UUID) {
        runs[graphID] = nil
        guard let url = try? Self.logURL(graphID), FileManager.default.fileExists(atPath: url.path) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("\(stamp).jsonl"))
        revision += 1
    }
}

extension NetRunnerRunStatus {
    var title: String {
        switch self {
        case .running: return "Running"
        case .accepted: return "Accepted"
        case .blocked: return "Blocked"
        case .budgetExhausted: return "Out of budget"
        case .reconcileRequired: return "Awaiting result"
        case .endConditionChanged: return "End condition changed"
        case .journalFailed: return "Stopped: run log could not be saved"
        }
    }
}

extension NetRunnerCardStatus {
    var title: String {
        switch self {
        case .waiting: return "Waiting"
        case .running: return "Now"
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .accepted: return "Accepted"
        case .blocked: return "Blocked"
        }
    }
    /// The state string the Map already colors (running cyan, succeeded green, failed amber).
    var mapState: String? {
        switch self {
        case .waiting: return nil
        case .running: return "running"
        case .passed: return "succeeded"
        case .accepted: return "accepted"
        case .failed: return "failed"
        case .blocked: return "blocked"
        }
    }
}
