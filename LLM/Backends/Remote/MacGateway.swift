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
    /// Pairing and every other unsealed request carry a few hundred bytes (review M5).
    static let maxSmallBodyBytes = 16 * 1024

    /// Body limit by route: only a sealed request may be large; everything else is small.
    static func maxBody(method: String, path: String) -> Int {
        (method == "POST" && path == "/v1/sealed") ? maxBodyBytes : maxSmallBodyBytes
    }

    enum Problem: Equatable { case headerTooLarge, bodyTooLarge, chunked, malformed }

    /// Parses an accumulated buffer; nil while the header or body is still incomplete.
    static func parse(_ buffer: Data) -> GatewayHTTPRequest? {
        guard case .complete(let request)? = try? scan(buffer) else { return nil }
        return request
    }

    /// `awaitingBody`: the header is complete and valid; this many body bytes are declared.
    enum Scan { case incomplete, awaitingBody(Int), complete(GatewayHTTPRequest) }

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
        guard contentLength <= maxBody(method: String(parts[0]), path: String(parts[1])) else {
            throw ProblemError(problem: .bodyTooLarge)
        }
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= contentLength else { return .awaitingBody(contentLength) }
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

/// A revoked device's tombstone: its id and the keys it held when it was revoked, kept until its
/// credential would have expired. A request sealed by one of those keys can be opened, so the Mac
/// answers it with a sealed "revoked" the device can trust, instead of an unsealed refusal that
/// anything at the Mac's address could send (12-07 verification of fb9b964). Public keys only.
struct RevokedDevice: Sendable, Hashable, Codable {
    let id: String
    let publicKeys: [String]
    let revokedAt: Date
    /// After this the device's own credential has expired and it forgets the Mac by itself.
    let until: Date

    static let limit = 1024

    init(id: String, publicKeys: [String], revokedAt: Date, until: Date) {
        self.id = id; self.publicKeys = publicKeys; self.revokedAt = revokedAt; self.until = until
    }

    init(revoking device: PairedDevice, at now: Date) {
        var keys = device.publicKey.map { [$0] } ?? []
        if let previous = device.previousPublicKey, (device.previousValidUntil ?? .distantPast) > now { keys.append(previous) }
        self.init(id: device.id, publicKeys: keys, revokedAt: now,
                  until: max(device.expiresAt ?? now, device.previousValidUntil ?? now))
    }

    /// Live tombstones only, newest `limit` kept.
    static func pruned(_ list: [RevokedDevice], now: Date) -> [RevokedDevice] {
        let live = list.filter { $0.until > now }.sorted { $0.revokedAt > $1.revokedAt }
        return Array(live.prefix(limit))
    }
}

/// The paired-device store as loaded or saved: devices, tombstones and the store's version.
struct PairedStore: Equatable {
    var devices: [PairedDevice] = []
    var revoked: [RevokedDevice] = []
    /// Raised on every security-relevant change (pair, revoke, rotate, first use of a rotated
    /// key) and mirrored in a `GatewayStoreAnchor`; an older copy of the store is refused.
    var epoch: UInt64 = 0
}

/// What loading the store found.
enum PairedStoreState: String, Equatable, Sendable {
    case fresh            // nothing stored yet
    case loaded
    case migratedFromV1   // unversioned store from before 12-07, accepted once
    case discardedAltered // unsigned or HMAC failed: every device pairs again
    case rolledBack       // older than the anchor (or anchor missing): every device pairs again
}

/// Where the store's version is kept so that copying an older store file back cannot roll it
/// back (review M6, 12-07). The app keeps it in the NetRunner Key Service next to the identity key.
protocol GatewayStoreAnchor: AnyObject {
    func read() throws -> UInt64?
    func write(_ epoch: UInt64) throws
}

final class KeyServiceStoreAnchor: GatewayStoreAnchor {
    static let service = "ai.phoneclaw.gateway.store-version"
    private let keys: NetRunnerKeyService
    private let slot: NetRunnerKeySlot

    init(keys: NetRunnerKeyService, macID: String) {
        self.keys = keys
        self.slot = NetRunnerKeySlot(service: Self.service, account: macID, access: .afterFirstUnlock)
    }

