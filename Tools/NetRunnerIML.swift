import Foundation
import CryptoKit

// NetRunner — native Swift IML consumer + validator (product pillar: IML integration & rendering).
//
// Conforms to the PUBLIC, MIT-licensed Interface Model Language specification
// (github.com/CoinClubQuincy/Interface-Model-Language, © Quincy Jones): a CIML/IML document is
// JSON that describes an interface (screens, fields, values, actions) and holds NO code. This file
// implements the shared-model validator from spec/model.md. It imports no proprietary Bureauify/ARC
// code and defines no dialect of its own — it only reads the canonical public format.
//
// Pure Foundation so it compiles into the app and is independently testable. Fail-closed: a
// document that does not validate MUST NOT be rendered (see the renderer increment).
//
// Scope of THIS implementation (structural, schema-shared rules from model.md):
//   forbidden keys, URL scheme, containment (root/cycle/orphan/children/parents), field rules,
//   action input sources + binding references, data references, presentation roles/token slots.
// Deferred to later increments (clearly not yet claimed): the RFC 8785 canonical digest (E_DIGEST),
// and the binding-specific checks — OpenAPI iml/1 (E_OPENAPI_*) and EVM ABI ciml/2 (E_ABI_*).

public enum IMLCode: String, Equatable, Sendable {
    case E_SCHEMA, E_SCHEMA_KIND, E_FORBIDDEN_KEY, E_URL_SCHEME, E_ROOT, E_CYCLE, E_ORPHAN
    case E_UNKNOWN_CHILD, E_DUPLICATE_PARENT, E_UNKNOWN_BINDING, E_UNKNOWN_DATA, E_UNKNOWN_FIELD
    case E_UNKNOWN_CONTEXT, E_OBJECT_SHAPE, E_DUPLICATE_FIELD, E_EXTENSION_FALLBACK
    case E_RAW_STYLE, E_PRESENTATION, E_UNKNOWN_TOKEN, E_TOKEN_VALUE, E_DIGEST
    case E_OPENAPI_OPERATION, E_OPENAPI_EFFECT, E_OPENAPI_INPUT, E_OPENAPI_SPEC, E_OPENAPI_DIGEST
    case E_ABI_FUNCTION, E_ABI_OVERLOAD, E_ABI_EFFECT, E_ABI_VALUE
    case E_ABI_INPUT_MISSING, E_ABI_INPUT_UNKNOWN, E_ABI_TYPE
}

public struct IMLValidationResult: Equatable, Sendable {
    public let codes: [IMLCode]
    public var isValid: Bool { codes.isEmpty }
    public func contains(_ code: IMLCode) -> Bool { codes.contains(code) }
}

public enum NetRunnerIML {

    // Execution keys refused as a key name at any depth (model.md "Forbidden keys").
    static let forbiddenKeys: Set<String> = [
        "command", "cmd", "shell", "argv", "script", "executable", "eval",
        "html", "innerHTML", "dangerouslySetInnerHTML", "__proto__", "constructor", "prototype"
    ]
    static let objectTypes: Set<String> = [
        "workspace", "screen", "page", "panel", "group", "list", "table", "tree", "virtual_list",
        "map", "chart", "diagram", "timeline",
        "form", "field", "action", "command", "signature",
        "status", "alert", "progress", "notification", "metric", "telemetry",
        "text", "document", "code", "symbol", "image", "audio", "media.stream", "media.recording",
        "navigation", "authentication", "workflow", "collaborator", "drag_drop",
        "spatial.anchor", "spatial.object", "extension"
    ]
    static let inputTypes: Set<String> = [
        "text", "number", "amount", "address", "boolean", "hex", "email", "url", "date", "select"
    ]
    static let roleValues: [String: Set<String>] = [
        "variant": ["primary", "secondary", "danger", "ghost"],
        "priority": ["high", "normal", "low"],
        "region": ["header", "main", "aside", "footer"]
    ]
    static let tokenSlots: Set<String> = ["tone", "surface", "gap", "inset", "rounding", "elevation", "typography", "motion"]
    static let idPattern = try! NSRegularExpression(pattern: "^[a-z][a-z0-9._-]{0,127}$")

