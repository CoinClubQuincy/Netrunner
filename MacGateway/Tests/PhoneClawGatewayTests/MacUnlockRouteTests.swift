import XCTest
import CryptoKit
@testable import PhoneClawGateway

// Pillar · biometric Mac unlock, server half (SealedChannelService /v1/unlock{,/enroll}), exercised
// fully in-process: the device enrolls locally and sends its encrypted blob, then sends a
// host-bound MacUnlockAuthorization sealed in a request; the Mac resolves it with the STABLE
// pairing-derived unlock key and hands the password to an injected actuator. No socket, no device.
// Physical lock-screen actuation (typing at the macOS login window) is hardware-interactive and
// NOT exercised here — the default actuator fails closed; a spy stands in for the test.

private struct FakeProvider2: GatewayProvider {
    let id: String
    func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: [], detail: nil) }
    func listModelInfo() async -> [GatewayModelInfo] { [] }
    func prepare(model: String) async throws -> GatewayModelPrepareResult { GatewayModelPrepareResult(status: "ready", detail: nil, loaded: true) }
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {}
}

private final class InMemoryUnlockBlobStore: UnlockBlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: Data] = [:]
    func blob(deviceID: String) -> Data? { lock.lock(); defer { lock.unlock() }; return map[deviceID] }
    func store(blob: Data, deviceID: String) { lock.lock(); map[deviceID] = blob; lock.unlock() }
    func remove(deviceID: String) { lock.lock(); map[deviceID] = nil; lock.unlock() }
}

private final class SpyActuator: MacUnlockActuator, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var delivered: [Data] = []
    var shouldThrow = false
    func enterPassword(_ password: Data) async throws {
        if shouldThrow { throw MacUnlockActuationUnavailable() }
        lock.lock(); delivered.append(password); lock.unlock()
    }
}

final class MacUnlockRouteTests: XCTestCase {
    private let macID = "test-mac"

