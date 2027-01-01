import Foundation

// Attachments are outside this test's text-only persistence boundary.
struct ChatImageAttachment: Codable {}
struct ChatAudioAttachment: Codable {}

func tr(_ chinese: String, _ english: String, _ japanese: String) -> String { english }
func log(_ message: String) { print(message) }

@main
struct ChatSessionContinuityTests {
    @MainActor static func main() throws {
        // Honour $TMPDIR when set: FileManager.temporaryDirectory resolves to the
        // per-user /var/folders/.../T, which sandboxed test runners may not write.
        let tmpRoot = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let folder = tmpRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "NetRunner.ChatSessionContinuity.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("Could not create isolated test defaults")
        }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        let original = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        let first = original.currentSessionID
        let firstMessage = ChatMessage(role: .user, content: "Old conversation")
        original.saveSession(id: first, messages: [firstMessage])

        let new = original.newSession()
        let draft = "Review the release criteria"
        original.saveReviewDraft(draft, for: new, after: nil)

        let relaunched = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        let restoredMessages = relaunched.loadPersistedSessions()
        precondition(restoredMessages.isEmpty && relaunched.currentSessionID == new,
                     "Relaunch must preserve an explicitly started empty conversation")
        precondition(relaunched.reviewDraft(for: new, messages: restoredMessages) == draft)
        precondition(relaunched.reviewDraft(for: first, messages: [firstMessage]).isEmpty)
        print("PASS: empty conversation identity and isolated unsent draft survive relaunch")

        let accepted = ChatMessage(role: .user, content: draft)
        relaunched.saveSession(id: new, messages: [accepted])
        let afterSend = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        let sentMessages = afterSend.loadPersistedSessions()
        precondition(sentMessages.first?.id == accepted.id)
        precondition(afterSend.reviewDraft(for: new, messages: sentMessages).isEmpty,
                     "A previously accepted draft must not reappear after relaunch")
        print("PASS: accepted draft does not reappear after relaunch")

        afterSend.saveReviewDraft(draft, for: new, after: accepted.id)
        precondition(afterSend.reviewDraft(for: new, messages: sentMessages) == draft,
                     "The same text reviewed in a later turn remains an unsent draft")
        afterSend.saveReviewDraft("", for: new, after: nil)
        precondition(afterSend.reviewDraft(for: new, messages: sentMessages).isEmpty)
        print("PASS: repeated draft stays distinct from prior sent text and can be discarded")

        let largeDraft = String(repeating: "\u{0000}", count: 8_100)
        afterSend.saveReviewDraft(largeDraft, for: new, after: accepted.id)
        precondition(afterSend.reviewDraft(for: new, messages: sentMessages) == String(largeDraft.prefix(8_000)),
                     "A heavily escaped draft must still fit the restore limit")
        let initialDraft = String(repeating: "a", count: 7_999)
        precondition(ChatSessionStore.boundedReviewDraft(initialDraft + "🙂") == initialDraft,
                     "The size bound must retain valid UTF-8 at the boundary")
        print("PASS: bounded drafts round-trip through persistence as valid UTF-8")

        precondition(afterSend.switchToSession(id: first)?.first?.id == firstMessage.id)
        let reopened = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        precondition(reopened.loadPersistedSessions().first?.id == firstMessage.id)
        precondition(reopened.currentSessionID == first)
        print("PASS: existing saved conversations still restore correctly")

        let indexURL = folder.appendingPathComponent("sessions_index.json")
        try FileManager.default.removeItem(at: indexURL)
        let missingIndex = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        precondition(missingIndex.loadPersistedSessions().first?.id == firstMessage.id)
        precondition(Set(missingIndex.sessionSummaries.map(\.id)) == Set([first, new]),
                     "An absent index must not hide intact conversation files")
        precondition(!FileManager.default.fileExists(atPath: indexURL.path),
                     "Recovery must not overwrite the index implicitly")
        print("PASS: absent history index recovers both intact conversations")

        let damagedIndex = Data("fixture-invalid-json".utf8)
        try damagedIndex.write(to: indexURL, options: .atomic)
        let corruptIndex = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        _ = corruptIndex.loadPersistedSessions()
        precondition(Set(corruptIndex.sessionSummaries.map(\.id)) == Set([first, new]))
        let unchanged = try Data(contentsOf: indexURL)
        precondition(unchanged == damagedIndex, "Recovery preserves the damaged index for diagnosis")
        print("PASS: corrupt index recovers intact history without overwriting evidence")

        let wrongID = UUID()
        let wrongFile = corruptIndex.sessionFileURL(for: wrongID)
        try FileManager.default.copyItem(at: corruptIndex.sessionFileURL(for: first), to: wrongFile)
        precondition(corruptIndex.loadSessionRecord(id: wrongID) == nil,
                     "A record must match the requested conversation identity")
        let afterMismatch = ChatSessionStore(defaults: defaults, sessionsDirectory: folder)
        _ = afterMismatch.loadPersistedSessions()
        precondition(!afterMismatch.sessionSummaries.contains(where: { $0.id == wrongID }))
        print("PASS: mismatched session record is refused")

        precondition(ChatSessionStore.title(fromText: "What can you do, and what is NetRunner for?") == "What can you do, and what is…",
                     "Long titles end at a whole word")
        precondition(ChatSessionStore.title(fromText: "Run it.") == "Run it.", "Short titles stay as typed")
        precondition(ChatSessionStore.title(fromText: String(repeating: "x", count: 40)) == String(repeating: "x", count: 32) + "…",
                     "A title without spaces is cut with an ellipsis")
        precondition(ChatSessionStore.title(fromText: "First line\nsecond line") == "First line", "Only the first line titles")
        print("PASS: conversation titles end at whole words")
    }
}
