import Foundation

@main
struct StellaSupervisorRouteTests {
    static func main() {
        let open = StandInSession(id: "session.1", stuck: false, answer: "The draft is ready.")
        let reply = StellaSupervisorRoute.send("Please check the draft.", to: .supervisor, session: open)
        precondition(reply.text == "The draft is ready." && reply.stuck == false, "the answer comes back")

        let stuck = StandInSession(id: "session.2", stuck: true, answer: "")
        let report = StellaSupervisorRoute.send("Continue.", to: .session, session: stuck)
        precondition(report.stuck && report.text.contains("session.2"), "a stuck session is reported")

        let handoff = StellaSupervisorRoute.handoff(from: "session.1", to: "session.2", task: "Finish the draft")
        precondition(handoff.contains("session.1") && handoff.contains("session.2"), "handoff names both sessions")
        precondition(StellaSupervisorRoute.signs() == false, "routing never signs")
        print("StellaSupervisorRouteTests passed")
    }
}
