#if DEBUG
import Foundation
import CryptoKit

// Vault credential bridge — functional self-test (DEBUG + simulator only).
//
// Proves the production credential path end to end without a live host or biometric UI:
// a NetRunnerKeyService-rooted NetRunnerVaultStore delivers the EXACT sealed secret to the
// operator ONLY through the broker and ONLY under a valid, strongly-authorized, unexpired,
// correctly-scoped grant — and that the secret never appears in plaintext on disk.
//
// To stay fully automated it uses a unique, disposable root slot with `.whenUnlocked` access
// (production uses `.biometry`, which is platform-enforced and asserted separately as config);
// everything else is the real path: real Key Service, real sealed store, real broker.
enum NetRunnerVaultBridgeSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    /// Returns SHA-256 of whatever raw secret the broker hands it — a witness that the exact
    /// sealed bytes traversed source -> broker -> operator.
    private struct DigestOperator: VaultSecretOperator {
        func execute(_ operation: VaultOperation, rawSecret: Data, ref: VaultCredentialRef) throws -> VaultBrokerResult.Output {
            .signature(Data(SHA256.hash(data: rawSecret)))
        }
    }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let tag = String(UUID().uuidString.prefix(8))
        let slot = NetRunnerKeySlot(service: "com.coinclubquincy.netrunner.vaulttest",
                                    account: "root-\(tag)", access: .whenUnlocked)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vaultbridge-\(tag).vault")
        let custody = NetRunnerVaultCustody(keyService: .shared, storeURL: url, rootSlot: slot)
        defer {
            try? NetRunnerKeyService.shared.forget(slot, actor: "vaulttest")
            try? FileManager.default.removeItem(at: url)
        }

        do {
            let ref = VaultCredentialRef(id: "ssh-selftest-\(tag)", compartment: .personal,
                                         kind: .sshPrivateKey, label: "self-test")
            // A stand-in private key: distinctive bytes so the at-rest and round-trip checks bite.
            var keyBytes = Data(count: 96)
            keyBytes.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 96, $0.baseAddress!) }

            // Enrol: sealed into the SE-rooted store.
            try custody.importSSHKey(keyBytes, ref: ref, reason: "self-test")

            // Re-open (re-reveals the root) -> persistence + custody round-trip.
            let store = try custody.openStore(reason: "self-test")
            guard store.contains(id: ref.id) else { return fail("enrolled key not found after reopen") }
            guard NetRunnerKeyService.shared.contains(slot) else { return fail("root not in Key Service") }

            let broker = NetRunnerVaultBroker(source: store, secretOperator: DigestOperator())
            let request = VaultOperationRequest(requester: "self-test", ref: ref,
                                                operation: .signChallenge(Data("probe".utf8)),
                                                requestedCompartment: .personal)
            let expected = Data(SHA256.hash(data: keyBytes))

            // Valid grant -> the exact sealed bytes reach the operator via the broker.
            let good = VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey,
                                          scopeRefID: ref.id, factor: .biometric,
                                          expiresAt: Date().addingTimeInterval(120))
            let result = try broker.perform(request, authorization: good)
            guard case .signature(let sig) = result.output, sig == expected else {
                return fail("key did not round-trip through the SE-rooted store + broker")
            }

            // Fail-closed negatives — each must throw the specific broker error.
            guard threw(.weakFactor, {
                try broker.perform(request, authorization: auth(good, factor: .voice))
            }) else { return fail("weak factor not rejected") }

            guard threw(.expired, {
                try broker.perform(request, authorization:
                    VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey,
                                       scopeRefID: ref.id, factor: .biometric,
                                       expiresAt: Date().addingTimeInterval(-1)))
            }) else { return fail("expired grant not rejected") }

            guard threw(.compartmentMismatch, {
                try broker.perform(request, authorization:
                    VaultAuthorization(scopeCompartment: .bureauify, scopeKind: .sshPrivateKey,
                                       scopeRefID: ref.id, factor: .biometric,
                                       expiresAt: Date().addingTimeInterval(120)))
            }) else { return fail("cross-compartment grant not rejected") }

            guard threw(.scopeRefMismatch, {
                try broker.perform(request, authorization:
                    VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey,
                                       scopeRefID: "some-other-ref", factor: .biometric,
                                       expiresAt: Date().addingTimeInterval(120)))
            }) else { return fail("out-of-scope ref not rejected") }

            // Encryption at rest: the plaintext key must not appear in the on-disk vault file.
            let onDisk = (try? Data(contentsOf: url)) ?? Data()
            guard !onDisk.isEmpty, onDisk.range(of: keyBytes) == nil else {
                return fail("plaintext secret present at rest")
            }

            return Outcome(ok: true, summary: "VAULT PASS bridge+brokered+atrest")
        } catch {
            return fail("error \(error)")
        }
        #else
        return Outcome(ok: false, summary: "VAULT simulator only")
        #endif
    }

    private static func auth(_ base: VaultAuthorization, factor: VaultFactor) -> VaultAuthorization {
        VaultAuthorization(scopeCompartment: base.scopeCompartment, scopeKind: base.scopeKind,
                           scopeRefID: base.scopeRefID, factor: factor, expiresAt: base.expiresAt)
    }

    private static func threw(_ expected: VaultBrokerError, _ body: () throws -> Void) -> Bool {
        do { try body(); return false }
        catch let e as VaultBrokerError { return e == expected }
        catch { return false }
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "VAULT FAIL \(why)") }
}
#endif
