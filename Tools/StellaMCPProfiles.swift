import Foundation

// Several MCP endpoint profiles side by side (ARC, Claude, ChatGPT, the NetRunner Gateway, other
// services), each independent: adding, removing, reconnecting or disabling one never touches
// another. A profile holds identity, connection state, authorization state, discovered
// capabilities and health. Credentials never live in the profile: the vault keeps them
// (Keychain-backed NetRunner Key Service in the app), one slot per profile.

enum StellaMCPAuthorization: String, Codable, Sendable { case none, bearer, missing, rejected }
enum StellaMCPConnectionState: String, Codable, Sendable { case unknown, connected, offline, disabled }
enum StellaMCPHealth: String, Codable, Sendable { case healthy, degraded, offline, unauthorized, disabled, unchecked }

struct StellaMCPEndpointProfile: Codable, Equatable, Sendable, Identifiable {
    let id: String              // stable connection id, e.g. "arc", "claude", "chatgpt", "gateway"
    var name: String
    var endpoint: String
    var project: String
    var account: String
    var enabled: Bool
    var authorization: StellaMCPAuthorization
    var connection: StellaMCPConnectionState
    var capabilities: [String]
    var lastChecked: Date?
    var lastError: String?
    var failures: Int

    var health: StellaMCPHealth {
        if !enabled { return .disabled }
        if authorization == .missing || authorization == .rejected { return .unauthorized }
        switch connection {
        case .unknown, .disabled: return .unchecked
        case .offline: return .offline
        case .connected: return failures > 0 ? .degraded : .healthy
        }
    }
    var stellaConnection: StellaConnection { .init(id: id, project: project, account: account, endpoint: endpoint) }
}

enum StellaMCPProfileError: Error, Equatable {
    case invalidID, duplicate, invalidName, invalidEndpoint, capacity, notFound, credentialRefused, storage
}

protocol StellaMCPProfileStorage: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
}
protocol StellaMCPCredentialVault: Sendable {
    func store(_ token: String, profile: String) throws
    func forget(profile: String) throws
    func has(profile: String) -> Bool
}

final class StellaMCPProfileRegistry: @unchecked Sendable {
    static let maxProfiles = 32
    private let storage: any StellaMCPProfileStorage
    private let vault: any StellaMCPCredentialVault
    private let allowLoopbackHTTP: Bool
    private let lock = NSLock()
    private var items: [StellaMCPEndpointProfile] = []

    /// allowLoopbackHTTP is only for Developer Mode (a loopback developer gateway). Every
    /// other endpoint must be HTTPS without credentials, query or fragment in the URL.
    init(storage: any StellaMCPProfileStorage, vault: any StellaMCPCredentialVault, allowLoopbackHTTP: Bool = false) throws {
        self.storage = storage; self.vault = vault; self.allowLoopbackHTTP = allowLoopbackHTTP
        if let data = try storage.load() {
            guard let decoded = try? JSONDecoder.stella.decode([StellaMCPEndpointProfile].self, from: data) else {
                throw StellaMCPProfileError.storage   // unreadable: never silently replaced
            }
            items = decoded
        }
    }

    var profiles: [StellaMCPEndpointProfile] { lock.lock(); defer { lock.unlock() }; return items }
    func profile(_ id: String) -> StellaMCPEndpointProfile? { profiles.first { $0.id == id } }

    func validate(endpoint: String) -> Bool {
        guard endpoint.utf8.count <= 2048, let u = URLComponents(string: endpoint), let host = u.host, !host.isEmpty,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { return false }
        if u.scheme?.lowercased() == "https" { return true }
        return allowLoopbackHTTP && u.scheme?.lowercased() == "http" && (host == "127.0.0.1" || host == "localhost" || host == "::1")
    }

