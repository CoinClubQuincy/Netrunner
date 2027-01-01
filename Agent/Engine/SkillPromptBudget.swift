import Foundation

/// First-turn skill prompts can exceed the model budget even when history is empty.
/// History trim cannot shrink a skill body. Compact the skill schema before rejecting.
enum SkillPromptBudget {
    enum Action: Equatable {
        case sendFull
        case sendCompact
        case reject
    }

    static func exceeds(promptTokens: Int, reservedOutputTokens: Int, budget: Int) -> Bool {
        promptTokens + reservedOutputTokens > budget
    }

    static func action(
        fullPromptTokens: Int,
        compactPromptTokens: Int,
        reservedOutputTokens: Int,
        budget: Int
    ) -> Action {
        if !exceeds(promptTokens: fullPromptTokens, reservedOutputTokens: reservedOutputTokens, budget: budget) {
            return .sendFull
        }
        if !exceeds(promptTokens: compactPromptTokens, reservedOutputTokens: reservedOutputTokens, budget: budget) {
            return .sendCompact
        }
        return .reject
    }
}
