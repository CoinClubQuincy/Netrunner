import Foundation
import CryptoKit

// NetRunner Vault pillar — compartment cryptography (pure CryptoKit).
//
// The owner's credentials are cryptographically separated into compartments (personal /
// bureauify / xdc). Each compartment's data key is derived from a single root key via HKDF with
// a compartment-specific `info` string, so the keys are independent: ciphertext sealed under one
// compartment can NOT be opened with another compartment's key (AES-GCM authentication fails).
// This is the enforcement behind "Personal, Bureauify and XDC credentials must remain isolated."
//
// The root key is expected to come from hardware backing (Secure Enclave / Keychain) in the app;
// that wiring is in the native-build register. The derivation and sealing here are verifiable.
//
// Pure Foundation + CryptoKit; compiled and unit-tested on its own by netrunner_preflight.py.

public enum NetRunnerVaultCrypto {
    public enum CryptoError: Error, Equatable { case sealFailed }

    /// Derive a compartment's data key from the root. HKDF-SHA256, 32-byte output.
    public static func compartmentKey(root: SymmetricKey, compartment: VaultCompartment) -> SymmetricKey {
        let info = Data("netrunner.vault.compartment/\(compartment.rawValue)/v1".utf8)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: root, info: info, outputByteCount: 32)
    }

    /// Seal plaintext under a compartment's derived key (AES-256-GCM).
    public static func seal(_ plaintext: Data, root: SymmetricKey, compartment: VaultCompartment) throws -> Data {
        let key = compartmentKey(root: root, compartment: compartment)
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else { throw CryptoError.sealFailed }
        return combined
    }

    /// Open a ciphertext under a compartment's derived key. Throws if the compartment (and thus
    /// the key) does not match the one that sealed it.
    public static func open(_ ciphertext: Data, root: SymmetricKey, compartment: VaultCompartment) throws -> Data {
        let key = compartmentKey(root: root, compartment: compartment)
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: key)
    }
}
