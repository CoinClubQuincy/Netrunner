import Foundation
import CryptoKit

// Shared on-wire JSON for the biometric Mac-unlock protocol, used by BOTH halves: the device
// (DeviceMacUnlock) encodes an authorization / enrollment blob; the Mac (SealedChannelService
// /v1/unlock routes) decodes them. One definition, symlinked into the MacGateway package, so the
// two sides cannot drift. MacUnlockAuthorization holds raw Data, hence the base64 fields.
//
// Carries no key or password in the clear: an enrollment blob is the AES-GCM-encrypted password
// (useless without a biometric-released phone key), and an authorization is the phone key sealed to
// the pairing. Both travel only inside an HPKE-sealed gateway request.

enum MacUnlockWire {
    static func decodeAuthorization(_ data: Data) -> MacUnlockAuthorization? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let macID = obj["mac_id"] as? String,
              let deviceID = obj["device_id"] as? String,
              let nonce = obj["nonce"] as? String,
              let expires = obj["expires_at"] as? Double,
              let sealedB64 = obj["sealed_key"] as? String,
              let sealed = Data(base64Encoded: sealedB64) else { return nil }
        return MacUnlockAuthorization(macID: macID, deviceID: deviceID, nonce: nonce,
                                      expiresAt: Date(timeIntervalSince1970: expires), sealedKey: sealed)
    }

    static func encodeAuthorization(_ auth: MacUnlockAuthorization) -> [String: Any] {
        ["mac_id": auth.macID, "device_id": auth.deviceID, "nonce": auth.nonce,
         "expires_at": auth.expiresAt.timeIntervalSince1970,
         "sealed_key": auth.sealedKey.base64EncodedString()]
    }

    /// Enrollment body: just the encrypted blob (base64). Carries nothing secret on its own.
    static func decodeEnrollBlob(_ data: Data) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = obj["mac_blob"] as? String else { return nil }
        return Data(base64Encoded: b64)
    }

    static func encodeEnrollBlob(_ blob: Data) -> [String: Any] { ["mac_blob": blob.base64EncodedString()] }
}
