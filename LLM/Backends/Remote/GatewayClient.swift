import Foundation
import CryptoKit

// MARK: - Gateway client (channel v1)
//
// The app side of GatewayChannel: pairing, sealed requests and framed streams over plain
// HTTP to a NetRunner Gateway. Foundation and CryptoKit only, so the gateway package compiles
// and tests this same client against its real server. See Docs/GATEWAY_CHANNEL.md.

/// What a device holds for one paired Mac. Stored whole in the NetRunner Key Service; the
/// device private key never leaves it except into memory for a request.
struct GatewayCredentials: Sendable {
    let macID: String
    let deviceID: String
    let macPublicKey: P256.KeyAgreement.PublicKey
    let deviceKey: P256.KeyAgreement.PrivateKey
    var expiresAt: Date

    static let prefix = "nrk1:"

    var needsRotation: Bool { expiresAt.timeIntervalSinceNow < GatewayChannel.rotateWithin }
    var expired: Bool { expiresAt.timeIntervalSinceNow <= 0 }

    func encoded() -> String {
        let fields: [String: Any] = [
            "mac_id": macID, "device_id": deviceID,
            "mac_public_key": GatewayChannel.encode(macPublicKey),
            "device_private_key": deviceKey.rawRepresentation.base64EncodedString(),
            "expires_at": Int64(expiresAt.timeIntervalSince1970),
        ]
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
        return Self.prefix + data.base64EncodedString()
    }

    init(macID: String, deviceID: String, macPublicKey: P256.KeyAgreement.PublicKey,
         deviceKey: P256.KeyAgreement.PrivateKey, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID; self.macPublicKey = macPublicKey
        self.deviceKey = deviceKey; self.expiresAt = expiresAt
    }

    /// nil for anything that is not a channel-v1 credential (for example a pre-v1 bearer token).
    init?(encoded: String) {
        guard encoded.hasPrefix(Self.prefix),
              let data = Data(base64Encoded: String(encoded.dropFirst(Self.prefix.count))),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let macID = json["mac_id"] as? String, let deviceID = json["device_id"] as? String,
              let macText = json["mac_public_key"] as? String, let macKey = try? GatewayChannel.publicKey(macText),
              let privText = json["device_private_key"] as? String, let privRaw = Data(base64Encoded: privText),
              let deviceKey = try? P256.KeyAgreement.PrivateKey(rawRepresentation: privRaw),
              let expires = (json["expires_at"] as? NSNumber)?.doubleValue else { return nil }
        self.init(macID: macID, deviceID: deviceID, macPublicKey: macKey, deviceKey: deviceKey,
                  expiresAt: Date(timeIntervalSince1970: expires))
    }
}

enum GatewayClientError: Error, LocalizedError, Equatable {
    /// The paired Mac said, in a sealed answer only it could produce, that this device was
    /// revoked (`GatewayChannel.revokedCode`) or its credential expired (`expiredCode`). The one
    /// answer that ends a pairing.
    case revoked(String)
    /// The paired Mac refused this request in a sealed, authenticated answer. The pairing stands.
    case rejected(Int, String)
    /// Something at the Mac's address refused in an UNSEALED reply. It did not prove it is the
    /// paired Mac (a router, printer or attacker can send this), so it must never delete a pairing.
    case refusedUnverified(Int, String)
    case unreachable(String)
    /// The answer was not a valid sealed response from the paired Mac.
    case untrusted(String)
    case pairing(String)

    var errorDescription: String? {
        switch self {
        case .revoked(let code):
            return code == GatewayChannel.expiredCode
                ? "This phone's pairing with the Mac expired. Forget the Mac and pair again."
                : "The Mac removed this phone. Forget the Mac and pair again."
        case .rejected(let code, let message): return "The Mac refused this device (\(code)): \(message)"
        case .refusedUnverified(let code, _): return "Something at the Mac's address refused this device (\(code)), but it could not prove it is your Mac"
        case .unreachable(let detail): return "The Mac is unreachable: \(detail)"
        case .untrusted(let detail): return "The answer did not come from the paired Mac: \(detail)"
        case .pairing(let detail): return "Pairing failed: \(detail)"
        }
    }

