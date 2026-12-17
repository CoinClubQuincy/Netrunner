#if DEBUG && targetEnvironment(simulator)
import Foundation
import NIOSSH
import Crypto

// DEBUG + simulator-only functional self-test of Terminus's security-critical host-key path,
// exercised against REAL NIOSSH keys (no external host — fixture-based simulated acceptance).
//
// It verifies the two things the live transport relies on and that pure-logic tests cannot cover
// because they need a real key:
//   1. NetRunnerSSHHostKeyValidator.fingerprint(of:) produces a well-formed, deterministic,
//      collision-free OpenSSH SHA-256 fingerprint for an actual NIOSSHPublicKey.
//   2. That fingerprint drives KnownHostsStore's fail-closed verdicts correctly end to end:
//      unknown -> firstUse (rejected by the validator), pinned-match -> trustedMatch,
//      changed-key -> mismatch (hard reject).
//
// Surfaced on the lock terminal as a "TERMINUS" line under -NRTerminusSelfTest YES, so an
// XCUITest can assert the PASS result as genuine (simulated) functional evidence.
enum NetRunnerTerminusSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let pub = hostKey.publicKey
        let fingerprint = NetRunnerSSHHostKeyValidator.fingerprint(of: pub)

        // 1. Fingerprint shape: "SHA256:" + 43 base64 chars (32-byte digest, no padding).
        guard fingerprint.hasPrefix("SHA256:") else { return Outcome(ok: false, summary: "FAIL fp-prefix") }
        let body = String(fingerprint.dropFirst("SHA256:".count))
        guard body.count == 43, !body.contains("=") else { return Outcome(ok: false, summary: "FAIL fp-shape") }

        // 1b. Deterministic for the same key, distinct for a different key.
        guard NetRunnerSSHHostKeyValidator.fingerprint(of: pub) == fingerprint else {
            return Outcome(ok: false, summary: "FAIL fp-nondeterministic")
        }
        let otherPub = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey
        guard NetRunnerSSHHostKeyValidator.fingerprint(of: otherPub) != fingerprint else {
            return Outcome(ok: false, summary: "FAIL fp-collision")
        }

        // 2. Fail-closed verdicts against the real fingerprint.
        let unpinned = KnownHostsStore()
        guard case .firstUse = unpinned.verify(host: "selftest", port: 22, presentedFingerprint: fingerprint) else {
            return Outcome(ok: false, summary: "FAIL unknown-not-firstUse")
        }
        var pinned = KnownHostsStore()
        guard pinned.pinFirstUse(host: "selftest", port: 22, fingerprint: fingerprint) else {
            return Outcome(ok: false, summary: "FAIL pin")
        }
        guard case .trustedMatch = pinned.verify(host: "selftest", port: 22, presentedFingerprint: fingerprint) else {
            return Outcome(ok: false, summary: "FAIL pinned-not-trusted")
        }
        let decoy = "SHA256:" + String(repeating: "A", count: 43)
        guard case .mismatch = pinned.verify(host: "selftest", port: 22, presentedFingerprint: decoy) else {
            return Outcome(ok: false, summary: "FAIL mismatch-not-rejected")
        }

        return Outcome(ok: true, summary: "HOSTKEY PASS")
    }
}
#endif
