import Foundation
import Network
import Security
import CryptoKit

// MARK: - Mac Gateway
//
// The LAN gateway on the Mac: advertises itself over Bonjour and routes a paired device's
// requests to the configured providers (Ollama, Claude Code, ...).
//
// Pairing and every request after it follow GatewayChannel v1 (Docs/GATEWAY_CHANNEL.md):
//   POST /pair/start, /pair/finish  - key exchange; the owner approves on the Mac after comparing
//                                     a 6-digit code with the one on the device
//   POST /v1/sealed                 - one HPKE-sealed request from a paired device; the answer is
//                                     a stream of AES-GCM frames only that device can read
// There is no bearer token. The Mac keeps a long-term P-256 identity key in the NetRunner Key
// Service and, for each device, only its public key and expiry.
//
// The listener accepts local peers only (loopback, private, link-local, CGNAT and ULA ranges),
// never over a cellular interface, with per-peer and total connection limits, header and body
// size limits and a receive deadline. Responses are Connection: close, one request per connection.

// MARK: - Minimal HTTP request parsing

struct GatewayHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 8 * 1024 * 1024

    enum Problem: Equatable { case headerTooLarge, bodyTooLarge, chunked, malformed }

    /// Parses an accumulated buffer; nil while the header or body is still incomplete.
    static func parse(_ buffer: Data) -> GatewayHTTPRequest? {
        guard case .complete(let request)? = try? scan(buffer) else { return nil }
        return request
    }

    enum Scan { case incomplete, complete(GatewayHTTPRequest) }

    /// Like `parse`, but reports a request that can never be accepted.
    static func scan(_ buffer: Data) throws -> Scan {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: sep) else {
            if buffer.count > maxHeaderBytes { throw ProblemError(problem: .headerTooLarge) }
            return .incomplete
        }
        guard buffer.distance(from: buffer.startIndex, to: headerEnd.lowerBound) <= maxHeaderBytes else {
            throw ProblemError(problem: .headerTooLarge)
        }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { throw ProblemError(problem: .malformed) }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw ProblemError(problem: .malformed) }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { throw ProblemError(problem: .malformed) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        if headers["transfer-encoding"] != nil { throw ProblemError(problem: .chunked) }

        let bodyStart = headerEnd.upperBound
        let lengthText = headers["content-length"] ?? "0"
        guard let contentLength = Int(lengthText), contentLength >= 0 else { throw ProblemError(problem: .malformed) }
        guard contentLength <= maxBodyBytes else { throw ProblemError(problem: .bodyTooLarge) }
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= contentLength else { return .incomplete }
        let body = contentLength > 0
            ? buffer.subdata(in: bodyStart..<buffer.index(bodyStart, offsetBy: contentLength))
            : Data()
        return .complete(GatewayHTTPRequest(method: String(parts[0]), path: String(parts[1]),
                                            headers: headers, body: body))
    }

    struct ProblemError: Error { let problem: Problem }
}

// MARK: - Paired devices

/// A paired device as the Mac knows it: its public key and when that key expires. No secret.
struct PairedDevice: Identifiable, Sendable, Hashable, Codable {
    let id: String
    let name: String
    let pairedAt: Date
    var lastSeenAt: Date? = nil
    /// The device's P-256 key-agreement public key (x9.63, base64).
    var publicKey: String? = nil
    var expiresAt: Date? = nil
    /// The key replaced by the last rotation, accepted until `previousValidUntil`.
    var previousPublicKey: String? = nil
    var previousValidUntil: Date? = nil
    /// Set once a request arrives under the current key. After that the previous key may no
    /// longer rotate (it could otherwise push the current key out during the grace period).
    var currentKeyUsed: Bool? = nil
    /// Pre-v1 rows carried a bearer-token hash. Decoded only so those rows can be dropped.
    var tokenHash: String? = nil

    init(id: String, name: String, pairedAt: Date, lastSeenAt: Date? = nil, publicKey: String? = nil,
         expiresAt: Date? = nil) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.publicKey = publicKey
        self.expiresAt = expiresAt
    }

    var isChannelV1: Bool { publicKey != nil && expiresAt != nil && tokenHash == nil }

    func expired(at now: Date = Date()) -> Bool { (expiresAt ?? .distantPast) <= now }
}

/// What the owner is asked to approve: the device's name as it gave it, where the request came
/// from, and the code its screen should be showing.
struct GatewayPairRequest: Sendable, Equatable {
    let name: String
    let peer: String
    let code: String
}

/// The Mac's long-term channel identity, kept in the NetRunner Key Service.
enum GatewayIdentity {
    static let service = "ai.phoneclaw.gateway.identity"