    /// Whether this error lets the device delete its pairing: only the Mac's sealed revoked or
    /// expired answer. Unsealed refusals (H2), other sealed refusals and transport failures keep it.
    var endsPairing: Bool {
        if case .revoked = self { return true }
        return false
    }

    /// The sealed answer's code when it is one that ends a pairing (inner status 401 only).
    static func endingCode(status: Int, body: Data) -> String? {
        guard status == 401,
              let code = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["code"] as? String,
              code == GatewayChannel.revokedCode || code == GatewayChannel.expiredCode else { return nil }
        return code
    }

    /// A sealed stream event `data: {"error":{"code":"device.revoked",...}}`: the Mac stopped this
    /// run because the device was revoked while it ran.
    static func endingCode(event: Data) -> String? {
        let prefix = Data("data: ".utf8)
        guard event.starts(with: prefix),
              let json = try? JSONSerialization.jsonObject(with: event.dropFirst(prefix.count)) as? [String: Any],
              let error = json["error"] as? [String: Any], let code = error["code"] as? String,
              code == GatewayChannel.revokedCode else { return nil }
        return code
    }
}

struct GatewayResponse: Sendable {
    let status: Int
    let contentType: String
    let body: Data

    var json: [String: Any]? { try? JSONSerialization.jsonObject(with: body) as? [String: Any] }
}

final class GatewayNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class GatewayClient: @unchecked Sendable {
    let root: URL
    private(set) var credentials: GatewayCredentials
    private let session: URLSession

