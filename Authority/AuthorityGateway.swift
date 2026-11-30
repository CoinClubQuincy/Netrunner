import Foundation

// Deterministic policy gateway (M2.02, M2.04, M2.06, M2.07).
// Every consequential action is checked at proposal, at approval and again
// immediately before dispatch. Approval binds to the exact action; any change
// invalidates it. No fallback to another account, ever.

final class AuthorityGateway: @unchecked Sendable {
    let store: AuthorityStore
    let clock: () -> Date

    init(store: AuthorityStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
    }

    /// Pure evaluation against current policy. Does not write.
    func evaluate(_ action: AuthorityProposedAction) throws -> AuthorityVerdict {
        var blocks: [String] = []
        var warnings: [String] = []
        let revision = store.policyRevision

        guard let project = try store.get(AuthorityProject.self, action.projectID) else {
            return AuthorityVerdict(blocks: ["unknown project '\(action.projectID)'; register it before acting"], warnings: [], policyRevision: revision)
        }
        if action.policyRevision != revision {
            blocks.append("stale policy: action built against revision \(action.policyRevision), current is \(revision)")
        }
        let identities = try store.all(AuthorityIdentity.self)
        let identity = identities.first { $0.principal.caseInsensitiveCompare(action.principal) == .orderedSame }
        if let identity {
            if identity.verifiedAt == nil { blocks.append("identity \(identity.principal) is not verified") }
            if !identity.projectIDs.contains(project.id) || !project.identityIDs.contains(identity.id) {
                blocks.append("\(identity.principal) is not an authorized identity for \(project.name)")
            }
            if !identity.allowedCapabilities.contains(action.capability) && !identity.allowedCapabilities.contains("*") {
                blocks.append("\(identity.principal) is not allowed to perform \(action.capability)")
            }
        } else {
            blocks.append("no registered identity for '\(action.principal)'; actions fail closed without one")
        }

        let rules = try store.all(AuthorityRule.self).filter { $0.applies(project: project.id, capability: action.capability) }
        let required = Set(rules.filter { $0.ruleKind == .requireIdentity && $0.mandatory }.map { $0.value.lowercased() })
        if required.count > 1 {
            blocks.append("conflicting mandatory identity rules (\(required.sorted().joined(separator: ", "))); resolve before acting")
        }
        for rule in rules {
            var violation: String?
            switch rule.ruleKind {
            case .requireIdentity:
                if rule.value.lowercased() != action.principal.lowercased() {
                    violation = "\(project.name) \(action.capability) must use \(rule.value), not \(action.principal)"
                }
            case .requireIdentityKind:
                if identity?.kindOfAccount.rawValue != rule.value {
                    violation = "\(project.name) \(action.capability) requires a \(rule.value) account; \(action.principal) is \(identity?.kindOfAccount.rawValue ?? "unregistered")"
                }
            case .forbidCapability:
                violation = "\(action.capability) is forbidden for \(project.name) by rule \(rule.id)"
            case .blockPriorContact:
                violation = try priorContactViolation(action: action, project: project, minDays: Int(rule.value) ?? 0)
            case .requireApproval:
                break // enforced in dispatch()
            }
            if let violation {
                if rule.mandatory { blocks.append(violation + " [rule \(rule.id) v\(rule.version)]") }
                else { warnings.append(violation + " [advisory \(rule.id)]") }
            }
        }
        if let entry = try store.journal(action.id) {
            switch entry.state {
            case .dispatched, .succeeded: blocks.append("action \(action.id) already dispatched; duplicates are never sent")
            case .unknown: blocks.append("action \(action.id) has an unknown outcome; reconcile before any retry")
            default: break
            }
        }
        return AuthorityVerdict(blocks: blocks, warnings: warnings, policyRevision: revision)
    }

