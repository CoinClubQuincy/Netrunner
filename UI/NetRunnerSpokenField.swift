import SwiftUI
import UIKit

// MARK: - Keyboard-free value entry (E13 / A03)
//
// Replaces every TextField / TextEditor in NetRunner-owned UI. The value is
// shown as selectable text; it changes only by speech (on-device ASR, reviewed
// in place) or explicit paste. Never used for secrets: those use the
// paste-only credential control.

@MainActor
final class NRSpeech: ObservableObject {
    static let shared = NRSpeech()
    @Published private(set) var activeField: UUID?
    @Published private(set) var busy = false
    private let capture = AudioCaptureService()
    private let asr = ASRService()

    var available: Bool { LiveModelDefinition.isAvailable || Self.testText != nil }

    #if DEBUG && targetEnvironment(simulator)
    /// Simulator UI tests only (`-NRTestSpeechText "words"`): stands in for the microphone and
    /// ASR so the routing of spoken words can be driven by XCUITest. Each capture yields
    /// "<words> <n>". Never in release builds.
    private static let testText: String? = UserDefaults.standard.string(forKey: "NRTestSpeechText").flatMap { $0.isEmpty ? nil : $0 }
    private var testCaptures = 0
    #else
    private static let testText: String? = nil
    #endif

    func toggle(field: UUID, apply: @escaping (String) -> Void) {
        if activeField == field { finish(apply: apply); return }
        guard available, activeField == nil, !busy else { return }
        activeField = field
        if Self.testText != nil { return }
        Task {
            if !asr.isAvailable { await asr.initialize() }
            _ = await capture.startCapture()
        }
    }

    private func finish(apply: @escaping (String) -> Void) {
        activeField = nil
        #if DEBUG && targetEnvironment(simulator)
        if let text = Self.testText {
            testCaptures += 1
            apply("\(text) \(testCaptures)")
            return
        }
        #endif
        busy = true
        Task {
            defer { busy = false }
            guard let snap = capture.stopCapture() else { return }
            _ = capture.consumeLatestSnapshot()
            guard snap.duration >= 0.45 else { return }
            let asr = self.asr
            let text = await Task.detached { await asr.transcribe(samples: snap.pcm, sampleRate: Int(snap.sampleRate)) }.value
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("["), !t.hasPrefix("(") else { return }
            apply(t)
        }
    }
}

struct NRSpokenField: View {
    let title: String
    @Binding var text: String
    var multiline: Bool = false
    /// Exact values (URLs, identifiers): paste first; speech still allowed for review.
    var exact: Bool = false
    /// Off where the form already offers a system PasteButton (no clipboard prompt), so the
    /// field doesn't show a second paste control.
    var pasteIcon: Bool = true

    @ObservedObject private var speech = NRSpeech.shared
    @State private var id = UUID()

    init(_ title: String, text: Binding<String>, multiline: Bool = false, exact: Bool = false, pasteIcon: Bool = true) {
        self.title = title
        self._text = text
        self.multiline = multiline
        self.exact = exact
        self.pasteIcon = pasteIcon
    }

    private var listening: Bool { speech.activeField == id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            HStack(alignment: multiline ? .top : .center, spacing: 8) {
                Group {
                    if listening {
                        Text("Listening · tap stop").foregroundStyle(Theme.accent)
                    } else if text.isEmpty {
                        Text(exact ? "Paste a value" : "Speak or paste").foregroundStyle(Theme.textTertiary)
                    } else {
                        Text(text).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                            .lineLimit(multiline ? 8 : 2)
                    }
                }
                .font(exact ? Theme.mono(14) : .system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)

                if !text.isEmpty && !listening {
                    icon("xmark", "Clear \(title)") { text = "" }
                }
                if pasteIcon {
                    icon("doc.on.clipboard", "Paste into \(title)") {
                        if let s = UIPasteboard.general.string { text = String(s.prefix(multiline ? 8000 : 2000)) }
                    }
                }
                if speech.available {
                    icon(listening ? "stop.fill" : "mic", listening ? "Stop" : "Speak \(title)", tint: listening ? Theme.accent : nil) {
                        speech.toggle(field: id) { spoken in text = spoken }
                    }
                    .disabled(speech.busy || (speech.activeField != nil && !listening))
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
    }

    private func icon(_ name: String, _ label: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14))
                .foregroundStyle(tint ?? Theme.textSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}
