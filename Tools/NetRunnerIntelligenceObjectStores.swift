import Foundation

// Per-object isolated snapshot storage + the integrated authorized cross-object retrieval path.
//
// Each Intelligence Object holds its OWN knowledge snapshot in its OWN file, named by its isolated
// storeName, keyed by its objectID — so one object can never read or write another's snapshot (the
// store layer's NRLocalIntelligenceSource.wrongObject guard enforces the key binding). This file maps
// an NRIntelligenceObjectRef to that isolated source, and implements the end-to-end cross-object import:
// read the source object's snapshot, read the target's, run the authorized (grant-checked, provenance-
// stamping, fail-closed) import, and durably commit it into the TARGET only. The source is never
// modified. The caller (the Stella tool) obtains a genuine biometric authorization before calling this,
// because cross-object movement is a consequential action.
enum NRIntelligenceObjectStores {

    static func defaultRoot() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerIntelligence", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var mutableRoot = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? mutableRoot.setResourceValues(values)
        return root
    }

    // The isolated snapshot file for one object. storeName is a traversal-safe token (validated on the
    // ref), so it is safe as a path component; we also reject any separator defensively.
    static func snapshotURL(for ref: NRIntelligenceObjectRef, root: URL) throws -> URL {
        try ref.validate()
        guard !ref.storeName.contains("/"), !ref.storeName.contains("\\"), ref.storeName != "..", ref.storeName != "." else {
            throw NRIntelligenceObjectError.invalid
        }
        return root.appendingPathComponent("\(ref.storeName).json", isDirectory: false)
    }

    // An object-scoped durable source, seeding an empty snapshot keyed by the object's id on first use.
    static func source(for ref: NRIntelligenceObjectRef, root: URL) throws -> NRLocalIntelligenceSource {
        let url = try snapshotURL(for: ref, root: root)
        if !FileManager.default.fileExists(atPath: url.path) {
            let seed = NRIntelligenceSnapshot(schema: 1, objectID: ref.id, revision: 0, records: [])
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(seed)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url, options: .atomic)
            #endif
        }
        return NRLocalIntelligenceSource(url: url, objectID: ref.id)
    }

    static func read(_ ref: NRIntelligenceObjectRef, root: URL) async throws -> NRIntelligenceSnapshot {
        try await source(for: ref, root: root).read()
    }

    // The integrated, authorized cross-object retrieval. Reads both isolated snapshots, performs the
    // grant-checked import (fail-closed; re-mints as inert knowledge; stamps provenance), and commits
    // the result into the TARGET via a conditional write. The source object is untouched. Returns the
    // new target snapshot. The caller MUST have obtained a genuine owner biometric authorization first
    // and pass the approver identity through `approvedBy`.
    @discardableResult
    static func authorizedImport(from srcRef: NRIntelligenceObjectRef,
                                 into tgtRef: NRIntelligenceObjectRef,
                                 recordIDs: [UUID],
                                 approvedBy: String,
                                 root: URL) async throws -> NRIntelligenceSnapshot {
        guard srcRef.id != tgtRef.id else { throw NRIntelligenceObjectError.grantMismatch }
        let srcSource = try source(for: srcRef, root: root)
        let tgtSource = try source(for: tgtRef, root: root)
        let src = try await srcSource.read()
        let tgt = try await tgtSource.read()
        let grant = NRCrossObjectGrant(sourceObjectID: srcRef.id, targetObjectID: tgtRef.id,
                                       recordIDs: recordIDs, approvedBy: approvedBy)
        let imported = try NRIntelligenceObjects.authorizedImportRecords(from: src, into: tgt, grant: grant)
        let merged = try tgt.applying(imported, expectedRevision: tgt.revision)
        try await tgtSource.commit(merged, replacing: tgt)
        return merged
    }
}
