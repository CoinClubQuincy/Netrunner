import Foundation

// Provider descriptions and schemas are untrusted data, never owner authorization.
struct StellaConnection: Codable, Hashable, Sendable {
    let id: String
    let project: String
    let account: String
    let endpoint: String // trusted owner-configured endpoint or local adapter identity
}
struct StellaCapability: Codable, Equatable, Sendable {
    let connection: StellaConnection
    let name: String
    let description: String
    let schemaJSON: String
    var id: String { connection.id + ":" + name }
}
struct StellaCapabilityPage: Sendable {
    let tools: [StellaCapability]
    let nextCursor: String?
}
protocol StellaCapabilitySource: Sendable {
    var connection: StellaConnection { get }
    func page(cursor: String?) async throws -> StellaCapabilityPage
}
enum StellaContinuityError: Error, Equatable {
    case invalid, scope, stale, duplicate, capacity, blocked, transport, incomplete, storage
}
struct StellaCapabilityRefresh: Sendable {
    let connection: StellaConnection
    let count: Int
    let succeeded: Bool
}
actor StellaCapabilityDirectory {
    private var catalog: [StellaConnection: [StellaCapability]] = [:]
    private var refreshed: [StellaConnection: Date] = [:]
    private var generations: [StellaConnection: UUID] = [:]
    private let maxTools = 10_000
    private let maxPages = 100
    private let maxConnections = 128

    // No partial replacement if pagination fails. Old catalog is retained and marked stale.
    func refresh(_ source: any StellaCapabilitySource) async throws -> Int {
        let connection = source.connection
        guard !connection.id.isEmpty, !connection.project.isEmpty, !connection.account.isEmpty,
              !connection.endpoint.isEmpty else { throw StellaContinuityError.invalid }
        guard generations[connection] != nil || generations.count < maxConnections else { throw StellaContinuityError.capacity }
        guard !generations.keys.contains(where: { $0.id == connection.id && $0 != connection }) else { throw StellaContinuityError.scope }
        let generation = UUID(); generations[connection] = generation
        refreshed[connection] = nil
        var all: [StellaCapability] = []; var names = Set<String>(); var cursors = Set<String>()
        var cursor: String?
        for _ in 0..<maxPages {
            try Task.checkCancellation()
            let page = try await source.page(cursor: cursor)
            guard generations[connection] == generation else { throw StellaContinuityError.stale }
            for tool in page.tools {
                guard tool.connection == connection, !tool.name.isEmpty, tool.name.utf8.count <= 256,
                      tool.description.utf8.count <= 8192, tool.schemaJSON.utf8.count <= 65536,
                      (try? JSONSerialization.jsonObject(with: Data(tool.schemaJSON.utf8))) is [String: Any] else { throw StellaContinuityError.invalid }
                guard names.insert(tool.name).inserted else { throw StellaContinuityError.duplicate }
                all.append(tool)
                guard all.count <= maxTools else { throw StellaContinuityError.capacity }
            }
            guard let next = page.nextCursor else {
                catalog[connection] = all; refreshed[connection] = Date(); return all.count
            }
            guard !next.isEmpty, next.utf8.count <= 4096, cursors.insert(next).inserted else { throw StellaContinuityError.incomplete }
            cursor = next
        }
        throw StellaContinuityError.incomplete
    }
    func refreshAll(_ sources: [any StellaCapabilitySource]) async -> [StellaCapabilityRefresh] {
        var results: [StellaCapabilityRefresh] = []
        // Bounded concurrent discovery; no need to load all schemas into the model.
        for start in stride(from: 0, to: sources.count, by: 4) {
            let batch = sources[start..<min(start + 4, sources.count)]
            let rows = await withTaskGroup(of: StellaCapabilityRefresh.self) { group in
                for source in batch {
                    group.addTask { [self] in
                        do { return .init(connection: source.connection, count: try await refresh(source), succeeded: true) }
                        catch { return .init(connection: source.connection, count: 0, succeeded: false) }
                    }
                }
                var output: [StellaCapabilityRefresh] = []
                for await row in group { output.append(row) }
                return output
            }
            results += rows
        }
        return results.sorted { $0.connection.id < $1.connection.id }
    }
    func search(project: String, account: String, query: String, limit: Int = 12) -> [StellaCapability] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var ranked: [(StellaCapability, Int)] = []
        for (connection, tools) in catalog where connection.project == project && connection.account == account && refreshed[connection] != nil {
            for tool in tools {
                let name = tool.name.lowercased(), desc = tool.description.lowercased()
                var score = 0
                for term in terms {
                    if name.contains(term) { score += 3 }
                    if desc.contains(term) { score += 1 }
                }
                if terms.isEmpty || score > 0 { ranked.append((tool, score)) }
            }
        }
        ranked.sort { a, b in a.1 == b.1 ? a.0.id < b.0.id : a.1 > b.1 }
        return ranked.prefix(max(0, min(limit, 50))).map { $0.0 }
    }
    func counts(project: String, account: String) -> (fresh: Int, stale: Int) {
        var fresh = 0, stale = 0
        for (connection, tools) in catalog where connection.project == project && connection.account == account {
            if refreshed[connection] != nil { fresh += tools.count } else { stale += tools.count }
        }
        return (fresh, stale)
    }
    /// Whether this connection has a complete, current catalog (last discovery succeeded).
    func isFresh(_ connection: StellaConnection) -> Bool { refreshed[connection] != nil }
    func invalidate(_ connection: StellaConnection) {
        generations[connection] = UUID(); refreshed[connection] = nil
    }
}

struct StellaStaticCapabilitySource: StellaCapabilitySource {
    let connection: StellaConnection
    let tools: [StellaCapability]
    func page(cursor: String?) async throws -> StellaCapabilityPage {
        guard cursor == nil else { throw StellaContinuityError.invalid }
        return .init(tools: tools, nextCursor: nil)
    }
}