    private func priorContactViolation(action: AuthorityProposedAction, project: AuthorityProject, minDays: Int) throws -> String? {
        let matches = try store.all(AuthorityRelationship.self).filter { $0.matches(action.target) }
        for r in matches {
            if r.optedOut { return "\(r.name) opted out of contact" }
            if r.declined && r.projectID == project.id { return "\(r.name) previously declined (\(r.stage)); do not re-pitch" }
            if let last = r.lastContact, minDays > 0,
               clock().timeIntervalSince(last) < Double(minDays) * 86_400 {
                let days = Int(clock().timeIntervalSince(last) / 86_400)
                return "\(r.name) was contacted \(days) day(s) ago (stage: \(r.stage)); minimum gap is \(minDays) days"
            }
        }
        return nil
    }

    /// Local, project-less capabilities (Quickhack scans, sensors). Global mandatory
    /// forbidCapability rules block; every attempt is audited either way.
    @discardableResult
    func checkLocal(capability: String, scope: String, actor: String) throws -> String? {
        let rules = try store.all(AuthorityRule.self).filter {
            $0.active && $0.projectID == nil && $0.ruleKind == .forbidCapability && $0.mandatory &&
            ($0.capability == capability || $0.capability == "*" ||
             ($0.capability.hasSuffix(".*") && capability.hasPrefix(String($0.capability.dropLast(1)))))
        }
        let block = rules.first.map { "\(capability) is forbidden by rule \($0.id) v\($0.version)" }
        try store.appendAudit(actor: actor, subject: "local:" + capability, decision: block == nil ? "allowed" : "blocked", detail: scope)
        return block
    }

    /// Finds an active grant covering the request; every use or refusal is audited.
    func coveringGrant(subject: String, workspace: String, mode: String, operations: [String],
                       endHash: String, payloadHash: String, actor: String) throws -> AuthorityGrant? {
        let grants = try store.all(AuthorityGrant.self).filter { $0.subject == subject }
        var reasons: [String] = []
        for grant in grants {
            if let why = grant.refusal(subject: subject, workspace: workspace, mode: mode, operations: operations,
                                       endHash: endHash, at: clock()) {
                reasons.append(why)
            } else {
                try store.appendAudit(actor: actor, subject: "grant:" + grant.id, decision: "used",
                                      detail: "\(mode) \(workspace) payload \(payloadHash)")
                return grant
            }
        }
        try store.appendAudit(actor: actor, subject: "grant:" + subject, decision: "not-covered",
                              detail: (reasons.isEmpty ? ["no grant"] : reasons).joined(separator: " | ") + " payload \(payloadHash)")
        return nil
    }

    // MARK: Lifecycle

