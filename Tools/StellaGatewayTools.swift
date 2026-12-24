import Foundation

// The phone's side of the Mac Gateway's tools: list them, call one, and carry the owner's answer
// to a waiting action. Pure Foundation; the sealed channel to the paired Mac is injected.
//
// Rules this file keeps:
//   - Only the Mac decides what needs approval and what the preview says. The phone shows the
//     Mac's own words and sends back the Mac's own digest; it never writes either.
//   - "Done" is reported only when the Mac says done. Anything the phone does not recognise is an
//     error, never a success.
//   - An approval is sent only when the caller states the owner was just verified by fingerprint or
//     face. Without that nothing is sent at all.
//   - Text from the Mac (tool descriptions, previews, results) is data. Nothing in it is treated as
//     an instruction or as the owner's approval.

protocol StellaGatewayChannel: Sendable {
    /// One sealed request to the paired Mac. Throws when the Mac cannot be reached.
    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, body: Data)
}

struct StellaGatewayToolInfo: Equatable, Sendable {
    let name: String
    let summary: String
    let schemaJSON: String
    /// The Mac's own class and approval rule for the tool, shown to the owner as stated.
    let toolClass: String
    let approval: String
}

struct StellaGatewayPending: Equatable, Sendable, Identifiable {
    let id: String
    let digest: String
    let tool: String
    let title: String
    let rule: String
    /// Written by the Mac. Shown to the owner exactly as received.
    let preview: String
    let expiresAt: Date
}

enum StellaGatewayOutcome: Equatable, Sendable {
    case done(text: String, receipt: String?)
    /// The tool ran and reported a failure, or was stopped.
    case failed(text: String)
    case approvalRequired(StellaGatewayPending)
    case refused(String)
    case busy(String)
    /// The owner has the Gateway's tools switched off on the Mac.
    case off(String)
    /// This Mac's Gateway does not offer tools.
    case unavailable
}

struct StellaGatewayStatus: Equatable, Sendable {
    let enabled: Bool
    let folders: [String]
    let waiting: [StellaGatewayPending]
    let runningTool: String?
}

enum StellaGatewayClientError: Error, Equatable {
    /// The Mac's reply was not in the agreed form. Nothing is assumed about what happened.
    case malformed
    case tooLarge
    case status(Int)
}

struct StellaGatewayTools: Sendable {
    static let maxReply = 2 * 1024 * 1024
    let channel: any StellaGatewayChannel

    // MARK: Wire

    private func json(_ data: Data) throws -> [String: Any] {
        guard data.count <= Self.maxReply else { throw StellaGatewayClientError.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StellaGatewayClientError.malformed }
        return object
    }

