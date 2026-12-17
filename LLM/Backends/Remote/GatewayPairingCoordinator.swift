import Foundation

// MARK: - Device-side pairing coordinator (pillar 5 · step 2)
//
// Docs/NETRUNNER_TRANSPORT_INTEGRATION.md step 2: drive the HPKE pairing handshake and persist
// the result. Thin, additive glue over the already-complete GatewayPairing (begin/finish) and
// GatewayCredentialVault — it changes no existing inference path.
//
// Flow: begin() returns an in-flight pairing whose `.code` the UI shows; the owner compares it
// with the code on the Mac and approves there; complete() blocks until that approval, verifies a
// sealed round-trip end to end (GatewayPairing.finish calls hello()), then stores the credentials.
//
// The 6-digit comparison code is the man-in-the-middle defense (GATEWAY_CHANNEL.md): a machine in
// the middle would have to fix its keys before seeing the values that decide the code. Physical
// device <-> Mac pairing (owner tapping approve) remains outstanding for acceptance per the spec.

enum GatewayPairingError: Error, LocalizedError {
    case badEndpoint

    var errorDescription: String? {
        switch self {
        case .badEndpoint: return "That Mac address is not a valid gateway endpoint."
        }
    }
}

enum GatewayPairingCoordinator {
    /// Start pairing with the gateway at `root`. The returned pairing carries `.code` (show it so
    /// the owner can compare) and `.macID`. Call `complete` once the owner approves on the Mac.
    static func begin(root: URL, deviceName: String) async throws -> GatewayPairing {
        try await GatewayPairing.begin(root: root, deviceName: deviceName)
    }

    /// Convenience when the endpoint is a string (e.g. from settings).
    static func begin(endpoint: String, deviceName: String) async throws -> GatewayPairing {
        guard let root = URL(string: endpoint), root.scheme != nil, root.host != nil else {
            throw GatewayPairingError.badEndpoint
        }
        return try await begin(root: root, deviceName: deviceName)
    }

    /// Wait for owner approval on the Mac, verify the sealed round-trip, and persist credentials.
    /// Returns the stored credentials (also saved in GatewayCredentialVault).
    @discardableResult
    static func complete(_ pairing: GatewayPairing) async throws -> GatewayCredentials {
        let credentials = try await pairing.finish()
        _ = GatewayCredentialVault.save(credentials)
        return credentials
    }

    /// Forget a paired Mac on this device (best effort): tells the Mac to revoke, then clears local
    /// credentials. The local clear happens regardless so the device never keeps a dead credential.
    static func unpair(macID: String, root: URL) async {
        if let credentials = GatewayCredentialVault.load(macID: macID) {
            await GatewayClient(root: root, credentials: credentials).unpair()
        }
        GatewayCredentialVault.delete(macID: macID)
    }
}
