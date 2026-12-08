import XCTest
import CryptoKit
@testable import PhoneClawGateway

/// GatewayChannel v1 against a real gateway on loopback: pairing with a compared code, sealed
/// requests, framed streams, replay refusal, rotation, expiry and revocation. The phone shows
/// "Paired" only after a sealed request succeeds, so these pin the answers that relies on.
final class PairingVerificationTests: XCTestCase {
    private struct Echo: GatewayProvider {
        let id = "echo"
        func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: ["m1"], detail: nil) }
        func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
            for word in (GatewayBody.lastUserContent(body) ?? "").split(separator: " ") { yield("data: \(word)\n\n") }
        }
    }

    /// Streams one numbered line every 50 ms for 5 s unless cancelled; records what it did.
    private final class Slow: GatewayProvider, @unchecked Sendable {
        let id = "slow"
        private let lock = NSLock()
        private var _produced = 0, _cancelled = false, _ended = false
        var produced: Int { lock.lock(); defer { lock.unlock() }; return _produced }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
        var ended: Bool { lock.lock(); defer { lock.unlock() }; return _ended }
        func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: ["m1"], detail: nil) }
        func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
            defer { lock.lock(); _ended = true; lock.unlock() }
            do {
                for i in 0..<100 {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    lock.lock(); _produced += 1; lock.unlock()
                    yield("data: line\(i)\n\n")
                }
                yield("data: [DONE]\n\n")
            } catch {
                lock.lock(); _cancelled = true; lock.unlock()
                throw error
            }
        }
    }

    private final class Owner: @unchecked Sendable {
        var allow = true
        var asked: [GatewayPairRequest] = []
        func decide(_ request: GatewayPairRequest) -> Bool { asked.append(request); return allow }
    }

    private var macID = ""
    private var port: UInt16 = 0
    private let identity = P256.KeyAgreement.PrivateKey()
    private let owner = Owner()
    private var root: URL { URL(string: "http://127.0.0.1:\(port)")! }

    override func setUp() {
        macID = "test-mac-" + UUID().uuidString
        port = UInt16.random(in: 30000...39000)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MacGateway.pairedDefaultsKey(macID: macID))
    }

    private func gateway(replayStore: URL? = nil, providers: [GatewayProvider] = [Echo()]) -> MacGateway {
        let owner = owner
        return MacGateway(port: port, macID: macID, name: "Test Mac", providers: providers, defaultProviderID: "echo",
                          identity: identity, onPairRequest: { owner.decide($0) }, replayStore: replayStore)
    }

    /// Moves the stored expiry of every paired device (gateway must be stopped).
    private func setExpiry(_ date: Date) {
        var rows = MacGateway.loadPaired(macID: macID, identity: identity)
        for i in rows.indices { rows[i].expiresAt = date }
        MacGateway.savePaired(rows, macID: macID, identity: identity)
    }

    private func plain(_ method: String, _ path: String, body: Data? = nil, headers: [String: String] = [:]) async -> Int {
        var req = URLRequest(url: root.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 5
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return -1 }
        return (resp as? HTTPURLResponse)?.statusCode ?? -1
    }

    private func started(_ gw: MacGateway) async throws -> MacGateway {
        try gw.start()
        for _ in 0..<50 {
            if await plain("GET", "health") == 200 { return gw }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return gw
    }

    private func pair(_ name: String = "Test iPhone") async throws -> GatewayCredentials {
        let pairing = try await GatewayPairing.begin(root: root, deviceName: name)
        let creds = try await pairing.finish()
        XCTAssertEqual(owner.asked.last?.code, pairing.code, "the owner is shown the code the device shows")
        return creds
    }

    /// A revoked or unknown device cannot be answered sealed (the Mac no longer holds its key),
    /// so the refusal arrives unsealed and the phone must treat it as unverified.
    private func refused(_ creds: GatewayCredentials) async -> Bool {
        do { _ = try await GatewayClient(root: root, credentials: creds).hello(); return false } catch GatewayClientError.refusedUnverified(401, _) {
            return true
        } catch { return false }
    }

    /// H2 (review 12-07): an unsealed 401/403/426 at the Mac's address must surface as
    /// `refusedUnverified`, never as the sealed `rejected` that deletes a pairing.
    func testUnsealedRefusalsAreNeverTreatedAsTheMacsDecision() async throws {
        let gw = try await started(gateway())
        let creds = try await pair()
        let stranger = GatewayCredentials(macID: creds.macID, deviceID: "not-a-paired-device",
                                          macPublicKey: creds.macPublicKey, deviceKey: P256.KeyAgreement.PrivateKey(),
                                          expiresAt: Date().addingTimeInterval(3600))
        do { _ = try await GatewayClient(root: root, credentials: stranger).hello(); XCTFail("stranger accepted") }
        catch GatewayClientError.refusedUnverified(let code, _) { XCTAssertEqual(code, 401) }
        catch { XCTFail("whole-response path: expected refusedUnverified, got \(error)") }

        let body = try JSONSerialization.data(withJSONObject: ["model": "echo/m1", "messages": [["role": "user", "content": "a"]]])
        do { for try await _ in GatewayClient(root: root, credentials: stranger).stream("POST", "/v1/chat/completions", body: body) {}
             XCTFail("stranger stream accepted") }
        catch GatewayClientError.refusedUnverified(let code, _) { XCTAssertEqual(code, 401) }
        catch { XCTFail("stream path: expected refusedUnverified, got \(error)") }

        // The genuine device is unaffected.
        let hello = try await GatewayClient(root: root, credentials: creds).hello()
        XCTAssertEqual(hello["device_id"] as? String, creds.deviceID)
        gw.stop()
    }

    /// M3 (review 12-07): revoking a device stops the work it started. The provider run is
    /// cancelled, nothing more of it reaches the device, and the stream ends with a sealed
    /// device.revoked event and no [DONE], so the device cannot read it as complete.
    func testRevokingADeviceStopsItsRunningWork() async throws {
        let slow = Slow()
        let gw = try await started(gateway(providers: [Echo(), slow]))
        defer { gw.stop() }
        let creds = try await pair()
        let body = try JSONSerialization.data(withJSONObject: ["model": "slow/m1", "messages": [["role": "user", "content": "go"]]])
        var frames: [String] = []
        var framesAtRevoke = -1
        let began = Date()
        for try await frame in GatewayClient(root: root, credentials: creds).stream("POST", "/v1/chat/completions", body: body) {
            frames.append(String(decoding: frame, as: UTF8.self))
            if frames.count == 3, framesAtRevoke < 0 {
                gw.revoke(deviceID: creds.deviceID)
                framesAtRevoke = frames.count
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "the stream ended promptly, not after the full 5 s run")
        for _ in 0..<40 where !slow.ended { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(slow.cancelled, "the provider run was cancelled")
        XCTAssertLessThan(slow.produced, 100)
        let after = Array(frames.dropFirst(framesAtRevoke))
        XCTAssertEqual(after.count, 1, "after revoke the device gets one more frame: \(after)")
        XCTAssertTrue(after.first?.contains("\"code\":\"device.revoked\"") == true, "that frame is the sealed revoked event")
        XCTAssertFalse(frames.contains { $0.contains("[DONE]") }, "a stopped run never reads as complete")
    }

    func testPairedDeviceTalksSealedAndPairingSurvivesRestart() async throws {
        let gw = try await started(gateway())
        let legacy = await plain("POST", "pair", body: Data("{}".utf8))
        XCTAssertEqual(legacy, 426, "pre-v1 pairing told to update")
        let creds = try await pair()
        let client = GatewayClient(root: root, credentials: creds)
        let hello = try await client.hello()
        XCTAssertEqual(hello["mac_id"] as? String, macID)
        let models = try await client.send("GET", "/v1/models")
        XCTAssertEqual(((models.json?["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }, ["echo/m1"])
        var words: [String] = []
        let body = try JSONSerialization.data(withJSONObject: ["model": "echo/m1", "messages": [["role": "user", "content": "a b"]]])
        for try await frame in client.stream("POST", "/v1/chat/completions", body: body) { words.append(String(decoding: frame, as: UTF8.self)) }
        XCTAssertEqual(words, ["data: a\n\n", "data: b\n\n"])

        let stored = String(decoding: UserDefaults.standard.data(forKey: MacGateway.pairedDefaultsKey(macID: macID)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(stored.contains(creds.deviceKey.rawRepresentation.base64EncodedString()), "the Mac never holds the device key")

        gw.stop()
        let restarted = try await started(gateway())
        defer { restarted.stop() }
        let again = try? await client.hello()
        XCTAssertNotNil(again, "pairing survives a gateway restart")
    }

    func testReplayTamperAndStrangerKeysAreRefused() async throws {
        let gw = try await started(gateway())
        defer { gw.stop() }
        let creds = try await pair()
        let headers = ["X-NetRunner-Device": creds.deviceID]
        let sealed = try GatewayChannel.seal(GatewayChannel.makeEnvelope(method: "GET", path: "/v1/hello", body: nil),
                                             macKey: creds.macPublicKey, deviceKey: creds.deviceKey,
                                             macID: creds.macID, deviceID: creds.deviceID)
        let firstUse = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        XCTAssertEqual(firstUse, 200)
        let replay = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        XCTAssertEqual(replay, 401, "replay refused")
        var tampered = sealed.wire
        tampered[tampered.count - 1] ^= 1
        let tamper = await plain("POST", "v1/sealed", body: tampered, headers: headers)
        XCTAssertEqual(tamper, 401, "tampering refused")
        let stranger = GatewayCredentials(macID: creds.macID, deviceID: creds.deviceID, macPublicKey: creds.macPublicKey,
                                          deviceKey: .init(), expiresAt: creds.expiresAt)
        let refusedStranger = await refused(stranger)
        XCTAssertTrue(refusedStranger, "a key the Mac never paired is refused")
    }

    func testRotationExpiryAndRevocation() async throws {
        var gw = try await started(gateway())
        let creds = try await pair()
        gw.stop(); setExpiry(Date().addingTimeInterval(3 * 24 * 3600)); gw = try await started(gateway())   // rotation due
        let client = GatewayClient(root: root, credentials: creds)
        let rotated = try await client.rotate()
        let newKey = try? await GatewayClient(root: root, credentials: rotated).hello()
        XCTAssertNotNil(newKey, "rotated key works")
        let oldKey = try? await GatewayClient(root: root, credentials: creds).hello()
        XCTAssertNotNil(oldKey, "previous key works during the grace period")

        gw.stop()
        var rows = MacGateway.loadPaired(macID: macID, identity: identity)
        let current = rows
        rows[0].expiresAt = Date().addingTimeInterval(-1)
        MacGateway.savePaired(rows, macID: macID, identity: identity)
        gw = try await started(gateway())
        let refusedExpired = await refused(rotated)
        XCTAssertTrue(refusedExpired, "an expired credential is refused")

        gw.stop()
        MacGateway.savePaired(current, macID: macID, identity: identity)
        gw = try await started(gateway())
        defer { gw.stop() }
        await GatewayClient(root: root, credentials: rotated).unpair()
        let refusedUnpaired = await refused(rotated)
        XCTAssertTrue(refusedUnpaired, "a device that unpaired is refused")
        let second = try await pair("Second")
        gw.revoke(deviceID: second.deviceID)
        let refusedRevoked = await refused(second)
        XCTAssertTrue(refusedRevoked, "owner revocation takes effect at once")
    }

    /// M1 (review 12-07): rotation cannot renew a key at will, and the previous key cannot push
    /// out a current key that is in use.
    func testRotationIsOnlyDueInTheLastWeekAndNotByAKeyAlreadyReplaced() async throws {
        var gw = try await started(gateway())
        let creds = try await pair()
        do { _ = try await GatewayClient(root: root, credentials: creds).rotate(); XCTFail("rotation accepted 30 days early") }
        catch GatewayClientError.rejected(let code, _) { XCTAssertEqual(code, 409) }

        gw.stop(); setExpiry(Date().addingTimeInterval(2 * 24 * 3600)); gw = try await started(gateway())
        defer { gw.stop() }
        let rotated = try await GatewayClient(root: root, credentials: creds).rotate()
        XCTAssertGreaterThan(rotated.expiresAt.timeIntervalSinceNow, 29 * 24 * 3600, "a due rotation renews")
        _ = try await GatewayClient(root: root, credentials: rotated).hello()   // the new key is now in use
        do { _ = try await GatewayClient(root: root, credentials: creds).rotate(); XCTFail("previous key rotated out a key in use") }
        catch GatewayClientError.rejected(let code, _) { XCTAssertEqual(code, 409) }
        let still = try? await GatewayClient(root: root, credentials: rotated).hello()
        XCTAssertNotNil(still, "the key in use keeps working")
    }

    /// M2 (review 12-07): a sealed request captured before a restart is refused after it.
    func testReplayIsRefusedAcrossAGatewayRestart() async throws {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("nr-replay-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: store) }
        var gw = try await started(gateway(replayStore: store))
        let creds = try await pair()
        let headers = ["X-NetRunner-Device": creds.deviceID]
        let sealed = try GatewayChannel.seal(GatewayChannel.makeEnvelope(method: "GET", path: "/v1/hello", body: nil),
                                             macKey: creds.macPublicKey, deviceKey: creds.deviceKey,
                                             macID: creds.macID, deviceID: creds.deviceID)
        let first = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        XCTAssertEqual(first, 200)
        gw.stop()
        gw = try await started(gateway(replayStore: store))
        defer { gw.stop() }
        let replay = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        XCTAssertEqual(replay, 401, "replay after restart refused")
        let perms = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600, "replay record is owner-only")
    }

    func testDeviceAddedToTheStoreWithoutTheIdentityKeyIsRefused() async throws {
        var gw = try await started(gateway())
        let creds = try await pair()
        gw.stop()
        // Another process of this user adds its own key to the preferences, signed with a key
        // that is not derived from this Mac's identity.
        let intruderKey = P256.KeyAgreement.PrivateKey()
        var rows = MacGateway.loadPaired(macID: macID, identity: identity)
        rows.append(PairedDevice(id: "device-intruder", name: "Intruder", pairedAt: Date(),
                                 publicKey: GatewayChannel.encode(intruderKey.publicKey),
                                 expiresAt: Date().addingTimeInterval(GatewayChannel.credentialLifetime)))
        MacGateway.savePaired(rows, macID: macID, identity: P256.KeyAgreement.PrivateKey())
        gw = try await started(gateway())
        defer { gw.stop() }
        let intruder = GatewayCredentials(macID: macID, deviceID: "device-intruder", macPublicKey: identity.publicKey,
                                          deviceKey: intruderKey, expiresAt: Date().addingTimeInterval(3600))
        let intruderRefused = await refused(intruder)
        XCTAssertTrue(intruderRefused, "a device the Mac never paired is refused")
        XCTAssertTrue(gw.pairedDevicesSnapshot().isEmpty, "an altered store is discarded whole")
        let legitimateRefused = await refused(creds)
        XCTAssertTrue(legitimateRefused, "after tampering every device pairs again")
    }

    func testOwnerDenialAndMismatchedRevealAreRefused() async throws {
        let gw = try await started(gateway())
        defer { gw.stop() }
        owner.allow = false
        do {
            _ = try await pair()
            XCTFail("denied pairing must not succeed")
        } catch GatewayClientError.pairing(let detail) {
            XCTAssertEqual(detail, "the Mac's owner declined")
        }
        owner.allow = true
        let asked = owner.asked.count
        var req = URLRequest(url: root.appendingPathComponent("pair/start"))
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: ["name": "x", "commitment": String(repeating: "c", count: 64)])
        let (data, _) = try await URLSession.shared.data(for: req)
        let pid = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["pairing_id"] as? String)
        let reveal = try JSONSerialization.data(withJSONObject: [
            "pairing_id": pid, "device_public_key": GatewayChannel.encode(P256.KeyAgreement.PrivateKey().publicKey),
            "device_nonce": GatewayChannel.randomBytes(16).base64EncodedString()])
        let finish = await plain("POST", "pair/finish", body: reveal)
        XCTAssertEqual(finish, 403)
        XCTAssertEqual(owner.asked.count, asked, "the owner is never asked about a reveal that breaks its commitment")
    }

    func testLogCarriesErrorKindsOnlyAndStaysSmall() throws {
        let kind = GatewayLogPolicy.kind(GatewayProviderError.unsupportedCLI("exec --json -- summarize my notes"))
        XCTAssertEqual(kind, "GatewayProviderError.unsupportedCLI")
        XCTAssertEqual(GatewayLogPolicy.kind(GatewayProviderError.timeout), "GatewayProviderError.timeout")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gwlog-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("gateway.log")
        try Data(count: Int(GatewayLogPolicy.logLimit) + 1).write(to: log)
        GatewayLogPolicy.trim(log)
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual(attributes[.size] as? UInt64, 0, "an oversized log is emptied")
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: dir.path)
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testLegacyRowsAreDroppedAndPeersOutsideLocalRangesRefused() {
        var legacy = PairedDevice(id: "device-old", name: "Old", pairedAt: Date())
        legacy.tokenHash = String(repeating: "0", count: 64)
        XCTAssertFalse(legacy.isChannelV1)
        let localExamples = ["127.0.0.1", "10.0.0.2", "172.16.4.4", "192.168.1.1", "169.254.1.1", "100.64.0.1", "::1", "fe80::1", "fd00::1"] // secret-scan: allow (local-peer policy test ranges)
        for host in localExamples {
            XCTAssertTrue(GatewayPeerPolicy.isLocal(host), host)
        }
        for host in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:db8::1", "::ffff:1.1.1.1", "example.com"] {
            XCTAssertFalse(GatewayPeerPolicy.isLocal(host), host)
        }
        XCTAssertEqual(GatewayPeerPolicy.sanitizedName("A\u{0007}\nB\u{202E}"), "AB")
        XCTAssertEqual(GatewayPeerPolicy.sanitizedName("  "), "Unknown device")
    }
}
