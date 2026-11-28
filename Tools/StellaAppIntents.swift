#if os(iOS) && canImport(AppIntents)
import Foundation
import AppIntents

// Public, native App Intents expose narrow local actions to Shortcuts and Siri.
// They never dispatch arbitrary model text, Arc commands, or private file content.
struct OpenStellaIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Stella"
    static var description = IntentDescription("Open NetRunner's local conversational assistant.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        return .result()
    }
}
struct StellaAvailableStorageIntent: AppIntent {
    static var title: LocalizedStringResource = "Check device storage"
    static var description = IntentDescription("Read the iPhone's estimated available storage without contacting Arc.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let bytes = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                  .volumeAvailableCapacityForImportantUsage else {
            return .result(dialog: "The available storage estimate is unavailable.")
        }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return .result(dialog: "Your phone has approximately \(formatted) of available storage.")
    }
}
struct StellaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenStellaIntent(),
                    phrases: ["Open \(.applicationName)", "Open Stella in \(.applicationName)"],
                    shortTitle: "Open Stella", systemImageName: "bubble.left.and.bubble.right")
        AppShortcut(intent: StellaAvailableStorageIntent(),
                    phrases: ["Check storage with \(.applicationName)"],
                    shortTitle: "Device storage", systemImageName: "internaldrive")
    }
}
#endif
