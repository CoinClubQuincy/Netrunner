import Foundation

// Protocol transport deliberately injected: the iOS app uses its existing authenticated,
// no-redirect MCP session and network/lock checks. Server tool annotations cannot grant authority.
protocol StellaMCPExchange: Sendable {
    var connection: StellaConnection { get }
    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data
}
struct StellaMCPDirectoryAdapter: StellaCapabilitySource, StellaTaskTransport {
    let exchange: any StellaMCPExchange
    var connection: StellaConnection { exchange.connection }
    private func canonical(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
    private func result(_ data: Data, id: UUID) throws -> [String: Any] {
        guard data.count <= 1_048_576,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["jsonrpc"] as? String == "2.0", object["id"] as? String == id.uuidString,
              object["error"] == nil, object["method"] == nil,
              let result = object["result"] as? [String: Any] else { throw StellaContinuityError.transport }
        guard result["inputRequests"] == nil, result["resultType"] == nil || result["resultType"] as? String == "complete" else { throw StellaContinuityError.incomplete }
        return result
    }
    func page(cursor: String?) async throws -> StellaCapabilityPage {
        let id = UUID(); var params: [String: Any] = [:]
        if let cursor { params["cursor"] = cursor }
        let response = try await exchange.request(method: "tools/list", paramsJSON: canonical(params), requestID: id)
        let body = try result(response, id: id)
        guard let tools = body["tools"] as? [[String: Any]], tools.count <= 1000 else { throw StellaContinuityError.invalid }
        let mapped = try tools.map { tool -> StellaCapability in
            guard let name = tool["name"] as? String, let schema = tool["inputSchema"] as? [String: Any] else { throw StellaContinuityError.invalid }
            return .init(connection: connection, name: name, description: tool["description"] as? String ?? "", schemaJSON: try canonical(schema))
        }
        if body["nextCursor"] != nil && !(body["nextCursor"] is String) { throw StellaContinuityError.invalid }
        return .init(tools: mapped, nextCursor: body["nextCursor"] as? String)
    }
    // Only invoked by StellaDelegatedStreams after consuming the exact approval.
    // MCP tool result is a receipt, NOT independent verification of external effects.
    func execute(_ task: StellaDelegatedTask, attemptID: UUID,
                 receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt {
        guard task.connection == connection,
              let args = try JSONSerialization.jsonObject(with: Data(task.argumentsJSON.utf8)) as? [String: Any] else { throw StellaContinuityError.scope }
        let params = try canonical(["name": task.capability, "arguments": args])
        let response = try await exchange.request(method: "tools/call", paramsJSON: params, requestID: attemptID)
        let body = try result(response, id: attemptID)
        guard body["isError"] as? Bool != true else { throw StellaContinuityError.transport }
        try await receive(.init(text: try canonical(body)))
        return .init(remoteID: nil, summary: "MCP handler returned; independently verify any external effect.")
    }
}