    static func slot(macID: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: service, account: macID, access: .afterFirstUnlock)
    }

    static func loadOrCreate(macID: String, keys: NetRunnerKeyService = .shared) throws -> P256.KeyAgreement.PrivateKey {
        let slot = slot(macID: macID)
        if let raw = try keys.reveal(slot, actor: "gateway.identity"),
           let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let key = P256.KeyAgreement.PrivateKey()
        try keys.store(key.rawRepresentation, in: slot, actor: "gateway.identity")
        return key
    }

    /// Forgets the identity: every paired device must pair again.
    static func forget(macID: String, keys: NetRunnerKeyService = .shared) throws {
        try keys.forget(slot(macID: macID), actor: "gateway.identity")
    }
}

enum PairOriginPolicy {
    static func allows(origin: String?, referer: String?) -> Bool {
        isAllowedLoopbackOrigin(origin) && isAllowedLoopbackOrigin(referer)
    }

    static func isAllowedLoopbackOrigin(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return true }
        guard let url = URL(string: value),
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

/// Which peers may talk to the gateway at all: the same machine and local networks.
enum GatewayPeerPolicy {
    static func isLocal(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address): return isLocal(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address): return isLocal(ipv6: [UInt8](address.rawValue))
        default: return false
        }
    }

    static func isLocal(_ text: String) -> Bool {
        let bare = text.split(separator: "%").first.map(String.init) ?? text
        if let v4 = IPv4Address(bare) { return isLocal(ipv4: [UInt8](v4.rawValue)) }
        if let v6 = IPv6Address(bare) { return isLocal(ipv6: [UInt8](v6.rawValue)) }
        return false
    }

    static func isLocal(ipv4 b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        return b[0] == 127                                  // loopback
            || b[0] == 10                                   // 10/8
            || (b[0] == 172 && (b[1] & 0xf0) == 16)         // 172.16/12
            || (b[0] == 192 && b[1] == 168)                 // 192.168/16
            || (b[0] == 169 && b[1] == 254)                 // link-local
            || (b[0] == 100 && (b[1] & 0xc0) == 64)         // 100.64/10 (CGNAT, Tailscale)
    }

    static func isLocal(ipv6 b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }               // ::1
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {          // ::ffff:a.b.c.d
            return isLocal(ipv4: Array(b[12..<16]))
        }
        return (b[0] & 0xfe) == 0xfc                                                       // fc00::/7
            || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80)                                     // fe80::/10
    }

    static func describe(_ endpoint: NWEndpoint) -> (host: NWEndpoint.Host?, text: String) {
        guard case .hostPort(let host, _) = endpoint else { return (nil, "unknown") }
        switch host {
        case .ipv4(let a): return (host, "\(a)")
        case .ipv6(let a): return (host, "\(a)".split(separator: "%").first.map(String.init) ?? "\(a)")
        case .name(let n, _): return (host, n)
        @unknown default: return (host, "unknown")
        }
    }

    /// A device name as shown to the owner: printable, single line, at most 64 characters.
    static func sanitizedName(_ raw: String?) -> String {
        let scalars = (raw ?? "").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
                && $0.properties.generalCategory != .format
        }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Unknown device" : String(clean.prefix(64))
    }
}

// MARK: - Gateway

final class MacGateway: @unchecked Sendable {
    static let maxConnections = 64
    static let maxConnectionsPerPeer = 16
    static let receiveDeadline: TimeInterval = 30
    static let pairingWindow: TimeInterval = 120
    static let pairingAttemptsPerTenMinutes = 10

    let port: UInt16
    let macID: String
    private let name: String
    private let providers: [GatewayProvider]
    private let defaultProviderID: String
    /// Asked to approve each pairing. nil means every pairing is refused.
    private let onPairRequest: (@Sendable (GatewayPairRequest) async -> Bool)?
    private let onPairedChanged: (@Sendable () -> Void)?
    private let onRuntimeEvent: (@Sendable (String) -> Void)?
    private let identityOverride: P256.KeyAgreement.PrivateKey?
    private let allowPeer: @Sendable (NWEndpoint.Host?) -> Bool
    private var identity: P256.KeyAgreement.PrivateKey?
    private var listener: NWListener?
    private let lock = NSLock()
    private var paired: [PairedDevice]
    private let replay: GatewayChannel.ReplayGuard
    private var connectionsByPeer: [String: Int] = [:]
    private var connectionCount = 0
    private var pending: PendingPairing?
    private var pairingAttempts: [Date] = []
    private var stopped = false
    /// Provider work running for each device (chat and agent turns), so revoking a device can
    /// stop it (review M3, 12-07).
    private var work: [String: [UUID: Task<Void, Error>]] = [:]

    private struct PendingPairing {
        let id: String
        let name: String
        let commitment: String
        let macNonce: Data
        let peer: String
        let created: Date
        var finishing = false
    }