    /// An ephemeral session that follows no redirects, uses no proxy and keeps no cookies or cache.
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config, delegate: GatewayNoRedirects(), delegateQueue: nil)
    }

    init(root: URL, credentials: GatewayCredentials, session: URLSession = GatewayClient.makeSession()) {
        self.root = root
        self.credentials = credentials
        self.session = session
    }

    private func request(_ method: String, _ path: String, body: Data?, timeout: TimeInterval)
        throws -> (URLRequest, SymmetricKey) {
        let envelope = GatewayChannel.makeEnvelope(method: method, path: path, body: body)
        let sealed = try GatewayChannel.seal(envelope, macKey: credentials.macPublicKey, deviceKey: credentials.deviceKey,
                                             macID: credentials.macID, deviceID: credentials.deviceID)
        var req = URLRequest(url: root.appendingPathComponent("v1").appendingPathComponent("sealed"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(GatewayChannel.sealedContentType, forHTTPHeaderField: "Content-Type")
        req.setValue(credentials.deviceID, forHTTPHeaderField: "X-NetRunner-Device")
        req.httpBody = sealed.wire
        return (req, sealed.responseKey)
    }

    private static func outerFailure(_ response: URLResponse?, _ data: Data) -> GatewayClientError {
        guard let http = response as? HTTPURLResponse else { return .unreachable("no HTTP response") }
        // Unsealed, so untrusted: reported, never acted on as the paired Mac's decision.
        let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String) ?? ""
        switch http.statusCode {
        case 401, 403, 426: return .refusedUnverified(http.statusCode, String(message.prefix(200)))
        default: return .unreachable("HTTP \(http.statusCode)")
        }
    }

    /// One sealed request, whole response.
    func send(_ method: String, _ path: String, body: Data? = nil, timeout: TimeInterval = 10) async throws -> GatewayResponse {
        let (req, key) = try request(method, path, body: body, timeout: timeout)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch {
            throw GatewayClientError.unreachable(error.localizedDescription)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Self.outerFailure(response, data) }
        var opener = GatewayChannel.FrameOpener(key: key)
        let frames: [Data]
        do {
            frames = try opener.feed(data)
            try opener.finish()
        } catch {
            throw GatewayClientError.untrusted("\(error)")
        }
        guard let first = frames.first,
              let head = try? JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: first) else {
            throw GatewayClientError.untrusted("missing response head")
        }
        let body = frames.dropFirst().reduce(Data(), +)
        if let code = GatewayClientError.endingCode(status: head.status, body: body) { throw GatewayClientError.revoked(code) }
        return GatewayResponse(status: head.status, contentType: head.contentType, body: body)
    }

    /// One sealed request whose response body arrives in frames (chat streams). Each element
    /// is one frame's plaintext. A non-200 inner status ends the stream with `.rejected`.
    func stream(_ method: String, _ path: String, body: Data? = nil, timeout: TimeInterval = 300)
        -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (req, key) = try self.request(method, path, body: body, timeout: timeout)
                    let (bytes, response): (URLSession.AsyncBytes, URLResponse)
                    do { (bytes, response) = try await self.session.bytes(for: req) } catch {
                        throw GatewayClientError.unreachable(error.localizedDescription)
                    }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte); if data.count > 4096 { break } }
                        throw Self.outerFailure(response, data)
                    }
                    var opener = GatewayChannel.FrameOpener(key: key)
                    var head: GatewayChannel.ResponseHead?
                    var errorBody = Data()
                    var pending = Data()
                    func handle(_ frames: [Data]) throws {
                        for frame in frames {
                            if head == nil {
                                guard let parsed = try? JSONDecoder().decode(GatewayChannel.ResponseHead.self, from: frame) else {
                                    throw GatewayClientError.untrusted("missing response head")
                                }
                                head = parsed
                            } else if head?.status == 200 {
                                if let code = GatewayClientError.endingCode(event: frame) { throw GatewayClientError.revoked(code) }
                                if !frame.isEmpty { continuation.yield(frame) }
                            } else {
                                errorBody.append(frame)
                            }
                        }
                    }
                    for try await byte in bytes {
                        pending.append(byte)
                        if pending.count >= opener.wanted {
                            do { try handle(try opener.feed(pending)) } catch let error as GatewayClientError { throw error } catch {
                                throw GatewayClientError.untrusted("\(error)")
                            }
                            pending.removeAll(keepingCapacity: true)
                        }
                    }
                    do {
                        try handle(try opener.feed(pending))
                        try opener.finish()
                    } catch let error as GatewayClientError { throw error } catch {
                        throw GatewayClientError.untrusted("\(error)")
                    }
                    if let head, head.status != 200 {
                        if let code = GatewayClientError.endingCode(status: head.status, body: errorBody) {
                            throw GatewayClientError.revoked(code)
                        }
                        let message = ((try? JSONSerialization.jsonObject(with: errorBody) as? [String: Any])?["error"] as? String) ?? ""
                        throw GatewayClientError.rejected(head.status, message)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Confirms that the paired Mac answers at `root` and still accepts this device.
    /// A 200 that names another Mac or device is not a confirmation: it throws `.untrusted`.
    /// (It used to throw `.rejected(200, "")`, which the phone's pairing check read as verified;
    /// found by the Desktop channel port, 12-07.)
    func hello() async throws -> [String: Any] {
        let response = try await send("GET", "/v1/hello")
        guard response.status == 200 else {
            throw GatewayClientError.rejected(response.status, (response.json?["error"] as? String) ?? "")
        }
        guard let json = response.json,
              json["mac_id"] as? String == credentials.macID,
              json["device_id"] as? String == credentials.deviceID else {
            throw GatewayClientError.untrusted("the hello names another Mac or device")
        }
        if let expires = (json["expires_at"] as? NSNumber)?.doubleValue {
            credentials.expiresAt = Date(timeIntervalSince1970: expires)
        }
        return json
    }

    /// Replaces this device's key. The caller must save the returned credentials: until then
    /// the previous key keeps working for `GatewayChannel.rotationGrace`.
    func rotate() async throws -> GatewayCredentials {
        let next = P256.KeyAgreement.PrivateKey()
        let body = try JSONSerialization.data(withJSONObject: ["device_public_key": GatewayChannel.encode(next.publicKey)])
        let response = try await send("POST", "/v1/device/rotate", body: body)
        guard response.status == 200, let expires = (response.json?["expires_at"] as? NSNumber)?.doubleValue else {
            throw GatewayClientError.rejected(response.status, (response.json?["error"] as? String) ?? "")
        }
        let rotated = GatewayCredentials(macID: credentials.macID, deviceID: credentials.deviceID,
                                         macPublicKey: credentials.macPublicKey, deviceKey: next,
                                         expiresAt: Date(timeIntervalSince1970: expires))
        credentials = rotated
        return rotated
    }

    /// Tells the Mac to forget this device. Best effort: the caller deletes its key either way.
    func unpair() async {
        _ = try? await send("POST", "/v1/device/revoke", timeout: 5)
    }
}

