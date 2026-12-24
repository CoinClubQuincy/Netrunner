import Foundation
import NetRunnerIsolation

// The folders the Gateway's tools may work in, and the paths they may never touch.
//
// Founder decision D2 (2026-12-24): nothing is registered to start; the owner adds each project
// folder from the phone with a fingerprint. Every file path a tool names is resolved through here:
// symlinks are followed first, then the result must sit inside the registered folder, outside every
// protected path, and must not be a file that normally holds a secret. A refusal names what was
// refused and stops; it never falls back to a broader folder.

struct GatewayWorkspace: Codable, Equatable, Sendable {
    let path: String
    let registeredAt: Date
    let registeredBy: String
}

enum GatewayPathRefusal: Error, Equatable, CustomStringConvertible {
    case notAbsolute(String)
    case missing(String)
    case notDirectory(String)
    case outsideHome(String)
    case tooBroad(String)
    case protected(String)
    case notRegistered(String)
    case moved(String)
    case escapes(String)
    case secretFile(String)

    var description: String {
        switch self {
        case .notAbsolute(let p): return "'\(p)' is not a full path. Nothing was changed."
        case .missing(let p): return "'\(p)' does not exist. Nothing was changed."
        case .notDirectory(let p): return "'\(p)' is not a folder. Nothing was changed."
        case .outsideHome(let p): return "'\(p)' is outside your home folder, so it cannot be registered. Nothing was changed."
        case .tooBroad(let p): return "'\(p)' holds several projects (or is your whole home folder). Register one project folder at a time. Nothing was changed."
        case .protected(let p): return "'\(p)' is a protected location (credentials, keys, personal data or the Gateway's own settings). It is never available to tools."
        case .notRegistered(let p): return "'\(p)' is not a registered folder on this Mac. Register it first; nothing ran."
        case .moved(let p): return "The registered folder '\(p)' has moved or been replaced. Register it again; nothing ran."
        case .escapes(let p): return "'\(p)' leads outside the registered folder. Nothing ran."
        case .secretFile(let p): return "'\(p)' is a kind of file that normally holds a secret, so tools do not read or write it."
        }
    }
}

struct GatewayProtectedPaths: Sendable {
    let home: String
    let stateDir: String

    /// Never readable, writable or registrable, relative to the home folder. The isolation backend
    /// denies the same places to every command it runs.
    static let homeRelative = [
        ".ssh", ".aws", ".gnupg", ".config", ".claude", ".codex", ".netrc", ".gitconfig", ".git-credentials",
        ".docker", ".kube", ".azure", ".okta", ".terraform.d", ".npmrc", ".pypirc", ".vault-token",
        ".zsh_history", ".bash_history", ".zsh_sessions",
        "Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Public", "Applications",
        "reports",
    ]

    init(home: String, stateDir: String) {
        self.home = BuildWorkerConfig.realPath(home)
        self.stateDir = BuildWorkerConfig.realPath(stateDir)
    }

    static func inside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// True when the (already resolved) path is in a protected location.
    func isProtected(_ real: String) -> Bool {
        if Self.inside(real, stateDir) { return true }
        for rel in Self.homeRelative where Self.inside(real, home + "/" + rel) { return true }
        return false
    }

    /// Files that normally hold a secret, wherever they sit.
    static func isSecretName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let envExamples: Set<String> = [".env.example", ".env.sample", ".env.template", ".env.dist"]
        if lower == ".env" || (lower.hasPrefix(".env.") && !envExamples.contains(lower)) { return true }
        let exact: Set<String> = [
            ".netrc", ".npmrc", ".pypirc", ".htpasswd", ".git-credentials", "credentials", "credentials.json",
            "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "secrets.json", "secrets.yaml", "secrets.yml",
            "service-account.json",
        ]
        if exact.contains(lower) { return true }
        let suffixes = [".pem", ".key", ".p12", ".pfx", ".p8", ".keystore", ".jks", ".mobileprovision",
                        ".tfvars", ".kdbx", ".ovpn"]
        return suffixes.contains { lower.hasSuffix($0) }
    }
}

final class GatewayWorkspaceRegistry: @unchecked Sendable {
    let protected: GatewayProtectedPaths
    private let url: URL?
    private let lock = NSLock()
    private var memory: [GatewayWorkspace] = []