    /// - identity: the Mac's channel key; when nil it is loaded from (or created in) the
    ///   NetRunner Key Service at start.
    /// - allowPeer: which peers may connect; defaults to `GatewayPeerPolicy.isLocal`.
    /// - replayStore: file that keeps the replay record across restarts (the app passes one;
    ///   nil keeps it in memory only).
    init(
        port: UInt16, macID: String, name: String,
        providers: [GatewayProvider], defaultProviderID: String,
        identity: P256.KeyAgreement.PrivateKey? = nil,
        onPairRequest: (@Sendable (GatewayPairRequest) async -> Bool)? = nil,
        onPairedChanged: (@Sendable () -> Void)? = nil,
        onRuntimeEvent: (@Sendable (String) -> Void)? = nil,
        allowPeer: (@Sendable (NWEndpoint.Host?) -> Bool)? = nil,
        replayStore: URL? = nil
    ) {
        self.replay = GatewayChannel.ReplayGuard(store: replayStore)
        self.port = port; self.macID = macID; self.name = name
        self.providers = providers; self.defaultProviderID = defaultProviderID
        self.identityOverride = identity
        self.onPairRequest = onPairRequest
        self.onPairedChanged = onPairedChanged
        self.onRuntimeEvent = onRuntimeEvent
        self.allowPeer = allowPeer ?? { host in host.map(GatewayPeerPolicy.isLocal) ?? false }
        self.paired = []   // loaded at start, once the identity key is available
    }

    /// The Mac's channel public key, for display and tests.
    var publicKey: P256.KeyAgreement.PublicKey? { lock.lock(); defer { lock.unlock() }; return identity?.publicKey }

