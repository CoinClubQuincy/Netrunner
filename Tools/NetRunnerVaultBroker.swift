import Foundation

// NetRunner Vault — credential broker core (product pillar 7).
//
// The broker is the ONE place a raw secret ever exists in process, and only transiently:
// an agent (Stella, Claude, Codex, …) REQUESTS a narrowly scoped operation and receives a
// derived output (a TOTP code, an opaque SSH session handle, a signature, an "injected" flag)
// plus an execution receipt. It never receives the password, private key, TOTP seed or
// recovery code itself. This file is pure Foundation so it compiles and is unit-tested on its
// own by Scripts/netrunner_preflight.py; the real Secure-Enclave/Keychain store
// (NetRunnerKeyService, PR #14) and the crypto operator (Swift Crypto / SwiftOTP / SSH) are
// injected behind the two protocols at the bottom.
//
// Invariants enforced here (see Docs/NETRUNNER_VAULT.md and the standalone tests):
//   1. No API returns raw secret bytes to a caller — only VaultBrokerResult.Output.
//   2. Compartments (personal / bureauify / xdc) are isolated: the request's stated
//      compartment, the referenced credential's compartment, and the authorization scope must
//      all name the same compartment.
//   3. Authorization is narrowly scoped (compartment + secret kind + optional exact ref) and
//      time-boxed, and must be backed by a platform factor. Voice is NEVER sufficient.
//   4. An operation is only run against a secret kind it is valid for.
//   5. Every performed operation yields a receipt that carries no secret material.

public enum VaultCompartment: String, Codable, Sendable, CaseIterable {
    case personal
    case bureauify
    case xdc
}

public enum VaultSecretKind: String, Codable, Sendable {
    case password
    case sshPrivateKey
    case apiKey
    case totpSeed
    case certificate
    case recoveryCode
}

/// A handle to a stored secret. Carries identity and metadata only — never secret material.
public struct VaultCredentialRef: Hashable, Codable, Sendable {
    public let id: String
    public let compartment: VaultCompartment
    public let kind: VaultSecretKind
    public let label: String

    public init(id: String, compartment: VaultCompartment, kind: VaultSecretKind, label: String) {
        self.id = id
        self.compartment = compartment
        self.kind = kind
        self.label = label
    }
}

/// How the owner proved presence for a sensitive operation.
public enum VaultFactor: String, Codable, Sendable {
    case biometric       // Face ID / Touch ID
    case hardwareKey     // Secure Enclave-bound key or external security key
    case devicePasscode  // platform passcode fallback

    case voice           // present ONLY so it can be rejected: speech is not authentication

    public var isStrongEnough: Bool {
        switch self {
        case .biometric, .hardwareKey, .devicePasscode:
            return true
        case .voice:
            return false
        }
    }
}

/// An operation an agent may request. None of these exposes the underlying secret.
public enum VaultOperation: Sendable, Equatable {
    case totpCode(at: Date)                     // -> the current 6-digit code
    case sshAuthenticate(host: String)          // -> an opaque session handle
    case signChallenge(Data)                    // -> a signature over the challenge
    case autofillPassword(fieldToken: String)   // -> a boolean: injected into the field or not

    public var auditLabel: String {
        switch self {
        case .totpCode: return "totp.code"
        case .sshAuthenticate(let host): return "ssh.authenticate(\(host))"
        case .signChallenge: return "sign.challenge"
        case .autofillPassword: return "password.autofill"
        }
    }

    /// Whether this operation is meaningful against a given secret kind.
    public func isPermitted(for kind: VaultSecretKind) -> Bool {
        switch self {
        case .totpCode:
            return kind == .totpSeed
        case .sshAuthenticate:
            return kind == .sshPrivateKey
        case .signChallenge:
            return kind == .sshPrivateKey || kind == .certificate
        case .autofillPassword:
            return kind == .password
        }
    }
}

public struct VaultOperationRequest: Sendable {
    public let requester: String              // "stella", "codex", "owner", …
    public let ref: VaultCredentialRef
    public let operation: VaultOperation
    public let requestedCompartment: VaultCompartment

    public init(requester: String, ref: VaultCredentialRef, operation: VaultOperation, requestedCompartment: VaultCompartment) {
        self.requester = requester
        self.ref = ref
        self.operation = operation
        self.requestedCompartment = requestedCompartment
    }
}

