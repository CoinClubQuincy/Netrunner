import Foundation

@main
struct StellaCallSessionTests {
    static func main() {
        var call = StellaCallSession()
        call.start()
        call.hear(speaker: "person.a", text: "Stay with me.")
        call.lockPhone()
        precondition(call.continuesWhileLocked, "a locked phone keeps the call active")
        call.hear(speaker: "stella", text: "I am still here.")
        precondition(call.lines.count == 2, "live words continue while locked")
        call.unlockPhone()
        precondition(call.phase == .active && call.locked == false, "unlock returns the call to the screen")
        call.hangUp()
        precondition(call.phase == .ended, "hang up ends the call")

        let samples = [
            CallAnswerSample(promptAt: 0, answerAt: 1.2, locked: true),
            CallAnswerSample(promptAt: 10, answerAt: 11.0, locked: true),
            CallAnswerSample(promptAt: 20, answerAt: 22.5, locked: true),
        ]
        let report = StellaCallMeasure.report(samples: samples, callSeconds: StellaCallMeasure.lockedCallSeconds, deviceMeasured: false)
        precondition(report.callSeconds == 600, "the harness covers a ten-minute call")
        precondition(report.lockedSampleCount == 3, "locked samples are counted")
        precondition(report.deviceMeasured == false, "a harness run is not a device measurement")
        precondition(report.medianDelay == 1.2, "median delay is reported")
        precondition(StellaCallMeasure.tooSlow(report, budget: 2.0), "a delay over the budget is reported as too slow")
        precondition(!StellaCallMeasure.tooSlow(report, budget: 3.0), "a delay inside the budget is not too slow")

        print("StellaCallSessionTests passed")
    }
}
