import Foundation
import CryptoKit

// NetRunner Vault pillar — RFC 4226 HOTP / RFC 6238 TOTP (pure CryptoKit).
//
// This is the authenticator half of the Vault. It generates one-time codes from a shared seed.
// Paired with the broker (NetRunnerVaultBroker), a VaultOperation.totpCode returns only the code
// to Stella — the seed is used transiently here and never leaves the Vault. Validated against the
// published RFC 6238 Appendix B and RFC 4226 Appendix D test vectors.
//
// Pure Foundation + CryptoKit; compiled and unit-tested on its own by netrunner_preflight.py.

public enum OTPAlgorithm: Equatable, Sendable { case sha1, sha256, sha512 }

public enum NetRunnerOTP {
    /// RFC 4226 HOTP: HMAC over an 8-byte big-endian counter, dynamic truncation, mod 10^digits.
    public static func hotp(secret: Data, counter: UInt64, digits: Int = 6, algorithm: OTPAlgorithm = .sha1) -> String {
        var c = counter.bigEndian
        let counterData = withUnsafeBytes(of: &c) { Data($0) }
        let mac: Data
        switch algorithm {
        case .sha1:   mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: SymmetricKey(data: secret)))
        case .sha256: mac = Data(HMAC<SHA256>.authenticationCode(for: counterData, using: SymmetricKey(data: secret)))
        case .sha512: mac = Data(HMAC<SHA512>.authenticationCode(for: counterData, using: SymmetricKey(data: secret)))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let binary = (UInt32(mac[offset]) & 0x7f) << 24
                   | (UInt32(mac[offset + 1]) & 0xff) << 16
                   | (UInt32(mac[offset + 2]) & 0xff) << 8
                   | (UInt32(mac[offset + 3]) & 0xff)
        let mod = UInt32(pow(10.0, Double(digits)))
        let code = binary % mod
        return String(format: "%0\(digits)u", code)
    }

    /// RFC 6238 TOTP: HOTP over the time-step counter.
    public static func totp(secret: Data, date: Date = Date(), period: TimeInterval = 30,
                            digits: Int = 6, algorithm: OTPAlgorithm = .sha1) -> String {
        let counter = UInt64(date.timeIntervalSince1970 / period)
        return hotp(secret: secret, counter: counter, digits: digits, algorithm: algorithm)
    }

    /// RFC 4648 base32 decode (upper-case, optional '=' padding), for `otpauth://` seeds.
    public static func base32Decode(_ string: String) -> Data? {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        var lookup = [Character: UInt8]()
        for (i, ch) in alphabet.enumerated() { lookup[ch] = UInt8(i) }
        let cleaned = string.uppercased().replacingOccurrences(of: "=", with: "")
        var bits = 0, value = 0
        var out = Data()
        for ch in cleaned {
            guard let v = lookup[ch] else { return nil }
            value = (value << 5) | Int(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((value >> bits) & 0xff))
            }
        }
        return out
    }
}

// A concrete broker operator: computes a TOTP code from a brokered seed and returns ONLY the
// code. The seed Data is handed in transiently by the broker and is never retained or logged.
public struct NetRunnerTOTPOperator: VaultSecretOperator {
    public init() {}

    public func execute(_ operation: VaultOperation, rawSecret: Data, ref: VaultCredentialRef) throws -> VaultBrokerResult.Output {
        guard case .totpCode(let at) = operation else {
            throw VaultBrokerError.operationNotPermittedForKind
        }
        // rawSecret is handed in transiently by the broker; compute and return only the code.
        return .totp(NetRunnerOTP.totp(secret: rawSecret, date: at))
    }
}
