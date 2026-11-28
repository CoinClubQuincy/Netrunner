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
        print("PASS: Stella plan rule checks")
    }
}
