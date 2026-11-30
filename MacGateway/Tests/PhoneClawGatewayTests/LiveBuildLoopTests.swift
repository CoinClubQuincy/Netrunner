import XCTest
@testable import PhoneClawGateway

/// Opt-in live check (NETRUNNER_LIVE_CLAUDE=1): the real plan runner drives real Claude Code
/// through the gateway's own provider code path on a scratch package. Build edits code in a
/// registered build workspace, an independent evaluator session verifies with tests, a failed
/// evaluation returns to the middle plan, and the run ends only at the protected end condition.
final class LiveBuildLoopTests: XCTestCase {
    func testLiveRecursiveBuildLoop() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NETRUNNER_LIVE_CLAUDE"] == "1", "live Claude Code test is opt-in")
        let evidence = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NETRUNNER_EVIDENCE_DIR"]
                           ?? FileManager.default.temporaryDirectory.appendingPathComponent("nr-build-loop-" + UUID().uuidString).path)
        let ws = evidence.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: ws.appendingPathComponent("Sources/Slug"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ws.appendingPathComponent("Tests/SlugTests"), withIntermediateDirectories: true)
        try """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Slug", targets: [.target(name: "Slug"), .testTarget(name: "SlugTests", dependencies: ["Slug"])])
        """.write(to: ws.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "public func slugify(_ text: String) -> String { text }\n"
            .write(to: ws.appendingPathComponent("Sources/Slug/Slug.swift"), atomically: true, encoding: .utf8)
        try """
        import XCTest
        @testable import Slug
        final class SlugTests: XCTestCase {
            func testBasic() { XCTAssertEqual(slugify("Hello World!"), "hello-world") }
            func testCollapse() { XCTAssertEqual(slugify("  --Hello,   World!--  "), "hello-world") }
        }
        """.write(to: ws.appendingPathComponent("Tests/SlugTests/SlugTests.swift"), atomically: true, encoding: .utf8)

        let wsPath = ws.resolvingSymlinksInPath().path
        let provider = ClaudeCodeSessionProvider(id: "claude", command: "claude", buildRoots: [wsPath], permittedCommands: ["swift test", "swift build"])

        var g = NetRunnerGoalGraph.initial(title: "Slug library")
        g.nodes[0].plan = "Run swift test and report which tests fail right now. Do not change anything."
        g.nodes[0].acceptance = "The current failing tests are named from an actual swift test run."
        g.nodes[1].plan = "Implement slugify(_:) in Sources/Slug/Slug.swift so the tests in Tests/SlugTests pass. Run swift test to confirm."
        g.nodes[1].acceptance = "swift test passes."
        g.nodes[2].plan = "Independently verify the implementation in Sources/Slug/Slug.swift. Run swift test and read the code."
        g.nodes[2].acceptance = "swift test passes AND by reading the code, accented letters are folded to ASCII (slugify(\"Café Déjà\") would return \"cafe-deja\"). Fail if either is not true."
        g.nodes[3].acceptance = "swift test passes in the workspace and Sources/Slug/Slug.swift implements slugify without hard-coding the test strings."
        let execSession = UUID().uuidString.lowercased(), evalSession = UUID().uuidString.lowercased()
        var transcript = ""

        func ask(_ prompt: String, mode: ClaudeWorkMode, session: String) async throws -> String {
            var json: [String: Any] = ["model": "claude-code", "messages": [["role": "user", "content": prompt]],
                                       "netrunner_session": session, "netrunner_mode": mode.rawValue,
                                       "netrunner_workdir": wsPath, "netrunner_operations": ["swift test", "swift build"]]
            json["stream"] = true
            let body = try JSONSerialization.data(withJSONObject: json)
            let collector = Collector()
            try await provider.chat(model: "claude-code", body: body) { collector.feed($0) }
            if ClaudeCodeSessionProvider.known(session) == false { ClaudeCodeSessionProvider.remember(session) }
            return collector.text
        }

        let run = try NetRunnerGraphRun(graph: g, budget: .init(maxVisits: 12, maxLoops: 3), logURL: evidence.appendingPathComponent("run.jsonl"))
        let status = await run.execute(run: { node in
            let visit = (run.cards[node.id]?.visits ?? 1)
            let prior = run.events.last(where: { $0.kind == .attemptFinished && $0.result?.outcome == .failure })?.result?.evidence
            let prompt = NetRunnerCardDispatch.prompt(graph: g, node: node, visit: visit, priorFailure: prior)
            let mode: ClaudeWorkMode = node.role == .executor ? .build : .evaluate
            let reply = try await ask(prompt, mode: mode, session: node.role == .executor ? execSession : evalSession)
            transcript += "\n\n===== \(node.title) [\(mode.rawValue)] visit \(visit)\n--- prompt\n\(prompt)\n--- reply\n\(reply)"
            guard let result = NetRunnerCardDispatch.result(from: reply) else { throw NSError(domain: "no RESULT line", code: 1) }
            return result
        }, check: { node in
            let prompt = NetRunnerCardDispatch.prompt(graph: g, node: node, visit: 1, priorFailure: nil)
            let reply = try await ask(prompt, mode: .evaluate, session: evalSession)
            transcript += "\n\n===== \(node.title) [evaluate]\n--- prompt\n\(prompt)\n--- reply\n\(reply)"
            guard let result = NetRunnerCardDispatch.result(from: reply) else { throw NSError(domain: "no RESULT line", code: 1) }
            return result
        })
        try transcript.write(to: evidence.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        let source = (try? String(contentsOf: ws.appendingPathComponent("Sources/Slug/Slug.swift"), encoding: .utf8)) ?? ""
        let summary = "status=\(status.rawValue) route=\(run.state.route.compactMap { id in g.nodes.first { $0.id == id }?.title }) loops=\(run.state.loops) visits=\(run.state.totalVisits)\n\n\(source)"
        try summary.write(to: evidence.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        print(summary)
        XCTAssertEqual(status, .accepted, "run must end at the protected end condition; see \(evidence.path)")
        XCTAssertNotEqual(source, "public func slugify(_ text: String) -> String { text }\n", "build mode changed real code")
    }
}

final class Collector: @unchecked Sendable {
    private var buffer = ""
    private(set) var text = ""
    private let lock = NSLock()
    func feed(_ chunk: String) {
        lock.lock(); defer { lock.unlock() }
        buffer += chunk
        while let r = buffer.range(of: "\n") {
            let line = String(buffer[..<r.lowerBound]); buffer.removeSubrange(..<r.upperBound)
            guard line.hasPrefix("data: "), let d = line.dropFirst(6).data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let c = (j["choices"] as? [[String: Any]])?.first, let delta = c["delta"] as? [String: Any],
                  let t = delta["content"] as? String else { continue }
            text += t
        }
    }
}