    /// Validate a document's JSON bytes against the shared IML model. Returns the codes found
    /// (empty == valid). Duplicate codes are collapsed; order is not significant.
    public static func validate(_ data: Data) -> IMLValidationResult {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return IMLValidationResult(codes: [.E_SCHEMA])
        }
        // Vectors wrap the document as { document: ... }; also accept a bare document.
        let doc = (top["document"] as? [String: Any]) ?? top
        return validateDocument(doc)
    }

    public static func validateDocument(_ doc: [String: Any]) -> IMLValidationResult {
        var codes = Set<IMLCode>()

        // --- Document shape (required keys present; schema kind known) ---
        for key in ["schema", "id", "version", "title", "bindings", "root", "objects"] where doc[key] == nil {
            codes.insert(.E_SCHEMA)
        }
        if let schema = doc["schema"] as? String {
            if schema != "iml/1" && schema != "ciml/2" { codes.insert(.E_SCHEMA_KIND) }
            // Schema kind must match binding kinds: iml/1 is the API surface (openapi bindings
            // only); ciml/2 is the contract surface (evm/contract bindings only). An iml/1 document
            // cannot carry a contract binding, and a ciml/2 document cannot carry an openapi binding.
            if let bindings = doc["bindings"] as? [String: Any] {
                let kinds = bindings.values.compactMap { ($0 as? [String: Any])?["kind"] as? String }
                let contractKinds: Set<String> = ["evm", "contract"]
                if schema == "iml/1", kinds.contains(where: { contractKinds.contains($0) }) {
                    codes.insert(.E_SCHEMA_KIND)
                }
                if schema == "ciml/2", kinds.contains("openapi") {
                    codes.insert(.E_SCHEMA_KIND)
                }
            }
        }
        // --- Integrity digest (only when the document declares one) ---
        // The digest is sha256: + lowercase hex SHA-256 of the RFC 8785 canonical form of the
        // document with the top-level `integrity` key removed. A mismatch means the content changed
        // after the digest was written: E_DIGEST. (Extreme numeric literals can exceed Foundation's
        // JSON parse precision; spec/security.md directs such values be written as strings.)
        if let integrity = doc["integrity"] as? [String: Any], let stated = integrity["digest"] as? String {
            let canonical = NetRunnerIMLCanonical.canonicalForDigest(doc)
            let hex = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
            if stated.lowercased() != "sha256:" + hex { codes.insert(.E_DIGEST) }
        }
        // --- Binding conformance (OpenAPI operations / EVM ABI functions) ---
        for code in NetRunnerIMLBindings.check(doc: doc) { codes.insert(code) }
        if let id = doc["id"] as? String {
            let r = NSRange(id.startIndex..., in: id)
            if idPattern.firstMatch(in: id, range: r) == nil { codes.insert(.E_SCHEMA) }
        }
        if let title = doc["title"] as? String, title.count > 120 { codes.insert(.E_SCHEMA) }

        // --- Forbidden keys at any depth, with the model.md exemptions ---
        scanForbidden(doc, context: .normal, codes: &codes)

        // --- Links (https/ipfs) ---
        scanURLs(doc, codes: &codes)

        let bindings = (doc["bindings"] as? [String: Any]) ?? [:]
        let dataEntries = (doc["data"] as? [String: Any]) ?? [:]
        let objects = (doc["objects"] as? [String: Any]) ?? [:]
        if objects.count > 5000 { codes.insert(.E_SCHEMA) }

        // --- Data references point at real bindings ---
        for (_, v) in dataEntries {
            if let entry = v as? [String: Any], let b = entry["binding"] as? String, bindings[b] == nil {
                codes.insert(.E_UNKNOWN_BINDING)
            }
        }

        // --- Per-object checks + field-name uniqueness ---
        var fieldNames = Set<String>()
        let fieldIDs = Set(objects.compactMap { (id, v) -> String? in
            (v as? [String: Any])?["type"] as? String == "field" ? id : nil
        })
        for (_, v) in objects {
            guard let obj = v as? [String: Any] else { codes.insert(.E_SCHEMA); continue }
            validateObject(obj, bindings: bindings, data: dataEntries, fieldIDs: fieldIDs,
                           fieldNames: &fieldNames, codes: &codes)
        }

        // --- Containment tree: root, children exist, single parent, no cycle, no orphan ---
        validateContainment(root: doc["root"] as? String, objects: objects, codes: &codes)

        return IMLValidationResult(codes: Array(codes).sorted { $0.rawValue < $1.rawValue })
    }

    // MARK: - Forbidden-key scan

    private enum KeyContext { case normal, authored, bindingsSubtree, tokensRoot, tokenGroup }

    private static func scanForbidden(_ node: Any, context: KeyContext, codes: inout Set<IMLCode>) {
        if let dict = node as? [String: Any] {
            for (k, v) in dict {
                let keyExempt: Bool
                switch context {
                case .bindingsSubtree, .authored, .tokenGroup: keyExempt = true
                case .normal, .tokensRoot: keyExempt = false
                }
                if !keyExempt && forbiddenKeys.contains(k) { codes.insert(.E_FORBIDDEN_KEY) }

                let childContext: KeyContext
                if context == .bindingsSubtree {
                    childContext = .bindingsSubtree
                } else if k == "bindings" {
                    childContext = .bindingsSubtree
                } else if k == "objects" || k == "data" || k == "inputs" {
                    childContext = .authored            // the keys directly inside are author ids
                } else if k == "tokens" {
                    childContext = .tokensRoot           // its children are token groups
                } else if context == .tokensRoot {
                    childContext = .tokenGroup           // keys directly inside a group are authored
                } else {
                    childContext = .normal
                }
                scanForbidden(v, context: childContext, codes: &codes)
            }
        } else if let arr = node as? [Any] {
            let childContext: KeyContext = (context == .bindingsSubtree) ? .bindingsSubtree : .normal
            for e in arr { scanForbidden(e, context: childContext, codes: &codes) }
        }
    }

    // MARK: - URL scheme scan

    private static func scanURLs(_ node: Any, codes: inout Set<IMLCode>) {
        if let dict = node as? [String: Any] {
            for (k, v) in dict {
                if ["homepage", "icon", "src", "href"].contains(k), let s = v as? String {
                    if !(s.hasPrefix("https://") || s.hasPrefix("ipfs://")) { codes.insert(.E_URL_SCHEME) }
                }
                scanURLs(v, codes: &codes)
            }
        } else if let arr = node as? [Any] {
            for e in arr { scanURLs(e, codes: &codes) }
        }
    }

    // MARK: - Object checks

    private static func validateObject(_ obj: [String: Any],
                                       bindings: [String: Any],
                                       data: [String: Any],
                                       fieldIDs: Set<String>,
                                       fieldNames: inout Set<String>,
                                       codes: inout Set<IMLCode>) {
        guard let type = obj["type"] as? String else { codes.insert(.E_OBJECT_SHAPE); return }
        if !objectTypes.contains(type) { codes.insert(.E_SCHEMA) }
        if obj["accessibility"] == nil || (obj["accessibility"] as? [String: Any])?["label"] == nil {
            codes.insert(.E_OBJECT_SHAPE)
        }

        switch type {
        case "field":
            guard let field = obj["field"] as? [String: Any] else { codes.insert(.E_OBJECT_SHAPE); return }
            if let name = field["name"] as? String {
                if fieldNames.contains(name) { codes.insert(.E_DUPLICATE_FIELD) }
                fieldNames.insert(name)
            } else { codes.insert(.E_OBJECT_SHAPE) }
            if let input = field["inputType"] as? String {
                if !inputTypes.contains(input) { codes.insert(.E_OBJECT_SHAPE) }
                if input == "amount" && field["decimals"] == nil { codes.insert(.E_OBJECT_SHAPE) }
                if input == "select" && field["options"] == nil { codes.insert(.E_OBJECT_SHAPE) }
            } else { codes.insert(.E_OBJECT_SHAPE) }

        case "action":
            guard let action = obj["action"] as? [String: Any] else { codes.insert(.E_OBJECT_SHAPE); return }
            if let b = action["binding"] as? String, bindings[b] == nil { codes.insert(.E_UNKNOWN_BINDING) }
            if let inputs = action["inputs"] as? [String: Any] {
                for (_, src) in inputs {
                    guard let source = src as? [String: Any] else { codes.insert(.E_OBJECT_SHAPE); continue }
                    let sources = ["field", "context", "literal"].filter { source[$0] != nil }
                    if sources.count != 1 { codes.insert(.E_OBJECT_SHAPE) }
                    if let fieldRef = source["field"] as? String, !fieldIDs.contains(fieldRef) {
                        codes.insert(.E_UNKNOWN_FIELD)
                    }
                }
            }

        case "extension":
            if (obj["fallback"] as? String) == nil { codes.insert(.E_EXTENSION_FALLBACK) }

        default:
            break
        }

        // A `value` that reads `data` must name a real data entry.
        if let value = obj["value"] as? [String: Any], let dref = value["data"] as? String, data[dref] == nil {
            codes.insert(.E_UNKNOWN_DATA)
        }

        // Presentation: roles have closed values; token slots must be token references.
        if let presentation = obj["presentation"] as? [String: Any] {
            for (k, v) in presentation {
                if let allowed = roleValues[k] {
                    if let s = v as? String, !allowed.contains(s) { codes.insert(.E_PRESENTATION) }
                } else if tokenSlots.contains(k) {
                    if let s = v as? String {
                        if !(s.hasPrefix("{") && s.hasSuffix("}")) { codes.insert(.E_RAW_STYLE) }
                    } else { codes.insert(.E_RAW_STYLE) }
                } else {
                    // presentation holds only roles and token slots; any other key is raw styling.
                    codes.insert(.E_RAW_STYLE)
                }
            }
        }
    }

    // MARK: - Containment

    private static func validateContainment(root: String?, objects: [String: Any], codes: inout Set<IMLCode>) {
        guard let root else { codes.insert(.E_ROOT); return }
        if objects[root] == nil { codes.insert(.E_ROOT) }

        // Build child edges; detect unknown children and duplicate parents.
        var childrenOf: [String: [String]] = [:]
        var parentCount: [String: Int] = [:]
        for (id, v) in objects {
            let kids = ((v as? [String: Any])?["children"] as? [Any])?.compactMap { $0 as? String } ?? []
            childrenOf[id] = kids
            for kid in kids {
                if objects[kid] == nil { codes.insert(.E_UNKNOWN_CHILD) }
                parentCount[kid, default: 0] += 1
            }
        }
        if parentCount.values.contains(where: { $0 > 1 }) { codes.insert(.E_DUPLICATE_PARENT) }
        if (parentCount[root] ?? 0) > 0 { codes.insert(.E_ROOT) }   // root MUST NOT be a child

        // Global cycle detection (DFS with colors) over all objects.
        var color: [String: Int] = [:]   // 0=white,1=gray,2=black
        var sawCycle = false
        func dfs(_ node: String) {
            color[node] = 1
            for kid in childrenOf[node] ?? [] where objects[kid] != nil {
                let c = color[kid] ?? 0
                if c == 1 { sawCycle = true }
                else if c == 0 { dfs(kid) }
            }
            color[node] = 2
        }
        for id in objects.keys where (color[id] ?? 0) == 0 { dfs(id) }
        if sawCycle { codes.insert(.E_CYCLE) }

        // Reachability from root (only meaningful if no cycle corrupts the walk).
        if objects[root] != nil {
            var reachable = Set<String>()
            var stack = [root]
            while let n = stack.popLast() {
                guard reachable.insert(n).inserted else { continue }
                for kid in childrenOf[n] ?? [] where objects[kid] != nil { stack.append(kid) }
            }
            if reachable.count < objects.count { codes.insert(.E_ORPHAN) }
        }
    }
}
