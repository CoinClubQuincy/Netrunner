#if DEBUG
import Foundation

// Intelligence Object pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the REAL local retrieve/contribute/durable-sync path end to end against a temp file:
// NRLocalIntelligenceSource (the single-writer durable source) + the compare-and-swap contribute
// (NRIntelligenceSnapshot.applying + commit). This is the sync that is actually implemented;
// server-enforced CLOUD sync is a separate provider that is intentionally not wired (external
// service, outside the offline/$0 boundary) and is not asserted here.
//
// Proves: (1) retrieve a seeded object; (2) contribute a knowledge record via CAS proposal;
// (3) durably commit it (conditional write + reload verify); (4) the round-trip read reflects it;
// (5) a stale expected-revision contribute is rejected; (6) a commit against a stale base is
// rejected. Fail-closed on every negative.
enum NetRunnerIntelligenceSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() async -> Outcome {
        #if targetEnvironment(simulator)
        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("intel-selftest-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }

            let objectID = UUID()
            let seed = NRIntelligenceSnapshot(schema: 1, objectID: objectID, revision: 0, records: [])
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(seed).write(to: url, options: .atomic)

            let source = NRLocalIntelligenceSource(url: url, objectID: objectID)

            // 1) Retrieve the seeded object.
            let current = try await source.read()
            guard current.revision == 0, current.records.isEmpty, current.objectID == objectID else {
                return .init(ok: false, summary: "INTEL retrieve seed mismatch")
            }

            // 2) Contribute: CAS proposal bumps the revision and carries the record.
            let note = NRIntelligenceRecord(id: UUID(), kind: .knowledge, revision: 1,
                title: "Self-test note", content: "retrieve+contribute+sync round-trip",
                related: [], provenance: "intelligence self-test")
            let proposed = try current.applying([note], expectedRevision: current.revision)
            guard proposed.revision == 1, proposed.records.count == 1 else {
                return .init(ok: false, summary: "INTEL contribute apply wrong")
            }

            // 3) Durable commit (conditional write + reload verify inside commit).
            try await source.commit(proposed, replacing: current)

            // 4) Round-trip retrieve reflects the contribution.
            let reloaded = try await source.read()
            guard reloaded.revision == 1,
                  reloaded.records.first?.title == "Self-test note",
                  reloaded.search("round-trip").count == 1 else {
                return .init(ok: false, summary: "INTEL round-trip mismatch")
            }

            // 5) Fail-closed: a stale expected-revision contribute is a conflict.
            var staleRejected = false
            let dup = NRIntelligenceRecord(id: UUID(), kind: .knowledge, revision: 1,
                title: "stale", content: "stale", related: [], provenance: "intelligence self-test")
            do { _ = try reloaded.applying([dup], expectedRevision: 0) }
            catch NRIntelligenceError.conflict { staleRejected = true }
            guard staleRejected else { return .init(ok: false, summary: "INTEL stale CAS not rejected") }

            // 6) Fail-closed: a commit against a stale base snapshot is a conflict.
            var staleCommitRejected = false
            let next = try reloaded.applying([dup], expectedRevision: reloaded.revision)
            do { try await source.commit(next, replacing: current) }  // `current` is the stale rev-0 base
            catch NRIntelligenceError.conflict { staleCommitRejected = true }
            guard staleCommitRejected else { return .init(ok: false, summary: "INTEL stale commit not rejected") }

            return .init(ok: true, summary: "INTEL PASS retrieve+contribute+sync")
        } catch {
            return .init(ok: false, summary: "INTEL error \(error)")
        }
        #else
        return .init(ok: false, summary: "INTEL simulator only")
        #endif
    }
}
#endif
