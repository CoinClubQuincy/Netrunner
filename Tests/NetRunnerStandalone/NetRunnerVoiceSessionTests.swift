import Foundation

// Standalone regression suite for the Stella Live pillar: voice session state machine, the
// activation gate on wake listening, barge-in, and the voice-is-never-authentication invariant.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerVoiceSession.swift.

@main
enum NetRunnerVoiceSessionTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        voiceNeverAuthenticates()
        activationGatesListening()
        fullTurnCycle()
        bargeInInterruptsSpeech()
        invalidTransitionsRejected()
        print("\nAll \(passed) NetRunner voice checks passed.")
    }

    static func voiceNeverAuthenticates() {
        require(VoiceSession.authenticationAllowed == false, "voice: authentication is never allowed")
    }

    static func activationGatesListening() {
        var s = VoiceSession()
        require(s.state == .idle, "voice: starts idle")
        require(s.isWakeListeningLive == false, "voice: no wake listening while idle")
        try! s.apply(.activate)
        require(s.state == .listening, "voice: activate -> listening")
        require(s.isWakeListeningLive, "voice: wake listening live only once active")
        try! s.apply(.deactivate)
        require(s.state == .idle && s.isWakeListeningLive == false, "voice: deactivate stops listening")
    }

    static func fullTurnCycle() {
        var s = VoiceSession()
        try! s.apply(.activate)
        try! s.apply(.speechStarted); require(s.state == .capturing, "voice: speech onset -> capturing")
        try! s.apply(.speechEnded);  require(s.state == .processing, "voice: end-of-turn -> processing")
        try! s.apply(.responseReady); require(s.state == .speaking, "voice: response -> speaking")
        try! s.apply(.ttsFinished);  require(s.state == .listening, "voice: tts done -> listening")
    }

    static func bargeInInterruptsSpeech() {
        var s = VoiceSession()
        try! s.apply(.activate)
        try! s.apply(.speechStarted); try! s.apply(.speechEnded); try! s.apply(.responseReady)
        require(s.state == .speaking, "voice: Stella speaking")
        try! s.apply(.bargeIn)
        require(s.state == .capturing, "voice: barge-in interrupts TTS and captures the owner")
    }

    static func invalidTransitionsRejected() {
        var s = VoiceSession()
        var threw = false
        do { try s.apply(.speechStarted) } catch { threw = true }  // can't hear speech while idle
        require(threw, "voice: speech while idle rejected")
        require(s.state == .idle, "voice: state unchanged after rejected transition")

        try! s.apply(.activate)
        var threw2 = false
        do { try s.apply(.bargeIn) } catch { threw2 = true }       // barge-in only valid while speaking
        require(threw2, "voice: barge-in while listening rejected")
    }
}
