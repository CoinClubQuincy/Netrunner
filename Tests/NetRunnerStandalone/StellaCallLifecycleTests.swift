import Foundation

@main
struct StellaCallLifecycleTests {
    static func main() {
        var life = StellaCallLifecycle()
        life.ringBack(canFinishAlone: true, needsDirection: false, chatID: "chat.1", text: "Done already")
        precondition(life.ringing == false, "she does not ring when she can finish alone")

        life.ringBack(canFinishAlone: false, needsDirection: true, chatID: "chat.1", text: "Need a direction")
        precondition(life.ringing, "she rings when she needs a direction")
        let notice = life.miss()
        precondition(notice?.chatID == "chat.1", "a missed call opens the matching text chat")
        precondition(life.shouldKeepAsking, "an open item keeps asking")

        life.mark(.taken)
        precondition(life.shouldKeepAsking == false && life.ringing == false, "taken with a time stops the ringing")
        life.mark(.open)
        life.ringBack(canFinishAlone: false, needsDirection: true, chatID: "chat.2", text: "Still open")
        life.mark(.dropped)
        precondition(life.ringing == false, "a director drop stops the ringing")
        life.hangUp()
        print("StellaCallLifecycleTests passed")
    }
}
