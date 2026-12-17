#if DEBUG && targetEnvironment(simulator)
import Foundation
import Citadel
import NIOCore
import NIOSSH
import Crypto

// DEBUG + simulator-only END-TO-END functional self-test of the Terminus SSH transport, against a
// real loopback SSH server stood up IN-PROCESS (the simulator can bind/connect 127.0.0.1). No
// external host required — fixture-based simulated acceptance, clearly distinct from genuine
// hardware/endpoint acceptance.
//
// What it genuinely exercises, all real (not mocked):
//   • A real Citadel SSHServer on 127.0.0.1 with a generated ed25519 host key.
//   • NetRunnerTerminus.connect -> Vault broker -> NetRunnerSSHSecretOperator -> Citadel SSHClient:
//     a real TCP connect + SSH handshake.
//   • Host-key verification: the client's NetRunnerSSHHostKeyValidator checks the server's REAL
//     presented host key against KnownHostsStore. Pinned -> accepted; unknown (empty store) ->
//     connection refused, fail-closed (the negative case below).
//   • Public-key user auth: the client signs with the Vault-brokered ed25519 key; NIOSSH verifies
//     the signature; the server authorizes the matching identity by fingerprint.
//   • The private key flows only source -> broker -> operator -> Citadel; the caller gets only an
//     opaque session handle.
//
// Surfaced on the lock terminal as a "TERMINUS SSH" line under -NRTerminusLoopback YES.
enum NetRunnerTerminusLoopbackTest {
    struct Outcome { let ok: Bool; let summary: String }

    /// Server-side auth delegate: accept exactly the one test identity, matched by fingerprint.
    struct LoopbackAuthDelegate: NIOSSHServerUserAuthenticationDelegate {
        let expectedFingerprint: String
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .publicKey }
        func requestReceived(request: NIOSSHUserAuthenticationRequest,
                             responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            guard case .publicKey(let offered) = request.request,
                  NetRunnerSSHHostKeyValidator.fingerprint(of: offered.publicKey) == expectedFingerprint else {
                responsePromise.succeed(.failure)
                return
            }
            responsePromise.succeed(.success)
        }
    }

    /// Fixture secret source: hands the broker the OpenSSH private key for any ref.
    struct LoopbackKeySource: VaultSecretSource {
        let openSSHKey: Data
        func rawSecret(for ref: VaultCredentialRef) throws -> Data { openSSHKey }
    }

    static func run() async -> Outcome {
        // Identities: a user key (client auth) and a host key (server identity).
        let userCrypto = Curve25519.Signing.PrivateKey()
        let userOpenSSH = userCrypto.makeSSHRepresentation()
        let userFingerprint = NetRunnerSSHHostKeyValidator.fingerprint(of: NIOSSHPrivateKey(ed25519Key: userCrypto).publicKey)

        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let hostFingerprint = NetRunnerSSHHostKeyValidator.fingerprint(of: hostKey.publicKey)

        // Stand up the loopback server (SSHServer.channel is internal, so no ephemeral-port
        // readback — try a small fixed range and take the first that binds).
        let authDelegate = LoopbackAuthDelegate(expectedFingerprint: userFingerprint)
        var server: SSHServer?
        var port = 0
        for candidate in 52_200..<52_216 {
            do {
                server = try await SSHServer.host(host: "127.0.0.1", port: candidate,
                                                  hostKeys: [hostKey], authenticationDelegate: authDelegate)
                port = candidate
                break
            } catch { continue }
        }
        guard let server, port != 0 else { return Outcome(ok: false, summary: "FAIL server-bind") }
        defer { Task { try? await server.close() } }

        let source = LoopbackKeySource(openSSHKey: Data(userOpenSSH.utf8))
        let profile = SSHHostProfile(id: "loopback", alias: "loopback", hostname: "127.0.0.1",
                                     port: port, username: "tester",
                                     auth: .vaultKey(ref: "loopback-ref"), compartment: .personal)
        let authorization = VaultAuthorization(scopeCompartment: .personal, scopeKind: .sshPrivateKey,
                                               scopeRefID: nil, factor: .biometric, expiresAt: .distantFuture)

        // Positive: host key pinned -> real connect + handshake + publickey auth -> session handle.
        var pinned = KnownHostsStore()
        _ = pinned.pinFirstUse(host: "127.0.0.1", port: port, fingerprint: hostFingerprint)
        let handle: String
        do {
            handle = try await connectOffThread(profile: profile, source: source,
                                                authorization: authorization, knownHosts: pinned)
        } catch {
            return Outcome(ok: false, summary: "FAIL connect")
        }
        guard NetRunnerSSHSessionRegistry.shared.client(for: handle) != nil else {
            return Outcome(ok: false, summary: "FAIL no-session")
        }
        await NetRunnerSSHSessionRegistry.shared.close(handle)

        // Negative: unknown host (empty store), fail-closed -> connect MUST be refused.
        do {
            let h = try await connectOffThread(profile: profile, source: source,
                                               authorization: authorization, knownHosts: KnownHostsStore())
            await NetRunnerSSHSessionRegistry.shared.close(h)
            return Outcome(ok: false, summary: "FAIL unknown-connected")
        } catch {
            // expected: host-key verification refused the unknown server
        }

        return Outcome(ok: true, summary: "LOOPBACK PASS")
    }

    /// NetRunnerTerminus.connect blocks on the handshake; run it off the cooperative pool.
    private static func connectOffThread(profile: SSHHostProfile,
                                         source: VaultSecretSource,
                                         authorization: VaultAuthorization,
                                         knownHosts: KnownHostsStore) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    let handle = try NetRunnerTerminus.connect(profile: profile, source: source,
                                                               authorization: authorization,
                                                               knownHosts: knownHosts, firstUse: .reject)
                    continuation.resume(returning: handle)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
#endif