    /// Starts listening. Binding can fail transiently (the previous socket still closing after
    /// a restart, or the network not ready at login); the listener then retries with backoff.
    func start() throws {
        guard NWEndpoint.Port(rawValue: port) != nil else {
            throw NSError(domain: "MacGateway", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad port"])
        }
        let key = try identityOverride ?? GatewayIdentity.loadOrCreate(macID: macID)
        let stored = Self.loadPaired(macID: macID, identity: key)
        lock.lock(); identity = key; paired = stored; stopped = false; lock.unlock()
        try listen(attempt: 0)
        print("[gateway] serving :\(port) · providers=[\(providers.map { $0.id }.joined(separator: ","))] · advertising \(LANService.type)")
    }

    private func listen(attempt: Int) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.prohibitedInterfaceTypes = [.cellular]
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.service = NWListener.Service(
            name: name, type: LANService.type, domain: nil,
            txtRecord: LANService.txtData(macID: macID)
        )
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        let runtimeEvent = onRuntimeEvent
        let port = port
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                runtimeEvent?("Running · port \(port)")
            case .failed(let e):
                print("[gateway] listener failed (attempt \(attempt + 1)): \(e)")
                listener?.cancel()
                guard let self, !self.isStopped else { return }
                let delay = min(30.0, 0.5 * pow(2.0, Double(min(attempt, 6))))
                runtimeEvent?("Port \(port) busy; retrying in \(Int(delay.rounded(.up))) s")
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.isStopped else { return }
                    try? self.listen(attempt: attempt + 1)
                }
            default:
                break
            }
        }
        listener.start(queue: .global())
        self.listener = listener
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() {
        lock.lock(); stopped = true; pending = nil; lock.unlock()
        listener?.cancel(); listener = nil
    }

    // MARK: Connections

    private final class ConnectionState: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func markDone() -> Bool { lock.lock(); defer { lock.unlock() }; let was = done; done = true; return !was }
    }

    private func accept(_ conn: NWConnection) {
        let (host, peer) = GatewayPeerPolicy.describe(conn.endpoint)
        guard allowPeer(host) else { conn.cancel(); return }
        lock.lock()
        let admitted = connectionCount < Self.maxConnections && (connectionsByPeer[peer] ?? 0) < Self.maxConnectionsPerPeer
        if admitted { connectionCount += 1; connectionsByPeer[peer, default: 0] += 1 }
        lock.unlock()
        guard admitted else { conn.cancel(); return }

        let released = ConnectionState()
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                guard released.markDone(), let self else { return }
                self.lock.lock()
                self.connectionCount -= 1
                let left = (self.connectionsByPeer[peer] ?? 1) - 1
                self.connectionsByPeer[peer] = left > 0 ? left : nil
                self.lock.unlock()
            default: break
            }
        }
        conn.start(queue: .global())
        let received = ConnectionState()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.receiveDeadline) {
            if received.markDone() { conn.cancel() }
        }
        receive(conn, buffer: Data(), peer: peer, received: received)
    }

    private func receive(_ conn: NWConnection, buffer: Data, peer: String, received: ConnectionState) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data, !data.isEmpty { buf.append(data) }
            do {
                switch try GatewayHTTPRequest.scan(buf) {
                case .complete(let req):
                    guard received.markDone() else { return }   // deadline already fired
                    Task { await self.route(req, peer: peer, conn: conn) }
                case .incomplete:
                    if isComplete || error != nil { conn.cancel() } else {
                        self.receive(conn, buffer: buf, peer: peer, received: received)
                    }
                }
            } catch let problem as GatewayHTTPRequest.ProblemError {
                guard received.markDone() else { return }
                switch problem.problem {
                case .headerTooLarge: self.sendStatus(conn, 431, "Request header too large")
                case .bodyTooLarge: self.sendStatus(conn, 413, "Request body too large")
                case .chunked: self.sendStatus(conn, 411, "Content-Length required")
                case .malformed: self.sendStatus(conn, 400, "Bad request")
                }
            } catch {
                conn.cancel()
            }
        }
    }

    private func route(_ req: GatewayHTTPRequest, peer: String, conn: NWConnection) async {
        switch (req.method, req.path) {
        case ("POST", "/pair/start"):
            guard isAllowedPairOrigin(req) else { sendStatus(conn, 403, "Pairing origin denied"); return }
            startPairing(req, peer: peer, conn: conn)
        case ("POST", "/pair/finish"):
            guard isAllowedPairOrigin(req) else { sendStatus(conn, 403, "Pairing origin denied"); return }
            await finishPairing(req, peer: peer, conn: conn)
        case ("POST", "/v1/sealed"):
            await handleSealed(req, conn: conn)
        case ("GET", "/health"):
            sendJSON(conn, 200, gatewayJSONString(["ok": true, "version": GatewayChannel.version]))
        case (_, "/pair"), (_, "/v1/models"), (_, "/v1/model/prepare"), (_, "/v1/chat/completions"):
            // Pre-v1 clients: tell them to update rather than that they are unauthorised.
            sendStatus(conn, 426, "This gateway needs a newer NetRunner app")
        default:
            sendStatus(conn, 404, "Not Found")
        }
    }

    // MARK: Pairing

    private func startPairing(_ req: GatewayHTTPRequest, peer: String, conn: NWConnection) {
        guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              let commitment = json["commitment"] as? String, commitment.count == 64,
              commitment.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            sendStatus(conn, 400, "Bad pairing request"); return
        }
        guard let identity = lockedIdentity() else { sendStatus(conn, 503, "Gateway not ready"); return }
        let now = Date()
        lock.lock()
        pairingAttempts.removeAll { now.timeIntervalSince($0) > 600 }
        if let current = pending, now.timeIntervalSince(current.created) < Self.pairingWindow {
            lock.unlock(); sendStatus(conn, 429, "Another pairing is in progress"); return
        }
        guard pairingAttempts.count < Self.pairingAttemptsPerTenMinutes else {
            lock.unlock(); sendStatus(conn, 429, "Too many pairing attempts; try again later"); return
        }
        pairingAttempts.append(now)
        let attempt = PendingPairing(id: GatewayChannel.randomBytes(16).base64EncodedString(),
                                     name: GatewayPeerPolicy.sanitizedName(json["name"] as? String),
                                     commitment: commitment, macNonce: GatewayChannel.randomBytes(16),
                                     peer: peer, created: now)
        pending = attempt
        lock.unlock()
        sendJSON(conn, 200, gatewayJSONString([
            "version": GatewayChannel.version,
            "pairing_id": attempt.id,
            "mac_id": macID,
            "mac_public_key": GatewayChannel.encode(identity.publicKey),
            "mac_nonce": attempt.macNonce.base64EncodedString(),
        ]))
    }

    private func finishPairing(_ req: GatewayHTTPRequest, peer: String, conn: NWConnection) async {
        guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              let pairingID = json["pairing_id"] as? String,
              let keyText = json["device_public_key"] as? String,
              let deviceKey = try? GatewayChannel.publicKey(keyText),
              let nonceText = json["device_nonce"] as? String,
              let deviceNonce = Data(base64Encoded: nonceText), deviceNonce.count >= 16,
              let identity = lockedIdentity() else {
            sendStatus(conn, 400, "Bad pairing request"); return
        }
        let started = Date()
        let claimed: PendingPairing? = locked {
            guard var attempt = pending, attempt.id == pairingID, !attempt.finishing, attempt.peer == peer,
                  started.timeIntervalSince(attempt.created) < Self.pairingWindow else { return nil }
            attempt.finishing = true
            pending = attempt
            return attempt
        }
        guard let attempt = claimed else { sendStatus(conn, 403, "Pairing expired; start again"); return }

        let raw = deviceKey.x963Representation
        guard GatewayChannel.commitment(devicePublicKey: raw, deviceNonce: deviceNonce) == attempt.commitment else {
            clearPending(attempt.id)
            sendStatus(conn, 403, "Pairing refused"); return
        }
        let code = GatewayChannel.comparisonCode(macID: macID, macPublicKey: identity.publicKey.x963Representation,
                                                 devicePublicKey: raw, deviceNonce: deviceNonce,
                                                 macNonce: attempt.macNonce)
        let approved = await (onPairRequest?(GatewayPairRequest(name: attempt.name, peer: peer, code: code)) ?? false)
        clearPending(attempt.id)
        guard approved else { sendStatus(conn, 403, "Pairing denied"); return }
        // The device stops waiting after 150 s; an approval after that would pair a device that
        // never learns it was paired.
        guard Date().timeIntervalSince(started) < 140, !isStopped else {
            sendStatus(conn, 408, "Pairing approval came too late; start again"); return
        }
        let now = Date()
        let device = PairedDevice(id: "device-\(UUID().uuidString)", name: attempt.name, pairedAt: now, lastSeenAt: now,
                                  publicKey: GatewayChannel.encode(deviceKey),
                                  expiresAt: now.addingTimeInterval(GatewayChannel.credentialLifetime))
        locked { paired.append(device); persistPairedLocked() }
        onPairedChanged?()
        sendJSON(conn, 200, gatewayJSONString([
            "device_id": device.id,
            "expires_at": Int64(device.expiresAt!.timeIntervalSince1970),
        ]))
    }

    private func clearPending(_ id: String) {
        locked { if pending?.id == id { pending = nil } }
    }

    private func lockedIdentity() -> P256.KeyAgreement.PrivateKey? {
        locked { identity }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    // MARK: Sealed requests

    private func handleSealed(_ req: GatewayHTTPRequest, conn: NWConnection) async {
        guard let deviceID = req.headers["x-netrunner-device"], !deviceID.isEmpty, deviceID.count <= 128,
              let identity = lockedIdentity() else {
            sendStatus(conn, 401, "Unknown device"); return
        }
        let now = Date()
        let device = locked { paired.first { $0.id == deviceID && $0.isChannelV1 } }
        guard let device, !device.expired(at: now) else {
            sendStatus(conn, 401, "Unknown or expired device; pair again"); return
        }
        var keys: [(P256.KeyAgreement.PublicKey, Bool)] = []
        if let current = device.publicKey.flatMap({ try? GatewayChannel.publicKey($0) }) { keys.append((current, true)) }
        if let previous = device.previousPublicKey.flatMap({ try? GatewayChannel.publicKey($0) }),
           (device.previousValidUntil ?? .distantPast) > now {
            keys.append((previous, false))
        }
        var opened: GatewayChannel.Opened?
        var viaCurrentKey = false
        for (key, isCurrent) in keys {
            if let o = try? GatewayChannel.open(req.body, macKey: identity, deviceKey: key, macID: macID, deviceID: deviceID) {
                opened = o; viaCurrentKey = isCurrent; break
            }
        }
        guard let opened else { sendStatus(conn, 401, "Request not sealed by a paired device"); return }

        let responder = SealedResponder(conn: conn, key: opened.responseKey)
        do {
            try replay.admit(opened, now: now)
        } catch GatewayChannel.Failure.staleClock {
            responder.whole(400, ["error": "This device's clock differs from the Mac's by more than two minutes"]); return
        } catch {
            sendStatus(conn, 401, "Request refused"); return
        }
        markSeen(deviceID, at: now, viaCurrentKey: viaCurrentKey)

        let envelope = opened.envelope
        let body = envelope.body ?? Data()
        switch (envelope.method, envelope.path) {
        case ("GET", "/v1/hello"):
            responder.whole(200, [
                "version": GatewayChannel.version, "mac_id": macID, "device_id": deviceID, "name": name,
                "expires_at": Int64((device.expiresAt ?? now).timeIntervalSince1970),
            ])
        case ("GET", "/v1/models"):
            responder.whole(200, await modelList())
        case ("POST", "/v1/model/prepare"):
            await handlePrepare(body, responder)
        case ("POST", "/v1/chat/completions"):
            await handleChat(body, deviceID: deviceID, responder)
        case ("POST", "/v1/device/rotate"):
            rotate(deviceID, body: body, now: now, viaCurrentKey: viaCurrentKey, responder)
        case ("POST", "/v1/device/revoke"):
            revoke(deviceID: deviceID)
            responder.whole(200, ["revoked": true])
        default:
            responder.whole(404, ["error": "Not Found"])
        }
    }

    /// Rotation rules (review M1, 12-07):
    /// - only inside the last `rotateWithin` (+1 h for clock skew) of the credential's life, so a
    ///   held key cannot be renewed forever at will;
    /// - re-sending the current key changes nothing and does not extend the expiry;
    /// - the previous key may rotate only while the current key has never been used (the reply to
    ///   the first rotation was lost), never to push out a key that is in use.
    private func rotate(_ deviceID: String, body: Data, now: Date, viaCurrentKey: Bool, _ responder: SealedResponder) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = json["device_public_key"] as? String,
              let key = try? GatewayChannel.publicKey(text) else {
            responder.whole(400, ["error": "Bad rotation request"]); return
        }
        let encoded = GatewayChannel.encode(key)
        lock.lock()
        guard let idx = paired.firstIndex(where: { $0.id == deviceID }) else {
            lock.unlock(); responder.whole(401, ["error": "Unknown device"]); return
        }
        var device = paired[idx]
        if device.publicKey == encoded {
            lock.unlock()
            responder.whole(200, ["expires_at": Int64((device.expiresAt ?? now).timeIntervalSince1970)]); return
        }
        if encoded == device.previousPublicKey {
            lock.unlock(); responder.whole(409, ["error": "A new key is required"]); return
        }
        if !viaCurrentKey, device.currentKeyUsed == true {
            lock.unlock(); responder.whole(409, ["error": "Rotate with the current key"]); return
        }
        if viaCurrentKey, let expires = device.expiresAt,
           expires.timeIntervalSince(now) > GatewayChannel.rotateWithin + 3600 {
            lock.unlock(); responder.whole(409, ["error": "Rotation is not due yet"]); return
        }
        do {
            // A retry after a lost reply arrives under the previous key; keep its original grace.
            let gracePeriodRunning = device.previousPublicKey != nil && (device.previousValidUntil ?? .distantPast) > now
            if !gracePeriodRunning {
                device.previousPublicKey = device.publicKey
                device.previousValidUntil = now.addingTimeInterval(GatewayChannel.rotationGrace)
            }
            device.publicKey = encoded
            device.currentKeyUsed = false
        }
        device.expiresAt = now.addingTimeInterval(GatewayChannel.credentialLifetime)
        paired[idx] = device
        persistPairedLocked()
        lock.unlock()
        onPairedChanged?()
        responder.whole(200, ["expires_at": Int64(device.expiresAt!.timeIntervalSince1970)])
    }

    private func modelList() async -> [String: Any] {
        var data: [[String: Any]] = []
        for p in providers {
            for model in await p.listModelInfo() {
                var item: [String: Any] = ["id": "\(p.id)/\(model.id)", "object": "model", "owned_by": p.id]
                if let displayName = model.displayName, !displayName.isEmpty { item["display_name"] = displayName }
                if let agent = model.agent { item["netrunner_agent"] = agent.json }
                data.append(item)
            }
        }
        return ["object": "list", "data": data]
    }

    /// Called when a model is selected. Ollama loads it; other providers do nothing.
    private func handlePrepare(_ body: Data, _ responder: SealedResponder) async {
        let (providerID, bareModel) = routeModel(GatewayBody.model(body) ?? "")
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            responder.whole(404, ["error": "Unknown provider"]); return
        }
        guard !bareModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            responder.whole(400, ["error": "Missing model"]); return
        }
        do {
            let result = try await provider.prepare(model: bareModel)
            responder.whole(200, ["ok": true, "provider": providerID, "model": bareModel, "status": result.status,
                                  "loaded": result.loaded, "detail": result.detail ?? ""])
        } catch {
            // The log names the provider and the kind of failure only: provider error text can
            // quote the prompt or the command line. The device gets the full text, sealed.
            print("[gateway] provider \(providerID) prepare failed (\(GatewayLogPolicy.kind(error)))")
            responder.whole(502, ["error": "Provider \(providerID) prepare error: \(error.localizedDescription)"])
        }
    }

    /// Routes by the model's provider prefix; no prefix means the default provider.
    ///
    /// Authorization is not a one-time check at the door (review M3, 12-07). The provider run is
    /// registered under the device, `revoke` cancels it (the provider then stops its HTTP stream
    /// or terminates its process), and every line is re-checked against the device's
    /// authorization under the gateway lock, so once `revoke` returns nothing more of that run
    /// reaches the device. A stopped run ends with a sealed `device.revoked` event and no [DONE],
    /// so the device never reads it as complete.
    private func handleChat(_ body: Data, deviceID: String, _ responder: SealedResponder) async {
        let (providerID, bareModel) = routeModel(GatewayBody.model(body) ?? "")
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            responder.whole(404, ["error": "Unknown provider"]); return
        }
        guard !bareModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            responder.whole(400, ["error": "Missing model"]); return
        }
        let health = await provider.health()
        guard health.reachable else {
            responder.whole(502, ["error": "Provider \(providerID) unavailable: \(health.detail ?? "unknown error")"]); return
        }
        if !health.models.isEmpty, !health.models.contains(bareModel) {
            responder.whole(404, ["error": "Model \(bareModel) not found on provider \(providerID)"]); return
        }
        responder.head(200, "text/event-stream")
        let rewritten = GatewayBody.rewriteModel(body, to: bareModel)
        let runID = UUID()
        let job: Task<Void, Error>? = locked {
            guard isAuthorizedLocked(deviceID, at: Date()) else { return nil }
            let job = Task<Void, Error> { [weak self] in
                try await provider.chat(model: bareModel, body: rewritten, yield: { line in
                    self?.sendIfAuthorized(deviceID, Data(line.utf8), responder)
                })
            }
            work[deviceID, default: [:]][runID] = job
            return job
        }
        guard let job else { endRevoked(responder); return }
        var failure: Error?
        do {
            try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        } catch {
            failure = error
        }
        locked {
            work[deviceID]?[runID] = nil
            if work[deviceID]?.isEmpty == true { work[deviceID] = nil }
        }
        guard isAuthorized(deviceID) else { endRevoked(responder); return }
        if let error = failure {
            print("[gateway] provider \(providerID) chat failed (\(GatewayLogPolicy.kind(error)))")
            let payload: [String: Any] = ["choices": [["delta": ["content": "\nProvider \(providerID) error: \(error.localizedDescription)"]]]]
            responder.chunk(Data("data: \(gatewayJSONString(payload))\n\n".utf8))
        }
        responder.end()
    }

    /// The sealed event that ends a stream whose device lost its authorization mid-run.
    static let revokedEvent: String = "data: " + gatewayJSONString(["error": [
        "code": "device.revoked", "message": "This device was removed on the Mac; the work was stopped.",
    ]]) + "\n\n"

    private func endRevoked(_ responder: SealedResponder) {
        responder.chunk(Data(Self.revokedEvent.utf8))
        responder.end()
    }

    private func isAuthorizedLocked(_ deviceID: String, at now: Date) -> Bool {
        paired.contains { $0.id == deviceID && $0.isChannelV1 && !$0.expired(at: now) }
    }

    func isAuthorized(_ deviceID: String) -> Bool { locked { isAuthorizedLocked(deviceID, at: Date()) } }

    /// Sends one line of provider output only while the device is still authorized. Holding the
    /// gateway lock makes `revoke` a clean cut: no line is sent after it returns.
    private func sendIfAuthorized(_ deviceID: String, _ data: Data, _ responder: SealedResponder) {
        locked {
            guard isAuthorizedLocked(deviceID, at: Date()) else { return }
            responder.chunk(data)
        }
    }

    private func routeModel(_ requested: String) -> (providerID: String, bareModel: String) {
        if let slash = requested.firstIndex(of: "/") {
            return (String(requested[..<slash]), String(requested[requested.index(after: slash)...]))
        }
        return (defaultProviderID, requested)
    }

    // MARK: Plain responses (pairing and refusals only; nothing a device relies on)

    private func sendStatus(_ conn: NWConnection, _ code: Int, _ text: String) {
        sendJSON(conn, code, gatewayJSONString(["error": text]), reason: HTTPReason.phrase(for: code))
    }

    private func sendJSON(_ conn: NWConnection, _ code: Int, _ body: String, reason: String = "OK") {
        let head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        conn.send(content: Data((head + body).utf8), isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func isAllowedPairOrigin(_ req: GatewayHTTPRequest) -> Bool {
        PairOriginPolicy.allows(origin: req.headers["origin"], referer: req.headers["referer"])
    }

    // MARK: Paired-device store

    private func markSeen(_ deviceID: String, at now: Date, viaCurrentKey: Bool = false) {
        var changed = false
        lock.lock()
        if let idx = paired.firstIndex(where: { $0.id == deviceID }) {
            let firstUseOfCurrentKey = viaCurrentKey && paired[idx].currentKeyUsed != true
            if firstUseOfCurrentKey { paired[idx].currentKeyUsed = true }
            if firstUseOfCurrentKey || (paired[idx].lastSeenAt.map({ now.timeIntervalSince($0) > 30 }) ?? true) {
                paired[idx].lastSeenAt = now
                persistPairedLocked()
                changed = true
            }
        }
        lock.unlock()
        if changed { onPairedChanged?() }
    }

    /// Paired devices, most recently seen first.
    func pairedDevicesSnapshot() -> [PairedDevice] {
        lock.lock(); defer { lock.unlock() }
        return paired.sorted { ($0.lastSeenAt ?? $0.pairedAt) > ($1.lastSeenAt ?? $1.pairedAt) }
    }

    /// Forgets a device. Its key stops working for the next request, and work it started that
    /// is still running is cancelled (review M3).
    func revoke(deviceID: String) {
        lock.lock()
        paired.removeAll { $0.id == deviceID }
        persistPairedLocked()
        let running = work.removeValue(forKey: deviceID).map { Array($0.values) } ?? []
        lock.unlock()
        running.forEach { $0.cancel() }
        onPairedChanged?()
    }

    private func persistPairedLocked() {
        guard let identity else { return }
        Self.savePaired(paired, macID: macID, identity: identity)
    }

    static func pairedDefaultsKey(macID: String) -> String {
        "PhoneClaw.gateway.pairedDevices.\(macID)"
    }

    /// The paired list sits in preferences, which any process of this user can write. It is
    /// stored with an HMAC under a key derived from the Mac's identity key (held in the NetRunner
    /// Key Service), so adding a device's public key there without that key is detected.
    private struct StoredPairings: Codable {
        let rows: Data
        let mac: Data
    }

    private static func storeKey(macID: String, identity: P256.KeyAgreement.PrivateKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: identity.rawRepresentation),
                               salt: Data("nr-paired-store/1".utf8), info: Data(macID.utf8), outputByteCount: 32)
    }

    /// Loads channel-v1 pairings. A list that is unsigned (pre-v1 bearer-token rows) or fails its
    /// HMAC is discarded whole: those devices pair again.
    static func loadPaired(macID: String, identity: P256.KeyAgreement.PrivateKey) -> [PairedDevice] {
        let defaultsKey = pairedDefaultsKey(macID: macID)
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        guard let stored = try? JSONDecoder().decode(StoredPairings.self, from: data),
              HMAC<SHA256>.isValidAuthenticationCode(stored.mac, authenticating: stored.rows,
                                                      using: storeKey(macID: macID, identity: identity)),
              let list = try? JSONDecoder().decode([PairedDevice].self, from: stored.rows) else {
            print("[gateway] stored pairings were unsigned or altered; every device must pair again")
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return []
        }
        let usable = list.filter(\.isChannelV1)
        if usable.count != list.count { savePaired(usable, macID: macID, identity: identity) }
        return usable
    }

    static func savePaired(_ list: [PairedDevice], macID: String, identity: P256.KeyAgreement.PrivateKey) {
        guard let rows = try? JSONEncoder().encode(list) else { return }
        let mac = Data(HMAC<SHA256>.authenticationCode(for: rows, using: storeKey(macID: macID, identity: identity)))
        if let data = try? JSONEncoder().encode(StoredPairings(rows: rows, mac: mac)) {
            UserDefaults.standard.set(data, forKey: pairedDefaultsKey(macID: macID))
        }
    }
}

