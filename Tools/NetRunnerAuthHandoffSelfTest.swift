#if DEBUG
import Foundation

// Authentication handoff pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the REAL handoff state machine in the iOS runtime. Proves the fail-closed invariants of
// requirement #5: a resume ticket is reachable ONLY through present -> owner-authenticate (with a non-empty
// attestation) -> resume; authentication is never bypassed; the ticket binds the exact operation and
// carries no credential; expiry and decline are fail-closed; and no method ever relays a credential, with
// passkeys/hardware keys/OAuth requiring their native interface.
enum NetRunnerAuthHandoffSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let exp = t0.addingTimeInterval(300)
        let op = UUID()
        do {
            // No method relays credentials; the native-interface methods are flagged.
            guard NRAuthMethod.allCases.allSatisfy({ !$0.canRelayCredential }),
                  NRAuthMethod.passkey.requiresNativeInterface, NRAuthMethod.hardwareKey.requiresNativeInterface,
                  NRAuthMethod.oauth.requiresNativeInterface else {
                return .init(ok: false, summary: "AUTH HANDOFF method flags wrong")
            }

            let challenge = NRAuthChallenge(origin: "procurement.example.gov",
                reason: "registration requires the owner's security key", method: .passkey,
                operationID: op, createdAt: t0, expiresAt: exp)
            let pending = try NRAuthHandoff(challenge: challenge)
            guard pending.phase == .pending else { return .init(ok: false, summary: "AUTH HANDOFF not pending") }

            // Never bypass: resume before authenticating is refused at every pre-auth phase.
            var bypassBlocked = false
            do { _ = try pending.resume(expectedOperation: op, now: t0.addingTimeInterval(1)) }
            catch NRAuthError.wrongPhase { bypassBlocked = true }
            guard bypassBlocked else { return .init(ok: false, summary: "AUTH HANDOFF resume-from-pending not blocked") }

            let presented = try pending.presented(now: t0.addingTimeInterval(1))
            var skipBlocked = false
            do { _ = try presented.resume(expectedOperation: op, now: t0.addingTimeInterval(2)) }
            catch NRAuthError.wrongPhase { skipBlocked = true }
            guard skipBlocked else { return .init(ok: false, summary: "AUTH HANDOFF skip-auth not blocked") }

            // Attestation required.
            var attRequired = false
            do { _ = try presented.authenticated(attestation: "   ", now: t0.addingTimeInterval(2)) }
            catch NRAuthError.missingAttestation { attRequired = true }
            guard attRequired else { return .init(ok: false, summary: "AUTH HANDOFF attestation not required") }

            // The only valid path to a ticket.
            let authed = try presented.authenticated(attestation: "passkey:native-complete", now: t0.addingTimeInterval(3))
            let (resumed, ticket) = try authed.resume(expectedOperation: op, now: t0.addingTimeInterval(4))
            guard resumed.phase == .resumed, ticket.operationID == op else {
                return .init(ok: false, summary: "AUTH HANDOFF resume/ticket wrong")
            }

            // Operation binding + expiry + decline are fail-closed.
            var opMismatch = false
            do { _ = try authed.resume(expectedOperation: UUID(), now: t0.addingTimeInterval(4)) }
            catch NRAuthError.operationMismatch { opMismatch = true }
            var expiredBlocked = false
            do { _ = try authed.resume(expectedOperation: op, now: exp.addingTimeInterval(1)) }
            catch NRAuthError.expired { expiredBlocked = true }
            let declined = try presented.declined()
            var declineBlocked = false
            do { _ = try declined.resume(expectedOperation: op, now: t0.addingTimeInterval(5)) }
            catch NRAuthError.wrongPhase { declineBlocked = true }
            guard opMismatch, expiredBlocked, declineBlocked else {
                return .init(ok: false, summary: "AUTH HANDOFF fail-closed gaps")
            }

            // Expiry is terminal: it cannot be forced before the deadline, and once expired nothing
            // (authenticate, resume, decline) leaves it, even an owner-authenticated handoff.
            let earlyExpiry = (try? presented.expired(now: t0.addingTimeInterval(5))) == nil
            let lapsed = try authed.expired(now: exp)
            let lapsedAuth = (try? lapsed.authenticated(attestation: "biometric:ok", now: exp)) == nil
            let lapsedResume = (try? lapsed.resume(expectedOperation: op, now: exp)) == nil
            let lapsedDecline = (try? lapsed.declined()) == nil
            guard earlyExpiry, lapsed.phase == .expired, lapsed.attestation == nil,
                  lapsedAuth, lapsedResume, lapsedDecline else {
                return .init(ok: false, summary: "AUTH HANDOFF expiry not terminal")
            }

            return .init(ok: true, summary: "AUTH HANDOFF PASS present+authenticate+resume, no-bypass/no-relay, terminal expiry")
        } catch {
            return .init(ok: false, summary: "AUTH HANDOFF error \(error)")
        }
        #else
        return .init(ok: false, summary: "AUTH HANDOFF simulator only")
        #endif
    }
}
#endif
