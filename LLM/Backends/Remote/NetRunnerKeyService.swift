import Foundation
import Security
import CryptoKit
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

// NetRunner Key Service: the one place NetRunner on Apple platforms keeps secrets (gateway
// pairing tokens, provider API keys, endpoint and MCP credentials, OAuth tokens, account keys).
//
// - Every value lives in a this-device-only Keychain item; nothing is written to defaults,
//   files, logs or the UI.
// - Where the Secure Enclave is available, values are first sealed to a Secure Enclave P-256
//   key (ECDH + HKDF + AES-GCM, bound to the slot), so a Keychain item copied off this device
//   is useless. Elsewhere (simulator, Macs without one) the Keychain's own protection applies.
// - A slot names a value by Keychain service and account, so existing items keep working;
//   legacy unsealed values are read and resealed on first use.
// - A metadata index (version, access, created, rotated) and a hash-chained audit log record
//   every operation by slot and actor; neither ever holds a value.
// - UI code may ask whether a slot exists, store into it or forget it. Only the code that
//   authenticates a request reads a value back (`reveal`).
//
// Independent of ARC's key service: NetRunner keeps its own keys on its own devices.

enum NetRunnerKeyAccess: String, Codable, Sendable {
    /// Readable after the first unlock since boot: background reconnects (gateway, bindings).
    case afterFirstUnlock
    /// Readable only while the device is unlocked: interactive credentials.
    case whenUnlocked
    /// Needs a passcode and a fresh biometric match on each read; invalidated by re-enrolment.
    case biometry
}

struct NetRunnerKeySlot: Hashable, Sendable {
    let service: String
    let account: String
    let access: NetRunnerKeyAccess

    var id: String { "\(service)/\(account)" }

    func validated() throws -> NetRunnerKeySlot {
        let serviceOK = !service.isEmpty && service.count <= 96
            && service.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }
        let accountOK = !account.isEmpty && account.count <= 256
            && !account.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        guard serviceOK, accountOK else { throw NetRunnerKeyServiceError.invalidSlot }
        return self
    }
}

enum NetRunnerKeyServiceError: Error, Equatable {
    case invalidSlot
    case tooLarge
    case storage(Int32)
    case sealedForAnotherSlot
}

/// Where values are kept. The Keychain in the app; memory in tests.
protocol NetRunnerKeyBackend: AnyObject {
    func read(service: String, account: String, reason: String?) throws -> Data?
    func write(_ data: Data, service: String, account: String, access: NetRunnerKeyAccess) throws
    func delete(service: String, account: String) throws
    /// Whether an item exists, without any authentication prompt.
    func exists(service: String, account: String) -> Bool
}

/// Hardware sealing. Secure Enclave where present.
protocol NetRunnerKeySealer: AnyObject {
    var protection: String { get }
    func seal(_ value: Data, slot: String) throws -> Data
    func open(_ sealed: Data, slot: String) throws -> Data
}

final class NetRunnerKeyService: @unchecked Sendable {
    static let maxValue = 64 * 1024
    static let sealedPrefix = Data("nrks1:".utf8)

    static let shared: NetRunnerKeyService = {
        let keychain = NetRunnerKeychainBackend()
        return NetRunnerKeyService(backend: keychain, directory: NetRunnerKeyService.defaultDirectory(),
                                   hardwareExpected: SecureEnclave.isAvailable,
                                   sealerFactory: { NetRunnerSecureEnclaveSealer.make(backend: keychain) })
    }()

    private let backend: NetRunnerKeyBackend
    private let directory: URL?
    private let lock = NSLock()
    /// A device with a Secure Enclave never stores a value unsealed, even if the enclave key's
    /// handle is briefly unreadable (before first unlock): the store fails instead.
    private let hardwareExpected: Bool
    private let sealerFactory: () -> NetRunnerKeySealer?
    private var cachedSealer: NetRunnerKeySealer?