/// Writes one sealed response: HTTP 200 framing on the outside, the real status inside.
private final class SealedResponder: @unchecked Sendable {
    private let conn: NWConnection
    private var sealer: GatewayChannel.FrameSealer
    private let lock = NSLock()
    private var started = false

    init(conn: NWConnection, key: SymmetricKey) {
        self.conn = conn
        self.sealer = GatewayChannel.FrameSealer(key: key)
    }

    func head(_ status: Int, _ contentType: String) {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        let outer = "HTTP/1.1 200 OK\r\nContent-Type: \(GatewayChannel.framedContentType)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let head = (try? JSONEncoder().encode(GatewayChannel.ResponseHead(status: status, contentType: contentType))) ?? Data()
        var out = Data(outer.utf8)
        if let frame = try? sealer.seal(head) { out.append(frame) }
        conn.send(content: out, isComplete: false, completion: .contentProcessed { _ in })
    }

    func chunk(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var offset = 0
        var out = Data()
        while offset < data.count {
            let end = min(data.count, offset + GatewayChannel.maxFrame)
            guard let frame = try? sealer.seal(data.subdata(in: offset..<end)) else { break }
            out.append(frame)
            offset = end
        }
        conn.send(content: out, isComplete: false, completion: .contentProcessed { _ in })
    }

