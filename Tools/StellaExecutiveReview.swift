import Foundation

// A secretary's brief is not a command. A trusted host must supply scoped context
// and a read-only planning transport; model output never authorizes execution.
struct StellaExecutiveBrief: Codable, Equatable, Sendable {
    let id: UUID
    let intentKey: String
    let project: String
    let account: String
    let objective: String
    let context: String
    let constraints: [String]
    let acceptance: [String]
}
struct StellaExecutivePlan: Codable, Equatable, Sendable {
    enum Feasibility: String, Codable, Sendable { case feasible, blocked, impossible, needsChanges, uncertain }
    let feasibility: Feasibility
    let rationale: String
    let steps: [String]
    let prerequisites: [String]
    let risks: [String]
    let conflicts: [String]
    let verification: [String]
    let evidence: [String]
    let task: StellaDelegatedTask?
}
protocol StellaReadOnlyPlanner: Sendable {
    var connection: StellaConnection { get }
    // Host enforces read-only mode at the executor, not just in its prompt.
    func propose(brief: StellaExecutiveBrief, feedback: [String]) async throws -> StellaExecutivePlan
}
enum StellaExecutiveState: String, Codable, Sendable {
    case requested, planning, review, blocked, authorizing, dispatched, unknown, withdrawn
}
struct StellaExecutiveReviewRecord: Codable, Equatable, Sendable, Identifiable {
    var id: UUID { brief.id }
    let brief: StellaExecutiveBrief
    let planner: StellaConnection
    var revision = 0
    var policyRevision = 0
    var feedback: [String] = []
    var history: [StellaExecutivePlan] = []
    var state: StellaExecutiveState = .requested
    var operationID: UUID?
    var diagnostic: String?
    var plan: StellaExecutivePlan? { history.last }
}
enum StellaExecutiveError: Error, Equatable { case invalid, scope, stale, blocked, duplicate, storage, capacity }