    init(backend: NetRunnerKeyBackend, sealer: NetRunnerKeySealer?, directory: URL?) {
        self.backend = backend
        self.directory = directory
        self.hardwareExpected = sealer != nil
        self.cachedSealer = sealer
        self.sealerFactory = { nil }
    }

    init(backend: NetRunnerKeyBackend, directory: URL?, hardwareExpected: Bool,
         sealerFactory: @escaping () -> NetRunnerKeySealer?) {
        self.backend = backend
        self.directory = directory
        self.hardwareExpected = hardwareExpected
        self.sealerFactory = sealerFactory
    }

    /// Resolved lazily and retried until it succeeds.
    private var sealer: NetRunnerKeySealer? {
        if cachedSealer == nil { cachedSealer = sealerFactory() }
        return cachedSealer
    }

    static func defaultDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("NetRunner/KeyService", isDirectory: true)
    }

    var protection: String {
        lock.lock(); defer { lock.unlock() }
        if let sealer { return sealer.protection }
        return hardwareExpected ? "Secure Enclave unavailable right now" : "Keychain (this device only)"
    }

    // MARK: Values

    func store(_ value: Data, in slot: NetRunnerKeySlot, actor: String = "app") throws {
        let slot = try slot.validated()
        guard !value.isEmpty, value.count <= Self.maxValue else { throw NetRunnerKeyServiceError.tooLarge }
        lock.lock(); defer { lock.unlock() }
        let sealer = self.sealer
        if sealer == nil && hardwareExpected {
            audit(actor, "store", slot, result: "refused-no-hardware")
            throw NetRunnerKeyServiceError.storage(errSecNotAvailable)
        }
        let stored = try sealer.map { Self.sealedPrefix + (try $0.seal(value, slot: slot.id)) } ?? value
        do {
            try backend.write(stored, service: slot.service, account: slot.account, access: slot.access)
        } catch {
            audit(actor, "store", slot, result: "error")
            throw error
        }
        let version = bumpIndex(slot, sealed: sealer != nil)
        audit(actor, version == 1 ? "store" : "rotate", slot, version: version, result: "ok")
    }

    func store(_ value: String, in slot: NetRunnerKeySlot, actor: String = "app") throws {
        try store(Data(value.utf8), in: slot, actor: actor)
    }

    /// For the code that authenticates a request. Never pass the result to UI or a model.
    func reveal(_ slot: NetRunnerKeySlot, reason: String? = nil, actor: String = "app") throws -> Data? {
        let slot = try slot.validated()
        lock.lock(); defer { lock.unlock() }
        guard let stored = try backend.read(service: slot.service, account: slot.account, reason: reason) else {
            return nil
        }
        let sealer = self.sealer
        guard stored.starts(with: Self.sealedPrefix) else {
            // Legacy item from before the key service: reseal it now when hardware is present.
            if sealer != nil, let resealed = try? sealer.map({ Self.sealedPrefix + (try $0.seal(stored, slot: slot.id)) }),
               (try? backend.write(resealed, service: slot.service, account: slot.account, access: slot.access)) != nil {
                _ = bumpIndex(slot, sealed: true, newVersion: false)
                audit(actor, "reseal", slot, result: "ok")
            }
            return stored
        }
        guard let sealer else {
            audit(actor, "reveal", slot, result: "error-no-hardware")
            throw NetRunnerKeyServiceError.sealedForAnotherSlot
        }
        do {
            return try sealer.open(stored.dropFirst(Self.sealedPrefix.count), slot: slot.id)
        } catch {
            audit(actor, "reveal", slot, result: "error")
            throw error
        }
    }

    func revealString(_ slot: NetRunnerKeySlot, reason: String? = nil, actor: String = "app") throws -> String? {
        try reveal(slot, reason: reason, actor: actor).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Never prompts; safe for UI.
    func contains(_ slot: NetRunnerKeySlot) -> Bool {
        guard let slot = try? slot.validated() else { return false }
        return backend.exists(service: slot.service, account: slot.account)
    }

    func forget(_ slot: NetRunnerKeySlot, actor: String = "app") throws {
        let slot = try slot.validated()
        lock.lock(); defer { lock.unlock() }
        try backend.delete(service: slot.service, account: slot.account)
        var index = loadIndex()
        if index.removeValue(forKey: slot.id) != nil { saveIndex(index) }
        audit(actor, "forget", slot, result: "ok")
    }

    // MARK: Metadata index (no values)

    struct Entry: Codable, Equatable {
        var version: Int
        var access: NetRunnerKeyAccess
        var sealed: Bool
        var created: String
        var rotated: String?
    }

    func metadata() -> [String: Entry] {
        lock.lock(); defer { lock.unlock() }
        return loadIndex()
    }

    private func bumpIndex(_ slot: NetRunnerKeySlot, sealed: Bool, newVersion: Bool = true) -> Int {
        var index = loadIndex()
        let now = Self.timestamp()
        var entry = index[slot.id] ?? Entry(version: 0, access: slot.access, sealed: sealed, created: now, rotated: nil)
        if newVersion {
            entry.version += 1
            if entry.version > 1 { entry.rotated = now }
        }
        entry.access = slot.access
        entry.sealed = sealed
        index[slot.id] = entry
        saveIndex(index)
        return entry.version
    }

    private func loadIndex() -> [String: Entry] {
        guard let url = directory?.appendingPathComponent("index.json"), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    private func saveIndex(_ index: [String: Entry]) {
        guard let url = prepared()?.appendingPathComponent("index.json"),
              let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: url, options: Self.fileOptions)
    }

    // MARK: Audit (no values; each line chained to the previous by SHA-256)

    static let genesis = String(repeating: "0", count: 64)

    func auditEntries() -> [[String: String]] {
        auditLines().compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }
    }

    /// (intact, entries checked)
    func verifyAudit() -> (Bool, Int) {
        var previous = Self.genesis
        let lines = auditLines()
        for (number, line) in lines.enumerated() {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: String],
                  entry["prev"] == previous else { return (false, number + 1) }
            previous = Self.sha256(line)
        }
        return (true, lines.count)
    }

    private func auditLines() -> [Data] {
        guard let url = directory?.appendingPathComponent("audit.jsonl"), let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    private func audit(_ actor: String, _ action: String, _ slot: NetRunnerKeySlot, version: Int? = nil, result: String) {
        guard let url = prepared()?.appendingPathComponent("audit.jsonl") else { return }
        let previous = auditLines().last.map(Self.sha256) ?? Self.genesis
        var entry = ["time": Self.timestamp(), "actor": actor, "action": action, "slot": slot.id,
                     "access": slot.access.rawValue, "result": result, "prev": previous]
        if let version { entry["version"] = String(version) }
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        line.append(UInt8(ascii: "\n"))
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: Self.fileOptions)
        }
    }

    private func prepared() -> URL? {
        guard let directory else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // The index and audit hold no values, but slot names can name accounts: keep them out
        // of device backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = directory
        try? target.setResourceValues(values)
        return directory
    }

    #if os(iOS)
    private static let fileOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    private static let fileOptions: Data.WritingOptions = [.atomic]
    #endif

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}

