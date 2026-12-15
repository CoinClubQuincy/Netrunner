import Foundation

// Durable portable records. Content is data, never an authorization or executable command.
enum NRIntelligenceKind: String, Codable, CaseIterable, Sendable {
    case knowledge, objective, project, task, cyberdeck, quickhack, agent, session, policy, evidence, event, schedule
}

struct NRIntelligenceRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: NRIntelligenceKind
    let revision: Int
    let title: String
    let content: String
    let related: [UUID]
    let provenance: String
}

struct NRIntelligenceSnapshot: Codable, Equatable, Sendable {
    let schema: Int
    let objectID: UUID
    let revision: Int
    let records: [NRIntelligenceRecord]

    func validate() throws {
        guard schema == 1, revision >= 0, records.count <= 10_000 else { throw NRIntelligenceError.invalid }
        let ids = Set(records.map(\.id))
        guard ids.count == records.count else { throw NRIntelligenceError.invalid }
        for r in records {
            guard r.revision > 0, !r.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  r.title.utf8.count <= 512, r.content.utf8.count <= 128_000,
                  !r.provenance.isEmpty, r.provenance.utf8.count <= 2_048,
                  r.related.count <= 256, Set(r.related).count == r.related.count,
                  r.related.allSatisfy({ ids.contains($0) && $0 != r.id }) else { throw NRIntelligenceError.invalid }
        }
    }

    func projection(_ kind: NRIntelligenceKind) -> [NRIntelligenceRecord] {
        records.filter { $0.kind == kind }
    }

    func search(_ query: String, limit: Int = 16) -> [NRIntelligenceRecord] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return Array(records.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.content.localizedCaseInsensitiveContains(query) }.prefix(max(0, min(limit, 32))))
    }

    // Compare-and-swap proposal. The host must independently authorize the exact write.
    func applying(_ changes: [NRIntelligenceRecord], expectedRevision: Int) throws -> Self {
        try validate()
        guard revision == expectedRevision, revision < Int.max else { throw NRIntelligenceError.conflict }
        guard !changes.isEmpty, Set(changes.map(\.id)).count == changes.count else { throw NRIntelligenceError.invalid }
        var next = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for record in changes {
            if let old = next[record.id] {
                guard old.kind == record.kind, old.revision < Int.max, record.revision == old.revision + 1 else { throw NRIntelligenceError.conflict }
            } else { guard record.revision == 1 else { throw NRIntelligenceError.conflict } }
            next[record.id] = record
        }
        let snapshot = Self(schema: schema, objectID: objectID, revision: revision + 1,
                            records: next.values.sorted { $0.id.uuidString < $1.id.uuidString })
        try snapshot.validate()
        return snapshot
    }
}

enum NRIntelligenceError: Error, Equatable { case invalid, conflict, wrongObject, tooLarge }

// Providers implement their own authenticated read and atomic revision-bound write.
// A write is not an agent tool: a trusted host must bind approval to the exact proposal.
protocol NRIntelligenceSource: Sendable {
    func read() async throws -> NRIntelligenceSnapshot
    func commit(_ snapshot: NRIntelligenceSnapshot, replacing expected: NRIntelligenceSnapshot) async throws
}

