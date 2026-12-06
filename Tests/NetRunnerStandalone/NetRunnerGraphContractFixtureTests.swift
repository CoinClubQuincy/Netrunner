import Foundation

// Shared plan contract: the phone (this Swift source) and NetRunner Desktop
// (Desktop/src/contracts/graph.ts) must agree on every fixture in Docs/contracts/fixtures/.
// valid-*.json must decode and validate; invalid-*.json must fail to decode or validate.
// The desktop runs the same fixtures in Desktop/src/contracts/graph.test.ts.

@main
enum NetRunnerGraphContractFixtureTests {
    static func main() throws {
        let dir = URL(fileURLWithPath: "Docs/contracts/fixtures", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        guard names.contains(where: { $0.hasPrefix("valid-") }), names.contains(where: { $0.hasPrefix("invalid-") }) else {
            fatalError("shared fixtures missing")
        }
        for name in names {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            let accepted: Bool
            do {
                let graph = try JSONDecoder().decode(NetRunnerGoalGraph.self, from: data)
                try graph.validate()
                // A valid graph must survive Swift's own encode/decode unchanged.
                let again = try JSONDecoder().decode(NetRunnerGoalGraph.self, from: JSONEncoder().encode(graph))
                guard again == graph else { fatalError("round trip changed " + name) }
                accepted = true
            } catch {
                accepted = false
            }
            let expected = name.hasPrefix("valid-")
            guard accepted == expected else { fatalError((expected ? "rejected " : "accepted ") + name) }
            print("PASS: shared fixture " + name)
        }
    }
}
