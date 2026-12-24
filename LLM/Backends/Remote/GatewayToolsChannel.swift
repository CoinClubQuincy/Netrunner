import Foundation

// The sealed channel to a paired Mac, as the transport for the Gateway's tools. One sealed request
// per call; nothing is added to it and nothing is kept.
//
// Not constructed anywhere yet: the app does not offer the Mac's tools until the owner has turned
// them on at the Mac.
struct GatewaySealedToolsChannel: StellaGatewayChannel {
    let client: GatewayClient
    /// A tool call returns when the tool has finished on the Mac, which for an agent task can be
    /// up to thirty minutes. Everything else answers at once.
    static let callTimeout: TimeInterval = 1860
    static let quickTimeout: TimeInterval = 15

    static func timeout(for path: String) -> TimeInterval {
        path == "/v1/mcp" || path == "/v1/mcp/approve" ? callTimeout : quickTimeout
    }

    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, body: Data) {
        let response = try await client.send(method, path, body: body, timeout: Self.timeout(for: path))
        return (response.status, response.body)
    }
}