// MARK: - Keychain backend

final class NetRunnerKeychainBackend: NetRunnerKeyBackend {
    private func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read(service: String, account: String, reason: String?) throws -> Data? {
        var q = query(service, account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        #if canImport(LocalAuthentication)
        if let reason {
            let context = LAContext()
            context.localizedReason = reason
            q[kSecUseAuthenticationContext as String] = context
        }
        #endif
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound || status == errSecUserCanceled || status == errSecAuthFailed { return nil }
        guard status == errSecSuccess else { throw NetRunnerKeyServiceError.storage(status) }
        return value as? Data
    }

    func write(_ data: Data, service: String, account: String, access: NetRunnerKeyAccess) throws {
        let base = query(service, account)
        var add = base
        add[kSecValueData as String] = data
        switch access {
        case .afterFirstUnlock, .whenUnlocked:
            let accessible = access == .afterFirstUnlock
                ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            // Update in place (value and access class together) so a failed write never loses the old value.
            let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data,
                                                              kSecAttrAccessible as String: accessible] as CFDictionary)
            if updated == errSecSuccess { return }
            guard updated == errSecItemNotFound else { throw NetRunnerKeyServiceError.storage(updated) }
            add[kSecAttrAccessible as String] = accessible
        case .biometry:
            // Access control cannot be updated in place; replace the item.
            let deleted = SecItemDelete(base as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw NetRunnerKeyServiceError.storage(deleted) }
            guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                                .biometryCurrentSet, nil) else {
                throw NetRunnerKeyServiceError.storage(errSecParam)
            }
            add[kSecAttrAccessControl as String] = control
        }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw NetRunnerKeyServiceError.storage(status) }
    }

    func delete(service: String, account: String) throws {
        let status = SecItemDelete(query(service, account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NetRunnerKeyServiceError.storage(status) }
    }

    func exists(service: String, account: String) -> Bool {
        var q = query(service, account)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        #endif
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }
}

