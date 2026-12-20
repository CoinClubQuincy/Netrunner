import AVFoundation
import Foundation
import Speech

/// Live words while the owner speaks to Stella, like ChatGPT's voice input.
///
/// Engine order (all on device, nothing leaves the phone):
/// 1. Apple SpeechAnalyzer + SpeechTranscriber (iOS 26): streaming volatile results,
///    punctuation and casing, Neural Engine. Also produces the final transcript.
/// 2. Fallback: the bundled sherpa-onnx streaming recognizer for the preview; the caller
///    then transcribes the recording with the full-turn sherpa path.
///
/// The microphone tap starts at once and buffers from the first sample, so nothing said
/// before an engine is ready is lost.
@MainActor
final class StellaLiveTranscript: ObservableObject {
    @Published private(set) var text = ""
    /// "apple" or "sherpa": which engine served the current/last turn (for the perf log).
    private(set) var engineName = "sherpa"

    private var engine: AVAudioEngine?
    private var running = false
    private var turnEpoch = StellaVoiceTurnEpoch()
    private var fixtureTask: Task<Void, Never>?

    // Apple path (iOS 26+), held type-erased so the app still runs on iOS 17.
    private var apple: AnyObject?
    private var appleTask: Task<Void, Never>?
    private var appleSession: AnyObject?
    private var finalized = ""
    private var volatileText = ""

    // Fallback path
    private var asr: ASRService?
    private var pending: [Float] = []
    private var streaming = false

    var appleReady: Bool {
        if StellaTranscriptFixture.text != nil { return true }
        if #available(iOS 26.0, *), let a = apple as? AppleSpeechEngine { return a.ready }
        return false
    }

