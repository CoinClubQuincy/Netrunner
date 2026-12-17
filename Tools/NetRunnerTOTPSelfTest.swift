#if DEBUG
import Foundation

// Vault TOTP/HOTP — functional self-test (DEBUG + simulator only).
//
// Verifies the one-time-code generator against the PUBLISHED standards test vectors:
//   • RFC 4226 Appendix D — HOTP, secret "12345678901234567890", counters 0…9, 6 digits.
//   • RFC 6238 Appendix B — TOTP at the canonical T values, 8 digits, SHA-1/256/512 seeds.
//   • RFC 4648 base32 decode round-trip (otpauth:// seeds).
// This is the authenticator half of the Vault; the broker hands the seed in transiently and only
// the code is returned.
enum NetRunnerTOTPSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let sha1Seed = Data("12345678901234567890".utf8)                                   // 20 bytes
        let sha256Seed = Data("12345678901234567890123456789012".utf8)                      // 32 bytes
        let sha512Seed = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8) // 64 bytes

        // RFC 4226 Appendix D — HOTP, 6 digits, SHA-1.
        let hotp = ["755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871", "520489"]
        for (counter, want) in hotp.enumerated() {
            let got = NetRunnerOTP.hotp(secret: sha1Seed, counter: UInt64(counter))
            guard got == want else { return fail("hotp c\(counter): \(got) != \(want)") }
        }

        // RFC 6238 Appendix B — TOTP, 8 digits, SHA-1.
        let totpSHA1: [(TimeInterval, String)] = [
            (59, "94287082"), (1111111109, "07081804"), (1111111111, "14050471"),
            (1234567890, "89005924"), (2000000000, "69279037"), (20000000000, "65353130"),
        ]
        for (t, want) in totpSHA1 {
            let got = NetRunnerOTP.totp(secret: sha1Seed, date: Date(timeIntervalSince1970: t), digits: 8, algorithm: .sha1)
            guard got == want else { return fail("totp sha1 T=\(t): \(got) != \(want)") }
        }

        // RFC 6238 Appendix B — algorithm switch at T=59, 8 digits.
        guard NetRunnerOTP.totp(secret: sha256Seed, date: Date(timeIntervalSince1970: 59), digits: 8, algorithm: .sha256) == "46119246" else {
            return fail("totp sha256 T=59")
        }
        guard NetRunnerOTP.totp(secret: sha512Seed, date: Date(timeIntervalSince1970: 59), digits: 8, algorithm: .sha512) == "90693936" else {
            return fail("totp sha512 T=59")
        }

        // RFC 4648 base32 decode.
        guard NetRunnerOTP.base32Decode("JBSWY3DP") == Data("Hello".utf8) else { return fail("base32 decode") }
        guard NetRunnerOTP.base32Decode("GEZDGNBVGY3TQOJQ") == Data("1234567890".utf8) else { return fail("base32 digits") }
        guard NetRunnerOTP.base32Decode("!!invalid!!") == nil else { return fail("base32 should reject junk") }

        return Outcome(ok: true, summary: "TOTP PASS rfc4226+rfc6238")
        #else
        return Outcome(ok: false, summary: "TOTP simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "TOTP FAIL \(why)") }
}
#endif