// Local single-writer source, intended for an app-owned file, not a shared cloud mount.
// Cloud providers require their own server-enforced conditional write implementation.
actor NRLocalIntelligenceSource: NRIntelligenceSource {
    private let url: URL
    private let objectID: UUID
    init(url: URL, objectID: UUID) { self.url = url; self.objectID = objectID }

    func read() async throws -> NRIntelligenceSnapshot { try load() }

    private func load() throws -> NRIntelligenceSnapshot {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 16 * 1024 * 1024 else { throw NRIntelligenceError.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= 16 * 1024 * 1024 else { throw NRIntelligenceError.tooLarge }
        let value = try JSONDecoder().decode(NRIntelligenceSnapshot.self, from: data)
        try value.validate()
        guard value.objectID == objectID else { throw NRIntelligenceError.wrongObject }
        return value
    }

    func commit(_ snapshot: NRIntelligenceSnapshot, replacing expected: NRIntelligenceSnapshot) async throws {
        let current = try load()
        guard current == expected, current.revision < Int.max, snapshot.revision == current.revision + 1 else { throw NRIntelligenceError.conflict }
        guard snapshot.objectID == objectID else { throw NRIntelligenceError.wrongObject }
        try snapshot.validate()
        let old = Dictionary(uniqueKeysWithValues: current.records.map { ($0.id, $0) })
        let changes = snapshot.records.filter { old[$0.id] != $0 }
        let reconstructed = try current.applying(changes, expectedRevision: current.revision)
        guard reconstructed == snapshot else { throw NRIntelligenceError.conflict }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= 16 * 1024 * 1024 else { throw NRIntelligenceError.tooLarge }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        guard try load() == snapshot else { throw NRIntelligenceError.conflict }
    }
}

// Agent work is revision-bound. These types represent coordination, not permission to act.
// Expired or interrupted dispatched work must be reconciled; it is never automatically reissued.
enum NRWorkPhase: String, Codable, Sendable {
    case ready, claimed, dispatched, evaluating, verified, blocked, unknown
}

struct NRWorkAssignment: Codable, Equatable, Sendable {
    let objectID: UUID
    let taskID: UUID
    let taskRevision: Int
    let objective: String
    let acceptance: String
    let requiredCapabilities: Set<String>
    var phase: NRWorkPhase = .ready
    var agentID: UUID? = nil
    var attemptID: UUID? = nil
    var leaseUntil: Date? = nil
    var evidenceIDs: [UUID] = []

    func claim(agent: UUID, capabilities: Set<String>, snapshot: NRIntelligenceSnapshot,
               now: Date, leaseSeconds: TimeInterval) throws -> Self {
        try snapshot.validate()
        guard phase == .ready, snapshot.objectID == objectID,
              snapshot.records.contains(where: { $0.id == taskID && $0.kind == .task && $0.revision == taskRevision }),
              snapshot.records.contains(where: { $0.id == agent && $0.kind == .agent }),
              !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !acceptance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              requiredCapabilities.isSubset(of: capabilities),
              leaseSeconds.isFinite, (1...3600).contains(leaseSeconds) else { throw NRIntelligenceError.conflict }
        var next = self
        next.phase = .claimed
        next.agentID = agent
        next.attemptID = UUID()
        next.leaseUntil = now.addingTimeInterval(leaseSeconds)
        return next
    }

    func dispatched(attempt: UUID, snapshot: NRIntelligenceSnapshot, now: Date) throws -> Self {
        try snapshot.validate()
        guard phase == .claimed, attemptID == attempt, let expiry = leaseUntil, expiry > now,
              snapshot.objectID == objectID,
              snapshot.records.contains(where: { $0.id == taskID && $0.kind == .task && $0.revision == taskRevision }) else { throw NRIntelligenceError.conflict }
        var next = self
        next.phase = .dispatched
        return next
    }

    func awaitingEvaluation(attempt: UUID) throws -> Self {
        guard phase == .dispatched, attemptID == attempt else { throw NRIntelligenceError.conflict }
        var next = self
        next.phase = .evaluating
        return next
    }

    // The caller must independently verify the evidence and authorize this state change.
    func verified(attempt: UUID, evaluator: UUID, evidence: [UUID], snapshot: NRIntelligenceSnapshot) throws -> Self {
        try snapshot.validate()
        guard phase == .evaluating, attemptID == attempt, evaluator != agentID,
              snapshot.objectID == objectID,
              snapshot.records.contains(where: { $0.id == evaluator && $0.kind == .agent }),
              snapshot.records.contains(where: { $0.id == taskID && $0.kind == .task && $0.revision == taskRevision }),
              !evidence.isEmpty, Set(evidence).count == evidence.count,
              evidence.allSatisfy({ id in snapshot.records.contains(where: { $0.id == id && $0.kind == .evidence && $0.related.contains(taskID) }) })
        else { throw NRIntelligenceError.conflict }
        var next = self
        next.phase = .verified
        next.evidenceIDs = evidence
        return next
    }

    func interrupted(attempt: UUID) throws -> Self {
        guard attemptID == attempt, [.claimed, .dispatched, .evaluating].contains(phase) else { throw NRIntelligenceError.conflict }
        var next = self
        next.phase = phase == .claimed ? .blocked : .unknown
        return next
    }
}
