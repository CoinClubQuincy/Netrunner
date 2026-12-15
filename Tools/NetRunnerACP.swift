import Foundation

// NetRunner Happy pillar — Agent Client Protocol (ACP) core (pure logic).
//
// ACP is JSON-RPC 2.0 over a transport (stdio to a locally-installed agent CLI). This file is
// the transport-agnostic core: a JSON value model, an envelope codec, a session state machine,
// an agent descriptor, and the permission gate for agent-requested tools. The actual process
// transport (spawning `claude`/`codex`/`gemini`, stdio piping, MLX/Ollama/llama.cpp endpoints)
// is app-target and lives in the native-build register.
//
// Security doctrine encoded here:
//   * NetRunner reuses the owner's ALREADY-authenticated agent installs. ACPAgentDescriptor
//     carries a launch argv, never a credential field — there is nowhere to put an extracted
//     secret, so adapters cannot intermediate subscription credentials.
//   * Voice is never authorization. A consequential tool request arriving via voice is never
//     auto-allowed; it must be confirmed through deterministic Authority.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py.

// MARK: - JSON value model (order-independent equality for round-trip tests)

public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public static func from(_ any: Any) -> JSONValue {
        switch any {
        case is NSNull: return .null
        case let n as NSNumber:
            // JSONSerialization wraps booleans as CFBoolean-backed NSNumbers; split them out.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String: return .string(s)
        case let a as [Any]: return .array(a.map(JSONValue.from))
        case let o as [String: Any]:
            var out: [String: JSONValue] = [:]
            for (k, v) in o { out[k] = JSONValue.from(v) }
            return .object(out)
        default: return .null
        }
    }

    public func toAny() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.toAny() }
        case .object(let o):
            var out: [String: Any] = [:]
            for (k, v) in o { out[k] = v.toAny() }
            return out
        }
    }
}

// MARK: - Envelope codec (JSON-RPC 2.0)

public enum ACPEnvelope: Equatable, Sendable {
    case request(id: Int, method: String, params: JSONValue?)
    case response(id: Int, result: JSONValue)
    case failure(id: Int?, code: Int, message: String)
    case notification(method: String, params: JSONValue?)
}

public enum ACPCodecError: Error, Equatable {
    case notAnObject
    case wrongVersion
    case unrecognizedShape
    case malformedJSON
}

public enum ACPCodec {
    public static func encode(_ env: ACPEnvelope) throws -> Data {
        var obj: [String: Any] = ["jsonrpc": "2.0"]
        switch env {
        case .request(let id, let method, let params):
            obj["id"] = id; obj["method"] = method
            if let p = params { obj["params"] = p.toAny() }
        case .response(let id, let result):
            obj["id"] = id; obj["result"] = result.toAny()
        case .failure(let id, let code, let message):
            obj["id"] = id as Any? ?? NSNull()
            obj["error"] = ["code": code, "message": message]
        case .notification(let method, let params):
            obj["method"] = method
            if let p = params { obj["params"] = p.toAny() }
        }
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    public static func decode(_ data: Data) throws -> ACPEnvelope {
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: data) }
        catch { throw ACPCodecError.malformedJSON }
        guard let obj = raw as? [String: Any] else { throw ACPCodecError.notAnObject }
        guard (obj["jsonrpc"] as? String) == "2.0" else { throw ACPCodecError.wrongVersion }

        let params = obj["params"].map(JSONValue.from)
        if let errObj = obj["error"] as? [String: Any] {
            let id = obj["id"] as? Int
            let code = (errObj["code"] as? NSNumber)?.intValue ?? 0
            let message = errObj["message"] as? String ?? ""
            return .failure(id: id, code: code, message: message)
        }
        if let method = obj["method"] as? String {
            if let id = obj["id"] as? Int { return .request(id: id, method: method, params: params) }
            return .notification(method: method, params: params)
        }
        if let id = obj["id"] as? Int, obj.keys.contains("result") {
            return .response(id: id, result: JSONValue.from(obj["result"] as Any))
        }
        throw ACPCodecError.unrecognizedShape
    }
}

// MARK: - Session state machine

public enum ACPSessionState: Equatable, Sendable {
    case created, initialized, active, cancelled, ended
}

public enum ACPSessionEvent: Equatable, Sendable {
    case initialize, startPrompt, completeTurn, cancel, resume, end
}

public struct ACPSession: Equatable, Sendable {
    public private(set) var state: ACPSessionState
    public let id: String
    public init(id: String) { self.id = id; self.state = .created }

    public enum TransitionError: Error, Equatable { case invalid(from: ACPSessionState, event: ACPSessionEvent) }

    public mutating func apply(_ event: ACPSessionEvent) throws {
        switch (state, event) {
        case (_, .end): state = .ended
        case (.created, .initialize): state = .initialized
        case (.initialized, .startPrompt): state = .active
        case (.active, .completeTurn): state = .initialized
        case (.active, .cancel): state = .cancelled
        case (.cancelled, .resume): state = .initialized
        default: throw TransitionError.invalid(from: state, event: event)
        }
    }
}

// MARK: - Agent descriptor (no credential surface)

public enum ACPTransport: Equatable, Sendable { case stdio, openAICompatible(baseURL: String) }

public struct ACPAgentDescriptor: Equatable, Sendable {
    public let id: String
    public let displayName: String
    /// argv of the owner's already-authenticated install, e.g. ["claude","--acp"]. There is
    /// deliberately no credential field: NetRunner never stores or extracts agent secrets.
    public let launch: [String]
    public let transport: ACPTransport
    public init(id: String, displayName: String, launch: [String], transport: ACPTransport) {
        self.id = id; self.displayName = displayName; self.launch = launch; self.transport = transport
    }
}

// MARK: - Permission gate for agent-requested tools

public struct ACPToolRequest: Equatable, Sendable {
    public let agentID: String
    public let tool: String
    public let consequential: Bool
    public let viaVoice: Bool
    public init(agentID: String, tool: String, consequential: Bool, viaVoice: Bool) {
        self.agentID = agentID; self.tool = tool; self.consequential = consequential; self.viaVoice = viaVoice
    }
}

public enum ACPPermissionDecision: Equatable, Sendable {
    case allow
    case requireAuthorization(reason: String)
}

public enum ACPPermissionGate {
    public static func decide(_ request: ACPToolRequest) -> ACPPermissionDecision {
        if request.consequential {
            if request.viaVoice {
                return .requireAuthorization(reason: "voice is never authorization for a consequential tool")
            }
            return .requireAuthorization(reason: "consequential tool requires explicit owner authorization")
        }
        return .allow
    }
}
