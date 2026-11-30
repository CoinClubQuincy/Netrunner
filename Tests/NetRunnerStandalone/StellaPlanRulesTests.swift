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
        print("PASS: Stella plan rule checks")
    }
}
