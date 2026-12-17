import Foundation

// MARK: - ACP client session driver (NetRunner Happy pillar, client half)
//
// Drives an Agent Client Protocol conversation over a transport, composing the pure core
// (NetRunnerACP.swift): it encodes/decodes JSON-RPC envelopes with ACPCodec, advances the
// ACPSession state machine, and routes every agent-initiated tool request through
// ACPPermissionGate before answering. It is transport-agnostic: the byte channel is injected.
//
// The real transport — spawning the owner's already-authenticated agent CLI over stdio on a
// desktop host, or an OpenAI-compatible local endpoint — is app/native-build register (and on iOS
// an agent CLI cannot be spawned at all, so that transport runs on the Mac via the gateway). A
// live agent host is required for functional acceptance, which remains outstanding; this driver and
// its protocol handling are verified against a scripted in-memory transport.
//
// Security doctrine (from the core): the descriptor carries no credential surface, and voice is
// never authorization — a consequential tool request is never auto-allowed, it is surfaced to the
// owner through deterministic Authority (the injected `authorize` closure).

/// A framed bidirectional byte channel carrying one JSON-RPC message per send/receive. Injected so
/// the driver is testable without a process or socket. `receive` returns nil at end of stream.
public protocol ACPByteTransport: Sendable {
    func send(_ message: Data) async throws
    func receive() async throws -> Data?
}

public enum ACPClientError: Error, Equatable {
    case transportClosed            // the agent ended the stream before the turn completed
    case agentError(code: Int, message: String)
    case protocolViolation(String)
}

public struct ACPClient: Sendable {
    public let descriptor: ACPAgentDescriptor
    let transport: ACPByteTransport
    /// Surfaces a gated (consequential) tool request to deterministic Authority. Returns true to
    /// allow. Never called for a non-consequential request (those are auto-allowed by the gate).
    let authorize: @Sendable (ACPToolRequest, _ reason: String) async -> Bool

    public init(descriptor: ACPAgentDescriptor, transport: ACPByteTransport,
                authorize: @escaping @Sendable (ACPToolRequest, _ reason: String) async -> Bool) {
        self.descriptor = descriptor
        self.transport = transport
        self.authorize = authorize
    }

    // MARK: Lifecycle

    /// Initialize the session: send `initialize`, await its response, advance the state machine.
    @discardableResult
    public func initialize(_ session: inout ACPSession, id: Int = 0) async throws -> JSONValue {
        try await send(.request(id: id, method: "initialize", params: nil))
        let result = try await awaitResponse(to: id, session: &session, viaVoice: false)
        try session.apply(.initialize)
        return result
    }

    /// Run one prompt turn. Sends `session/prompt`, pumps interleaved notifications and agent tool
    /// requests (each gated), and returns the turn's response. `viaVoice` marks whether the prompt
    /// originated from voice, which the gate uses to refuse auto-allowing consequential tools.
    @discardableResult
    public func prompt(_ text: String, session: inout ACPSession, id: Int, viaVoice: Bool) async throws -> JSONValue {
        try session.apply(.startPrompt)
        try await send(.request(id: id, method: "session/prompt",
                          params: .object(["text": .string(text)])))
        let result = try await awaitResponse(to: id, session: &session, viaVoice: viaVoice)
        try session.apply(.completeTurn)
        return result
    }

    public func end(_ session: inout ACPSession) async throws {
        try await send(.notification(method: "session/end", params: nil))
        try session.apply(.end)
    }

    // MARK: Message pump

    /// Read messages until the response to `id` arrives. Agent requests (tool calls) are answered
    /// inline through the permission gate; notifications are ignored; a failure throws.
    private func awaitResponse(to id: Int, session: inout ACPSession, viaVoice: Bool) async throws -> JSONValue {
        while true {
            guard let data = try await transport.receive() else { throw ACPClientError.transportClosed }
            let env = try ACPCodec.decode(data)
            switch env {
            case .response(let rid, let result):
                guard rid == id else { throw ACPClientError.protocolViolation("response id \(rid) != \(id)") }
                return result
            case .failure(let fid, let code, let message):
                if fid == nil || fid == id { throw ACPClientError.agentError(code: code, message: message) }
                // A failure for another id is out of band; keep pumping.
            case .request(let reqID, let method, let params):
                try await handleAgentRequest(id: reqID, method: method, params: params, viaVoice: viaVoice)
            case .notification:
                continue   // progress/log notifications carry no authority; ignore for the turn result
            }
        }
    }

    /// Answer an agent-initiated request. The only kind that matters for security is a tool-call
    /// permission request; everything else is acknowledged. Consequential tools are gated.
    private func handleAgentRequest(id: Int, method: String, params: JSONValue?, viaVoice: Bool) async throws {
        guard method == "session/request_permission" || method == "tool/permission" else {
            // Unknown agent request: acknowledge without granting anything.
            try await send(.response(id: id, result: .object(["acknowledged": .bool(true)])))
            return
        }
        let tool = params?.string("tool") ?? ""
        let consequential = params?.bool("consequential") ?? true   // default to the safe side
        let request = ACPToolRequest(agentID: descriptor.id, tool: tool,
                                     consequential: consequential, viaVoice: viaVoice)
        let decision = ACPPermissionGate.decide(request)
        let allowed: Bool
        switch decision {
        case .allow:
            allowed = true
        case .requireAuthorization(let reason):
            allowed = await authorize(request, reason)
        }
        try await send(.response(id: id, result: .object(["allow": .bool(allowed)])))
    }

    private func send(_ env: ACPEnvelope) async throws {
        try await transport.send(try ACPCodec.encode(env))
    }
}

// Small typed accessors on JSONValue for params.
public extension JSONValue {
    func string(_ key: String) -> String? {
        if case .object(let o) = self, case .string(let s)? = o[key] { return s }
        return nil
    }
    func bool(_ key: String) -> Bool? {
        if case .object(let o) = self, case .bool(let b)? = o[key] { return b }
        return nil
    }
}