    func read() throws -> UInt64? {
        guard let raw = try GatewayIdentity.readStrict(slot, keys: keys, actor: "gateway.store") else { return nil }
        guard let value = String(data: raw, encoding: .utf8).flatMap(UInt64.init) else {
            throw GatewayIdentityError.damaged(slot.id)
        }
        return value
    }

    func write(_ epoch: UInt64) throws {
        try keys.store(String(epoch), in: slot, actor: "gateway.store")
    }
}

/// In-process anchor, shared per macID so gateway restarts inside one process (tests) see it.
/// Used only when the gateway is given an identity key directly (tests), never by the app.
final class MemoryStoreAnchor: GatewayStoreAnchor, @unchecked Sendable {
    private static let lock = NSLock()
    private static var anchors: [String: MemoryStoreAnchor] = [:]
    static func shared(macID: String) -> MemoryStoreAnchor {
        lock.lock(); defer { lock.unlock() }
        if let anchor = anchors[macID] { return anchor }
        let anchor = MemoryStoreAnchor()
        anchors[macID] = anchor
        return anchor
    }

    private let lock = NSLock()
    private var value: UInt64?
    var failWrites = false
    func read() throws -> UInt64? { lock.lock(); defer { lock.unlock() }; return value }
    func write(_ epoch: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        if failWrites { throw NetRunnerKeyServiceError.storage(-1) }
        value = epoch
    }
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

    /// Loads the identity, or creates one only when none was ever stored. A key that exists but
    /// cannot be read (Keychain prompt denied, item locked) or does not parse is an error, never a
    /// reason to make a new one: a new identity silently breaks every paired phone (review M6).
    static func loadOrCreate(macID: String, keys: NetRunnerKeyService = .shared) throws -> P256.KeyAgreement.PrivateKey {
        let slot = slot(macID: macID)
        if let raw = try readStrict(slot, keys: keys, actor: "gateway.identity") {
            guard let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) else {
                throw GatewayIdentityError.damaged(slot.id)
            }
            return key
        }
        let key = P256.KeyAgreement.PrivateKey()
        try keys.store(key.rawRepresentation, in: slot, actor: "gateway.identity")
        return key
    }

    /// nil only when the slot holds nothing. The Keychain answers a denied or cancelled prompt
    /// like a missing item, so an item that exists but reads as nothing is reported as unreadable.
    static func readStrict(_ slot: NetRunnerKeySlot, keys: NetRunnerKeyService, actor: String) throws -> Data? {
        if let raw = try keys.reveal(slot, actor: actor) { return raw }
        if keys.contains(slot) { throw GatewayIdentityError.unreadable(slot.id) }
        return nil
    }

    /// Forgets the identity: every paired device must pair again.
    static func forget(macID: String, keys: NetRunnerKeyService = .shared) throws {
        try keys.forget(slot(macID: macID), actor: "gateway.identity")
    }
}

