import Foundation

// Ways to reach Stella: a shortcut, the Action button, and the Dynamic Island.
// A prompt is held for review. It is not sent, and a locked phone shows nothing.

enum ReachEntry: String, Equatable, Sendable {
    case shortcut
    case actionButton
    case island
}

struct ReachRequest: Equatable, Sendable {
    var entry: ReachEntry
    var prompt: String
    var unlocked: Bool
}

enum ReachOutcome: Equatable, Sendable {
    case heldForReview(String)
    case refusedLocked
    case islandStatus(String)
}

enum StellaReach {
    static func open(_ request: ReachRequest) -> ReachOutcome {
        guard request.unlocked else { return .refusedLocked }
        switch request.entry {
        case .shortcut, .actionButton:
            return .heldForReview(request.prompt)
        case .island:
            return .islandStatus(request.prompt.isEmpty ? "Stella is ready." : request.prompt)
        }
    }
}
