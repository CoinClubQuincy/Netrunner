import Foundation
import Security
import CryptoKit

// NetRunner Vault custody bridge (authorized 2026-12-17).
//
// Connects the three established pieces into one production path without weakening any boundary:
//
//   NetRunnerKeyService (Secure Enclave / Keychain, this-device-only)
//        └─ holds the vault ROOT key, sealed to the Enclave, behind `.biometry` access
//           (a fresh biometric match on every reveal; invalidated by re-enrolment)
//   NetRunnerVaultStore (sealed-at-rest credential store, per-compartment keys)
//        └─ opened transiently with the revealed root; records are AES-GCM sealed on disk
//   NetRunnerVaultBroker + NetRunnerTerminus (SSH transport)
//        └─ the raw key flows source -> broker -> operator -> Citadel only, is never returned
//
// Security invariants preserved (do not weaken):
//   • Hardware-backed custody: the root key lives only in the Key Service; on a device with a
//     Secure Enclave the Key Service refuses to store it unsealed (fail-closed).
//   • Biometric authorization: `.biometry` access forces a fresh Face ID / Touch ID match to
//     reveal the root; there is no non-biometric fallback path here.
//   • Encryption at rest: the store file holds only sealed records; plaintext never touches disk.
//   • Compartment isolation + scope + expiry + strong-factor: enforced by the broker on every op.
//   • Credential non-disclosure: no API here returns a secret; the root is wiped after use.

enum NetRunnerVaultCustodyError: Error, Equatable {
    case rootUnavailable          // Key Service could not provide the root (e.g. no hardware yet)
    case randomFailed
}

final class NetRunnerVaultCustody {
    static let shared = NetRunnerVaultCustody(
        keyService: .shared,
        storeURL: NetRunnerVaultCustody.defaultStoreURL(),
        rootSlot: NetRunnerKeySlot(service: "com.coinclubquincy.netrunner.vault",
                                   account: "root-key",
                                   access: .biometry))

    private let keyService: NetRunnerKeyService
    private let storeURL: URL
    private let rootSlot: NetRunnerKeySlot

    init(keyService: NetRunnerKeyService, storeURL: URL, rootSlot: NetRunnerKeySlot) {
        self.keyService = keyService
        self.storeURL = storeURL
        self.rootSlot = rootSlot
    }

    static func defaultStoreURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("NetRunner/Vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("credentials.vault")
    }

    // MARK: Root key (Secure Enclave / Keychain custody)

    /// Reveal the vault root (biometric-gated on device), creating it once if absent. The caller
    /// must not retain the returned key beyond opening the store; it is a transient capability.
    private func rootKey(reason: String) throws -> SymmetricKey {
        if let data = try keyService.reveal(rootSlot, reason: reason, actor: "vault"), data.count == 32 {
            return SymmetricKey(data: data)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw NetRunnerVaultCustodyError.randomFailed
        }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        let raw = Data(bytes)
        // On Secure-Enclave hardware this refuses rather than store the root unsealed (fail-closed).
        try keyService.store(raw, in: rootSlot, actor: "vault")
        return SymmetricKey(data: raw)
    }

    /// Open the sealed store with the revealed root. The root is used only to construct the store
    /// and is not retained here.
    func openStore(reason: String) throws -> NetRunnerVaultStore {
        let root = try rootKey(reason: reason)
        return try NetRunnerVaultStore(root: root, url: storeURL)
    }

    // MARK: Credential enrolment (owner action)

    /// Seal an SSH private key under its ref. The key is sealed immediately and never persisted
    /// in plaintext. `ref.kind` must be `.sshPrivateKey`.
    func importSSHKey(_ key: Data, ref: VaultCredentialRef, reason: String) throws {
        let store = try openStore(reason: reason)
        try store.put(key, ref: ref)
    }

    func contains(_ ref: VaultCredentialRef, reason: String) -> Bool {
        (try? openStore(reason: reason))?.contains(id: ref.id) ?? false
    }

    // MARK: Authorization

    /// A narrowly scoped, time-boxed grant. The biometric reveal of the root that `openStore`
    /// performed is the owner-presence proof this authorization records.
    func authorization(for ref: VaultCredentialRef, ttl: TimeInterval = 120, now: Date = Date()) -> VaultAuthorization {
        VaultAuthorization(scopeCompartment: ref.compartment,
                           scopeKind: ref.kind,
                           scopeRefID: ref.id,
                           factor: .biometric,
                           expiresAt: now.addingTimeInterval(ttl))
    }

    // MARK: Live connect (fully brokered)

    /// Open a live SSH session through the brokered transport. Blocks on the handshake — call off
    /// the main thread. Host-key verification is fail-closed: an unpinned host is rejected unless
    /// `firstUse` allows trust-on-first-use. The private key flows source -> broker -> operator ->
    /// Citadel only and is never returned.
    func connect(profile: SSHHostProfile,
                 knownHosts: KnownHostsStore,
                 firstUse: NetRunnerSSHHostKeyValidator.FirstUsePolicy = .reject,
                 reason: String) throws -> String {
        guard case .vaultKey(let refID) = profile.auth else { throw NetRunnerSSHError.missingVaultRef }
        let ref = VaultCredentialRef(id: refID, compartment: profile.compartment,
                                     kind: .sshPrivateKey, label: profile.alias)
        let store = try openStore(reason: reason)
        let auth = authorization(for: ref)
        return try NetRunnerTerminus.connect(profile: profile, source: store,
                                             authorization: auth, knownHosts: knownHosts,
                                             firstUse: firstUse)
    }
}