/// Why the gateway refused to start rather than replace a key it could not read.
enum GatewayIdentityError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case damaged(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let slot):
            return "The gateway could not read its key from the Keychain (\(slot)): access was denied or the "
                + "Keychain is locked. It did not make a new key, because every paired phone would stop working. "
                + "Allow NetRunner Gateway to use the Keychain item and start the gateway again."
        case .damaged(let slot):
            return "The gateway's key in the Keychain (\(slot)) is damaged. It did not make a new key on its own. "
                + "Delete that Keychain item to start over; every phone must then pair again."
        }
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

    /// Keys a peer is counted under for connection and pairing limits (review M5: keyed on the
    /// address text alone, a peer could rotate IPv6 addresses inside its /64 to escape them).
    /// IPv4 and IPv4-mapped addresses count by address; IPv6 by address and by its /64.
    static func limitKeys(_ peerText: String) -> [String] {
        let bare = peerText.split(separator: "%").first.map(String.init) ?? peerText
        if let v4 = IPv4Address(bare) { return ["v4:\(v4)"] }
        guard let v6 = IPv6Address(bare) else { return ["name:\(bare)"] }
        let b = [UInt8](v6.rawValue)
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
            return ["v4:\(b[12]).\(b[13]).\(b[14]).\(b[15])"]
        }
        let prefix = stride(from: 0, to: 8, by: 2).map { String(format: "%02x%02x", b[$0], b[$0 + 1]) }.joined(separator: ":")
        return ["v6:\(GatewayChannel.hex(b))", "v6/64:\(prefix)"]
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
    /// All addresses of one IPv6 /64 together (M5).
    static let maxConnectionsPerPrefix = 32
    static let receiveDeadline: TimeInterval = 30
    static let pairingWindow: TimeInterval = 120
    /// Pairing starts in any 10 minutes: per peer key, and for everyone together (M4). One peer
    /// can no longer use up the whole budget or hold the only pairing slot.
    static let pairingAttemptsPerPeer = 5
    /// All addresses of one IPv6 /64 together. Higher than per peer because every link-local
    /// device shares fe80::/64.
    static let pairingAttemptsPerPrefix = 15
    static let pairingAttemptsPerTenMinutes = 30
    /// Pairings waiting for their reveal at once, at most one per peer key (M4).
    static let maxPendingPairings = 8
    /// Body bytes declared by requests not yet authenticated, all connections together (M5).
    static let preAuthBodyBudget = 64 * 1024 * 1024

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
    /// Tombstones of revoked devices (sealed "revoked" answers).
    private var revoked: [RevokedDevice] = []
    private var epoch: UInt64 = 0
    /// The version last read from or written to the anchor.
    private var anchoredEpoch: UInt64?
    private var anchor: GatewayStoreAnchor?
    private let keyService: NetRunnerKeyService?
    private let anchorOverride: GatewayStoreAnchor?
    private var _storeState: PairedStoreState = .fresh
    private let replay: GatewayChannel.ReplayGuard
    private var connectionsByPeer: [String: Int] = [:]
    private var connectionCount = 0
    private var pendings: [String: PendingPairing] = [:]   // by pairing id
    private var pairingAttempts: [(at: Date, keys: [String])] = []
    /// True while the owner is being asked about a pairing: one prompt at a time (M4).
    private var prompting = false
    private let budget = PreAuthBudget(limit: MacGateway.preAuthBodyBudget)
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
        let keys: [String]
        let created: Date
        var finishing = false
    }

    /// - identity: the Mac's channel key; when nil it is loaded from (or created in) the
    ///   NetRunner Key Service at start.
    /// - allowPeer: which peers may connect; defaults to `GatewayPeerPolicy.isLocal`.
    /// - replayStore: file that keeps the replay record across restarts (the app passes one;
    ///   nil keeps it in memory only).
    /// - keys: key service for the identity and the store anchor (default: the shared one).
    /// - storeAnchor: where the paired-device store's version is kept. Default: the key service;
    ///   with an `identity` given directly and no `keys` (tests), an in-process anchor.
    init(
        port: UInt16, macID: String, name: String,
        providers: [GatewayProvider], defaultProviderID: String,
        identity: P256.KeyAgreement.PrivateKey? = nil,
        onPairRequest: (@Sendable (GatewayPairRequest) async -> Bool)? = nil,
        onPairedChanged: (@Sendable () -> Void)? = nil,
        onRuntimeEvent: (@Sendable (String) -> Void)? = nil,
        allowPeer: (@Sendable (NWEndpoint.Host?) -> Bool)? = nil,
        replayStore: URL? = nil,
        keys: NetRunnerKeyService? = nil,
        storeAnchor: GatewayStoreAnchor? = nil
    ) {
        self.keyService = keys
        self.anchorOverride = storeAnchor
        _ = replayStore
        self.replay = GatewayChannel.ReplayGuard()
        self.port = port; self.macID = macID; self.name = name
        self.providers = providers; self.defaultProviderID = defaultProviderID
        self.identityOverride = identity
        self.onPairRequest = onPairRequest
        self.onPairedChanged = onPairedChanged
        self.onRuntimeEvent = onRuntimeEvent
        self.allowPeer = allowPeer ?? { host in host.map(GatewayPeerPolicy.isLocal) ?? false }
        self.paired = []   // loaded at start, once the identity key is available
    }

    /// What loading the paired-device store found at start.
    var storeState: PairedStoreState { locked { _storeState } }

    /// The Mac's channel public key, for display and tests.
    var publicKey: P256.KeyAgreement.PublicKey? { lock.lock(); defer { lock.unlock() }; return identity?.publicKey }

    /// Starts listening. Binding can fail transiently (the previous socket still closing after
    /// a restart, or the network not ready at login); the listener then retries with backoff.
    func start() throws {
        guard NWEndpoint.Port(rawValue: port) != nil else {
            throw NSError(domain: "MacGateway", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad port"])
        }
        let keys = keyService ?? .shared
        let key = try identityOverride ?? GatewayIdentity.loadOrCreate(macID: macID, keys: keys)
        let storeAnchor: GatewayStoreAnchor = anchorOverride
            ?? ((identityOverride == nil || keyService != nil) ? KeyServiceStoreAnchor(keys: keys, macID: macID)
                                                               : MemoryStoreAnchor.shared(macID: macID))
        // An unreadable anchor stops the start (thrown), like an unreadable identity key.
        let recorded = try storeAnchor.read()
        let (stored, state) = try Self.loadStore(macID: macID, identity: key, anchor: storeAnchor)
        lock.lock()
        identity = key; anchor = storeAnchor; paired = stored.devices; revoked = stored.revoked; epoch = stored.epoch
        anchoredEpoch = recorded
        _storeState = state; stopped = false
        // Anything but a clean load is rewritten at once under a new version.
        if state != .loaded && state != .fresh { persistPairedLocked(bump: true) }
        lock.unlock()
        switch state {
        case .rolledBack:
            print("[gateway] stored pairings are older than their recorded version; every device must pair again")
            onRuntimeEvent?("Stored pairings were replaced by an older copy; every device must pair again")
        case .discardedAltered:
            print("[gateway] stored pairings were unsigned or altered; every device must pair again")
            onRuntimeEvent?("Stored pairings were altered; every device must pair again")
        default: break
        }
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
        lock.lock(); stopped = true; pendings = [:]; lock.unlock()
        listener?.cancel(); listener = nil
    }

    // MARK: Connections

    private final class ConnectionState: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func markDone() -> Bool { lock.lock(); defer { lock.unlock() }; let was = done; done = true; return !was }
    }

    private static func limit(forKey key: String) -> Int {
        key.hasPrefix("v6/64:") ? maxConnectionsPerPrefix : maxConnectionsPerPeer
    }

    private func accept(_ conn: NWConnection) {
        let (host, peer) = GatewayPeerPolicy.describe(conn.endpoint)
        guard allowPeer(host) else { conn.cancel(); return }
        let keys = GatewayPeerPolicy.limitKeys(peer)
        lock.lock()
        let admitted = connectionCount < Self.maxConnections
            && keys.allSatisfy { (connectionsByPeer[$0] ?? 0) < Self.limit(forKey: $0) }
        if admitted { connectionCount += 1; keys.forEach { connectionsByPeer[$0, default: 0] += 1 } }
        lock.unlock()
        guard admitted else { conn.cancel(); return }

        let released = ConnectionState()
        let reservation = PreAuthBudget.Reservation(budget)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                reservation.release()
                guard released.markDone(), let self else { return }
                self.lock.lock()
                self.connectionCount -= 1
                for key in keys {
                    let left = (self.connectionsByPeer[key] ?? 1) - 1
                    self.connectionsByPeer[key] = left > 0 ? left : nil
                }
                self.lock.unlock()
            default: break
            }
        }
        conn.start(queue: .global())
        let received = ConnectionState()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.receiveDeadline) {
            if received.markDone() { conn.cancel() }
        }
        receive(conn, buffer: ReceiveBuffer(), peer: peer, received: received, reservation: reservation)
    }

    /// Grows in place (M5: the buffer used to be copied whole on every receive).
    private final class ReceiveBuffer: @unchecked Sendable { var data = Data() }

    private func receive(_ conn: NWConnection, buffer: ReceiveBuffer, peer: String, received: ConnectionState,
                         reservation: PreAuthBudget.Reservation) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if let data, !data.isEmpty { buffer.data.append(data) }
            do {
                switch try GatewayHTTPRequest.scan(buffer.data) {
                case .complete(let req):
                    reservation.release()
                    guard received.markDone() else { return }   // deadline already fired
                    Task { await self.route(req, peer: peer, conn: conn) }
                case .awaitingBody(let declared):
                    // A large unauthenticated body must fit the shared budget (M5).
                    guard reservation.hold(declared) else {
                        guard received.markDone() else { return }
                        self.sendStatus(conn, 503, "Gateway busy; try again"); return
                    }
                    fallthrough
                case .incomplete:
                    if isComplete || error != nil { conn.cancel() } else {
                        self.receive(conn, buffer: buffer, peer: peer, received: received, reservation: reservation)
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
        let keys = GatewayPeerPolicy.limitKeys(peer)
        lock.lock()
        // Review M4: several pairings may wait at once, one per peer key, each peer with its own
        // attempt budget, so one LAN peer can no longer hold the only slot or spend everyone's.
        pairingAttempts.removeAll { now.timeIntervalSince($0.at) > 600 }
        pendings = pendings.filter { now.timeIntervalSince($0.value.created) < Self.pairingWindow }
        // One waiting attempt per address (keys[0]); a /64 only shares the attempt budget.
        if let mine = pendings.values.first(where: { $0.keys.first == keys.first }) {
            guard !mine.finishing else {
                lock.unlock(); sendStatus(conn, 429, "This device's pairing is waiting for the owner"); return
            }
            pendings[mine.id] = nil   // a peer starting again replaces its own attempt
        }
        let withinBudget = keys.allSatisfy { key in
            let used = pairingAttempts.filter { $0.keys.contains(key) }.count
            return used < (key.hasPrefix("v6/64:") ? Self.pairingAttemptsPerPrefix : Self.pairingAttemptsPerPeer)
        }
        guard withinBudget, pairingAttempts.count < Self.pairingAttemptsPerTenMinutes else {
            lock.unlock(); sendStatus(conn, 429, "Too many pairing attempts; try again later"); return
        }
        guard pendings.count < Self.maxPendingPairings else {
            lock.unlock(); sendStatus(conn, 429, "Too many pairings in progress; try again shortly"); return
        }
        pairingAttempts.append((now, keys))
        let attempt = PendingPairing(id: GatewayChannel.randomBytes(16).base64EncodedString(),
                                     name: GatewayPeerPolicy.sanitizedName(json["name"] as? String),
                                     commitment: commitment, macNonce: GatewayChannel.randomBytes(16),
                                     peer: peer, keys: keys, created: now)
        pendings[attempt.id] = attempt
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
        enum Claim { case claimed(PendingPairing), expired, ownerBusy }
        let claim: Claim = locked {
            guard var attempt = pendings[pairingID], !attempt.finishing, attempt.peer == peer,
                  started.timeIntervalSince(attempt.created) < Self.pairingWindow else { return .expired }
            let raw = deviceKey.x963Representation
            guard GatewayChannel.commitment(devicePublicKey: raw, deviceNonce: deviceNonce) == attempt.commitment else {
                pendings[pairingID] = nil
                return .expired
            }
            // One owner prompt at a time (M4): a second device cannot stack a prompt over the
            // one the owner is reading. It may retry its finish while its window lasts.
            guard !prompting else { return .ownerBusy }
            prompting = true
            attempt.finishing = true
            pendings[pairingID] = attempt
            return .claimed(attempt)
        }
        let attempt: PendingPairing
        switch claim {
        case .claimed(let a): attempt = a
        case .ownerBusy: sendStatus(conn, 429, "The owner is answering another pairing; try again"); return
        case .expired: sendStatus(conn, 403, "Pairing refused or expired; start again"); return
        }

        let raw = deviceKey.x963Representation
        let code = GatewayChannel.comparisonCode(macID: macID, macPublicKey: identity.publicKey.x963Representation,
                                                 devicePublicKey: raw, deviceNonce: deviceNonce,
                                                 macNonce: attempt.macNonce)
        let approved = await (onPairRequest?(GatewayPairRequest(name: attempt.name, peer: peer, code: code)) ?? false)
        locked { prompting = false }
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
        locked { paired.append(device); persistPairedLocked(bump: true) }
        onPairedChanged?()
        sendJSON(conn, 200, gatewayJSONString([
            "device_id": device.id,
            "expires_at": Int64(device.expiresAt!.timeIntervalSince1970),
        ]))
    }

    private func clearPending(_ id: String) {
        locked { pendings[id] = nil }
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
        let (device, tombstone) = locked {
            (paired.first { $0.id == deviceID && $0.isChannelV1 }, revoked.first { $0.id == deviceID && $0.until > now })
        }
        // A revoked or expired device is told so in a sealed answer, which proves it comes from
        // this Mac; only that (or its own expiry) lets the device delete its pairing. Anything
        // that cannot be opened with a key the Mac holds or held for that id stays an unsealed
        // 401, which a device never acts on (H2).
        guard let device else {
            if let tombstone,
               let opened = Self.open(req.body, identity: identity, keys: tombstone.publicKeys, macID: macID, deviceID: deviceID) {
                SealedResponder(conn: conn, key: opened.responseKey).whole(401, Self.revokedAnswer)
            } else {
                sendStatus(conn, 401, "Unknown or expired device; pair again")
            }
            return
        }
        if device.expired(at: now) {
            if let opened = Self.open(req.body, identity: identity, keys: [device.publicKey].compactMap { $0 },
                                      macID: macID, deviceID: deviceID) {
                SealedResponder(conn: conn, key: opened.responseKey).whole(401, Self.expiredAnswer)
            } else {
                sendStatus(conn, 401, "Unknown or expired device; pair again")
            }
            return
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

    /// The sealed answers that end a pairing on the device (GatewayClient `.revoked`).
    static let revokedAnswer: [String: Any] = [
        "error": "This device was removed on the Mac; pair again", "code": GatewayChannel.revokedCode, "revoked": true,
    ]
    static let expiredAnswer: [String: Any] = [
        "error": "This device's pairing expired; pair again", "code": GatewayChannel.expiredCode,
    ]

    private static func open(_ wire: Data, identity: P256.KeyAgreement.PrivateKey, keys: [String],
                             macID: String, deviceID: String) -> GatewayChannel.Opened? {
        for text in keys {
            guard let key = try? GatewayChannel.publicKey(text) else { continue }
            if let opened = try? GatewayChannel.open(wire, macKey: identity, deviceKey: key, macID: macID, deviceID: deviceID) {
                return opened
            }
        }
        return nil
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
            lock.unlock(); responder.whole(401, Self.revokedAnswer); return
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
        persistPairedLocked(bump: true)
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
    /// The device's right to this run is not checked once at the door (review M3, 12-07). The provider run is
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
            if firstUseOfCurrentKey || (paired[idx].lastSeenAt.map({ now.timeIntervalSince($0) > 30 }) != false) {
                paired[idx].lastSeenAt = now
                // Last-seen alone is not security-relevant; the first use of a rotated key is (M1).
                persistPairedLocked(bump: firstUseOfCurrentKey)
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
    /// The device's keys are kept as a tombstone so its next request gets a sealed "revoked".
    func revoke(deviceID: String) {
        let now = Date()
        lock.lock()
        var tombstones = revoked
        if let device = paired.first(where: { $0.id == deviceID }) {
            tombstones.append(RevokedDevice(revoking: device, at: now))
        }
        revoked = RevokedDevice.pruned(tombstones, now: now)
        paired.removeAll { $0.id == deviceID }
        persistPairedLocked(bump: true)
        let running = work.removeValue(forKey: deviceID).map { Array($0.values) } ?? []
        lock.unlock()
        running.forEach { $0.cancel() }
        onPairedChanged?()
    }

    /// Saves the store; `bump` raises its version first (every security-relevant change).
    private func persistPairedLocked(bump: Bool) {
        guard let identity, let anchor else { return }
        let next = PairedStore(devices: paired, revoked: RevokedDevice.pruned(revoked, now: Date()),
                               epoch: bump ? epoch + 1 : epoch)
        do {
            try Self.saveStore(next, macID: macID, identity: identity, anchor: anchor, recorded: anchoredEpoch)
            anchoredEpoch = max(anchoredEpoch ?? 0, next.epoch)
        } catch {
            // The store itself was written; only its version could not be recorded, so an older
            // copy restored from now on would not be detected. Say so; never hide it.
            print("[gateway] could not record the paired-device store version (\(GatewayLogPolicy.kind(error)))")
            onRuntimeEvent?("Could not record the paired-device store version; check Keychain access")
        }
        epoch = next.epoch
    }

    static func pairedDefaultsKey(macID: String) -> String {
        "PhoneClaw.gateway.pairedDevices.\(macID)"
    }

    /// The paired list sits in preferences, which any process of this user can write. It is
    /// stored with an HMAC under a key derived from the Mac's identity key (held in the NetRunner
    /// Key Service), so adding a device's public key there without that key is detected.
    ///
    /// Version 2 (review M6, 12-07) adds tombstones and a version number covered by the HMAC and
    /// mirrored in a `GatewayStoreAnchor` outside the preferences: a validly signed but older
    /// copy put back (one from before a revocation, say) is refused, so it cannot bring a revoked
    /// device back.
    private struct StoredPairingsV1: Codable {
        let rows: Data
        let mac: Data
    }

    private struct StoredPairingsV2: Codable {
        let version: Int
        let epoch: UInt64
        let body: Data
        let mac: Data
    }

    private struct StoreBody: Codable {
        var devices: [PairedDevice]
        var revoked: [RevokedDevice]
    }

    private static func storeKey(macID: String, identity: P256.KeyAgreement.PrivateKey, version: Int) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: identity.rawRepresentation),
                               salt: Data("nr-paired-store/\(version)".utf8), info: Data(macID.utf8), outputByteCount: 32)
    }

    private static func authenticated(epoch: UInt64, body: Data) -> Data {
        Data("nr-paired-store/2".utf8) + GatewayChannel.uint32(UInt32(epoch >> 32)) + GatewayChannel.uint32(UInt32(epoch & 0xffff_ffff)) + body
    }

    /// Loads the store. Throws only when the anchor cannot be read (the gateway must not start
    /// without knowing which version is current). Every refusal returns no devices.
    static func loadStore(macID: String, identity: P256.KeyAgreement.PrivateKey, anchor: GatewayStoreAnchor,
                          now: Date = Date()) throws -> (PairedStore, PairedStoreState) {
        let expected = try anchor.read()
        let floor = expected ?? 0
        guard let data = UserDefaults.standard.data(forKey: pairedDefaultsKey(macID: macID)) else {
            // Nothing stored. If a version was recorded, the store was deleted: nothing to trust.
            return (PairedStore(epoch: floor), expected == nil ? .fresh : .rolledBack)
        }
        if let v2 = try? JSONDecoder().decode(StoredPairingsV2.self, from: data), v2.version == 2 {
            guard HMAC<SHA256>.isValidAuthenticationCode(v2.mac, authenticating: authenticated(epoch: v2.epoch, body: v2.body),
                                                         using: storeKey(macID: macID, identity: identity, version: 2)),
                  let body = try? JSONDecoder().decode(StoreBody.self, from: v2.body) else {
                return (PairedStore(epoch: floor), .discardedAltered)
            }
            // A versioned store with no recorded version, or one older than recorded: refused.
            guard let expected, v2.epoch >= expected else {
                return (PairedStore(epoch: max(floor, v2.epoch)), .rolledBack)
            }
            return (PairedStore(devices: body.devices.filter(\.isChannelV1),
                                revoked: RevokedDevice.pruned(body.revoked, now: now), epoch: v2.epoch), .loaded)
        }
        if let v1 = try? JSONDecoder().decode(StoredPairingsV1.self, from: data) {
            // An unversioned copy after versioning began is a rollback.
            guard expected == nil else { return (PairedStore(epoch: floor), .rolledBack) }
            guard HMAC<SHA256>.isValidAuthenticationCode(v1.mac, authenticating: v1.rows,
                                                         using: storeKey(macID: macID, identity: identity, version: 1)),
                  let list = try? JSONDecoder().decode([PairedDevice].self, from: v1.rows) else {
                return (PairedStore(), .discardedAltered)
            }
            let usable = list.filter(\.isChannelV1)
            return (PairedStore(devices: usable), .migratedFromV1)
        }
        return (PairedStore(epoch: floor), .discardedAltered)
    }

    /// Writes the store, then records its version in the anchor when it is newer. Written in
    /// that order, a crash in between leaves a store newer than the anchor, which loads.
    /// `recorded` is the anchor's current value as the caller knows it (nil: none).
    static func saveStore(_ store: PairedStore, macID: String, identity: P256.KeyAgreement.PrivateKey,
                          anchor: GatewayStoreAnchor, recorded: UInt64?) throws {
        let body = try JSONEncoder().encode(StoreBody(devices: store.devices, revoked: store.revoked))
        let mac = Data(HMAC<SHA256>.authenticationCode(for: authenticated(epoch: store.epoch, body: body),
                                                       using: storeKey(macID: macID, identity: identity, version: 2)))
        let data = try JSONEncoder().encode(StoredPairingsV2(version: 2, epoch: store.epoch, body: body, mac: mac))
        UserDefaults.standard.set(data, forKey: pairedDefaultsKey(macID: macID))
        if recorded.map({ $0 < store.epoch }) ?? true { try anchor.write(store.epoch) }
    }

    // Test and tooling helpers: read or replace the device list under a new version, using the
    // in-process anchor the gateway uses when it is given its identity directly.
    static func loadPaired(macID: String, identity: P256.KeyAgreement.PrivateKey,
                           anchor: GatewayStoreAnchor? = nil) -> [PairedDevice] {
        let anchor = anchor ?? MemoryStoreAnchor.shared(macID: macID)
        return ((try? loadStore(macID: macID, identity: identity, anchor: anchor))?.0.devices) ?? []
    }

    static func savePaired(_ list: [PairedDevice], macID: String, identity: P256.KeyAgreement.PrivateKey,
                           anchor: GatewayStoreAnchor? = nil) {
        let anchor = anchor ?? MemoryStoreAnchor.shared(macID: macID)
        let current = (try? loadStore(macID: macID, identity: identity, anchor: anchor))?.0 ?? PairedStore()
        let recorded = (try? anchor.read()) ?? nil
        let floor = max(current.epoch, recorded ?? 0)
        try? saveStore(PairedStore(devices: list, revoked: current.revoked, epoch: floor + 1),
                       macID: macID, identity: identity, anchor: anchor, recorded: recorded)
    }
}

/// Body bytes that unauthenticated requests may hold in memory at once (review M5: 64 connections
/// x 8 MiB was 512 MiB before anything was authenticated).
final class PreAuthBudget: @unchecked Sendable {
    let limit: Int
    private let lock = NSLock()
    private(set) var used = 0

    init(limit: Int) { self.limit = limit }

    func take(_ bytes: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard bytes >= 0, used + bytes <= limit else { return false }
        used += bytes
        return true
    }

    func give(_ bytes: Int) { lock.lock(); used = max(0, used - bytes); lock.unlock() }

    var inUse: Int { lock.lock(); defer { lock.unlock() }; return used }

    /// One connection's share; released once, when its request is complete or it closes.
    final class Reservation: @unchecked Sendable {
        private let budget: PreAuthBudget
        private let lock = NSLock()
        private var held = 0
        private var released = false
        init(_ budget: PreAuthBudget) { self.budget = budget }

        /// Holds `bytes` (idempotent for the same request); false when the budget is spent.
        func hold(_ bytes: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !released else { return false }
            if held == bytes { return true }
            budget.give(held); held = 0
            guard budget.take(bytes) else { return false }
            held = bytes
            return true
        }

        func release() {
            lock.lock(); defer { lock.unlock() }
            guard !released else { return }
            released = true
            budget.give(held); held = 0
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

extension MacGateway {
    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || "\(a)".hasPrefix("::ffff:127.")
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }
}
