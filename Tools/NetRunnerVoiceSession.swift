import Foundation

// NetRunner Stella Live pillar — hands-free voice session state machine (pure logic).
//
// Models a full-duplex conversational session: explicit activation gates all listening (Stella
// is not always-on), end-of-turn hands off to thinking, and BARGE-IN lets the owner interrupt
// Stella's speech mid-utterance and be heard immediately. Two invariants are encoded:
//   * Wake-word / continuous listening is live ONLY while a session is explicitly active.
//   * Voice is never authentication. `authenticationAllowed` is always false; a consequential
//     action heard by voice must still pass deterministic Authority (see ACP/Vault gates).
//
// The audio stack (AVAudioEngine capture, SFSpeechRecognizer streaming STT, TTS, VAD DSP,
// AirPods/Bluetooth routing, echo cancellation) is app-target and in the native-build register.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py.

public enum VoiceState: Equatable, Sendable {
    case idle          // not activated; no microphone, no wake listening
    case listening     // activated, waiting for the owner to speak
    case capturing     // owner is speaking; transcribing
    case processing    // end of turn; Stella is thinking / acting
    case speaking      // Stella is talking back (TTS)
}

public enum VoiceEvent: Equatable, Sendable {
    case activate
    case deactivate
    case speechStarted      // VAD detected speech onset
    case speechEnded        // VAD detected end-of-turn
    case responseReady      // a reply is ready to speak
    case ttsFinished        // Stella finished speaking
    case bargeIn            // owner started speaking while Stella was speaking
    case cancel             // drop the current turn, return to listening
}

public struct VoiceSession: Equatable, Sendable {
    public private(set) var state: VoiceState
    public init() { self.state = .idle }

    /// Voice is never authentication. This is a constant, exposed so callers cannot treat a
    /// voice session as proof of identity.
    public static let authenticationAllowed = false

    /// Wake-word / continuous listening is only live while the session is active.
    public var isWakeListeningLive: Bool { state != .idle }
    public var isActive: Bool { state != .idle }

    public enum TransitionError: Error, Equatable { case invalid(from: VoiceState, event: VoiceEvent) }

    public mutating func apply(_ event: VoiceEvent) throws {
        switch (state, event) {
        case (_, .deactivate):
            state = .idle
        case (.idle, .activate):
            state = .listening
        case (.listening, .speechStarted):
            state = .capturing
        case (.capturing, .speechEnded):
            state = .processing
        case (.capturing, .cancel):
            state = .listening
        case (.processing, .responseReady):
            state = .speaking
        case (.processing, .cancel):
            state = .listening
        case (.speaking, .ttsFinished):
            state = .listening
        case (.speaking, .bargeIn):
            // Full-duplex interrupt: the owner speaks over Stella; stop TTS and capture at once.
            state = .capturing
        case (.speaking, .cancel):
            state = .listening
        default:
            throw TransitionError.invalid(from: state, event: event)
        }
    }
}
