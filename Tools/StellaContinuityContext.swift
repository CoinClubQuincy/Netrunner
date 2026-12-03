import Foundation

// Bounded projection for the lightweight conversational model; full records stay in the ledger.
// This layer does not plan, choose an executor, or authorize a write.
struct StellaContinuitySnapshot: Sendable {
    let project: String
    let account: String
    let policy: StellaPolicyRevision?
    let facts: [StellaFact]
    let conflictingFacts: [StellaFact]
    let unresolved: [StellaAuthorityRecord]
    let streams: [StellaStreamRecord]
    let newUpdates: [StellaExternalObservation]
    let capabilities: [StellaCapability]
}
struct StellaContinuityContext: Sendable {
    let ledger: StellaAuthorityLedger
    let directory: StellaCapabilityDirectory
    let streams: StellaDelegatedStreams
    func snapshot(project: String, account: String, query: String, consumer: String) async -> StellaContinuitySnapshot {
        let facts = await ledger.facts(project: project, account: account)
        let groups = Dictionary(grouping: facts) { [$0.subject, $0.metric, $0.scope, $0.asOf] }
        let conflicts = groups.values.filter { Set($0.map(\.value)).count > 1 }.flatMap { $0 }
        let active = await ledger.records().filter { $0.action.project == project && $0.action.account == account && ![.verified, .cancelled].contains($0.state) }
        let policy = await ledger.policyHistory().last
        let streamRows = await streams.records(project: project, account: account)
        let updates = await ledger.newExternalUpdates(project: project, account: account, consumer: consumer)
        let capabilities = await directory.search(project: project, account: account, query: query, limit: 8)
        return .init(project: project, account: account, policy: policy,
                     facts: Array(facts.sorted { $0.observedAt > $1.observedAt }.prefix(32)),
                     conflictingFacts: Array(conflicts.sorted { $0.observedAt > $1.observedAt }.prefix(32)),
                     unresolved: Array(active.suffix(24)), streams: Array(streamRows.suffix(8)),
                     newUpdates: Array(updates.prefix(24)), capabilities: capabilities)
    }
}
