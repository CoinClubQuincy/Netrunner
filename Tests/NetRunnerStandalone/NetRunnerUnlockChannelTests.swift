import Foundation
import CryptoKit

// Standalone integration suite: the biometric Mac-unlock protocol driven by the sealed gateway
// channel's derived session key (nr-unlock/1), instead of an arbitrary key. Proves device and Mac
// derive the SAME unlock key from one HPKE request, that the recovered password matches, that the
// key is domain-separated from the response/screen keys, and that an authorization is bound to its
// own request (a different request's key cannot resolve it). Synthetic credentials only.
// Compiled by Scripts/netrunner_preflight.py with GatewayChannel.swift + NetRunnerMacUnlock.swift.

@main
enum NetRunnerUnlockChannelTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        let mac = P256.KeyAgreement.PrivateKey()
        let device = P256.KeyAgreement.PrivateKey()
        let macID = "mac-A", deviceID = "duo-1"
        let password = Data("hunter2-synthetic".utf8)
        let (phoneKey, macBlob) = try! NetRunnerMacUnlock.enroll(password: password)

        // Device seals one unlock request and derives the unlock session key from that channel.
        let envelope = GatewayChannel.makeEnvelope(method: "POST", path: "/v1/unlock", body: nil)
        let sealed = try! GatewayChannel.seal(envelope, macKey: mac.publicKey, deviceKey: device,
                                              macID: macID, deviceID: deviceID)

        // Device authorizes with a biometric-released phone key, keyed by the channel unlock key.
        let expiry = Date().addingTimeInterval(30)
        let auth = try! NetRunnerMacUnlock.authorize(
            phoneKey: .released(phoneKey, biometricOK: true), sessionKey: sealed.unlockKey,
            macID: macID, deviceID: deviceID, nonce: "unlock-nonce-1", expiresAt: expiry)

        // Mac opens the SAME request → derives the SAME unlock key → resolves the password.
        let opened = try! GatewayChannel.open(sealed.wire, macKey: mac, deviceKey: device.publicKey,
                                              macID: macID, deviceID: deviceID)
        require(opened.unlockKey == sealed.unlockKey, "channel derives a shared unlock key both sides")
        require(opened.unlockKey != sealed.responseKey && opened.unlockKey != sealed.screenKey,
                "unlock key domain-separated from response/screen keys")

        var seen = Set<String>()
        let recovered = try! NetRunnerMacUnlock.resolve(
            auth, macBlob: macBlob, sessionKey: opened.unlockKey, now: Date(),
            expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        require(recovered == password, "Mac recovers the enrolled password over the channel unlock key")

        // An authorization is bound to ITS request: a different request's unlock key must not resolve it.
        let other = try! GatewayChannel.seal(envelope, macKey: mac.publicKey, deviceKey: device,
                                             macID: macID, deviceID: deviceID)
        var seen2 = Set<String>()
        do {
            _ = try NetRunnerMacUnlock.resolve(auth, macBlob: macBlob, sessionKey: other.unlockKey,
                                               now: Date(), expectedMacID: macID, revokedDevices: [],
                                               seenNonces: &seen2)
            require(false, "wrong channel unlock key rejected (no throw)")
        } catch { require(true, "wrong channel unlock key rejected") }

        print("\nAll \(passed) NetRunner unlock-channel checks passed.")
    }
}
