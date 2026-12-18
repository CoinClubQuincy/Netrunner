import Foundation

// Authentication handoff (requirement #5): when ARC (or any delegated execution) hits an authentication
// challenge it cannot and must not complete on its own, it hands the challenge back to the owner through
// NetRunner, the owner authenticates, and only then does the original operation resume.
//
// Structural security guarantees (not settable data, so they cannot be configured around):
//   • NetRunner NEVER relays or exports credential material. No type here carries a secret, token,
//     password or key byte — only non-secret challenge metadata and a completion ATTESTATION label.
//   • Authentication is never bypassed: the ONLY path to a resume ticket is through an explicit
//     owner-authenticated transition backed by a non-empty attestation. There is no pending/presented
//     -> resumed shortcut.
//   • Passkeys, hardware security keys and OAuth require their NATIVE interface — NetRunner orchestrates
//     the interaction (presents it, waits, resumes) but the cryptography happens in the platform flow.
//   • A resume ticket is bound to the exact operation and is only valid before the challenge expires.
//
// Pure Foundation, independently testable. The live presentation UI and the ARC resume call are a
// separate owner/infra-gated integration; this is the orchestration CORE and its invariants.

enum NRAuthMethod: String, Codable, CaseIterable, Sendable {
    case oauth, passkey, password, biometric, authenticatorCode, hardwareKey, deviceApproval

    // Must be completed in the service's / platform's own interface (cryptographic flows that cannot be
    // relayed through NetRunner): passkeys, hardware keys, OAuth redirects.
    var requiresNativeInterface: Bool {
        switch self {
        case .passkey, .hardwareKey, .oauth: return true
        case .password, .biometric, .authenticatorCode, .deviceApproval: return false
        }
    }
    // NetRunner never relays/exports a credential for ANY method. Structural: always false.
    var canRelayCredential: Bool { false }
}

enum NRAuthPhase: String, Codable, Sendable {
    case pending, presented, ownerAuthenticated, resumed, declined, expired
}

enum NRAuthError: Error, Equatable {
    case invalid, expired, wrongPhase, missingAttestation, operationMismatch
}

struct NRAuthChallenge: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let origin: String       // the service/host requesting authentication (non-secret)
    let reason: String       // why authentication is needed (non-secret, shown to the owner)
    let method: NRAuthMethod
    let operationID: UUID     // the delegated operation to resume afterwards
    let createdAt: Date
    let expiresAt: Date

    init(id: UUID = UUID(), origin: String, reason: String, method: NRAuthMethod,
         operationID: UUID, createdAt: Date, expiresAt: Date) {
        self.id = id; self.origin = origin; self.reason = reason; self.method = method
        self.operationID = operationID; self.createdAt = createdAt; self.expiresAt = expiresAt
    }

    func validate() throws {
        guard !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, origin.utf8.count <= 256,
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.utf8.count <= 512,
              expiresAt > createdAt else { throw NRAuthError.invalid }
    }
}

// An opaque resume authorization. Carries NO credential — only the bound operation and a fresh nonce.
// It exists only if the owner genuinely authenticated.
struct NRResumeTicket: Equatable, Sendable {
    let operationID: UUID
    let issuedAt: Date
    let nonce: UUID
}

// The handoff state machine. Immutable transitions; each returns the next state or throws fail-closed.
struct NRAuthHandoff: Equatable, Sendable {
    let challenge: NRAuthChallenge
    private(set) var phase: NRAuthPhase
    private(set) var attestation: String?   // a NON-secret label proving the method completed

    init(challenge: NRAuthChallenge) throws {
        try challenge.validate()
        self.challenge = challenge
        self.phase = .pending
        self.attestation = nil
    }

    private func liveOrThrow(_ now: Date) throws {
        guard now < challenge.expiresAt else { throw NRAuthError.expired }
    }

    // Present the challenge to the owner.
    func presented(now: Date) throws -> Self {
        guard phase == .pending else { throw NRAuthError.wrongPhase }
        try liveOrThrow(now)
        var next = self; next.phase = .presented; return next
    }

    // Record that the owner completed the authentication in the appropriate interface. `attestation` is a
    // NON-secret label (e.g. "biometric:ok", "passkey:native-complete", "oauth:code-exchanged"); it must
    // be present and must NOT be empty. This is the only gate to a resume.
    func authenticated(attestation: String, now: Date) throws -> Self {
        guard phase == .presented else { throw NRAuthError.wrongPhase }
        try liveOrThrow(now)
        let a = attestation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, attestation.utf8.count <= 256 else { throw NRAuthError.missingAttestation }
        var next = self; next.phase = .ownerAuthenticated; next.attestation = a; return next
    }

    // Mark the challenge expired. Only once its deadline has passed, and only from a non-terminal phase.
    // Terminal: nothing (authenticate, resume, decline) can leave .expired, so a late biometric can never
    // resume a lapsed operation.
    func expired(now: Date) throws -> Self {
        guard phase == .pending || phase == .presented || phase == .ownerAuthenticated else { throw NRAuthError.wrongPhase }
        guard now >= challenge.expiresAt else { throw NRAuthError.wrongPhase }
        var next = self; next.phase = .expired; next.attestation = nil; return next
    }

    func declined() throws -> Self {
        guard phase == .pending || phase == .presented else { throw NRAuthError.wrongPhase }
        var next = self; next.phase = .declined; return next
    }

    // Resume the original operation — ONLY from ownerAuthenticated, only before expiry, only for the
    // matching operation. Returns the state advanced to .resumed plus the bound ticket.
    func resume(expectedOperation: UUID, now: Date) throws -> (handoff: Self, ticket: NRResumeTicket) {
        guard phase == .ownerAuthenticated else { throw NRAuthError.wrongPhase }  // never bypass auth
        try liveOrThrow(now)
        guard expectedOperation == challenge.operationID else { throw NRAuthError.operationMismatch }
        var next = self; next.phase = .resumed
        let ticket = NRResumeTicket(operationID: challenge.operationID, issuedAt: now, nonce: UUID())
        return (next, ticket)
    }
}
