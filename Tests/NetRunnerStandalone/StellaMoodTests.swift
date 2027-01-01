import Foundation

@main
struct StellaMoodTests {
    static func main() {
        precondition(StellaMood.allCases.count == 7, "seven moods")
        precondition(StellaMoodPick.mood(from: MoodRecord(aligned: true, waiting: false, corrected: false, overruled: false)) == .pleased, "aligned records are pleased")
        precondition(StellaMoodPick.mood(from: MoodRecord(aligned: false, waiting: false, corrected: false, overruled: false)) == .firm, "a mismatch is firm")
        precondition(StellaMoodPick.mood(from: MoodRecord(aligned: false, waiting: true, corrected: false, overruled: false)) == .waiting, "waiting wins over firm")
        precondition(StellaMoodPick.mood(from: MoodRecord(aligned: false, waiting: false, corrected: true, overruled: false)) == .correcting, "a correction is named")
        precondition(StellaMoodPick.mood(from: MoodRecord(aligned: false, waiting: false, corrected: false, overruled: true)) == .overruled, "overruled ends the argument")

        let line = StellaMoodPick.line(for: .firm, fact: "The date is Friday.", strongLanguage: false)
        precondition(line.contains("does not line up") && line.contains("Friday"), "the line uses the true fact")
        precondition(!line.lowercased().contains("damn"), "public lines stay clean")

        let order = StellaMoodPick.carryOut(order: "Send the note", mood: .sharp)
        precondition(order == "Send the note", "mood does not change the order")
        print("StellaMoodTests passed")
    }
}