    /// `path` nil keeps the list in memory only (tests, Developer Mode).
    init(path: String?, home: String, stateDir: String) {
        self.url = path.map { URL(fileURLWithPath: $0) }
        self.protected = GatewayProtectedPaths(home: home, stateDir: stateDir)
    }

    private func loadLocked() -> [GatewayWorkspace] {
        guard let url else { return memory }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let list = try? dec.decode([GatewayWorkspace].self, from: data) else { return [] }
        return list
    }

    private func saveLocked(_ list: [GatewayWorkspace]) {
        memory = list
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        if let data = try? enc.encode(list) { try? data.write(to: url, options: .atomic) }
    }

    func all() -> [GatewayWorkspace] {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()
    }

    /// The resolved folder a registration would add, or the reason it cannot be registered.
    func validateForRegistration(_ requested: String) throws -> String {
        guard requested.hasPrefix("/") else { throw GatewayPathRefusal.notAbsolute(requested) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: requested, isDirectory: &isDir) else { throw GatewayPathRefusal.missing(requested) }
        guard isDir.boolValue else { throw GatewayPathRefusal.notDirectory(requested) }
        let real = BuildWorkerConfig.realPath(requested)
        guard GatewayProtectedPaths.inside(real, protected.home) else { throw GatewayPathRefusal.outsideHome(real) }
        guard real != protected.home else { throw GatewayPathRefusal.tooBroad(real) }
        guard !protected.isProtected(real) else { throw GatewayPathRefusal.protected(real) }
        // A folder of projects is not a project: more than one child with its own repository.
        let children = (try? FileManager.default.contentsOfDirectory(atPath: real)) ?? []
        let repos = children.prefix(400).filter { FileManager.default.fileExists(atPath: real + "/" + $0 + "/.git") }
        guard repos.count < 2 else { throw GatewayPathRefusal.tooBroad(real) }
        return real
    }

    func add(_ real: String, by device: String, now: Date) {
        lock.lock(); defer { lock.unlock() }
        var list = loadLocked().filter { $0.path != real }
        list.append(GatewayWorkspace(path: real, registeredAt: now, registeredBy: device))
        saveLocked(list)
    }

    @discardableResult
    func remove(_ requested: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let real = BuildWorkerConfig.realPath(requested)
        let list = loadLocked()
        let kept = list.filter { $0.path != real && $0.path != requested }
        guard kept.count != list.count else { return false }
        saveLocked(kept)
        return true
    }

    /// The registered folder a tool named, checked again at the moment of use.
    func workspace(_ requested: String) throws -> String {
        guard requested.hasPrefix("/") else { throw GatewayPathRefusal.notAbsolute(requested) }
        let real = BuildWorkerConfig.realPath(requested)
        guard let entry = all().first(where: { $0.path == real }) else { throw GatewayPathRefusal.notRegistered(requested) }
        var isDir: ObjCBool = false
        // Registered as a real folder; if it is now missing or a link elsewhere, it is not the same place.
        guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue,
              BuildWorkerConfig.realPath(entry.path) == entry.path else { throw GatewayPathRefusal.moved(entry.path) }
        guard !protected.isProtected(entry.path) else { throw GatewayPathRefusal.protected(entry.path) }
        return entry.path
    }

    /// A path inside a registered folder, with links followed. `workspace` must come from `workspace(_:)`.
    func resolve(_ requested: String, in workspace: String) throws -> String {
        let joined = requested.hasPrefix("/") ? requested : workspace + "/" + requested
        let lexical = URL(fileURLWithPath: joined).standardizedFileURL.path
        // Follow links on the deepest part that exists; what does not exist yet cannot be a link.
        var existing = lexical
        var remainder: [String] = []
        while !FileManager.default.fileExists(atPath: existing), existing != "/" {
            remainder.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        var real = BuildWorkerConfig.realPath(existing)
        for part in remainder { real += "/" + part }
        guard GatewayProtectedPaths.inside(real, workspace) else { throw GatewayPathRefusal.escapes(requested) }
        guard !protected.isProtected(real) else { throw GatewayPathRefusal.protected(requested) }
        let inner = real == workspace ? [] : String(real.dropFirst(workspace.count + 1)).split(separator: "/").map(String.init)
        // Repository internals hold hooks (code that runs later) and can hold tokens in remote addresses.
        guard !inner.contains(".git") else { throw GatewayPathRefusal.protected(requested) }
        if let name = inner.last, GatewayProtectedPaths.isSecretName(name) { throw GatewayPathRefusal.secretFile(requested) }
        return real
    }
}
