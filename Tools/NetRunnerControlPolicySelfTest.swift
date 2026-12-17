#if DEBUG
import Foundation

// Reach (remote control + transport) and automated CLI-execution policy — functional self-test
// (DEBUG + simulator only). Proves the governed-decision cores that keep remote control and
// Stella-run SSH commands fail-closed:
//   • ComputerControlGate: observe free; input needs an active grant; high-risk always needs
//     per-action authorization; owner manual-takeover refuses everything.
//   • ControlSession: owner takeover is immediate/absolute; AI may act only while observing/acting.
//   • ScreenStreamParameters.clamped: clamps down to caps, never upscales.
//   • NetRunnerRemoteTransport: fail-closed sealed-only selector (no insecure fallback).
//   • SSHCommandPolicy: read-only only when safe + allowlisted; everything else consequential.
enum NetRunnerControlPolicySelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        // --- ComputerControlGate ---
        let G = ComputerControlGate.self
        guard G.decide(.screenshot, hasActingGrant: false, manualTakeover: false) == .allow,
              G.decide(.click, hasActingGrant: true, manualTakeover: false) == .allow,
              isRequireAuth(G.decide(.click, hasActingGrant: false, manualTakeover: false)),
              isRequireAuth(G.decide(.emptyTrash, hasActingGrant: true, manualTakeover: false)),
              G.decide(.screenshot, hasActingGrant: true, manualTakeover: true) == .refusedManualTakeover,
              G.decide(.click, hasActingGrant: true, manualTakeover: true) == .refusedManualTakeover else {
            return fail("control gate")
        }

        // --- ControlSession state machine ---
        var s = ControlSession()
        guard !s.aiActionsAllowed else { return fail("idle should not allow AI") }
        do {
            try s.apply(.beginObserve); guard s.state == .observing, s.aiActionsAllowed else { return fail("observe") }
            try s.apply(.aiAct); guard s.state == .aiActing, s.aiActionsAllowed else { return fail("aiAct") }
            try s.apply(.ownerTakeover); guard s.state == .manualTakeover, !s.aiActionsAllowed else { return fail("takeover not absolute") }
            try s.apply(.ownerRelease); guard s.state == .observing else { return fail("release") }
            try s.apply(.stop); guard s.state == .idle else { return fail("stop") }
        } catch { return fail("valid transition threw \(error)") }
        // Invalid transition fails closed.
        var s2 = ControlSession()
        guard transitionThrew(&s2, .aiAct) else { return fail("invalid transition accepted") }

        // --- Stream clamp ---
        let caps = ScreenStreamParameters.Caps(maxFps: 60, maxBitrateKbps: 8_000, maxDimension: 1680)
        let clamped = ScreenStreamParameters(fps: 120, bitrateKbps: 12_000, maxDimension: 3840).clamped(to: caps)
        guard clamped.fps == 60, clamped.bitrateKbps == 8_000, clamped.maxDimension == 1680 else { return fail("clamp down") }
        let under = ScreenStreamParameters(fps: 24, bitrateKbps: 2_000, maxDimension: 1280).clamped(to: caps)
        guard under.fps == 24, under.bitrateKbps == 2_000, under.maxDimension == 1280 else { return fail("clamp must not upscale") }

        // --- Remote transport (sealed-only, fail-closed) ---
        let T = NetRunnerRemoteTransport.self
        guard T.decide(sealedChannelReady: true, credentialsExpired: false) == .useSealed,
              isUnavailable(T.decide(sealedChannelReady: false, credentialsExpired: false)),
              isUnavailable(T.decide(sealedChannelReady: true, credentialsExpired: true)),
              isUnavailable(T.decide(sealedChannelReady: false, credentialsExpired: true)) else {
            return fail("remote transport")
        }

        // --- SSH command policy ---
        func req(_ c: String) -> SSHCommandRequest { SSHCommandRequest(hostID: "h1", command: c, requester: "stella") }
        let P = SSHCommandPolicy.self
        guard P.classify("ls -la") == .readOnly,
              P.classify("cat /etc/hosts") == .readOnly,
              P.classify("git status") == .readOnly,          // two-token allowlist
              P.classify("git") == .consequential,            // bare git is consequential
              P.classify("ls; rm x") == .consequential,       // shell chaining
              P.classify("cat a > b") == .consequential,       // redirection
              P.classify("ls -o out") == .consequential,       // mutating flag on allowlisted head
              P.classify("sudo ls") == .consequential,         // always-consequential head
              P.classify("rm -rf /") == .consequential,
              P.classify("") == .consequential else {          // empty fails closed
            return fail("ssh classify")
        }
        guard P.decide(req("ls -la"), hasReadOnlyGrant: true) == .allowReadOnly,
              isSSHRequireAuth(P.decide(req("ls -la"), hasReadOnlyGrant: false)),
              isSSHRequireAuth(P.decide(req("rm -rf /"), hasReadOnlyGrant: true)) else {   // grant never covers consequential
            return fail("ssh decide")
        }

        return Outcome(ok: true, summary: "CONTROL PASS reach+cli")
        #else
        return Outcome(ok: false, summary: "CONTROL simulator only")
        #endif
    }

    private static func isRequireAuth(_ d: ComputerControlDecision) -> Bool {
        if case .requireAuthorization = d { return true }; return false
    }
    private static func isUnavailable(_ d: RemoteTransportDecision) -> Bool {
        if case .unavailable = d { return true }; return false
    }
    private static func isSSHRequireAuth(_ d: SSHCommandDecision) -> Bool {
        if case .requireAuthorization = d { return true }; return false
    }
    private static func transitionThrew(_ s: inout ControlSession, _ e: ControlSessionEvent) -> Bool {
        do { try s.apply(e); return false } catch { return true }
    }
    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "CONTROL FAIL \(why)") }
}
#endif
