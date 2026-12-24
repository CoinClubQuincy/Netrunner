import Foundation
import CryptoKit

// NetRunner Gateway tool surface: the owner's approval rules.
//
// Founder decision D1 (2026-12-24, "as drafted"):
//   observe, workspace-read   run without a prompt (still audited)
//   build                     fingerprint the first time a command shape runs in a session
//   workspace-write           fingerprint per batch, with a diff
//   shell                     fingerprint per command, with an exact preview
//   external-effect           fingerprint per action, never batched, never retried
//   agent                     fingerprint per agent session
//   screen control            fingerprint each control session
// D2: no folder is registered to start; each is added with a fingerprint.
//
// Nothing here runs anything. It decides, binds an approval to one exact action, and forgets the
// approval after one use. A model can ask for a tool; it can never approve one: approval arrives on
// its own sealed route, which only the phone's approval sheet calls after the owner's fingerprint.

enum GatewayToolClass: String, Sendable, CaseIterable {
    case observe
    case workspaceRead = "workspace-read"
    case build
    case workspaceWrite = "workspace-write"
    case shell
    case externalEffect = "external-effect"
    case agent
    case screenControl = "screen-control"
    case registerFolder = "register-folder"

    var rule: GatewayApprovalRule {
        switch self {
        case .observe, .workspaceRead: return .none
        case .build, .agent: return .sameShapeOncePerSession
        case .workspaceWrite, .shell, .externalEffect, .screenControl, .registerFolder: return .everyTime
        }
    }

    /// The heading the owner reads on the approval sheet.
    var title: String {
        switch self {
        case .observe: return "Look"
        case .workspaceRead: return "Read files"
        case .build: return "Build or test"
        case .workspaceWrite: return "Edit files"
        case .shell: return "Run a terminal command"
        case .externalEffect: return "Run a command that can reach the network"
        case .agent: return "Start an agent session"
        case .screenControl: return "Control this Mac's screen"
        case .registerFolder: return "Register a folder"
        }
    }

    /// Classes that start a process the owner may need to stop; only one runs at a time.
    var isHeavy: Bool {
        switch self {
        case .build, .shell, .externalEffect, .agent: return true
        default: return false
        }
    }
}

enum GatewayApprovalRule: String, Sendable {
    case none = "none"
    case sameShapeOncePerSession = "first-time-in-session"
    case everyTime = "every-time"
}