    @discardableResult
    func propose(_ action: AuthorityProposedAction, actor: String) throws -> AuthorityVerdict {
        let verdict = try evaluate(action)
        if try store.journal(action.id) == nil {
            try store.putJournal(AuthorityJournalEntry(actionID: action.id, state: verdict.allowed ? .proposed : .blocked,
                                                       bindingHash: action.bindingHash, updatedAt: clock()))
        }
        try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: verdict.allowed ? "proposed" : "blocked",
                              detail: (verdict.blocks + verdict.warnings).joined(separator: " | "))
        return verdict
    }

    /// Owner approval of the exact action. Re-evaluates first.
    func approve(_ action: AuthorityProposedAction, approver: String) throws {
        let verdict = try evaluate(action)
        guard verdict.allowed else {
            try store.appendAudit(actor: approver, subject: "action:" + action.id, decision: "approval-refused", detail: verdict.blocks.joined(separator: " | "))
            throw AuthorityError.blocked(verdict.blocks)
        }
        var entry = try store.journal(action.id) ?? AuthorityJournalEntry(actionID: action.id, state: .proposed, bindingHash: action.bindingHash, updatedAt: clock())
        entry.state = .approved
        entry.bindingHash = action.bindingHash
        entry.approvedBinding = action.bindingHash
        entry.approvedAt = clock()
        entry.updatedAt = clock()
        try store.putJournal(entry)
        try store.appendAudit(actor: approver, subject: "action:" + action.id, decision: "approved", detail: action.bindingHash)
    }

    /// Re-validates, records `dispatched` durably before the effect, runs it once,
    /// then records the provider receipt. A crash between those leaves `unknown`.
    func dispatch(_ action: AuthorityProposedAction, actor: String,
                  perform: (AuthorityProposedAction) async throws -> String) async throws -> String {
        let verdict = try evaluate(action)
        guard verdict.allowed else {
            try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: "dispatch-refused", detail: verdict.blocks.joined(separator: " | "))
            if let e = try store.journal(action.id), e.state == .unknown { throw AuthorityError.reconcileRequired(action.id) }
            if let e = try store.journal(action.id), e.state == .dispatched || e.state == .succeeded { throw AuthorityError.duplicate(action.id) }
            throw AuthorityError.blocked(verdict.blocks)
        }
        guard var entry = try store.journal(action.id), entry.state == .approved,
              entry.approvedBinding == action.bindingHash else {
            try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: "dispatch-refused", detail: "approval missing or bound to a different action")
            throw AuthorityError.approvalMismatch
        }
        entry.state = .dispatched
        entry.updatedAt = clock()
        try store.putJournal(entry)
        try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: "dispatched", detail: action.bindingHash)
        do {
            let receipt = try await perform(action)
            entry.state = .succeeded
            entry.receipt = receipt
            entry.updatedAt = clock()
            try store.putJournal(entry)
            try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: "succeeded", detail: receipt)
            return receipt
        } catch {
            // The provider reported failure. Outcome is known not to have happened only
            // if the adapter says so; otherwise treat as unknown.
            entry.state = (error as? AuthorityKnownFailure) != nil ? .failed : .unknown
            entry.receipt = String(describing: error)
            entry.updatedAt = clock()
            try store.putJournal(entry)
            try store.appendAudit(actor: actor, subject: "action:" + action.id, decision: entry.state.rawValue, detail: String(describing: error))
            throw error
        }
    }

    /// Record the result of checking the provider for an action with unknown outcome.
    func reconcile(actionID: String, providerReceipt: String?, actor: String) throws {
        guard var entry = try store.journal(actionID), entry.state == .unknown || entry.state == .dispatched else {
            throw AuthorityError.notFound("unreconciled action " + actionID)
        }
        entry.state = providerReceipt == nil ? .failed : .succeeded
        entry.receipt = providerReceipt ?? "provider confirmed no effect"
        entry.updatedAt = clock()
        try store.putJournal(entry)
        try store.appendAudit(actor: actor, subject: "action:" + actionID, decision: "reconciled-" + entry.state.rawValue, detail: entry.receipt ?? "")
    }

    // MARK: Corrections → rules (M2.05)

    func proposeCorrection(id: String, evidence: String, rootCause: String, rule: AuthorityRule, actor: String) throws {
        var pending = rule
        pending.approvedBy = nil
        pending.activatedAt = nil
        try store.put(AuthorityCorrection(id: id, evidence: evidence, rootCause: rootCause, proposedRule: pending,
                                          status: .proposed, recordedAt: clock()), actor: actor)
    }

    /// Explicit owner approval turns a correction into an active, versioned rule.
    func approveCorrection(id: String, approver: String) throws -> AuthorityRule {
        guard var correction = try store.get(AuthorityCorrection.self, id), correction.status == .proposed else {
            throw AuthorityError.notFound("proposed correction " + id)
        }
        var rule = correction.proposedRule
        if let existing = try store.get(AuthorityRule.self, rule.id) { rule.version = existing.version + 1 }
        rule.approvedBy = approver
        rule.activatedAt = clock()
        rule.revokedAt = nil
        try store.put(rule, actor: approver)
        correction.status = .approved
        try store.put(correction, actor: approver)
        return rule
    }

    func revokeRule(id: String, actor: String) throws {
        guard var rule = try store.get(AuthorityRule.self, id) else { throw AuthorityError.notFound("rule " + id) }
        rule.revokedAt = clock()
        try store.put(rule, actor: actor)
    }
}

/// Adapters throw this only when the provider confirms the action did not take effect.
struct AuthorityKnownFailure: Error, CustomStringConvertible {
    var reason: String
    var description: String { reason }
}
