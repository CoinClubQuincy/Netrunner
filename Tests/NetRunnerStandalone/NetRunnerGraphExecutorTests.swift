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
        // Same plan id and text but rebuilt with fresh card ids: the log cannot be replayed onto it.
        var rebuilt = NetRunnerGoalGraph.initial(title: "Ship feature")
        rebuilt.id = graph.id
        rebuilt.nodes[3].acceptance = graph.nodes[3].acceptance
        var refusedRebuilt = false
        do { _ = try NetRunnerGraphRun(graph: rebuilt, logURL: dir.appendingPathComponent("r1.jsonl")) }
        catch NetRunnerGraphRun.RunError.graphMismatch { refusedRebuilt = true }
        require(refusedRebuilt, "log is refused for a plan rebuilt with different card ids (no silent mis-replay)")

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
        try run4b.reconcile(.init(outcome: .success, evidence: "checked: effect present"))
        let after = await run4b.execute(run: { _ in .init(outcome: .success, evidence: "") }, check: { _ in .init(outcome: .success, evidence: "") })
        require(after == .accepted && sideEffects == 1, "reconciled run continues without duplicate side effect")

        // 4b. Step mode: "started, never sent" vs "sent, outcome unknown" survive a restart.
        let url4b = dir.appendingPathComponent("r4b.jsonl")
        do {
            let step = try NetRunnerGraphRun(graph: graph, logURL: url4b)
            _ = try step.beginNextAttempt()
            try step.reconcile(.init(outcome: .success, evidence: "start ok"))
            _ = try step.beginNextAttempt()   // Execution started, app killed before sending
        }
        let unsent = try NetRunnerGraphRun(graph: graph, logURL: url4b)
        require(unsent.state.pendingAttempt == exec && !unsent.state.pendingDispatched && unsent.state.pendingSends == 0,
                "after restart an attempt that never left the device is known to be unsent")
        try unsent.markDispatched(note: "test send")
        let sent = try NetRunnerGraphRun(graph: graph, logURL: url4b)
        require(sent.state.status == .reconcileRequired && sent.state.pendingDispatched && sent.state.pendingSends == 1,
                "after restart a sent attempt with no result is outcome-unknown, not unsent")
        try sent.reconcile(.init(outcome: .success, evidence: "transcript shows the work done"))
        require(!sent.state.pendingDispatched && sent.state.pendingAttempt == nil, "reconciling clears the sent marker")
        let idle = try NetRunnerGraphRun(graph: graph, logURL: dir.appendingPathComponent("r4c.jsonl"))
        var refusedIdle = false
        do { try idle.markDispatched() } catch { refusedIdle = true }
        require(refusedIdle, "nothing can be marked sent without a started attempt")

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
        require(try step.beginNextAttempt()?.id == start && step.cards[start]?.status == .running, "step starts current card as running")
        require(try step.beginNextAttempt() == nil, "no second attempt while one awaits a result")
        try step.reconcile(.init(outcome: .success, evidence: "owner: passed"))
        require(step.cards[start]?.status == .passed && step.state.current == exec, "passed verdict advances to next card")
        _ = try step.beginNextAttempt(); try step.reconcile(.init(outcome: .success, evidence: "built"))
        _ = try step.beginNextAttempt(); try step.reconcile(.init(outcome: .failure, evidence: "owner: tests red"))
        require(step.cards[eval]?.status == .failed && step.cards[eval]?.evidence == "owner: tests red" && step.state.current == exec,
                "failed verdict shows on card and loops back")
        _ = try step.beginNextAttempt()
        let resumed = try NetRunnerGraphRun(graph: graph, logURL: stepURL)
        require(resumed.cards[exec]?.status == .running && resumed.cards[exec]?.visits == 2 && resumed.state.status == .reconcileRequired,
                "awaiting card survives relaunch with visit count")
        try resumed.reconcile(.init(outcome: .success, evidence: "rebuilt"))
        _ = try resumed.beginNextAttempt(); try resumed.reconcile(.init(outcome: .success, evidence: "green"))
        _ = try resumed.beginNextAttempt(); try resumed.reconcile(.init(outcome: .success, evidence: "end met"))
        let resumedNext = try resumed.beginNextAttempt()
        require(resumed.state.status == .accepted && resumed.cards[end]?.status == .accepted && resumedNext == nil,
                "accepted end card; finished run takes no more steps")

        // Hardening (11-29 review).
        // a. Crash after an outcome is saved but before its edge: advance on resume, never re-run.
        let urlA = dir.appendingPathComponent("a.jsonl")
        let ra = try NetRunnerGraphRun(graph: graph, logURL: urlA)
        _ = try ra.beginNextAttempt(); try ra.reconcile(.init(outcome: .success, evidence: "baseline ok"))
        let la = try String(contentsOf: urlA, encoding: .utf8).split(separator: "\n")
        try (la.dropLast().joined(separator: "\n") + "\n").write(to: urlA, atomically: true, encoding: .utf8)
        let rb = try NetRunnerGraphRun(graph: graph, logURL: urlA)
        require(rb.state.unadvanced == start && rb.state.current == start, "lost edge detected after restart")
        require(try rb.beginNextAttempt()?.id == exec && rb.state.visits[start] == 1, "recorded outcome advanced, completed card not re-run")

        // b. Only a known failure is a failure; any other error is an unknown outcome.
        struct Disconnect: Error {}
        let rc = try NetRunnerGraphRun(graph: graph, logURL: dir.appendingPathComponent("c.jsonl"))
        let sc = await rc.execute(run: { n in if n.id == exec { throw Disconnect() }; return .init(outcome: .success, evidence: "") },
                                  check: { _ in .init(outcome: .success, evidence: "") })
        require(sc == .reconcileRequired && rc.state.pendingAttempt == exec && rc.cards[exec]?.status == .running,
                "unexpected error leaves the outcome unknown, not failed")
        var knownCalls = 0
        let rk = try NetRunnerGraphRun(graph: graph, logURL: dir.appendingPathComponent("k.jsonl"))
        let sk = await rk.execute(run: { n in
            if n.id == eval { knownCalls += 1; if knownCalls == 1 { throw NetRunnerKnownFailure(evidence: "3 tests red") } }
            return .init(outcome: .success, evidence: "ok")
        }, check: { _ in .init(outcome: .success, evidence: "met") })
        require(sk == .accepted && rk.state.loops == 1, "known failure follows the failure link")

        // c. One runner per log.
        let urlC = dir.appendingPathComponent("lock.jsonl")
        let owner = try NetRunnerGraphRun(graph: graph, logURL: urlC)
        let other = try NetRunnerGraphRun(graph: graph, logURL: urlC)
        var refused = false
        _ = await owner.execute(run: { _ in
            do { _ = try other.beginNextAttempt() } catch let e as NetRunnerGraphRun.RunError { refused = e == .busy }
            return .init(outcome: .success, evidence: "")
        }, check: { _ in .init(outcome: .success, evidence: "") })
        require(refused, "second runner on the same run is refused while one is active")

        // d. Feedback loops anywhere count, not just returns to the start card.
        let rd = try NetRunnerGraphRun(graph: graph, budget: .init(maxVisits: 40, maxLoops: 1), logURL: dir.appendingPathComponent("d.jsonl"))
        let sd = await rd.execute(run: { n in .init(outcome: n.id == eval ? .failure : .success, evidence: "") },
                                  check: { _ in .init(outcome: .success, evidence: "") })
        require(sd == .budgetExhausted && rd.state.loops == 1 && rd.state.visits[start] == 1, "evaluation-to-execution loops hit the loop budget")

        // e. A failed journal write stops the run.
        let urlE = dir.appendingPathComponent("e.jsonl")
        let re = try NetRunnerGraphRun(graph: graph, logURL: urlE)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: urlE.path)
        var threw = false
        do { _ = try re.beginNextAttempt() } catch { threw = (error as? NetRunnerGraphRun.RunError) == .journalWrite }
        require(threw && re.state.status == .journalFailed && re.cards.isEmpty, "unwritable journal fails closed, nothing recorded")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: urlE.path)

        // f. Full workflow: start, fail evaluation, revise the middle plan, go round again,
        //    verify the end condition, relaunch and recover the exact state without repeating work.
        let urlF = dir.appendingPathComponent("f.jsonl")
        let rf = try NetRunnerGraphRun(graph: graph, logURL: urlF)
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .success, evidence: "baseline recorded"))
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .success, evidence: "v1 built"))
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .failure, evidence: "eval: login broken"))
        var revised = graph
        revised.nodes[1].plan = "Fix login, then rebuild"
        try rf.update(graph: revised)
        require(rf.state.status == .running && rf.state.current == exec, "middle plan revised mid-run; run continues at execution")
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .success, evidence: "v2 built"))
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .success, evidence: "eval: all green"))
        _ = try rf.beginNextAttempt(); try rf.reconcile(.init(outcome: .success, evidence: "tests pass"))
        require(rf.state.status == .accepted && rf.state.route == [start, exec, eval, exec, eval, end] && rf.state.loops == 1,
                "revised plan reaches the verified end condition")
        let relaunched = try NetRunnerGraphRun(graph: revised, logURL: urlF)
        let relaunchedNext = try relaunched.beginNextAttempt()
        require(relaunched.state == rf.state && relaunched.cards == rf.cards && relaunchedNext == nil,
                "relaunch recovers the exact state and starts no further work")
        var weakenedEnd = revised
        weakenedEnd.nodes[3].acceptance = "close enough"
        let rg = try NetRunnerGraphRun(graph: revised, logURL: dir.appendingPathComponent("g.jsonl"))
        _ = try rg.beginNextAttempt()
        try rg.update(graph: weakenedEnd)
        require(rg.state.status == .endConditionChanged, "weakening the end condition mid-run stops it")

        // Card dispatch to Claude Code: prompt carries the frozen end condition; reply parsed strictly.
        var dg = graph; dg.nodes[1].plan = "Add login"; dg.nodes[1].acceptance = "login test green"
        let p1 = NetRunnerCardDispatch.prompt(graph: dg, node: dg.nodes[1], visit: 2, priorFailure: "eval: login broken")
        require(p1.contains("Add login") && p1.contains("login test green") && p1.contains("tests pass") && p1.contains("attempt 2")
                && p1.contains("eval: login broken") && p1.hasSuffix("RESULT: FAIL followed by the reason."),
                "card prompt has plan, done-when, protected end condition, prior failure and result contract")
        require(p1.contains("NetRunner records your reply on the Board"), "card prompt says the reply is recorded on the Board")
        require(NetRunnerCardDispatch.prompt(graph: dg, node: dg.nodes[2], visit: 1, priorFailure: nil).contains("independent evaluator"),
                "evaluator cards are told to verify independently")
        require(NetRunnerCardDispatch.result(from: "Built it.\nTests green.\n**RESULT: PASS**")?.outcome == .success, "explicit PASS passes")
        // Live 12-18: an evaluator ended "RESULT: PASS: <evidence>" and the run waited for the owner forever.
        require(NetRunnerCardDispatch.result(from: "Checked.\nRESULT: PASS: `df -h /` shows 9.6 GiB free")?.outcome == .success
                && NetRunnerCardDispatch.result(from: "Checked.\nRESULT: PASS - matches")?.outcome == .success
                && NetRunnerCardDispatch.result(from: "Checked.\nRESULT: PASS. Matches")?.outcome == .success,
                "PASS with a reason after a separator passes")
        require(NetRunnerCardDispatch.result(from: "Checked.\nRESULT: PASSWORD reset needed") == nil
                && NetRunnerCardDispatch.result(from: "Checked.\nRESULT: PASSED2") == nil,
                "PASS running into a word is not a verdict")
        let failR = NetRunnerCardDispatch.result(from: "Ran suite.\nRESULT: FAIL - 2 tests red in LoginTests")
        require(failR?.outcome == .failure && failR?.evidence.contains("2 tests red") == true, "explicit FAIL fails with its reason")
        require(NetRunnerCardDispatch.result(from: "Looks good to me, I think it passes.") == nil
                && NetRunnerCardDispatch.result(from: "RESULT: PASS\nActually wait, one more thing") == nil
                && NetRunnerCardDispatch.result(from: "RESULT: maybe") == nil && NetRunnerCardDispatch.result(from: "") == nil,
                "no explicit final RESULT line: no verdict, owner decides")

        // Voice-created plan (Stella): spoken steps become ordered cards; evaluation loops to the last step.
        let steps = NetRunnerGoalGraph.spokenSteps("First add a slugify function, then write tests; finally update the README.")
        require(steps == ["add a slugify function", "write tests", "update the README"], "spoken steps split into ordered cards")
        let spokenPlan = try NetRunnerGoalGraph.spoken(title: "Slug demo", start: "Empty package", steps: steps,
                                                       evaluation: "swift test passes", doneWhen: "slugify ships with passing tests")
        let sEval = spokenPlan.nodes.first { $0.role == .evaluator }!, sLast = spokenPlan.nodes.first { $0.title == "update the README" }!
        require(spokenPlan.nodes.count == 6 && spokenPlan.edges.contains { $0.from == sEval.id && $0.to == sLast.id && $0.condition == .failure },
                "spoken plan validates with evaluation failure returning to the last step")
        let sRun = try NetRunnerGraphRun(graph: spokenPlan, logURL: dir.appendingPathComponent("spoken.jsonl"))
        var sEvalCalls = 0
        let sStatus = await sRun.execute(run: { n in
            if n.role == .evaluator { sEvalCalls += 1; return .init(outcome: sEvalCalls > 1 ? .success : .failure, evidence: "") }
            return .init(outcome: .success, evidence: "")
        }, check: { _ in .init(outcome: .success, evidence: "") })
        require(sStatus == .accepted && sRun.state.loops == 1, "spoken plan runs to acceptance through one correction loop")
        do { _ = try NetRunnerGoalGraph.spoken(title: "x", start: "", steps: [], evaluation: "", doneWhen: "y"); require(false, "empty") }
        catch { require(true, "a plan needs at least one step") }

        // Automatic traversal policy: sends only when safe; every other state stops for the owner.
        func auto(_ st: NetRunnerRunStatus, pending: Bool = true, sent: Bool = false, grant: Bool = true,
                  sends: Int = 0, stop: Bool = false) -> NetRunnerAutoStep {
            NetRunnerAutoStep.next(status: st, hasPending: pending, pendingSent: sent, grantActive: grant,
                                   sends: sends, maxSends: 12, stopRequested: stop)
        }
        require(auto(.running) == .send, "auto: pending unsent card under a grant is sent")
        require(auto(.reconcileRequired) == .send, "auto: card started but never sent before a crash is sent once")
        require(auto(.running, pending: false) == .beginNext, "auto: no pending card begins the next attempt")
        require(auto(.accepted) == .done, "auto: accepted run finishes")
        if case .stop = auto(.running, sent: true) { require(true, "auto: a sent card with a lost result is never resent automatically") } else { require(false, "auto lost result") }
        if case .stop = auto(.running, grant: false) { require(true, "auto: expired or revoked grant stops") } else { require(false, "auto grant") }
        if case .stop = auto(.running, sends: 12) { require(true, "auto: send limit stops") } else { require(false, "auto budget") }
        if case .stop = auto(.endConditionChanged) { require(true, "auto: changed end conditions stop") } else { require(false, "auto end") }
        if case .stop = auto(.budgetExhausted) { require(true, "auto: exhausted loop budget stops") } else { require(false, "auto exhausted") }
        if case .stop = auto(.running, stop: true) { require(true, "auto: owner Stop wins over everything") } else { require(false, "auto stop") }
        if case .stop = auto(.reconcileRequired, pending: false) { require(true, "auto: decision needed without a pending card stops") } else { require(false, "auto reconcile") }

        print("Graph executor: \(passed) checks passed")
    }
}
