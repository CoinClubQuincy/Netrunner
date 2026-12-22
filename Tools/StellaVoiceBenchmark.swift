import AVFoundation
import Foundation

#if DEBUG
/// Voice benchmark for the speech path the app actually uses (StellaVoice + AVSpeechSynthesizer,
/// the same voice StellaReplySpeaker speaks with). DEBUG only, launch flag -NRVoiceBenchmark YES.
/// Writes Documents/voice-benchmark/voice-benchmark.json and one .caf per phrase.
///
/// Measured: time to first audio buffer, total synthesis time, audio duration and real-time
/// factor per phrase (names, numbers, code, project terms); streaming sentence delivery (each
/// sentence exactly once, in order, none dropped, none duplicated); barge-in (after interrupt,
/// nothing more is spoken and the speaker is idle); cancellation latency of a live utterance.
/// Not measurable in the simulator: sherpa-onnx/Piper (stubbed out there) and Kokoro (linked via
/// FluidAudio but not used by the app); those comparisons need the Duo.
@MainActor
enum StellaVoiceBenchmark {
    struct PhraseResult: Codable {
        let id: String
        let text: String
        let firstAudioMs: Double?
        let synthesisMs: Double
        let audioSeconds: Double
        let realTimeFactor: Double
        let audioFile: String?
    }
    struct Report: Codable {
        let benchmark: String
        let evidenceClass: String
        let environment: String
        let voice: String
        let voiceQuality: String
        let timestamp: String
        let phrases: [PhraseResult]
        let sentenceDelivery: [String: String]
        let bargeIn: [String: String]
        let cancellationMs: Double?
        let notMeasured: [String]
        let pass: Bool
    }

    static let phrases: [(String, String)] = [
        ("names", "Stella, NetRunner, Bureauify and ARC are connected."),
        ("numbers", "Build 1.4.0 finished in 46.8 seconds; 106 tests passed and 3 were skipped."),
        ("code", "Commit a81379b changed DeveloperMode.swift and SealedGateway.swift."),
        ("terms", "The Intelligence Object reports the Mac as conflicted and the health check as stale."),
        ("long", "I prepared the release, but I cannot publish it without your fingerprint approval. The build passed, the deployment is still blocked, and yesterday's health check needs revalidation before I rely on it."),
    ]

    static func run() async -> (ok: Bool, summary: String) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("voice-benchmark", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let voice = StellaVoice.voice()
        var results: [PhraseResult] = []
        for (id, text) in phrases {
            results.append(await synthesize(id: id, text: text, voice: voice, dir: dir))
        }
        let delivery = sentenceDelivery()
        let barge = await bargeIn()
        let cancel = await cancellationLatency(voice: voice)
        let audioOK = results.allSatisfy { $0.audioSeconds > 0.3 && $0.firstAudioMs != nil }
        let ok = audioOK && delivery["result"] == "pass" && barge["result"] == "pass" && (cancel ?? 9999) < 500
        let report = Report(
            benchmark: "StellaVoiceBenchmark v1", evidenceClass: "SIMULATOR",
            environment: "iOS Simulator \(ProcessInfo.processInfo.operatingSystemVersionString), system speech path",
            voice: voice?.identifier ?? "system default", voiceQuality: voice.map { "\($0.quality.rawValue)" } ?? "-",
            timestamp: ISO8601DateFormatter().string(from: Date()), phrases: results, sentenceDelivery: delivery,
            bargeIn: barge, cancellationMs: cancel,
            notMeasured: ["sherpa-onnx / Piper (stubbed out in simulator builds)",
                          "Kokoro via FluidAudio (linked, not used by the app)",
                          "audible output, battery and memory on the Duo"],
            pass: ok)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(report).write(to: dir.appendingPathComponent("voice-benchmark.json"))
        let first = results.compactMap(\.firstAudioMs)
        let summary = String(format: "%@ first audio %.0f–%.0f ms · RTF %.2f · sentences %@ · barge-in %@ · cancel %@",
                             ok ? "PASS" : "FAIL", first.min() ?? -1, first.max() ?? -1,
                             results.map(\.realTimeFactor).max() ?? -1, delivery["result"] ?? "?", barge["result"] ?? "?",
                             cancel.map { String(format: "%.0f ms", $0) } ?? "n/a")
        return (ok, summary)
    }

