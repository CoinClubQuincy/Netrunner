import Foundation

// Standalone regression suite for the NetRunner Vault credential broker (product pillar 7).
// Synthetic secrets only. Compiled and run on its own by Scripts/netrunner_preflight.py:
//   swiftc Tools/NetRunnerVaultBroker.swift Tests/NetRunnerStandalone/NetRunnerVaultBrokerTests.swift

// A spy operator: records the raw secret it was handed (to prove the broker DOES pass it to the
// operator) and returns deterministic derived outputs (to prove the caller gets only those).
final class SpyOperator: VaultSecretOperator {
    var lastRaw: Data?
    var lastOperation: VaultOperation?
    func execute(_ operation: VaultOperation, rawSecret: Data, ref: VaultCredentialRef) throws -> VaultBrokerResult.Output {
        lastRaw = rawSecret
        lastOperation = operation
        switch operation {
        case .totpCode: return .totp("492817")
        case .sshAuthenticate: return .sessionHandle("sess-\(ref.id)")
        case .signChallenge(let challenge): return .signature(Data(challenge.reversed()))
        case .autofillPassword: return .injected(true)
        }
    }
}

struct FakeSource: VaultSecretSource {
    let secret: Data
    func rawSecret(for ref: VaultCredentialRef) throws -> Data { secret }
}

@main
enum NetRunnerVaultBrokerTests {
    static var passed = 0