    @discardableResult
    func add(id: String, name: String, endpoint: String, project: String, account: String, token: String? = nil) throws -> StellaMCPEndpointProfile {
        guard id.range(of: "^[a-z0-9][a-z0-9-]{0,31}$", options: .regularExpression) != nil else { throw StellaMCPProfileError.invalidID }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !StellaTruthPersistence.looksLikeCredential(trimmed) else { throw StellaMCPProfileError.invalidName }
        guard validate(endpoint: endpoint), !StellaTruthPersistence.looksLikeCredential(endpoint) else { throw StellaMCPProfileError.invalidEndpoint }
        guard !project.isEmpty, !account.isEmpty else { throw StellaMCPProfileError.invalidName }
        if let token {
            guard !token.isEmpty, token.utf8.count <= 4096, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw StellaMCPProfileError.credentialRefused }
        }
        lock.lock(); defer { lock.unlock() }
        guard !items.contains(where: { $0.id == id }) else { throw StellaMCPProfileError.duplicate }
        guard items.count < Self.maxProfiles else { throw StellaMCPProfileError.capacity }
        if let token { try vault.store(token, profile: id) }
        let p = StellaMCPEndpointProfile(id: id, name: trimmed, endpoint: endpoint, project: project, account: account, enabled: true,
                                         authorization: token == nil ? .none : .bearer, connection: .unknown, capabilities: [],
                                         lastChecked: nil, lastError: nil, failures: 0)
        var next = items; next.append(p)
        do { try persist(next) } catch { if token != nil { try? vault.forget(profile: id) }; throw error }
        items = next
        return p
    }

    func remove(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw StellaMCPProfileError.notFound }
        if items[i].authorization != .none { try vault.forget(profile: id) }
        var next = items; next.remove(at: i)
        try persist(next); items = next
    }

    func setEnabled(_ id: String, _ enabled: Bool) throws {
        try mutate(id) { p in
            p.enabled = enabled
            p.connection = enabled ? .unknown : .disabled
        }
    }

    /// Re-run discovery for one profile only. Others are untouched whatever happens here.
    @discardableResult
    func reconnect(_ id: String, directory: StellaCapabilityDirectory, source: any StellaCapabilitySource, now: Date = Date()) async throws -> StellaMCPEndpointProfile {
        guard let p = profile(id) else { throw StellaMCPProfileError.notFound }
        guard p.enabled else { return p }
        if p.authorization == .bearer && !vault.has(profile: id) {
            try mutate(id) { $0.authorization = .missing; $0.lastChecked = now; $0.lastError = "credential missing" }
            return profile(id)!
        }
        await directory.invalidate(p.stellaConnection)
        do {
            _ = try await directory.refresh(source)
            let names = await directory.search(project: p.project, account: p.account, query: "", limit: 50)
                .filter { $0.connection.id == id }.map(\.name)
            try mutate(id) { q in
                q.connection = .connected; q.capabilities = names.sorted(); q.lastChecked = now; q.lastError = nil; q.failures = 0
                if q.authorization == .rejected { q.authorization = .bearer }
            }
        } catch {
            try mutate(id) { q in
                q.connection = .offline; q.lastChecked = now; q.failures += 1
                q.lastError = Self.plain(error)
            }
        }
        return profile(id)!
    }

    static func plain(_ error: Error) -> String {
        switch error as? StellaContinuityError {
        case .transport?: return "Could not be reached."
        case .incomplete?: return "Its tool list was incomplete."
        case .invalid?, .duplicate?: return "It returned a tool list NetRunner could not accept."
        case .capacity?: return "It offers more tools than NetRunner accepts."
        case .scope?: return "Its address or identity did not match this profile."
        default: return "Could not connect."
        }
    }

    /// Record that an endpoint refused the credential (e.g. HTTP 401) without touching others.
    func markRejected(_ id: String, now: Date = Date()) throws {
        try mutate(id) { $0.authorization = .rejected; $0.lastChecked = now; $0.lastError = "credential rejected" }
    }

    /// The enabled, authorized profiles, for the coordinator. Disabled ones are never dispatched to.
    func active() -> [StellaMCPEndpointProfile] {
        profiles.filter { $0.enabled && $0.authorization != .missing && $0.authorization != .rejected }
    }

    private func mutate(_ id: String, _ change: (inout StellaMCPEndpointProfile) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw StellaMCPProfileError.notFound }
        var next = items; change(&next[i])
        try persist(next); items = next
    }
    private func persist(_ list: [StellaMCPEndpointProfile]) throws {
        let data = try JSONEncoder.stella.encode(list)
        guard !StellaTruthPersistence.looksLikeCredential(String(decoding: data, as: UTF8.self)) else { throw StellaMCPProfileError.credentialRefused }
        try storage.save(data)
    }
}

private extension JSONEncoder {
    static var stella: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }
}
private extension JSONDecoder {
    static var stella: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// File storage for the app: Application Support, complete file protection on iOS.
struct StellaMCPProfileFile: StellaMCPProfileStorage {
    let url: URL
    func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }
    func save(_ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
