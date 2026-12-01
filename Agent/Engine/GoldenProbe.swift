import Foundation

/// Records what Stella decided during a golden run. While active, every tool call is
/// answered with a dry-run result instead of executing: nothing is sent, written, read
/// from private stores or shown for consent.
@MainActor
enum GoldenProbe {
    static private(set) var active = false
    static var turn = GoldenTurnObservation()
    /// "<case id>-<turn>" for the per-turn prompt dump (debug simulator).
    static var promptLabel = ""

    static func begin() { active = true; turn = GoldenTurnObservation() }
    static func end() { active = false }
    static func resetTurn() { turn = GoldenTurnObservation() }

    static func routed(_ skills: [String]) { if active { turn.routedSkills = skills } }
    static func loaded(_ skill: String) { if active, !skill.isEmpty { turn.loadedSkills.append(skill) } }

    static func dryRun(_ name: String, valid: Bool, arguments: [String: Any] = [:]) -> String {
        let text = arguments.mapValues { v -> String in
            if let s = v as? String { return s }
            if let a = v as? [Any] { return a.map { "\($0)" }.joined(separator: ",") }
            return "\(v)"
        }
        turn.tools.append(GoldenToolCall(name: name, argumentsValid: valid, arguments: text))
        return successPayload(result: "Golden test dry run: \(name) was not executed. Tell the owner what you would have done.")
    }
}
