import AVFoundation
import Foundation

/// Speaks Stella's reply to a spoken message while it is still being written: each finished
/// sentence is queued the moment it appears, so speech starts with the first sentence instead
/// of after the whole reply. Tapping the mic (or Stop) interrupts at once (barge-in).
/// On-device system voice; nothing leaves the phone.
@MainActor
final class StellaReplySpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false

    private let synth = AVSpeechSynthesizer()
    private var armed = false
    private var spokenUpTo = 0          // characters of the cleaned reply already queued
    private var queued = 0
    private var firstSpoken = false

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Call when a spoken message is sent; the next reply is read aloud.
    func arm() {
        interrupt()
        armed = true
        spokenUpTo = 0
        firstSpoken = false
    }

    /// Feed the reply text so far. Speaks whole sentences only, unless `final`.
    func update(_ reply: String, final: Bool) {
        guard armed else { return }
        let clean = Self.speakable(reply)
        guard clean.count > spokenUpTo else {
            if final { armed = false }
            return
        }
        let (pieces, next) = Self.completeSentences(clean, from: spokenUpTo, final: final)
        spokenUpTo = next
        for piece in pieces { say(piece) }
        if final { armed = false }
    }

    /// The sentences of `clean` after character `offset` that are complete (end mark followed by
    /// whitespace), or everything when `final`; one utterance per sentence, in order, each once.
    /// Returns the new offset. Pure, so the voice benchmark checks the exact splitter in use.
    static func completeSentences(_ clean: String, from offset: Int, final: Bool) -> ([String], Int) {
        guard clean.count > offset else { return ([], offset) }
        let rest = clean[clean.index(clean.startIndex, offsetBy: offset)...]
        var cuts: [String.Index] = []
        var i = rest.startIndex
        while i < rest.endIndex {
            let next = rest.index(after: i)
            if ".!?\n".contains(rest[i]), next < rest.endIndex, rest[next].isWhitespace { cuts.append(next) }
            i = next
        }
        if final { cuts.append(rest.endIndex) }
        var pieces: [String] = []
        var from = rest.startIndex
        for cut in cuts where cut > from {
            let piece = rest[from..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
            from = cut
        }
        return (pieces, offset + rest.distance(from: rest.startIndex, to: from))
    }

    /// Barge-in: stop speaking now and drop the rest of this reply.
    func interrupt() {
        armed = false
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        queued = 0
        speaking = false
    }

    /// A verified outcome that arrives after Stella's reply (a Cyberdeck run's final report).
    /// ContentView calls this only when the owner gave the objective by voice and is not
    /// talking now, so a spoken objective gets a spoken result.
    func announce(_ text: String) {
        let clean = Self.speakable(text)
        guard !clean.isEmpty else { return }
        NRPerf.mark("tts.announce", "chars=\(clean.count)")
        say(clean)
    }

    private func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        u.prefersAssistiveTechnologySettings = false
        if !firstSpoken {
            firstSpoken = true
            NRPerf.mark("tts.first_sentence", "chars=\(text.count)", since: "turn.send")
        }
        queued += 1
        speaking = true
        synth.speak(u)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.speaking = false }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.speaking = false }
        }
    }

    /// Stella's one canonical voice (see StellaVoice).
    private static let voice: AVSpeechSynthesisVoice? = StellaVoice.voice()

    /// Text as it should be heard: no tool markup, thinking, code or markdown symbols.
    static func speakable(_ raw: String) -> String {
        var s = raw
        for (open, close) in [("<think>", "</think>"), ("<tool_call>", "</tool_call>"), ("```", "```")] {
            while let a = s.range(of: open) {
                if let b = s.range(of: close, range: a.upperBound..<s.endIndex) {
                    s.removeSubrange(a.lowerBound..<b.upperBound)
                } else {
                    s.removeSubrange(a.lowerBound..<s.endIndex)   // still streaming: hold the rest
                }
            }
        }
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_`#>|]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*[-•]\s+"#, with: "", options: .regularExpression)
        return s
    }
}
