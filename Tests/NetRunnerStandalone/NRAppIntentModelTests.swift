import CoreGraphics
import Foundation

/// App Intents (Shortcuts) model, slice 1, 2026-12-08: local capabilities only. What each intent
/// reads, how it shapes its result, Quickhacks-off handling, unknown state and the in-memory
/// requests the opening intents hand to the app. Compiled with UI/NRAdaptiveLayout.swift,
/// UI/NRWorkspaceNav.swift and UI/NRAppIntentModel.swift; the AppIntent structs themselves
/// (Tools/StellaAppIntents.swift) are compile-checked only by an Xcode build.
@main
enum NRAppIntentModelTests {
    nonisolated(unsafe) static var passed = 0

    static func check(_ good: Bool, _ label: String) {
        guard good else { FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8)); exit(1) }
        passed += 1
        print("PASS " + label)
    }

    static let keys = NRIntentKeys(quickhackEnabled: NRIntentState.quickhackEnabledKey,
                                   isolation: "test.network.isolated", arcEnabled: "test.arc.enabled",
                                   arcLAN: "test.arc.endpoint", arcTailnet: "test.arc.tailnet",
                                   macBindings: "test.remote.bindings")

    static func fresh(_ name: String) -> UserDefaults {
        let suite = "nr.app-intents.tests." + name + "." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    static func json(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    @MainActor
    static func main() {
        openWorkspace()
        workspaceState()
        windowConfiguration()
        connectionState()
        askStella()
        requests()
        print("NRAppIntentModel: \(passed) checks passed")
    }

    // MARK: 1. Open workspace (Quickhacks gate respected, never enabled)

    static func openWorkspace() {
        for enabled in [false, true] {
            check(NRIntentState.openWorkspace(.stella, quickhackEnabled: enabled) == .open(.stella), "open Stella (qh=\(enabled))")
            check(NRIntentState.openWorkspace(.multi, quickhackEnabled: enabled) == .open(.multi), "open Multi-Terminal (qh=\(enabled))")
            check(NRIntentState.openWorkspace(.cyberdeck, quickhackEnabled: enabled) == .open(.cyberdeck), "open Cyberdeck (qh=\(enabled))")
        }
        check(NRIntentState.openWorkspace(.quickhack, quickhackEnabled: true) == .open(.quickhack), "open Quickhacks when on")
        let off = NRIntentState.openWorkspace(.quickhack, quickhackEnabled: false)
        check(off == .quickhacksOff, "Quickhacks off: no open request")
        check(off.dialog.hasPrefix("Quickhacks are off"), "Quickhacks off: clear dialog")
        check(off.dialog.contains("Settings") && !off.dialog.lowercased().contains("turned on"),
              "Quickhacks off: points to Settings, never claims to turn them on")
        check(NRIntentState.openWorkspace(.cyberdeck, quickhackEnabled: false).dialog == "Opening Cyberdeck.", "open dialog names the workspace")
        // The intent never writes the Quickhacks setting.
        let d = fresh("qh")
        _ = NRIntentState.openWorkspace(.quickhack, quickhackEnabled: NRIntentState.quickhackEnabled(defaults: d, keys: keys))
        check(d.object(forKey: keys.quickhackEnabled) == nil, "reading the Quickhacks setting never writes it")
        check(NRIntentState.quickhackEnabled(defaults: d, keys: keys) == false, "Quickhacks off by default (same as the app)")
    }

    // MARK: 2. Workspace state (persisted, readable without opening the app)

    static func workspaceState() {
        let d = fresh("ws")
        var r = NRIntentState.workspaceState(defaults: d, keys: keys)
        check(r.workspace == nil, "no record: workspace unknown")
        check(json(r.json)["workspace"] as? String == "unknown", "no record: JSON says unknown")
        check(r.dialog.contains("not recorded"), "no record: dialog says so")
        check(json(r.json)["networkMode"] as? String == "isolated", "isolation default on (same as the app)")
        check(json(r.json)["quickhacksEnabled"] as? Bool == false, "Quickhacks off when unset")

        NRIntentState.recordWorkspace(.cyberdeck, defaults: d)
        d.set(true, forKey: keys.quickhackEnabled)
        d.set(false, forKey: keys.isolation)
        r = NRIntentState.workspaceState(defaults: d, keys: keys)
        let j = json(r.json)
        check(r.workspace == .cyberdeck, "recorded workspace read back")
        check(j["workspace"] as? String == "cyberdeck" && j["workspaceTitle"] as? String == "Cyberdeck", "JSON workspace id and title")
        check(j["quickhacksEnabled"] as? Bool == true, "JSON Quickhacks on")
        check(j["networkMode"] as? String == "network-enabled", "JSON network mode")
        check(j["source"] as? String == "last seen in foreground", "JSON says the value is as last seen")
        check(r.dialog.contains("Cyberdeck") && r.dialog.contains("Quickhacks are on"), "dialog names workspace and Quickhacks")

        d.set("bogus", forKey: NRIntentState.workspaceKey)
        check(NRIntentState.workspaceState(defaults: d, keys: keys).workspace == nil, "unreadable record: unknown, not a guess")
        for w in NRWorkspace.allCases {
            NRIntentState.recordWorkspace(w, defaults: d)
            check(NRIntentState.workspaceState(defaults: d, keys: keys).workspace == w, "record round trip \(w.rawValue)")
        }
    }

    // MARK: 3. Window configuration (last values seen by the app in the foreground)

    static func windowConfiguration() {
        let d = fresh("win")
        var r = NRIntentState.windowConfiguration(defaults: d)
        check(r.record == nil && json(r.json)["recorded"] as? Bool == false, "no record: recorded=false")
        check(r.dialog.contains("not recorded"), "no record: dialog says so")

        let g = NRWindowGeometry(window: CGSize(width: 884.3, height: 1001.76), usableWidth: 839.9, chrome: .rail)
        check(g.width == 884.5 && g.height == 1002 && g.usableWidth == 840, "geometry rounded to 0.5 pt")
        check(g.nav == "rail", "nav form rail")
        check(NRWindowGeometry(window: CGSize(width: 402, height: 874), usableWidth: 402, chrome: .phone).nav == "phone", "nav form phone")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        check(NRIntentState.recordWindow(g, at: t0, defaults: d), "first geometry written")
        check(!NRIntentState.recordWindow(g, at: t0.addingTimeInterval(60), defaults: d), "unchanged geometry not rewritten")
        r = NRIntentState.windowConfiguration(defaults: d)
        let j = json(r.json)
        check(r.record?.geometry == g && r.record?.recordedAt == t0, "record read back (first seen time kept)")
        check(j["windowWidth"] as? Double == 884.5 && j["windowHeight"] as? Double == 1002, "JSON window size")
        check(j["usableWidth"] as? Double == 840 && j["nav"] as? String == "rail", "JSON usable width and nav")
        check(j["recorded"] as? Bool == true && (j["recordedAt"] as? String)?.isEmpty == false, "JSON recorded time")
        check(j["source"] as? String == "last seen in foreground", "JSON says the values are as last seen")
        check(r.dialog.contains("884.5") && r.dialog.contains("rail"), "dialog carries the numbers")
        let g2 = NRWindowGeometry(window: CGSize(width: 402, height: 874), usableWidth: 402, chrome: .phone)
        check(NRIntentState.recordWindow(g2, at: t0.addingTimeInterval(120), defaults: d), "changed geometry written")
        check(NRIntentState.windowConfiguration(defaults: d).record?.geometry.nav == "phone", "latest geometry wins")
        d.set(Data("garbage".utf8), forKey: NRIntentState.windowKey)
        check(NRIntentState.windowConfiguration(defaults: d).record == nil, "unreadable record: not recorded")
    }

    // MARK: 4. Connection state (recorded only; never fabricates connected)

    static func connectionState() {
        let d = fresh("conn")
        var r = NRIntentState.connectionState(defaults: d, keys: keys)
        var j = json(r.json)
        check(j["gatewayConnection"] as? String == "unknown", "nothing recorded: connection unknown")
        check(j["networkMode"] as? String == "isolated" && j["arcBridge"] as? String == "off", "defaults: isolated, ARC off")
        check(j["pairedMacs"] as? Int == 0, "no bindings: 0 paired Macs")

        d.set(false, forKey: keys.isolation)
        d.set(true, forKey: keys.arcEnabled)
        d.set("https://arc.private.example:8443", forKey: keys.arcLAN)
        let bindings = #"[{"macID":"A","name":"Studio","secret":"","boundAt":0},{"macID":"B","name":"Air","secret":"","boundAt":0}]"#
        d.set(Data(bindings.utf8), forKey: keys.macBindings)
        r = NRIntentState.connectionState(defaults: d, keys: keys)
        j = json(r.json)
        check(j["arcBridge"] as? String == "on" && j["arcEndpointConfigured"] as? Bool == true, "ARC enabled and configured")
        check(j["pairedMacs"] as? Int == 2, "paired Mac count from bindings")
        check(j["gatewayConnection"] as? String == "unknown", "configured is not connected")
        check(!r.json.contains("arc.private.example") && !r.json.contains("Studio") && !r.dialog.contains("Studio"),
              "no endpoint or Mac name leaks")
        d.set(Data("not json".utf8), forKey: keys.macBindings)
        check(json(NRIntentState.connectionState(defaults: d, keys: keys).json)["pairedMacs"] as? Int == 0, "corrupt bindings: 0")

        // No combination of recorded settings ever yields "connected".
        for iso in [true, false] { for arc in [true, false] { for lan in ["", "x"] {
            let e = fresh("combo")
            e.set(iso, forKey: keys.isolation); e.set(arc, forKey: keys.arcEnabled); e.set(lan, forKey: keys.arcLAN)
            let s = NRIntentState.connectionState(defaults: e, keys: keys)
            check(json(s.json)["gatewayConnection"] as? String == "unknown" && !s.dialog.lowercased().contains(" connected."),
                  "never connected (iso=\(iso) arc=\(arc) lan=\(!lan.isEmpty))")
        } } }
        check(r.dialog.contains("unknown"), "dialog says unknown")
    }

    // MARK: 5. Ask Stella: prompt prefilled into review, never sent

    static func askStella() {
        check(NRIntentState.stellaDraft("  what is on the board?\n") == "what is on the board?", "prompt trimmed")
        check(NRIntentState.stellaDraft("   \n\t") == nil, "blank prompt: nothing queued")
        let long = String(repeating: "é", count: 9_000)   // 18 000 UTF-8 bytes
        let bounded = NRIntentState.stellaDraft(long)
        check(bounded != nil && bounded!.utf8.count <= 8_000 && bounded!.utf8.count >= 7_998, "prompt bounded to 8 000 UTF-8 bytes")
        check(NRIntentState.askStellaDialog.contains("review") && NRIntentState.askStellaDialog.contains("not sent"),
              "dialog: prefilled for review, not sent")
    }

    // MARK: Requests handed from an intent to the app (in memory, cleared on lock)

    @MainActor
    static func requests() {
        let q = NRIntentRequests()
        check(q.consumeWorkspace() == nil && q.consumeStellaDraft() == nil, "nothing pending at start")
        q.request(workspace: .multi)
        q.request(workspace: .cyberdeck)
        check(q.consumeWorkspace() == .cyberdeck, "latest workspace request wins")
        check(q.consumeWorkspace() == nil, "a workspace request is consumed once")
        q.request(stellaDraft: "hello")
        check(q.consumeWorkspace() == .stella, "Ask Stella also asks for Stella")
        check(q.consumeStellaDraft() == "hello", "draft handed over")
        check(q.consumeStellaDraft() == nil, "a draft is consumed once")
        q.request(workspace: .multi)
        q.request(stellaDraft: "secret")
        q.clear()
        check(q.consumeWorkspace() == nil && q.consumeStellaDraft() == nil, "lock clears every pending request")
        var posted = 0
        let token = NotificationCenter.default.addObserver(forName: .nrIntentRequest, object: nil, queue: nil) { _ in posted += 1 }
        q.request(workspace: .stella)
        NotificationCenter.default.removeObserver(token)
        check(posted == 1, "a request notifies the running app")
    }
}
