import Foundation

@main
enum NetRunnerRemoteAdmissionTests {
    static func check(_ good: Bool, _ label: String) {
        guard good else {
            FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8))
            exit(1)
        }
        print("PASS " + label)
    }

    static func main() {
        let gate = NetRunnerRemoteAdmission()
        check(gate.beginGeneration() == nil, "unloaded model cannot admit a prompt")
        let load = gate.invalidateModel()
        check(gate.publishLoaded(load), "current load is admitted")
        let queued = gate.beginGeneration()!
        check(gate.cancelGeneration() == queued && !gate.accepts(queued),
              "cancel invalidates a queued starter before the main actor hop")
        let first = gate.beginGeneration()!
        let second = gate.beginGeneration()!
        check(!gate.accepts(first) && gate.accepts(second), "latest generation supersedes prior request")
        gate.finish(first)
        check(gate.accepts(second), "late finalization cannot cancel a newer generation")
        let oldLoad = gate.invalidateModel()
        check(!gate.accepts(second) && gate.beginGeneration() == nil, "unload fences existing and queued prompts")
        let newLoad = gate.invalidateModel()
        check(!gate.publishLoaded(oldLoad) && gate.publishLoaded(newLoad), "stale load cannot republish readiness")
        let third = gate.beginGeneration()!
        gate.finish(third)
        check(!gate.accepts(third), "finished request cannot send another token")
        let revoked = NetRunnerRemoteRevocation()
        check(!revoked.isRevoked, "new request is not revoked")
        revoked.revoke()
        check(revoked.isRevoked, "revocation remains sticky")
    }
}
