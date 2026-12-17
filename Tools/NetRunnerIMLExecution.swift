import Foundation

// IML governed execution adapter.
//
// Bridges a REVIEWED IML action (the decoded binding/operation/effect the renderer shows the owner)
// to NetRunner's authoritative execution runtime, ARC. It never executes anything itself and never
// invents an execution path: ARC (ArcBridge) advertises only read-only observation capabilities,
// so this adapter delegates exactly those and FAIL-CLOSES on everything else —
//
//   • a non-ARC binding            -> .notGoverned   (nothing to delegate to)
//   • a write / effectful action   -> .writeNotDelegable (ARC exposes no write capability)
//   • an unadvertised ARC capability -> .notGoverned
//   • no explicit owner confirmation -> .notConfirmed (governed: the owner authorizes the exact call)
//   • ARC disabled / isolated / unreachable -> .arcUnavailable (never a fabricated success)
//
// The actual observation is performed by ArcBridge, which independently enforces network policy,
// its own authorization, and records a receipt. Reaching a live ARC gateway is endpoint acceptance.

struct NetRunnerIMLActionCall: Equatable {
    let binding: String     // e.g. "arc"
    let operation: String   // e.g. "system.status"
    let effect: String      // "read" | "observe" | "write" | …
}

enum NetRunnerIMLExecutionError: Error, Equatable {
    case notGoverned          // binding/operation is not an advertised ARC capability
    case writeNotDelegable    // ARC advertises only read-only observations
    case notConfirmed         // the owner did not explicitly confirm this exact call
    case arcUnavailable       // ARC disabled, isolated, unconfigured or unreachable
}

enum NetRunnerIMLExecutionAdapter {
    /// Decide, with no side effects, whether an action may be delegated to ARC and to which
    /// capability. Pure governance — safe to call for a preview.
    static func plan(_ call: NetRunnerIMLActionCall) -> Result<String, NetRunnerIMLExecutionError> {
        guard call.binding == "arc" else { return .failure(.notGoverned) }
        guard call.effect == "read" || call.effect == "observe" else { return .failure(.writeNotDelegable) }
        guard ArcBridge.observations.contains(where: { $0.0 == call.operation }) else {
            return .failure(.notGoverned)
        }
        return .success(call.operation)
    }

    /// Delegate a confirmed, governed action to ARC. Returns ARC's own receipt-bearing result, or a
    /// fail-closed error. Never performs the operation locally.
    static func execute(_ call: NetRunnerIMLActionCall, confirmed: Bool) async -> Result<String, NetRunnerIMLExecutionError> {
        guard confirmed else { return .failure(.notConfirmed) }
        switch plan(call) {
        case .failure(let error):
            return .failure(error)
        case .success(let capability):
            do {
                let receipt = try await ArcBridge.observe(capability)
                return .success(receipt)
            } catch {
                // ARC disabled / isolated / unreachable / rejected — fail-closed, no fabrication.
                return .failure(.arcUnavailable)
            }
        }
    }

    static func describe(_ error: NetRunnerIMLExecutionError) -> String {
        switch error {
        case .notGoverned: return "Not delegable: this action is not an advertised ARC capability."
        case .writeNotDelegable: return "ARC advertises only read-only observations; this write cannot be delegated."
        case .notConfirmed: return "Confirm the exact call before it is delegated to ARC."
        case .arcUnavailable: return "ARC is disabled, isolated or unreachable. Enable and configure ARC to delegate."
        }
    }
}
