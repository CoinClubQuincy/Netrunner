import Foundation

@main struct NetRunnerIntelligenceTests {
    static func main() async throws {
        let id = UUID(), rid = UUID()
        let empty = NRIntelligenceSnapshot(schema: 1, objectID: id, revision: 0, records: [])
        let r = NRIntelligenceRecord(id: rid, kind: .cyberdeck, revision: 1, title: "Build", content: "Review evidence", related: [], provenance: "owner")
        let first = try empty.applying([r], expectedRevision: 0)
        precondition(first.projection(.cyberdeck) == [r])
        precondition(first.projection(.quickhack).isEmpty)
        precondition(first.search("evidence") == [r])
        do { _ = try first.applying([r], expectedRevision: 0); fatalError("stale write") } catch NRIntelligenceError.conflict {}
        do { _ = try first.applying([r], expectedRevision: 1); fatalError("stale record") } catch NRIntelligenceError.conflict {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(empty).write(to: url)
        let source = NRLocalIntelligenceSource(url: url, objectID: id)
        try await source.commit(first, replacing: empty)
        let read = try await source.read()
        precondition(read == first)
        do { try await source.commit(first, replacing: empty); fatalError("duplicate write") } catch NRIntelligenceError.conflict {}
        let wrong = NRLocalIntelligenceSource(url: url, objectID: UUID())
        do { _ = try await wrong.read(); fatalError("wrong object") } catch NRIntelligenceError.wrongObject {}
        let duplicate = NRIntelligenceSnapshot(schema: 1, objectID: id, revision: 1, records: [r,r])
        do { try duplicate.validate(); fatalError("duplicate ID") } catch NRIntelligenceError.invalid {}
        print("Intelligence source checks passed")
    }
}
