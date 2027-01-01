import Foundation

// Route a person's words to a stand-in session, bring the answer back,
// prepare a handoff, and report a stuck session. Stella does not sign.

enum RouteTarget: String, Equatable, Sendable {
    case supervisor
    case session
}

struct RouteReply: Equatable, Sendable {
    var target: RouteTarget
    var text: String
    var stuck: Bool
}

struct StandInSession: Equatable, Sendable {
    var id: String
    var stuck: Bool
    var answer: String
}

enum StellaSupervisorRoute {
    static func send(_ words: String, to target: RouteTarget, session: StandInSession) -> RouteReply {
        if session.stuck {
            return RouteReply(target: target, text: "Session \(session.id) is stuck.", stuck: true)
        }
        return RouteReply(target: target, text: session.answer.isEmpty ? words : session.answer, stuck: false)
    }

    static func handoff(from: String, to: String, task: String) -> String {
        "Handoff from \(from) to \(to): \(task)"
    }

    static func signs() -> Bool { false }
}
