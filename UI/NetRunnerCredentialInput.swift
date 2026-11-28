import SwiftUI

// Credential entry is deliberately separate from speech and ordinary text.
// System paste UI requires an explicit user action; no clipboard polling,
// transcription, display of the secret, or model context is involved.
struct NetRunnerCredentialInput: View {
    let title: String
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline)
            HStack {
                Label(value.isEmpty ? "No credential entered" : "Credential entered",
                      systemImage: value.isEmpty ? "lock" : "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                PasteButton(payloadType: String.self) { values in
                    guard let first = values.first, !first.isEmpty,
                          first.utf8.count <= 16384,
                          !first.contains(where: { $0.isNewline }) else { return }
                    value = first
                }
                Button("Clear", role: .destructive) { value = "" }
                    .disabled(value.isEmpty)
            }
            Text("Paste only. Never dictate credentials.").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
