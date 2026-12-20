import Foundation

/// Commentary Stella's turn-taking: when the owner has finished speaking, and when Stella should
/// listen again. Pure, so the conversational loop is testable without a microphone.
///
/// Commentary Stella shares Base Stella's conversation: a finished commentary turn is sent
/// through the same engine (same transcript, same tools, same Intelligence Object context), so
/// "forwarding" to Base Stella is the normal send path, and its structured result stays in the
/// console. Consequential actions keep their existing consent and biometric gates.
struct StellaCommentaryTurn {
    /// Silence after the last new words that ends the owner's turn.
    static let endOfTurnSilence: TimeInterval = 1.3
    /// Pause after Stella finishes speaking before she listens again.
    static let relistenDelay: TimeInterval = 0.4

    private(set) var lastText = ""
    private(set) var lastChange: Date?

    /// Record the live transcript as it updates.
    mutating func heard(_ text: String, at now: Date) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != lastText else { return }
        lastText = t
        lastChange = now
    }

    /// The owner's turn is over: words were heard and nothing new arrived for the silence window.
    func turnIsOver(at now: Date) -> Bool {
        guard !lastText.isEmpty, let lastChange else { return false }
        return now.timeIntervalSince(lastChange) >= Self.endOfTurnSilence - 0.001   // date-math tolerance
    }

    mutating func reset() {
        lastText = ""
        lastChange = nil
    }

    /// Listen again after Stella stops speaking, only while the conversation is open and idle.
    static func shouldRelisten(open: Bool, wasSpeaking: Bool, nowSpeaking: Bool,
                               generating: Bool, recording: Bool) -> Bool {
        open && wasSpeaking && !nowSpeaking && !generating && !recording
    }
}
