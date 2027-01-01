#if os(iOS) && canImport(AppIntents)
import Foundation
import AppIntents

// Public, native App Intents expose narrow local actions to Shortcuts and Siri.
// They never dispatch arbitrary model text, Arc commands, or private file content (Ask Stella
// only places its prompt in the review box).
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
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await StellaAppLock.requireUnlocked()
        guard let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let bytes = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                  .volumeAvailableCapacityForImportantUsage else {
            return .result(dialog: "The available storage estimate is unavailable.")
        }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return .result(dialog: "Your phone has approximately \(formatted) of available storage.")
    }
}

// MARK: - Shortcuts slice 1 (2026-12-08): local workspace, state and Stella intents
//
// Logic lives in UI/NRAppIntentModel.swift (standalone tested); these structs stay thin.
// None of them contacts ARC, a gateway or the network. Opening intents hand a request to the
// app in memory (NRIntentRequests); the app acts on it only once unlocked with Face ID, and
// locking clears it. State intents read UserDefaults only, as last seen by the app.

extension NRIntentKeys {
    /// The app's own setting keys.
    static var app: NRIntentKeys {
        NRIntentKeys(quickhackEnabled: NRIntentState.quickhackEnabledKey,
                     isolation: NetRunnerNetworkPolicy.isolationKey,
                     arcEnabled: ArcBridge.enabledKey, arcLAN: ArcBridge.endpointKey,
                     arcTailnet: ArcBridge.tailnetKey, macBindings: BindingStore.defaultsKey)
    }
}

/// Shortcuts workspace parameter. Not named NetRunnerWorkspace: that is the file-workspace actor
/// (Tools/NetRunnerWorkspace.swift).
enum NetRunnerWorkspaceOption: String, AppEnum {
    case stella, multiTerminal, cyberdeck, quickhack

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Workspace"
    static var caseDisplayRepresentations: [NetRunnerWorkspaceOption: DisplayRepresentation] = [
        .stella: DisplayRepresentation(title: "Stella", image: .init(systemName: "waveform")),
        .multiTerminal: DisplayRepresentation(title: "Multi-Terminal", image: .init(systemName: "rectangle.split.1x2")),
        .cyberdeck: DisplayRepresentation(title: "Cyberdeck", image: .init(systemName: "point.3.connected.trianglepath.dotted")),
        .quickhack: DisplayRepresentation(title: "Quickhacks", image: .init(systemName: "hexagon")),
    ]

    var workspace: NRWorkspace {
        switch self {
        case .stella: return .stella
        case .multiTerminal: return .multi
        case .cyberdeck: return .cyberdeck
        case .quickhack: return .quickhack
        }
    }
}

struct OpenWorkspaceIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Workspace"
    static var description = IntentDescription("Open NetRunner on Stella, Multi-Terminal, Cyberdeck or Quickhacks. Quickhacks open only when Quickhack Mode is already on.")
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Workspace")
    var workspace: NetRunnerWorkspaceOption

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$workspace)") }

    init() {}
    init(workspace: NetRunnerWorkspaceOption) { self.workspace = workspace }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let enabled = NRIntentState.quickhackEnabled(defaults: .standard, keys: .app)
        let outcome = NRIntentState.openWorkspace(workspace.workspace, quickhackEnabled: enabled)
        // Quickhacks off: nothing is queued and the setting is never changed.
        if case let .open(target) = outcome { NRIntentRequests.shared.request(workspace: target) }
        return .result(dialog: "\(outcome.dialog)")
    }
}

struct GetWorkspaceStateIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Workspace State"
    static var description = IntentDescription("The workspace NetRunner last showed, whether Quickhack Mode is on and the network mode, as JSON. Read from the device without opening the app; values are as last seen by the app in the foreground.")
    static var openAppWhenRun: Bool = false
    // Operational state: founder ruling 2026-12-08 requires device authentication.
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let report = NRIntentState.workspaceState(defaults: .standard, keys: .app)
        return .result(value: report.json, dialog: "\(report.dialog)")
    }
}

struct GetWindowConfigurationIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Window Configuration"
    static var description = IntentDescription("NetRunner's last recorded window width and height, usable width and navigation form (phone or rail), as JSON. Values are as last seen by the app in the foreground, not a live measurement.")
    static var openAppWhenRun: Bool = false
    // Geometry only.
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let report = NRIntentState.windowConfiguration(defaults: .standard)
        return .result(value: report.json, dialog: "\(report.dialog)")
    }
}

struct GetConnectionStateIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Connection State"
    static var description = IntentDescription("NetRunner's recorded network and gateway settings, as JSON. Makes no network call; the live connection is reported as unknown because the app does not record one.")
    static var openAppWhenRun: Bool = false
    // Reveals whether ARC and paired Macs are set up: unlocked device only.
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let report = NRIntentState.connectionState(defaults: .standard, keys: .app)
        return .result(value: report.json, dialog: "\(report.dialog)")
    }
}

/// Opens Stella with the prompt in her review box. Stella's on-device model lives in the
/// unlocked app's engine, so a prompt is never run headless or sent from here: the owner reviews
/// and sends it after Face ID.
struct AskStellaIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Stella"
    static var description = IntentDescription("Open Stella with your prompt ready in the review box. Nothing is sent until you send it.")
    static var openAppWhenRun: Bool = true
    // The prompt is conversation content.
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Prompt")
    var prompt: String

    static var parameterSummary: some ParameterSummary { Summary("Ask Stella \(\.$prompt)") }

    init() {}
    init(prompt: String) { self.prompt = prompt }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let draft = NRIntentState.stellaDraft(prompt) else {
            NRIntentRequests.shared.request(workspace: .stella)
            return .result(dialog: "Opening Stella.")
        }
        NRIntentRequests.shared.request(stellaDraft: draft)
        return .result(dialog: "\(NRIntentState.askStellaDialog)")
    }
}
#endif
