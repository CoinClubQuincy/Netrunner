import Foundation
import CryptoKit

// NetRunner — biometric-authorized Mac unlock (pure CryptoKit protocol core).
//
// Independent implementation of the DOCUMENTED Yosei separation (no proprietary source used):
//   * Enrollment: the owner enters the Mac password once. The Mac keeps an ENCRYPTED
//     representation of it (`macBlob`); the phone keeps the decryption key (`phoneKey`),
//     biometric-gated and excluded from sync/backup. Neither side alone yields the password.
//   * Unlock: owner biometric releases the phone key; the phone sends it to the Mac SEALED to
//     the paired session (host-bound), short-lived and replay-resistant. The Mac opens it,
//     decrypts its own credential, types it at the lock screen, and discards it.
//
// Security invariants encoded here:
//   * Stella/agents never receive the password or the phone key. There is NO API returning the
//     password to a requester — `resolve` runs on the Mac side and hands the password only to
//     the Mac's lock-screen entry. A `MacUnlockRequest` from Stella carries no key material.
//   * Voice/an agent request cannot produce an authorization; only a biometric-released phone
//     key can (`PhoneUnlockKey.released(_:biometricOK:)`). A stolen device without biometric
//     cannot authorize.
//   * Authorizations are host-bound (AAD = macID|deviceID|nonce|expiry), time-boxed, and
//     single-use (seen-nonce set). Revoked devices and biometric-enrollment changes are refused.
//
// The platform glue — LocalAuthentication/LAContext biometric prompt, Secure Enclave /
// SecAccessControl(biometryCurrentSet) key custody, Wake-for-Network / power management, macOS
// Screen Sharing login recovery, MacGateway lifecycle supervision — is app-target and recorded
// in the native-build register. This file is the verifiable protocol beneath it.
//
// Pure Foundation + CryptoKit; compiled and unit-tested on its own by netrunner_preflight.py.

public enum MacUnlockError: Error, Equatable {
    case biometricRequired     // phone key not released (biometric failed / device theft)
    case expired
    case hostMismatch
    case deviceRevoked
    case replayed
    case authentication        // tamper / wrong session key / wrong host AAD
}

/// The phone's biometric-gated wrapping key. `.released` yields a usable key only when the
/// platform biometric check passed; otherwise the key is withheld.
public struct PhoneUnlockKey: Sendable {
    public let key: SymmetricKey?
    public static func released(_ key: SymmetricKey, biometricOK: Bool) -> PhoneUnlockKey {
        PhoneUnlockKey(key: biometricOK ? key : nil)
    }
}

/// A short-lived, host-bound, single-use unlock authorization produced by the phone and opened
/// only by the paired Mac.
public struct MacUnlockAuthorization: Equatable, Sendable {
    public let macID: String
    public let deviceID: String
    public let nonce: String
    public let expiresAt: Date
    public let sealedKey: Data   // the phone wrapping key, sealed to the paired session
}

/// Stella (or an agent) may ask for an unlock; the request carries NO key or password.
public struct MacUnlockRequest: Equatable, Sendable {
    public let macID: String
    public let requestedBy: String   // "stella", an agent id, or "owner"
    public init(macID: String, requestedBy: String) { self.macID = macID; self.requestedBy = requestedBy }
}

public enum NetRunnerMacUnlock {
    // MARK: Enrollment (phone, once)

    /// Produce the phone wrapping key and the Mac's encrypted credential blob. The password is
    /// consumed here and not retained; the returned key is what the phone stores biometric-gated.
    public static func enroll(password: Data) throws -> (phoneKey: SymmetricKey, macBlob: Data) {
        let key = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(password, using: key)
        guard let combined = box.combined else { throw MacUnlockError.authentication }
        return (key, combined)
    }

    private static func aad(_ macID: String, _ deviceID: String, _ nonce: String, _ expiresAt: Date) -> Data {
        Data("\(macID)|\(deviceID)|\(nonce)|\(Int(expiresAt.timeIntervalSince1970))".utf8)
    }

    // MARK: Authorize (phone, per unlock)

    /// Seal the phone key to the paired session, host-bound and time-boxed. Requires a
    /// biometric-released key; a withheld key (theft / failed biometric) throws.
    public static func authorize(phoneKey: PhoneUnlockKey, sessionKey: SymmetricKey,
                                 macID: String, deviceID: String, nonce: String, expiresAt: Date) throws -> MacUnlockAuthorization {
        guard let wrapping = phoneKey.key else { throw MacUnlockError.biometricRequired }
        let raw = wrapping.withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(raw, using: sessionKey,
                                   authenticating: aad(macID, deviceID, nonce, expiresAt))
        guard let sealed = box.combined else { throw MacUnlockError.authentication }
        return MacUnlockAuthorization(macID: macID, deviceID: deviceID, nonce: nonce,
                                      expiresAt: expiresAt, sealedKey: sealed)
    }

    // MARK: Resolve (Mac, per unlock) — returns the password only to the Mac's own entry

    /// Open an authorization on the Mac and recover the password to type. Enforces expiry, host
    /// binding, device revocation and single-use (replay). `seenNonces` is mutated to record use.
    public static func resolve(_ auth: MacUnlockAuthorization, macBlob: Data, sessionKey: SymmetricKey,
                               now: Date, expectedMacID: String, revokedDevices: Set<String>,
                               seenNonces: inout Set<String>) throws -> Data {
        if now > auth.expiresAt { throw MacUnlockError.expired }
        if auth.macID != expectedMacID { throw MacUnlockError.hostMismatch }
        if revokedDevices.contains(auth.deviceID) { throw MacUnlockError.deviceRevoked }
        if seenNonces.contains(auth.nonce) { throw MacUnlockError.replayed }

        // Open the sealed phone key (AAD re-binds host/nonce/expiry; tamper or wrong host fails).
        let wrapping: SymmetricKey
        do {
            let box = try AES.GCM.SealedBox(combined: auth.sealedKey)
            let raw = try AES.GCM.open(box, using: sessionKey,
                                       authenticating: aad(auth.macID, auth.deviceID, auth.nonce, auth.expiresAt))
            wrapping = SymmetricKey(data: raw)
        } catch { throw MacUnlockError.authentication }

        // Decrypt the Mac's own credential blob.
        let password: Data
        do {
            let box = try AES.GCM.SealedBox(combined: macBlob)
            password = try AES.GCM.open(box, using: wrapping)
        } catch { throw MacUnlockError.authentication }

        seenNonces.insert(auth.nonce)   // single-use: record only after full success
        return password
    }
}
