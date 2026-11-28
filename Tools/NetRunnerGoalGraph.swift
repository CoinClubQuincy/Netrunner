import Foundation

// A planning graph is intentionally distinct from the executable observation DAG.
// Directed cycles are permitted here; editing a graph grants no execution authority.
enum NetRunnerGraphRole: String, Codable, CaseIterable { case stella, planner, executor, evaluator, owner }
enum NetRunnerGraphKind: String, Codable, CaseIterable { case start, middle, end }
enum NetRunnerGraphCondition: String, Codable, CaseIterable { case advance, success, failure, dependency, reassess }
enum NetRunnerGraphState: String, Codable, CaseIterable { case draft, ready, active, blocked, accepted, rejected }

struct NetRunnerGraphNode: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: NetRunnerGraphKind
    var title: String
    var plan: String = ""
    var acceptance: String = ""
    var role: NetRunnerGraphRole = .owner
    var state: NetRunnerGraphState = .draft
    var parent: UUID? = nil
}
struct NetRunnerGraphEdge: Codable, Identifiable, Equatable {
    var id = UUID()
    var from: UUID
    var to: UUID
    var condition: NetRunnerGraphCondition
}
struct NetRunnerGoalGraph: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var nodes: [NetRunnerGraphNode]
    var edges: [NetRunnerGraphEdge]

    static func initial(title: String = "New goal graph") -> Self {
        let start = NetRunnerGraphNode(kind: .start, title: "Starting conditions", role: .planner)
        let middle = NetRunnerGraphNode(kind: .middle, title: "Execution plan", role: .executor)
        let evaluate = NetRunnerGraphNode(kind: .middle, title: "Independent evaluation", role: .evaluator)
        let end = NetRunnerGraphNode(kind: .end, title: "End conditions", role: .owner)
        return Self(title: title, nodes: [start, middle, evaluate, end], edges: [
            .init(from: start.id, to: middle.id, condition: .advance),
            .init(from: middle.id, to: evaluate.id, condition: .advance),
            .init(from: evaluate.id, to: end.id, condition: .success),
            .init(from: evaluate.id, to: middle.id, condition: .failure),
            .init(from: end.id, to: start.id, condition: .reassess)
        ])
    }

    enum Invalid: LocalizedError {
        case graph
        var errorDescription: String? { "Invalid graph: check anchors, limits, links and parent relationships." }
    }
    func validate() throws {
        let ids = Set(nodes.map(\.id))
        guard (2...32).contains(nodes.count), edges.count <= 128,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 120,
              ids.count == nodes.count, Set(edges.map(\.id)).count == edges.count,
              nodes.filter({ $0.kind == .start }).count == 1,
              nodes.filter({ $0.kind == .end }).count == 1 else { throw Invalid.graph }
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for node in nodes {
            guard !node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  node.title.count <= 120, node.plan.count <= 8000, node.acceptance.count <= 8000,
                  node.parent == nil || node.kind == .middle else { throw Invalid.graph }
            var visited: Set<UUID> = [node.id]
            var parent = node.parent
            while let p = parent {
                guard visited.insert(p).inserted, let owner = map[p], owner.kind == .middle else { throw Invalid.graph }
                parent = owner.parent
            }
        }
        var edgeKeys = Set<String>()
        for e in edges {
            guard ids.contains(e.from), ids.contains(e.to),
                  edgeKeys.insert(e.from.uuidString + e.to.uuidString + e.condition.rawValue).inserted
            else { throw Invalid.graph }
        }
    }
    mutating func removeNode(_ id: UUID) throws {
        guard nodes.first(where: { $0.id == id })?.kind == .middle,
              !nodes.contains(where: { $0.parent == id }) else { throw Invalid.graph }
        nodes.removeAll { $0.id == id }
        edges.removeAll { $0.from == id || $0.to == id }
    }
}
