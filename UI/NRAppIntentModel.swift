import CoreGraphics
import Foundation

// MARK: - App Intents model (Shortcuts slice 1, 2026-12-08)
//
// Plain Swift behind NetRunner's App Intents (Tools/StellaAppIntents.swift), so the standalone
// suite (Tests/NetRunnerStandalone/NRAppIntentModelTests.swift) can check it without Xcode.
// LOCAL ONLY: nothing here contacts ARC, a gateway or the network.
//
// - What an intent reads when the app is not open comes from UserDefaults: the settings the app
//   already persists (Quickhack mode, network isolation, ARC bridge, paired Macs) and two small
//   records the root writes while it is in the foreground (the workspace on screen and the window
//   geometry). Both are "as last seen by the app in the foreground"; neither is a live reading.
// - The app records no live gateway or ARC connection result, so the connection state is always
//   "unknown". NetRunner never reports "connected" without a recorded connection.
// - An opening intent hands its request to the running app in memory (NRIntentRequests); the
//   app consumes it only once unlocked, and locking clears it. Nothing is persisted, and a prompt
//   is only placed in Stella's review box, never sent.

/// The UserDefaults keys an intent reads. The app passes its real constants (ArcBridge,
/// NetRunnerNetworkPolicy, BindingStore); tests pass their own.
struct NRIntentKeys: Sendable {
    var quickhackEnabled: String
    var isolation: String
    var arcEnabled: String
    var arcLAN: String
    var arcTailnet: String
    var macBindings: String
}

/// Window geometry as the root measured it (points, rounded to 0.5 pt).
struct NRWindowGeometry: Codable, Equatable, Sendable {
    var width: Double
    var height: Double
    /// Window width minus the leading and trailing safe-area insets (NRWorkspaceNav).
    var usableWidth: Double
    /// "phone" or "rail" (NRNavChrome.diagnosticName).
    var nav: String

    init(window: CGSize, usableWidth: CGFloat, chrome: NRNavChrome) {
        func half(_ v: CGFloat) -> Double { (Double(v) * 2).rounded() / 2 }
        width = half(window.width)
        height = half(window.height)
        self.usableWidth = half(usableWidth)
        nav = chrome.diagnosticName
    }
}

struct NRWindowRecord: Codable, Equatable, Sendable {
    var geometry: NRWindowGeometry
    /// When the app first saw this geometry in the foreground.
    var recordedAt: Date
}

enum NROpenWorkspaceOutcome: Equatable, Sendable {
    case open(NRWorkspace)
    /// Quickhack mode is off: say so, never open or enable them.
    case quickhacksOff

    var dialog: String {
        switch self {
        case let .open(w): return "Opening \(w.title)."
        case .quickhacksOff: return "Quickhacks are off. Turn on Quickhack Mode in NetRunner Settings to open them."
        }
    }
}

struct NRWorkspaceStateReport: Equatable, Sendable {
    /// nil: not recorded (or unreadable). Never guessed.
    var workspace: NRWorkspace?
    var quickhacksEnabled: Bool
    var isolated: Bool
    var json: String
    var dialog: String
}

struct NRWindowConfigurationReport: Equatable, Sendable {
    var record: NRWindowRecord?
    var json: String
    var dialog: String
}

struct NRConnectionStateReport: Equatable, Sendable {
    var json: String
    var dialog: String
}

enum NRIntentState {
    static let workspaceKey = "nr.intents.workspace.v1"
    static let windowKey = "nr.intents.window.v1"
    /// The key NetRunnerRoot and Settings already use (@AppStorage); default off.
    static let quickhackEnabledKey = "netrunner.quickhack.enabled"
    static let source = "last seen in foreground"
    /// The app records no live connection result (see the header).
    static let unknownConnection = "unknown"
    static let askStellaDialog = "Opening Stella with your prompt in the review box. It is not sent until you send it."

    // MARK: Recording (root, foreground only)

    static func recordWorkspace(_ workspace: NRWorkspace, defaults: UserDefaults = .standard) {
        if defaults.string(forKey: workspaceKey) != workspace.rawValue { defaults.set(workspace.rawValue, forKey: workspaceKey) }
    }

    /// Writes only when the geometry changed. Returns whether it wrote.
    @discardableResult
    static func recordWindow(_ geometry: NRWindowGeometry, at date: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        if window(defaults: defaults)?.geometry == geometry { return false }
        guard let data = try? JSONEncoder().encode(NRWindowRecord(geometry: geometry, recordedAt: date)) else { return false }
        defaults.set(data, forKey: windowKey)
        return true
    }

    // MARK: Reading

    static func quickhackEnabled(defaults: UserDefaults, keys: NRIntentKeys) -> Bool {
        defaults.bool(forKey: keys.quickhackEnabled)
    }

    /// Same default as NetRunnerNetworkPolicy.isolated: isolated unless turned off.
    static func isolated(defaults: UserDefaults, keys: NRIntentKeys) -> Bool {
        defaults.object(forKey: keys.isolation) as? Bool ?? true
    }

    static func window(defaults: UserDefaults) -> NRWindowRecord? {
        guard let data = defaults.data(forKey: windowKey) else { return nil }
        return try? JSONDecoder().decode(NRWindowRecord.self, from: data)
    }

    // MARK: 1. Open workspace

    static func openWorkspace(_ workspace: NRWorkspace, quickhackEnabled: Bool) -> NROpenWorkspaceOutcome {
        switch NRWorkspaceNav.action(for: workspace, quickhackEnabled: quickhackEnabled) {
        case .select, .openQuickhack: return .open(workspace)
        case .quickhackOff: return .quickhacksOff
        }
    }

