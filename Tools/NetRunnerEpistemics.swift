import Foundation

// Epistemic discipline (the reducible core of requirement #6 — Stella's critical reasoning): the parts of
// "epistemic independence" that are deterministic software rather than prompt behavior. Stella must
// distinguish what it has VERIFIED from what was merely REPORTED or INFERRED, refuse to treat an
// unverified claim as settled fact, detect contradictions, and surface claims that lack sufficient
// evidence so it can challenge them. (The conversational personality/voice of #6 is runtime behavior,
// not encoded here; this is the fact-vs-inference machinery it relies on.)
//
// The guiding example from the product vision: "a deployment reporting success does not necessarily mean
// the application works." A reported success is `reported`, never `verified`, until independent evidence
// corroborates it. Pure Foundation, independently testable; fail-closed (no claim becomes a trusted fact
// without evidence).

enum NREpistemicStatus: String, Codable, CaseIterable, Sendable {
    case observed   // directly witnessed by the system
    case reported   // asserted by a third party / another agent (e.g. "deploy succeeded")
    case inferred   // derived or guessed, not directly grounded
    case verified   // independently corroborated by evidence
}

enum NREpistemicError: Error, Equatable { case invalid, insufficientEvidence }

struct NRClaim: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let subject: String          // what the claim is about (its key — used for contradiction detection)
    let asserts: Bool            // asserts the subject is true/the-case (false = asserts it is NOT)
    let status: NREpistemicStatus
    let evidenceIDs: [UUID]      // corroborating evidence record ids
    let source: String           // where the claim came from (provenance, non-secret)

    init(id: UUID = UUID(), subject: String, asserts: Bool, status: NREpistemicStatus,
         evidenceIDs: [UUID] = [], source: String) {
        self.id = id; self.subject = subject; self.asserts = asserts; self.status = status
        self.evidenceIDs = evidenceIDs; self.source = source
    }

    func validate() throws {
        guard !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, subject.utf8.count <= 256,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, source.utf8.count <= 256,
              Set(evidenceIDs).count == evidenceIDs.count, evidenceIDs.count <= 256 else {
            throw NREpistemicError.invalid
        }
        // A claim cannot be `verified` without evidence — verification means corroboration.
        if status == .verified && evidenceIDs.isEmpty { throw NREpistemicError.insufficientEvidence }
    }
}

enum NetRunnerEpistemics {

    // A claim may be relied on as settled fact ONLY if it is verified AND carries evidence.
    static func isTrustedFact(_ c: NRClaim) -> Bool { c.status == .verified && !c.evidenceIDs.isEmpty }

    // Reported/inferred claims are not settled — Stella should corroborate before relying on them.
    static func needsCorroboration(_ c: NRClaim) -> Bool { c.status == .reported || c.status == .inferred }

    // Promote a claim to verified — fail-closed: requires non-empty, de-duplicated evidence. A reported
    // "success" never becomes a fact by assertion alone.
    static func verify(_ c: NRClaim, withEvidence evidence: [UUID]) throws -> NRClaim {
        guard !evidence.isEmpty, Set(evidence).count == evidence.count, evidence.count <= 256 else {
            throw NREpistemicError.insufficientEvidence
        }
        let merged = Array(Set(c.evidenceIDs + evidence)).sorted { $0.uuidString < $1.uuidString }
        let promoted = NRClaim(id: c.id, subject: c.subject, asserts: c.asserts, status: .verified,
                               evidenceIDs: merged, source: c.source)
        try promoted.validate()
        return promoted
    }

    // Contradictions: pairs of claims about the same subject that assert opposite things. Deterministic
    // order (by the pair's uuid strings).
    static func contradictions(_ claims: [NRClaim]) -> [(UUID, UUID)] {
        var pairs: [(UUID, UUID)] = []
        for i in 0..<claims.count {
            for j in (i + 1)..<claims.count {
                let a = claims[i], b = claims[j]
                if a.subject.caseInsensitiveCompare(b.subject) == .orderedSame, a.asserts != b.asserts {
                    let lo = min(a.id.uuidString, b.id.uuidString)
                    let hi = max(a.id.uuidString, b.id.uuidString)
                    pairs.append((UUID(uuidString: lo)!, UUID(uuidString: hi)!))
                }
            }
        }
        return pairs.sorted { ($0.0.uuidString, $0.1.uuidString) < ($1.0.uuidString, $1.1.uuidString) }
    }

    // What Stella should challenge rather than accept: any claim that is in a contradiction, and any claim
    // that needs corroboration (reported/inferred). Deterministic order (by claim uuid).
    static func toChallenge(_ claims: [NRClaim]) -> [UUID] {
        var flagged = Set<UUID>()
        for (a, b) in contradictions(claims) { flagged.insert(a); flagged.insert(b) }
        for c in claims where needsCorroboration(c) { flagged.insert(c.id) }
        return flagged.sorted { $0.uuidString < $1.uuidString }
    }
}
