import Foundation

// The Mac Gateway as one more tool system in Stella's directory. It reuses the existing directory
// adapter for listing, and replaces only the part that would be wrong for the Gateway: a call the
// Mac is holding for the owner's fingerprint is NOT a finished task and is never reported as one.

struct StellaGatewayExchange: StellaMCPExchange {
    let connection: StellaConnection
    let channel: any StellaGatewayChannel

    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data {
        guard let params = try JSONSerialization.jsonObject(with: Data(paramsJSON.utf8)) as? [String: Any] else { throw StellaContinuityError.invalid }
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "method": method, "params": params],
                                              options: [.sortedKeys])
        let reply = try await channel.send("POST", "/v1/mcp", body: body)
        guard reply.status == 200 else { throw StellaContinuityError.transport }
        return reply.body
    }
}

struct StellaGatewayTaskTransport: StellaCapabilitySource, StellaTaskTransport {
    let connection: StellaConnection
    let channel: any StellaGatewayChannel
    private var tools: StellaGatewayTools { StellaGatewayTools(channel: channel) }

    func page(cursor: String?) async throws -> StellaCapabilityPage {
        try await StellaMCPDirectoryAdapter(exchange: StellaGatewayExchange(connection: connection, channel: channel)).page(cursor: cursor)
    }

    func execute(_ task: StellaDelegatedTask, attemptID: UUID,
                 receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt {
        guard task.connection == connection,
              let arguments = try JSONSerialization.jsonObject(with: Data(task.argumentsJSON.utf8)) as? [String: Any] else { throw StellaContinuityError.scope }
        let outcome: StellaGatewayOutcome
        do { outcome = try await tools.call(task.capability, arguments: arguments) } catch { throw StellaContinuityError.transport }
        switch outcome {
        case .done(let text, let receipt):
            try await receive(.init(text: text))
            return .init(remoteID: receipt, summary: "The Mac reports this done. Its report is a receipt, not independent proof.")
        case .approvalRequired, .refused, .busy, .off:
            // Waiting for the owner on the Mac's terms, or declined by the Mac: not done.
            throw StellaContinuityError.blocked
        case .failed, .unavailable:
            throw StellaContinuityError.transport
        }
    }
}