    // MARK: 2. Workspace state

    static func workspaceState(defaults: UserDefaults, keys: NRIntentKeys) -> NRWorkspaceStateReport {
        let workspace = defaults.string(forKey: workspaceKey).flatMap(NRWorkspace.init(rawValue:))
        let qh = quickhackEnabled(defaults: defaults, keys: keys)
        let iso = isolated(defaults: defaults, keys: keys)
        let json = encode([
            "workspace": workspace?.rawValue ?? "unknown",
            "workspaceTitle": workspace?.title ?? "unknown",
            "quickhacksEnabled": qh,
            "networkMode": networkMode(iso),
            "source": source,
        ])
        let head = workspace.map { "Last workspace seen: \($0.title)." }
            ?? "NetRunner has not recorded a workspace yet; it is not recorded until the app is opened and unlocked."
        let dialog = head + " Quickhacks are \(qh ? "on" : "off"). Network isolation is \(iso ? "on" : "off")."
        return NRWorkspaceStateReport(workspace: workspace, quickhacksEnabled: qh, isolated: iso, json: json, dialog: dialog)
    }

    // MARK: 3. Window configuration

    static func windowConfiguration(defaults: UserDefaults) -> NRWindowConfigurationReport {
        guard let record = window(defaults: defaults) else {
            return NRWindowConfigurationReport(
                record: nil, json: encode(["recorded": false, "source": source]),
                dialog: "NetRunner has not recorded a window size yet; it is not recorded until the app is opened and unlocked.")
        }
        let g = record.geometry
        let at = ISO8601DateFormatter().string(from: record.recordedAt)
        let json = encode([
            "recorded": true,
            "windowWidth": g.width,
            "windowHeight": g.height,
            "usableWidth": g.usableWidth,
            "nav": g.nav,
            "recordedAt": at,
            "source": source,
        ])
        let dialog = "Last window seen: \(f(g.width)) × \(f(g.height)) pt, usable width \(f(g.usableWidth)) pt, "
            + "\(g.nav) navigation."
        return NRWindowConfigurationReport(record: record, json: json, dialog: dialog)
    }

    // MARK: 4. Connection state (recorded settings only)

    private struct BindingID: Decodable { let macID: String }

    static func connectionState(defaults: UserDefaults, keys: NRIntentKeys) -> NRConnectionStateReport {
        let iso = isolated(defaults: defaults, keys: keys)
        let arcOn = defaults.bool(forKey: keys.arcEnabled)
        let configured = [keys.arcLAN, keys.arcTailnet].contains {
            !(defaults.string(forKey: $0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        // Counts the stored binding metadata only; never reads the Keychain or a secret.
        let paired = defaults.data(forKey: keys.macBindings)
            .flatMap { try? JSONDecoder().decode([BindingID].self, from: $0) }?.count ?? 0
        let json = encode([
            "gatewayConnection": unknownConnection,
            "networkMode": networkMode(iso),
            "arcBridge": arcOn ? "on" : "off",
            "arcEndpointConfigured": configured,
            "pairedMacs": paired,
            "source": "recorded settings; no network check",
        ])
        let dialog = "NetRunner has no recorded live connection, so the gateway connection is unknown. "
            + "Network isolation is \(iso ? "on" : "off"). ARC bridge is \(arcOn ? "on" : "off")"
            + (arcOn ? (configured ? " with an endpoint set" : " with no endpoint set") : "") + ". "
            + "\(paired) paired Mac\(paired == 1 ? "" : "s")."
        return NRConnectionStateReport(json: json, dialog: dialog)
    }

    // MARK: 5. Ask Stella

    /// The prompt for Stella's review box: trimmed, nil when blank, at most 8 000 UTF-8 bytes
    /// (ChatSessionStore.boundedReviewDraft's limit).
    static func stellaDraft(_ prompt: String) -> String? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let bytes = text.utf8.prefix(8_000)
        for trailing in 0...3 {
            if let s = String(bytes: bytes.dropLast(trailing), encoding: .utf8) { return s }
        }
        return nil
    }

    // MARK: Helpers

    private static func networkMode(_ isolated: Bool) -> String { isolated ? "isolated" : "network-enabled" }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func f(_ v: Double) -> String { String(format: v.rounded() == v ? "%.0f" : "%.1f", v) }
}

extension Notification.Name {
    /// An App Intent queued a request for the running app (NRIntentRequests).
    static let nrIntentRequest = Notification.Name("netrunner.intentRequest")
}

/// Requests from an opening intent to the app: in memory only (the intent runs in the app's
/// process), consumed once, cleared when the app locks.
@MainActor
final class NRIntentRequests {
    static let shared = NRIntentRequests()
    private var workspace: NRWorkspace?
    private var stellaDraft: String?

    init() {}

    func request(workspace: NRWorkspace) {
        self.workspace = workspace
        NotificationCenter.default.post(name: .nrIntentRequest, object: nil)
    }

    /// Stella with this prompt in her review box (never sent).
    func request(stellaDraft draft: String) {
        stellaDraft = draft
        request(workspace: .stella)
    }

    func consumeWorkspace() -> NRWorkspace? {
        defer { workspace = nil }
        return workspace
    }

    func consumeStellaDraft() -> String? {
        defer { stellaDraft = nil }
        return stellaDraft
    }

    func clear() {
        workspace = nil
        stellaDraft = nil
    }
}
