import Foundation

// MARK: - Reach control responder (Mac side)
//
// Injects owner-authorized remote input on the Mac. A device sends a structured ReachControlEvent
// over the sealed channel; SealedChannelService decodes it, runs ComputerControlGate (input needs
// an active owner-authorized control grant; manual takeover short-circuits), and hands allowed
// events here. The real implementation posts CGEvents to the window server — hardware/accessibility-
// gated, in the native-build register. The default fails closed so nothing "succeeds" silently.

protocol ReachControlActuator: Sendable {
    /// Inject a gate-approved input on the Mac. Throws if the platform actuation is unavailable.
    func inject(_ event: ReachControlEvent) async throws
}

struct ReachActuationUnavailable: Error {}

/// Default actuator: CGEvent injection is hardware/accessibility-gated and not built in-process, so
/// it refuses rather than reporting a phantom success. Replaced by the native actuator on device.
struct UnavailableReachActuator: ReachControlActuator {
    func inject(_ event: ReachControlEvent) async throws { throw ReachActuationUnavailable() }
}
