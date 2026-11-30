import XCTest
@testable import PhoneClawGateway

/// The phone shows "Paired" only after an authenticated request succeeds. These pin the
/// gateway answers that check relies on: a fresh token gets 200, and a token from before a
/// reinstall/reset (same Mac identity, empty pairing store) gets 401, never a silent 200.
final class PairingVerificationTests: XCTestCase {
    private func request(_ port: UInt16, _ path: String, method: String = "GET", token: String? = nil, body: [String: Any]? = nil) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = 5
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as! HTTPURLResponse).statusCode, data)
    }

    private func waitUntilListening(_ port: UInt16) async {
        for _ in 0..<50 {
            if (try? await request(port, "/health")) != nil { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func testFreshTokenVerifiesAndTokenFromBeforeResetIsRejected() async throws {
        let macID = "test-mac-" + UUID().uuidString
        let port = UInt16.random(in: 30000...39000)
        let first = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [], defaultProviderID: "none",
                               onPairRequest: { _ in true })
        try first.start()
        await waitUntilListening(port)
        let (pairCode, pairData) = try await request(port, "/pair", method: "POST", body: ["name": "Test iPhone"])
        XCTAssertEqual(pairCode, 200)
        let token = try XCTUnwrap((try JSONSerialization.jsonObject(with: pairData) as? [String: Any])?["token"] as? String)
        let (ok, _) = try await request(port, "/v1/models", token: token)
        XCTAssertEqual(ok, 200, "fresh token verifies")
        // Only a hash is persisted; the token itself is never stored on the Mac.
        let stored = UserDefaults.standard.data(forKey: "PhoneClaw.gateway.pairedDevices.\(macID)") ?? Data()
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains(token), "token not persisted")
        XCTAssertTrue(String(decoding: stored, as: UTF8.self).contains(PairedDevice.hash(token)), "hash persisted")
        // Restart with the same store: pairing survives without any Keychain access.
        first.stop()
        let restarted = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [], defaultProviderID: "none", onPairRequest: { _ in true })
        try restarted.start()
        await waitUntilListening(port)
        let (afterRestart, _) = try await request(port, "/v1/models", token: token)
        XCTAssertEqual(afterRestart, 200, "pairing survives a gateway restart")
        restarted.stop()
        try first.start()
        await waitUntilListening(port)
        let (none, _) = try await request(port, "/v1/models")
        XCTAssertEqual(none, 401, "no token refused")

        // Reinstall/reset: same identity, pairing store wiped.
        first.revoke(token: token)
        first.stop()
        UserDefaults.standard.removeObject(forKey: "PhoneClaw.gateway.pairedDevices.\(macID)")
        let second = MacGateway(port: port, macID: macID, name: "Test Mac", providers: [], defaultProviderID: "none",
                                onPairRequest: { _ in true })
        try second.start()
        defer { second.stop() }
        await waitUntilListening(port)
        let (stale, _) = try await request(port, "/v1/models", token: token)
        XCTAssertEqual(stale, 401, "old token is refused after reset, so the phone drops its stale binding")
        let (rePair, reData) = try await request(port, "/pair", method: "POST", body: ["name": "Test iPhone"])
        XCTAssertEqual(rePair, 200)
        let newToken = try XCTUnwrap((try JSONSerialization.jsonObject(with: reData) as? [String: Any])?["token"] as? String)
        let (ok2, _) = try await request(port, "/v1/models", token: newToken)
        XCTAssertEqual(ok2, 200, "one re-pair restores access")
        second.revoke(token: newToken)
        UserDefaults.standard.removeObject(forKey: "PhoneClaw.gateway.pairedDevices.\(macID)")
    }
}
