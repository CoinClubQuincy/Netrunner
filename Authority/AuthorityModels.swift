import Foundation
import CryptoKit

// Local Authority typed records (NETRUNNER_MASTER_ROADMAP §4, M2.01).
// Policy lives here, never in model history. No external model decides permission.

enum AuthorityRecordKind: String, Codable, CaseIterable, Sendable {
    case project, identity, rule, decision, relationship, correction, grant
}

protocol AuthorityRecord: Codable, Sendable {
    static var kind: AuthorityRecordKind { get }
    var id: String { get }
    /// Records that change policy bump the policy revision when written.
    static var affectsPolicy: Bool { get }
}

struct AuthorityProject: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.project
    static let affectsPolicy = true
    var id: String
    var name: String
    var aliases: [String]
    var objective: String
    var identityIDs: [String]
}

enum AuthorityIdentityKind: String, Codable, Sendable { case corporate, personal, service }

struct AuthorityIdentity: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.identity
    static let affectsPolicy = true
    var id: String
    var provider: String
    /// Immutable verified principal, e.g. the exact sending address.
    var principal: String
    var kindOfAccount: AuthorityIdentityKind
    var projectIDs: [String]
    var allowedCapabilities: [String]
    /// Keychain reference only. Never a secret.
    var credentialRef: String?
    var verifiedAt: Date?
}

enum AuthorityRuleKind: String, Codable, Sendable {
    /// value = required AuthorityIdentityKind raw value
    case requireIdentityKind
    /// value = exact principal
    case requireIdentity
    case forbidCapability
    /// value = minimum days since last contact; declines and opt-outs always block
    case blockPriorContact
    /// value = minimum seconds between approval and dispatch (0 = approval only)
    case requireApproval
}

struct AuthorityRule: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.rule
    static let affectsPolicy = true
    var id: String
    var version: Int
    /// nil = applies to every project
    var projectID: String?
    /// "*" = every capability
    var capability: String
    var ruleKind: AuthorityRuleKind
    var value: String
    var mandatory: Bool
    var provenance: String
    var approvedBy: String?
    var activatedAt: Date?
    var revokedAt: Date?

    var active: Bool { activatedAt != nil && revokedAt == nil && approvedBy != nil }
    func applies(project: String, capability cap: String) -> Bool {
        active && (projectID == nil || projectID == project) && (capability == "*" || capability == cap)
    }
}

struct AuthorityDecision: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.decision
    static let affectsPolicy = false
    var id: String
    var projectID: String
    var text: String
    var source: String
    var supersedes: String?
    var decidedAt: Date
}

struct AuthorityRelationship: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.relationship
    static let affectsPolicy = false
    var id: String
    var projectID: String
    var name: String
    var aliases: [String]
    /// Lower-cased addresses and domains used to match outreach targets.
    var addresses: [String]
    var stage: String
    var declined: Bool
    var optedOut: Bool
    var lastContact: Date?
    var source: String
    var checkedAt: Date

    func matches(_ target: String) -> Bool {
        let t = target.lowercased()
        let domain = t.split(separator: "@").last.map(String.init) ?? t
        return addresses.contains { $0 == t || $0 == domain || $0 == "@" + domain }
    }
}

enum AuthorityCorrectionStatus: String, Codable, Sendable { case proposed, approved, rejected }

struct AuthorityCorrection: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.correction
    static let affectsPolicy = false
    var id: String
    var evidence: String
    var rootCause: String
    var proposedRule: AuthorityRule
    var status: AuthorityCorrectionStatus
    var recordedAt: Date
}

enum AuthorityDisclosure: String, Codable, Sendable { case local, connected, extended }

/// A typed consequential action. `id` is the durable idempotency key.
struct AuthorityProposedAction: Codable, Sendable, Equatable {
    var id: String
    var projectID: String
    var principal: String
    var capability: String
    var target: String
    var payload: Data
    var disclosure: AuthorityDisclosure
    var policyRevision: Int

    var payloadHash: String { AuthorityHash.hex(payload) }
    /// Binds approval to everything that matters about the action.
    var bindingHash: String {
        AuthorityHash.hex(Data([id, projectID, principal, capability, target, payloadHash,
                                disclosure.rawValue].joined(separator: "\u{1F}").utf8))
    }
}