// MARK: - Pairing

/// One pairing attempt. `begin` talks to the Mac and yields the code to show; `finish` waits
/// for the owner to approve on the Mac and returns the credentials, already verified with a
/// sealed request.
struct GatewayPairing: Sendable {
    let root: URL
    let macID: String
    let pairingID: String
    let code: String
    let macPublicKey: P256.KeyAgreement.PublicKey
    fileprivate let deviceKey: P256.KeyAgreement.PrivateKey
    fileprivate let deviceNonce: Data

    static func begin(root: URL, deviceName: String,
                      session: URLSession = GatewayClient.makeSession()) async throws -> GatewayPairing {
        let deviceKey = P256.KeyAgreement.PrivateKey()
        let nonce = GatewayChannel.randomBytes(16)
        let commitment = GatewayChannel.commitment(devicePublicKey: deviceKey.publicKey.x963Representation, deviceNonce: nonce)
        let json = try await post(root, "pair/start", ["name": deviceName, "commitment": commitment], timeout: 10, session: session)
        guard let pairingID = json["pairing_id"] as? String, let macID = json["mac_id"] as? String,
              let macText = json["mac_public_key"] as? String, let macKey = try? GatewayChannel.publicKey(macText),
              let macNonceText = json["mac_nonce"] as? String, let macNonce = Data(base64Encoded: macNonceText),
              macNonce.count >= 16 else {
            throw GatewayClientError.pairing("the Mac's answer was incomplete")
        }
        let code = GatewayChannel.comparisonCode(macID: macID, macPublicKey: macKey.x963Representation,
                                                 devicePublicKey: deviceKey.publicKey.x963Representation,
                                                 deviceNonce: nonce, macNonce: macNonce)
        return GatewayPairing(root: root, macID: macID, pairingID: pairingID, code: code, macPublicKey: macKey,
                              deviceKey: deviceKey, deviceNonce: nonce)
    }

    func finish(session: URLSession = GatewayClient.makeSession()) async throws -> GatewayCredentials {
        let json = try await Self.post(root, "pair/finish", [
            "pairing_id": pairingID,
            "device_public_key": GatewayChannel.encode(deviceKey.publicKey),
            "device_nonce": deviceNonce.base64EncodedString(),
        ], timeout: 150, session: session)
        guard let deviceID = json["device_id"] as? String,
              let expires = (json["expires_at"] as? NSNumber)?.doubleValue else {
            throw GatewayClientError.pairing("the Mac's answer was incomplete")
        }
        let credentials = GatewayCredentials(macID: macID, deviceID: deviceID, macPublicKey: macPublicKey,
                                             deviceKey: deviceKey, expiresAt: Date(timeIntervalSince1970: expires))
        // The pairing answer is unauthenticated; a sealed round trip proves the keys work end to end.
        _ = try await GatewayClient(root: root, credentials: credentials, session: session).hello()
        return credentials
    }

    private static func post(_ root: URL, _ path: String, _ body: [String: String], timeout: TimeInterval,
                             session: URLSession) async throws -> [String: Any] {
        var req = URLRequest(url: root.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch {
            throw GatewayClientError.unreachable(error.localizedDescription)
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw GatewayClientError.pairing(code == 403 ? "the Mac's owner declined" :
                                             "HTTP \(code) \(String(((json["error"] as? String) ?? "").prefix(200)))")
        }
        return json
    }
}
