import Foundation

// MARK: - Device-side sealed-channel credential store (pillar 5 · step 1)
//
// Docs/NETRUNNER_TRANSPORT_INTEGRATION.md step 1: persist GatewayCredentials per Mac. The whole
// credential — including the device key-agreement PRIVATE key — is held by the NetRunner Key
// Service (Secure Enclave-sealed where available), accessible only after first unlock on this
// device, never synced. A separate UserDefaults index tracks which Macs are paired (ids only,
// not secret) so the UI can list/select paired Macs without probing the Keychain per entry.
//
// Compile-verified in the app target. End-to-end pairing persistence is exercised on device
// (Keychain-backed) and remains outstanding for physical acceptance per the spec.

enum GatewayCredentialVault {
    private static let service = "ai.phoneclaw.device.gatewayCredentials"
    private static let indexKey = "PhoneClaw.device.pairedMacs"

    private static func slot(_ macID: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: service, account: macID, access: .afterFirstUnlock)
    }

    /// Persist the credential for its Mac, replacing any previous one. Returns false if the Key
    /// Service refused to store it (the caller keeps the in-memory credential either way).
    @discardableResult
    static func save(_ credentials: GatewayCredentials) -> Bool {
        let stored = (try? NetRunnerKeyService.shared.store(credentials.encoded(),
                                                            in: slot(credentials.macID),
                                                            actor: "gateway.device")) != nil
        if stored { addToIndex(credentials.macID) }
        return stored
    }

    /// Load and decode the credential for a Mac, or nil if none / not a channel-v1 credential.
    static func load(macID: String) -> GatewayCredentials? {
        guard let encoded = (try? NetRunnerKeyService.shared.revealString(slot(macID), actor: "gateway.device")) ?? nil else {
            return nil
        }
        return GatewayCredentials(encoded: encoded)
    }

    /// Forget a Mac (e.g. after unpair or a rejected re-pair). Best effort.
    @discardableResult
    static func delete(macID: String) -> Bool {
        let forgot = (try? NetRunnerKeyService.shared.forget(slot(macID), actor: "gateway.device")) != nil
        removeFromIndex(macID)
        return forgot
    }

    /// The Macs this device is paired with (ids only).
    static func pairedMacIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: indexKey) ?? []
    }

    private static func addToIndex(_ macID: String) {
        var ids = pairedMacIDs()
        guard !ids.contains(macID) else { return }
        ids.append(macID)
        UserDefaults.standard.set(ids, forKey: indexKey)
    }

    private static func removeFromIndex(_ macID: String) {
        UserDefaults.standard.set(pairedMacIDs().filter { $0 != macID }, forKey: indexKey)
    }
}
