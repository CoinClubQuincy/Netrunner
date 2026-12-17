import Foundation

// IML binding conformance — OpenAPI (iml/1) and EVM ABI (ciml/2) action/data checks.
//
// An action (and a `data` read) names a binding + operation. This verifies the call against the
// bound contract/spec, fail-closed, per spec/iml.md and spec/ciml.md:
//   OpenAPI: operation must exist (once); effect must match the HTTP method (GET/HEAD read, else
//     write); every required parameter needs a source; inputs must be known; a document may not set
//     a credential/routing header or an action `value` (E_OPENAPI_OPERATION/EFFECT/INPUT/SPEC).
//   ABI: operation must name an ABI function (overloaded names need the full signature); inputs
//     must match the function's parameters by name; sources must fit the ABI type; `value` only on
//     payable; effect must match stateMutability and a data read may not call a state-changing
//     function (E_ABI_FUNCTION/OVERLOAD/INPUT_MISSING/INPUT_UNKNOWN/TYPE/VALUE/EFFECT).
//
// Checks are conservative: where a construct is ambiguous or unmodelled, nothing is flagged, so a
// valid document never trips. Pure Foundation.
enum NetRunnerIMLBindings {

    static func check(doc: [String: Any]) -> Set<IMLCode> {
        var codes = Set<IMLCode>()
        let bindings = (doc["bindings"] as? [String: Any]) ?? [:]
        let objects = (doc["objects"] as? [String: Any]) ?? [:]
        let data = (doc["data"] as? [String: Any]) ?? [:]

        // Field id -> inputType, for ABI type-fit checks.
        var fieldInputType: [String: String] = [:]
        for (id, raw) in objects {
            guard let o = raw as? [String: Any], (o["type"] as? String) == "field",
                  let f = o["field"] as? [String: Any], let it = f["inputType"] as? String else { continue }
            fieldInputType[id] = it
        }

        for (_, raw) in objects {
            guard let o = raw as? [String: Any], (o["type"] as? String) == "action",
                  let call = o["action"] as? [String: Any] else { continue }
            checkCall(call, isDataRead: false, bindings: bindings, fieldInputType: fieldInputType, into: &codes)
        }
        for (_, raw) in data {
            guard let entry = raw as? [String: Any], entry["binding"] != nil else { continue }
            checkCall(entry, isDataRead: true, bindings: bindings, fieldInputType: fieldInputType, into: &codes)
        }
        return codes
    }

    private static func checkCall(_ call: [String: Any], isDataRead: Bool, bindings: [String: Any],
                                  fieldInputType: [String: String], into codes: inout Set<IMLCode>) {
        guard let bindingID = call["binding"] as? String,
              let binding = bindings[bindingID] as? [String: Any],
              let operation = call["operation"] as? String else { return }
        let inputs = (call["inputs"] as? [String: Any]) ?? [:]
        let effect = (call["effect"] as? String) ?? (isDataRead ? "read" : "")
        let hasValue = call["value"] != nil

        if let abi = binding["abi"] as? [[String: Any]] {
            checkABI(operation: operation, inputs: inputs, effect: effect, isDataRead: isDataRead,
                     hasValue: hasValue, abi: abi, fieldInputType: fieldInputType, into: &codes)
        } else if let spec = (binding["spec"] as? [String: Any])?["inline"] as? [String: Any] {
            checkOpenAPI(operation: operation, inputs: inputs, effect: effect, isDataRead: isDataRead,
                         hasValue: hasValue, spec: spec, into: &codes)
        }
    }

    // MARK: - EVM ABI

    private struct ABIFunc { let name: String; let stateMutability: String; let params: [(name: String, type: String)] }