    func end() {
        lock.lock(); defer { lock.unlock() }
        let frame = (try? sealer.seal(Data(), final: true)) ?? Data()
        let conn = conn
        conn.send(content: frame, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    func whole(_ status: Int, _ json: [String: Any]) {
        head(status, "application/json")
        chunk(Data(gatewayJSONString(json).utf8))
        end()
    }
}

private enum HTTPReason {
    static func phrase(for code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 408: return "Request Timeout"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 426: return "Upgrade Required"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }
}

private func gatewayJSONString(_ object: Any) -> String {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object),
          let string = String(data: data, encoding: .utf8) else {
        return "{\"error\":\"JSON encoding failed\"}"
    }
    return string
}

/// What the gateway may write to its log (stdout, which the login agent keeps in
/// ~/Library/Logs/NetRunnerGateway): event names, provider ids and error kinds, never prompts,
/// replies, command lines or provider error text.
enum GatewayLogPolicy {
    static let logLimit: UInt64 = 5 << 20

    /// The error's type and case name, without associated text.
    static func kind(_ error: Error) -> String {
        let type = String(describing: Swift.type(of: error))
        let mirror = Mirror(reflecting: error)
        if let label = mirror.children.first?.label { return type + "." + label }
        let text = String(describing: error)
        let caseName = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        return caseName.isEmpty ? type : type + "." + caseName
    }

    /// Owner-only log folder and file; the file is emptied when it passes `logLimit` (launchd
    /// appends, so writing continues at the start). Called when the gateway starts.
    static func trim(_ log: URL) {
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: log.deletingLastPathComponent().path)
        guard let attributes = try? fm.attributesOfItem(atPath: log.path) else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path)
        if let size = attributes[.size] as? UInt64, size > logLimit, let handle = try? FileHandle(forWritingTo: log) {
            try? handle.truncate(atOffset: 0)
            try? handle.close()
        }
    }

    /// Owner-only record of sealed requests seen in the clock window (review M2): replay
    /// protection that survives a gateway restart.
    static var replayStore: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NetRunnerGateway/replay-guard.json")
    }

    static var defaultLog: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/NetRunnerGateway/gateway.log")
    }
}
