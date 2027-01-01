import AppIntents
import Foundation

struct StartPhoneClawLiveModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Stella LIVE Mode"
    static var description = IntentDescription("Open Stella in the realtime LIVE voice mode.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        try await StellaAppLock.requireUnlocked()
        LiveLaunchRequestStore.requestVoiceLaunch()
        return .result()
    }
}

struct OpenLiveLandIntent: AppIntent {
    static var title: LocalizedStringResource = "Open LiveLand"
    static var description = IntentDescription("Open NetRunner and start LiveLand microphone listening in Dynamic Island.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        try await StellaAppLock.requireUnlocked()
        LiveLaunchRequestStore.requestLiveLandLaunch()
        return .result()
    }
}

struct PhoneClawAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .orange

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenStellaIntent(),
                    phrases: ["Open \(.applicationName)", "Open Stella in \(.applicationName)"],
                    shortTitle: "Open Stella", systemImageName: "bubble.left.and.bubble.right")
        AppShortcut(intent: StellaAvailableStorageIntent(),
                    phrases: ["Check storage with \(.applicationName)"],
                    shortTitle: "Device storage", systemImageName: "internaldrive")
        AppShortcut(intent: OpenWorkspaceIntent(),
                    phrases: ["Open \(\.$workspace) in \(.applicationName)",
                              "Switch \(.applicationName) to \(\.$workspace)"],
                    shortTitle: "Open workspace", systemImageName: "rectangle.split.1x2")
        AppShortcut(intent: GetWorkspaceStateIntent(),
                    phrases: ["Get \(.applicationName) workspace state",
                              "What is \(.applicationName) showing"],
                    shortTitle: "Workspace state", systemImageName: "info.circle")
        AppShortcut(
            intent: OpenLiveLandIntent(),
            phrases: [
                "Open \(.applicationName) LiveLand",
                "Launch \(.applicationName) LiveLand",
                "打开 \(.applicationName) LiveLand",
                "启动 \(.applicationName) LiveLand"
            ],
            shortTitle: "LiveLand",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: StartPhoneClawLiveModeIntent(),
            phrases: [
                "Start \(.applicationName) LIVE Mode",
                "Open \(.applicationName) LIVE Mode",
                "开始 \(.applicationName) 实时语音",
                "打开 \(.applicationName) LIVE 模式",
                "和 \(.applicationName) 实时对话",
                "用 \(.applicationName) 开始 LIVE 模式"
            ],
            shortTitle: "LIVE Mode",
            systemImageName: "waveform"
        )
    }
}
