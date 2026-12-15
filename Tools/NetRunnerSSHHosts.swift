import Foundation

// NetRunner Termius pillar — SSH host model and host-key verification (pure logic).
//
// Host-key verification is trust-on-first-use with pinning and is FAIL-CLOSED: once a host's
// key fingerprint is pinned, a different fingerprint is a hard reject (possible MITM), never a
// silent re-trust. First contact returns .firstUse and the owner must confirm before pinning;
// the model never auto-pins. Credentials are referenced by a Vault ref (brokered via
// NetRunnerVaultBroker) and the private key never appears here.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py
// together with Tools/NetRunnerVaultBroker.swift (for VaultCompartment).

public enum SSHAuthMethod: Equatable, Sendable, Codable {
    /// The key lives in the Vault; the broker performs authentication. The ref is not the key.
    case vaultKey(ref: String)
    /// Owner-approved agent forwarding (off by default, present for completeness).
    case agentForwarding
}

public struct SSHHostProfile: Equatable, Sendable, Codable {
    public let id: String
    public let alias: String
    public let hostname: String
    public let port: Int
    public let username: String
    public let auth: SSHAuthMethod
    public let jumpHostID: String?                 // ProxyJump chain (by profile id)
    public let compartment: VaultCompartment       // identity compartment this host belongs to

    public init(id: String, alias: String, hostname: String, port: Int = 22, username: String,
                auth: SSHAuthMethod, jumpHostID: String? = nil, compartment: VaultCompartment) {
        self.id = id
        self.alias = alias
        self.hostname = hostname
        self.port = port
        self.username = username
        self.auth = auth
        self.jumpHostID = jumpHostID
        self.compartment = compartment
    }

    public enum ProfileError: Error, Equatable {
        case emptyField(String)
        case portOutOfRange
        case selfJump
    }

    public func validated() throws -> SSHHostProfile {
        if id.isEmpty { throw ProfileError.emptyField("id") }
        if alias.isEmpty { throw ProfileError.emptyField("alias") }
        if hostname.isEmpty { throw ProfileError.emptyField("hostname") }
        if username.isEmpty { throw ProfileError.emptyField("username") }
        if port < 1 || port > 65_535 { throw ProfileError.portOutOfRange }
        if let jump = jumpHostID, jump == id { throw ProfileError.selfJump }
        return self
    }
}

/// Result of checking a presented host key against what we have pinned.
public enum HostKeyVerdict: Equatable, Sendable {
    case trustedMatch
    case firstUse(fingerprint: String)                    // no pin yet; owner must confirm to pin
    case mismatch(expected: String, presented: String)    // REJECT — do not connect
}

/// Pinned host-key fingerprints, keyed by "hostname:port". SHA-256 base64 fingerprints.
public struct KnownHostsStore: Equatable, Sendable, Codable {
    private var pinned: [String: String]

    public init(pinned: [String: String] = [:]) { self.pinned = pinned }

    private static func key(_ host: String, _ port: Int) -> String { "\(host):\(port)" }

    public func fingerprint(host: String, port: Int) -> String? { pinned[Self.key(host, port)] }

    /// Fail-closed: a pinned host with a different fingerprint is a mismatch, never a re-trust.
    public func verify(host: String, port: Int, presentedFingerprint: String) -> HostKeyVerdict {
        guard let known = pinned[Self.key(host, port)] else {
            return .firstUse(fingerprint: presentedFingerprint)
        }
        return known == presentedFingerprint
            ? .trustedMatch
            : .mismatch(expected: known, presented: presentedFingerprint)
    }

    /// Pin a fingerprint. Caller must only do this after explicit owner confirmation of a
    /// .firstUse verdict; this never overwrites an existing, differing pin.
    public mutating func pinFirstUse(host: String, port: Int, fingerprint: String) -> Bool {
        let k = Self.key(host, port)
        if let existing = pinned[k], existing != fingerprint { return false }  // never silently re-pin
        pinned[k] = fingerprint
        return true
    }

    /// Explicit owner-driven rotation (e.g. the server legitimately rekeyed). Separate from
    /// first-use pinning so a rotation is always a deliberate, logged act.
    public mutating func rotatePin(host: String, port: Int, fingerprint: String) {
        pinned[Self.key(host, port)] = fingerprint
    }
}
