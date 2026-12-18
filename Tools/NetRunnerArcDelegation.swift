import Foundation
import CryptoKit

// Augmentation Interop Protocol (AIP 0.1) — client core (pure Foundation, no networking here).
//
// This is NetRunner's conformant client model for the canonical protocol in interop/aip: the shape
// a client uses to hand a governed OBJECTIVE to a runtime (ARC, or any conforming runtime), with
// fixed acceptance criteria, a canonical acceptance digest, canonical effect classifications, and
// exact action-hash approvals that never raise the objective's authorized max effect. It replaces
// the earlier non-conformant observe/execute sketch. NetRunnerAIPClient performs the HTTPS calls;
// the governance and canonicalization decided here are deterministic and conformance-tested.
//
// Protocol invariants encoded here (see interop/aip/README.md §10):
//   R1 Fixed success  — acceptance_digest = sha256 of the canonical JSON of `acceptance`; it is a
//                        pure function of the criteria and never changes for a given objective.
//   R4 Exact approval — an approval decision carries the EXACT request_hash of the action it answers,
//                        and an action whose effect exceeds authority.max_effect is REFUSED, never
//                        approved (fail-closed; authority is never raised by an approval).
public enum NetRunnerAIP {

    // MARK: Effects (increasing strength)

    public enum Effect: String, Sendable, CaseIterable, Comparable, Codable {
        case observe, record, mutate, consequential, destructive
        private var rank: Int { Self.allCases.firstIndex(of: self)! }
        public static func < (l: Effect, r: Effect) -> Bool { l.rank < r.rank }
    }

    // MARK: Canonical JSON (matches json.dumps(sort_keys=True, separators=(",",":"), ensure_ascii=False))

    public indirect enum JSON: Equatable, Sendable {
        case object([String: JSON]), array([JSON]), string(String), int(Int), bool(Bool), null
    }

