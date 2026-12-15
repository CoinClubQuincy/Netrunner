import Foundation

@main
enum StellaPlanRuleTests {
    static func require(_ condition: Bool, _ name: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8))
            exit(1)
        }
    }
    static func rejects(_ steps: [StellaPlanStep], _ name: String) {
        do { try StellaPlanRules.validate(steps); require(false, name) }
        catch { print("PASS: " + name) }
    }
    static func main() throws {
        let local = StellaPlanStep(id: "local", operation: .phoneStatus, dependencies: [])
        let remote = StellaPlanStep(id: "remote", operation: .arcStorage, dependencies: ["local"])
        try StellaPlanRules.validate([remote, local])
        require(StellaPlanRules.next([StellaPlanRecord(step: remote), StellaPlanRecord(step: local)], retry: false) == 1, "topological ordering")
        require(StellaPlanRules.next([StellaPlanRecord(step: remote), StellaPlanRecord(step: local, state: .failed)], retry: false) == nil, "failed dependency blocks")
        require(StellaPlanRules.next([StellaPlanRecord(step: remote), StellaPlanRecord(step: local, state: .interrupted)], retry: true) == 1, "explicit interrupted retry")
        require(StellaPlanRules.next([StellaPlanRecord(step: local)], retry: true) == nil, "retry does not select fresh steps")
        require(StellaPlanRules.next([StellaPlanRecord(step: remote), StellaPlanRecord(step: local, state: .succeeded)], retry: false) == 0, "dependency completion unlocks")
        require(StellaPlanRules.complete([StellaPlanRecord(step: local, state: .succeeded)]), "completion state")
        require(!StellaPlanRules.complete([]), "empty plan not complete")
        require(!StellaPlanRules.complete([StellaPlanRecord(step: local, state: .failed)]), "failure not completion")
        require(remote.operation.remote && !local.operation.remote, "target classification")
        rejects([], "empty plan")
        rejects([local, local], "duplicate step ID")
        rejects([StellaPlanStep(id: "invalid/path", operation: .phoneStatus, dependencies: [])], "invalid step ID")
        rejects([StellaPlanStep(id: "x", operation: .phoneStatus, dependencies: ["missing"])], "missing dependency")
        rejects([StellaPlanStep(id: "x", operation: .phoneStatus, dependencies: ["x"])], "self dependency")
        rejects([StellaPlanStep(id: "x", operation: .phoneStatus, dependencies: ["y"]),
                 StellaPlanStep(id: "y", operation: .phoneStatus, dependencies: ["x"])], "dependency cycle")
        rejects([local, StellaPlanStep(id: "r", operation: .phoneStorage, dependencies: ["local", "local"])], "duplicate dependency")
        rejects((0..<13).map { StellaPlanStep(id: "step\($0)", operation: .phoneStatus, dependencies: []) }, "plan cap")
        require(StellaPlanOperation.allCases.count == 19, "expanded plan catalog")
        require(StellaPlanOperation.arcBackup.registeredObservation == "arc-backup-status", "backup mapping")
        require(StellaPlanOperation.arcPackages.registeredObservation == "arc-package-list", "package mapping")
        require(StellaPlanOperation.phoneStorage.registeredObservation == nil, "local storage special projection")
        let registered = StellaPlanOperation.allCases.compactMap(\.registeredObservation)
        require(Set(registered).count == 18, "unique registered observations")
        require(StellaPlanRules.batch([StellaPlanRecord(step: remote), StellaPlanRecord(step: local)]) == [local, remote], "batch topological order")
        require(StellaPlanRules.batch([StellaPlanRecord(step: remote), StellaPlanRecord(step: local, state: .succeeded)]) == [remote], "batch skips completed steps")
        require(StellaPlanRules.batch([StellaPlanRecord(step: local, state: .failed)]) == nil, "batch rejects failure")
        require(StellaPlanRules.batch([StellaPlanRecord(step: local, state: .interrupted)]) == nil, "batch rejects interruption")
        require(StellaPlanRules.batch([StellaPlanRecord(step: local, state: .succeeded)]) == [], "batch no work")
        let goal = StellaPlanStep(id: "storage", operation: .phoneStorage, dependencies: [], minimumAvailableStorageBytes: 1024)
        try StellaPlanRules.validate([goal])
        require(goal.reviewDescription.contains("1024"), "goal shown during approval")
        func observed(_ value: String) -> String {
            return "{\"success\":true,\"result\":\"Phone available storage bytes (OS estimate): " + value + "\"}"
        }
        require(StellaPlanRules.evaluate(goal, payload: observed("1024")).satisfied, "equal threshold passes")
        require(StellaPlanRules.evaluate(goal, payload: observed("1025")).satisfied, "above threshold passes")
        require(!StellaPlanRules.evaluate(goal, payload: observed("1023")).satisfied, "below threshold fails")
        require(!StellaPlanRules.evaluate(goal, payload: observed("1024 extra")).satisfied, "malformed observation fails")
        require(!StellaPlanRules.evaluate(goal, payload: observed("999999999999999999999")).satisfied, "overflow fails")
        require(!StellaPlanRules.evaluate(goal, payload: #"{"success":true,"result":"unknown"}"#).satisfied, "missing measurement fails")
        require(!StellaPlanRules.evaluate(goal, payload: #"{"success":false,"result":"Phone available storage bytes (OS estimate): 1025"}"#).satisfied, "failed tool cannot satisfy goal")
        require(StellaPlanRules.evaluate(local, payload: #"{"success":true,"result":{"items":[]}}"#).satisfied, "ordinary structured output remains accepted")
        require(!StellaPlanRules.evaluate(local, payload: #"{"success":1}"#).satisfied, "numeric success not boolean")
        rejects([StellaPlanStep(id: "bad", operation: .arcStorage, dependencies: [], minimumAvailableStorageBytes: 1)], "remote storage predicate rejected")
        rejects([StellaPlanStep(id: "bad", operation: .phoneStorage, dependencies: [], minimumAvailableStorageBytes: 0)], "nonpositive threshold rejected")
        let legacy = try JSONDecoder().decode(StellaPlanStep.self, from: Data(#"{"id":"legacy","operation":"phone.storage","dependencies":[]}"#.utf8))
        require(legacy.minimumAvailableStorageBytes == nil, "legacy step decodes")
        let roundtrip = try JSONDecoder().decode(StellaPlanStep.self, from: JSONEncoder().encode(goal))
        require(roundtrip == goal, "goal survives encoding")
        let plan = StellaPlan(id: UUID(), created: Date(), updated: Date(), records: [StellaPlanRecord(step: goal)])
        let restored = try JSONDecoder().decode(StellaPlan.self, from: JSONEncoder().encode(plan))
        require(restored.quickhackID == nil, "legacy runs decode without a Quickhack ID")
        require(!StellaQuickhack.canSave(plan), "unexecuted observation cannot become a Quickhack")
        let verified = StellaPlan(id: UUID(), created: plan.created, updated: plan.updated, records: [
            StellaPlanRecord(step: goal, state: .succeeded, output: "Measured storage passed")
        ])
        let quickhack = try StellaQuickhack(name: "  Storage check  ", plan: verified)
        require(quickhack.name == "Storage check" && quickhack.version == 1 && quickhack.steps == [goal],
                "saved Quickhack retains approved inputs and verification thresholds")
        let decoded = try JSONDecoder().decode(StellaQuickhack.self, from: JSONEncoder().encode(quickhack))
        try decoded.validate()
        require(decoded == quickhack, "Quickhack definition survives storage")
        var previousFormat = try JSONSerialization.jsonObject(with: JSONEncoder().encode(quickhack)) as! [String: Any]
        previousFormat.removeValue(forKey: "revision")
        let legacyQuickhack = try JSONDecoder().decode(
            StellaQuickhack.self, from: JSONSerialization.data(withJSONObject: previousFormat))
        try legacyQuickhack.validate()
        require(legacyQuickhack.revisionNumber == 1 && legacyQuickhack.steps == [goal],
                "existing saved Quickhacks open as revision one")
        let renamed = try legacyQuickhack.revised(name: "Disk readiness", using: nil)
        require(renamed.id == legacyQuickhack.id && renamed.revisionNumber == 2 && renamed.steps == [goal],
                "rename increments revision and keeps approved steps")
        let updatedGoal = StellaPlanStep(id: "storage", operation: .phoneStorage, dependencies: [],
                                         minimumAvailableStorageBytes: 2048)
        let alternate = StellaPlan(id: UUID(), created: plan.created, updated: plan.updated, records: [
            StellaPlanRecord(step: updatedGoal, state: .succeeded, output: "Measured storage passed")
        ])
        let replacement = try renamed.revised(name: renamed.name, using: alternate)
        require(replacement.revisionNumber == 3 && replacement.steps == [updatedGoal] && renamed.steps == [goal],
                "verified replacement preserves the prior revision")
        let remoteCompleted = StellaPlan(id: UUID(), created: plan.created, updated: plan.updated, records: [
            StellaPlanRecord(step: .init(id: "arc", operation: .arcStatus, dependencies: []),
                              state: .succeeded, output: "Remote result")
        ])
        require(!StellaQuickhack.canSave(remoteCompleted), "remote operations cannot become on-device Quickhacks")
        do {
            _ = try StellaQuickhack(name: "Two\nlines", plan: verified)
            require(false, "control characters rejected in Quickhack names")
        } catch StellaPlanError.invalidQuickhack {
            print("PASS: control characters rejected in Quickhack names")
        }
        require(restored.recheckOf == nil, "legacy-compatible plan lineage")
        let linked = StellaPlan(id: UUID(), created: Date(), updated: Date(), records: [StellaPlanRecord(step: goal)], recheckOf: plan.id)
        let restoredLink = try JSONDecoder().decode(StellaPlan.self, from: JSONEncoder().encode(linked))
        require(restoredLink.recheckOf == plan.id, "recheck lineage survives encoding")
        let network = StellaPlanStep(id: "network", operation: .phoneNetwork, dependencies: [], expectedNetworkPath: .unsatisfied)
        try StellaPlanRules.validate([network])
        func nestedResult(_ value: String) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["success": true, "result": value])
            return String(decoding: data, as: UTF8.self)
        }
        let offline = try nestedResult(#"{"status":"unsatisfied"}"#)
        let online = try nestedResult(#"{"status":"satisfied"}"#)
        let unknown = try nestedResult(#"{"status":"unknown"}"#)
        require(StellaPlanRules.evaluate(network, payload: offline).satisfied, "matching passive OS path")
        require(!StellaPlanRules.evaluate(network, payload: online).satisfied, "mismatched OS path")
        require(!StellaPlanRules.evaluate(network, payload: unknown).satisfied, "unknown OS path fails closed")
        rejects([StellaPlanStep(id: "bad", operation: .arcStatus, dependencies: [], expectedNetworkPath: .satisfied)], "remote path goal rejected")
        let notifications = StellaPlanStep(id: "notifications", operation: .phoneNotifications, dependencies: [], expectedNotificationAuthorization: 2)
        try StellaPlanRules.validate([notifications])
        let suffix = ". 0=not determined, 1=denied, 2=authorized, 3=provisional, 4=ephemeral."
        let authorized = try nestedResult("NetRunner notification authorization: 2" + suffix)
        let denied = try nestedResult("NetRunner notification authorization: 1" + suffix)
        require(StellaPlanRules.evaluate(notifications, payload: authorized).satisfied, "notification authorization matches")
        require(!StellaPlanRules.evaluate(notifications, payload: denied).satisfied, "notification authorization differs")
        let malformed = try nestedResult("NetRunner notification authorization: 02" + suffix)
        require(!StellaPlanRules.evaluate(notifications, payload: malformed).satisfied, "malformed notification observation")
        rejects([StellaPlanStep(id: "bad", operation: .phoneNotifications, dependencies: [], expectedNotificationAuthorization: 5)], "invalid notification goal")
        rejects([StellaPlanStep(id: "bad", operation: .phoneStorage, dependencies: [], minimumAvailableStorageBytes: 10, expectedNetworkPath: .unsatisfied)], "multiple incompatible goals")
        let decodedNetwork = try JSONDecoder().decode(StellaPlanStep.self, from: JSONEncoder().encode(network))
        require(decodedNetwork == network, "network goal roundtrip")
        require(StellaPlanRules.canReassess([StellaPlanRecord(step: goal)]), "fresh local goal eligible for loop")
        require(!StellaPlanRules.canReassess([StellaPlanRecord(step: local)]), "no goal no loop")
        require(!StellaPlanRules.canReassess([StellaPlanRecord(step: goal), StellaPlanRecord(step: remote)]), "remote graph excluded")
        require(!StellaPlanRules.canReassess([StellaPlanRecord(step: goal, state: .succeeded)]), "existing evidence not reused")
        let mismatch = StellaPlanRules.evaluate(goal, payload: observed("1023"))
        require(!mismatch.satisfied && mismatch.mismatch, "measured mismatch distinct from unknown")
        require(!StellaPlanRules.evaluate(goal, payload: observed("bad")).mismatch, "invalid evidence cannot trigger retry")
        require(!StellaPlanRules.evaluate(network, payload: unknown).mismatch, "unknown path cannot trigger retry")
        let failedGoal = StellaPlanRecord(step: goal, state: .failed, goalMismatch: true)
        require(StellaPlanRules.shouldReassess([failedGoal], attempts: 1), "observed mismatch can recheck")
        require(StellaPlanRules.shouldReassess([failedGoal], attempts: 2), "second mismatch can recheck")
        require(!StellaPlanRules.shouldReassess([failedGoal], attempts: 3), "three attempts maximum")
        require(!StellaPlanRules.shouldReassess([failedGoal], attempts: 0), "invalid attempt count")
        require(!StellaPlanRules.shouldReassess([StellaPlanRecord(step: goal, state: .failed)], attempts: 1), "unknown failure stops")
        require(!StellaPlanRules.shouldReassess([failedGoal, StellaPlanRecord(step: local, state: .interrupted)], attempts: 1), "interruption stops")
        require(!StellaPlanRules.shouldReassess([StellaPlanRecord(step: goal, state: .succeeded)], attempts: 1), "success stops")
        require(!StellaPlanRules.shouldReassess([failedGoal, StellaPlanRecord(step: remote)], attempts: 1), "remote cannot retry")
        require(!StellaPlanRules.shouldReassess([failedGoal, StellaPlanRecord(step: local, state: .failed)], attempts: 1), "multiple failures stop")
        let restoredMismatch = try JSONDecoder().decode(StellaPlanRecord.self, from: JSONEncoder().encode(failedGoal))
        require(restoredMismatch == failedGoal, "mismatch persisted")
        // Quickhacks defined in conversation (create, revise, reject unsupported checks).
        let defined = try StellaQuickhack(definedName: "Morning check", operations: [.phoneStorage, .phoneNetwork])
        require(defined.revisionNumber == 1 && defined.steps.map(\.id) == ["s1", "s2"]
                && defined.steps.map(\.operation) == [.phoneStorage, .phoneNetwork], "defined Quickhack keeps checks in order")
        let renamedQH = try defined.revised(name: "Morning sweep", operations: nil)
        require(renamedQH.id == defined.id && renamedQH.revisionNumber == 2 && renamedQH.steps == defined.steps, "rename keeps checks, new revision")
        let extended = try renamedQH.revised(name: renamedQH.name, operations: [StellaPlanOperation.phoneStorage, .phoneNetwork, .phoneClock])
        require(extended.revisionNumber == 3 && extended.steps.count == 3, "modify replaces checks, new revision")
        do { _ = try StellaQuickhack(definedName: "Remote", operations: [.arcStatus]); require(false, "ARC check rejected in Quickhack") }
        catch { print("PASS: ARC check rejected in Quickhack") }
        do { _ = try StellaQuickhack(definedName: "", operations: [.phoneClock]); require(false, "empty Quickhack name rejected") }
        catch { print("PASS: empty Quickhack name rejected") }
        do { _ = try StellaQuickhack(definedName: "Nothing", operations: []); require(false, "Quickhack without checks rejected") }
        catch { print("PASS: Quickhack without checks rejected") }
        // Workflow Quickhacks (C4): a saved Cyberdeck plan template.
        typealias WNode = StellaWorkflowTemplate.Node
        typealias WEdge = StellaWorkflowTemplate.Edge
        func wnode(_ kind: String, _ title: String, role: String, plan: String = "", acceptance: String = "", parent: Int? = nil) -> WNode {
            WNode(kind: kind, title: title, plan: plan, acceptance: acceptance, role: role, parent: parent)
        }
        let shapeNodes = [wnode("start", "Starting conditions", role: "planner", plan: "Repo is clean"),
                          wnode("middle", "Write the fix", role: "executor"),
                          wnode("middle", "Independent evaluation", role: "evaluator", acceptance: "Tests pass"),
                          wnode("end", "End conditions", role: "owner", acceptance: "Fix merged")]
        let shapeEdges = [WEdge(from: 0, to: 1, condition: "advance"), WEdge(from: 1, to: 2, condition: "advance"),
                          WEdge(from: 2, to: 3, condition: "success"), WEdge(from: 2, to: 1, condition: "failure"),
                          WEdge(from: 3, to: 0, condition: "reassess")]
        let template = StellaWorkflowTemplate(sourceTitle: "Fix the build", nodes: shapeNodes, edges: shapeEdges)
        try template.validate()
        require(template.stepTitles == ["Write the fix"] && template.startConditions == "Repo is clean"
                && template.evaluation == "Tests pass" && template.endCondition == "Fix merged", "template reads start, steps, check and end")
        require(template.summary.contains("Write the fix") && template.summary.contains("Done when: Fix merged"), "template summary for Stella")
        func rejectsTemplate(_ t: StellaWorkflowTemplate, _ name: String) {
            do { try t.validate(); require(false, name) } catch { print("PASS: " + name) }
        }
        rejectsTemplate(.init(sourceTitle: "x", nodes: shapeNodes + [wnode("start", "Second start", role: "planner")], edges: shapeEdges), "template needs one start")
        rejectsTemplate(.init(sourceTitle: "x", nodes: Array(shapeNodes.prefix(3)), edges: []), "template needs one end")
        rejectsTemplate(.init(sourceTitle: "x", nodes: [shapeNodes[0], wnode("middle", "Bad", role: "root"), shapeNodes[3]], edges: []), "unknown role rejected")
        rejectsTemplate(.init(sourceTitle: "x", nodes: shapeNodes, edges: [WEdge(from: 0, to: 9, condition: "advance")]), "link out of range rejected")
        rejectsTemplate(.init(sourceTitle: "x", nodes: shapeNodes, edges: [WEdge(from: 0, to: 1, condition: "teleport")]), "unknown link condition rejected")
        rejectsTemplate(.init(sourceTitle: "x", nodes: shapeNodes, edges: [shapeEdges[0], shapeEdges[0]]), "duplicate link rejected")
        rejectsTemplate(.init(sourceTitle: "x", nodes: [shapeNodes[0], wnode("middle", "A", role: "executor", parent: 2),
                                                         wnode("middle", "B", role: "executor", parent: 1), shapeNodes[3]], edges: []), "parent cycle rejected")
        rejectsTemplate(.init(sourceTitle: "x", nodes: [wnode("start", "S", role: "planner", parent: 1), wnode("middle", "M", role: "executor"),
                                                         shapeNodes[3]], edges: []), "only middle cards nest")
        rejectsTemplate(.init(sourceTitle: "x", nodes: [shapeNodes[0], wnode("middle", "Big", role: "executor", plan: String(repeating: "a", count: 8000),
                                                                             acceptance: String(repeating: "b", count: 8000)),
                                                         wnode("middle", "Big 2", role: "executor", plan: String(repeating: "c", count: 2000)),
                                                         shapeNodes[3]], edges: []), "oversized template rejected")
        rejectsTemplate(.init(sourceTitle: "  ", nodes: shapeNodes, edges: shapeEdges), "template needs a title")
        let stamp = Date(timeIntervalSince1970: 1_796_000_000)   // 2026-11-30 00:53 UTC
        let utc = TimeZone(identifier: "UTC")!
        require(StellaWorkflowTemplate.instanceTitle(name: "Fix flow", date: stamp, timeZone: utc) == "Fix flow · Nov 30, 00:53",
                "instance title is name and date")
        require(StellaWorkflowTemplate.instanceTitle(name: String(repeating: "n", count: 200), date: stamp, timeZone: utc).count <= 120,
                "instance title fits the plan title limit")
        let workflowQH = try StellaQuickhack(name: " Fix flow ", workflow: template)
        require(workflowQH.isWorkflow && workflowQH.steps.isEmpty && workflowQH.name == "Fix flow"
                && workflowQH.revisionNumber == 1 && workflowQH.itemCount == 1, "workflow Quickhack holds a template, no checks")
        let workflowRoundtrip = try JSONDecoder().decode(StellaQuickhack.self, from: JSONEncoder().encode(workflowQH))
        try workflowRoundtrip.validate()
        require(workflowRoundtrip == workflowQH, "workflow Quickhack survives storage")
        let checksJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(defined)) as! [String: Any]
        require(checksJSON["workflow"] == nil, "check Quickhacks are stored without a workflow field")
        require(try JSONDecoder().decode(StellaQuickhack.self, from: JSONEncoder().encode(defined)).workflow == nil,
                "existing check Quickhacks decode as checks")
        let renamedWF = try workflowQH.revised(name: "Fix flow v2", operations: nil)
        require(renamedWF.revisionNumber == 2 && renamedWF.workflow == template && renamedWF.id == workflowQH.id,
                "renaming a workflow keeps its template, new revision")
        do { _ = try workflowQH.revised(name: "x", operations: [.phoneClock]); require(false, "checks cannot replace a workflow") }
        catch { print("PASS: checks cannot replace a workflow") }
        do { _ = try workflowQH.revised(name: "x", using: verified); require(false, "observation run cannot replace a workflow") }
        catch { print("PASS: observation run cannot replace a workflow") }
        do { _ = try defined.revised(name: "x", workflow: template); require(false, "check Quickhack cannot take a template") }
        catch { print("PASS: check Quickhack cannot take a template") }
        let longer = StellaWorkflowTemplate(sourceTitle: "Fix the build", nodes: [shapeNodes[0], shapeNodes[1],
            wnode("middle", "Ship it", role: "executor"), shapeNodes[2], shapeNodes[3]],
            edges: [WEdge(from: 0, to: 1, condition: "advance"), WEdge(from: 1, to: 2, condition: "advance"),
                    WEdge(from: 2, to: 3, condition: "advance"), WEdge(from: 3, to: 4, condition: "success")])
        let resaved = try renamedWF.revised(name: renamedWF.name, workflow: longer)
        require(resaved.revisionNumber == 3 && resaved.workflow == longer && !resaved.sameDefinition(as: renamedWF),
                "saving a newer plan under the name is a new revision")
        let back = try resaved.restoring(workflowQH)
        require(back.revisionNumber == 4 && back.workflow == template && back.name == "Fix flow" && back.restoredFromRevision == 1,
                "restore brings back the earlier template as a new revision")
        require(back.sameDefinition(as: workflowQH) && !back.sameDefinition(as: resaved), "definition comparison includes the template")
        do {
            _ = try StellaQuickhack(name: "Mixed", workflow: StellaWorkflowTemplate(sourceTitle: "x", nodes: [shapeNodes[0]], edges: []))
            require(false, "invalid template cannot be saved")
        } catch { print("PASS: invalid template cannot be saved") }
        require(StellaResultWording.plain("Phone available storage bytes (OS estimate): 13649092608") == "14 GB free (OS estimate)",
                "storage bytes read as GB")
        require(StellaResultWording.plain("Phone available storage bytes (OS estimate): 2500000000") == "2.5 GB free (OS estimate)",
                "small storage keeps one decimal")
        let net = #"{"constrained":false,"dns":false,"expensive":false,"interfaces":["wifi"],"ipv4":false,"ipv6":false,"note":"OS path state","status":"satisfied"}"#
        require(StellaResultWording.plain(net) == "Connected over Wi-Fi; internet not verified", "network path in plain words")
        let metered = #"{"constrained":true,"expensive":true,"interfaces":["cellular"],"status":"satisfied"}"#
        require(StellaResultWording.plain(metered) == "Connected over cellular (Low Data Mode, metered); internet not verified",
                "network notes")
        require(StellaResultWording.plain(#"{"status":"unsatisfied","interfaces":[]}"#) == "No network connection", "no network")
        require(StellaResultWording.plain("2026-12-01T00:43:26-07:00") == nil, "unknown results are left alone")
        require(StellaResultWording.plain(#"{"ok":true}"#) == nil, "other JSON is left alone")
        require(StellaResultWording.plain(#"{"success":true,"status":"succeeded","result":"Phone available storage bytes (OS estimate): 5"}"#) == nil,
                "a tool envelope is not mistaken for a network path")
        print("PASS: check results in plain words")
        let names = ["Sweep", "Sweep 2", "Evening review"]
        require(StellaQuickhack.unambiguousSpokenName("Run sweep 2", names: names) == "Sweep 2",
                "nested name resolves to the exact longer match")
        require(StellaQuickhack.unambiguousSpokenName("Run Sweep and Evening review", names: names) == nil,
                "two distinct spoken targets require clarification")
        require(StellaQuickhack.unambiguousSpokenName("Run Sweep and Sweep 2", names: names) == nil,
                "an independent shorter name is not suppressed")
        require(StellaQuickhack.unambiguousSpokenName("Run sweeper", names: names) == nil,
                "partial word is not a target")
        require(StellaQuickhack.unambiguousSpokenName("Run Sweep, Sweep", names: names) == "Sweep",
                "repeated same target remains unambiguous")
        print("PASS: Stella plan rule checks")
    }
}
