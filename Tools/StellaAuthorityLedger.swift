import Foundation

// Foundation-only core. The app must expose owner confirmation only through a
// trusted UI/voice boundary, never through a model or remote tool callback.
struct StellaAction: Codable, Equatable, Sendable {
    let intentID: UUID
    let intentKey: String     // owner/coordinator stable business objective, not tool-call ID
    let project: String
    let account: String       // stable authenticated principal, not display name
    let operation: String     // canonical effect, independent of tool/provider
    let destination: String   // canonical resource identity, resolved by adapter
    let payload: String       // exact canonical payload, no credentials
}

enum StellaAuthorityState: String, Codable, Sendable {
    case proposed, approved, executing, awaitingVerification, verified, unknown, failed, cancelled
}

struct StellaAuthorityRecord: Codable, Equatable, Sendable {
    let id: UUID
    var revision: Int
    var action: StellaAction
    var state: StellaAuthorityState
    var approval: UUID?
    var approvalExpiry: Date?
    var attemptID: UUID?
    var evidence: [StellaEvidence] = []
}

struct StellaEvidence: Codable, Equatable, Sendable {
    let source: String
    let account: String
    let externalID: String     // canonical provider/resource ID, identical across adapters
    let action: StellaAction  // independently resolved exact effect
    let observedAt: Date
    let outcome: Outcome
    enum Outcome: String, Codable, Sendable { case effectObserved, effectAbsent, ambiguous }
}

struct StellaFact: Codable, Equatable, Sendable {
    let project: String
    let account: String
    let subject: String
    let metric: String
    let scope: String      // e.g. production vs candidate, unique vs aggregate
    let asOf: String       // comparison only within the same effective period
    let value: String
    let source: String
    let observedAt: Date
}

struct StellaExternalObservation: Codable, Equatable, Sendable {
    let evidence: StellaEvidence
    let importedAt: Date
}

struct StellaUpdateCursor: Codable, Equatable, Sendable {
    let project: String
    let account: String
    let consumer: String
    var acknowledgedIDs: Set<String>
}

struct StellaPolicyRevision: Codable, Equatable, Sendable {
    let revision: Int
    let text: String
    let createdAt: Date
}

struct StellaPolicyProposal: Codable, Equatable, Sendable {
    let id: UUID
    let baseRevision: Int
    let text: String
}

enum StellaAuthorityError: Error, Equatable {
    case invalid, duplicate, scopeConflict, stale, notApproved, blocked, evidenceConflict, corrupt
}

