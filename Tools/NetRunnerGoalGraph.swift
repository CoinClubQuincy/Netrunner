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

extension NetRunnerGoalGraph {
    /// Splits a spoken list of steps ("first ..., then ...; finally ...") into card titles.
    static func spokenSteps(_ text: String) -> [String] {
        var t = text
        for sep in ["\n", ";", " then ", " and then ", " after that ", " finally "] {
            t = t.replacingOccurrences(of: sep, with: "\u{1E}", options: .caseInsensitive)
        }
        return t.split(separator: "\u{1E}").map {
            $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.")))
        }
        .map { s in ["first ", "then ", "next "].reduce(s) { $0.lowercased().hasPrefix($1) ? String($0.dropFirst($1.count)) : $0 } }
        .filter { !$0.isEmpty }
        .map { String($0.prefix(120)) }
    }

    /// A plan dictated to Stella: starting conditions, ordered middle plans, an independent
    /// evaluation and protected end conditions. Failed evaluation returns to the last step;
    /// a failed end check reassesses from the start.
    static func spoken(title: String, start: String, steps: [String], evaluation: String, doneWhen: String) throws -> NetRunnerGoalGraph {
        let cleanSteps = Array(steps.prefix(12))
        guard !cleanSteps.isEmpty, !doneWhen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.graph }
        let startNode = NetRunnerGraphNode(kind: .start, title: "Starting conditions", plan: start, acceptance: "Current state recorded from evidence.", role: .planner)
        let middles = cleanSteps.map { NetRunnerGraphNode(kind: .middle, title: $0, plan: $0, role: .executor) }
        let evalNode = NetRunnerGraphNode(kind: .middle, title: "Independent evaluation", plan: "Verify the work independently with evidence.",
                                          acceptance: evaluation.isEmpty ? doneWhen : evaluation, role: .evaluator)
        let end = NetRunnerGraphNode(kind: .end, title: "End conditions", acceptance: doneWhen, role: .owner)
        var edges: [NetRunnerGraphEdge] = []
        let chain = [startNode] + middles + [evalNode]
        for (a, b) in zip(chain, chain.dropFirst()) { edges.append(.init(from: a.id, to: b.id, condition: .advance)) }
        edges.append(.init(from: evalNode.id, to: end.id, condition: .success))
        edges.append(.init(from: evalNode.id, to: middles.last!.id, condition: .failure))
        edges.append(.init(from: end.id, to: startNode.id, condition: .reassess))
        let g = NetRunnerGoalGraph(title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
                                   nodes: [startNode] + middles + [evalNode, end], edges: edges)
        try g.validate()
        return g
    }
}
