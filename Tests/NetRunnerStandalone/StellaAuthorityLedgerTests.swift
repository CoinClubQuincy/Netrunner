import Foundation

@main @MainActor struct StellaAuthorityLedgerTests {
    static func check(_ value: Bool, _ label: String) {
        if !value { fatalError("FAILED: \(label)") }
        print("PASS: \(label)")
    }
    static func rejects(_ expected: StellaAuthorityError, _ label: String, _ operation: () async throws -> Void) async throws {
        do { try await operation(); fatalError("FAILED: \(label) did not reject") }
        catch let error as StellaAuthorityError { check(error == expected, label) }
    }
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("authority.json")
        let ledger = try StellaAuthorityLedger(url: path)
        let id = UUID()
        func action(_ payload: String, account: String = "work", intent: UUID = id, key: String? = nil) -> StellaAction {
            .init(intentID: intent, intentKey: key ?? intent.uuidString, project: "Work", account: account, operation: "email.send", destination: "media@example.org", payload: payload)
        }
        let a = action("Draft 1"), b = action("Final approved version")
        let first = try await ledger.propose(a)
        let replay = try await ledger.propose(a)
        check(first == replay, "repeated planning is idempotent")
        try await rejects(.scopeConflict, "wrong account rejected within same intent") { _ = try await ledger.propose(action("Draft 1", account: "personal")) }
        try await rejects(.notApproved, "draft cannot execute") { _ = try await ledger.begin(first.id, revision: 1, token: UUID(), action: a, authenticatedAccount: "work") }
        let oldToken = try await ledger.approveFromOwner(first.id, revision: 1, displayedAction: a)
        let revised = try await ledger.revise(first.id, expectedRevision: 1, action: b)
        check(revised.state == .proposed && revised.approval == nil, "revision invalidates approval")
        try await rejects(.stale, "old approved payload cannot execute") { _ = try await ledger.begin(first.id, revision: 1, token: oldToken, action: a, authenticatedAccount: "work") }
        let token = try await ledger.approveFromOwner(first.id, revision: 2, displayedAction: b)
        try await rejects(.scopeConflict, "authenticated principal must match") { _ = try await ledger.begin(first.id, revision: 2, token: token, action: b, authenticatedAccount: "personal") }
        let attempt = try await ledger.begin(first.id, revision: 2, token: token, action: b, authenticatedAccount: "work")
        try await rejects(.notApproved, "approval consumed exactly once") { _ = try await ledger.begin(first.id, revision: 2, token: token, action: b, authenticatedAccount: "work") }
        try await rejects(.duplicate, "another connector cannot replay equivalent payload under new intent") { _ = try await ledger.propose(action(b.payload, intent: UUID())) }
        try await ledger.handlerReturned(first.id, attempt: attempt)
        check(await ledger.records().first?.state == .awaitingVerification, "handler success not verified success")
        func evidence(_ source: String, _ externalID: String, _ outcome: StellaEvidence.Outcome, action: StellaAction = b, account: String = "work") -> StellaEvidence {
            .init(source: source, account: account, externalID: externalID, action: action, observedAt: Date(), outcome: outcome)
        }
        try await rejects(.scopeConflict, "unrelated effect cannot verify action") { _ = try await ledger.reconcile(first.id, attempt: attempt, evidence: evidence("gmail", "message:other", .effectObserved, action: a)) }
        let observed = try await ledger.reconcile(first.id, attempt: attempt, evidence: evidence("gmail", "gmail:message123", .effectObserved))
        check(observed == .verified, "independent evidence verifies exact action")
        _ = try await ledger.reconcile(first.id, attempt: attempt, evidence: evidence("browser", "gmail:message123", .effectObserved))
        check(await ledger.records().first?.evidence.count == 1, "same receipt from two tools deduplicated")
        let conflict = try await ledger.reconcile(first.id, attempt: attempt, evidence: evidence("audit", "check456", .effectAbsent))
        check(conflict == .unknown, "contradictory evidence blocks certainty")
        let other = action("Other action", intent: UUID())
        let second = try await ledger.propose(other)
        let t2 = try await ledger.approveFromOwner(second.id, revision: 1, displayedAction: other)
        _ = try await ledger.begin(second.id, revision: 1, token: t2, action: other, authenticatedAccount: "work")
        let recovered = try StellaAuthorityLedger(url: path)
        check(await recovered.records().last?.state == .unknown, "relaunch restores interrupted action as unknown")
        try await rejects(.duplicate, "unknown effect blocks automatic duplicate") { _ = try await recovered.propose(action(other.payload, intent: UUID())) }
        let pending = try await recovered.proposePolicy("Keep work separate from personal")
        let replacement = try await recovered.proposePolicy("Require independent verification")
        try await rejects(.stale, "superseded preference cannot be applied") { _ = try await recovered.applyPolicyFromOwner(pending) }
        let policy = try await recovered.applyPolicyFromOwner(replacement)
        check(policy.revision == 1, "owner-confirmed policy persists with version history")
        func fact(_ value: String, period: String, account: String = "personal", scope: String = "indexed") -> StellaFact {
            .init(project: "Product", account: account, subject: "corpus", metric: "count", scope: scope, asOf: period, value: value, source: "audit", observedAt: Date())
        }
        _ = try await recovered.ingest(fact("64M", period: "2026-02-20"))
        let historical = try await recovered.ingest(fact("103M", period: "2026-11-20"))
        check(historical.isEmpty, "historical and current counts are separate")
        let different = try await recovered.ingest(fact("125M", period: "2026-11-20", scope: "aggregated"))
        check(different.isEmpty, "different metric scopes are separate")
        let same = try await recovered.ingest(fact("wrong", period: "2026-11-20"))
        check(same.count == 1, "same-scope conflicting fact surfaced")
        check(await recovered.facts(project: "Product", account: "work").isEmpty, "cross-account fact isolation")
        let final = try StellaAuthorityLedger(url: path)
        check(await final.policyHistory().last?.text == replacement.text, "policy survives restart")
        let outside = action("External draft", intent: UUID(), key: "campaign-a")
        let pendingOutside = try await final.propose(outside)
        let outsideToken = try await final.approveFromOwner(pendingOutside.id, revision: 1, displayedAction: outside)
        try await final.importExternal(evidence("browser", "mail:outside", .effectObserved, action: outside))
        try await rejects(.notApproved, "externally observed execution invalidates pending approval") { _ = try await final.begin(pendingOutside.id, revision: 1, token: outsideToken, action: outside, authenticatedAccount: "work") }
        try await rejects(.duplicate, "same business intent with new ID and edited text rejected") { _ = try await final.propose(action("Changed text", intent: UUID(), key: "campaign-a")) }
        try await final.importExternal(evidence("api", "mail:outside", .effectObserved, action: outside))
        let updates = await final.newExternalUpdates(project: "Work", account: "work", consumer: "daily-review")
        check(updates.count == 1, "external receipts deduplicate across adapters")
        try await final.acknowledgeUpdates(project: "Work", account: "work", consumer: "daily-review", ids: ["mail:outside"])
        let relaunched = try StellaAuthorityLedger(url: path)
        check(await relaunched.newExternalUpdates(project: "Work", account: "work", consumer: "daily-review").isEmpty, "previously reported updates suppressed after relaunch")
        check(await relaunched.newExternalUpdates(project: "Work", account: "personal", consumer: "daily-review").isEmpty, "other account cannot see scoped updates")
        print("All standalone authority ledger checks passed.")
    }
}
