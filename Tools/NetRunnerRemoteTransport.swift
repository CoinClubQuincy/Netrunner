import Foundation
import CryptoKit

// NetRunner secure-transport integration — device-side policy + media channel (pure logic).
//
// This is the verifiable core of pillar 5. The actual two-sided call-site migration (device
// NetRunnerAgentSessions / RemoteInferenceService adopting GatewayClient, and the Mac companion
// MacGateway serving sealed envelopes + pairing) is app-target, security-critical on both ends,
// and specified in Docs/NETRUNNER_TRANSPORT_INTEGRATION.md + the native-build register — it is
// NOT verifiable in this environment and must not be claimed verified from these tests.
//
// What IS verified here:
//   * NetRunnerRemoteTransport: a fail-closed selector. The result type cannot even express an
//     unsealed/token fallback, so "no insecure fallback, no duplicate transport" is structural,
//     not a convention. If the sealed channel is unavailable, the remote op does not proceed.
//   * NetRunnerMediaChannel: the Sill/Skydive screen channel key. A session key is HKDF-expanded
//     with a distinct "nr-screen/1" label into a media key (domain-separated from the gateway's
//     "nr-response/1" reply key), then frames ride the SAME validated GatewayChannel framing.
//
// Compiled and unit-tested on its own by Scripts/netrunner_preflight.py with GatewayChannel.swift.

public enum RemoteTransportDecision: Equatable, Sendable {
    /// The only way to proceed: the HPKE-sealed gateway channel.
    case useSealed
    /// Refuse to proceed. There is deliberately no "use token / use plaintext" case.
    case unavailable(reason: String)
}

public enum NetRunnerRemoteTransport {
    public static func decide(sealedChannelReady: Bool, credentialsExpired: Bool) -> RemoteTransportDecision {
        if credentialsExpired {
            return .unavailable(reason: "gateway credentials expired; re-pair before any remote operation")
        }
        if !sealedChannelReady {
            return .unavailable(reason: "no sealed gateway channel; refusing insecure fallback")
        }
        return .useSealed
    }
}

enum NetRunnerMediaChannel {
    static let screenContext = "nr-screen/1"

    /// Domain-separated media key bound to the session (distinct from the gateway reply key).
    static func mediaKey(sessionKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: sessionKey,
                               info: Data(screenContext.utf8), outputByteCount: 32)
    }

    static func makeSealer(sessionKey: SymmetricKey) -> GatewayChannel.FrameSealer {
        GatewayChannel.FrameSealer(key: mediaKey(sessionKey: sessionKey))
    }

    static func makeOpener(sessionKey: SymmetricKey) -> GatewayChannel.FrameOpener {
        GatewayChannel.FrameOpener(key: mediaKey(sessionKey: sessionKey))
    }
}
