import XCTest
import CryptoKit
@testable import PhoneClawGateway

/// Stands in for the paired Mac without a network: opens each sealed request with the Mac's key
/// and answers a sealed 200 hello naming whatever ids the test sets.
private final class FakeMac: URLProtocol {
    static var identity = P256.KeyAgreement.PrivateKey()
    static var deviceKey = P256.KeyAgreement.PrivateKey().publicKey
    static var macID = "", deviceID = "", answerMacID = "", answerDeviceID = ""

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var chunk = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&chunk, maxLength: chunk.count); if n <= 0 { break }; body.append(chunk, count: n) }
        }
        do {
            let opened = try GatewayChannel.open(body, macKey: Self.identity, deviceKey: Self.deviceKey,
                                                 macID: Self.macID, deviceID: Self.deviceID)
            var sealer = GatewayChannel.FrameSealer(key: opened.responseKey)
            var out = try sealer.seal(JSONEncoder().encode(GatewayChannel.ResponseHead(status: 200, contentType: "application/json")))
            out += try sealer.seal(JSONSerialization.data(withJSONObject: [
                "mac_id": Self.answerMacID, "device_id": Self.answerDeviceID,
                "expires_at": Int64(Date().addingTimeInterval(3600).timeIntervalSince1970)]))
            out += try sealer.seal(Data(), final: true)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                                                   headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: out)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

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

    /// Counts the runs that reach it (unauthorized-execution checks).
    private final class Counting: GatewayProvider, @unchecked Sendable {
        let id = "count"
        private let lock = NSLock()
        private var _runs = 0
        var runs: Int { lock.lock(); defer { lock.unlock() }; return _runs }
        func health() async -> GatewayProviderHealth { GatewayProviderHealth(reachable: true, models: ["m1"], detail: nil) }
        func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
            lock.lock(); _runs += 1; lock.unlock()
            yield("data: ran\n\n")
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

    /// An unknown key cannot be answered sealed (the Mac never held it), so the refusal arrives
    /// unsealed and the phone must treat it as unverified.
    private func refused(_ creds: GatewayCredentials) async -> Bool {
        do { _ = try await GatewayClient(root: root, credentials: creds).hello(); return false } catch GatewayClientError.refusedUnverified(401, _) {
            return true
        } catch { return false }
    }

    /// How a hello ends, as text, e.g. `revoked("device.revoked")` or `refusedUnverified(401, ...)`.
    private func outcome(_ creds: GatewayCredentials) async -> String {
        do { _ = try await GatewayClient(root: root, credentials: creds).hello(); return "verified" }
        catch { return String(describing: error) }
    }

    private let revokedOutcome = #"revoked("device.revoked")"#
    private let expiredOutcome = #"revoked("credentials.expired")"#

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
        var ended = "finished"
        let began = Date()
        do {
            for try await frame in GatewayClient(root: root, credentials: creds).stream("POST", "/v1/chat/completions", body: body) {
                frames.append(String(decoding: frame, as: UTF8.self))
                if frames.count == 3, framesAtRevoke < 0 {
                    gw.revoke(deviceID: creds.deviceID)
                    framesAtRevoke = frames.count
                }
            }
        } catch { ended = String(describing: error) }
        XCTAssertEqual(ended, revokedOutcome, "the stream ends with the Mac's sealed revoked answer")
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "the stream ended promptly, not after the full 5 s run")
        for _ in 0..<40 where !slow.ended { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(slow.cancelled, "the provider run was cancelled")
        XCTAssertLessThan(slow.produced, 100)
        XCTAssertEqual(Array(frames.dropFirst(framesAtRevoke)), [], "nothing of the run reaches the device after revoke")
        XCTAssertFalse(frames.contains { $0.contains("[DONE]") }, "a stopped run never reads as complete")
    }

    /// Desktop-port finding (12-07): a sealed 200 hello that names another Mac or another device
    /// is not a confirmation. It used to surface as `.rejected(200, "")`, which the phone's
    /// pairing check mapped to `.verified`.
    func testAHelloNamingAnotherMacOrDeviceIsNotAConfirmation() async throws {
        let device = P256.KeyAgreement.PrivateKey()
        FakeMac.identity = identity
        FakeMac.deviceKey = device.publicKey
        FakeMac.macID = macID; FakeMac.deviceID = "device-1"
        let creds = GatewayCredentials(macID: macID, deviceID: "device-1", macPublicKey: identity.publicKey,
                                       deviceKey: device, expiresAt: Date().addingTimeInterval(3600))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeMac.self]
        let session = URLSession(configuration: config)
        let base = URL(string: "http://fake-mac.invalid:1")!
        func hello() async -> String {
            do { _ = try await GatewayClient(root: base, credentials: creds, session: session).hello(); return "verified" }
            catch { return String(describing: error) }
        }
        FakeMac.answerMacID = macID; FakeMac.answerDeviceID = "device-1"
        let matching = await hello()
        XCTAssertEqual(matching, "verified", "control: the right ids confirm")
        FakeMac.answerMacID = "another-mac"
        let otherMac = await hello()
        XCTAssertTrue(otherMac.hasPrefix("untrusted("), "another Mac's id is untrusted, never a 200 refusal: \(otherMac)")
        FakeMac.answerMacID = macID; FakeMac.answerDeviceID = "device-2"
        let otherDevice = await hello()
        XCTAssertTrue(otherDevice.hasPrefix("untrusted("), "another device's id is untrusted: \(otherDevice)")
    }

    /// R-SEC-NR-1 unauthorized execution: no device the Mac does not currently accept (stranger,
    /// revoked, expired, a replay) ever starts a provider run.
    func testUnauthorizedDevicesNeverReachAProvider() async throws {
        let counting = Counting()
        var gw = try await started(gateway(providers: [Echo(), counting]))
        let creds = try await pair()
        let body = try JSONSerialization.data(withJSONObject: ["model": "count/m1", "messages": [["role": "user", "content": "x"]]])
        func run(_ c: GatewayCredentials) async -> String {
            do { for try await _ in GatewayClient(root: root, credentials: c).stream("POST", "/v1/chat/completions", body: body) {}; return "ran" }
            catch { return String(describing: error) }
        }
        let allowed = await run(creds)
        XCTAssertEqual(allowed, "ran"); XCTAssertEqual(counting.runs, 1, "control: the paired device runs")

        let stranger = GatewayCredentials(macID: macID, deviceID: creds.deviceID, macPublicKey: identity.publicKey,
                                          deviceKey: P256.KeyAgreement.PrivateKey(), expiresAt: Date().addingTimeInterval(3600))
        _ = await run(stranger)
        // A captured sealed chat request replayed byte for byte.
        let sealed = try GatewayChannel.seal(GatewayChannel.makeEnvelope(method: "POST", path: "/v1/chat/completions", body: body),
                                             macKey: identity.publicKey, deviceKey: creds.deviceKey, macID: macID, deviceID: creds.deviceID)
        let headers = ["X-NetRunner-Device": creds.deviceID]
        _ = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        let runsAfterFirstUse = counting.runs
        _ = await plain("POST", "v1/sealed", body: sealed.wire, headers: headers)
        XCTAssertEqual(counting.runs, runsAfterFirstUse, "a replayed request runs nothing")

        gw.stop(); setExpiry(Date().addingTimeInterval(-1)); gw = try await started(gateway(providers: [Echo(), counting]))
        let expired = await run(creds)
        XCTAssertNotEqual(expired, "ran", "an expired credential runs nothing")
        gw.stop(); setExpiry(Date().addingTimeInterval(3600)); gw = try await started(gateway(providers: [Echo(), counting]))
        defer { gw.stop() }
        gw.revoke(deviceID: creds.deviceID)
        let revoked = await run(creds)
        XCTAssertNotEqual(revoked, "ran", "a revoked device runs nothing")
        XCTAssertEqual(counting.runs, runsAfterFirstUse, "stranger, replay, expired and revoked: no provider run")
    }

    /// R-SEC-NR-1 concurrent requests: one device's concurrent sealed requests are each answered
    /// once, and revoking it stops every one of its running streams, not just one.
    func testConcurrentRequestsAndRevocationOfAllRuns() async throws {
        let slow = Slow()
        let gw = try await started(gateway(providers: [Echo(), slow]))
        defer { gw.stop() }
        let creds = try await pair()
        let ids = await withTaskGroup(of: String?.self) { group -> [String] in
            for _ in 0..<8 {
                group.addTask { [root] in
                    (try? await GatewayClient(root: root, credentials: creds).hello())?["device_id"] as? String
                }
            }
            var out: [String] = []
            for await id in group { if let id { out.append(id) } }
            return out
        }
        XCTAssertEqual(ids, Array(repeating: creds.deviceID, count: 8), "eight concurrent hellos, eight answers")

        let body = try JSONSerialization.data(withJSONObject: ["model": "slow/m1", "messages": [["role": "user", "content": "go"]]])
        let began = Date()
        let ends = await withTaskGroup(of: String.self) { group -> [String] in
            for _ in 0..<3 {
                group.addTask { [root] in
                    do { for try await _ in GatewayClient(root: root, credentials: creds).stream("POST", "/v1/chat/completions", body: body) {}
                         return "finished" }
                    catch { return String(describing: error) }
                }
            }
            group.addTask { try? await Task.sleep(nanoseconds: 400_000_000); gw.revoke(deviceID: creds.deviceID); return "revoked" }
            var out: [String] = []
            for await e in group { out.append(e) }
            return out
        }
        XCTAssertEqual(ends.filter { $0 == "revoked" }.count, 1)
        XCTAssertEqual(ends.filter { $0 == revokedOutcome }.count, 3, "every running stream ends with the sealed revoked answer: \(ends)")
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "none ran to its end")
    }

    /// R-SEC-NR-1 interrupted pairing: a pairing that is started and abandoned, or whose gateway
    /// restarts before the reveal, saves nothing and blocks nobody.
    func testInterruptedPairingSavesNothing() async throws {
        var gw = try await started(gateway())
        let abandoned = try await GatewayPairing.begin(root: root, deviceName: "Abandoned")
        gw.stop()
        gw = try await started(gateway())
        defer { gw.stop() }
        var finishError = ""
        do { _ = try await abandoned.finish() } catch { finishError = String(describing: error) }
        XCTAssertTrue(finishError.contains("pairing"), "a reveal after a restart is refused: \(finishError)")
        XCTAssertTrue(gw.pairedDevicesSnapshot().isEmpty, "nothing was saved")
        XCTAssertEqual(owner.asked.count, 0, "and the owner was never asked")
        _ = try await GatewayPairing.begin(root: root, deviceName: "Left open")   // never finished
        let next = try await pair("Next")
        let nextAnswer = await outcome(next)
        XCTAssertEqual(nextAnswer, "verified", "an attempt left open does not block the next pairing")
    }

    /// Sealed revocation (12-07 verification of fb9b964): a revoked device is told so in a
    /// sealed answer it can trust, on every path, across a restart and for a key in its rotation
    /// grace; a key the Mac never held cannot obtain or forge that answer; and only that answer
    /// (or an expired key) ends a pairing on the phone.
    func testARevokedDeviceGetsASealedRevokedAnswerItCanTrust() async throws {
        var gw = try await started(gateway())
        let creds = try await pair()
        gw.stop(); setExpiry(Date().addingTimeInterval(2 * 24 * 3600)); gw = try await started(gateway())
        let rotated = try await GatewayClient(root: root, credentials: creds).rotate()   // creds is now in its grace
        gw.revoke(deviceID: creds.deviceID)
        let current = await outcome(rotated)
        XCTAssertEqual(current, revokedOutcome, "whole-response path")
        let previous = await outcome(creds)
        XCTAssertEqual(previous, revokedOutcome, "the key in its rotation grace is told too")
        let body = try JSONSerialization.data(withJSONObject: ["model": "echo/m1", "messages": [["role": "user", "content": "a"]]])
        var streamEnd = "finished"
        do { for try await _ in GatewayClient(root: root, credentials: rotated).stream("POST", "/v1/chat/completions", body: body) {} }
        catch { streamEnd = String(describing: error) }
        XCTAssertEqual(streamEnd, revokedOutcome, "stream path")

        gw.stop(); gw = try await started(gateway())
        defer { gw.stop() }
        let afterRestart = await outcome(rotated)
        XCTAssertEqual(afterRestart, revokedOutcome, "the tombstone survives a restart")

        let forger = GatewayCredentials(macID: macID, deviceID: creds.deviceID, macPublicKey: identity.publicKey,
                                        deviceKey: P256.KeyAgreement.PrivateKey(), expiresAt: Date().addingTimeInterval(3600))
        let forged = await outcome(forger)
        XCTAssertTrue(forged.hasPrefix("refusedUnverified(401"), "another key using the revoked id gets no sealed answer: \(forged)")

        XCTAssertTrue(GatewayClientError.revoked(GatewayChannel.revokedCode).endsPairing)   // after-only
        XCTAssertTrue(GatewayClientError.revoked(GatewayChannel.expiredCode).endsPairing)   // after-only
        for kept in [GatewayClientError.rejected(401, ""), .rejected(403, ""), .refusedUnverified(401, ""),   // after-only
                     .refusedUnverified(426, ""), .unreachable("x"), .untrusted("x"), .pairing("x")] {   // after-only
            XCTAssertFalse(kept.endsPairing, "\(kept) must keep the pairing")   // after-only
        }   // after-only
        XCTAssertNil(GatewayClientError.endingCode(status: 401, body: Data(#"{"error":"x"}"#.utf8)), "a 401 without the code")   // after-only
        XCTAssertNil(GatewayClientError.endingCode(status: 403, body: Data(#"{"code":"device.revoked"}"#.utf8)), "only a 401")   // after-only
    }

    /// Tombstones last until the revoked credential would have expired, and are bounded.
    func testTombstonesArePrunedAtExpiryAndBounded() {   // after-only
        let now = Date()   // after-only
        let live = RevokedDevice(id: "a", publicKeys: [], revokedAt: now, until: now.addingTimeInterval(60))   // after-only
        let dead = RevokedDevice(id: "b", publicKeys: [], revokedAt: now, until: now.addingTimeInterval(-1))   // after-only
        XCTAssertEqual(RevokedDevice.pruned([live, dead], now: now), [live])   // after-only
        let many = (0..<(RevokedDevice.limit + 10)).map {   // after-only
            RevokedDevice(id: "d\($0)", publicKeys: [], revokedAt: now.addingTimeInterval(Double($0)), until: now.addingTimeInterval(3600))   // after-only
        }   // after-only
        let kept = RevokedDevice.pruned(many, now: now)   // after-only
        XCTAssertEqual(kept.count, RevokedDevice.limit)   // after-only
        XCTAssertEqual(kept.first?.id, "d\(RevokedDevice.limit + 9)", "the newest are kept")   // after-only
    }   // after-only

    /// M6 (review 12-07): putting back an older, validly signed copy of the device store (one
    /// from before a revocation) must not bring the revoked device back.
    func testAnOlderCopyOfTheStoreCannotBringBackARevokedDevice() async throws {
        var gw = try await started(gateway())
        let creds = try await pair()
        let key = MacGateway.pairedDefaultsKey(macID: macID)
        let beforeRevocation = try XCTUnwrap(UserDefaults.standard.data(forKey: key))
        gw.revoke(deviceID: creds.deviceID)
        gw.stop()
        UserDefaults.standard.set(beforeRevocation, forKey: key)   // another process of this user rolls it back
        gw = try await started(gateway())
        defer { gw.stop() }
        let answer = await outcome(creds)
        XCTAssertNotEqual(answer, "verified", "the revoked device stays revoked")
        XCTAssertTrue(gw.pairedDevicesSnapshot().isEmpty, "the rolled-back store is not trusted")
        XCTAssertEqual(gw.storeState, .rolledBack, "and the gateway says why")   // after-only
        // The gateway rewrote the store under a newer version: a fresh pairing works and survives.
        let fresh = try await pair("Fresh")
        let freshAnswer = await outcome(fresh)
        XCTAssertEqual(freshAnswer, "verified")
    }

    /// M6: the unversioned store from before 12-07 is migrated once; once a version is recorded,
    /// an unversioned copy is a rollback.
    func testUnversionedStoreMigratesOnceThenCountsAsRollback() async throws {   // after-only
        let device = PairedDevice(id: "device-old", name: "Old", pairedAt: Date(), lastSeenAt: nil,   // after-only
                                  publicKey: GatewayChannel.encode(P256.KeyAgreement.PrivateKey().publicKey),   // after-only
                                  expiresAt: Date().addingTimeInterval(3600))   // after-only
        let rows = try JSONEncoder().encode([device])   // after-only
        let v1Key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: identity.rawRepresentation),   // after-only
                                           salt: Data("nr-paired-store/1".utf8), info: Data(macID.utf8), outputByteCount: 32)   // after-only
        let v1 = try JSONSerialization.data(withJSONObject: [   // after-only
            "rows": rows.base64EncodedString(),   // after-only
            "mac": Data(HMAC<SHA256>.authenticationCode(for: rows, using: v1Key)).base64EncodedString()])   // after-only
        let key = MacGateway.pairedDefaultsKey(macID: macID)   // after-only
        UserDefaults.standard.set(v1, forKey: key)   // after-only
        var gw = try await started(gateway())   // after-only
        XCTAssertEqual(gw.storeState, .migratedFromV1)   // after-only
        XCTAssertEqual(gw.pairedDevicesSnapshot().map(\.id), ["device-old"])   // after-only
        gw.stop()   // after-only
        UserDefaults.standard.set(v1, forKey: key)   // after-only
        gw = try await started(gateway())   // after-only
        defer { gw.stop() }   // after-only
        XCTAssertEqual(gw.storeState, .rolledBack)   // after-only
        XCTAssertTrue(gw.pairedDevicesSnapshot().isEmpty)   // after-only
    }   // after-only

    /// Reads as a denied Keychain prompt for the given services: the item exists, the read
    /// returns nothing (what SecItemCopyMatching's errSecUserCanceled/errSecAuthFailed map to).
    private final class DenyingBackend: NetRunnerKeyBackend {
        var items: [String: Data] = [:]
        var denied: Set<String> = []
        func read(service: String, account: String, reason: String?) throws -> Data? {
            denied.contains(service) ? nil : items["\(service)/\(account)"]
        }
        func write(_ data: Data, service: String, account: String, access: NetRunnerKeyAccess) throws {
            items["\(service)/\(account)"] = data
        }
        func delete(service: String, account: String) throws { items.removeValue(forKey: "\(service)/\(account)") }
        func exists(service: String, account: String) -> Bool { items["\(service)/\(account)"] != nil }
    }

    /// M6 (review 12-07): a denied or damaged Keychain read never makes the gateway replace its
    /// identity key (which would break every paired phone); it fails with a clear reason.
    func testIdentityIsNeverReplacedWhenTheKeychainRefusesToReadIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nr-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = DenyingBackend()
        let keys = NetRunnerKeyService(backend: backend, sealer: nil, directory: dir)
        let original = try GatewayIdentity.loadOrCreate(macID: macID, keys: keys)   // first run creates it
        let slotID = "\(GatewayIdentity.service)/\(macID)"
        let stored = try XCTUnwrap(backend.items[slotID])

        backend.denied = [GatewayIdentity.service]
        XCTAssertThrowsError(try GatewayIdentity.loadOrCreate(macID: macID, keys: keys), "a denied read is an error")
        XCTAssertEqual(backend.items[slotID], stored, "the stored identity was not replaced")
        let gw = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [Echo()], defaultProviderID: "echo", keys: keys)   // after-only
        XCTAssertThrowsError(try gw.start()) {   // after-only
            XCTAssertEqual($0 as? GatewayIdentityError, .unreadable(slotID))   // after-only
            XCTAssertTrue(($0 as? LocalizedError)?.errorDescription?.contains("did not make a new key") == true)   // after-only
        }   // after-only

        backend.denied = []
        backend.items[slotID] = Data("not a key".utf8)
        XCTAssertThrowsError(try GatewayIdentity.loadOrCreate(macID: macID, keys: keys), "a damaged key is an error")
        XCTAssertEqual(backend.items[slotID], Data("not a key".utf8), "and is not replaced either")
        backend.items[slotID] = stored
        XCTAssertEqual(try GatewayIdentity.loadOrCreate(macID: macID, keys: keys).rawRepresentation, original.rawRepresentation)
    }

    /// M6: the store version lives in the key service; an unreadable anchor also stops the start.
    func testGatewayDoesNotStartWithoutItsStoreVersion() throws {   // after-only
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nr-keys-\(UUID().uuidString)")   // after-only
        defer { try? FileManager.default.removeItem(at: dir) }   // after-only
        let backend = DenyingBackend()   // after-only
        let keys = NetRunnerKeyService(backend: backend, sealer: nil, directory: dir)   // after-only
        let first = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [Echo()], defaultProviderID: "echo", keys: keys)   // after-only
        try first.start()   // after-only
        first.revoke(deviceID: "nothing")   // a security-relevant write records the version   // after-only
        first.stop()   // after-only
        XCTAssertNotNil(backend.items["\(KeyServiceStoreAnchor.service)/\(macID)"], "the version is in the key service")   // after-only
        backend.denied = [KeyServiceStoreAnchor.service]   // after-only
        let second = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [Echo()], defaultProviderID: "echo", keys: keys)   // after-only
        XCTAssertThrowsError(try second.start())   // after-only
    }   // after-only

    private func startPairing(at base: URL) async -> Int {
        var req = URLRequest(url: base.appendingPathComponent("pair/start"))
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["name": "x", "commitment": String(repeating: "c", count: 64)])
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return -1 }
        return (resp as? HTTPURLResponse)?.statusCode ?? -1
    }

    private var root6: URL { URL(string: "http://[::1]:\(port)")! }

    /// M4 (review 12-07): one LAN peer can neither hold the only pairing slot nor spend the
    /// pairing budget of everyone else.
    func testOnePeerCannotBlockPairingForOthers() async throws {
        let gw = try await started(gateway())
        defer { gw.stop() }
        let first = await startPairing(at: root)
        XCTAssertEqual(first, 200)
        let again = await startPairing(at: root)
        XCTAssertEqual(again, 200, "a peer starting again replaces its own attempt")
        let other = await startPairing(at: root6)
        XCTAssertEqual(other, 200, "another peer can pair while the first one's attempt is open")
        var last = 0
        for _ in 0..<4 { last = await startPairing(at: root) }
        XCTAssertEqual(last, 429, "a peer that keeps starting runs out of its own budget")
        let stillOther = await startPairing(at: root6)
        XCTAssertEqual(stillOther, 200, "and that does not use up anyone else's")
    }

    /// M4: the owner is asked about one pairing at a time; a second device cannot stack its
    /// prompt over the one being answered.
    func testOwnerIsAskedAboutOnePairingAtATime() async throws {
        let asked = Owner()
        let gw = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [Echo()], defaultProviderID: "echo",
                            identity: identity, onPairRequest: { request in
                                _ = asked.decide(request)
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                return true
                            })
        _ = try await started(gw)
        defer { gw.stop() }
        let a = try await GatewayPairing.begin(root: root, deviceName: "A")
        let b = try await GatewayPairing.begin(root: root6, deviceName: "B")
        async let finishA: GatewayCredentials? = try? a.finish()
        try await Task.sleep(nanoseconds: 300_000_000)
        var secondError = ""
        do { _ = try await b.finish() } catch { secondError = String(describing: error) }
        let firstResult = await finishA
        XCTAssertNotNil(firstResult, "the first pairing completes")
        XCTAssertTrue(secondError.contains("429"), "the second waits its turn: \(secondError)")
        XCTAssertEqual(asked.asked.map(\.name), ["A"], "only one prompt was shown")
    }

    /// M5 (review 12-07): unauthenticated requests other than a sealed one carry small bodies.
    func testPreAuthBodiesAreCappedByRoute() async throws {
        let gw = try await started(gateway())
        defer { gw.stop() }
        let big = Data(repeating: UInt8(ascii: " "), count: 20_000) + Data("{}".utf8)
        let status = await plain("POST", "pair/start", body: big)
        XCTAssertEqual(status, 413, "a 20 KB pairing body is refused before it is parsed")
        func head(_ path: String, _ length: Int) -> Data { Data("POST \(path) HTTP/1.1\r\nContent-Length: \(length)\r\n\r\n".utf8) }   // after-only
        XCTAssertThrowsError(try GatewayHTTPRequest.scan(head("/pair/finish", 17_000)))   // after-only
        XCTAssertThrowsError(try GatewayHTTPRequest.scan(head("/v1/sealed", 9 << 20)))   // after-only
        guard case .awaitingBody(1000)? = try? GatewayHTTPRequest.scan(head("/v1/sealed", 1000)) else {   // after-only
            return XCTFail("a sealed request may declare a larger body")   // after-only
        }   // after-only
    }

    /// M5: the shared budget for unauthenticated bodies.
    func testPreAuthBudgetIsSharedAndReleasedOnce() {   // after-only
        let budget = PreAuthBudget(limit: 100)   // after-only
        let a = PreAuthBudget.Reservation(budget), b = PreAuthBudget.Reservation(budget)   // after-only
        XCTAssertTrue(a.hold(60)); XCTAssertTrue(a.hold(60), "holding the same request again is free")   // after-only
        XCTAssertFalse(b.hold(50), "over the shared limit")   // after-only
        a.release(); a.release()   // after-only
        XCTAssertEqual(budget.inUse, 0, "released once")   // after-only
        XCTAssertTrue(b.hold(50))   // after-only
        XCTAssertFalse(a.hold(10), "a released reservation holds nothing more")   // after-only
    }   // after-only

    /// M5: IPv6 peers are also counted by their /64, so address churn cannot escape the limits.
    func testPeerLimitKeysGroupIPv6ByPrefix() {   // after-only
        let a = GatewayPeerPolicy.limitKeys("fd00:1:2:3::a"), b = GatewayPeerPolicy.limitKeys("fd00:1:2:3:ffff::b")   // after-only
        XCTAssertEqual(a.count, 2); XCTAssertNotEqual(a[0], b[0], "different addresses")   // after-only
        XCTAssertEqual(a[1], b[1], "same /64")   // after-only
        XCTAssertNotEqual(a[1], GatewayPeerPolicy.limitKeys("fd00:1:2:4::a")[1])   // after-only
        XCTAssertEqual(GatewayPeerPolicy.limitKeys("::ffff:192.168.1.5"), GatewayPeerPolicy.limitKeys("192.168.1.5"), "mapped IPv4 is IPv4")   // after-only
        XCTAssertEqual(GatewayPeerPolicy.limitKeys("fe80::1%en0"), GatewayPeerPolicy.limitKeys("fe80::1"))   // after-only
    }   // after-only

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
        let expiredAnswer = await outcome(rotated)
        XCTAssertEqual(expiredAnswer, expiredOutcome, "an expired credential is told so, sealed")

        gw.stop()
        MacGateway.savePaired(current, macID: macID, identity: identity)
        gw = try await started(gateway())
        defer { gw.stop() }
        await GatewayClient(root: root, credentials: rotated).unpair()
        let unpairedAnswer = await outcome(rotated)
        XCTAssertEqual(unpairedAnswer, revokedOutcome, "a device that unpaired is refused, sealed")
        let second = try await pair("Second")
        gw.revoke(deviceID: second.deviceID)
        let revokedAnswer = await outcome(second)
        XCTAssertEqual(revokedAnswer, revokedOutcome, "owner revocation takes effect at once, sealed")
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
