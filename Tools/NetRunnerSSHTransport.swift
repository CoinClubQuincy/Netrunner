import Foundation
import Citadel
import NIOCore
import Crypto

// NetRunner Terminus pillar — live SSH transport (Citadel over the verified, pinned
// Wellz26/swift-nio-ssh fork that carries Apple's CVE-2026-43798 fix; see
// Docs/NETRUNNER_TERMINUS.md).
//
// Security model:
//   • The private key NEVER reaches the terminal/UI layer. It exists transiently only inside
//     the Vault broker's operator (NetRunnerSSHSecretOperator.execute), is handed straight to
//     Citadel for the SSH user-auth signature, and the broker wipes the raw bytes on return.
//     The caller receives only an opaque session handle (VaultBrokerResult.Output.sessionHandle).
//   • Host-key verification is fail-closed via NetRunnerSSHHostKeyValidator + KnownHostsStore.
//   • Opening channels (shell/exec) is done later by the terminal layer using the handle, which
//     resolves to a live SSHClient in the registry — not to any credential material.

/// Thread-safe registry mapping an opaque handle to a live, authenticated SSHClient.
public final class NetRunnerSSHSessionRegistry: @unchecked Sendable {
    public static let shared = NetRunnerSSHSessionRegistry()

    private let lock = NSLock()
    private var sessions: [String: SSHClient] = [:]

    public init() {}

    /// Registers a connected client and returns a fresh opaque handle.
    public func register(_ client: SSHClient) -> String {
        let handle = UUID().uuidString
        lock.lock(); sessions[handle] = client; lock.unlock()
        return handle
    }

    public func client(for handle: String) -> SSHClient? {
        lock.lock(); defer { lock.unlock() }
        return sessions[handle]
    }

    @discardableResult
    public func remove(_ handle: String) -> SSHClient? {
        lock.lock(); defer { lock.unlock() }
        return sessions.removeValue(forKey: handle)
    }

    /// Closes and forgets a session.
    public func close(_ handle: String) async {
        if let client = remove(handle) { try? await client.close() }
    }

    public var openHandleCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sessions.count
    }
}

/// The Vault broker's secret operator for SSH. Bound to one host profile so it knows where to
/// connect and how to verify the host key. The raw key flows in only here and never out.
public struct NetRunnerSSHSecretOperator: VaultSecretOperator {
    private let profile: SSHHostProfile
    private let knownHosts: KnownHostsStore
    private let firstUse: NetRunnerSSHHostKeyValidator.FirstUsePolicy
    private let registry: NetRunnerSSHSessionRegistry
    private let connectTimeout: TimeInterval

    public init(profile: SSHHostProfile,
                knownHosts: KnownHostsStore,
                firstUse: NetRunnerSSHHostKeyValidator.FirstUsePolicy = .reject,
                registry: NetRunnerSSHSessionRegistry = .shared,
                connectTimeout: TimeInterval = 30) {
        self.profile = profile
        self.knownHosts = knownHosts
        self.firstUse = firstUse
        self.registry = registry
        self.connectTimeout = connectTimeout
    }

    public func execute(_ operation: VaultOperation, rawSecret: Data, ref: VaultCredentialRef) throws -> VaultBrokerResult.Output {
        guard case .sshAuthenticate = operation else { throw NetRunnerSSHError.unsupportedOperation }
        let validator = NetRunnerSSHHostKeyValidator(host: profile.hostname,
                                                     port: profile.port,
                                                     knownHosts: knownHosts,
                                                     firstUse: firstUse)
        let client = try Self.blockingConnect(host: profile.hostname,
                                              port: profile.port,
                                              username: profile.username,
                                              rawKey: rawSecret,
                                              validator: validator,
                                              timeout: connectTimeout)
        let handle = registry.register(client)
        return .sessionHandle(handle)
    }

    /// Builds a Citadel auth method from OpenSSH private-key bytes (ed25519, else RSA).
    static func authenticationMethod(username: String, rawKey: Data) throws -> SSHAuthenticationMethod {
        if let ed = try? Curve25519.Signing.PrivateKey(sshEd25519: rawKey) {
            return .ed25519(username: username, privateKey: ed)
        }
        if let rsa = try? Insecure.RSA.PrivateKey(sshRsa: rawKey) {
            return .rsa(username: username, privateKey: rsa)
        }
        throw NetRunnerSSHError.keyParseFailed
    }

    /// Bridges Citadel's async connect into the broker's synchronous operator. The key bytes and
    /// plain values crossing into the task are all Sendable; the auth method (non-Sendable) is
    /// built inside the task so nothing unsafe is captured.
    static func blockingConnect(host: String,
                                port: Int,
                                username: String,
                                rawKey: Data,
                                validator: NetRunnerSSHHostKeyValidator,
                                timeout: TimeInterval) throws -> SSHClient {
        let semaphore = DispatchSemaphore(value: 0)
        let box = SSHConnectBox()
        Task.detached {
            do {
                let auth = try authenticationMethod(username: username, rawKey: rawKey)
                let client = try await SSHClient.connect(
                    host: host,
                    port: port,
                    authenticationMethod: auth,
                    hostKeyValidator: .custom(validator),
                    reconnect: .never
                )
                box.set(.success(client))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            throw NetRunnerSSHError.connectTimeout
        }
        return try box.get()
    }
}

/// Internal result holder for the async→sync connect bridge.
final class SSHConnectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<SSHClient, Error>?
    func set(_ r: Result<SSHClient, Error>) { lock.lock(); result = r; lock.unlock() }
    func get() throws -> SSHClient {
        lock.lock(); defer { lock.unlock() }
        switch result {
        case .success(let c): return c
        case .failure(let e): throw e
        case nil: throw NetRunnerSSHError.connectTimeout
        }
    }
}

/// High-level Terminus entry point: connect an SSH host profile using Vault-brokered credentials
/// and fail-closed host-key verification, returning an opaque session handle. Must be called off
/// the main thread (it blocks on the SSH handshake). The private key flows only
/// source -> broker -> operator -> Citadel and is never returned.
public enum NetRunnerTerminus {
    public static func connect(profile: SSHHostProfile,
                               source: VaultSecretSource,
                               authorization: VaultAuthorization,
                               knownHosts: KnownHostsStore,
                               firstUse: NetRunnerSSHHostKeyValidator.FirstUsePolicy = .reject,
                               registry: NetRunnerSSHSessionRegistry = .shared,
                               clock: @escaping () -> Date = Date.init) throws -> String {
        guard case .vaultKey(let refID) = profile.auth else { throw NetRunnerSSHError.missingVaultRef }
        let ref = VaultCredentialRef(id: refID,
                                     compartment: profile.compartment,
                                     kind: .sshPrivateKey,
                                     label: profile.alias)
        let sshOperator = NetRunnerSSHSecretOperator(profile: profile,
                                                     knownHosts: knownHosts,
                                                     firstUse: firstUse,
                                                     registry: registry)
        let broker = NetRunnerVaultBroker(source: source, secretOperator: sshOperator, clock: clock)
        let request = VaultOperationRequest(requester: "terminus",
                                            ref: ref,
                                            operation: .sshAuthenticate(host: profile.hostname),
                                            requestedCompartment: profile.compartment)
        let result = try broker.perform(request, authorization: authorization)
        guard case .sessionHandle(let handle) = result.output else {
            throw NetRunnerSSHError.unsupportedOperation
        }
        return handle
    }
}
