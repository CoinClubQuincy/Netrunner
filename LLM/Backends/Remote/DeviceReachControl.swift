import Foundation

// MARK: - Device half of Reach remote control (sends ReachControlEvents to the Mac)
//
// Counterpart to the Mac-side SealedChannelService /v1/control routes. The device requests an
// owner-authorized control grant, sends structured input events, and stops the session — all inside
// HPKE-sealed gateway requests.
//
// Security invariants:
//   * The grant is established by the owner approving ON THE MAC (strong, owner-interactive factor);
//     the device cannot self-authorize. Until then, every input is refused (403) by the gate.
//   * Input events carry no authority — they are data mapped to a gate-checked ComputerAction. Only
//     .input-class actions exist here; high-risk actions are not expressible.
//   * Manual takeover on the Mac short-circuits everything (409) until the owner releases.
//
// The live gateway send is environment-gated behind injectable seams; the Mac-side CGEvent injection
// and the screen capture/stream are hardware-exclusive (native-build register). Physical acceptance
// (the Mac actually moving its pointer / typing) remains outstanding and is not claimed here.

enum DeviceReachControlError: Error, Equatable {
    case notPaired            // no stored GatewayCredentials / no live route for this Mac
    case refused(Int, String) // the Mac declined (status + reason, e.g. 403 no grant, 409 takeover)
}

struct DeviceReachControl: Sendable {
    /// Resolves the live gateway ROOT (not …/v1) for a paired Mac. Injected; the app surface wires
    /// LAN discovery. Returns nil when the Mac is not reachable.
    var rootFor: @Sendable (_ macID: String) async -> URL?
    /// Loads stored pairing credentials for a Mac. Overridable for tests.
    var credentialsFor: @Sendable (_ macID: String) -> GatewayCredentials? = { GatewayCredentialVault.load(macID: $0) }

    /// Ask the owner (on the Mac) to authorize a control grant for this device. Returns when the Mac
    /// accepts; throws .refused(403, …) if the owner declines.
    func requestGrant(macID: String) async throws {
        try await post("/v1/control/grant", body: Data(), macID: macID)
    }

    /// Send one gate-checked input. Refused (403) unless a grant is active; (409) during takeover.
    func sendInput(_ event: ReachControlEvent, macID: String) async throws {
        try await post("/v1/control/input", body: try ReachControlWire.encodeData(event), macID: macID)
    }

    /// End the control session (clears the grant on the Mac).
    func stop(macID: String) async throws {
        try await post("/v1/control/stop", body: Data(), macID: macID)
    }

    private func post(_ path: String, body: Data, macID: String) async throws {
        guard let creds = credentialsFor(macID), let root = await rootFor(macID) else {
            throw DeviceReachControlError.notPaired
        }
        let client = GatewayClient(root: root, credentials: creds)
        let resp = try await client.send("POST", path, body: body, timeout: 15)
        guard resp.status == 200 else {
            throw DeviceReachControlError.refused(resp.status, (resp.json?["error"] as? String) ?? "")
        }
    }
}
