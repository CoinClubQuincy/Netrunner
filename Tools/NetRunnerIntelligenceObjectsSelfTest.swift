#if DEBUG
import Foundation

// Multiple Intelligence Objects pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the REAL catalog registry, isolation and authorized cross-object retrieval end to end in
// the iOS runtime against a temp store file: NRIntelligenceObjectCatalogStore (the single-writer durable
// catalog) + NRIntelligenceObjectCatalog invariants + NRIntelligenceObjects.authorizedImportRecords.
// This is the core the stella-intelligence-object voice tool operates; the tool's own wrapper also runs
// StellaAppLock.requireUnlocked (an unlocked session), which is not available on the lock screen where
// self-tests run, so the tool wrapper is compile-verified while its core logic is runtime-verified here.
//
// Proves: (1) seed-on-absent yields Bureauify primary+active and Ghost secondary; (2) a provisional
// object is created and durably persisted; (3) the active object switches durably; (4) an isolation
// violation (duplicate store name) is rejected and not persisted; (5) authorized cross-object import
// re-mints records as inert knowledge with stamped provenance and applies into the target; (6) an
// unauthorized/mismatched grant is refused; (7) a corrupt catalog file throws and is never silently reset.
enum NetRunnerIntelligenceObjectsSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() async -> Outcome {
        #if targetEnvironment(simulator)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("io-objects-selftest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = NRIntelligenceObjectCatalogStore(fileURL: url)
        do {
            // 1) Seed-on-absent.
            let c0 = try await store.load()
            guard c0.objects.count == 2,
                  c0.primary?.name == "Bureauify",
                  c0.activeID == NRIntelligenceObjectIdentity.bureauify,
                  c0.objects.contains(where: { $0.role == .secondary && $0.name == "Ghost" }) else {
                return .init(ok: false, summary: "IO OBJ seed mismatch")
            }

            // 2) Create a provisional object; durably persisted.
            let prov = NRIntelligenceObjectRef(id: UUID(), name: "Opportunity X", role: .provisional,
                                               storeName: "prov-oppx", credentialNamespace: "io.prov.oppx")
            _ = try await store.mutate { try $0.adding(prov) }
            guard try await store.load().objects.count == 3 else {
                return .init(ok: false, summary: "IO OBJ provisional not persisted")
            }

            // 3) Switch active object; durably persisted.
            _ = try await store.mutate { try $0.selecting(NRIntelligenceObjectIdentity.ghost) }
            guard try await store.load().activeID == NRIntelligenceObjectIdentity.ghost else {
                return .init(ok: false, summary: "IO OBJ select not persisted")
            }

            // 4) Isolation: duplicate store name rejected AND not persisted.
            var isolationRejected = false
            let dup = NRIntelligenceObjectRef(id: UUID(), name: "Dup", role: .provisional,
                                              storeName: "prov-oppx", credentialNamespace: "io.prov.dup")
            do { _ = try await store.mutate { try $0.adding(dup) } }
            catch NRIntelligenceObjectError.isolationViolation { isolationRejected = true }
            guard isolationRejected, try await store.load().objects.count == 3 else {
                return .init(ok: false, summary: "IO OBJ isolation not enforced")
            }

            // 5) Authorized cross-object retrieval: Ghost -> Bureauify.
            let gID = NRIntelligenceObjectIdentity.ghost, bID = NRIntelligenceObjectIdentity.bureauify
            let secret = NRIntelligenceRecord(id: UUID(), kind: .objective, revision: 1,
                title: "Ghost-only insight", content: "personal context",
                related: [], provenance: "ghost")
            let ghostSnap = NRIntelligenceSnapshot(schema: 1, objectID: gID, revision: 2, records: [secret])
            let bureauifySnap = NRIntelligenceSnapshot(schema: 1, objectID: bID, revision: 5,
                records: [NRIntelligenceRecord(id: UUID(), kind: .knowledge, revision: 1, title: "own",
                                               content: "own", related: [], provenance: "b")])
            let grant = NRCrossObjectGrant(sourceObjectID: gID, targetObjectID: bID,
                                           recordIDs: [secret.id], approvedBy: "owner:selftest")
            let imported = try NRIntelligenceObjects.authorizedImportRecords(
                from: ghostSnap, into: bureauifySnap, grant: grant)
            guard imported.count == 1, imported[0].kind == .knowledge, imported[0].id != secret.id,
                  imported[0].related.isEmpty,
                  imported[0].provenance.contains(gID.uuidString),
                  imported[0].provenance.contains("owner:selftest") else {
                return .init(ok: false, summary: "IO OBJ cross-object import shape wrong")
            }
            let merged = try bureauifySnap.applying(imported, expectedRevision: 5)
            guard merged.revision == 6, merged.records.count == 2 else {
                return .init(ok: false, summary: "IO OBJ import not applyable")
            }

            // 6) Fail-closed: a mismatched grant (wrong source objectID) is refused.
            var mismatchRefused = false
            let badGrant = NRCrossObjectGrant(sourceObjectID: bID, targetObjectID: bID,
                                              recordIDs: [secret.id], approvedBy: "x")
            do { _ = try NRIntelligenceObjects.authorizedImportRecords(
                    from: ghostSnap, into: bureauifySnap, grant: badGrant) }
            catch NRIntelligenceObjectError.grantMismatch { mismatchRefused = true }
            catch {}
            guard mismatchRefused else { return .init(ok: false, summary: "IO OBJ mismatched grant not refused") }

            // 7) Fail-closed: a corrupt catalog file throws and is never silently reset.
            try Data("not a catalog".utf8).write(to: url, options: .atomic)
            var corruptThrew = false
            do { _ = try await store.load() }
            catch NRIntelligenceObjectStoreError.corrupt { corruptThrew = true }
            catch {}
            guard corruptThrew else { return .init(ok: false, summary: "IO OBJ corrupt not fail-closed") }

            // 8) Integrated per-object isolated stores + file-backed authorized cross-object import.
            let snapRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("io-snap-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: snapRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: snapRoot) }
            let srcRef = NRIntelligenceObjectRef(id: UUID(), name: "Src", role: .secondary,
                                                 storeName: "src", credentialNamespace: "io.src")
            let dstRef = NRIntelligenceObjectRef(id: UUID(), name: "Dst", role: .primary,
                                                 storeName: "dst", credentialNamespace: "io.dst")
            // Distinct isolated files.
            let su = try NRIntelligenceObjectStores.snapshotURL(for: srcRef, root: snapRoot)
            let du = try NRIntelligenceObjectStores.snapshotURL(for: dstRef, root: snapRoot)
            guard su != du else { return .init(ok: false, summary: "IO OBJ store paths not isolated") }
            // Contribute a record into the source object's own store.
            let srcSource = try NRIntelligenceObjectStores.source(for: srcRef, root: snapRoot)
            let base = try await srcSource.read()
            let rec = NRIntelligenceRecord(id: UUID(), kind: .objective, revision: 1, title: "src note",
                                           content: "ctx", related: [], provenance: "src")
            try await srcSource.commit(try base.applying([rec], expectedRevision: base.revision), replacing: base)
            // Authorized file-backed import src -> dst.
            let mergedDst = try await NRIntelligenceObjectStores.authorizedImport(
                from: srcRef, into: dstRef, recordIDs: [rec.id], approvedBy: "owner:selftest", root: snapRoot)
            guard mergedDst.objectID == dstRef.id, mergedDst.records.count == 1,
                  mergedDst.records[0].kind == .knowledge,
                  mergedDst.records[0].provenance.contains("owner:selftest") else {
                return .init(ok: false, summary: "IO OBJ file import wrong")
            }
            // Source untouched (isolation preserved across the commit).
            let srcAfter = try await NRIntelligenceObjectStores.read(srcRef, root: snapRoot)
            guard srcAfter.records.count == 1, srcAfter.records[0].id == rec.id else {
                return .init(ok: false, summary: "IO OBJ source mutated by import")
            }
            // Cross-object file read is fail-closed (a src-keyed source over dst's file -> wrongObject).
            var wrongObject = false
            do { _ = try await NRLocalIntelligenceSource(url: du, objectID: srcRef.id).read() }
            catch NRIntelligenceError.wrongObject { wrongObject = true }
            catch {}
            guard wrongObject else { return .init(ok: false, summary: "IO OBJ cross-file read not isolated") }

            return .init(ok: true, summary: "IO OBJ PASS registry+isolation+cross-object+stores")
        } catch {
            return .init(ok: false, summary: "IO OBJ error \(error)")
        }
        #else
        return .init(ok: false, summary: "IO OBJ simulator only")
        #endif
    }
}
#endif
