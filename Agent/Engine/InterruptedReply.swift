import Foundation

/// A turn cut off by app lock, backgrounding or termination leaves an empty assistant
/// placeholder. It is shown as interrupted instead of a blank bubble (device finding 11-29).
enum InterruptedReply {
    static let note = "(No reply: this turn was interrupted before Stella answered. Ask again.)"

    /// True when an assistant message has no visible text, no media and no skill card.
    static func isBlank(isAssistant: Bool, content: String, hasSkill: Bool, hasMedia: Bool) -> Bool {
        guard isAssistant, !hasSkill, !hasMedia else { return false }
        return content.replacingOccurrences(of: "▍", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
