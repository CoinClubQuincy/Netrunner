import Foundation
import NIOCore
import NIOSSH
import CryptoKit

// NetRunner Terminus pillar — live SSH host-key verification.
//
// This is the native bridge between Citadel's SSH handshake (via NIOSSH's
// NIOSSHClientServerAuthenticationDelegate) and the pure-logic KnownHostsStore in
// Tools/NetRunnerSSHHosts.swift. It is FAIL-CLOSED:
//   • a presented key that matches the pin  -> accept
//   • a presented key for an unpinned host  -> REJECT by default (.reject); the firstUse
//     fingerprint is surfaced so the owner can confirm and pin out-of-band, never auto-pinned
//     here. An explicit .trustOnFirstUse policy exists for owner-opted-in first contact only.
//   • a presented key that differs from the pin -> HARD REJECT (possible MITM)
//
// The fingerprint is the OpenSSH-style SHA-256 digest ("SHA256:<base64, no padding>") over the
// SSH wire encoding of the host key, i.e. the same value `ssh-keygen -lf` prints, so pins can be
// compared against what the owner sees in a normal terminal.

public enum NetRunnerSSHError: Error, Equatable {
    case unknownHostKey(fingerprint: String)
    case hostKeyMismatch(expected: String, presented: String)
    case keyParseFailed
    case notUTF8Key
    case unsupportedOperation
    case connectTimeout
    case sessionNotFound
    case missingVaultRef
}

public final class NetRunnerSSHHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    public enum FirstUsePolicy: Sendable {
        /// Fail-closed: an unpinned host is refused. The default.
        case reject
        /// Owner-opted-in first contact: accept and let the caller record the pin after.
        case trustOnFirstUse
    }

    private let host: String
    private let port: Int
    private let knownHosts: KnownHostsStore
    private let firstUse: FirstUsePolicy
    private let onVerdict: (@Sendable (HostKeyVerdict) -> Void)?

    public init(host: String,
                port: Int,
                knownHosts: KnownHostsStore,
                firstUse: FirstUsePolicy = .reject,
                onVerdict: (@Sendable (HostKeyVerdict) -> Void)? = nil) {
        self.host = host
        self.port = port
        self.knownHosts = knownHosts
        self.firstUse = firstUse
        self.onVerdict = onVerdict
    }

    public func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let fingerprint = Self.fingerprint(of: hostKey)
        let verdict = knownHosts.verify(host: host, port: port, presentedFingerprint: fingerprint)
        onVerdict?(verdict)
        switch verdict {
        case .trustedMatch:
            validationCompletePromise.succeed(())
        case .firstUse(let fp):
            switch firstUse {
            case .trustOnFirstUse:
                validationCompletePromise.succeed(())
            case .reject:
                validationCompletePromise.fail(NetRunnerSSHError.unknownHostKey(fingerprint: fp))
            }
        case .mismatch(let expected, let presented):
            validationCompletePromise.fail(NetRunnerSSHError.hostKeyMismatch(expected: expected, presented: presented))
        }
    }

    /// OpenSSH-style SHA-256 fingerprint of the host key's SSH wire encoding.
    public static func fingerprint(of key: NIOSSHPublicKey) -> String {
        var buffer = ByteBufferAllocator().buffer(capacity: 256)
        _ = key.write(to: &buffer)
        let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) ?? []
        let digest = SHA256.hash(data: Data(bytes))
        var base64 = Data(digest).base64EncodedString()
        while base64.hasSuffix("=") { base64.removeLast() }
        return "SHA256:" + base64
    }
}