    /// Warm both engines ahead of the first tap. Apple's speech model is a system asset;
    /// if it is not installed yet it is downloaded once (by iOS) and the fallback serves
    /// until then.
    func prewarm(asr: ASRService) {
        if !asr.isAvailable { Task.detached(priority: .userInitiated) { await asr.initialize() } }
        guard appleTask == nil, !appleReady else { return }
        if #available(iOS 26.0, *) {
            let engine = (apple as? AppleSpeechEngine) ?? AppleSpeechEngine()
            apple = engine
            appleTask = Task { [weak self] in
                await engine.prepare()
                if !engine.ready { self?.appleTask = nil }
            }
        }
    }

    func start(asr: ASRService) {
        stop()
        let epoch = turnEpoch.value
        text = ""; finalized = ""; volatileText = ""
        pending = []; streaming = false
        self.asr = asr
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        }
        try? session.setActive(true)
        if let words = StellaTranscriptFixture.text {
            // Simulator test only: recognized words arrive as if spoken, a word at a time,
            // without audio or a speech model. Everything after recognition is the real path.
            engineName = "fixture"
            running = true
            fixtureTask = Task { [weak self] in
                var heard = ""
                try? await Task.sleep(nanoseconds: 2_500_000_000)   // the owner starts talking
                for word in words.split(separator: " ") {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard !Task.isCancelled, let self, self.turnEpoch.accepts(epoch) else { return }
                    heard = heard.isEmpty ? String(word) : heard + " " + word
                    self.text = heard
                }
            }
            return
        }
        let fixture = StellaMicFixture.file()
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hw = fixture?.processingFormat ?? inputNode.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else { return }

        let handler: (AVAudioPCMBuffer) -> Void
        if #available(iOS 26.0, *), let a = apple as? AppleSpeechEngine, a.ready,
           let session = a.begin(hardware: hw, onText: { [weak self] piece, final in
               guard let self, self.turnEpoch.accepts(epoch) else { return }
               self.apply(piece, final: final)
           }) {
            engineName = "apple"
            appleSession = session
            handler = { buffer in session.feed(buffer) }
        } else {
            engineName = "sherpa"
            guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: hw, to: target) else { return }
            let box = ConverterBox(converter: converter, target: target)
            handler = { [weak self] buffer in
                guard let samples = box.convertFloats(buffer), !samples.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.turnEpoch.accepts(epoch) else { return }
                    self.feed(samples)
                }
            }
        }
        if let fixture {
            // Simulator test only: the recorded file stands in for the microphone, at real-time pace.
            running = true
            fixtureTask = Task.detached { await StellaMicFixture.play(fixture, into: handler) }
            NRPerf.mark("live.tap.started", "engine=\(engineName) fixture", since: "mic.tap")
            return
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hw) { buffer, _ in handler(buffer) }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
            running = true
            NRPerf.mark("live.tap.started", "engine=\(engineName)", since: "mic.tap")
        } catch {
            turnEpoch.advance()
            inputNode.removeTap(onBus: 0)
            if #available(iOS 26.0, *) { (appleSession as? AppleSpeechSession)?.cancel() }
            appleSession = nil
            print("[StellaSpeech] live preview unavailable: \(error.localizedDescription)")
        }
    }

    private func apply(_ piece: String, final: Bool) {
        if final {
            finalized = Self.join(finalized, piece)
            volatileText = ""
        } else {
            volatileText = piece
        }
        let shown = Self.join(finalized, volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, !shown.isEmpty { NRPerf.mark("asr.first_partial", "engine=apple", since: "mic.tap") }
        text = shown
    }

    private static func join(_ a: String, _ b: String) -> String {
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if a.last?.isWhitespace == true || b.first?.isWhitespace == true { return a + b }
        return a + " " + b
    }

    private func feed(_ samples: [Float]) {
        guard running, let asr else { return }
        pending += samples
        guard asr.isAvailable else {
            if pending.count > 16_000 * 30 { pending.removeFirst(pending.count - 16_000 * 30) }
            return
        }
        if !streaming { asr.beginStreaming(); streaming = true }
        guard pending.count >= 1_600 else { return }
        let chunk = pending
        pending = []
        let partial = asr.appendStreaming(samples: chunk).text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty, partial != text {
            if text.isEmpty { NRPerf.mark("asr.first_partial", "engine=sherpa", since: "mic.tap") }
            text = Self.readable(partial)
        }
    }

    /// Ends the turn. Apple path: finalizes and returns the final transcript.
    /// Fallback path: returns nil (the caller transcribes the recording).
    func finish() async -> String? {
        let epoch = turnEpoch.value
        stopTap()
        if engineName == "fixture" {
            turnEpoch.advance()
            let heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = epoch
            return heard.isEmpty ? nil : heard
        }
        guard engineName == "apple" else {
            turnEpoch.advance()
            stopFallback()
            return nil
        }
        guard #available(iOS 26.0, *), let session = appleSession as? AppleSpeechSession else {
            turnEpoch.advance()
            return nil
        }
        // A newer recording can start while finalization awaits the analyzer.
        // Never clear its session or return its words as the older turn's result.
        let completed = await session.finish()
        guard turnEpoch.accepts(epoch) else { return nil }
        appleSession = nil
        turnEpoch.advance()
        guard completed, !Task.isCancelled else { return nil }
        let result = Self.join(finalized, volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    /// Abandons the turn without a transcript.
    func stop() {
        turnEpoch.advance()
        stopTap()
        if #available(iOS 26.0, *) { (appleSession as? AppleSpeechSession)?.cancel() }
        appleSession = nil
        stopFallback()
    }

    private func stopTap() {
        fixtureTask?.cancel(); fixtureTask = nil
        guard running || engine != nil else { return }
        running = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func stopFallback() {
        if streaming { asr?.cancelStreaming() }
        streaming = false
        asr = nil
        pending = []
    }

    func clear() { text = "" }

    /// The fallback English model emits upper case; show it as a sentence.
    static func readable(_ raw: String) -> String {
        guard raw == raw.uppercased(), raw.rangeOfCharacter(from: .lowercaseLetters) == nil else { return raw }
        let lower = raw.lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}

/// Apple's on-device speech model: availability, one-time system asset install, format.
@available(iOS 26.0, *)
@MainActor
private final class AppleSpeechEngine {
    private(set) var locale: Locale?
    private(set) var format: AVAudioFormat?
    var ready: Bool { locale != nil && format != nil }

    func prepare() async {
        guard !ready, SpeechTranscriber.isAvailable else {
            if !SpeechTranscriber.isAvailable { print("[StellaSpeech] Apple SpeechTranscriber unavailable; using fallback") }
            return
        }
        var resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if resolved == nil { resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = resolved else { print("[StellaSpeech] no supported locale; using fallback"); return }
        let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if await AssetInventory.status(forModules: [probe]) != .installed {
            guard !NetRunnerNetworkPolicy.isolated, !Task.isCancelled else { return }
            NRPerf.mark("speech.apple.download")
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                    guard !NetRunnerNetworkPolicy.isolated, !Task.isCancelled else { return }
                    try await request.downloadAndInstall()
                }
            } catch {
                print("[StellaSpeech] Apple speech model not installed: \(error.localizedDescription)")
            }
        }
        guard await AssetInventory.status(forModules: [probe]) == .installed,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe]) else {
            print("[StellaSpeech] Apple speech model not ready; using fallback")
            return
        }
        self.locale = locale
        self.format = format
        NRPerf.mark("speech.apple.ready", "locale=\(locale.identifier) rate=\(Int(format.sampleRate))")
    }

    func begin(hardware: AVAudioFormat, onText: @escaping @MainActor (String, Bool) -> Void) -> AppleSpeechSession? {
        guard let locale, let format, let converter = AVAudioConverter(from: hardware, to: format) else { return nil }
        return AppleSpeechSession(locale: locale, format: format, converter: converter, onText: onText)
    }
}

