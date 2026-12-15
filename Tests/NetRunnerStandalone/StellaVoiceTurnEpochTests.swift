import Foundation

@main
enum StellaVoiceTurnEpochTests {
    static func check(_ good: Bool, _ label: String) {
        guard good else { FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8)); exit(1) }
        print("PASS " + label)
    }

    static func main() {
        var epoch = StellaVoiceTurnEpoch()
        let old = epoch.advance()
        check(epoch.accepts(old), "current recording admits callbacks")
        epoch.advance()
        check(!epoch.accepts(old), "stopping rejects queued callbacks")
        let next = epoch.advance()
        check(epoch.accepts(next) && !epoch.accepts(old), "new turn cannot receive older audio")
        let finalizing = next
        let newer = epoch.advance()
        check(!epoch.accepts(finalizing) && epoch.accepts(newer), "old finalization cannot clear newer turn")
        epoch.advance()
        check(!epoch.accepts(newer), "completed turn rejects later results")
    }
}
