import Foundation

@main
enum NetRunnerGraphExecutorTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-exec-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var graph = NetRunnerGoalGraph.initial(title: "Ship feature")
        graph.nodes[3].acceptance = "tests pass"
        let start = graph.nodes[0].id, exec = graph.nodes[1].id, eval = graph.nodes[2].id, end = graph.nodes[3].id

        // 1. Evaluation fails once, loops back to execution, then passes.
        var evalCalls = 0
        let run1 = try NetRunnerGraphRun(graph: graph, logURL: dir.appendingPathComponent("r1.jsonl"))
        let status1 = await run1.execute(run: { node in
            if node.id == eval { evalCalls += 1; return .init(outcome: evalCalls >= 2 ? .success : .failure, evidence: "eval \(evalCalls)") }
            return .init(outcome: .success, evidence: node.title)
        }, check: { _ in .init(outcome: .success, evidence: "end met") })
        require(status1 == .accepted, "run reaches accepted end condition")
        require(run1.state.route == [start, exec, eval, exec, eval, end], "failed evaluation re-enters execution (actual traversal order)")
        require(run1.state.visits[exec] == 2, "visit counts per card")

        // 2. Persistence: reopen the log, same state.
        let reopened = try NetRunnerGraphRun(graph: graph, logURL: dir.appendingPathComponent("r1.jsonl"))
        require(reopened.state == run1.state, "state rebuilt identically from durable events")

        // 3. End check keeps failing: reassess loop bounded by budget.
        let run3 = try NetRunnerGraphRun(graph: graph, budget: .init(maxVisits: 40, maxLoops: 2), logURL: dir.appendingPathComponent("r3.jsonl"))
        let status3 = await run3.execute(run: { _ in .init(outcome: .success, evidence: "ok") },
                                         check: { _ in .init(outcome: .failure, evidence: "not yet") })
        require(status3 == .budgetExhausted && run3.state.loops == 2, "reassess loops stop at loop budget")
        let run3b = try NetRunnerGraphRun(graph: graph, budget: .init(maxVisits: 5, maxLoops: 9), logURL: dir.appendingPathComponent("r3b.jsonl"))
        require(await run3b.execute(run: { _ in .init(outcome: .success, evidence: "") }, check: { _ in .init(outcome: .failure, evidence: "") }) == .budgetExhausted,
                "visit budget stops the run")

        // 4. Crash mid-attempt: unknown outcome is not re-run unless idempotent.
        let url4 = dir.appendingPathComponent("r4.jsonl")
        let run4 = try NetRunnerGraphRun(graph: graph, logURL: url4)
        struct Crash: Error {}
        var sideEffects = 0
        _ = await run4.execute(run: { node in
            if node.id == exec { sideEffects += 1; throw Crash() }
            return .init(outcome: .success, evidence: "")
        }, check: { _ in .init(outcome: .success, evidence: "") })
        // Simulate a real crash: truncate the log after the exec attemptStarted.
        let lines = try String(contentsOf: url4, encoding: .utf8).split(separator: "\n")
        let cut = lines.firstIndex { $0.contains("\"attemptStarted\"") && $0.contains(exec.uuidString) }!
        try (lines[...cut].joined(separator: "\n") + "\n").write(to: url4, atomically: true, encoding: .utf8)
        let run4b = try NetRunnerGraphRun(graph: graph, logURL: url4)
        require(run4b.state.status == .reconcileRequired && run4b.state.pendingAttempt == exec, "interrupted attempt is detected after restart")
        let blocked = await run4b.execute(run: { _ in sideEffects += 1; return .init(outcome: .success, evidence: "") },
                                          check: { _ in .init(outcome: .success, evidence: "") })
        require(blocked == .reconcileRequired && sideEffects == 1, "non-idempotent node is not re-run blindly")
        run4b.reconcile(.init(outcome: .success, evidence: "checked: effect present"))
        let after = await run4b.execute(run: { _ in .init(outcome: .success, evidence: "") }, check: { _ in .init(outcome: .success, evidence: "") })
        require(after == .accepted && sideEffects == 1, "reconciled run continues without duplicate side effect")

        // 5. Changing the approved end condition mid-run is refused.
        let url5 = dir.appendingPathComponent("r5.jsonl")
        _ = try NetRunnerGraphRun(graph: graph, logURL: url5)
        var weakened = graph
        weakened.nodes[3].acceptance = "anything goes"
        let run5 = try NetRunnerGraphRun(graph: weakened, logURL: url5)
        require(run5.state.status == .endConditionChanged, "weakened end condition stops the run")

        // 6. No route for an outcome blocks instead of guessing.
        var linear = NetRunnerGoalGraph.initial(title: "Linear")
        linear.edges.removeAll { $0.condition == .failure }
        let run6 = try NetRunnerGraphRun(graph: linear, logURL: dir.appendingPathComponent("r6.jsonl"))
        let s6 = await run6.execute(run: { n in .init(outcome: n.kind == .middle && n.role == .evaluator ? .failure : .success, evidence: "") },
                                    check: { _ in .init(outcome: .success, evidence: "") })
        require(s6 == .blocked, "missing failure route blocks")

        // 7. Corrupt log refused.
        let url7 = dir.appendingPathComponent("r7.jsonl")
        try "garbage\n".write(to: url7, atomically: true, encoding: .utf8)
        do { _ = try NetRunnerGraphRun(graph: graph, logURL: url7); require(false, "corrupt") }
        catch let e as NetRunnerGraphRun.RunError { require(e == .logCorrupt, "corrupt event log refused") }

        // Step mode (Board): owner verdicts drive the same durable log.
        let stepURL = dir.appendingPathComponent("step.jsonl")
        let step = try NetRunnerGraphRun(graph: graph, logURL: stepURL)
        require(step.cards.isEmpty, "fresh run: every card waiting")
        require(step.beginNextAttempt()?.id == start && step.cards[start]?.status == .running, "step starts current card as running")
        require(step.beginNextAttempt() == nil, "no second attempt while one awaits a result")
        step.reconcile(.init(outcome: .success, evidence: "owner: passed"))
        require(step.cards[start]?.status == .passed && step.state.current == exec, "passed verdict advances to next card")
        _ = step.beginNextAttempt(); step.reconcile(.init(outcome: .success, evidence: "built"))
        _ = step.beginNextAttempt(); step.reconcile(.init(outcome: .failure, evidence: "owner: tests red"))
        require(step.cards[eval]?.status == .failed && step.cards[eval]?.evidence == "owner: tests red" && step.state.current == exec,
                "failed verdict shows on card and loops back")
        _ = step.beginNextAttempt()
        let resumed = try NetRunnerGraphRun(graph: graph, logURL: stepURL)
        require(resumed.cards[exec]?.status == .running && resumed.cards[exec]?.visits == 2 && resumed.state.status == .reconcileRequired,
                "awaiting card survives relaunch with visit count")
        resumed.reconcile(.init(outcome: .success, evidence: "rebuilt"))
        _ = resumed.beginNextAttempt(); resumed.reconcile(.init(outcome: .success, evidence: "green"))
        _ = resumed.beginNextAttempt(); resumed.reconcile(.init(outcome: .success, evidence: "end met"))
        require(resumed.state.status == .accepted && resumed.cards[end]?.status == .accepted && resumed.beginNextAttempt() == nil,
                "accepted end card; finished run takes no more steps")

        print("Graph executor: \(passed) checks passed")
    }
}
