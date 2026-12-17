#if DEBUG && targetEnvironment(simulator)
import Foundation
import Citadel
import NIOCore
import NIOSSH
import Crypto

// DEBUG + simulator-only END-TO-END proof that live Terminus Connect works through the PRODUCTION
// credential bridge (NetRunnerVaultCustody), not a fixture source. Against a real in-process
// loopback SSH server (the simulator can bind/connect 127.0.0.1); no external host required —
// simulated acceptance, clearly distinct from genuine endpoint acceptance.
//
// What it genuinely exercises, all real:
//   • The SSH private key is sealed into a NetRunnerKeyService-rooted NetRunnerVaultStore (the same
//     path inc47 proved) and enrolled under a host profile's vault ref.
//   • NetRunnerVaultCustody.connect opens the SE-rooted store, mints a scoped biometric-factor
//     authorization, and drives NetRunnerTerminus.connect -> broker -> operator -> Citadel: a real
//     TCP connect + SSH handshake + public-key auth with the Vault-brokered key.
//   • Host-key verification is fail-closed: pinned host -> session handle; unknown host -> refused.
//
// Surfaced on the lock terminal under -NRVaultConnectSelfTest YES.
enum NetRunnerTerminusVaultConnectSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    private struct AuthDelegate: NIOSSHServerUserAuthenticationDelegate {
        let expectedFingerprint: String
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .publicKey }
        func requestReceived(request: NIOSSHUserAuthenticationRequest,
                             responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            guard case .publicKey(let offered) = request.request,
                  NetRunnerSSHHostKeyValidator.fingerprint(of: offered.publicKey) == expectedFingerprint else {
                responsePromise.succeed(.failure); return
            }
            responsePromise.succeed(.success)
        }
    }

    static func run() async -> Outcome {
        let userCrypto = Curve25519.Signing.PrivateKey()
        let userOpenSSH = userCrypto.makeSSHRepresentation()
        let userFingerprint = NetRunnerSSHHostKeyValidator.fingerprint(of: NIOSSHPrivateKey(ed25519Key: userCrypto).publicKey)
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let hostFingerprint = NetRunnerSSHHostKeyValidator.fingerprint(of: hostKey.publicKey)

        var server: SSHServer?
        var port = 0
        for candidate in 52_240..<52_256 {
            do {
                server = try await SSHServer.host(host: "127.0.0.1", port: candidate,
                                                  hostKeys: [hostKey],
                                                  authenticationDelegate: AuthDelegate(expectedFingerprint: userFingerprint))
                port = candidate; break
            } catch { continue }
        }
        guard let server, port != 0 else { return Outcome(ok: false, summary: "VAULTCONNECT FAIL server-bind") }

        // Disposable production-shaped custody: real Key Service + real sealed store.
        let tag = String(UUID().uuidString.prefix(8))
        let slot = NetRunnerKeySlot(service: "com.coinclubquincy.netrunner.vaulttest",
                                    account: "root-\(tag)", access: .whenUnlocked)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vaultconnect-\(tag).vault")
        let custody = NetRunnerVaultCustody(keyService: .shared, storeURL: url, rootSlot: slot)
        defer {
            Task { try? await server.close() }
            try? NetRunnerKeyService.shared.forget(slot, actor: "vaulttest")
            try? FileManager.default.removeItem(at: url)
        }

        let ref = VaultCredentialRef(id: "loopback-\(tag)", compartment: .personal,
                                     kind: .sshPrivateKey, label: "loopback")
        let profile = SSHHostProfile(id: "lb-\(tag)", alias: "loopback", hostname: "127.0.0.1",
                                     port: port, username: "tester",
                                     auth: .vaultKey(ref: ref.id), compartment: .personal)

        do {
            // Enrol the key through the production bridge.
            try custody.importSSHKey(Data(userOpenSSH.utf8), ref: ref, reason: "self-test")

            // Positive: pin the host, then connect THROUGH the production custody path.
            var pinned = KnownHostsStore()
            _ = pinned.pinFirstUse(host: "127.0.0.1", port: port, fingerprint: hostFingerprint)
            let handle = try await offThread {
                try custody.connect(profile: profile, knownHosts: pinned, firstUse: .reject, reason: "self-test")
            }
            guard NetRunnerSSHSessionRegistry.shared.client(for: handle) != nil else {
                return Outcome(ok: false, summary: "VAULTCONNECT FAIL no-session")
            }
            await NetRunnerSSHSessionRegistry.shared.close(handle)
        } catch {
            return Outcome(ok: false, summary: "VAULTCONNECT FAIL connect \(error)")
        }

        // Negative: unknown host (empty store) through the same path -> fail-closed refuse.
        do {
            let h = try await offThread {
                try custody.connect(profile: profile, knownHosts: KnownHostsStore(), firstUse: .reject, reason: "self-test")
            }
            await NetRunnerSSHSessionRegistry.shared.close(h)
            return Outcome(ok: false, summary: "VAULTCONNECT FAIL unknown-connected")
        } catch {
            // expected
        }

        return Outcome(ok: true, summary: "VAULTCONNECT PASS")
    }

    private static func offThread(_ body: @escaping () throws -> String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do { continuation.resume(returning: try body()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}
#endif
