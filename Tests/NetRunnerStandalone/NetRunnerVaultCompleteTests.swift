import Foundation
import CryptoKit

// Standalone regression suite completing the Vault pillar: RFC 4226 HOTP / RFC 6238 TOTP against
// the published test vectors, base32 decoding, cryptographic compartment isolation, and the full
// broker -> TOTP-operator path (Stella gets a code; the seed never leaves the Vault; the receipt
// carries no secret). Compiled with NetRunnerVaultBroker.swift, NetRunnerTOTP.swift and
// NetRunnerVaultCrypto.swift. Synthetic seeds only (the RFC test seeds).

private struct SeedSource: VaultSecretSource {
    let seed: Data
    func rawSecret(for ref: VaultCredentialRef) throws -> Data { seed }
}

@main
enum NetRunnerVaultCompleteTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    // RFC test seed "12345678901234567890".
    static let rfcSeed = Data("12345678901234567890".utf8)

    static func main() {
        hotpVectors()
        totpVectors()
        base32()
        compartmentIsolation()
        brokerTotpEndToEnd()
        print("\nAll \(passed) NetRunner Vault-complete checks passed.")
    }

    static func hotpVectors() {
        // RFC 4226 Appendix D, 6-digit, SHA1.
        let expected = ["755224", "287082", "359152", "969429", "338314",
                        "254676", "287922", "162583", "399871", "520489"]
        for (c, want) in expected.enumerated() {
            let got = NetRunnerOTP.hotp(secret: rfcSeed, counter: UInt64(c), digits: 6, algorithm: .sha1)
            require(got == want, "hotp: counter \(c) -> \(want)")
        }
    }

    static func totpVectors() {
        // RFC 6238 Appendix B, 8-digit, SHA1.
        let cases: [(TimeInterval, String)] = [
            (59, "94287082"), (1111111109, "07081804"), (1111111111, "14050471"),
            (1234567890, "89005924"), (2000000000, "69279037")
        ]
        for (t, want) in cases {
            let got = NetRunnerOTP.totp(secret: rfcSeed, date: Date(timeIntervalSince1970: t),
                                        period: 30, digits: 8, algorithm: .sha1)
            require(got == want, "totp: T=\(Int(t)) -> \(want)")
        }
    }

    static func base32() {
        // "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" is base32 of the RFC seed.
        let decoded = NetRunnerOTP.base32Decode("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
        require(decoded == rfcSeed, "base32: decodes the RFC seed")
        require(NetRunnerOTP.base32Decode("!!!!") == nil, "base32: rejects invalid input")
    }

    static func compartmentIsolation() {
        let root = SymmetricKey(size: .bits256)
        let plaintext = Data("super-secret-api-key".utf8)
        // Seal under each compartment; it opens only under the same compartment.
        for sealing in VaultCompartment.allCases {
            let ct = try! NetRunnerVaultCrypto.seal(plaintext, root: root, compartment: sealing)
            require((try? NetRunnerVaultCrypto.open(ct, root: root, compartment: sealing)) == plaintext,
                    "crypto: \(sealing.rawValue) opens its own ciphertext")
            for other in VaultCompartment.allCases where other != sealing {
                require((try? NetRunnerVaultCrypto.open(ct, root: root, compartment: other)) == nil,
                        "crypto: \(other.rawValue) cannot open \(sealing.rawValue)'s ciphertext")
            }
        }
        // A different root yields different keys: cross-root open also fails.
        let ct = try! NetRunnerVaultCrypto.seal(plaintext, root: root, compartment: .personal)
        require((try? NetRunnerVaultCrypto.open(ct, root: SymmetricKey(size: .bits256), compartment: .personal)) == nil,
                "crypto: a different root cannot open the ciphertext")
    }

    static func brokerTotpEndToEnd() {
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let broker = NetRunnerVaultBroker(source: SeedSource(seed: rfcSeed),
                                          secretOperator: NetRunnerTOTPOperator(),
                                          clock: { Date(timeIntervalSince1970: 59) })
        // TOTP at T=59, period 30 -> counter 1 -> 6-digit HOTP = "287082".
        let request = VaultOperationRequest(requester: "stella", ref: ref,
                                            operation: .totpCode(at: Date(timeIntervalSince1970: 59)),
                                            requestedCompartment: .personal)
        let auth = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil,
                                      factor: .biometric, expiresAt: Date(timeIntervalSince1970: 100))
        let result = try! broker.perform(request, authorization: auth)
        require(result.output == .totp("287082"), "broker: returns the TOTP code to Stella")
        require(result.receipt.refID == "gh-totp", "broker: receipt names the ref")
        require(result.receipt.requester == "stella", "broker: receipt names the requester")

        // Voice factor must be refused (voice is never authentication).
        let voiceAuth = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil,
                                           factor: .voice, expiresAt: Date(timeIntervalSince1970: 100))
        var refused = false
        do { _ = try broker.perform(request, authorization: voiceAuth) }
        catch VaultBrokerError.weakFactor { refused = true } catch {}
        require(refused, "broker: voice factor refused for a credential operation")
    }
}
