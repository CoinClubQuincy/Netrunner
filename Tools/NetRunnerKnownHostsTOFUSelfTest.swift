#if DEBUG
import Foundation

// Terminus persistent known-hosts / TOFU — functional self-test (DEBUG + simulator only).
//
// Proves that host-key trust survives across connects and app launches and stays fail-closed:
//   • an unknown host yields .firstUse (never auto-trusted);
//   • an owner-confirmed fingerprint is pinned, persists to UserDefaults, and a NEW store reading
//     the same storage verifies the same key as .trustedMatch (persistence across sessions);
//   • a pinned host presenting a DIFFERENT key is .mismatch — a hard reject, never a re-trust;
//   • confirmFirstUse refuses to overwrite a differing pin (no silent re-pin);
//   • a deliberate rotate replaces the pin and also persists.
enum NetRunnerKnownHostsTOFUSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        // Isolated UserDefaults suite so the test never touches the owner's real pins.
        let suiteName = "netrunner.tofu.selftest.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return fail("no suite") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "knownhosts"
        let host = "arc.local"; let port = 22
        let fpA = "SHA256:AAAABBBBCCCCDDDDEEEEFFFFgggghhhhiiiijjjjkkk"
        let fpB = "SHA256:ZZZZYYYYXXXXWWWWVVVVUUUUttttssssrrrrqqqqppp"

        // 1. Fresh store: unknown host -> firstUse (not trusted).
        let s1 = NetRunnerKnownHostsStore(defaults: defaults, key: key)
        guard s1.verify(host: host, port: port, presentedFingerprint: fpA) == .firstUse(fingerprint: fpA) else {
            return fail("unknown host not firstUse")
        }
        guard s1.fingerprint(host: host, port: port) == nil else { return fail("nothing should be pinned yet") }

        // 2. Owner confirms the first-use fingerprint -> pinned + persisted.
        guard s1.confirmFirstUse(host: host, port: port, fingerprint: fpA) else { return fail("confirmFirstUse failed") }
        guard s1.verify(host: host, port: port, presentedFingerprint: fpA) == .trustedMatch else { return fail("pinned key not trusted") }

        // 3. A BRAND-NEW store reading the same storage sees the pin (persists across sessions).
        let s2 = NetRunnerKnownHostsStore(defaults: defaults, key: key)
        guard s2.fingerprint(host: host, port: port) == fpA else { return fail("pin did not persist across reopen") }
        guard s2.verify(host: host, port: port, presentedFingerprint: fpA) == .trustedMatch else {
            return fail("reopened store does not trust persisted key")
        }

        // 4. Pinned host presents a DIFFERENT key -> mismatch (hard reject, never re-trust).
        guard s2.verify(host: host, port: port, presentedFingerprint: fpB) == .mismatch(expected: fpA, presented: fpB) else {
            return fail("key change not a mismatch")
        }

        // 5. confirmFirstUse must NOT silently overwrite a differing pin.
        guard s2.confirmFirstUse(host: host, port: port, fingerprint: fpB) == false else { return fail("silent re-pin allowed") }
        guard s2.fingerprint(host: host, port: port) == fpA else { return fail("re-pin mutated the pin") }

        // 6. A deliberate rotation replaces the pin and persists.
        s2.rotate(host: host, port: port, fingerprint: fpB)
        let s3 = NetRunnerKnownHostsStore(defaults: defaults, key: key)
        guard s3.verify(host: host, port: port, presentedFingerprint: fpB) == .trustedMatch,
              s3.verify(host: host, port: port, presentedFingerprint: fpA) == .mismatch(expected: fpB, presented: fpA) else {
            return fail("rotation did not persist")
        }

        // 7. A different port is a different host entry (not covered by the pin).
        guard s3.verify(host: host, port: 2222, presentedFingerprint: fpB) == .firstUse(fingerprint: fpB) else {
            return fail("port not part of host identity")
        }

        return Outcome(ok: true, summary: "TOFU PASS persist+pin+mismatch")
        #else
        return Outcome(ok: false, summary: "TOFU simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "TOFU FAIL \(why)") }
}
#endif
