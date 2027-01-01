import Foundation

@main
struct StellaOffContinuityTests {
    static func main() {
        let off = StellaOffState(stellaOn: false, filedSubject: "travel dates", openNeed: "A decision is waiting.", routedTask: "Finish the draft")
        precondition(off.voiceAvailable == false, "voice is off")
        let text = off.briefing()
        precondition(text.contains("travel dates") && text.contains("decision") && text.contains("Finish the draft"),
                     "records remain readable while Stella is off")
        let on = StellaOffState(stellaOn: true, filedSubject: nil, openNeed: nil, routedTask: nil)
        precondition(on.voiceAvailable && on.briefing() == "Nothing is waiting.", "an empty record stays empty")
        print("StellaOffContinuityTests passed")
    }
}
