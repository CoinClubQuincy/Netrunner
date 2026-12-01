import Foundation

/// Instant, deterministic replacement for the DialogueAct model probe (single-pass turns).
/// On the phone that probe cost a full extra model prefill (1.5-12 s) on every follow-up.
/// These rules only decide how a message relates to the previous tool result; anything
/// they cannot place is treated as conversation and the main reply (which sees history and
/// can call tools itself) handles it.
enum QuickDialogueAct {
    struct Decision: Equatable {
        let act: String          // DialogueAct raw value
        let executeTool: Bool
        let targetsPrevious: Bool
    }

    static func classify(_ text: String) -> Decision {
        let words = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" }
            .map(String.init)
        let t = words.joined(separator: " ")
        func starts(_ prefixes: [String]) -> Bool { prefixes.contains { t == $0 || t.hasPrefix($0 + " ") } }
        func has(_ phrases: [String]) -> Bool { phrases.contains { " \(t) ".contains(" \($0) ") } }

        if starts(["cancel", "stop", "never mind", "nevermind", "forget it", "don't", "do not"]) {
            return .init(act: "cancel_or_reject", executeTool: false, targetsPrevious: true)
        }
        if has(["again", "refresh", "update it", "re-run", "rerun", "check again", "try again", "latest"]) && words.count <= 8 {
            return .init(act: "refresh_result", executeTool: true, targetsPrevious: true)
        }
        if starts(["no", "not", "actually", "i meant", "instead", "make it", "change it", "use"]) && words.count <= 12 {
            return .init(act: "correct_parameters", executeTool: true, targetsPrevious: true)
        }
        if starts(["and", "what about", "how about", "also", "then", "next"]) && words.count <= 10 {
            return .init(act: "continue_task", executeTool: true, targetsPrevious: true)
        }
        if starts(["why", "explain", "what does that mean", "what do you mean", "how come"]) && words.count <= 12 {
            return .init(act: "explain_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["are you sure", "is that right", "is that correct", "really"]) {
            return .init(act: "verify_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["translate that", "summarize that", "shorten that", "rewrite that", "make that"]) {
            return .init(act: "transform_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["thanks", "thank you", "ok", "okay", "cool", "great", "nice", "hi", "hello", "hey"]) && words.count <= 6 {
            return .init(act: "chitchat", executeTool: false, targetsPrevious: false)
        }
        return .init(act: "new_task", executeTool: true, targetsPrevious: false)
    }

    /// A request to create a Cyberdeck plan owns the turn: the plan's own words ("Steps: …",
    /// "check my calendar module", "health endpoint") describe the work, they are not requests
    /// to those skills. Matching them sent plan requests to the multi-skill planner, which
    /// failed (simulator Journey 3, 11-30).
    static func planRequestOwnsTurn(_ text: String) -> Bool {
        let t = text.lowercased()
        let phrases = ["cyberdeck plan", "make a plan", "create a plan", "new plan called",
                       "plan called", "build plan", "make a cyberdeck", "create a cyberdeck"]
        return phrases.contains { t.contains($0) }
    }

    /// A reply that says an action was carried out ("Activated X.", "I've sent the email",
    /// "The reminder has been created") on a turn where no tool ran. Simulator Journey 4
    /// (11-30): the model answered "Activated 'Morning check'" with tools off.
    static func claimsExecution(_ reply: String) -> Bool {
        let t = reply.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let verbs = "activated|ran|executed|started|sent|created|scheduled|deleted|removed|saved|booked|paid|pushed|deployed|turned on|turned off|added|launched"
        let patterns = [
            "^(done[.!,]?\\s+)?(\(verbs))\\s+(the|your|a|an|it|that|this|'|\"|\u{2018}|\u{201C})",
            "\\bi(?:'ve| have)?\\s+(?:just\\s+|now\\s+|already\\s+|successfully\\s+)?(\(verbs)|run)\\b",
            "\\b(?:has|have)\\s+been\\s+(?:successfully\\s+)?(\(verbs)|run)\\b",
            "\\bsuccessfully\\s+(\(verbs))\\b",
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    static let noToolRanNote = "(Nothing was run for this reply: no tool was used. Ask again if you want it done.)"
}
