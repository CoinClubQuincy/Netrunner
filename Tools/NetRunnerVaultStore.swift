import Foundation
import CryptoKit

// NetRunner Vault pillar — persistent encrypted credential store (real persistence).
//
// Credentials are sealed at rest with per-compartment keys (NetRunnerVaultCrypto) and persisted
// as an opaque blob. The store conforms to VaultSecretSource, so the broker fetches a raw secret
// transiently and only the broker ever sees plaintext. Metadata (ref id / compartment / kind /
// label) is listable WITHOUT decrypting anything; secrets are never returned by listing.
//
// The root key is injected (from NetRunnerKeyService / Secure Enclave in the app — that custody
// is in the native-build register). File I/O, sealing and compartment isolation here are real
// and verifiable: the suite exercises persist/reload, cross-compartment refusal and the broker
// path against a temp file.
//
// Pure Foundation + CryptoKit; compiled and unit-tested on its own by netrunner_preflight.py.

public final class NetRunnerVaultStore: VaultSecretSource {
    private struct SealedRecord: Codable, Equatable {
        let ref: VaultCredentialRef
        let sealed: Data
    }
    private struct FileFormat: Codable { var version: Int; var records: [SealedRecord] }

    private let root: SymmetricKey
    private let url: URL
    private var records: [String: SealedRecord] = [:]   // keyed by ref.id

    public enum StoreError: Error, Equatable { case notFound, compartmentMismatch }

    public init(root: SymmetricKey, url: URL) throws {
        self.root = root
        self.url = url
        try load()
    }

    // MARK: Persistence

    private func load() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { records = [:]; return }
        let data = try Data(contentsOf: url)
        let file = try JSONDecoder().decode(FileFormat.self, from: data)
        records = Dictionary(uniqueKeysWithValues: file.records.map { ($0.ref.id, $0) })
    }

    private func persist() throws {
        let file = FileFormat(version: 1, records: Array(records.values).sorted { $0.ref.id < $1.ref.id })
        let data = try JSONEncoder().encode(file)
        try data.write(to: url, options: [.atomic])
    }

    // MARK: Mutations

    /// Seal `secret` under its ref's compartment key and persist. Overwrites an existing ref.
    public func put(_ secret: Data, ref: VaultCredentialRef) throws {
        let sealed = try NetRunnerVaultCrypto.seal(secret, root: root, compartment: ref.compartment)
        records[ref.id] = SealedRecord(ref: ref, sealed: sealed)
        try persist()
    }

    public func remove(id: String) throws {
        records[id] = nil
        try persist()
    }

    /// Metadata only — never the secret.
    public func refs() -> [VaultCredentialRef] {
        records.values.map { $0.ref }.sorted { $0.id < $1.id }
    }

    public func contains(id: String) -> Bool { records[id] != nil }

    // MARK: VaultSecretSource — only the broker calls this, transiently

    public func rawSecret(for ref: VaultCredentialRef) throws -> Data {
        guard let record = records[ref.id] else { throw StoreError.notFound }
        guard record.ref.compartment == ref.compartment else { throw StoreError.compartmentMismatch }
        return try NetRunnerVaultCrypto.open(record.sealed, root: root, compartment: ref.compartment)
    }
}
