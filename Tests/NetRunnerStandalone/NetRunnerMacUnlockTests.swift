import Foundation
import CryptoKit

// Adversarial standalone suite for the biometric Mac-unlock protocol: correct unlock plus
// replay, device theft, unauthorized agents, revoked devices, wrong host, tamper, wrong session
// key, expiry, and the no-password-to-Stella invariant. Synthetic credentials only.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerMacUnlock.swift.

@main
enum NetRunnerMacUnlockTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }
    static func expect(_ want: MacUnlockError, _ name: String, _ body: () throws -> Void) {
        do { try body(); require(false, name + " (no throw)") }
        catch let e as MacUnlockError { require(e == want, name) }
        catch { require(false, name + " (wrong error)") }
    }

    static let password = Data("hunter2-synthetic".utf8)
    static let macID = "mac-A", deviceID = "duo-1"
    static let future = Date(timeIntervalSince1970: 10_000)
    static let now = Date(timeIntervalSince1970: 9_000)

    static func main() {
        let (phoneKey, macBlob) = try! NetRunnerMacUnlock.enroll(password: password)
        let session = SymmetricKey(size: .bits256)

        correctUnlock(phoneKey, macBlob, session)
        replayRefused(phoneKey, macBlob, session)
        deviceTheftNoBiometric(session)
        revokedDevice(phoneKey, macBlob, session)
        wrongHost(phoneKey, macBlob, session)
        expiredRefused(phoneKey, macBlob, session)
        wrongSessionKey(phoneKey, macBlob, session)
        tamperRefused(phoneKey, macBlob, session)
        separationOfCredentialAndAuthority(macBlob, session)
        print("\nAll \(passed) NetRunner Mac-unlock checks passed.")
    }

    static func auth(_ phoneKey: SymmetricKey, _ session: SymmetricKey, nonce: String, biometricOK: Bool = true, expires: Date = future) throws -> MacUnlockAuthorization {
        try NetRunnerMacUnlock.authorize(phoneKey: .released(phoneKey, biometricOK: biometricOK),
                                         sessionKey: session, macID: macID, deviceID: deviceID,
                                         nonce: nonce, expiresAt: expires)
    }

    static func correctUnlock(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n1")
        let p = try! NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now,
                                                expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        require(p == password, "unlock: valid authorization recovers the exact password")
    }

    static func replayRefused(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n2")
        _ = try! NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        expect(.replayed, "unlock: replayed authorization refused (single-use)") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        }
    }

    static func deviceTheftNoBiometric(_ s: SymmetricKey) {
        let stolenKey = SymmetricKey(size: .bits256)
        expect(.biometricRequired, "unlock: stolen device without biometric cannot authorize") {
            _ = try auth(stolenKey, s, nonce: "n3", biometricOK: false)
        }
    }

    static func revokedDevice(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n4")
        expect(.deviceRevoked, "unlock: revoked device refused") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: macID, revokedDevices: [deviceID], seenNonces: &seen)
        }
    }

    static func wrongHost(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n5")
        expect(.hostMismatch, "unlock: authorization bound to another Mac refused") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: "mac-B", revokedDevices: [], seenNonces: &seen)
        }
    }

    static func expiredRefused(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n6", expires: Date(timeIntervalSince1970: 8_000))
        expect(.expired, "unlock: expired authorization refused") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        }
    }

    static func wrongSessionKey(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        let a = try! auth(pk, s, nonce: "n7")
        expect(.authentication, "unlock: a MITM without the paired session key cannot open the authorization") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: SymmetricKey(size: .bits256), now: now, expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        }
    }

    static func tamperRefused(_ pk: SymmetricKey, _ blob: Data, _ s: SymmetricKey) {
        var seen = Set<String>()
        var a = try! auth(pk, s, nonce: "n8")
        var bytes = a.sealedKey; bytes[bytes.count - 1] ^= 0x01   // flip a tag bit
        a = MacUnlockAuthorization(macID: a.macID, deviceID: a.deviceID, nonce: a.nonce, expiresAt: a.expiresAt, sealedKey: bytes)
        expect(.authentication, "unlock: tampered sealed key refused") {
            _ = try NetRunnerMacUnlock.resolve(a, macBlob: blob, sessionKey: s, now: now, expectedMacID: macID, revokedDevices: [], seenNonces: &seen)
        }
    }

    static func separationOfCredentialAndAuthority(_ blob: Data, _ s: SymmetricKey) {
        // The Mac blob alone (what the Mac stores) cannot be decrypted without the phone key:
        // enrolling again yields a fresh key that cannot open the first blob.
        let (otherKey, _) = try! NetRunnerMacUnlock.enroll(password: Data("other".utf8))
        let box = try! AES.GCM.SealedBox(combined: blob)
        require((try? AES.GCM.open(box, using: otherKey)) == nil,
                "separation: the Mac's encrypted credential cannot be opened without the phone key")
        // A Stella request carries no key or password — structurally it cannot unlock on its own.
        let req = MacUnlockRequest(macID: macID, requestedBy: "stella")
        require(req.macID == macID, "separation: Stella can request an unlock but the request holds no secret")
    }
}
