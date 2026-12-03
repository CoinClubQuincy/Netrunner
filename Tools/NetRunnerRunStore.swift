import Foundation
import SwiftUI

// Live runs for the Board and Map (roadmap M6.03–M6.05). One durable event log per
// plan in Application Support; the screens render `NetRunnerGraphRun.cards`, never a
// separate copy of the state. Owner verdicts are local and take no external action.

enum DispatchOutcome: Equatable { case advanced, needsOwner, notSent }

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

    /// Run for a plan id alone (Multi-Terminal panes know only a session's projectID). Uses the
    /// loaded run, else the saved plan from graphs.json; nil if the plan or its run log is gone.
    func run(forPlanID id: UUID) -> NetRunnerGraphRun? {
        if let r = runs[id] { return r }
        guard let url = try? NRWorkspaceModel.storeURL(), let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024,
              let graph = (try? JSONDecoder().decode([NetRunnerGoalGraph].self, from: data))?.first(where: { $0.id == id })
        else { return nil }
        return run(for: graph)
    }

    // MARK: Run reports for Stella (C3)

    private var reports: NetRunnerRunReports { .shared }
    private func reportLog(_ graph: NetRunnerGoalGraph) {
        if let r = run(for: graph) { reports.sync(graph: r.graph, run: r) }
    }
    private func reportOutcome(_ graph: NetRunnerGoalGraph, _ kind: NetRunnerRunReport.Kind, card: String? = nil, _ detail: String) {
        if let r = run(for: graph) { reports.outcome(graph: r.graph, run: r, kind: kind, card: card, detail: detail) }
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
        reports.runStarted(graph: r.graph, run: r)
        revision += 1
    }

    func next(_ graph: NetRunnerGoalGraph) {
        _ = try? run(for: graph)?.beginNextAttempt()
        reportLog(graph)
        revision += 1
    }

    /// Owner verdict for the card awaiting a result; the run advances along the plan's links.
    func verdict(_ graph: NetRunnerGoalGraph, passed: Bool) {
        guard let r = run(for: graph), let pending = r.state.pendingAttempt, !dispatching.contains(pending) else { return }
        try? r.reconcile(.init(outcome: passed ? .success : .failure, evidence: passed ? "owner: passed" : "owner: failed"))
        if r.state.status == .running { _ = try? r.beginNextAttempt() }
        reportLog(graph)
        revision += 1
    }

    // MARK: Claude Code dispatch

    /// Cards currently out with an agent.
    @Published private(set) var dispatching: Set<UUID> = []

    /// Executor work and evaluation use separate sessions, so Claude never grades its own work.
    private func session(for graph: NetRunnerGoalGraph, evaluator: Bool) throws -> NetRunnerAgentSession {
        let agents = NetRunnerAgentSessionStore.shared
        let key = "netrunner.run.session.\(graph.id.uuidString).\(evaluator ? "evaluator" : "executor")"
        if let id = UserDefaults.standard.string(forKey: key), let existing = agents.find(id) {
            agents.tag(existing.id, projectID: graph.id, role: evaluator ? .evaluator : .executor)
            return existing
        }
        let created = try agents.create(title: graph.title + (evaluator ? " · evaluator" : ""), workdir: nil, projectID: graph.id,
                                        role: evaluator ? .evaluator : .executor)
        UserDefaults.standard.set(created.id.uuidString, forKey: key)
        return created
    }

    var macAvailable: Bool { NetRunnerAgentSessionStore.pairedMac() != nil }

    // MARK: Build grants (standing approval for routine Build/Evaluate on one plan)

    private static func grantBinding(_ graph: NetRunnerGoalGraph) -> String? {
        guard let json = try? NetRunnerGraphRun.reviewGraphJSON(graph) else { return nil }
        return AuthorityHash.hex(Data(json.utf8))
    }
    func activeGrant(for graph: NetRunnerGoalGraph) -> AuthorityGrant? {
        guard let graphHash = Self.grantBinding(graph) else { return nil }
        let now = Date()
        return (try? AuthorityRuntime.shared()?.store.all(AuthorityGrant.self))?
            .filter { $0.subject == graph.id.uuidString && $0.revokedAt == nil && $0.expiresAt > now
                      && $0.endHash == graphHash }
            .max { $0.approvedAt < $1.approvedAt }
    }

    /// Owner approves the exact scope shown; Face ID / app lock is required first.
    func grantBuild(_ graph: NetRunnerGoalGraph, workspace: String, operations: [String], hours: Double = 8) async -> Bool {
        let path = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !path.contains(".."), !operations.isEmpty else {
            notice[graph.id] = "Workspace must be an absolute path on the Mac and at least one command chosen."; return false
        }
        guard let authority = AuthorityRuntime.shared() else { notice[graph.id] = "Local Authority unavailable."; return false }
        guard let graphHash = Self.grantBinding(graph) else { notice[graph.id] = "Graph too large for exact review."; return false }
        let grant = AuthorityGrant(id: "grant-" + UUID().uuidString.lowercased(), subject: graph.id.uuidString, title: graph.title,
                                   workspace: path, modes: ["build", "evaluate"], operations: operations,
                                   endHash: graphHash, approvedBy: "owner", approvedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(hours * 3600), revokedAt: nil)
        do { try await StellaAppLock.requireUnlocked() } catch { return false }
        guard await StellaNativeConsent.ask(title: "Allow Claude Code to build?", detail: grant.scopeSummary
                + "\n\nThis grant is a workspace and command boundary, not permission to execute a card. Each build requires a returned specialist plan and separate exact owner approval. Any graph revision invalidates this grant. The Mac gateway must also list the workspace as build:.") else { return false }
        // Authorization is Face ID, not just a tap (spec: authorize with Face ID).
        guard await StellaAppLock.confirmWithBiometrics("Authorize Claude Code to build “\(graph.title)”.") else {
            notice[graph.id] = "Build not allowed: Face ID was not confirmed."; return false
        }
        do { try authority.store.put(grant, actor: "owner") } catch { notice[graph.id] = "Grant not saved: \(error)"; return false }
        notice[graph.id] = nil
        revision += 1
        return true
    }

    func revokeGrant(_ graph: NetRunnerGoalGraph) {
        guard let authority = AuthorityRuntime.shared() else { return }
        for var g in (try? authority.store.all(AuthorityGrant.self)) ?? [] where g.subject == graph.id.uuidString && g.revokedAt == nil {
            g.revokedAt = Date()
            try? authority.store.put(g, actor: "owner")
        }
        revision += 1
    }

    /// Sends the card awaiting a result to Claude Code on the paired Mac. An explicit
    /// RESULT: PASS/FAIL line records the verdict and advances; anything else (no result line,
    /// connection lost, refused) leaves the card awaiting the owner. The attempt was durably
    /// started before sending, so a crash mid-send is an unknown outcome, never a silent re-send.
    /// A card already sent whose reply was lost (crash, disconnect) is not sent again unless the
    /// owner explicitly chooses Resend after checking the Mac session's transcript.
    @discardableResult
    func dispatchToClaude(_ graph: NetRunnerGoalGraph, resendUnknown: Bool = false, automatic: Bool = false) async -> DispatchOutcome {
        guard let r = run(for: graph), let pending = r.state.pendingAttempt,
              let node = r.graph.nodes.first(where: { $0.id == pending }), !dispatching.contains(pending) else { return .notSent }
        if r.state.pendingDispatched || resendUnknown {
            notice[graph.id] = "This attempt has an unresolved dispatch. Inspect independent evidence in Multi-Terminal and reconcile the outcome; a repeat requires a new reviewed attempt."
            if automatic { reportOutcome(graph, .needsOwner, card: node.title, "its earlier result was lost; independently reconcile before a new attempt.") }
            return .needsOwner
        }
        dispatching.insert(pending)
        defer { dispatching.remove(pending); revision += 1 }
        guard !NetRunnerNetworkPolicy.isolated else {
            notice[graph.id] = "Network isolation is on; the Mac session is an Extended environment. Nothing was sent."; return .notSent
        }
        guard macAvailable else {
            notice[graph.id] = "No paired Mac with a gateway token. Pair one in Settings."
            if automatic { reportOutcome(graph, .macUnreachable, card: node.title, "No paired Mac with a gateway token; nothing was sent.") }
            return .notSent
        }
        guard let authority = AuthorityRuntime.shared() else { notice[graph.id] = "Local Authority unavailable; nothing was sent."; return .notSent }
        do {
            if let block = try authority.gateway.checkLocal(capability: "plan.dispatch.claude-code", scope: graph.title + " / " + node.title, actor: "owner") {
                notice[graph.id] = "Blocked: " + block; return .notSent
            }
            try await StellaAppLock.requireUnlocked()
        } catch { notice[graph.id] = "Not sent: \(error)"; return .notSent }

        let card = r.cards[pending] ?? NetRunnerCardState()
        let priorFailure = r.events.last(where: { $0.kind == .attemptFinished && $0.result?.outcome == .failure })?.result?.evidence
        let prompt = NetRunnerCardDispatch.prompt(graph: r.graph, node: node, visit: card.visits, priorFailure: priorFailure)
        let evaluator = node.role == .evaluator || node.kind == .end
        let session: NetRunnerAgentSession
        do { session = try self.session(for: graph, evaluator: evaluator) }
        catch { notice[graph.id] = "Could not open a Claude Code session: \(error)"; return .notSent }

        // Mode: Build for execution cards, Evaluate for evaluation/end cards, when an active
        // grant covers it; otherwise read-only Plan with a full-text consent for this send.
        // Build only for execution cards; starting conditions, evaluation and end checks are read-only.
        let wantedMode = node.role == .executor && node.kind == .middle ? "build" : "evaluate"
        let payloadHash = AuthorityHash.hex(Data(prompt.utf8))
        var mode = "plan", workdir: String? = nil, operations: [String] = []
        var reviewedBuild: StellaCardReview?
        var approvedBinding: StellaCardReviewBinding?
        if let grant = activeGrant(for: graph),
           (try? authority.gateway.coveringGrant(subject: graph.id.uuidString, workspace: grant.workspace, mode: wantedMode,
                                                 operations: grant.operations, endHash: grant.endHash,
                                                 payloadHash: payloadHash, actor: "stella")) != nil {
            mode = wantedMode; workdir = grant.workspace; operations = grant.operations
            if mode == "build" {
                // The automatic traversal can reach a review boundary, never approve one.
                if automatic {
                    notice[graph.id] = "Build paused: request and review the expert's plan on the Board."
                    reportOutcome(graph, .needsOwner, card: node.title, "specialist plan and exact owner approval required")
                    return .needsOwner
                }
                do {
                    let ticket = try StellaAppLock.sessionTicket()
                    // Bind to the saved graph as well as the run snapshot. Re-check after every await.
                    func binding() throws -> StellaCardReviewBinding {
                        try StellaAppLock.validateTicket(ticket)
                        guard !NetRunnerNetworkPolicy.isolated,
                              let saved = try StellaWorkflowPlans.load().first(where: { $0.id == graph.id }), saved == r.graph,
                              self.activeGrant(for: saved) == grant,
                              NetRunnerAgentSessionStore.shared.sessions.contains(where: { $0.id == session.id && $0.macID == session.macID }),
                              NetRunnerAgentSessionStore.pairedMac(id: session.macID)?.binding.macID == session.macID else { throw StellaWorkspaceError.stale }
                        if try authority.gateway.checkLocal(capability: "plan.dispatch.claude-code", scope: graph.title + " / " + node.title, actor: "owner") != nil { throw StellaWorkspaceError.blocked }
                        return try r.reviewBinding(sessionID: session.id, macID: session.macID, workspace: grant.workspace,
                                                   operations: grant.operations, grantID: grant.id,
                                                   policyRevision: authority.store.policyRevision, objective: prompt)
                    }
                    let before = try binding()
                    if let proposal = r.latestExpertReview(), proposal.binding == before {
                        guard proposal.executable else {
                            notice[graph.id] = "Specialist reports \(proposal.plan.feasibility.rawValue). Ask Stella for the workspace review, discuss and revise the card before trying again."
                            return .needsOwner
                        }
                        let exact = try proposal.executionPrompt(current: before)
                        guard await StellaNativeConsent.ask(title: "Approve this exact reviewed build?", detail:
                            "Mac: \(session.macName) [\(session.macID)]\nSession: \(session.id)\nWorkspace: \(grant.workspace)\nCommands: \(grant.operations.joined(separator: ", "))\n\n\(exact)") else {
                            notice[graph.id] = "Build not approved. Discuss or revise the proposal in Stella."; return .needsOwner
                        }
                        guard try binding() == before else { throw StellaWorkspaceError.stale }
                        guard try authority.gateway.coveringGrant(subject: graph.id.uuidString, workspace: grant.workspace, mode: "build",
                            operations: grant.operations, endHash: grant.endHash, payloadHash: AuthorityHash.hex(Data(exact.utf8)), actor: "stella") != nil else { throw StellaWorkspaceError.blocked }
                        reviewedBuild = proposal; approvedBinding = before
                    } else {
                        let planning = StellaCardReview.planningPrompt(before)
                        guard await StellaNativeConsent.ask(title: "Request specialist plan (read-only)?", detail:
                            "Mac: \(session.macName) [\(session.macID)]\nSession: \(session.id)\n\n\(planning)") else {
                            notice[graph.id] = "Planning request cancelled."; return .needsOwner
                        }
                        guard try binding() == before else { throw StellaWorkspaceError.stale }
                        let answer = try await NetRunnerAgentSessionStore.shared.send(session.id, prompt: planning, mode: "plan", workdir: grant.workspace)
                        guard try binding() == before else { throw StellaWorkspaceError.stale }
                        let proposal = StellaCardReview(binding: before, plan: try StellaCardExpertPlan.decode(answer))
                        try r.recordExpertReview(proposal)
                        notice[graph.id] = proposal.executable ? "Specialist proposal ready. Discuss it with Stella or read the full transcript; then review the exact build on the Board." : "Specialist reports \(proposal.plan.feasibility.rawValue). Discuss blockers with Stella; revise the card before execution."
                        reportOutcome(graph, .needsOwner, card: node.title, notice[graph.id] ?? "Expert proposal returned.")
                        return .needsOwner
                    }
                } catch {
                    notice[graph.id] = "No build dispatched: specialist review unavailable or stale (\(error))."
                    return .needsOwner
                }
            }
        } else if wantedMode == "build" {
            notice[graph.id] = "Build requires a current exact-graph workspace grant and specialist review. Read-only planning cannot pass a build card."
            return .needsOwner
        } else if automatic {
            notice[graph.id] = "This card is not covered by the build permission (\(wantedMode)). Nothing was sent; send it yourself or renew the permission."
            reportOutcome(graph, .needsOwner, card: node.title, "the build permission does not cover this card (\(wantedMode)); approve the send on the Board or renew the permission.")
            return .needsOwner
        } else {
            // Full payload review; approval bound to this exact text by its hash in the audit log.
            guard await StellaNativeConsent.ask(title: "Send this card to Claude Code on \(session.macName)?",
                                                detail: "Leaves this phone (Extended). Read-only plan mode (no build grant).\nSession: \(session.title)\nSHA-256 \(payloadHash.prefix(12))\n\n\(prompt)") else {
                notice[graph.id] = "Not sent."; return .notSent
            }
            _ = try? authority.store.appendAudit(actor: "owner", subject: "dispatch:" + graph.id.uuidString, decision: "approved-plan", detail: payloadHash)
        }
        // Durable "sent" marker before anything leaves the phone; no marker, no send.
        let executionPrompt: String
        do {
            guard !r.state.pendingDispatched, r.state.pendingAttempt == pending else { throw StellaWorkspaceError.stale }
            if mode == "build" {
                guard let proposal = reviewedBuild, let binding = approvedBinding else { throw StellaWorkspaceError.blocked }
                executionPrompt = try r.markReviewedDispatched(proposal, current: binding)
            } else {
                executionPrompt = prompt
                try r.markDispatched(note: "\(mode) \(payloadHash.prefix(12))")
            }
        } catch { notice[graph.id] = "Run review or journal changed; nothing was sent."; return .notSent }
        notice[graph.id] = "Dispatch recorded for \(session.title) (\(mode)); waiting for the executor response."
        do {
            let reply = try await NetRunnerAgentSessionStore.shared.send(session.id, prompt: executionPrompt, mode: mode,
                                                                          workdir: workdir, operations: operations)
            // Still the same attempt? The owner may have decided while Claude worked.
            guard r.state.pendingAttempt == pending else { notice[graph.id] = "Claude replied after the card was decided; reply kept in the transcript."; return .needsOwner }
            if let result = NetRunnerCardDispatch.result(from: reply) {
                try r.reconcile(result)
                notice[graph.id] = nil
                if r.state.status == .running { _ = try r.beginNextAttempt() }
                reportLog(graph)
                return .advanced
            } else {
                notice[graph.id] = "Claude's reply did not end with RESULT: PASS or FAIL. Read the transcript and decide with Passed or Failed."
                reportOutcome(graph, .needsOwner, card: node.title, "Claude's reply did not end with RESULT: PASS or FAIL; read the transcript and choose Passed or Failed.")
                return .needsOwner
            }
        } catch {
            notice[graph.id] = "Outcome unknown (\(error)). Check the transcript, then decide with Passed or Failed."
            // A reconcile/begin write may have landed before the error: report the log first.
            reportLog(graph)
            if r.state.pendingAttempt == pending {
                let kind: NetRunnerRunReport.Kind
                if let d = error as? StellaDeviceError {
                    kind = d == .cancelled ? .stopped : (d == .unavailable || d == .timeout) ? .macUnreachable : .needsOwner
                } else {
                    kind = NetRunnerRunReportText.classify(error) ?? .needsOwner
                }
                switch kind {
                case .stopped:
                    reportOutcome(graph, .stopped, card: node.title, "You stopped the \(evaluator ? "Evaluation" : "Build") session; the card's result is unknown — check Multi-Terminal, then choose Passed, Failed or Resend.")
                case .macUnreachable:
                    reportOutcome(graph, .macUnreachable, card: node.title, "The card's result is unknown — check Multi-Terminal when the Mac is back, then choose Passed, Failed or Resend.")
                default:
                    reportOutcome(graph, .needsOwner, card: node.title, "the outcome is unknown; check the transcript, then choose Passed or Failed.")
                }
            }
            return .needsOwner
        }
    }

    // MARK: Automatic traversal (under a build grant)

    /// Plans currently running on their own.
    @Published private(set) var autoRunning: Set<UUID> = []
    private var autoStopRequested: Set<UUID> = []

    /// Runs the plan card by card under its build grant: start, build, evaluate, fix, done.
    /// Stops only when the owner is needed: no or expired grant, a card the grant does not
    /// cover, a lost or unreadable result, the phone locked, the run's budget, or Stop.
    /// Every send still goes through the same checks, sent-marker and audit as a manual Send.
    func runAutomatically(_ graph: NetRunnerGoalGraph) async {
        guard !autoRunning.contains(graph.id) else { return }
        guard activeGrant(for: graph) != nil else {
            notice[graph.id] = "Allow build first: an automatic run needs a build permission for this plan."; return
        }
        autoRunning.insert(graph.id)
        autoStopRequested.remove(graph.id)
        defer { autoRunning.remove(graph.id); autoStopRequested.remove(graph.id); revision += 1 }
        if let r = run(for: graph), r.state.status == .running || r.state.status == .reconcileRequired {
            // Continue the existing run.
        } else {
            start(graph)
        }
        var sends = 0
        while true {
            guard let r = run(for: graph) else { return }
            let st = r.state
            let step = NetRunnerAutoStep.next(status: st.status, hasPending: st.pendingAttempt != nil,
                                              pendingSent: st.pendingDispatched, grantActive: activeGrant(for: graph) != nil,
                                              sends: sends, maxSends: r.budget.maxVisits,
                                              stopRequested: autoStopRequested.contains(graph.id))
            switch step {
            case .done: notice[graph.id] = "Done: the end conditions passed."; reportLog(graph); return
            case .stop(let reason):
                notice[graph.id] = reason
                if autoStopRequested.contains(graph.id) {
                    reportOutcome(graph, .stopped, "Automatic run stopped at your request; resume it from the Board.")
                } else if st.status == .running || st.status == .reconcileRequired {
                    reportOutcome(graph, .needsOwner, reason)
                } else {
                    reportLog(graph)   // terminal state: the log's finished event says why
                }
                return
            case .beginNext:
                guard (try? r.beginNextAttempt()) != nil else { reportLog(graph); return }
                reportLog(graph)
                revision += 1
            case .send:
                let outcome = await dispatchToClaude(graph, automatic: true)
                sends += 1
                revision += 1
                guard outcome == .advanced else { return }   // the notice says what is needed
            }
        }
    }

    func stopAutomatic(_ graph: NetRunnerGoalGraph) { autoStopRequested.insert(graph.id) }
    @discardableResult func stopAllAutomatic() -> Int {
        let count = autoRunning.count
        autoStopRequested.formUnion(autoRunning)
        return count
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