actor StellaExecutiveReview {
    private let ledger: StellaAuthorityLedger
    private let streams: StellaDelegatedStreams
    private let url: URL
    private var records: [StellaExecutiveReviewRecord]
    private var storageFailed = false
    private let maxRecords = 128
    private let maxRevisions = 12
    init(ledger: StellaAuthorityLedger, streams: StellaDelegatedStreams, url: URL) throws {
        self.ledger = ledger; self.streams = streams; self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            do { records = try JSONDecoder().decode([StellaExecutiveReviewRecord].self, from: Data(contentsOf: url)) }
            catch { throw StellaExecutiveError.storage }
            guard records.count <= 128 else { throw StellaExecutiveError.storage }
            for i in records.indices {
                if records[i].state == .planning { records[i].state = .requested; records[i].diagnostic = "Planning interrupted; request a new plan explicitly." }
                if records[i].state == .authorizing { records[i].state = .unknown; records[i].diagnostic = "Approval interrupted; reconcile the authority ledger before any new execution." }
            }
            try Self.persist(records, to: url)
        } else { records = [] }
    }
    private static func persist(_ records: [StellaExecutiveReviewRecord], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(records)
        guard bytes.count <= 32 * 1024 * 1024 else { throw StellaExecutiveError.capacity }
        #if os(iOS)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: url, options: .atomic)
        #endif
    }
    private func commit(_ next: [StellaExecutiveReviewRecord]) throws {
        guard !storageFailed else { throw StellaExecutiveError.storage }
        do { try Self.persist(next, to: url); records = next }
        catch { storageFailed = true; throw error }
    }
    private func update(_ i: Int, _ edit: (inout StellaExecutiveReviewRecord) -> Void) throws {
        var next = records; edit(&next[i]); try commit(next)
    }
    private func index(_ id: UUID) throws -> Int {
        guard let i = records.firstIndex(where: { $0.id == id }) else { throw StellaExecutiveError.invalid }; return i
    }
    private func nonempty(_ s: String, limit: Int) -> Bool { !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.utf8.count <= limit }
    private func valid(_ values: [String], max: Int = 24, size: Int = 2048) -> Bool { values.count <= max && values.allSatisfy { nonempty($0, limit: size) } }
    func list(project: String, account: String) -> [StellaExecutiveReviewRecord] { records.filter { $0.brief.project == project && $0.brief.account == account } }
    func submit(_ brief: StellaExecutiveBrief, planner: StellaConnection) throws -> StellaExecutiveReviewRecord {
        guard planner.project == brief.project, planner.account == brief.account else { throw StellaExecutiveError.scope }
        guard [brief.intentKey, brief.project, brief.account, planner.id, planner.endpoint].allSatisfy({ nonempty($0, limit: 512) }), nonempty(brief.objective, limit: 8192), brief.context.utf8.count <= 16384, valid(brief.constraints), !brief.acceptance.isEmpty, valid(brief.acceptance) else { throw StellaExecutiveError.invalid }
        if let existing = records.first(where: { $0.id == brief.id || ($0.brief.project == brief.project && $0.brief.intentKey == brief.intentKey) }) {
            guard existing.brief == brief, existing.planner == planner else { throw StellaExecutiveError.duplicate }; return existing
        }
        guard records.count < maxRecords else { throw StellaExecutiveError.capacity }
        let row = StellaExecutiveReviewRecord(brief: brief, planner: planner)
        try commit(records + [row]); return row
    }
    // A plan is returned to the owner, not automatically executed. Feedback requests
    // a new expert plan; no implicit permission is carried across revisions.
    func requestPlan(_ id: UUID, using planner: any StellaReadOnlyPlanner, ownerFeedback: String? = nil) async throws -> StellaExecutiveReviewRecord {
        let i = try index(id), row = records[i]
        guard row.planner == planner.connection else { throw StellaExecutiveError.scope }
        guard [.requested, .review, .blocked].contains(row.state), row.history.count < maxRevisions else { throw StellaExecutiveError.blocked }
        if row.state != .requested && ownerFeedback == nil { throw StellaExecutiveError.invalid }
        if let ownerFeedback, !nonempty(ownerFeedback, limit: 4096) { throw StellaExecutiveError.invalid }
        let feedback = row.feedback + (ownerFeedback.map { [$0] } ?? [])
        try update(i) { $0.state = .planning; $0.feedback = feedback; $0.diagnostic = nil }
        do {
            let policy = await ledger.policyHistory().last?.revision ?? 0
            let plan = try await planner.propose(brief: row.brief, feedback: feedback)
            try Task.checkCancellation()
            guard nonempty(plan.rationale, limit: 8192), valid(plan.steps), valid(plan.prerequisites), valid(plan.risks), valid(plan.conflicts), valid(plan.verification), valid(plan.evidence) else { throw StellaExecutiveError.invalid }
            if let task = plan.task {
                guard task.connection.project == row.brief.project, task.connection.account == row.brief.account else { throw StellaExecutiveError.scope }
                _ = try task.canonicalPayload()
            }
            let latestPolicy = await ledger.policyHistory().last?.revision ?? 0
            let j = try index(id)
            guard records[j].state == .planning else { throw StellaExecutiveError.stale }
            let ready = plan.feasibility == .feasible && plan.task != nil && !plan.steps.isEmpty && !plan.verification.isEmpty && plan.prerequisites.isEmpty && plan.conflicts.isEmpty && latestPolicy == policy
            try update(j) { $0.history.append(plan); $0.revision += 1; $0.policyRevision = policy; $0.state = ready ? .review : .blocked; if latestPolicy != policy { $0.diagnostic = "Policy changed during planning; request a revised plan." } }
            return records[j]
        } catch {
            if let j = try? index(id), records[j].state == .planning { try? update(j) { $0.state = .requested; $0.diagnostic = "Planning failed or was interrupted; nothing executed." } }
            throw error
        }
    }
    // This entry point belongs to trusted owner UI only. Never register it as a tool.
    // It receives the exact record displayed and an authenticated execution adapter.
    func approveAndDispatchFromOwner(_ displayed: StellaExecutiveReviewRecord, transport: any StellaTaskTransport) async throws -> UUID {
        let i = try index(displayed.id), row = records[i]
        guard row == displayed else { throw StellaExecutiveError.stale }
        guard row.state == .review, let plan = row.plan, let task = plan.task else { throw StellaExecutiveError.blocked }
        guard task.connection == transport.connection else { throw StellaExecutiveError.scope }
        try update(i) { $0.state = .authorizing }
        do {
            guard await ledger.policyHistory().last?.revision == row.policyRevision else { throw StellaExecutiveError.stale }
            let action = StellaAction(intentID: row.id, intentKey: row.brief.intentKey, project: row.brief.project, account: row.brief.account, operation: task.capability, destination: task.connection.endpoint, payload: try task.canonicalPayload())
            let authority = try await ledger.propose(action)
            let j = try index(row.id); try update(j) { $0.operationID = authority.id }
            guard await ledger.policyHistory().last?.revision == row.policyRevision else { throw StellaExecutiveError.stale }
            let token = try await ledger.approveFromOwner(authority.id, revision: authority.revision, displayedAction: action)
            let operation = try await streams.start(record: authority, token: token, task: task, transport: transport)
            let k = try index(row.id); try update(k) { $0.state = .dispatched; $0.operationID = operation }
            return operation
        } catch {
            if let j = try? index(row.id) { try? update(j) { $0.state = .unknown; $0.diagnostic = "Dispatch not confirmed; inspect authority and stream records. No automatic retry." } }
            throw error
        }
    }
}

// Stable identity instructions are short enough for a small local model. No model
// is trusted to enforce permissions; the host validates the exact reviewed plan.
enum StellaExecutiveIdentity {
    static let instructions = "You are Stella, a lightweight executive secretary and continuity interface, not an autonomous agent. Preserve project/account context, decisions, commitments and verified state. Surface contradictions, duplicates, blockers, uncertainty and infeasibility; do not agree just to please. For complex work, ask a qualified external planner for a read-only plan with prerequisites, risks, alternatives and verification; return it for owner discussion and explicit approval. Do not execute or claim completion before authorization and independent evidence. Keep responses concise; delegate intensive reasoning."
    static func plannerPrompt(objective: String) -> String {
        "READ-ONLY PLANNING ONLY. Do not edit files, run consequential commands, submit, deploy, or execute the task. Investigate within authorized read-only scope. Return: feasibility (feasible/blocked/impossible/needs changes/uncertain), current evidence, proposed steps, alternatives, prerequisites, conflicts, risks, and independent acceptance checks. Explain what cannot be done and what must change. Return the plan to the owner for discussion; execution requires separate approval.\n\nOwner objective:\n" + objective
    }
}
