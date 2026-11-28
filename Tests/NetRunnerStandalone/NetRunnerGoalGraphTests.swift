import Foundation

@main
enum NetRunnerGoalGraphTests {
    static func check(_ value: Bool, _ label: String) {
        guard value else { fatalError(label) }
        print("PASS: " + label)
    }
    static func reject(_ graph: NetRunnerGoalGraph, _ label: String) {
        do { try graph.validate(); fatalError("Expected rejection: " + label) }
        catch { print("PASS: " + label) }
    }
    static func main() throws {
        let graph = NetRunnerGoalGraph.initial()
        try graph.validate()
        check(graph.nodes.count == 4 && graph.edges.count == 5, "initial circular template")
        let start = graph.nodes[0], middle = graph.nodes[1], end = graph.nodes[3]
        check(graph.edges.contains { $0.from == end.id && $0.to == start.id && $0.condition == .reassess }, "end to start feedback")
        var nested = graph
        let child = NetRunnerGraphNode(kind: .middle, title: "Nested", parent: middle.id)
        nested.nodes.append(child)
        nested.edges.append(.init(from: middle.id, to: child.id, condition: .advance))
        nested.edges.append(.init(from: child.id, to: middle.id, condition: .failure))
        try nested.validate()
        let decoded = try JSONDecoder().decode(NetRunnerGoalGraph.self, from: JSONEncoder().encode(nested))
        check(decoded == nested, "nested cyclic graph round trip")
        var broken = nested
        broken.nodes[1].parent = child.id
        reject(broken, "parent recursion must be acyclic")
        broken = graph
        broken.edges.append(.init(from: UUID(), to: end.id, condition: .advance))
        reject(broken, "dangling edge")
        broken = graph
        broken.edges.append(.init(from: graph.edges[0].from, to: graph.edges[0].to, condition: graph.edges[0].condition))
        reject(broken, "duplicate directed conditional edge")
        broken = graph
        broken.nodes.removeFirst()
        reject(broken, "missing start anchor")
        broken = graph
        broken.nodes.append(.init(kind: .end, title: "Second end"))
        reject(broken, "duplicate end anchor")
        broken = graph
        broken.nodes.append(.init(kind: .middle, title: "Invalid parent", parent: start.id))
        reject(broken, "anchor cannot be parent of a nested plan")
        do { try nested.removeNode(middle.id); fatalError("Parent removed") }
        catch { print("PASS: parent with children protected") }
        try nested.removeNode(child.id)
        check(!nested.edges.contains { $0.from == child.id || $0.to == child.id }, "remove child clears edges")
        try nested.validate()
        do { try nested.removeNode(start.id); fatalError("Anchor removed") }
        catch { print("PASS: start anchor protected") }
    }
}
