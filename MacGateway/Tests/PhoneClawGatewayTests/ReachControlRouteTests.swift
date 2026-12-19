import XCTest
import CryptoKit
@testable import PhoneClawGateway

// Reach remote-control routes on SealedChannelService (/v1/control/grant|input|stop), exercised
// fully in-process: a device seals a control input, the Mac decodes it, runs ComputerControlGate,
// and hands allowed events to an injected actuator. No socket, no CGEvent. The real injection and
// the owner's grant approval are hardware/owner-interactive and remain outstanding for acceptance.

private struct NoProvider: GatewayProvider {
    let id: String
    func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: [], detail: nil) }
    func listModelInfo() async -> [GatewayModelInfo] { [] }
    func prepare(model: String) async throws -> GatewayModelPrepareResult { GatewayModelPrepareResult(status: "ready", detail: nil, loaded: true) }
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {}
}

private final class SpyReachActuator: ReachControlActuator, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var injected: [ReachControlEvent] = []
    var shouldThrow = false
    func inject(_ event: ReachControlEvent) async throws {
        if shouldThrow { throw ReachActuationUnavailable() }
        lock.lock(); injected.append(event); lock.unlock()
    }
}

final class ReachControlRouteTests: XCTestCase {
    private let macID = "test-mac"

    private func makeService(actuator: ReachControlActuator,
                             approveControl: Bool = true) -> (SealedChannelService, P256.KeyAgreement.PrivateKey) {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "reach-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [NoProvider(id: "fake")], defaultProviderID: "fake",
                                       macKey: macKey, store: store, approve: { _, _ in true },
                                       controlActuator: actuator, controlApprove: { _ in approveControl })
        return (svc, macKey)
    }

    /// The shipping gateway once built its service without a control approver, and a nil approver
    /// meant auto-approve. No approver wired must mean no control.
    func testControlGrantRefusedWhenNoApproverWired() async throws {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "reach-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [NoProvider(id: "fake")], defaultProviderID: "fake",
                                       macKey: macKey, store: store, approve: { _, _ in true })
        let (deviceID, deviceKey) = try await pair(svc)
        let status = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                     path: "/v1/control/grant", body: Data("{}".utf8))
        XCTAssertEqual(status, 403, "control is never granted without an owner approver")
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
                       path: String, body: Data?) async throws -> Int {
        let env = GatewayChannel.makeEnvelope(method: "POST", path: path, body: body)
        let sealed = try GatewayChannel.seal(env, macKey: macKey.publicKey, deviceKey: deviceKey, macID: macID, deviceID: deviceID)
        let (opened, record) = try svc.open(deviceID: deviceID, wire: sealed.wire)
        var frames: [Data] = []
        try await svc.respond(to: opened, record: record) { frames.append($0) }
        var opener = GatewayChannel.FrameOpener(key: sealed.responseKey)
        var plain: [Data] = []
        for f in frames { plain += try opener.feed(f) }
        try opener.finish()
        return try JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: plain[0]).status
    }

    private func driveJSON(_ svc: SealedChannelService, macKey: P256.KeyAgreement.PrivateKey,
                           deviceID: String, deviceKey: P256.KeyAgreement.PrivateKey,
                           path: String, body: Data?) async throws -> (status: Int, json: [String: Any]) {
        let env = GatewayChannel.makeEnvelope(method: "POST", path: path, body: body)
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

    private func clickBody() throws -> Data {
        try ReachControlWire.encodeData(ReachControlEvent(kind: .click, x: 0.5, y: 0.5, button: 0))
    }

    // MARK: Screen stream negotiation (observation is free; params clamp to the Mac's caps)

    func testScreenStartClampsToMacCaps() async throws {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "reach-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [NoProvider(id: "fake")], defaultProviderID: "fake",
                                       macKey: macKey, store: store, approve: { _, _ in true },
                                       screenCaps: .init(maxFps: 24, maxBitrateKbps: 4000, maxDimension: 1280))
        let (deviceID, deviceKey) = try await pair(svc)
        // Request well beyond the caps — must clamp down, never upscale.
        let body = try JSONSerialization.data(withJSONObject: ["fps": 120, "bitrate_kbps": 20000, "max_dimension": 4096])
        let (s, j) = try await driveJSON(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                         path: "/v1/screen/start", body: body)
        XCTAssertEqual(s, 200)
        XCTAssertEqual(j["fps"] as? Int, 24)
        XCTAssertEqual(j["bitrate_kbps"] as? Int, 4000)
        XCTAssertEqual(j["max_dimension"] as? Int, 1280)
    }

    func testScreenStartHonorsModestRequest() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)  // default caps 30/8000/1920
        let (deviceID, deviceKey) = try await pair(svc)
        let body = try JSONSerialization.data(withJSONObject: ["fps": 15, "bitrate_kbps": 2000, "max_dimension": 960])
        let (s, j) = try await driveJSON(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey,
                                         path: "/v1/screen/start", body: body)
        XCTAssertEqual(s, 200)
        XCTAssertEqual(j["fps"] as? Int, 15, "a request within caps is honored as-is")
        XCTAssertEqual(j["bitrate_kbps"] as? Int, 2000)
        XCTAssertEqual(j["max_dimension"] as? Int, 960)
    }

    func testGrantThenInputInjects() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        let g = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        XCTAssertEqual(g, 200)
        let i = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: try clickBody())
        XCTAssertEqual(i, 200)
        XCTAssertEqual(spy.injected.count, 1)
        XCTAssertEqual(spy.injected.first?.kind, .click)
    }

    func testInputWithoutGrantRefused() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        let i = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: try clickBody())
        XCTAssertEqual(i, 403, "input needs an active owner-authorized control grant")
        XCTAssertTrue(spy.injected.isEmpty)
    }

    func testStopRevokesGrant() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        _ = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        _ = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/stop", body: nil)
        let i = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: try clickBody())
        XCTAssertEqual(i, 403, "a stopped session no longer injects")
    }

    func testOwnerDeclinesGrant() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy, approveControl: false)
        let (deviceID, deviceKey) = try await pair(svc)
        let g = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        XCTAssertEqual(g, 403, "owner can decline a control grant")
    }

    func testActuationUnavailableReported() async throws {
        let spy = SpyReachActuator(); spy.shouldThrow = true
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        _ = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        let i = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: try clickBody())
        XCTAssertEqual(i, 503, "gate allowed but hardware injection is unavailable")
    }

    func testMalformedInputRejected() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        _ = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        let bad = try JSONSerialization.data(withJSONObject: ["kind": "frobnicate"])
        let i = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: bad)
        XCTAssertEqual(i, 400, "an unknown input kind is rejected")
    }

    // MARK: Coordinate tampering is rejected at the wire boundary (fail-closed, nothing injected)

    /// A granted session still rejects an input whose normalized coordinates are out of range, and
    /// never hands it to the actuator — the decode boundary is the guard, not the gate alone.
    func testTamperedCoordinatesRejectedEndToEnd() async throws {
        let spy = SpyReachActuator()
        let (svc, macKey) = makeService(actuator: spy)
        let (deviceID, deviceKey) = try await pair(svc)
        _ = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/grant", body: nil)
        // x well outside 0...1 — a tampered pointer position.
        let oob = try JSONSerialization.data(withJSONObject: ["kind": "click", "x": 5.0, "y": 0.5, "button": 0])
        let s1 = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: oob)
        XCTAssertEqual(s1, 400, "an out-of-range coordinate is rejected at decode")
        // scroll delta outside -1...1.
        let oobDelta = try JSONSerialization.data(withJSONObject: ["kind": "scroll", "dx": 0.0, "dy": 42.0])
        let s2 = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, path: "/v1/control/input", body: oobDelta)
        XCTAssertEqual(s2, 400, "an out-of-range delta is rejected at decode")
        XCTAssertTrue(spy.injected.isEmpty, "a tampered event never reaches the actuator")
    }

    /// Pure decoder contract: valid round-trips; out-of-range and non-finite coordinates decode to nil.
    func testWireDecodeValidation() throws {
        let valid = ReachControlEvent(kind: .click, x: 0.5, y: 0.25, button: 0)
        XCTAssertEqual(ReachControlWire.decode(ReachControlWire.encode(valid)), valid, "valid event round-trips")

        XCTAssertNil(ReachControlWire.decode(["kind": "click", "x": 1.5, "y": 0.5]), "x > 1 rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "click", "x": -0.1, "y": 0.5]), "x < 0 rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "scroll", "dy": 2.0]), "dy > 1 rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "drag", "dx": -9.0]), "dx < -1 rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "moveMouse", "x": Double.nan, "y": 0.5]), "NaN coordinate rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "moveMouse", "x": Double.infinity, "y": 0.5]), "infinite coordinate rejected")
        XCTAssertNil(ReachControlWire.decode(["x": 0.5, "y": 0.5]), "missing kind rejected")
        XCTAssertNil(ReachControlWire.decode(["kind": "frobnicate"]), "unknown kind rejected")

        // Boundaries are inclusive and a payload with no coordinates (typeText) is valid.
        XCTAssertNotNil(ReachControlWire.decode(["kind": "click", "x": 0.0, "y": 1.0]), "0 and 1 are in range")
        XCTAssertEqual(ReachControlWire.decode(["kind": "typeText", "text": "hi"]),
                       ReachControlEvent(kind: .typeText, text: "hi"), "coordinate-free event decodes")
    }
}