    static func require(_ condition: Bool, _ name: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8))
            exit(1)
        }
        passed += 1
        print("PASS: " + name)
    }

    static func expectThrows(_ expected: VaultBrokerError, _ name: String, _ body: () throws -> Void) {
        do {
            _ = try body()
            require(false, name + " (expected throw, got success)")
        } catch let error as VaultBrokerError {
            require(error == expected, name + " (got \(error), wanted \(expected))")
        } catch {
            require(false, name + " (unexpected error \(error))")
        }
    }

    static let secret = Data("TOP-SECRET-SEED-Θ-do-not-leak".utf8)
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let future = Date(timeIntervalSince1970: 2_000_000)
    static let past = Date(timeIntervalSince1970: 500_000)

    static func makeBroker(_ spy: SpyOperator) -> NetRunnerVaultBroker {
        NetRunnerVaultBroker(source: FakeSource(secret: secret), secretOperator: spy, clock: { now })
    }

    static func main() {
        happyPathReturnsDerivedOutputNotSecret()
        receiptCarriesNoSecret()
        signatureIsNotTheKey()
        compartmentIsolationOnRequest()
        compartmentIsolationOnGrant()
        voiceFactorRejected()
        expiredGrantRejected()
        scopeRefMismatchRejected()
        scopeKindMismatchRejected()
        operationKindMismatchRejected()
        print("\nAll \(passed) NetRunner Vault broker checks passed.")
    }

    // 1. A TOTP request returns the derived code; the operator saw the raw seed; the caller did not.
    static func happyPathReturnsDerivedOutputNotSecret() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: "gh-totp", factor: .biometric, expiresAt: future)
        do {
            let result = try broker.perform(request, authorization: grant)
            require(result.output == .totp("492817"), "totp: derived code returned")
            require(spy.lastRaw == secret, "totp: operator received the raw seed")
            require(result.receipt.operation == "totp.code", "totp: receipt labels the operation")
            require(result.receipt.requester == "stella", "totp: receipt records the requester")
        } catch {
            require(false, "totp happy path threw \(error)")
        }
    }

    // 5. The receipt, encoded, contains no trace of the raw secret.
    static func receiptCarriesNoSecret() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "codex", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil, factor: .hardwareKey, expiresAt: future)
        do {
            let result = try broker.perform(request, authorization: grant)
            let json = String(data: try JSONEncoder().encode(result.receipt), encoding: .utf8) ?? ""
            require(!json.contains("TOP-SECRET"), "receipt: no secret material in encoded receipt")
            require(!json.contains("do-not-leak"), "receipt: no secret tail in encoded receipt")
        } catch {
            require(false, "receipt test threw \(error)")
        }
    }

    // 1b. A signature output is derived from the challenge, not equal to the private key.
    static func signatureIsNotTheKey() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "arc-ssh", compartment: .personal, kind: .sshPrivateKey, label: "ARC identity")
        let challenge = Data("challenge-bytes".utf8)
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .signChallenge(challenge), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey, scopeRefID: "arc-ssh", factor: .biometric, expiresAt: future)
        do {
            let result = try broker.perform(request, authorization: grant)
            if case .signature(let sig) = result.output {
                require(sig != secret, "signature: output is not the raw key")
                require(sig == Data(challenge.reversed()), "signature: output is derived from the challenge")
            } else {
                require(false, "signature: wrong output case")
            }
        } catch {
            require(false, "signature test threw \(error)")
        }
    }

    // 2. A request that names the wrong compartment for its ref is refused.
    static func compartmentIsolationOnRequest() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "biz-api", compartment: .bureauify, kind: .apiKey, label: "SAM.gov key")
        // Caller claims the personal compartment for a Bureauify credential.
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .autofillPassword(fieldToken: "f"), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .apiKey, scopeRefID: nil, factor: .biometric, expiresAt: future)
        expectThrows(.compartmentMismatch, "compartment: request compartment must match ref") {
            _ = try broker.perform(request, authorization: grant)
        }
        require(spy.lastRaw == nil, "compartment: no secret fetched on refusal")
    }

    // 2b. A grant scoped to a different compartment than the ref is refused.
    static func compartmentIsolationOnGrant() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "xdc-pw", compartment: .xdc, kind: .password, label: "XDC login")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .autofillPassword(fieldToken: "f"), requestedCompartment: .xdc)
        // Grant is for personal, but the ref is XDC.
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .password, scopeRefID: nil, factor: .biometric, expiresAt: future)
        expectThrows(.compartmentMismatch, "compartment: grant compartment must match ref") {
            _ = try broker.perform(request, authorization: grant)
        }
        require(spy.lastRaw == nil, "compartment(grant): no secret fetched on refusal")
    }

    // 3. Voice is never sufficient authentication.
    static func voiceFactorRejected() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil, factor: .voice, expiresAt: future)
        expectThrows(.weakFactor, "factor: voice is rejected") {
            _ = try broker.perform(request, authorization: grant)
        }
        require(spy.lastRaw == nil, "factor: no secret fetched on weak factor")
    }

    // 3b. An expired grant is refused.
    static func expiredGrantRejected() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil, factor: .biometric, expiresAt: past)
        expectThrows(.expired, "grant: expired grant is rejected") {
            _ = try broker.perform(request, authorization: grant)
        }
    }

    // 3c. A grant for a different exact ref is refused.
    static func scopeRefMismatchRejected() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: "some-other-totp", factor: .biometric, expiresAt: future)
        expectThrows(.scopeRefMismatch, "scope: grant for a different ref is rejected") {
            _ = try broker.perform(request, authorization: grant)
        }
    }

    // 3d. A grant for a different secret kind is refused.
    static func scopeKindMismatchRejected() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        let ref = VaultCredentialRef(id: "gh-totp", compartment: .personal, kind: .totpSeed, label: "GitHub 2FA")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .password, scopeRefID: nil, factor: .biometric, expiresAt: future)
        expectThrows(.scopeKindMismatch, "scope: grant for a different kind is rejected") {
            _ = try broker.perform(request, authorization: grant)
        }
    }

    // 4. An operation that does not apply to the secret kind is refused.
    static func operationKindMismatchRejected() {
        let spy = SpyOperator()
        let broker = makeBroker(spy)
        // A TOTP operation against an SSH key ref. Grant matches the ref kind so we reach the op check.
        let ref = VaultCredentialRef(id: "arc-ssh", compartment: .personal, kind: .sshPrivateKey, label: "ARC identity")
        let request = VaultOperationRequest(requester: "stella", ref: ref, operation: .totpCode(at: now), requestedCompartment: .personal)
        let grant = VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey, scopeRefID: "arc-ssh", factor: .biometric, expiresAt: future)
        expectThrows(.operationNotPermittedForKind, "operation: totp on an ssh key is rejected") {
            _ = try broker.perform(request, authorization: grant)
        }
    }
}
