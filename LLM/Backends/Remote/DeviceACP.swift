import Foundation

// MARK: - Device half of ACP (ask the owner's agent on the Mac)
//
// Counterpart to the Mac-side SealedChannelService /v1/acp/prompt route. The phone cannot spawn an
// agent CLI, but it reaches the Mac — which can — over the sealed gateway, and the Mac runs the ACP
// turn and returns the reply. This makes agent interoperability reachable from the device end to end.
//
// Security: the request carries only the prompt text (data). Consequential tools are denied on the
// Mac (fail closed — no interactive back-channel over a single sealed request); the agent runs under
// the owner's own already-authenticated install, and no credential crosses this boundary. A live
// agent install on the Mac is required for functional acceptance, which remains outstanding.

enum DeviceACPError: Error, Equatable {
    case notPaired            // no stored GatewayCredentials / no live route for this Mac
    case refused(Int, String) // the Mac declined (status + reason, e.g. 503 no_agent_host)
}

struct DeviceACP: Sendable {
    var rootFor: @Sendable (_ macID: String) async -> URL?
    var credentialsFor: @Sendable (_ macID: String) -> GatewayCredentials? = { GatewayCredentialVault.load(macID: $0) }

    /// Run one agent turn on the paired Mac and return the agent's reply text.
    func prompt(_ text: String, macID: String, viaVoice: Bool) async throws -> String {
        guard let creds = credentialsFor(macID), let root = await rootFor(macID) else {
            throw DeviceACPError.notPaired
        }
        let body = try JSONSerialization.data(withJSONObject: ["text": text, "via_voice": viaVoice])
        let client = GatewayClient(root: root, credentials: creds)
        let resp = try await client.send("POST", "/v1/acp/prompt", body: body, timeout: 120)
        guard resp.status == 200 else {
            throw DeviceACPError.refused(resp.status, (resp.json?["error"] as? String) ?? "")
        }
        return (resp.json?["text"] as? String) ?? ""
    }
}