    /// Canonical serialization: keys sorted by Unicode code point, compact separators, UTF-8, and
    /// non-ASCII characters left literal. Byte-for-byte identical to the spec's Python `canonical`.
    public static func canonical(_ value: JSON) -> String {
        switch value {
        case .null:            return "null"
        case .bool(let b):     return b ? "true" : "false"
        case .int(let i):      return String(i)
        case .string(let s):   return escape(s)
        case .array(let a):    return "[" + a.map(canonical).joined(separator: ",") + "]"
        case .object(let o):
            let keys = o.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) { $0.value < $1.value } }
            return "{" + keys.map { escape($0) + ":" + canonical(o[$0]!) }.joined(separator: ",") + "}"
        }
    }

    private static func escape(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"":        out += "\\\""
            case "\\":        out += "\\\\"
            case "\u{08}":    out += "\\b"
            case "\u{09}":    out += "\\t"
            case "\u{0A}":    out += "\\n"
            case "\u{0C}":    out += "\\f"
            case "\u{0D}":    out += "\\r"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) }
                else { out.unicodeScalars.append(u) }   // non-ASCII stays literal (ensure_ascii=False)
            }
        }
        return out + "\""
    }

    public static func digest(_ value: JSON) -> String {
        let hex = SHA256.hash(data: Data(canonical(value).utf8)).map { String(format: "%02x", $0) }.joined()
        return "sha256:" + hex
    }

    public static func isHash(_ s: String) -> Bool {
        s.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    // MARK: Objective request

    public struct AcceptanceCriterion: Equatable, Sendable {
        public enum CheckKind: String, Sendable { case artifact, capability, manual }
        public let id: String
        public let detail: String
        public let kind: CheckKind
        public let mediaType: String?
        public let contains: String?
        public let capability: String?
        public init(id: String, detail: String, kind: CheckKind,
                    mediaType: String? = nil, contains: String? = nil, capability: String? = nil) {
            self.id = id; self.detail = detail; self.kind = kind
            self.mediaType = mediaType; self.contains = contains; self.capability = capability
        }
        var checkJSON: JSON {
            var o: [String: JSON] = ["kind": .string(kind.rawValue)]
            if let mediaType { o["media_type"] = .string(mediaType) }
            if let contains { o["contains"] = .string(contains) }
            if let capability { o["capability"] = .string(capability) }
            return .object(o)
        }
        var json: JSON { .object(["id": .string(id), "description": .string(detail), "check": checkJSON]) }
    }

    public struct ObjectiveRequest: Equatable, Sendable {
        public let clientRequestID: String
        public let title: String
        public let intent: String
        public let startCondition: String?
        public let acceptance: [AcceptanceCriterion]
        public let maxEffect: Effect
        public let maxIterations: Int?
        public init(clientRequestID: String, title: String, intent: String, startCondition: String? = nil,
                    acceptance: [AcceptanceCriterion], maxEffect: Effect, maxIterations: Int? = nil) {
            self.clientRequestID = clientRequestID; self.title = title; self.intent = intent
            self.startCondition = startCondition; self.acceptance = acceptance
            self.maxEffect = maxEffect; self.maxIterations = maxIterations
        }

        /// The exact value whose canonical digest is R1's acceptance_digest.
        public var acceptanceJSON: JSON { .array(acceptance.map { $0.json }) }
        public var acceptanceDigest: String { NetRunnerAIP.digest(acceptanceJSON) }

        public var isWellFormed: Bool {
            func id(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$", options: .regularExpression) != nil }
            guard id(clientRequestID), (1...200).contains(title.count), !intent.isEmpty, intent.count <= 4000 else { return false }
            guard (1...50).contains(acceptance.count), acceptance.allSatisfy({ id($0.id) && !$0.detail.isEmpty }) else { return false }
            if let n = maxIterations, !(1...100).contains(n) { return false }
            return true
        }

        /// JSON body for POST {objectives}. Field presence matches the objective-request schema.
        public func body() throws -> Data {
            var o: [String: Any] = [
                "client_request_id": clientRequestID,
                "title": title,
                "intent": intent,
                "acceptance": acceptance.map { crit -> [String: Any] in
                    var check: [String: Any] = ["kind": crit.kind.rawValue]
                    if let m = crit.mediaType { check["media_type"] = m }
                    if let c = crit.contains { check["contains"] = c }
                    if let cap = crit.capability { check["capability"] = cap }
                    return ["id": crit.id, "description": crit.detail, "check": check]
                },
                "authority": ["max_effect": maxEffect.rawValue],
            ]
            if let startCondition { o["start_condition"] = startCondition }
            if let maxIterations { o["constraints"] = ["max_iterations": maxIterations] }
            return try JSONSerialization.data(withJSONObject: o)
        }
    }

    // MARK: Approvals (R4)

    public struct ApprovalAction: Equatable, Sendable {
        public let capability: String
        public let effect: Effect
        public let summary: String
        public let requestHash: String
        public init(capability: String, effect: Effect, summary: String, requestHash: String) {
            self.capability = capability; self.effect = effect; self.summary = summary; self.requestHash = requestHash
        }
    }

    public struct ApprovalDecision: Equatable, Sendable {
        public let decision: String   // "approve" | "deny"
        public let requestHash: String
        public func body() throws -> Data {
            try JSONSerialization.data(withJSONObject: ["decision": decision, "request_hash": requestHash])
        }
    }

    public enum GovernanceError: Error, Equatable { case aboveAuthority, malformedHash }
    public enum ApprovalChoice: Sendable { case approve, deny }

    /// R4: a decision carries the exact request_hash of the action it answers. Approving an action
    /// whose effect exceeds the objective's authorized max effect is refused — authority is never
    /// raised by an approval. Denial is always permitted (and ends the objective as failed).
    public static func decideApproval(_ action: ApprovalAction, maxEffect: Effect, choice: ApprovalChoice)
        -> Result<ApprovalDecision, GovernanceError> {
        guard isHash(action.requestHash) else { return .failure(.malformedHash) }
        switch choice {
        case .deny:
            return .success(ApprovalDecision(decision: "deny", requestHash: action.requestHash))
        case .approve:
            guard action.effect <= maxEffect else { return .failure(.aboveAuthority) }
            return .success(ApprovalDecision(decision: "approve", requestHash: action.requestHash))
        }
    }

    // MARK: Objective authoring (the one validated path every caller uses)

    /// A caller-neutral description of an objective. Stella, a Cyberdeck plan, agent planning and
    /// authorized CLI execution all describe work as an ObjectiveSpec and hand it to `build`, so the
    /// governed AIP path has a single entry point rather than one per surface.
    public struct ObjectiveSpec: Equatable, Sendable {
        public let title: String
        public let intent: String
        public let acceptance: [AcceptanceCriterion]
        public let maxEffect: Effect
        public let startCondition: String?
        public let maxIterations: Int?
        public init(title: String, intent: String, acceptance: [AcceptanceCriterion], maxEffect: Effect,
                    startCondition: String? = nil, maxIterations: Int? = nil) {
            self.title = title; self.intent = intent; self.acceptance = acceptance
            self.maxEffect = maxEffect; self.startCondition = startCondition; self.maxIterations = maxIterations
        }
    }

    public enum BuildError: Error, Equatable { case malformed }

    /// Turn a spec into a well-formed objective request with a fresh idempotency key. The key is a
    /// hyphen-free UUID so it satisfies the request-id grammar. Returns .malformed if the spec would
    /// not pass the objective-request schema, so an ill-formed objective is never submitted.
    public static func build(_ spec: ObjectiveSpec,
                             clientRequestID: String = "req-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        -> Result<ObjectiveRequest, BuildError> {
        let request = ObjectiveRequest(clientRequestID: clientRequestID, title: spec.title, intent: spec.intent,
                                       startCondition: spec.startCondition, acceptance: spec.acceptance,
                                       maxEffect: spec.maxEffect, maxIterations: spec.maxIterations)
        return request.isWellFormed ? .success(request) : .failure(.malformed)
    }
}
