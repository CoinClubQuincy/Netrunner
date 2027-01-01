import Foundation

@main
struct StellaCallPartsTests {
    static func main() {
        let approval = CallPart(id: "part.approval", kind: .approval, title: "Send the note")
        let reading = CallPart(id: "part.reading", kind: .reading, title: "Read the page")
        precondition(StellaCallParts.tap(reading, confirm: nil) == .shown, "a reading can be opened")
        precondition(StellaCallParts.tap(approval, confirm: .voice) == .refused, "voice cannot approve")
        precondition(StellaCallParts.tap(approval, confirm: nil) == .refused, "approval without confirmation is refused")
        precondition(StellaCallParts.tap(approval, confirm: .face) == .approved, "face confirmation can approve")
        precondition(StellaCallParts.tap(approval, confirm: .watch) == .approved, "watch confirmation can approve")
        print("StellaCallPartsTests passed")
    }
}
