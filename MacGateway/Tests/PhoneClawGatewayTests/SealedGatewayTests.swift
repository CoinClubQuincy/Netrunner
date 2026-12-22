import XCTest
import CryptoKit
@testable import PhoneClawGateway

// Pillar-5 sealed-transport server (SealedChannelService), exercised fully in-process: a request
// is sealed with the client primitives, driven through the service, and the framed reply is
// opened — no socket, no device. These verify the crypto + routing + fail-closed policy.
// Physical device <-> Mac acceptance over /v1/sealed remains outstanding (hardware-interactive).

private struct FakeProvider: GatewayProvider {
    let id: String
    var lines: [String] = ["data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\n", "data: [DONE]\n\n"]
    func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: [], detail: nil) }
    func listModelInfo() async -> [GatewayModelInfo] { [GatewayModelInfo(id: "m1", displayName: "Model One")] }
    func prepare(model: String) async throws -> GatewayModelPrepareResult {
        GatewayModelPrepareResult(status: "ready", detail: nil, loaded: true)
    }
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
        for line in lines { yield(line) }
    }
}

final class SealedGatewayTests: XCTestCase {
    private let macID = "test-mac"

    private func makeService(approve: (@Sendable (String, String) async -> Bool)? = { _, _ in true }) -> (SealedChannelService, P256.KeyAgreement.PrivateKey) {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "sealed-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [FakeProvider(id: "fake")],
                                       defaultProviderID: "fake", macKey: macKey, store: store, approve: approve)
        return (svc, macKey)
    }

    /// Full handshake, mirroring the device's GatewayPairing.begin/finish.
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

    private func seal(_ svc: SealedChannelService, _ macKey: P256.KeyAgreement.PrivateKey,
                      deviceID: String, deviceKey: P256.KeyAgreement.PrivateKey,
                      method: String, path: String, body: Data? = nil) throws -> GatewayChannel.Sealed {
        let env = GatewayChannel.makeEnvelope(method: method, path: path, body: body)
        return try GatewayChannel.seal(env, macKey: macKey.publicKey, deviceKey: deviceKey,
                                       macID: macID, deviceID: deviceID)
    }

    private func drive(_ svc: SealedChannelService, _ sealed: GatewayChannel.Sealed, deviceID: String) async throws -> (head: GatewayChannel.ResponseHead, body: [Data]) {
        let (opened, record) = try svc.open(deviceID: deviceID, wire: sealed.wire)
        var frames: [Data] = []
        try await svc.respond(to: opened, record: record) { frames.append($0) }
        var opener = GatewayChannel.FrameOpener(key: sealed.responseKey)
        var plain: [Data] = []
        for f in frames { plain += try opener.feed(f) }
        try opener.finish()
        XCTAssertFalse(plain.isEmpty, "expected at least the response head frame")
        let head = try JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: plain[0])
        return (head, Array(plain.dropFirst()))
    }

    // MARK: Happy paths

    func testPairThenSealedHelloRoundTrip() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/hello")
        let (head, body) = try await drive(svc, sealed, deviceID: deviceID)
        XCTAssertEqual(head.status, 200)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body.reduce(Data(), +)) as? [String: Any])
        XCTAssertEqual(json["mac_id"] as? String, macID)
        XCTAssertEqual(json["device_id"] as? String, deviceID)
        XCTAssertNotNil(json["expires_at"])
    }

    /// One owner approval: the device that passed the code comparison gets its session only inside
    /// the sealed channel; an unpaired device cannot ask; no issuer wired means no session.
    func testSessionIssuedOnlyInsideSealedChannel() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let unwired = try await drive(svc, try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey,
                                                    method: "POST", path: "/v1/session/issue"), deviceID: deviceID)
        XCTAssertEqual(unwired.head.status, 503, "no issuer wired: no session")
        let issued = Locked<[String]>([])
        svc.issueSession = { name in issued.mutate { $0.append(name) }; return "tok-\(name)" }
        let (head, body) = try await drive(svc, try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey,
                                                         method: "POST", path: "/v1/session/issue"), deviceID: deviceID)
        XCTAssertEqual(head.status, 200)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body.reduce(Data(), +)) as? [String: Any])
        XCTAssertEqual(json["token"] as? String, "tok-Phone")
        XCTAssertEqual(issued.value, ["Phone"], "issued for the paired device's own name")
        let stranger = P256.KeyAgreement.PrivateKey()
        XCTAssertThrowsError(try svc.open(deviceID: "device-unknown",
                                          wire: try seal(svc, macKey, deviceID: "device-unknown", deviceKey: stranger,
                                                         method: "POST", path: "/v1/session/issue").wire),
                             "an unpaired device cannot request a session")
    }

    func testSealedModelsRoutesToProvider() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/models")
        let (head, body) = try await drive(svc, sealed, deviceID: deviceID)
        XCTAssertEqual(head.status, 200)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body.reduce(Data(), +)) as? [String: Any])
        let data = try XCTUnwrap(json["data"] as? [[String: Any]])
        XCTAssertEqual(data.first?["id"] as? String, "fake/m1")
    }

    func testSealedChatStreamsFramesAndFinalizes() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let reqBody = try JSONSerialization.data(withJSONObject: ["model": "fake/m1", "stream": true])
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey,
                              method: "POST", path: "/v1/chat/completions", body: reqBody)
        let (head, body) = try await drive(svc, sealed, deviceID: deviceID)
        XCTAssertEqual(head.status, 200)
        XCTAssertEqual(head.contentType, "text/event-stream")
        let text = body.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertTrue(text.contains("hi"), "provider output should flow through sealed frames")
        XCTAssertTrue(text.contains("[DONE]"))
    }

    // MARK: Fail-closed / abuse cases

    func testTamperedCommitmentRejected() async throws {
        let (svc, _) = makeService()
        let realKey = P256.KeyAgreement.PrivateKey()
        let nonce = GatewayChannel.randomBytes(16)
        let commit = GatewayChannel.commitment(devicePublicKey: realKey.publicKey.x963Representation, deviceNonce: nonce)
        let (pairingID, _) = svc.startPairing(name: "Phone", commitment: commit)
        // Reveal a DIFFERENT key than was committed — a MITM swapping keys after seeing the Mac nonce.
        let attacker = P256.KeyAgreement.PrivateKey()
        await XCTAssertThrowsErrorAsync(try await svc.finishPairing(
            pairingID: pairingID,
            devicePublicKeyB64: GatewayChannel.encode(attacker.publicKey),
            deviceNonceB64: nonce.base64EncodedString())) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .commitmentMismatch)
        }
    }

    func testOwnerDeclineRejectsPairing() async throws {
        let (svc, _) = makeService(approve: { _, _ in false })
        await XCTAssertThrowsErrorAsync(try await self.pair(svc)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .declined)
        }
    }

    /// An "Allow" given after the pairing window closed (the phone already gave up) is refused and
    /// stores no device key — no orphan trusted keys from stale dialogs.
    func testNoApproverWiredRefusesPairing() async throws {
        let (svc, _) = makeService(approve: nil)
        let deviceKey = P256.KeyAgreement.PrivateKey()
        let nonce = GatewayChannel.randomBytes(16)
        let commit = GatewayChannel.commitment(devicePublicKey: deviceKey.publicKey.x963Representation, deviceNonce: nonce)
        let (pairingID, _) = svc.startPairing(name: "Phone", commitment: commit)
        await XCTAssertThrowsErrorAsync(try await svc.finishPairing(
            pairingID: pairingID, devicePublicKeyB64: GatewayChannel.encode(deviceKey.publicKey),
            deviceNonceB64: nonce.base64EncodedString()))
    }

    func testLateApprovalAfterWindowRejectedAndStoresNothing() async throws {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "sealed-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [FakeProvider(id: "fake")],
                                       defaultProviderID: "fake", macKey: macKey, store: store,
                                       approve: { _, _ in clock.now = clock.now.addingTimeInterval(151); return true },
                                       clock: { clock.now })
        let deviceKey = P256.KeyAgreement.PrivateKey()
        let nonce = GatewayChannel.randomBytes(16)
        let commit = GatewayChannel.commitment(devicePublicKey: deviceKey.publicKey.x963Representation, deviceNonce: nonce)
        let (pairingID, _) = svc.startPairing(name: "Phone", commitment: commit, now: clock.now)
        await XCTAssertThrowsErrorAsync(try await svc.finishPairing(
            pairingID: pairingID, devicePublicKeyB64: GatewayChannel.encode(deviceKey.publicKey),
            deviceNonceB64: nonce.base64EncodedString(), now: clock.now)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .unknownPairing)
        }
        XCTAssertTrue(store.all().isEmpty, "a late approval must not store a device key")
    }

    func testUnknownDeviceRejected() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/hello")
        XCTAssertThrowsError(try svc.open(deviceID: "device-does-not-exist", wire: sealed.wire)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .unknownDevice)
        }
    }

    func testWrongMacKeyFailsAuthentication() async throws {
        let (svc, _) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        // Seal for a DIFFERENT Mac public key than the one this service holds.
        let strangerMac = P256.KeyAgreement.PrivateKey()
        let sealed = try seal(svc, strangerMac, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/hello")
        XCTAssertThrowsError(try svc.open(deviceID: deviceID, wire: sealed.wire)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .notAuthenticated)
        }
    }

    func testReplayRejected() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/hello")
        _ = try svc.open(deviceID: deviceID, wire: sealed.wire)                // first admits
        XCTAssertThrowsError(try svc.open(deviceID: deviceID, wire: sealed.wire)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .replayed)
        }
    }

    func testExpiredCredentialsRejected() async throws {
        let (svc, macKey) = makeService()
        let (deviceID, deviceKey) = try await pair(svc)
        // Force the stored record well past its lifetime + rotation grace.
        var rec = try XCTUnwrap(svc.store.record(for: deviceID))
        rec.expiresAt = Date(timeIntervalSinceNow: -(GatewayChannel.rotationGrace + 3600))
        svc.store.upsert(rec)
        let sealed = try seal(svc, macKey, deviceID: deviceID, deviceKey: deviceKey, method: "GET", path: "/v1/hello")
        XCTAssertThrowsError(try svc.open(deviceID: deviceID, wire: sealed.wire)) { error in
            XCTAssertEqual(error as? SealedChannelService.ServiceError, .credentialsExpired)
        }
    }
}

// Async throwing-assert helper (XCTAssertThrowsError has no async autoclosure form).
func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T,
                                  _ message: String = "expected an error",
                                  file: StaticString = #filePath, line: UInt = #line,
                                  _ handler: (Error) -> Void = { _ in }) async {
    do { _ = try await expression(); XCTFail(message, file: file, line: line) }
    catch { handler(error) }
}

/// Minimal thread-safe box for test closures.
final class Locked<T>: @unchecked Sendable {
    private var v: T; private let l = NSLock()
    init(_ v: T) { self.v = v }
    var value: T { l.lock(); defer { l.unlock() }; return v }
    func mutate(_ f: (inout T) -> Void) { l.lock(); f(&v); l.unlock() }
}