// MARK: - Secure Enclave sealer

/// Seals values to a P-256 key that never leaves this device's Secure Enclave. The enclave key's
/// opaque handle is itself kept in a this-device-only Keychain item.
final class NetRunnerSecureEnclaveSealer: NetRunnerKeySealer {
    static let handleSlot = (service: "NetRunner.KeyService", account: "secure-enclave-p256")
    let protection = "Secure Enclave + Keychain (this device only)"
    private let key: SecureEnclave.P256.KeyAgreement.PrivateKey

    init(key: SecureEnclave.P256.KeyAgreement.PrivateKey) { self.key = key }

    /// nil where there is no Secure Enclave or it refuses this process; values then rely on the Keychain.
    static func make(backend: NetRunnerKeyBackend) -> NetRunnerSecureEnclaveSealer? {
        guard SecureEnclave.isAvailable else { return nil }
        do {
            if let handle = try backend.read(service: handleSlot.service, account: handleSlot.account, reason: nil),
               let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle) {
                return NetRunnerSecureEnclaveSealer(key: key)
            }
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            try backend.write(key.dataRepresentation, service: handleSlot.service, account: handleSlot.account,
                              access: .afterFirstUnlock)
            return NetRunnerSecureEnclaveSealer(key: key)
        } catch {
            return nil
        }
    }

    private static func symmetricKey(_ shared: SharedSecret, ephemeral: Data, slot: String) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral,
                                       sharedInfo: Data("netrunner-key-service/v1/\(slot)".utf8), outputByteCount: 32)
    }

    func seal(_ value: Data, slot: String) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: key.publicKey)
        let box = try AES.GCM.seal(value, using: Self.symmetricKey(shared, ephemeral: ephemeralPublic, slot: slot),
                                   authenticating: Data(slot.utf8))
        guard let combined = box.combined else { throw NetRunnerKeyServiceError.storage(errSecParam) }
        return ephemeralPublic + combined
    }

    func open(_ sealed: Data, slot: String) throws -> Data {
        let sealed = Data(sealed)
        guard sealed.count > 65 + 28 else { throw NetRunnerKeyServiceError.sealedForAnotherSlot }
        let ephemeralPublic = sealed.prefix(65)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
        let shared = try key.sharedSecretFromKeyAgreement(with: peer)
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed.dropFirst(65)),
                                    using: Self.symmetricKey(shared, ephemeral: Data(ephemeralPublic), slot: slot),
                                    authenticating: Data(slot.utf8))
        } catch {
            throw NetRunnerKeyServiceError.sealedForAnotherSlot
        }
    }
}