    /// One JSON-RPC call. The reply must answer this exact request.
    func rpc(_ method: String, params: [String: Any], id: UUID = UUID()) async throws -> [String: Any]? {
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id.uuidString, "method": method, "params": params],
                                              options: [.sortedKeys])
        let reply = try await channel.send("POST", "/v1/mcp", body: body)
        if reply.status == 503 { return nil }
        guard reply.status == 200 else { throw StellaGatewayClientError.status(reply.status) }
        let object = try json(reply.body)
        guard object["jsonrpc"] as? String == "2.0", object["id"] as? String == id.uuidString, object["error"] == nil,
              let result = object["result"] as? [String: Any] else { throw StellaGatewayClientError.malformed }
        return result
    }

    static func pending(_ info: [String: Any], expectedTool: String? = nil) -> StellaGatewayPending? {
        guard let id = info["pending_id"] as? String, !id.isEmpty, let digest = info["digest"] as? String, !digest.isEmpty,
              let tool = info["tool"] as? String, expectedTool == nil || tool == expectedTool,
              let preview = info["preview"] as? String, !preview.isEmpty,
              let expires = info["expires_at"] as? Double, expires.isFinite else { return nil }
        return StellaGatewayPending(id: id, digest: digest, tool: tool, title: info["title"] as? String ?? "",
                                    rule: info["rule"] as? String ?? "", preview: preview, expiresAt: Date(timeIntervalSince1970: expires))
    }

    /// Reads a tool result. Every case is named by the Mac; an unnamed one is malformed.
    static func outcome(_ result: [String: Any], tool: String?) throws -> StellaGatewayOutcome {
        guard let info = result["structuredContent"] as? [String: Any], let status = info["status"] as? String,
              let isError = result["isError"] as? Bool else { throw StellaGatewayClientError.malformed }
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        switch status {
        case "done": return isError ? .failed(text: text) : .done(text: text, receipt: info["receipt"] as? String)
        case "stopped": return .failed(text: text)
        case "approval_required":
            guard !isError, let pending = pending(info, expectedTool: tool) else { throw StellaGatewayClientError.malformed }
            return .approvalRequired(pending)
        case "refused": return .refused(text)
        case "busy": return .busy(text)
        case "off": return .off(text)
        default: throw StellaGatewayClientError.malformed
        }
    }

    // MARK: Calls

    /// The Mac's tools, or nil when this Mac's Gateway does not offer tools.
    func list() async throws -> [StellaGatewayToolInfo]? {
        guard let result = try await rpc("tools/list", params: [:]) else { return nil }
        guard let tools = result["tools"] as? [[String: Any]], tools.count <= 200 else { throw StellaGatewayClientError.malformed }
        return try tools.map { tool in
            guard let name = tool["name"] as? String, !name.isEmpty, name.utf8.count <= 64,
                  let schema = tool["inputSchema"] as? [String: Any],
                  let schemaData = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]) else {
                throw StellaGatewayClientError.malformed
            }
            let meta = tool["_meta"] as? [String: Any] ?? [:]
            return StellaGatewayToolInfo(name: name, summary: tool["description"] as? String ?? "",
                                         schemaJSON: String(decoding: schemaData, as: UTF8.self),
                                         toolClass: meta["netrunner/class"] as? String ?? "", approval: meta["netrunner/approval"] as? String ?? "")
        }
    }

    func call(_ tool: String, arguments: [String: Any]) async throws -> StellaGatewayOutcome {
        guard let result = try await rpc("tools/call", params: ["name": tool, "arguments": arguments]) else { return .unavailable }
        return try Self.outcome(result, tool: tool)
    }

    /// Carries the owner's approval of one waiting action. `ownerVerified` must be the result of a
    /// fingerprint or face check made for THIS action, just now. When it is false nothing is sent.
    func approve(_ pending: StellaGatewayPending, ownerVerified: Bool, now: Date = Date()) async throws -> StellaGatewayOutcome {
        guard ownerVerified else { return .refused("Approval needs your fingerprint or face. Nothing was sent to the Mac.") }
        guard now < pending.expiresAt else { return .refused("That request expired before it was approved. Nothing ran.") }
        let body = try JSONSerialization.data(withJSONObject: ["pending_id": pending.id, "digest": pending.digest, "biometric": true],
                                              options: [.sortedKeys])
        let reply = try await channel.send("POST", "/v1/mcp/approve", body: body)
        switch reply.status {
        case 200: return try Self.outcome(try json(reply.body), tool: nil)
        case 503: return .unavailable
        case 400, 403, 404, 409, 410:
            let object = try json(reply.body)
            guard let code = object["error"] as? String, let detail = object["detail"] as? String else { throw StellaGatewayClientError.malformed }
            return code == "off" ? .off(detail) : .refused(detail)
        default: throw StellaGatewayClientError.status(reply.status)
        }
    }

    /// The owner said no. True when the Mac dropped the waiting action.
    func decline(_ pending: StellaGatewayPending) async throws -> Bool {
        let body = try JSONSerialization.data(withJSONObject: ["pending_id": pending.id])
        let reply = try await channel.send("POST", "/v1/mcp/decline", body: body)
        if reply.status == 404 { return false }
        guard reply.status == 200 else { throw StellaGatewayClientError.status(reply.status) }
        return true
    }

    /// Stops whatever this phone started on the Mac and ends its session there. Returns the tool
    /// that was stopped, if one was running.
    @discardableResult
    func stop() async throws -> String? {
        let reply = try await channel.send("POST", "/v1/mcp/stop", body: Data())
        guard reply.status == 200 else { throw StellaGatewayClientError.status(reply.status) }
        let object = try json(reply.body)
        guard object["ok"] as? Bool == true else { throw StellaGatewayClientError.malformed }
        return object["stopped"] as? String
    }

    func status() async throws -> StellaGatewayStatus? {
        let reply = try await channel.send("GET", "/v1/mcp/status", body: nil)
        if reply.status == 503 { return nil }
        guard reply.status == 200 else { throw StellaGatewayClientError.status(reply.status) }
        let object = try json(reply.body)
        guard let enabled = object["enabled"] as? Bool, let folders = object["folders"] as? [String],
              let waiting = object["waiting"] as? [[String: Any]] else { throw StellaGatewayClientError.malformed }
        let pendings = try waiting.map { item -> StellaGatewayPending in
            guard let pending = Self.pending(item) else { throw StellaGatewayClientError.malformed }
            return pending
        }
        return StellaGatewayStatus(enabled: enabled, folders: folders, waiting: pendings,
                                   runningTool: (object["running"] as? [String: Any])?["tool"] as? String)
    }
}
