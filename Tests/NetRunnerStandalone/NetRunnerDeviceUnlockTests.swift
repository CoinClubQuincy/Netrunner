import Foundation
import CryptoKit

// Standalone interop suite for the DEVICE half of the biometric Mac unlock (DeviceMacUnlock). It
// proves the device's pure wire output (enrollmentWire / unlockWire) is exactly what the Mac half
// consumes: the enrollment blob decodes, and an authorization the device builds against the stable
// pairing key resolves on the Mac to the original password. This guards against drift between the
// two halves. The biometric custody and live gateway send are injected/stubbed here and remain
// hardware-exclusive acceptance. Synthetic credentials only. Compiled by Scripts/netrunner_preflight.py
// with GatewayChannel.swift + GatewayClient.swift + NetRunnerMacUnlock.swift + MacUnlockWire.swift +
// DeviceMacUnlock.swift.

private struct StubCustodian: UnlockKeyCustodian {
    let stored: SymmetricKey
    func enroll(phoneKey: SymmetricKey, macID: String) throws {}
    func releaseKey(macID: String, reason: String) async throws -> SymmetricKey { stored }
}

@main
enum NetRunnerDeviceUnlockTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        let mac = P256.KeyAgreement.PrivateKey()
        let device = P256.KeyAgreement.PrivateKey()
        let macID = "mac-A", deviceID = "duo-1"
        let creds = GatewayCredentials(macID: macID, deviceID: deviceID, macPublicKey: mac.publicKey,
                                       deviceKey: device, expiresAt: Date().addingTimeInterval(3600))
        let svc = DeviceMacUnlock(custodian: StubCustodian(stored: SymmetricKey(size: .bits256)),
                                  rootFor: { _ in nil })

        // Device enrolls locally: produces the phone key to keep + the enrollment body for the Mac.
        let password = Data("pw-synthetic".utf8)
        let (phoneKey, enrollBody) = try! svc.enrollmentWire(password: password)
        let macBlob = MacUnlockWire.decodeEnrollBlob(enrollBody)
        require(macBlob != nil && !(macBlob!.isEmpty), "Mac decodes a non-empty enrollment blob")

        // Device builds an unlock authorization against the stable pairing key.
        let expiry = Date().addingTimeInterval(30)
        let unlockBody = try! svc.unlockWire(credentials: creds, phoneKey: phoneKey, nonce: "n-1", expiresAt: expiry)
        let auth = MacUnlockWire.decodeAuthorization(unlockBody)
        require(auth != nil, "Mac decodes the device's authorization")
        require(auth!.macID == macID && auth!.deviceID == deviceID, "authorization is host-bound")

        // Mac derives the SAME stable unlock key from ITS side and resolves to the original password.
        let macUnlockKey = try! GatewayChannel.unlockKey(selfPrivate: mac, peerPublic: device.publicKey,
                                                         macID: macID, deviceID: deviceID)
        var seen = Set<String>()
        let recovered = try! NetRunnerMacUnlock.resolve(auth!, macBlob: macBlob!, sessionKey: macUnlockKey,
                                                        now: Date(), expectedMacID: macID, revokedDevices: [],
                                                        seenNonces: &seen)
        require(recovered == password, "device-built enrollment + authorization resolve to the password on the Mac")

        // A fresh request uses a fresh nonce (single-use is enforced Mac-side by the seen-nonce set).
        let body2 = try! svc.unlockWire(credentials: creds, phoneKey: phoneKey, nonce: "n-2", expiresAt: expiry)
        require(MacUnlockWire.decodeAuthorization(body2)!.nonce == "n-2", "each unlock carries its own nonce")

        print("\nAll \(passed) NetRunner device-unlock interop checks passed.")
    }
}
