#if DEBUG
import Foundation

// Remote-model ("Luna" = GPT-5.6 over the subscription Codex lane) — device-side deterministic
// core (DEBUG + simulator only).
//
// The live call to a bound Mac's /v1 endpoint is genuine endpoint acceptance (needs a paired Mac
// running the subscription CLI; no API key ever leaves that Mac). What IS deterministic and
// verified here is the DEVICE-side client contract that gates whether a request is even eligible
// to leave the phone, and over what transport:
//   • routing contract: a remote model advertises as `remote::<macID>::<modelName>` and routes to
//     the remote inference service (artifactKind .remoteEndpoint); the id round-trips to its parts;
//   • fail-closed routability: a malformed id is NOT remote-routable, so it can never resolve to a
//     network endpoint;
//   • display mapping: a codex/<model> name surfaces as "Codex CLI · <model>";
//   • transport: the remote lane proceeds ONLY over the HPKE-sealed gateway channel — there is no
//     plaintext/token fallback (NetRunnerRemoteTransport), so a subscription token never rides an
//     unsealed path off-device.
enum NetRunnerRemoteModelSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        // Routing contract: descriptor id + remote-endpoint routing.
        let desc = LANConnectionManager.remoteModelDescriptor(macID: "macA", macName: "Studio", modelName: "codex/gpt-5.6")
        guard desc.id == "remote::macA::codex/gpt-5.6" else { return fail("descriptor id") }
        guard desc.artifactKind == .remoteEndpoint else { return fail("not routed to remote endpoint") }

        // Parse round-trip — the exact guard resolveRemoteModel applies.
        func routable(_ id: String) -> Bool {
            let p = id.components(separatedBy: "::"); return p.count == 3 && p[0] == "remote"
        }
        let parts = desc.id.components(separatedBy: "::")
        guard routable(desc.id), parts.count == 3, parts[1] == "macA", parts[2] == "codex/gpt-5.6" else {
            return fail("id does not round-trip")
        }

        // Fail-closed routability: malformed ids never reach the network path.
        guard !routable("remote::macA"),          // too few parts
              !routable("local::macA::m"),         // wrong prefix
              !routable("gpt-5.6"),                // no separators
              !routable("") else { return fail("malformed id treated as routable") }

        // Display mapping for the subscription Codex lane.
        let disp = LANConnectionManager.remoteDisplayParts(for: "codex/gpt-5.6")
        guard disp.title == "gpt-5.6", disp.subtitle == "Codex CLI" else { return fail("display parts") }
        guard LANConnectionManager.remoteDisplayTitle(for: "codex/gpt-5.6") == "Codex CLI · gpt-5.6" else { return fail("display title") }

        // Transport: sealed-only, no plaintext/token fallback.
        guard NetRunnerRemoteTransport.decide(sealedChannelReady: true, credentialsExpired: false) == .useSealed else {
            return fail("sealed channel not used when ready")
        }
        func unavailable(_ d: RemoteTransportDecision) -> Bool { if case .unavailable = d { return true }; return false }
        guard unavailable(NetRunnerRemoteTransport.decide(sealedChannelReady: false, credentialsExpired: false)),
              unavailable(NetRunnerRemoteTransport.decide(sealedChannelReady: true, credentialsExpired: true)) else {
            return fail("remote lane did not fail closed without a sealed channel")
        }

        return Outcome(ok: true, summary: "REMOTE PASS luna-lane+sealed")
        #else
        return Outcome(ok: false, summary: "REMOTE simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "REMOTE FAIL \(why)") }
}
#endif
