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

    /// Drops each interrupted exchange (the note and the unanswered user turn before it)
    /// from what the model sees. A reply that merely quotes the note is kept.
    /// A user turn with no reply at all (the app was killed before even a blank reply was
    /// saved) is dropped too: one followed directly by another user turn, and, when
    /// `priorOnly` (history before the current turn), one left at the end. Otherwise the
    /// model answers that old message instead of the new one (J3, 12-03: "Make a Cyberdeck
    /// plan…" was answered "Understood. Your project is called Eden.").
    static func modelHistory<M>(_ messages: [M], isUser: (M) -> Bool, isAssistant: (M) -> Bool,
                                content: (M) -> String, priorOnly: Bool = false) -> [M] {
        var out: [M] = []
        out.reserveCapacity(messages.count)
        for message in messages {
            if isAssistant(message), content(message) == note {
                if let last = out.last, isUser(last) { out.removeLast() }
                continue
            }
            if isUser(message), let last = out.last, isUser(last) { out.removeLast() }
            out.append(message)
        }
        if priorOnly, let last = out.last, isUser(last) { out.removeLast() }
        return out
    }
}
