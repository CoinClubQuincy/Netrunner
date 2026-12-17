import Foundation
import CryptoKit

// MARK: - Mac-side unlock responder (pillar · biometric Mac unlock, server half)
//
// The Mac companion half of NetRunnerMacUnlock. The device enrolls once (POST /v1/unlock/enroll,
// sealed) by sending the encrypted-password blob it produced locally; the Mac keeps it. On unlock
// (POST /v1/unlock, sealed) the device sends a short-lived, host-bound MacUnlockAuthorization; the
// Mac resolves it with NetRunnerMacUnlock.resolve, keyed by the per-request channel unlock key
// (GatewayChannel nr-unlock/1), and hands the recovered password to the lock-screen actuator.
//
// Fail-closed. The recovered password is handed only to the actuator and never logged, echoed, or
// returned to the caller. The actual lock-screen typing (macOS login-window / Screen Sharing glue)
// is hardware-interactive and NOT built in-process: the default actuator fails closed, and physical
// unlock acceptance remains outstanding per Docs/NETRUNNER_TRANSPORT_INTEGRATION.md.

/// Per-device store of the enrolled, AES-GCM-encrypted Mac-password blob. The blob is useless
/// without a biometric-released phone key, but it is still sensitive, so the default never uses
/// UserDefaults — it goes to the NetRunner Key Service (Secure Enclave-sealed where available).
protocol UnlockBlobStore: Sendable {
    func blob(deviceID: String) -> Data?
    func store(blob: Data, deviceID: String)
    func remove(deviceID: String)
}

/// Hands the recovered password to the Mac's own lock-screen entry. The real implementation types
/// at the login window; it is hardware/macOS glue recorded in the native-build register.
protocol MacUnlockActuator: Sendable {
    func enterPassword(_ password: Data) async throws
}

struct MacUnlockActuationUnavailable: Error {}

/// Default actuator: the lock-screen typing path is hardware-gated and not built in-process, so it
/// refuses rather than silently reporting success. Replaced by the native actuator on device.
struct UnavailableUnlockActuator: MacUnlockActuator {
    func enterPassword(_ password: Data) async throws { throw MacUnlockActuationUnavailable() }
}

/// Key Service-backed blob store (Secure Enclave-sealed where available).
final class KeychainUnlockBlobStore: UnlockBlobStore, @unchecked Sendable {
    private let macID: String
    private static let service = "ai.phoneclaw.gateway.unlockBlob"
    init(macID: String) { self.macID = macID }

    private func slot(_ deviceID: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: Self.service, account: "\(macID)|\(deviceID)", access: .afterFirstUnlock)
    }
    func blob(deviceID: String) -> Data? {
        (try? NetRunnerKeyService.shared.reveal(slot(deviceID), actor: "gateway.unlock")) ?? nil
    }
    func store(blob: Data, deviceID: String) {
        _ = try? NetRunnerKeyService.shared.store(blob, in: slot(deviceID), actor: "gateway.unlock")
    }
    func remove(deviceID: String) {
        try? NetRunnerKeyService.shared.forget(slot(deviceID), actor: "gateway.unlock")
    }
}
// MacUnlockWire (the on-wire JSON codec) now lives in the shared, symlinked MacUnlockWire.swift so
// the device and Mac halves share one definition.