    private static func checkABI(operation: String, inputs: [String: Any], effect: String, isDataRead: Bool,
                                 hasValue: Bool, abi: [[String: Any]], fieldInputType: [String: String],
                                 into codes: inout Set<IMLCode>) {
        var funcs: [ABIFunc] = []
        for entry in abi where (entry["type"] as? String) == "function" {
            guard let name = entry["name"] as? String else { continue }
            let sm = (entry["stateMutability"] as? String) ?? "nonpayable"
            let raw = (entry["inputs"] as? [[String: Any]]) ?? []
            let params = raw.enumerated().map { (i, p) -> (String, String) in
                ((p["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "arg\(i)", (p["type"] as? String) ?? "")
            }
            funcs.append(ABIFunc(name: name, stateMutability: sm, params: params))
        }

        // Resolve by bare name or full signature "name(type,type)".
        let fn: ABIFunc?
        if let paren = operation.firstIndex(of: "(") {
            let bare = String(operation[operation.startIndex..<paren])
            let sig = canonicalSignature(operation)
            fn = funcs.first { $0.name == bare && signature($0) == sig }
            if fn == nil { codes.insert(.E_ABI_FUNCTION); return }
        } else {
            let matches = funcs.filter { $0.name == operation }
            if matches.isEmpty { codes.insert(.E_ABI_FUNCTION); return }
            if matches.count > 1 { codes.insert(.E_ABI_OVERLOAD); return }
            fn = matches[0]
        }
        guard let f = fn else { return }

        // Effect vs stateMutability (view/pure are reads). A data read may not call a write.
        let isRead = (f.stateMutability == "view" || f.stateMutability == "pure")
        if isDataRead {
            if !isRead { codes.insert(.E_ABI_EFFECT) }
        } else if (effect == "read") != isRead {
            codes.insert(.E_ABI_EFFECT)
        }

        // value only on payable.
        if hasValue && f.stateMutability != "payable" { codes.insert(.E_ABI_VALUE) }

        // Inputs: every parameter needs a source; inputs must be parameters.
        let paramNames = Set(f.params.map(\.name))
        for p in f.params where inputs[p.name] == nil { codes.insert(.E_ABI_INPUT_MISSING) }
        for name in inputs.keys where !paramNames.contains(name) { codes.insert(.E_ABI_INPUT_UNKNOWN) }

        // Type fit for provided sources.
        for p in f.params {
            guard let src = inputs[p.name] as? [String: Any] else { continue }
            if let fieldID = src["field"] as? String, let it = fieldInputType[fieldID] {
                if !abiAccepts(p.type, inputType: it) { codes.insert(.E_ABI_TYPE) }
            } else if let lit = src["literal"], !literalFits(p.type, lit) {
                codes.insert(.E_ABI_TYPE)
            }
        }
    }

    private static func signature(_ f: ABIFunc) -> String { "\(f.name)(\(f.params.map(\.type).joined(separator: ",")))" }
    private static func canonicalSignature(_ op: String) -> String { op.replacingOccurrences(of: " ", with: "") }

    private static func baseType(_ t: String) -> String {
        var s = t
        if let b = s.firstIndex(of: "[") { s = String(s[s.startIndex..<b]) }  // strip array suffix
        return s
    }

    private static func abiAccepts(_ abiType: String, inputType: String) -> Bool {
        let base = baseType(abiType); let it = inputType.lowercased()
        if base == "bool" { return it == "boolean" }
        if base.hasPrefix("uint") || base.hasPrefix("int") { return ["amount", "number", "integer", "uint", "int"].contains(it) }
        if base == "address" { return ["address", "text", "string"].contains(it) }
        if base == "string" { return ["text", "string"].contains(it) }
        if base.hasPrefix("bytes") { return ["text", "bytes", "string"].contains(it) }
        return true  // unmodelled ABI type: do not flag
    }

    private static func literalFits(_ abiType: String, _ value: Any) -> Bool {
        let base = baseType(abiType)
        if base.hasPrefix("uint") || base.hasPrefix("int") {
            if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return true }
            if let s = value as? String { return Double(s) != nil || (!s.isEmpty && s.allSatisfy(\.isNumber)) }
            return false
        }
        if base == "bool" { return (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }
        return true  // other types: do not flag literals
    }

    // MARK: - OpenAPI

    private struct Op { let method: String; let params: [(name: String, required: Bool)]; let hasBody: Bool }

    private static func checkOpenAPI(operation: String, inputs: [String: Any], effect: String, isDataRead: Bool,
                                     hasValue: Bool, spec: [String: Any], into codes: inout Set<IMLCode>) {
        // Only OpenAPI 3.x.
        let version = (spec["openapi"] as? String) ?? ""
        if !version.hasPrefix("3.") { codes.insert(.E_OPENAPI_SPEC); return }

        // operationId -> operation; detect duplicates.
        var ops: [String: Op] = [:]
        var seen = Set<String>(); var duplicated = Set<String>()
        let paths = (spec["paths"] as? [String: Any]) ?? [:]
        for (_, raw) in paths {
            guard let methods = raw as? [String: Any] else { continue }
            for (method, mraw) in methods {
                guard let op = mraw as? [String: Any], let oid = op["operationId"] as? String else { continue }
                if !seen.insert(oid).inserted { duplicated.insert(oid) }
                let params = ((op["parameters"] as? [[String: Any]]) ?? []).compactMap { p -> (String, Bool)? in
                    guard let n = p["name"] as? String else { return nil }
                    return (n, (p["required"] as? Bool) ?? false)
                }
                ops[oid] = Op(method: method.lowercased(), params: params, hasBody: op["requestBody"] != nil)
            }
        }

        if duplicated.contains(operation) { codes.insert(.E_OPENAPI_OPERATION); return }
        guard let op = ops[operation] else { codes.insert(.E_OPENAPI_OPERATION); return }

        // Effect vs method (GET/HEAD read, else write).
        let isRead = (op.method == "get" || op.method == "head")
        if isDataRead {
            if !isRead { codes.insert(.E_OPENAPI_EFFECT) }
        } else if (effect == "read") != isRead {
            codes.insert(.E_OPENAPI_EFFECT)
        }

        // A document may never set a credential/routing header, or an action value.
        let forbiddenHeaders: Set<String> = ["authorization", "cookie", "host"]
        if hasValue { codes.insert(.E_OPENAPI_INPUT) }
        for name in inputs.keys where forbiddenHeaders.contains(name.lowercased()) { codes.insert(.E_OPENAPI_INPUT) }

        // Required parameters need a source.
        for p in op.params where p.required && inputs[p.name] == nil { codes.insert(.E_OPENAPI_INPUT) }

        // Unknown inputs — only enforced when the operation has no request body (body props are
        // unmodelled here, so a body operation is left lenient to avoid false positives).
        if !op.hasBody {
            let known = Set(op.params.map(\.name))
            for name in inputs.keys where !known.contains(name) && !forbiddenHeaders.contains(name.lowercased()) {
                codes.insert(.E_OPENAPI_INPUT)
            }
        }
    }
}