    /// Offline synthesis of one phrase with the app's voice and rate.
    private static func synthesize(id: String, text: String, voice: AVSpeechSynthesisVoice?, dir: URL) async -> PhraseResult {
        let synth = AVSpeechSynthesizer()
        let u = AVSpeechUtterance(string: StellaReplySpeaker.speakable(text))
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        let start = Date()
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var first: Double?; var last = Date(); var frames: AVAudioFrameCount = 0
            var rate: Double = 22050; var file: AVAudioFile?; var ended = false
            func with<T>(_ f: (Box) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(self) }
        }
        let box = Box()
        let url = dir.appendingPathComponent("\(id).caf")
        synth.write(u) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            box.with { b in
                if pcm.frameLength == 0 { b.ended = true; return }
                if b.first == nil { b.first = Date().timeIntervalSince(start) * 1000 }
                b.last = Date(); b.frames += pcm.frameLength; b.rate = pcm.format.sampleRate
                if b.file == nil { b.file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings) }
                try? b.file?.write(from: pcm)
            }
        }
        // Done on the terminating empty buffer, after 0.8 s of silence once audio has started
        // (some simulator voices never send the terminator), or at a hard 10 s limit.
        while true {
            let state = box.with { ($0.ended, $0.first, $0.last) }
            if state.0 { break }
            if state.1 != nil && Date().timeIntervalSince(state.2) > 0.8 { break }
            if Date().timeIntervalSince(start) > 10 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        synth.stopSpeaking(at: .immediate)
        let (first, frames, rate, ended) = box.with { ($0.first, $0.frames, $0.rate, $0.ended) }
        box.with { $0.file = nil }
        _ = ended
        let total = (first != nil && !ended ? box.with { $0.last } : Date()).timeIntervalSince(start) * 1000
        let seconds = Double(frames) / rate
        return PhraseResult(id: id, text: text, firstAudioMs: first, synthesisMs: total, audioSeconds: seconds,
                            realTimeFactor: seconds > 0 ? (total / 1000) / seconds : 0,
                            audioFile: frames > 0 ? url.lastPathComponent : nil)
    }

    /// Streaming delivery through the real splitter: tokens arrive in small chunks.
    private static func sentenceDelivery() -> [String: String] {
        let reply = "The build passed. The deployment is still blocked! Should I revalidate the health check? Then I will report back."
        let expected = ["The build passed.", "The deployment is still blocked!", "Should I revalidate the health check?", "Then I will report back."]
        var spoken: [String] = []
        var offset = 0
        var i = reply.startIndex
        while i < reply.endIndex {
            let j = reply.index(i, offsetBy: 7, limitedBy: reply.endIndex) ?? reply.endIndex
            let so_far = String(reply[reply.startIndex..<j])
            let (pieces, next) = StellaReplySpeaker.completeSentences(StellaReplySpeaker.speakable(so_far), from: offset, final: j == reply.endIndex)
            spoken += pieces; offset = next; i = j
        }
        let ok = spoken == expected
        return ["result": ok ? "pass" : "fail", "expected": expected.joined(separator: " | "), "spoken": spoken.joined(separator: " | ")]
    }

    /// Barge-in on the real speaker: after interrupt nothing more of that reply is spoken.
    private static func bargeIn() async -> [String: String] {
        let s = StellaReplySpeaker()
        s.arm()
        s.update("First sentence is long enough to keep speaking for a moment. Second sentence follows. ", final: false)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let wasSpeaking = s.speaking
        let t = Date()
        s.interrupt()
        let idleAfter = !s.speaking
        s.update("First sentence is long enough to keep speaking for a moment. Second sentence follows. Third arrives late.", final: true)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let ok = wasSpeaking && idleAfter && !s.speaking
        return ["result": ok ? "pass" : "fail", "speakingBefore": "\(wasSpeaking)", "idleAfterInterrupt": "\(idleAfter)",
                "lateTextSpoken": "\(s.speaking)", "interruptMs": String(format: "%.1f", Date().timeIntervalSince(t) * 1000 - 300)]
    }

    /// Time from stopSpeaking(.immediate) to the synthesizer's didCancel (bounded polling, never hangs).
    private static func cancellationLatency(voice: AVSpeechSynthesisVoice?) async -> Double? {
        final class Probe: NSObject, AVSpeechSynthesizerDelegate {
            var started = false
            var cancelledAt: Date?
            func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { started = true }
            func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { cancelledAt = Date() }
        }
        let synth = AVSpeechSynthesizer()
        let probe = Probe()
        synth.delegate = probe
        let u = AVSpeechUtterance(string: phrases.last!.1)
        u.voice = voice
        synth.speak(u)
        for _ in 0..<100 where !probe.started { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard probe.started else { synth.stopSpeaking(at: .immediate); return nil }
        try? await Task.sleep(nanoseconds: 400_000_000)
        let t = Date()
        synth.stopSpeaking(at: .immediate)
        for _ in 0..<200 where probe.cancelledAt == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        return probe.cancelledAt.map { $0.timeIntervalSince(t) * 1000 }
    }
}
#endif
