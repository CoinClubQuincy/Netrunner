import Foundation

// When Stella is off, the records stay. A person can still read a filed
// subject, see an open need, and route a task. Voice is simply unavailable.

struct StellaOffState: Equatable, Sendable {
    var stellaOn: Bool
    var filedSubject: String?
    var openNeed: String?
    var routedTask: String?

    func briefing() -> String {
        var parts: [String] = []
        if let filedSubject { parts.append("Filed: \(filedSubject).") }
        if let openNeed { parts.append("Open: \(openNeed).") }
        if let routedTask { parts.append("Task: \(routedTask).") }
        if parts.isEmpty { return "Nothing is waiting." }
        return parts.joined(separator: " ")
    }

    var voiceAvailable: Bool { stellaOn }
}