/// SHA-256 over a canonical encoding, so the same action always yields the same digest and any
/// change (a character of the command, the folder, a file's current contents) yields another.
enum GatewayActionDigest {
    static func make(_ parts: [String]) -> String {
        var hasher = SHA256()
        for part in parts {
            let bytes = Data(part.utf8)
            // Length-prefixed, so ["ab","c"] and ["a","bc"] cannot collide.
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// One tool session of one paired device. Approvals that last "for the session" live and die here.
struct GatewayToolSession: Equatable, Sendable {
    let id: String
    let deviceID: String
    let startedAt: Date
    var lastUsedAt: Date
    /// Digests of the build and agent shapes the owner approved in this session.
    var approvedShapes: Set<String> = []

    func isLive(now: Date, idle: TimeInterval, maxAge: TimeInterval) -> Bool {
        now.timeIntervalSince(lastUsedAt) <= idle && now.timeIntervalSince(startedAt) <= maxAge
    }
}

enum GatewayToolDecision: Equatable, Sendable {
    case run
    case needsApproval
}

enum GatewayToolPolicy {
    /// `shape` identifies what a session-long approval covers (for a build: the folder and the exact
    /// command). It is ignored for classes that ask every time.
    static func decide(_ toolClass: GatewayToolClass, shape: String, session: GatewayToolSession) -> GatewayToolDecision {
        switch toolClass.rule {
        case .none: return .run
        case .sameShapeOncePerSession: return session.approvedShapes.contains(shape) ? .run : .needsApproval
        case .everyTime: return .needsApproval
        }
    }
}

// MARK: - Pending actions (the two-phase approval)

/// An action that is waiting for the owner. It holds the exact arguments the Gateway validated and
/// the digest the approval must repeat.
struct GatewayPendingAction: Sendable {
    let id: String
    let deviceID: String
    let sessionID: String
    let tool: String
    let toolClass: GatewayToolClass
    /// The caller's arguments as canonical JSON; the action is planned again from these at approval.
    let arguments: Data
    let preview: String
    let digest: String
    let shape: String
    let createdAt: Date
    let expiresAt: Date
}

enum GatewayApprovalError: Error, Equatable, CustomStringConvertible {
    case unknown
    case expired
    case wrongDevice
    case wrongSession
    case digestMismatch
    case biometricRequired
    case changedSincePreview

    var description: String {
        switch self {
        case .unknown: return "That request is not waiting for approval (already used, declined or never made). Nothing ran."
        case .expired: return "That request expired before it was approved. Nothing ran."
        case .wrongDevice: return "That request belongs to another device. Nothing ran."
        case .wrongSession: return "That request belongs to an earlier session. Nothing ran."
        case .digestMismatch: return "The approval does not match the action that was shown. Nothing ran."
        case .biometricRequired: return "Approval needs the owner's fingerprint or face. Nothing ran."
        case .changedSincePreview: return "Something the action depends on changed after the preview was shown. Nothing ran; ask again to see the new preview."
        }
    }

    var code: String {
        switch self {
        case .unknown: return "unknown_request"
        case .expired: return "expired"
        case .wrongDevice: return "wrong_device"
        case .wrongSession: return "wrong_session"
        case .digestMismatch: return "digest_mismatch"
        case .biometricRequired: return "biometric_required"
        case .changedSincePreview: return "changed_since_preview"
        }
    }
}

/// Holds the actions waiting for the owner. Single use: an approval (matching or not) removes the
/// action, so a wrong digest cannot be retried against the same request.
final class GatewayPendingActions: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [String: GatewayPendingAction] = [:]
    private let limitPerDevice: Int

    init(limitPerDevice: Int = 8) { self.limitPerDevice = limitPerDevice }

    func add(_ action: GatewayPendingAction, now: Date) {
        lock.lock(); defer { lock.unlock() }
        actions = actions.filter { $0.value.expiresAt >= now }
        let mine = actions.values.filter { $0.deviceID == action.deviceID }.sorted { $0.createdAt < $1.createdAt }
        if mine.count >= limitPerDevice {
            for old in mine.prefix(mine.count - limitPerDevice + 1) { actions[old.id] = nil }
        }
        actions[action.id] = action
    }

    /// Returns the action when every check passes; removes it either way.
    func take(id: String, deviceID: String, sessionID: String?, digest: String, now: Date) throws -> GatewayPendingAction {
        lock.lock(); defer { lock.unlock() }
        guard let action = actions[id] else { throw GatewayApprovalError.unknown }
        // A request for another device learns nothing and changes nothing.
        guard action.deviceID == deviceID else { throw GatewayApprovalError.wrongDevice }
        actions[id] = nil
        guard now <= action.expiresAt else { throw GatewayApprovalError.expired }
        guard let sessionID, action.sessionID == sessionID else { throw GatewayApprovalError.wrongSession }
        guard Self.constantTimeEquals(action.digest, digest) else { throw GatewayApprovalError.digestMismatch }
        return action
    }

    @discardableResult
    func remove(id: String, deviceID: String) -> GatewayPendingAction? {
        lock.lock(); defer { lock.unlock() }
        guard let action = actions[id], action.deviceID == deviceID else { return nil }
        actions[id] = nil
        return action
    }

    func removeAll(deviceID: String) {
        lock.lock(); defer { lock.unlock() }
        actions = actions.filter { $0.value.deviceID != deviceID }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        actions.removeAll()
    }

    func waiting(deviceID: String, now: Date) -> [GatewayPendingAction] {
        lock.lock(); defer { lock.unlock() }
        return actions.values.filter { $0.deviceID == deviceID && $0.expiresAt >= now }.sorted { $0.createdAt < $1.createdAt }
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

// MARK: - The off switch

/// Whether the tool surface answers at all on this Mac. It ships off, and only the Mac can turn it
/// on: no route and no tool writes this file (it lives in the gateway's own state folder, which the
/// tools cannot write).
final class GatewayAgentSwitch: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var memory: Bool

    /// `path` nil keeps the setting in memory only (tests, Developer Mode).
    init(path: String?, initiallyOn: Bool = false) {
        self.url = path.map { URL(fileURLWithPath: $0) }
        self.memory = initiallyOn
    }

    var isOn: Bool {
        lock.lock(); defer { lock.unlock() }
        guard let url else { return memory }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["enabled"] as? Bool) == true
    }

    /// Called from the Mac's own interface only.
    func set(_ on: Bool, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        memory = on
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let obj: [String: Any] = ["enabled": on, "changed_at": ISO8601DateFormatter().string(from: now)]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