/// One spoken turn: audio-thread buffers in, volatile and final text out.
@available(iOS 26.0, *)
private final class AppleSpeechSession: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let box: ConverterBox
    private var resultsTask: Task<Void, Never>?

    init(locale: Locale, format: AVAudioFormat, converter: AVAudioConverter, onText: @escaping @MainActor (String, Bool) -> Void) {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        self.continuation = continuation
        self.box = ConverterBox(converter: converter, target: format)
        resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters)
                    let final = result.isFinal
                    await MainActor.run { onText(piece, final) }
                }
            } catch {
                print("[StellaSpeech] results ended: \(error.localizedDescription)")
            }
        }
        Task {
            do {
                try await analyzer.prepareToAnalyze(in: format)
                try await analyzer.start(inputSequence: stream)
            } catch {
                print("[StellaSpeech] analyzer failed: \(error.localizedDescription)")
            }
        }
    }

    /// Called on the audio thread.
    func feed(_ buffer: AVAudioPCMBuffer) {
        if let converted = box.convertBuffer(buffer) { continuation.yield(AnalyzerInput(buffer: converted)) }
    }

    func finish() async -> Bool {
        continuation.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch {
            print("[StellaSpeech] finalize failed: \(error.localizedDescription)")
            resultsTask?.cancel()
            await analyzer.cancelAndFinishNow()
            return false
        }
        await resultsTask?.value
        return !Task.isCancelled
    }

    func cancel() {
        continuation.finish()
        resultsTask?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// Audio-thread conversion to the engine's format.
private final class ConverterBox: @unchecked Sendable {
    let converter: AVAudioConverter
    let target: AVAudioFormat
    init(converter: AVAudioConverter, target: AVAudioFormat) { self.converter = converter; self.target = target }

    func convertBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return out
    }

    func convertFloats(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let out = convertBuffer(buffer), let data = out.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}

/// Recognized words for simulator UI tests (`-NRTranscriptFixture "<words>"`), for journeys that
/// test what happens after speech recognition on simulators without a speech model. Compiled
/// only into Debug simulator builds; the device app always uses real recognition.
enum StellaTranscriptFixture {
    static var text: String? {
        #if DEBUG && targetEnvironment(simulator)
        guard let t = UserDefaults.standard.string(forKey: "NRTranscriptFixture"),
              !t.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return String(t.prefix(200))
        #else
        return nil
        #endif
    }
}

/// Controlled audio for simulator UI tests (`-NRMicFixture <file in Documents>`). Compiled
/// only into Debug simulator builds; the device app always uses the real microphone.
enum StellaMicFixture {
    static var active: Bool { file() != nil }

    static func file() -> AVAudioFile? {
        #if DEBUG && targetEnvironment(simulator)
        guard let name = UserDefaults.standard.string(forKey: "NRMicFixture"), !name.isEmpty, !name.contains("/"),
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return try? AVAudioFile(forReading: dir.appendingPathComponent(name))
        #else
        return nil
        #endif
    }

    static func play(_ file: AVAudioFile, into handler: (AVAudioPCMBuffer) -> Void) async {
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)   // 100 ms
        while !Task.isCancelled {
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                  (try? file.read(into: buf, frameCount: chunk)) != nil, buf.frameLength > 0 else { break }
            handler(buf)
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
