import Foundation
import CryptoKit

// Standalone suite for the persistent encrypted Vault store: seal-at-rest, persist/reload,
// metadata-only listing, cross-compartment refusal, deletion, and the end-to-end broker path
// (store -> broker -> TOTP operator). Uses a temp file + synthetic secrets.
// Compiled with NetRunnerVaultBroker.swift, NetRunnerVaultCrypto.swift, NetRunnerTOTP.swift,
// NetRunnerVaultStore.swift.

@main
enum NetRunnerVaultStoreTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func tmp() -> URL {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp", isDirectory: true)
        return base.appendingPathComponent("nr-vault-\(UUID().uuidString).json")
    }

    static func main() {
        persistReloadAndFetch()
        listingHasNoSecret()
        crossCompartmentRefused()
        sealedAtRest()
        deletion()
        brokerThroughStore()
        print("\nAll \(passed) NetRunner Vault-store checks passed.")
    }

    static let root = SymmetricKey(size: .bits256)

    static func persistReloadAndFetch() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let ref = VaultCredentialRef(id: "gh-pw", compartment: .personal, kind: .password, label: "GitHub")
        let secret = Data("s3cr3t".utf8)
        let writer = try! NetRunnerVaultStore(root: root, url: url)
        try! writer.put(secret, ref: ref)   // put() persists synchronously
        // Reload from disk with a fresh instance (same root).
        let reloaded = try! NetRunnerVaultStore(root: root, url: url)
        require(reloaded.contains(id: "gh-pw"), "store: record survives reload")
        require(try! reloaded.rawSecret(for: ref) == secret, "store: secret decrypts after reload")
    }

    static func listingHasNoSecret() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try! NetRunnerVaultStore(root: root, url: url)
        let ref = VaultCredentialRef(id: "api", compartment: .bureauify, kind: .apiKey, label: "Service API")
        try! store.put(Data("AKIA-not-real".utf8), ref: ref)
        let listed = store.refs()
        require(listed.count == 1 && listed[0].id == "api" && listed[0].label == "Service API",
                "store: listing exposes metadata only")
    }

    static func crossCompartmentRefused() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try! NetRunnerVaultStore(root: root, url: url)
        let personalRef = VaultCredentialRef(id: "x", compartment: .personal, kind: .password, label: "p")
        try! store.put(Data("pw".utf8), ref: personalRef)
        // Ask for the same id but claiming a different compartment.
        let spoof = VaultCredentialRef(id: "x", compartment: .xdc, kind: .password, label: "p")
        var threw = false
        do { _ = try store.rawSecret(for: spoof) } catch { threw = true }
        require(threw, "store: a compartment-mismatched fetch is refused")
    }

    static func sealedAtRest() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try! NetRunnerVaultStore(root: root, url: url)
        try! store.put(Data("PLAINTEXT-MARKER".utf8), ref: VaultCredentialRef(id: "m", compartment: .personal, kind: .password, label: "m"))
        let onDisk = try! Data(contentsOf: url)
        require(onDisk.range(of: Data("PLAINTEXT-MARKER".utf8)) == nil, "store: plaintext never appears on disk")
        // A different root cannot open the file's secrets.
        let other = try! NetRunnerVaultStore(root: SymmetricKey(size: .bits256), url: url)
        var threw = false
        do { _ = try other.rawSecret(for: VaultCredentialRef(id: "m", compartment: .personal, kind: .password, label: "m")) } catch { threw = true }
        require(threw, "store: a different root cannot decrypt the stored secret")
    }

    static func deletion() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try! NetRunnerVaultStore(root: root, url: url)
        let ref = VaultCredentialRef(id: "d", compartment: .personal, kind: .password, label: "d")
        try! store.put(Data("x".utf8), ref: ref)
        try! store.remove(id: "d")
        require(!store.contains(id: "d"), "store: removal deletes the record")
        let reloaded = try! NetRunnerVaultStore(root: root, url: url)
        require(!reloaded.contains(id: "d"), "store: removal persists across reload")
    }

    static func brokerThroughStore() {
        let url = tmp(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try! NetRunnerVaultStore(root: root, url: url)
        // Store the RFC TOTP seed; broker + operator return the code at T=59 (-> "287082").
        let ref = VaultCredentialRef(id: "totp", compartment: .personal, kind: .totpSeed, label: "2FA")
        try! store.put(Data("12345678901234567890".utf8), ref: ref)
        let broker = NetRunnerVaultBroker(source: store, secretOperator: NetRunnerTOTPOperator(),
                                          clock: { Date(timeIntervalSince1970: 59) })
        let request = VaultOperationRequest(requester: "stella", ref: ref,
                                            operation: .totpCode(at: Date(timeIntervalSince1970: 59)),
                                            requestedCompartment: .personal)
        let auth = VaultAuthorization(scopeCompartment: .personal, scopeKind: .totpSeed, scopeRefID: nil,
                                      factor: .biometric, expiresAt: Date(timeIntervalSince1970: 100))
        let result = try! broker.perform(request, authorization: auth)
        require(result.output == .totp("287082"), "store+broker: Stella gets a TOTP code sourced from the encrypted store")
    }
}
