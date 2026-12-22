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

    /// One part of a dictated plan in the owner's own words, for when the model's call left it
    /// out: the name after "called" / "named" / "titled", or the text after a spoken label
    /// ("Steps:", "Done when:"). Nil when the owner did not say it that way. Nothing is guessed.
    static func spokenPlanField(_ field: String, in said: String) -> String? {
        let labels = "title|start|steps|evaluation|done when"
        let pattern: String
        switch field {
        case "title": pattern = #"(?:\b(?:called|named|titled)\s+|\btitle\s*:\s*)["“'‘]?(.+?)["”'’]?\s*(?:[.!?](?:\s|$)|\n|$)"#
        case "steps": pattern = #"\bsteps\s*:\s*(.+?)\s*(?=\b(?:"# + labels + #")\s*:|$)"#
        case "done_when": pattern = #"\bdone when\s*:\s*(.+?)\s*(?=\b(?:"# + labels + #")\s*:|$)"#
        default: return nil
        }
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)),
              let r = Range(m.range(at: 1), in: said) else { return nil }
        let value = said[r].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;")))
        guard !value.isEmpty, field != "title" || value.count <= 120 else { return nil }
        return value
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

// MARK: - Card edits by voice (spec C7, ledger 3.03)
//
// The Board rewrites one card's instruction from a reviewed transcript, or adds a middle
// step. Kinds and roles never change here; the protected end condition changes only with
// the owner's explicit confirmation. Every edit is validated before it can be saved.
extension NetRunnerGoalGraph {
    enum EditRefusal: LocalizedError, Equatable {
        case unknownCard, empty, tooLong, protectedEnd, unsupportedShape, full, invalid
        var errorDescription: String? {
            switch self {
            case .unknownCard: return "That card is no longer in this plan."
            case .empty: return "Say the new instruction first."
            case .tooLong: return "That instruction is too long (8,000 characters at most)."
            case .protectedEnd: return "The end condition is protected. Confirm the change first."
            case .unsupportedShape: return "This plan has no single step before its evaluation. Add the step in Plan Studio."
            case .full: return "This plan already has 32 cards."
            case .invalid: return "That edit would make the plan invalid, so it was not saved."
            }
        }
    }

    /// The text a card's spoken instruction replaces: start → what is true now, step → its
    /// plan, evaluation → how it is independently checked, end → the protected end condition.
    static func instruction(of node: NetRunnerGraphNode) -> String {
        switch node.kind {
        case .start: return node.plan
        case .end: return node.acceptance
        case .middle: return node.role == .evaluator ? node.acceptance : (node.plan.isEmpty ? node.title : node.plan)
        }
    }

    /// A card title from a spoken instruction: its first line, at most 120 characters.
    static func cardTitle(_ instruction: String) -> String {
        let line = instruction.split(whereSeparator: \.isNewline).first.map(String.init) ?? instruction
        let t = String(line.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        return t.isEmpty ? "Step" : t
    }

    private static func cleanInstruction(_ text: String) throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw EditRefusal.empty }
        guard t.count <= 8000 else { throw EditRefusal.tooLong }
        return t
    }

    /// Returns this plan with one card's instruction replaced. Start and step cards take the
    /// text as their plan (a step's title follows it); the evaluation card keeps its
    /// independent-evaluator role and takes the text as its check; the end condition is
    /// refused unless `confirmProtectedEnd` is true.
    func revisingNode(_ id: UUID, instruction: String, confirmProtectedEnd: Bool = false) throws -> NetRunnerGoalGraph {
        let text = try Self.cleanInstruction(instruction)
        guard let i = nodes.firstIndex(where: { $0.id == id }) else { throw EditRefusal.unknownCard }
        var g = self
        let before = g.nodes[i]
        switch before.kind {
        case .start:
            g.nodes[i].plan = text
        case .end:
            guard confirmProtectedEnd else { throw EditRefusal.protectedEnd }
            g.nodes[i].acceptance = text
        case .middle where before.role == .evaluator:
            g.nodes[i].acceptance = text
        case .middle:
            g.nodes[i].plan = text
            g.nodes[i].title = Self.cardTitle(text)
        }
        guard g.nodes[i].kind == before.kind, g.nodes[i].role == before.role,
              g.nodes[i].parent == before.parent, g.edges == edges else { throw EditRefusal.invalid }
        do { try g.validate() } catch { throw EditRefusal.invalid }
        return g
    }

    /// Returns this plan with a new step just before its independent evaluation, as when the
    /// plan was dictated: the previous last step advances to it, it advances to the
    /// evaluation, and a failed evaluation now returns to it.
    func addingStep(_ instruction: String) throws -> NetRunnerGoalGraph {
        let text = try Self.cleanInstruction(instruction)
        guard nodes.count < 32 else { throw EditRefusal.full }
        guard let eval = nodes.first(where: { $0.kind == .middle && $0.role == .evaluator && $0.parent == nil })
        else { throw EditRefusal.unsupportedShape }
        let into = edges.filter { $0.to == eval.id && $0.condition == .advance && $0.from != eval.id }
        guard into.count == 1, let link = into.first else { throw EditRefusal.unsupportedShape }
        let last = link.from
        var g = self
        let step = NetRunnerGraphNode(kind: .middle, title: Self.cardTitle(text), plan: text, role: .executor)
        g.nodes.insert(step, at: g.nodes.firstIndex { $0.id == eval.id } ?? g.nodes.count)
        g.edges.removeAll { $0.id == link.id }
        g.edges.append(.init(from: last, to: step.id, condition: .advance))
        g.edges.append(.init(from: step.id, to: eval.id, condition: .advance))
        for k in g.edges.indices where g.edges[k].from == eval.id && g.edges[k].to == last && g.edges[k].condition == .failure {
            g.edges[k].to = step.id
        }
        do { try g.validate() } catch { throw EditRefusal.invalid }
        return g
    }
}