    private func makeService(blobStore: UnlockBlobStore, actuator: MacUnlockActuator)
        -> (SealedChannelService, P256.KeyAgreement.PrivateKey) {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "unlock-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [FakeProvider2(id: "fake")],
                                       defaultProviderID: "fake", macKey: macKey, store: store,
                                       approve: { _, _ in true }, unlockBlobStore: blobStore, unlockActuator: actuator)
        return (svc, macKey)
    }

    private func pair(_ svc: SealedChannelService) async throws -> (deviceID: String, deviceKey: P256.KeyAgreement.PrivateKey) {
        let deviceKey = P256.KeyAgreement.PrivateKey()
        let nonce = GatewayChannel.randomBytes(16)
        let commit = GatewayChannel.commitment(devicePublicKey: deviceKey.publicKey.x963Representation, deviceNonce: nonce)
        let (pairingID, _) = svc.startPairing(name: "Phone", commitment: commit)
        let (deviceID, _) = try await svc.finishPairing(pairingID: pairingID,
                                                        devicePublicKeyB64: GatewayChannel.encode(deviceKey.publicKey),
                                                        deviceNonceB64: nonce.base64EncodedString())
        return (deviceID, deviceKey)
    }

    private func drive(_ svc: SealedChannelService, macKey: P256.KeyAgreement.PrivateKey,
                       deviceID: String, deviceKey: P256.KeyAgreement.PrivateKey,
                       method: String, path: String, body: Data?) async throws -> (status: Int, json: [String: Any]) {
        let env = GatewayChannel.makeEnvelope(method: method, path: path, body: body)
        let sealed = try GatewayChannel.seal(env, macKey: macKey.publicKey, deviceKey: deviceKey, macID: macID, deviceID: deviceID)
        let (opened, record) = try svc.open(deviceID: deviceID, wire: sealed.wire)
        var frames: [Data] = []
        try await svc.respond(to: opened, record: record) { frames.append($0) }
        var opener = GatewayChannel.FrameOpener(key: sealed.responseKey)
        var plain: [Data] = []
        for f in frames { plain += try opener.feed(f) }
        try opener.finish()
        let head = try JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: plain[0])
        let bodyData = plain.dropFirst().reduce(Data(), +)
        let json = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
        return (head.status, json)
    }

    /// The device's side: enroll locally, store the blob on the Mac, then authorize an unlock
    /// against the stable pairing-derived key and send it.
    private func authorization(macKey: P256.KeyAgreement.PrivateKey, deviceKey: P256.KeyAgreement.PrivateKey,
                               deviceID: String, phoneKey: SymmetricKey, nonce: String, expiresAt: Date) throws -> Data {
        let unlockKey = try GatewayChannel.unlockKey(selfPrivate: deviceKey, peerPublic: macKey.publicKey,
                                                     macID: macID, deviceID: deviceID)
        let auth = try NetRunnerMacUnlock.authorize(phoneKey: .released(phoneKey, biometricOK: true),
                                                    sessionKey: unlockKey, macID: macID, deviceID: deviceID,
                                                    nonce: nonce, expiresAt: expiresAt)
        return try JSONSerialization.data(withJSONObject: MacUnlockWire.encodeAuthorization(auth))
    }

    // MARK: Happy path

    func testEnrollThenUnlockDeliversPasswordToActuator() async throws {
        let blobStore = InMemoryUnlockBlobStore(); let spy = SpyActuator()
        let (svc, macKey) = makeService(blobStore: blobStore, actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)

        let password = Data("hunter2-synthetic".utf8)
        let (phoneKey, macBlob) = try NetRunnerMacUnlock.enroll(password: password)

        let enrollBody = try JSONSerialization.data(withJSONObject: MacUnlockWire.encodeEnrollBlob(macBlob))
        let (es, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                      method: "POST", path: "/v1/unlock/enroll", body: enrollBody)
        XCTAssertEqual(es, 200)
        XCTAssertNotNil(blobStore.blob(deviceID: deviceID))

        let body = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                     nonce: "n-1", expiresAt: Date().addingTimeInterval(30))
        let (us, uj) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                       method: "POST", path: "/v1/unlock", body: body)
        XCTAssertEqual(us, 200)
        XCTAssertEqual(uj["ok"] as? Bool, true)
        XCTAssertEqual(spy.delivered.count, 1)
        XCTAssertEqual(spy.delivered.first, password, "the Mac hands the actuator the enrolled password")
    }

    // MARK: Fail-closed

    func testUnlockBeforeEnrollIsRefused() async throws {
        let (svc, macKey) = makeService(blobStore: InMemoryUnlockBlobStore(), actuator: SpyActuator())
        let (deviceID, deviceKey) = try await pair(svc)
        let password = Data("pw".utf8)
        let (phoneKey, _) = try NetRunnerMacUnlock.enroll(password: password)
        let body = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                     nonce: "n-1", expiresAt: Date().addingTimeInterval(30))
        let (status, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                          method: "POST", path: "/v1/unlock", body: body)
        XCTAssertEqual(status, 409, "unlock before enrollment is refused")
    }

    func testReplayedAuthorizationIsRefused() async throws {
        let blobStore = InMemoryUnlockBlobStore(); let spy = SpyActuator()
        let (svc, macKey) = makeService(blobStore: blobStore, actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        let (phoneKey, macBlob) = try NetRunnerMacUnlock.enroll(password: Data("pw".utf8))
        blobStore.store(blob: macBlob, deviceID: deviceID)

        // Same nonce reused across two DISTINCT sealed requests (the channel replay guard would stop
        // an identical request, so each uses a fresh envelope but the same unlock nonce).
        let b1 = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                   nonce: "dup", expiresAt: Date().addingTimeInterval(30))
        let (s1, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                      method: "POST", path: "/v1/unlock", body: b1)
        XCTAssertEqual(s1, 200)
        let b2 = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                   nonce: "dup", expiresAt: Date().addingTimeInterval(30))
        let (s2, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                      method: "POST", path: "/v1/unlock", body: b2)
        XCTAssertEqual(s2, 409, "a reused unlock nonce is refused (single-use)")
        XCTAssertEqual(spy.delivered.count, 1, "only the first unlock reaches the actuator")
    }

    func testExpiredAuthorizationIsRefused() async throws {
        let blobStore = InMemoryUnlockBlobStore(); let spy = SpyActuator()
        let (svc, macKey) = makeService(blobStore: blobStore, actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        let (phoneKey, macBlob) = try NetRunnerMacUnlock.enroll(password: Data("pw".utf8))
        blobStore.store(blob: macBlob, deviceID: deviceID)
        let body = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                     nonce: "old", expiresAt: Date().addingTimeInterval(-10))
        let (status, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                          method: "POST", path: "/v1/unlock", body: body)
        XCTAssertEqual(status, 426, "an expired authorization is refused")
        XCTAssertTrue(spy.delivered.isEmpty)
    }

    func testActuationUnavailableReportedDistinctly() async throws {
        let blobStore = InMemoryUnlockBlobStore(); let spy = SpyActuator(); spy.shouldThrow = true
        let (svc, macKey) = makeService(blobStore: blobStore, actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        let (phoneKey, macBlob) = try NetRunnerMacUnlock.enroll(password: Data("pw".utf8))
        blobStore.store(blob: macBlob, deviceID: deviceID)
        let body = try authorization(macKey: macKey, deviceKey: deviceKey, deviceID: deviceID, phoneKey: phoneKey,
                                     nonce: "n", expiresAt: Date().addingTimeInterval(30))
        let (status, json) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                             method: "POST", path: "/v1/unlock", body: body)
        XCTAssertEqual(status, 503, "resolution succeeded but hardware actuation is unavailable")
        XCTAssertEqual(json["error"] as? String, "actuation_unavailable")
    }
}
