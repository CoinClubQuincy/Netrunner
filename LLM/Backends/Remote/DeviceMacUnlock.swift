import Foundation
import CryptoKit

// MARK: - Device half of the biometric Mac unlock (NetRunnerMacUnlock)
//
// Counterpart to the Mac-side SealedChannelService /v1/unlock routes. Enrollment sends the Mac an
// encrypted-password blob; unlock sends a short-lived, host-bound authorization sealed to the
// stable pairing key. Both travel inside an HPKE-sealed gateway request.
//
// Security invariants (mirroring NetRunnerMacUnlock):
//   * Stella and agents reach only `requestUnlock(macID:requestedBy:)`, which carries NO key and
//     triggers a biometric prompt. They never receive the password or the phone key.
//   * Only a biometric-released phone key can authorize (UnlockKeyCustodian.releaseKey). A device
//     without a passed biometric cannot produce an authorization.
//   * Authorizations are host-bound, time-boxed and single-use (fresh nonce per request).
//
// The wire-building (enrollmentWire / unlockWire) is pure and unit-tested against the Mac decoder.
// The custody and transport — LAContext biometric, Secure Enclave key storage, and the live gateway
// send — are hardware/environment-gated, behind injectable seams, and labeled: physical unlock
// acceptance (device biometric -> Mac types the password at the login window) remains outstanding.

/// Biometric-gated custody of the enrolled phone key. The production implementation prompts Face ID
/// / Touch ID (LAContext) and holds the key in the Secure Enclave via NetRunnerKeyService; it is
/// hardware-gated and recorded in the native-build register. Behind this protocol so the unlock
/// protocol path compiles and is testable without hardware.
protocol UnlockKeyCustodian: Sendable {
    /// Persist the phone key produced at enrollment, biometric-gated and excluded from sync/backup.
    func enroll(phoneKey: SymmetricKey, macID: String) throws
    /// Release the phone key after a successful biometric check. Throws if biometric fails or none
    /// is enrolled — never returns a key without a passed biometric.
    func releaseKey(macID: String, reason: String) async throws -> SymmetricKey
}

enum DeviceMacUnlockError: Error, Equatable {
    case notPaired            // no stored GatewayCredentials / no live route for this Mac
    case refused(Int, String) // the Mac declined (status + reason)
}

struct DeviceMacUnlock: Sendable {
    let custodian: UnlockKeyCustodian
    /// Resolves the live gateway ROOT (not …/v1) for a paired Mac. Injected; defaults are wired by
    /// the app surface (LAN discovery). Returns nil when the Mac is not reachable.
    var rootFor: @Sendable (_ macID: String) async -> URL?
    /// Loads stored pairing credentials for a Mac. Overridable for tests.
    var credentialsFor: @Sendable (_ macID: String) -> GatewayCredentials? = { GatewayCredentialVault.load(macID: $0) }
    var now: @Sendable () -> Date = { Date() }
    var authLifetime: TimeInterval = 30

    // MARK: Pure wire building (unit-tested against the Mac decoder)

    /// Run enrollment locally and produce the phone key to store plus the enrollment request body.
    /// The password is consumed by NetRunnerMacUnlock.enroll and not retained here.
    func enrollmentWire(password: Data) throws -> (phoneKey: SymmetricKey, body: Data) {
        let (phoneKey, macBlob) = try NetRunnerMacUnlock.enroll(password: password)
        let body = try JSONSerialization.data(withJSONObject: MacUnlockWire.encodeEnrollBlob(macBlob))
        return (phoneKey, body)
    }

    /// Build the unlock request body: derive the stable pairing unlock key, seal the (biometric-
    /// released) phone key to it host-bound and time-boxed, and encode it for the Mac.
    func unlockWire(credentials: GatewayCredentials, phoneKey: SymmetricKey,
                    nonce: String, expiresAt: Date) throws -> Data {
        let unlockKey = try GatewayChannel.unlockKey(selfPrivate: credentials.deviceKey,
                                                     peerPublic: credentials.macPublicKey,
                                                     macID: credentials.macID, deviceID: credentials.deviceID)
        let auth = try NetRunnerMacUnlock.authorize(phoneKey: .released(phoneKey, biometricOK: true),
                                                    sessionKey: unlockKey, macID: credentials.macID,
                                                    deviceID: credentials.deviceID, nonce: nonce, expiresAt: expiresAt)
        return try JSONSerialization.data(withJSONObject: MacUnlockWire.encodeAuthorization(auth))
    }

    // MARK: Transport (live gateway; hardware/environment-gated)

    /// Enroll this Mac: the owner enters the Mac password once. Stores the phone key biometric-gated
    /// and sends the Mac its encrypted blob over the sealed channel.
    func enroll(password: Data, macID: String) async throws {
        guard let creds = credentialsFor(macID), let root = await rootFor(macID) else {
            throw DeviceMacUnlockError.notPaired
        }
        let (phoneKey, body) = try enrollmentWire(password: password)
        try custodian.enroll(phoneKey: phoneKey, macID: macID)
        try await post("/v1/unlock/enroll", body: body, root: root, credentials: creds)
    }

    /// Request an unlock. Triggers a biometric prompt to release the phone key, authorizes, and
    /// sends it. Carries no key to the caller; the Mac resolves and types the password itself.
    func requestUnlock(macID: String, requestedBy: String) async throws {
        guard let creds = credentialsFor(macID), let root = await rootFor(macID) else {
            throw DeviceMacUnlockError.notPaired
        }
        let phoneKey = try await custodian.releaseKey(macID: macID, reason: "Unlock your Mac")
        let body = try unlockWire(credentials: creds, phoneKey: phoneKey,
                                  nonce: UUID().uuidString, expiresAt: now().addingTimeInterval(authLifetime))
        try await post("/v1/unlock", body: body, root: root, credentials: creds)
    }

    private func post(_ path: String, body: Data, root: URL, credentials: GatewayCredentials) async throws {
        let client = GatewayClient(root: root, credentials: credentials)
        let resp = try await client.send("POST", path, body: body, timeout: 15)
        guard resp.status == 200 else {
            throw DeviceMacUnlockError.refused(resp.status, (resp.json?["error"] as? String) ?? "")
        }
    }
}

/// Production custody of the enrolled phone key: held by the NetRunner Key Service with `.biometry`
/// access, so every release requires a fresh Face ID / Touch ID match (hardware-gated). Nothing
/// here returns a key without that match; a stolen, locked device cannot release it.
struct KeychainBiometricCustodian: UnlockKeyCustodian {
    private static let service = "ai.phoneclaw.unlock.phoneKey"
    private func slot(_ macID: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: Self.service, account: macID, access: .biometry)
    }
    func enroll(phoneKey: SymmetricKey, macID: String) throws {
        let raw = phoneKey.withUnsafeBytes { Data($0) }
        try NetRunnerKeyService.shared.store(raw, in: slot(macID), actor: "unlock")
    }
    func releaseKey(macID: String, reason: String) async throws -> SymmetricKey {
        guard let raw = try NetRunnerKeyService.shared.reveal(slot(macID), reason: reason, actor: "unlock") else {
            throw DeviceMacUnlockError.notPaired
        }
        return SymmetricKey(data: raw)
    }
}
