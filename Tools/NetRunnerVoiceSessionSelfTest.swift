#if DEBUG
import Foundation

// Stella Live voice pillar — hands-free session state machine, deterministic self-test
// (DEBUG + simulator only).
//
// The live audio stack (AVAudioEngine capture, SFSpeechRecognizer STT, TTS, VAD) is exercised by
// the live-model journey; what is DETERMINISTIC and proven here is the session logic around it:
//   • explicit activation gates all listening — Stella is not always-on (idle has no mic/wake);
//   • the full turn cycle listening -> capturing -> processing -> speaking -> listening;
//   • full-duplex BARGE-IN — the owner can interrupt Stella mid-speech and be captured at once;
//   • cancel drops the current turn back to listening; deactivate from ANY state returns to idle;
//   • fail-closed — an invalid transition throws rather than silently advancing;
//   • voice is NEVER authentication — authenticationAllowed is a false constant.
enum NetRunnerVoiceSessionSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        func threw(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }

        // Voice is never authentication — a hard constant, not a per-session flag.
        guard VoiceSession.authenticationAllowed == false else { return fail("voice treated as auth") }

        // Initial state: idle, not active, no wake listening.
        var s = VoiceSession()
        guard s.state == .idle, s.isActive == false, s.isWakeListeningLive == false else { return fail("initial state") }

        do {
            // Activation gates listening.
            try s.apply(.activate)
            guard s.state == .listening, s.isActive, s.isWakeListeningLive else { return fail("activate") }
            // Full turn cycle.
            try s.apply(.speechStarted); guard s.state == .capturing else { return fail("speechStarted") }
            try s.apply(.speechEnded);   guard s.state == .processing else { return fail("speechEnded") }
            try s.apply(.responseReady); guard s.state == .speaking else { return fail("responseReady") }
            try s.apply(.ttsFinished);   guard s.state == .listening else { return fail("ttsFinished") }

            // Barge-in: interrupt Stella's speech, capture the owner immediately.
            try s.apply(.speechStarted); try s.apply(.speechEnded); try s.apply(.responseReady)
            guard s.state == .speaking else { return fail("reach speaking for barge-in") }
            try s.apply(.bargeIn); guard s.state == .capturing else { return fail("barge-in") }

            // Cancel from capturing/processing/speaking returns to listening.
            try s.apply(.cancel); guard s.state == .listening else { return fail("cancel from capturing") }
            try s.apply(.speechStarted); try s.apply(.speechEnded)
            try s.apply(.cancel); guard s.state == .listening else { return fail("cancel from processing") }
            try s.apply(.speechStarted); try s.apply(.speechEnded); try s.apply(.responseReady)
            try s.apply(.cancel); guard s.state == .listening else { return fail("cancel from speaking") }

            // Deactivate from any state -> idle (and wake listening goes dead).
            try s.apply(.speechStarted); try s.apply(.deactivate)
            guard s.state == .idle, s.isWakeListeningLive == false else { return fail("deactivate to idle") }
        } catch { return fail("valid path threw \(error)") }

        // Fail-closed: invalid transitions throw rather than advancing.
        func after(_ events: [VoiceEvent]) -> VoiceSession { var v = VoiceSession(); for e in events { try? v.apply(e) }; return v }
        var idle = VoiceSession()
        guard threw({ try idle.apply(.speechStarted) }),   // can't capture before activation
              threw({ try idle.apply(.bargeIn) }),          // nothing to interrupt
              threw({ try idle.apply(.responseReady) }) else { return fail("idle not fail-closed") }
        var listening = after([.activate])
        guard threw({ try listening.apply(.responseReady) }),  // nothing captured yet
              threw({ try listening.apply(.ttsFinished) }) else { return fail("listening not fail-closed") }
        var processing = after([.activate, .speechStarted, .speechEnded])
        guard threw({ try processing.apply(.ttsFinished) }),
              threw({ try processing.apply(.bargeIn) }) else { return fail("processing not fail-closed") }

        return Outcome(ok: true, summary: "VOICE PASS session+bargein+noauth")
        #else
        return Outcome(ok: false, summary: "VOICE simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "VOICE FAIL \(why)") }
}
#endif
