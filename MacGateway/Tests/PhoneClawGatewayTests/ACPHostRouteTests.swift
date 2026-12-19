import XCTest
import CryptoKit
@testable import PhoneClawGateway

// ACP host route on SealedChannelService (POST /v1/acp/prompt), exercised fully in-process: the
// phone seals a prompt, the Mac drives ACPClient against a SCRIPTED agent channel (standing in for a
// spawned `claude --acp`), and streams the agent's reply back. Proves the turn runs end to end and
// that a consequential tool requested mid-turn is denied (fail closed — a single sealed request has
// no back-channel to authorize it). The real stdio agent spawn and a live agent install are
// native-build / acceptance and are NOT exercised here.

private struct NoProviderACP: GatewayProvider {
    let id: String
    func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: [], detail: nil) }
    func listModelInfo() async -> [GatewayModelInfo] { [] }
    func prepare(model: String) async throws -> GatewayModelPrepareResult { GatewayModelPrepareResult(status: "ready", detail: nil, loaded: true) }
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {}
}

private final class ScriptedAgentChannel: ACPByteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [Data]
    private(set) var sent: [ACPEnvelope] = []
    init(_ inbound: [ACPEnvelope]) { self.inbound = (try? inbound.map(ACPCodec.encode)) ?? [] }
    func send(_ message: Data) async throws { let e = try ACPCodec.decode(message); lock.lock(); sent.append(e); lock.unlock() }
    func receive() async throws -> Data? { lock.lock(); defer { lock.unlock() }; return inbound.isEmpty ? nil : inbound.removeFirst() }
    func answeredAllow(forID id: Int) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        for e in sent { if case .response(let rid, let r) = e, rid == id { return r.bool("allow") } }
        return nil
    }
}

private struct FakeAgentHost: ACPAgentHost {
    let descriptor: ACPAgentDescriptor
    let channel: ScriptedAgentChannel
    func openChannel() throws -> ACPByteTransport { channel }
}

final class ACPHostRouteTests: XCTestCase {
    private let macID = "test-mac"

    private func makeService(host: ACPAgentHost?) -> (SealedChannelService, P256.KeyAgreement.PrivateKey) {
        let macKey = P256.KeyAgreement.PrivateKey()
        let store = SealedDeviceStore(macID: macID, defaults: UserDefaults(suiteName: "acp-\(UUID().uuidString)")!)
        let svc = SealedChannelService(macID: macID, providers: [NoProviderACP(id: "fake")], defaultProviderID: "fake",
                                       macKey: macKey, store: store, approve: { _, _ in true }, acpHost: host)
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
                       deviceID: String, deviceKey: P256.KeyAgreement.PrivateKey, body: Data?) async throws -> (Int, [String: Any]) {
        let env = GatewayChannel.makeEnvelope(method: "POST", path: "/v1/acp/prompt", body: body)
        let sealed = try GatewayChannel.seal(env, macKey: macKey.publicKey, deviceKey: deviceKey, macID: macID, deviceID: deviceID)
        let (opened, record) = try svc.open(deviceID: deviceID, wire: sealed.wire)
        var frames: [Data] = []
        try await svc.respond(to: opened, record: record) { frames.append($0) }
        var opener = GatewayChannel.FrameOpener(key: sealed.responseKey)
        var plain: [Data] = []
        for f in frames { plain += try opener.feed(f) }
        try opener.finish()
        let head = try JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: plain[0])
        let json = (try? JSONSerialization.jsonObject(with: plain.dropFirst().reduce(Data(), +))) as? [String: Any] ?? [:]
        return (head.status, json)
    }

    private let descriptor = ACPAgentDescriptor(id: "claude", displayName: "Claude", launch: ["claude", "--acp"], transport: .stdio)

    func testPromptTurnRunsAndDeniesConsequentialTool() async throws {
        let channel = ScriptedAgentChannel([
            .response(id: 0, result: .object(["protocolVersion": .string("1")])),
            .request(id: 100, method: "session/request_permission",
                     params: .object(["tool": .string("deleteFile"), "consequential": .bool(true)])),
            .response(id: 1, result: .object(["text": .string("agent reply")])),
        ])
        let (svc, macKey) = makeService(host: FakeAgentHost(descriptor: descriptor, channel: channel))
        let (deviceID, deviceKey) = try await pair(svc)
        let body = try JSONSerialization.data(withJSONObject: ["text": "summarize my notes", "via_voice": true])
        let (status, json) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, body: body)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(json["text"] as? String, "agent reply", "the agent's reply is streamed back")
        XCTAssertEqual(json["agent"] as? String, "claude")
        XCTAssertEqual(channel.answeredAllow(forID: 100), false, "a consequential tool over a sealed request is denied (fail closed)")
    }

    func testNoAgentHostFailsClosed() async throws {
        let (svc, macKey) = makeService(host: nil)
        let (deviceID, deviceKey) = try await pair(svc)
        let body = try JSONSerialization.data(withJSONObject: ["text": "hi"])
        let (status, json) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, body: body)
        XCTAssertEqual(status, 503)
        XCTAssertEqual(json["error"] as? String, "no_agent_host")
    }

    func testMissingTextRejected() async throws {
        let channel = ScriptedAgentChannel([])
        let (svc, macKey) = makeService(host: FakeAgentHost(descriptor: descriptor, channel: channel))
        let (deviceID, deviceKey) = try await pair(svc)
        let body = try JSONSerialization.data(withJSONObject: ["via_voice": false])
        let (status, _) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, body: body)
        XCTAssertEqual(status, 400)
    }

    func testAgentErrorSurfacedAs502() async throws {
        let channel = ScriptedAgentChannel([
            .response(id: 0, result: .object(["protocolVersion": .string("1")])),
            .failure(id: 1, code: -32000, message: "model busy"),
        ])
        let (svc, macKey) = makeService(host: FakeAgentHost(descriptor: descriptor, channel: channel))
        let (deviceID, deviceKey) = try await pair(svc)
        let body = try JSONSerialization.data(withJSONObject: ["text": "go"])
        let (status, json) = try await drive(svc, macKey: macKey, deviceID: deviceID, deviceKey: deviceKey, body: body)
        XCTAssertEqual(status, 502)
        XCTAssertEqual(json["error"] as? String, "agent_error")
    }
}