actor StellaAuthorityLedger {
    private struct Snapshot: Codable {
        var records: [StellaAuthorityRecord] = []
        var facts: [StellaFact] = []
        var imported: [StellaExternalObservation] = []
        var cursors: [StellaUpdateCursor] = []
        var policies: [StellaPolicyRevision] = [.init(revision: 0, text: "Plan → Confirm → Execute → Verify", createdAt: Date(timeIntervalSince1970: 0))]
        var pendingPolicy: StellaPolicyProposal?
    }
    private let url: URL
    private var data: Snapshot
    private let ttl: TimeInterval = 300

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            do { data = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url)) }
            catch { throw StellaAuthorityError.corrupt }
            guard !data.policies.isEmpty else { throw StellaAuthorityError.corrupt }
            // On restart no in-memory approval or execution ownership survives.
            var recovered = data
            for i in recovered.records.indices {
                if recovered.records[i].state == .executing { recovered.records[i].state = .unknown }
                if recovered.records[i].state == .approved {
                    recovered.records[i].state = .proposed
                    recovered.records[i].approval = nil
                    recovered.records[i].approvalExpiry = nil
                }
            }
            try Self.persist(recovered, to: url)
            data = recovered
        } else { data = Snapshot() }
    }

    private static func persist(_ next: Snapshot, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(next)
        #if os(iOS)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: url, options: .atomic)
        #endif
    }
    private func commit(_ next: Snapshot) throws {
        try Self.persist(next, to: url)
        data = next
    }
    private func index(_ id: UUID) throws -> Int {
        guard let i = data.records.firstIndex(where: { $0.id == id }) else { throw StellaAuthorityError.invalid }
        return i
    }
    private func validate(_ a: StellaAction) throws {
        guard [a.intentKey, a.project, a.account, a.operation, a.destination, a.payload].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw StellaAuthorityError.invalid }
    }
    private func sameScope(_ a: StellaAction, _ b: StellaAction) -> Bool {
        a.project == b.project && a.account == b.account && a.operation == b.operation && a.destination == b.destination
    }
    func records() -> [StellaAuthorityRecord] { data.records }

    // A stable intent is allocated by the owner-facing coordinator, not independently by each agent.
    // Different connectors map equivalent effects to the same canonical operation/destination.
    func propose(_ action: StellaAction) throws -> StellaAuthorityRecord {
        try validate(action)
        if let existing = data.records.first(where: { $0.action.intentID == action.intentID || ($0.action.project == action.project && $0.action.intentKey == action.intentKey) }) {
            guard existing.action.intentKey == action.intentKey, sameScope(existing.action, action) else { throw StellaAuthorityError.scopeConflict }
            if existing.action == action && existing.state == .proposed { return existing }
            throw StellaAuthorityError.duplicate
        }
        if data.imported.contains(where: { observation in
            let prior = observation.evidence.action
            return observation.evidence.outcome == .effectObserved && prior.project == action.project &&
                (prior.intentKey == action.intentKey || (sameScope(prior, action) && prior.payload == action.payload))
        }) { throw StellaAuthorityError.duplicate }
        // New intent IDs cannot bypass an existing equivalent action. A repeat/retry needs
        // a distinct owner-authorized workflow; this initial core deliberately has no bypass.
        if data.records.contains(where: { sameScope($0.action, action) && $0.action.payload == action.payload && $0.state != .cancelled }) {
            throw StellaAuthorityError.duplicate
        }
        let row = StellaAuthorityRecord(id: UUID(), revision: 1, action: action, state: .proposed)
        var next = data; next.records.append(row); try commit(next); return row
    }
    func revise(_ id: UUID, expectedRevision: Int, action: StellaAction) throws -> StellaAuthorityRecord {
        let i = try index(id); let old = data.records[i]
        guard old.revision == expectedRevision else { throw StellaAuthorityError.stale }
        guard old.state == .proposed || old.state == .approved else { throw StellaAuthorityError.blocked }
        try validate(action)
        guard old.action.intentID == action.intentID, old.action.intentKey == action.intentKey, sameScope(old.action, action) else { throw StellaAuthorityError.scopeConflict }
        guard !data.records.contains(where: { $0.id != id && sameScope($0.action, action) && $0.action.payload == action.payload && $0.state != .cancelled }) else { throw StellaAuthorityError.duplicate }
        var next = data; next.records[i].action = action; next.records[i].revision += 1
        next.records[i].state = .proposed; next.records[i].approval = nil; next.records[i].approvalExpiry = nil
        try commit(next); return next.records[i]
    }
    // Must be called exclusively by the owner-controlled confirmation UI after presenting exact content.
    func approveFromOwner(_ id: UUID, revision: Int, displayedAction: StellaAction, now: Date = Date()) throws -> UUID {
        let i = try index(id); let row = data.records[i]
        guard row.revision == revision, row.action == displayedAction else { throw StellaAuthorityError.stale }
        guard row.state == .proposed else { throw StellaAuthorityError.blocked }
        let token = UUID(); var next = data; next.records[i].state = .approved
        next.records[i].approval = token; next.records[i].approvalExpiry = now.addingTimeInterval(ttl)
        try commit(next); return token
    }
    // Persist consumed authorization and attempt ID BEFORE any provider call.
    func begin(_ id: UUID, revision: Int, token: UUID, action: StellaAction, authenticatedAccount: String, now: Date = Date()) throws -> UUID {
        let i = try index(id); let row = data.records[i]
        guard row.action.account == authenticatedAccount else { throw StellaAuthorityError.scopeConflict }
        guard row.revision == revision, row.action == action else { throw StellaAuthorityError.stale }
        guard row.state == .approved, row.approval == token, let expiry = row.approvalExpiry, now < expiry else { throw StellaAuthorityError.notApproved }
        let attempt = UUID(); var next = data; next.records[i].approval = nil; next.records[i].approvalExpiry = nil
        next.records[i].attemptID = attempt; next.records[i].state = .executing
        try commit(next); return attempt
    }
    func handlerReturned(_ id: UUID, attempt: UUID) throws {
        let i = try index(id); guard data.records[i].attemptID == attempt, data.records[i].state == .executing else { throw StellaAuthorityError.stale }
        var next = data; next.records[i].state = .awaitingVerification; try commit(next)
    }
    func markUnknown(_ id: UUID, attempt: UUID) throws {
        let i = try index(id); guard data.records[i].attemptID == attempt, [.executing, .awaitingVerification].contains(data.records[i].state) else { throw StellaAuthorityError.stale }
        var next = data; next.records[i].state = .unknown; try commit(next)
    }
    // Adapter must independently resolve the exact intent/effect, not simply trust a model's claim.
    // Negative observations never authorize a retry. Contradictory evidence blocks completion.
    func reconcile(_ id: UUID, attempt: UUID, evidence: StellaEvidence) throws -> StellaAuthorityState {
        let i = try index(id); let row = data.records[i]
        guard row.attemptID == attempt, [.executing, .awaitingVerification, .unknown, .verified, .failed].contains(row.state) else { throw StellaAuthorityError.stale }
        guard evidence.account == row.action.account, evidence.action == row.action else { throw StellaAuthorityError.scopeConflict }
        guard !evidence.source.isEmpty, !evidence.externalID.isEmpty else { throw StellaAuthorityError.invalid }
        guard !data.records.contains(where: { $0.id != id && $0.evidence.contains(where: { $0.account == evidence.account && $0.externalID == evidence.externalID && $0.outcome == .effectObserved }) }) else { throw StellaAuthorityError.evidenceConflict }
        if row.evidence.contains(where: { $0.account == evidence.account && $0.externalID == evidence.externalID && $0.outcome == evidence.outcome }) { return row.state }
        var next = data; next.records[i].evidence.append(evidence)
        let outcomes = next.records[i].evidence.map(\.outcome)
        let state: StellaAuthorityState = outcomes.contains(.effectObserved) && outcomes.contains(.effectAbsent) ? .unknown : outcomes.contains(.effectObserved) ? .verified : .unknown
        next.records[i].state = state; try commit(next); return state
    }
    // Import from authenticated, read-only adapters even if another agent performed the action.
    // Canonical identity must be supplied by the adapter, not inferred from a model's summary.
    func importExternal(_ evidence: StellaEvidence) throws {
        try validate(evidence.action)
        guard evidence.account == evidence.action.account, !evidence.source.isEmpty, !evidence.externalID.isEmpty else { throw StellaAuthorityError.invalid }
        if let previous = data.imported.first(where: { $0.evidence.account == evidence.account && $0.evidence.externalID == evidence.externalID }) {
            guard previous.evidence.action == evidence.action && previous.evidence.outcome == evidence.outcome else { throw StellaAuthorityError.evidenceConflict }
            return
        }
        var next = data; next.imported.append(.init(evidence: evidence, importedAt: Date()))
        // Invalidate matching pending approvals discovered through another surface.
        if evidence.outcome == .effectObserved {
            for i in next.records.indices {
                let a = next.records[i].action
                guard a.project == evidence.action.project, a.intentKey == evidence.action.intentKey || (sameScope(a, evidence.action) && a.payload == evidence.action.payload) else { continue }
                if [.proposed, .approved].contains(next.records[i].state) {
                    next.records[i].state = .unknown; next.records[i].approval = nil; next.records[i].approvalExpiry = nil
                }
            }
        }
        try commit(next)
    }
    func newExternalUpdates(project: String, account: String, consumer: String) -> [StellaExternalObservation] {
        let seen = data.cursors.first(where: { $0.project == project && $0.account == account && $0.consumer == consumer })?.acknowledgedIDs ?? []
        return data.imported.filter { $0.evidence.action.project == project && $0.evidence.account == account && !seen.contains($0.evidence.externalID) }
    }
    // Advance only after the update was actually delivered; no time-based skips.
    func acknowledgeUpdates(project: String, account: String, consumer: String, ids: Set<String>) throws {
        let known = Set(data.imported.filter { $0.evidence.action.project == project && $0.evidence.account == account }.map { $0.evidence.externalID })
        guard ids.isSubset(of: known) else { throw StellaAuthorityError.scopeConflict }
        var next = data
        if let i = next.cursors.firstIndex(where: { $0.project == project && $0.account == account && $0.consumer == consumer }) {
            next.cursors[i].acknowledgedIDs.formUnion(ids)
        } else { next.cursors.append(.init(project: project, account: account, consumer: consumer, acknowledgedIDs: ids)) }
        try commit(next)
    }
    // Context is scoped by account and project. Contradictions are returned, not silently overwritten.
    func ingest(_ fact: StellaFact) throws -> [StellaFact] {
        var next = data
        if !next.facts.contains(fact) { next.facts.append(fact); try commit(next) }
        return data.facts.filter { $0.project == fact.project && $0.account == fact.account && $0.subject == fact.subject && $0.metric == fact.metric && $0.scope == fact.scope && $0.asOf == fact.asOf && $0.value != fact.value }
    }
    func facts(project: String, account: String) -> [StellaFact] { data.facts.filter { $0.project == project && $0.account == account } }
    func policyHistory() -> [StellaPolicyRevision] { data.policies }
    // Voice can draft preferences; it cannot change the mandatory code-level approval gate.
    func proposePolicy(_ text: String) throws -> StellaPolicyProposal {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StellaAuthorityError.invalid }
        let proposal = StellaPolicyProposal(id: UUID(), baseRevision: data.policies.last!.revision, text: text)
        var next = data; next.pendingPolicy = proposal; try commit(next); return proposal
    }
    func applyPolicyFromOwner(_ proposal: StellaPolicyProposal) throws -> StellaPolicyRevision {
        guard data.pendingPolicy == proposal, data.policies.last?.revision == proposal.baseRevision else { throw StellaAuthorityError.stale }
        // Preferences are advisory to the model; immutable authority guards above are not editable.
        let revision = StellaPolicyRevision(revision: proposal.baseRevision + 1, text: proposal.text, createdAt: Date())
        var next = data; next.policies.append(revision); next.pendingPolicy = nil
        for i in next.records.indices where next.records[i].state == .approved {
            next.records[i].state = .proposed; next.records[i].approval = nil; next.records[i].approvalExpiry = nil
        }
        try commit(next); return revision
    }
}