struct AuthorityVerdict: Equatable, Sendable {
    var allowed: Bool { blocks.isEmpty }
    var blocks: [String]
    var warnings: [String]
    var policyRevision: Int
}

enum AuthorityJournalState: String, Codable, Sendable {
    case proposed, approved, dispatched, succeeded, failed, unknown, blocked
}

struct AuthorityJournalEntry: Codable, Sendable, Equatable {
    var actionID: String
    var state: AuthorityJournalState
    var bindingHash: String
    var approvedBinding: String?
    var approvedAt: Date?
    var receipt: String?
    var updatedAt: Date
}

struct AuthorityAuditEvent: Codable, Sendable, Equatable {
    var seq: Int
    var at: Date
    var actor: String
    var policyRevision: Int
    var subject: String
    var decision: String
    var detail: String
    var prevHash: String
    var hash: String

    static func computeHash(seq: Int, at: Date, actor: String, revision: Int, subject: String,
                            decision: String, detail: String, prev: String) -> String {
        AuthorityHash.hex(Data("\(seq)|\(Int64((at.timeIntervalSince1970 * 1000).rounded()))|\(actor)|\(revision)|\(subject)|\(decision)|\(detail)|\(prev)".utf8))
    }
}

enum AuthorityHash {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum AuthorityError: Error, Equatable, CustomStringConvertible {
    case storage(String)
    case corrupt(String)
    case notFound(String)
    case blocked([String])
    case approvalMismatch
    case duplicate(String)
    case reconcileRequired(String)
    case integrity

    var description: String {
        switch self {
        case .storage(let m): return "Authority storage error: " + m
        case .corrupt(let m): return "Authority store is corrupt: " + m
        case .notFound(let m): return "Not found: " + m
        case .blocked(let r): return "Blocked by Local Authority: " + r.joined(separator: "; ")
        case .approvalMismatch: return "The action changed after approval. Approve the exact action again."
        case .duplicate(let id): return "Action " + id + " was already dispatched. It will not be sent twice."
        case .reconcileRequired(let id): return "Action " + id + " has an unknown outcome. Reconcile with the provider before any retry."
        case .integrity: return "Backup integrity check failed."
        }
    }
}

/// Standing owner grant for routine agent work on one plan (e.g. Claude Code Build/Evaluate).
/// Bound to the plan, its protected end condition, one workspace, the modes and the exact
/// commands. Revising middle plans stays covered; changing the end condition does not.
struct AuthorityGrant: AuthorityRecord, Equatable {
    static let kind = AuthorityRecordKind.grant
    static let affectsPolicy = true
    var id: String
    var subject: String          // plan (graph) id
    var title: String
    var workspace: String        // absolute path on the paired Mac
    var modes: [String]          // "build", "evaluate"
    var operations: [String]     // exact command prefixes
    var endHash: String
    var approvedBy: String
    var approvedAt: Date
    var expiresAt: Date
    var revokedAt: Date?

    var scopeSummary: String {
        "Plan: \(title)\nWorkspace on Mac: \(workspace)\nModes: \(modes.joined(separator: ", "))\nCommands: \(operations.isEmpty ? "none" : operations.joined(separator: ", "))\nExpires: \(expiresAt.formatted(date: .abbreviated, time: .shortened))\nNever: deploy, publish, push, ARC."
    }

    /// nil when this grant covers the request; otherwise the exact reason it does not.
    func refusal(subject: String, workspace: String, mode: String, operations: [String], endHash: String, at now: Date) -> String? {
        if revokedAt != nil { return "grant revoked" }
        if now >= expiresAt { return "grant expired" }
        if subject != self.subject { return "grant is for a different plan" }
        if endHash != self.endHash { return "the plan's end condition changed since the grant" }
        if workspace != self.workspace { return "workspace \(workspace) is not the granted \(self.workspace)" }
        if !modes.contains(mode) { return "\(mode) mode is not granted" }
        if let extra = operations.first(where: { !self.operations.contains($0) }) { return "command '\(extra)' is not granted" }
        return nil
    }
}
