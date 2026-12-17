import Foundation
import CryptoKit

// Standalone integration suite: the biometric Mac-unlock protocol driven by the sealed gateway's
// STABLE pairing-derived session key (GatewayChannel.unlockKey — static ECDH of the device and Mac
// key-agreement keys, HKDF-separated by nr-unlock/1), instead of an arbitrary key. The device and
// Mac derive the SAME key independently, so an authorization can be built against it before a
// request is sealed and carried inside that request's body. Proves: both sides agree on the key,
// the recovered password matches, the key is domain-separated from the response/screen keys, a
// different pairing cannot resolve it, and an authorization is single-use (replay refused).
// Synthetic credentials only. Compiled by Scripts/netrunner_preflight.py with GatewayChannel.swift
// + NetRunnerMacUnlock.swift.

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

        // Device and Mac each derive the stable unlock key from their own private key and the
        // peer's public key — no shared request needed.
        let deviceUnlock = try! GatewayChannel.unlockKey(selfPrivate: device, peerPublic: mac.publicKey,
                                                         macID: macID, deviceID: deviceID)
        let macUnlock = try! GatewayChannel.unlockKey(selfPrivate: mac, peerPublic: device.publicKey,
                                                      macID: macID, deviceID: deviceID)
        require(deviceUnlock == macUnlock, "device and Mac derive the same pairing unlock key")

        // Enroll once (device), authorize with a biometric-released key, resolve on the Mac.
        let (phoneKey, macBlob) = try! NetRunnerMacUnlock.enroll(password: password)
        let expiry = Date().addingTimeInterval(30)
        let auth = try! NetRunnerMacUnlock.authorize(
            phoneKey: .released(phoneKey, biometricOK: true), sessionKey: deviceUnlock,
            macID: macID, deviceID: deviceID, nonce: "unlock-nonce-1", expiresAt: expiry)

        var seen = Set<String>()
        let recovered = try! NetRunnerMacUnlock.resolve(
            auth, macBlob: macBlob, sessionKey: macUnlock, now: Date(),
            expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        require(recovered == password, "Mac recovers the enrolled password over the pairing unlock key")

        // Domain separation: the unlock key is not a per-request response/screen key.
        let sealed = try! GatewayChannel.seal(
            GatewayChannel.makeEnvelope(method: "POST", path: "/v1/unlock", body: nil),
            macKey: mac.publicKey, deviceKey: device, macID: macID, deviceID: deviceID)
        require(deviceUnlock != sealed.responseKey && deviceUnlock != sealed.screenKey,
                "unlock key domain-separated from response/screen keys")

        // A different pairing (stranger device) derives a different key and cannot resolve.
        let stranger = P256.KeyAgreement.PrivateKey()
        let strangerUnlock = try! GatewayChannel.unlockKey(selfPrivate: mac, peerPublic: stranger.publicKey,
                                                           macID: macID, deviceID: deviceID)
        var seenS = Set<String>()
        do {
            _ = try NetRunnerMacUnlock.resolve(auth, macBlob: macBlob, sessionKey: strangerUnlock,
                                               now: Date(), expectedMacID: macID, revokedDevices: [],
                                               seenNonces: &seenS)
            require(false, "wrong pairing key rejected (no throw)")
        } catch { require(true, "wrong pairing key rejected") }

        // Single-use: resolving the same authorization twice is refused.
        var seenR = Set<String>()
        _ = try! NetRunnerMacUnlock.resolve(auth, macBlob: macBlob, sessionKey: macUnlock, now: Date(),
                                            expectedMacID: macID, revokedDevices: [], seenNonces: &seenR)
        do {
            _ = try NetRunnerMacUnlock.resolve(auth, macBlob: macBlob, sessionKey: macUnlock, now: Date(),
                                               expectedMacID: macID, revokedDevices: [], seenNonces: &seenR)
            require(false, "replay rejected (no throw)")
        } catch { require(true, "replay rejected (single-use)") }

        print("\nAll \(passed) NetRunner unlock-channel checks passed.")
    }
}