/// A single, narrowly scoped, time-boxed grant from the owner.
public struct VaultAuthorization: Sendable {
    public let scopeCompartment: VaultCompartment
    public let scopeKind: VaultSecretKind
    public let scopeRefID: String?    // nil -> any ref of this compartment+kind; set -> that exact ref
    public let factor: VaultFactor
    public let expiresAt: Date

    public init(scopeCompartment: VaultCompartment, scopeKind: VaultSecretKind, scopeRefID: String?, factor: VaultFactor, expiresAt: Date) {
        self.scopeCompartment = scopeCompartment
        self.scopeKind = scopeKind
        self.scopeRefID = scopeRefID
        self.factor = factor
        self.expiresAt = expiresAt
    }
}

public enum VaultBrokerError: Error, Equatable {
    case weakFactor                   // voice, or any non-platform factor
    case expired
    case compartmentMismatch
    case scopeKindMismatch
    case scopeRefMismatch
    case operationNotPermittedForKind
}

public struct VaultBrokerReceipt: Codable, Equatable, Sendable {
    public let refID: String
    public let compartment: VaultCompartment
    public let operation: String
    public let requester: String
    public let factor: VaultFactor
    public let at: Date
    // Deliberately no secret material, no raw-secret length, no derived-output copy.
}

public struct VaultBrokerResult: Sendable, Equatable {
    public enum Output: Sendable, Equatable {
        case totp(String)
        case sessionHandle(String)
        case signature(Data)
        case injected(Bool)
    }
    public let output: Output
    public let receipt: VaultBrokerReceipt
}

/// Supplies raw secret bytes for a ref. The real implementation is NetRunnerKeyService
/// (Secure Enclave / Keychain). Only the broker ever calls this, and only transiently.
public protocol VaultSecretSource {
    func rawSecret(for ref: VaultCredentialRef) throws -> Data
}

/// Runs the actual cryptographic/auth operation with the raw secret and returns a derived
/// output. The real implementation uses Swift Crypto / SwiftOTP / an SSH client.
public protocol VaultSecretOperator {
    func execute(_ operation: VaultOperation, rawSecret: Data, ref: VaultCredentialRef) throws -> VaultBrokerResult.Output
}

public final class NetRunnerVaultBroker {
    private let source: VaultSecretSource
    private let secretOperator: VaultSecretOperator
    private let clock: () -> Date

    public init(source: VaultSecretSource, secretOperator: VaultSecretOperator, clock: @escaping () -> Date = Date.init) {
        self.source = source
        self.secretOperator = secretOperator
        self.clock = clock
    }

    public func perform(_ request: VaultOperationRequest, authorization: VaultAuthorization) throws -> VaultBrokerResult {
        // 3a. Platform factor required; voice is never authentication.
        guard authorization.factor.isStrongEnough else { throw VaultBrokerError.weakFactor }
        // 3b. The grant must still be live.
        guard clock() < authorization.expiresAt else { throw VaultBrokerError.expired }
        // 2. Compartment isolation: request, ref and scope must name the same compartment.
        guard request.requestedCompartment == request.ref.compartment,
              authorization.scopeCompartment == request.ref.compartment else {
            throw VaultBrokerError.compartmentMismatch
        }
        // 3c. Scope must match the secret kind, and the exact ref when the grant names one.
        guard authorization.scopeKind == request.ref.kind else { throw VaultBrokerError.scopeKindMismatch }
        if let scopedRef = authorization.scopeRefID, scopedRef != request.ref.id {
            throw VaultBrokerError.scopeRefMismatch
        }
        // 4. The operation must be valid for this secret kind.
        guard request.operation.isPermitted(for: request.ref.kind) else {
            throw VaultBrokerError.operationNotPermittedForKind
        }

        // 1. The raw secret exists only here, flows only into the operator, and is wiped.
        var raw = try source.rawSecret(for: request.ref)
        defer { if !raw.isEmpty { raw.resetBytes(in: 0..<raw.count) } }
        let output = try secretOperator.execute(request.operation, rawSecret: raw, ref: request.ref)

        let receipt = VaultBrokerReceipt(
            refID: request.ref.id,
            compartment: request.ref.compartment,
            operation: request.operation.auditLabel,
            requester: request.requester,
            factor: authorization.factor,
            at: clock()
        )
        return VaultBrokerResult(output: output, receipt: receipt)
    }
}
