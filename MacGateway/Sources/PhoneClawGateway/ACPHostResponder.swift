import Foundation

// MARK: - ACP host seam (Mac side)
//
// Lets the phone run an Agent Client Protocol turn on the Mac over the sealed channel: the gateway
// drives ACPClient against the owner's locally-installed, ALREADY-authenticated agent CLI. The real
// channel spawns `claude --acp` (or codex/gemini) and pipes stdio — native-build register, and a
// live agent install is required for functional acceptance, which remains outstanding. The default
// is absent (nil), so the route fails closed with 503 rather than pretending an agent exists.
//
// Security: NetRunner reuses the owner's own agent auth; the descriptor carries no credential
// surface, so nothing here can intermediate subscription credentials. A single sealed request has
// no back-channel to authorize a consequential tool mid-turn, so the client denies consequential
// tools (fail closed); only non-consequential tools are auto-allowed by the gate.

/// A host that can open a fresh byte channel to the local agent for one turn.
protocol ACPAgentHost: Sendable {
    var descriptor: ACPAgentDescriptor { get }
    func openChannel() throws -> ACPByteTransport
}

struct ACPAgentUnavailable: Error {}
