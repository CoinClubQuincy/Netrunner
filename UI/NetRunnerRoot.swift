import Foundation
import SwiftUI
import UIKit
import LocalAuthentication

// MARK: - NetRunner presentation layer (founder correction 2026-11-29)
//
// Stella: header, conversation, one speech button. Nothing else.
// Multi-Terminal: shared Stella + 2-4 plain full-height columns (Kanban-simple), 1px dividers.
//   Tap a column title to expand it; the graph icon flips that column to its map.
// Cyberdeck Map: black canvas, small nodes, thin links (Obsidian-style web).
// Settings: native list. Quickhack: plain list of tools; controls appear only inside a tool.
// Data rule: only real local state. Anything not connected says so.

extension Notification.Name {
    static let nrOpenHistory = Notification.Name("netrunner.openHistory")
    static let nrOpenModels = Notification.Name("netrunner.openModels")
    static let nrOpenModelSetup = Notification.Name("netrunner.openModelSetup")
    static let nrOpenModelSwitcher = Notification.Name("netrunner.openModelSwitcher")
    static let nrOpenGraphStudio = Notification.Name("netrunner.openGraphStudio")
    static let nrSavedGraphs = Notification.Name("netrunner.savedGraphs")
    static let nrOpenDrawer = Notification.Name("netrunner.openDrawer")
    static let nrSelectMode = Notification.Name("netrunner.selectMode")
    static let nrOpenQuickhack = Notification.Name("netrunner.openQuickhack")
    static let nrNewSession = Notification.Name("netrunner.newSession")
    static let nrSendPrompt = Notification.Name("netrunner.sendPrompt")
    static let nrOpenSession = Notification.Name("netrunner.openSession")
    static let nrOpenObservationRun = Notification.Name("netrunner.openObservationRun")
    /// Puts text in Stella's review box (never sends): a terminal's spoken words, addressed to it.
    static let nrReviewDraft = Notification.Name("netrunner.reviewDraft")
}

private struct NRShowsChatHeaderKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var nrShowsChatHeader: Bool {
        get { self[NRShowsChatHeaderKey.self] }
        set { self[NRShowsChatHeaderKey.self] = newValue }
    }
}

// NRMode and the workspace navigation rules: NRWorkspaceNav.swift (unit tested).

enum NRPaneSource: Identifiable, Equatable {
    case device
    case arc
    case session(ChatSessionSummary)
    case agent(NetRunnerAgentSession)
    case graph(NetRunnerGoalGraph)
    case observation(StellaPlan)
    case empty(Int)
    var id: String {
        switch self {
        case .device: return "device"
        case .arc: return "arc"
        case .session(let session): return "session-\(session.id.uuidString)"
        case .agent(let a): return "agent-\(a.id.uuidString)"
        case .graph(let g): return g.id.uuidString
        case .observation(let run): return "run-" + run.id.uuidString
        case .empty(let i): return "empty-\(i)"
        }
    }
    var title: String {
        switch self {
        case .device: return "iPhone"
        case .arc: return "ARC"
        case .session(let session): return session.title
        case .agent(let a): return a.title
        case .graph(let g): return g.title
        case .observation: return "Stella"
        case .empty: return "Empty"
        }
    }
    var agent: String {
        switch self {
        case .device: return "Stella · local"
        case .arc: return "Observation jobs"
        case .session: return "Saved conversation"
        case .agent(let a): return "Claude Code · \(a.macName)"
        case .graph: return "Plan draft"
        case .observation: return "Observation run"
        case .empty: return "No session linked"
        }
    }
}

@MainActor
final class NRWorkspaceModel: ObservableObject {
    @Published var graphs: [NetRunnerGoalGraph] = []
    @Published var observationRuns: [StellaPlan] = []
    @Published var paneView: [String: Bool] = [:]
    /// Set when graphs.json exists but couldn't be read; the last good list stays shown.
    @Published var loadError: String?

    static func storeURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent("NetRunnerGraphs", isDirectory: true).appendingPathComponent("graphs.json")
    }

    func reload() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            let file = try Self.storeURL()
            #if DEBUG && targetEnvironment(simulator)
            // Simulator interaction tests only (-NRDuoSeedPlans YES): two unsaved sample plans
            // so Multi-Terminal, the Board and the Map have real plan panes without a model.
            if UserDefaults.standard.bool(forKey: "NRDuoSeedPlans"), !FileManager.default.fileExists(atPath: file.path) {
                graphs = NRSnapshotTour.seedPlans; loadError = nil; return
            }
            #endif
            guard FileManager.default.fileExists(atPath: file.path) else { graphs = []; loadError = nil; return }
            let data = try Data(contentsOf: file)
            guard data.count <= 8 * 1024 * 1024 else { loadError = "Saved plans are too large to open."; return }
            let stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
            try stored.forEach { try $0.validate() }
            try StellaAppLock.validateTicket(ticket)
            graphs = Array(stored.prefix(24))
            loadError = nil
        } catch {
            // Locked or unreadable: never present that as "no saved plans" (nav audit 9).
            if StellaAppLock.shared.unlocked { loadError = "Saved plans couldn’t be read." } else { graphs = [] }
        }
    }

    func reloadObservationRuns() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            let saved = try await StellaPlanStore.shared.list()
            try StellaAppLock.validateTicket(ticket)
            observationRuns = saved
        } catch {
            observationRuns = []
        }
    }

    func sources(count: Int, mode: NRMode, sessions: [ChatSessionSummary], agents: [NetRunnerAgentSession] = [],
                 includesARC: Bool = false, preferredProject: UUID? = nil) -> [NRPaneSource] {
        if mode == .map {
            let ordered = graphs.filter { $0.id == preferredProject } + graphs.filter { $0.id != preferredProject }
            return [.device] + ordered.prefix(count - 1).map(NRPaneSource.graph)
        }
        // The selected project's own Claude Code sessions (executor, evaluator) come first, so a
        // Cyberdeck run opened in Multi-Terminal shows its real terminals, not unrelated ones.
        let projectAgents = agents.filter { preferredProject != nil && $0.projectID == preferredProject }
        let otherAgents = agents.filter { !(preferredProject != nil && $0.projectID == preferredProject) }
        var available = (projectAgents + otherAgents).map(NRPaneSource.agent) + sessions.map(NRPaneSource.session) + graphs.map(NRPaneSource.graph) + [.device]
        if includesARC { available.insert(.arc, at: min(1, sessions.count)) }
        var out = Array(available.prefix(count))
        if mode == .multi, let project = graphs.first(where: { $0.id == preferredProject }) {
            let selected = NRPaneSource.graph(project)
            if !out.contains(selected) {
                if count > 0, out.count == count { out.removeLast() }
                if out.count < count { out.append(selected) }
            }
        }
        var n = 0
        while out.count < count { out.append(.empty(n)); n += 1 }
        return out
    }
}

// MARK: - Root

struct NetRunnerRoot: View {
    private enum CyberdeckView: String {
        case map, board
    }

    let engine: AgentEngine
    @State private var mode: NRMode = .stella
    @State private var showDrawer = false
    @State private var showQuickhack = false
    @State private var showQuickhackOff = false
    @State private var showSettings = false
    @State private var showModelSetup = false
    @State private var showObservationRuns = false
    @State private var briefingRunID: UUID?
    @State private var showStopStatus = false
    @State private var stopStatus = ""
    @State private var settingsDestination: Notification.Name?
    @State private var phonePage = 0 // 0 = Stella, 1 = columns
    @AppStorage("nr.duo.cyberdeckView") private var cyberdeckView = CyberdeckView.map
    @AppStorage("nr.duo.directoryCollapsed") private var directoryCollapsed = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var mapNodeID: UUID?
    @State private var savedModels: [NetRunnerSetupProvider: String] = [:]
    @State private var stellaDragStart: CGFloat?
    @State private var boardDragStart: CGFloat?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("netrunner.quickhack.enabled") private var quickhackEnabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @AppStorage(NetRunnerNetworkPolicy.remoteInferenceKey) private var allowProviderInference = false
    @AppStorage(ArcBridge.enabledKey) private var arcEnabled = false
    @AppStorage(ArcBridge.endpointKey) private var arcLAN = ""
    @AppStorage(ArcBridge.tailnetKey) private var arcTailnet = ""
    @StateObject private var workspace = NRWorkspaceModel()
    @ObservedObject private var agentStore = NetRunnerAgentSessionStore.shared
    /// Layout state above the compact/expanded switch (fold/unfold, rotation, resizing): the
    /// Multi-Terminal arrangement, divider positions and the current layout mode.
    @StateObject private var duo = NRDuoLayoutState()
    /// Quickhack tools live here so a fold/unfold never stops a scan or loses the open tool.
    @StateObject private var quickhackTools = NRQuickhackTools()
    @AppStorage(NRDuoLayoutState.overrideKey) private var layoutOverrideRaw = NRLayoutOverride.auto.rawValue
    @AppStorage(NRDuoDiagnostics.enabledKey) private var showDiagnostics = false   // DUO-DIAG
    /// Unfolded sidebar: labelled (true) or the icon rail. Read back by NRSidebarStore (tested).
    @AppStorage(NRSidebarStore.expandedKey) private var sidebarExpanded = true
    /// The labelled sidebar slid over the columns from the rail or the header icons (transient).
    @State private var sidebarOverlay = NRSidebarOverlay()

    private var arcConfigured: Bool { !arcLAN.isEmpty || !arcTailnet.isEmpty }

    private var boardGraphs: [NetRunnerGoalGraph] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "nrSnapshotTour") && workspace.graphs.isEmpty { return [NRSnapshotTour.samplePlan] }
        #endif
        return workspace.graphs
    }

    private var layoutOverride: NRLayoutOverride { NRLayoutOverride(rawValue: layoutOverrideRaw) ?? .auto }
    /// Stella and the workspace side by side (medium or expanded).
    private var isTwoColumn: Bool { duo.mode.twoColumn }

    // Workspace selections live in NRDuoLayoutState (persisted, above the layout switch).
    private var directoryProjectID: UUID? {
        get { duo.directoryProjectID }
        nonmutating set { duo.directoryProjectID = newValue }
    }
    private var boardPlanID: UUID? {
        get { duo.boardPlanID }
        nonmutating set { duo.boardPlanID = newValue }
    }
    /// The focused (fullscreen) pane of the workspace on screen. Each workspace keeps its own.
    private var expanded: String? {
        get { duo.focus[workspaceMode(expanded: isTwoColumn).rawValue] }
        nonmutating set { duo.focus[workspaceMode(expanded: isTwoColumn).rawValue] = newValue }
    }

    /// Text-size factor for minimum panel widths (larger text needs wider panels).
    private var textScale: CGFloat {
        switch dynamicTypeSize {
        case .xSmall, .small, .medium, .large: return 1
        case .xLarge: return 1.05
        case .xxLarge: return 1.1
        case .xxxLarge: return 1.15
        case .accessibility1: return 1.25
        case .accessibility2: return 1.35
        default: return 1.45
        }
    }

    /// The workspace on screen. Two columns always show one beside Stella: the last workspace
    /// used (Multi-Terminal at first) when Stella is the selected mode (Duo doc: unfolding
    /// reveals the workstation). `mode` itself is never changed by a fold or unfold.
    private func workspaceMode(expanded twoColumn: Bool) -> NRMode {
        NRWorkspaceNav.workspaceMode(mode: mode, saved: duo.workspace, twoColumn: twoColumn)
    }

    private func sources(count: Int, for m: NRMode) -> [NRPaneSource] {
        workspace.sources(count: count, mode: m, sessions: engine.sessionStore.sessionSummaries,
                          agents: agentStore.sessions, includesARC: arcConfigured, preferredProject: directoryProjectID)
    }

    /// Every real session a terminal can be pinned to.
    private func pinChoices(for m: NRMode) -> [NRPaneSource] {
        guard m == .multi else { return [] }
        return sources(count: 32, for: m).filter { if case .empty = $0 { return false } else { return true } }
    }

    /// The sessions shown in Multi-Terminal / Cyberdeck map slots: the automatic order, with any
    /// slot the owner pinned to a session showing that session instead.
    private func paneSources(for m: NRMode) -> [NRPaneSource] {
        let count = duo.arrangement.count
        let automatic = sources(count: count, for: m)
        guard m == .multi, !duo.arrangement.pins.isEmpty else { return automatic }
        let pool = pinChoices(for: m)
        let byID = Dictionary((automatic + pool).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = NRTerminalArrangement.resolveSlots(count: count, automatic: automatic.map(\.id),
                                                     pool: pool.map(\.id), pins: duo.arrangement.pins)
        return ids.enumerated().map { slot, id in id.flatMap { byID[$0] } ?? .empty(100 + slot) }
    }

    var body: some View {
        rootBody
            .overlay(alignment: .bottom) { NRGoldenStatus() }
            // Greeting items (C6): open one plan in the exact place.
            .onReceive(NotificationCenter.default.publisher(for: .nrOpenPlanPlace)) { note in
                guard StellaAppLock.shared.unlocked, let id = note.userInfo?["planID"] as? UUID,
                      let place = (note.userInfo?["place"] as? String).flatMap(NRGreetingPlace.init(rawValue:)) else { return }
                Task {
                    await workspace.reload()
                    guard workspace.graphs.contains(where: { $0.id == id }) else { return }
                    switch place {
                    case .board:
                        setMode(.map); cyberdeckView = .board; boardPlanID = id; directoryProjectID = id
                    case .terminal:
                        setMode(.multi); directoryProjectID = id; phonePage = 1
                    case .quickhacks: break
                    }
                }
            }
            // Run progress (C3): one plain line in Stella's conversation per real run-store
            // event, after her current reply; the report id keeps it from repeating.
            .onReceive(NotificationCenter.default.publisher(for: .nrRunReport)) { note in
                guard let id = note.userInfo?["id"] as? UUID, let text = note.userInfo?["text"] as? String,
                      !text.isEmpty else { return }
                Task {
                    while engine.isProcessing { try? await Task.sleep(nanoseconds: 300_000_000) }
                    guard !engine.messages.contains(where: { $0.id == id }) else { return }
                    engine.messages.append(ChatMessage(id: id, role: .assistant, content: text))
                    NRPerf.mark("cohesion.run_report", "final=\(note.userInfo?["final"] as? Bool ?? false)")
                }
            }
            .onChange(of: boardPlanID) { _, id in if let id { directoryProjectID = id } }
            // Navigation trace marks (perf log).
            .onChange(of: cyberdeckView) { old, new in NRPerf.mark("nav.cyberdeck_view", "\(old)->\(new)") }
            .onAppear {
                NRPerf.mark("nav.root_appear", "mode=\(mode)")
            }
            // Leaving the unlocked app (lock) ends every Quickhack tool, as closing them does.
            .onDisappear { quickhackTools.closeAll() }
            #if DEBUG || NR_DIAGNOSTICS
            // DUO-DIAG: turn counts for the read-out and the continuity UI test.
            .onChange(of: engine.messagesRevision) { _, _ in if showDiagnostics { NRDuoEngineProbe.shared.update(engine: engine) } }
            .onChange(of: engine.isProcessing) { _, _ in if showDiagnostics { NRDuoEngineProbe.shared.update(engine: engine) } }
            .onChange(of: showDiagnostics, initial: true) { _, on in if on { NRDuoEngineProbe.shared.update(engine: engine) } }
            #endif

    }

    private var rootBody: some View {
        GeometryReader { geo in
            // The layout follows the window's logical width (never the device idiom: the
            // foldable reports itself as an iPhone folded and unfolded).
            // Compact / medium / expanded from the usable size inside the safe areas, the text
            // size and each panel's minimum usable size (NRAdaptiveLayout).
            // Breakpoints as at 3c50eff (full width). Unfolded, the workspaces take the form the
            // remaining width allows: labelled sidebar, rail, or icons in Stella's header.
            let layout = NRWorkspaceNav.layoutMode(width: geo.size.width, height: geo.size.height, textScale: textScale,
                                                   previous: duo.mode, override: layoutOverride)
            let wide = layout.twoColumn
            let form = NRWorkspaceNav.sidebarForm(total: geo.size.width, mode: layout, textScale: textScale,
                                                  expandedPreferred: sidebarExpanded)
            let labelledFits = NRWorkspaceNav.sidebarForm(total: geo.size.width, mode: layout, textScale: textScale,
                                                          expandedPreferred: true) == .labelled
            let sidebar = form.width(textScale: textScale)
            let columns = NRWorkspaceNav.contentWidth(total: geo.size.width, sidebar: sidebar)
            let stellaWidth = NRAdaptiveLayout.stellaWidth(total: columns, fraction: duo.stellaFraction,
                                                           textScale: textScale)
            // The sidebar is added before the columns, so the columns (and Stella's single
            // ContentView inside them) keep their place in the view tree across a fold.
            HStack(spacing: 0) {
                if wide && (form == .rail || form == .labelled) {
                    workspaceSidebar(width: sidebar, form: form, labelledFits: labelledFits)
                }
                VStack(spacing: 0) {
                    if wide {
                        expandedBar(stellaWidth: stellaWidth, headerIcons: form == .header)
                    } else if mode != .stella {
                        workBar(wide: false)
                    }
                    GeometryReader { workspaceArea in
                        content(width: workspaceArea.size.width, height: workspaceArea.size.height, wide: wide,
                                stellaWidth: stellaWidth, total: columns)
                    }
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            // The over-the-columns sidebar floats above everything here: it reserves no width,
            // so the layout, the columns and Stella's view never change when it opens or closes.
            .overlay(alignment: .leading) { sidebarOverlayView(total: geo.size.width, form: form) }
            .onChange(of: layout, initial: true) { old, new in
                duo.noteMode(new)
                sidebarOverlay.handle(.layoutChanged(old, new), form: form)
            }
            .onChange(of: form) { _, new in sidebarOverlay.handle(.formChanged(new), form: new) }
            #if DEBUG || NR_DIAGNOSTICS
            // DUO-DIAG: temporary development read-out of the real window geometry.
            .overlay(alignment: .top) {
                if showDiagnostics {
                    let barHeight: CGFloat = wide || mode != .stella ? 48 : 0
                    NRDuoDiagnosticsPanel(
                        metrics: NRDuoMetrics(
                            content: geo.size, insets: geo.safeAreaInsets, mode: layout, override: layoutOverride,
                            stellaWidth: wide ? stellaWidth : geo.size.width,
                            workspace: CGSize(width: wide ? columns - stellaWidth - 1 : geo.size.width,
                                              height: geo.size.height - barHeight),
                            terminalsShown: terminalsShown(wide: wide, height: geo.size.height - barHeight),
                            terminalsWanted: duo.arrangement.count),
                        switchCount: duo.switchCount)
                        .padding(.top, 56)
                }
            }
            #endif
        }
        .overlay { drawerOverlay }
        .alert("Stop active work", isPresented: $showStopStatus) {
            Button("Done", role: .cancel) {}
        } message: {
            Text(stopStatus)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            showModelSetup = false
            refreshSavedModels()
            openSettingsDestination()
        }) {
            if showModelSetup {
                NavigationStack {
                    NetRunnerSetupView(engine: engine)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { showSettings = false }
                            }
                        }
                }
            } else {
                NRSettingsView(engine: engine) { destination in
                    settingsDestination = destination
                    showSettings = false
                }
            }
        }
        // Folded: Quickhacks cover the screen. Unfolded: they open in the workspace beside Stella
        // (see `workspaceView`); the same tools object serves both, so a fold never stops a scan.
        .fullScreenCover(isPresented: Binding(
            get: { showQuickhack && !isTwoColumn },
            set: { presented in if !presented && !isTwoColumn { showQuickhack = false } }
        )) {
            NRQuickhackView(tools: quickhackTools) { showQuickhack = false }
        }
        .sheet(isPresented: $showObservationRuns, onDismiss: { briefingRunID = nil }) {
            NavigationStack {
                ScrollView {
                    StellaPlanSettings(showsExecutionGraph: true, openConsole: openObservationConsole,
                                       initialRunID: briefingRunID)
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding()
                }
                .frame(maxWidth: .infinity)
                .background(Theme.bg)
                .navigationTitle("Observation runs")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showObservationRuns = false }
                    }
                }
            }
        }
        .task {
            refreshSavedModels()
            await workspace.reload()
        }
        .task(id: scenePhase) {
            if scenePhase == .active, let ticket = try? StellaAppLock.sessionTicket() {
                try? await NetRunnerJournal.shared.reconcileRecovery(session: ticket)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshSavedModels() }
        }
        .onChange(of: mode) { _, _ in Task { await workspace.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: .nrSavedGraphs)) { note in
            Task {
                await workspace.reload()
                // A plan Stella just created (C1): once her reply has finished, open it on the
                // Board so the objective carries straight into Cyberdeck.
                guard let id = note.object as? UUID, workspace.graphs.contains(where: { $0.id == id }) else { return }
                NRPerf.mark("cohesion.plan_open.wait")
                while engine.isProcessing { try? await Task.sleep(nanoseconds: 200_000_000) }
                try? await Task.sleep(nanoseconds: 1_200_000_000)   // let the confirmation be read
                setMode(.map)
                cyberdeckView = .board
                directoryProjectID = id
                boardPlanID = id
                NRPerf.mark("cohesion.plan_opened")
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .nrObservationRunsChanged) {
                await workspace.reloadObservationRuns()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenDrawer)) { _ in showDrawer = true }
        .onReceive(NotificationCenter.default.publisher(for: .nrSelectMode)) { note in
            guard StellaAppLock.shared.unlocked, let mode = note.object as? NRMode else { return }
            setMode(mode)
        }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenModelSetup)) { _ in
            showModelSetup = true
            showSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenQuickhack)) { _ in
            // Nav defect 7: say why nothing opens when Quickhack mode is off.
            if quickhackEnabled { showQuickhack = true } else { showQuickhackOff = true }
        }
        .alert("Quickhacks are off", isPresented: $showQuickhackOff) {
            Button("Turn on") { quickhackEnabled = true; showQuickhack = true }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Quickhack mode is off. Turn it on to open your Quickhacks.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .nrSendPrompt)) { _ in phonePage = 0 }
        // Compact: a terminal's spoken words show in Stella's review box, so show Stella.
        .onReceive(NotificationCenter.default.publisher(for: .nrReviewDraft)) { _ in phonePage = 0 }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenSession)) { _ in phonePage = 0 }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenObservationRun)) { note in
            guard StellaAppLock.shared.unlocked, let id = note.userInfo?["id"] as? UUID else { return }
            briefingRunID = id
            showObservationRuns = true
        }
        // Expanded: the persistent bar above both columns replaces Stella's own header.
        .environment(\.nrShowsChatHeader, mode == .stella && !isTwoColumn)
        #if DEBUG
        .task {
            await NRSnapshotTour.runIfRequested(
                setMode: { setMode($0) }, setPage: { phonePage = $0 },
                showBoard: { cyberdeckView = .board }, openSettings: { showSettings = true }
            )
        }
        #endif
    }

    private func refreshSavedModels() {
        savedModels = NetRunnerSetupProvider.allCases.reduce(into: [:]) { models, provider in
            models[provider] = NetRunnerModelConnections.read(provider)?.model
        }
    }

    private func workBar(wide: Bool) -> some View {
        HStack(spacing: 2) {
            iconButton("line.3.horizontal", "Open navigation") { showDrawer = true }
            Text(mode.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Menu {
                ForEach(NRMode.allCases) { m in
                    Button { setMode(m) } label: {
                        Label(m.title, systemImage: m == mode ? "checkmark" : "")
                    }
                    .accessibilityIdentifier("nav.screen.\(m.title)")
                }
                if quickhackEnabled {
                    Button { showQuickhack = true } label: { Label("Quickhacks", systemImage: "hexagon") }
                }
                if mode != .stella, !wide, workspace.graphs.count > 1 {
                    Picker("Project", selection: directorySelection) {
                        ForEach(workspace.graphs) { Text($0.title).tag(Optional($0.id)) }
                    }
                }
            } label: {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Switch screen")
            .accessibilityIdentifier("nav.switch")
            if !wide {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { phonePage = phonePage == 0 ? 1 : 0 }
                } label: {
                    Text(phonePage == 0 ? (mode == .map ? "Cyberdeck" : "Columns") : "Stella")
                        .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10).frame(height: 44)
                }.buttonStyle(.plain)
            }
            if mode == .multi {
                Menu {
                    Picker("Columns", selection: terminalCount) {
                        ForEach(NRTerminalArrangement.countRange, id: \.self) { Text("\($0) columns").tag($0) }
                    }
                } label: {
                    Image(systemName: "square.split.2x1")
                        .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Number of columns")
            }
        }
        .padding(.leading, 4).padding(.trailing, 6)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var terminalCount: Binding<Int> {
        Binding(get: { duo.arrangement.count }, set: { duo.arrangement.setCount($0); duo.save() })
    }

    /// Visible Multi-Terminal slots: stacked terminals that fit the expanded height, or every
    /// column (paged) when compact.
    private func terminalsShown(wide: Bool, height: CGFloat) -> Int {
        guard wide else { return duo.arrangement.count }
        return duo.arrangement.visibleCount(height: height)
    }

    // MARK: Expanded (unfolded / landscape) navigation

    /// One persistent bar over both columns: Stella's title above Stella, the workspace's title
    /// and its controls above the workspace. The workspaces themselves are in the sidebar.
    /// `headerIcons`: two columns at their minimum leave no room for the rail, so the menu
    /// button and the four workspace icons sit in Stella's header (4 x 44 pt fit her 340 pt).
    private func expandedBar(stellaWidth: CGFloat, headerIcons: Bool) -> some View {
        let current = workspaceMode(expanded: true)
        return HStack(spacing: 0) {
            HStack(spacing: 2) {
                if headerIcons {
                    iconButton("line.3.horizontal", "Open navigation") { showDrawer = true }
                }
                Text("Stella")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .padding(.leading, headerIcons ? 0 : 14)
                Spacer(minLength: 4)
                if headerIcons {
                    let selected = NRWorkspaceNav.selected(mode: mode, saved: duo.workspace, showQuickhack: showQuickhack,
                                                           twoColumn: true, phonePage: phonePage)
                    HStack(spacing: 0) {
                        ForEach(NRWorkspaceNav.items, id: \.self) { item in
                            headerItem(item, selected: item == selected)
                        }
                        // Expandable sidebar: the labels slide over the columns.
                        Button { expandSidebar(form: .header, labelledFits: false) } label: {
                            Image(systemName: "sidebar.leading")
                                .font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand sidebar")
                        .accessibilityIdentifier("nav.sidebar.toggle")
                    }
                    .padding(.trailing, 4)
                }
            }
            .frame(width: stellaWidth, alignment: .leading)
            Rectangle().fill(Theme.border).frame(width: 1)
            Text(showQuickhack ? NRWorkspace.quickhack.title : current.title)
                .font(Theme.mono(13, weight: .semibold)).tracking(1.5)
                .foregroundStyle(Theme.textSecondary)
                .textCase(.uppercase)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if current == .multi && !showQuickhack {
                Menu {
                    Picker("Terminals", selection: terminalCount) {
                        ForEach(NRTerminalArrangement.countRange, id: \.self) { Text("\($0) terminals").tag($0) }
                    }
                    if !duo.arrangement.pins.isEmpty {
                        Button("Unpin all terminals") {
                            for slot in 0..<NRTerminalArrangement.countRange.upperBound { duo.arrangement.setPin(nil, slot: slot) }
                            duo.save()
                        }
                    }
                    Button("Equal heights") { duo.arrangement.resetHeights(); duo.save() }
                } label: {
                    Image(systemName: "square.split.1x2")
                        .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Number of terminals")
                .accessibilityIdentifier("duo.terminalCount")
            }
            switchScreenMenu
        }
        .padding(.trailing, 6)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    /// Unfolded: the persistent vertical sidebar (R-DUO-2). Permanent access to the four
    /// workspaces; Stella stays on screen in her column, so her item is marked live, and the
    /// selected item is the workspace beside her. Labelled, or the icon rail when the owner
    /// collapses it or the window has no room for labels. Never a bottom bar.
    /// `overlay`: the same sidebar slid over the columns (from the rail or the header icons).
    private func workspaceSidebar(width: CGFloat, form: NRSidebarForm, labelledFits: Bool,
                                  overlay: Bool = false) -> some View {
        let labelled = width > NRWorkspaceNav.railWidth
        let selected = NRWorkspaceNav.selected(mode: mode, saved: duo.workspace, showQuickhack: showQuickhack,
                                               twoColumn: true, phonePage: phonePage)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                iconButton("line.3.horizontal", "Open navigation") {
                    closeSidebarOverlay()
                    showDrawer = true
                }
                if labelled {
                    Text("NETRUNNER")
                        .font(Theme.mono(12, weight: .semibold)).tracking(2.5)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, labelled ? 6 : 10)
            .frame(height: 48, alignment: .leading)
            Rectangle().fill(Theme.border).frame(height: 1).padding(.bottom, 8)
            ForEach(NRWorkspaceNav.items, id: \.self) { item in
                sidebarItem(item, labelled: labelled, selected: item == selected,
                            live: item == .stella && selected != .stella)
            }
            Spacer(minLength: 8)
            sidebarButton(title: "Settings", symbol: "gearshape", labelled: labelled, id: "nav.tab.Settings") {
                closeSidebarOverlay()
                showSettings = true
            }
            // The rail always offers the labels (beside the columns where they fit, else over them).
            if overlay {
                sidebarButton(title: "Close sidebar", symbol: "sidebar.left", labelled: labelled,
                              id: "nav.sidebar.toggle") { closeSidebarOverlay() }
            } else if form == .labelled {
                sidebarButton(title: "Collapse sidebar", symbol: "sidebar.left", labelled: labelled,
                              id: "nav.sidebar.toggle") {
                    withAnimation(.easeOut(duration: 0.2)) { sidebarExpanded = false }
                }
            } else {
                sidebarButton(title: "Expand sidebar", symbol: "sidebar.leading", labelled: labelled,
                              id: "nav.sidebar.toggle") { expandSidebar(form: form, labelledFits: labelledFits) }
            }
        }
        .padding(.bottom, 8)
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.bgElevated.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
        .accessibilityIdentifier(overlay ? "nav.sidebar.overlay" : "nav.sidebar")
    }

    private func expandSidebar(form: NRSidebarForm, labelledFits: Bool) {
        switch NRWorkspaceNav.expandAction(form: form, labelledFits: labelledFits) {
        case .persist:
            withAnimation(.easeOut(duration: 0.2)) { sidebarExpanded = true }
        case .overlay:
            sidebarOverlay.handle(.open, form: form)
        }
    }

    private func closeSidebarOverlay() { sidebarOverlay.handle(.select, form: .rail) }

    /// The labelled sidebar over the columns: a dimmed backdrop closes it on an outside tap;
    /// accessibility-modal, and the VoiceOver escape gesture closes it.
    private func sidebarOverlayView(total: CGFloat, form: NRSidebarForm) -> some View {
        ZStack(alignment: .leading) {
            if sidebarOverlay.isOpen {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture { sidebarOverlay.handle(.outsideTap, form: form) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                workspaceSidebar(width: NRSidebarOverlay.width(total: total, textScale: textScale), form: form,
                                 labelledFits: false, overlay: true)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { sidebarOverlay.handle(.escape, form: form) }
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.easeOut(duration: 0.2), value: sidebarOverlay.isOpen)
    }

    private func sidebarItem(_ item: NRWorkspace, labelled: Bool, selected: Bool, live: Bool) -> some View {
        let off = item == .quickhack && !quickhackEnabled
        return Button { perform(item) } label: {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.system(size: 17, weight: selected ? .semibold : .regular))
                    .frame(width: 24)
                    .overlay(alignment: .topTrailing) {
                        // Stella is always on screen beside the workspace: a live mark, not a selection.
                        if live { Circle().fill(Theme.cyan).frame(width: 6, height: 6).offset(x: 4, y: -2) }
                    }
                if labelled {
                    Text(item.title)
                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    if off {
                        Text("OFF").font(Theme.mono(10, weight: .semibold)).tracking(1)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .foregroundStyle(selected ? Theme.textPrimary : (off ? Theme.textTertiary : Theme.textSecondary))
            .padding(.leading, labelled ? 16 : 0)
            .padding(.trailing, labelled ? 12 : 0)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: labelled ? .leading : .center)
            .background(selected ? Theme.accentSubtle : .clear)
            .overlay(alignment: .leading) {
                Rectangle().fill(selected ? Theme.accent : .clear).frame(width: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(off ? "Off" : (live ? "On screen" : ""))
        .accessibilityHint(off ? "Quickhack mode is off" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(item.tabID)
    }

    /// A workspace icon in Stella's header (the narrowest two-column form).
    private func headerItem(_ item: NRWorkspace, selected: Bool) -> some View {
        let off = item == .quickhack && !quickhackEnabled
        let live = item == .stella && !selected
        return Button { perform(item) } label: {
            Image(systemName: item.symbol)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.textPrimary : (off ? Theme.textTertiary : Theme.textSecondary))
                .frame(width: 44, height: 44)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selected ? Theme.accent : .clear).frame(width: 20, height: 2).offset(y: -6)
                }
                .overlay(alignment: .topTrailing) {
                    if live { Circle().fill(Theme.cyan).frame(width: 6, height: 6).offset(x: -10, y: 10) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(off ? "Off" : (live ? "On screen" : ""))
        .accessibilityHint(off ? "Quickhack mode is off" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(item.tabID)
    }

    private func sidebarButton(title: String, symbol: String, labelled: Bool, id: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
                if labelled {
                    Text(title).font(.system(size: 15)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.leading, labelled ? 16 : 0)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: labelled ? .leading : .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    /// A workspace chosen in the sidebar (unfolded) or the drawer (folded).
    private func perform(_ item: NRWorkspace) {
        closeSidebarOverlay()   // a selection closes the over-the-columns sidebar
        switch NRWorkspaceNav.action(for: item, quickhackEnabled: quickhackEnabled) {
        case let .select(m, closesQuickhack):
            if closesQuickhack { selectWorkspace(m) } else { setMode(m) }
        case .openQuickhack:
            showQuickhack = true
        case .quickhackOff:
            showQuickhackOff = true   // the existing "Quickhacks are off" alert: never opens them
        }
    }

    /// The same "Switch screen" menu as the compact bars (screens by id, Quickhacks).
    private var switchScreenMenu: some View {
        Menu {
            ForEach(NRMode.allCases) { m in
                Button { selectWorkspace(m) } label: {
                    Label(m.title, systemImage: m == mode ? "checkmark" : "")
                }
                .accessibilityIdentifier("nav.screen.\(m.title)")
            }
            if quickhackEnabled {
                Button { showQuickhack = true } label: { Label("Quickhacks", systemImage: "hexagon") }
                    .accessibilityIdentifier("nav.screen.Quickhacks")
            }
        } label: {
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Switch screen")
        .accessibilityIdentifier("nav.switch")
    }

    /// Expanded tab / menu choice: closes Quickhacks (which stops its tools, as Close does).
    private func selectWorkspace(_ m: NRMode) {
        if showQuickhack {
            quickhackTools.closeAll()
            showQuickhack = false
        }
        setMode(m)
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17)).foregroundStyle(Theme.textPrimary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    // One ContentView for the whole session; only its frame changes. It sits at the same place
    // in the view tree in the compact and the expanded layout, so a fold, unfold or rotation
    // never recreates it (its draft, recording and scroll state stay) and never re-runs its
    // setup. The workspace beside it is rebuilt from state owned here and in the stores.
    @ViewBuilder
    private func content(width: CGFloat, height: CGFloat, wide: Bool, stellaWidth: CGFloat, total: CGFloat) -> some View {
        let current = workspaceMode(expanded: wide)
        let chatVisible = wide || mode == .stella || phonePage == 0
        let panesVisible = wide || (mode != .stella && phonePage == 1)
        let chatWidth: CGFloat = wide ? stellaWidth : width
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if wide && !workspace.graphs.isEmpty {
                    projectDirectory(maxHeight: height * 0.4)
                }
                ContentView(engine: engine)
            }
                .frame(width: chatWidth, height: height)
                .frame(width: chatVisible ? chatWidth : 0, height: height)
                .opacity(chatVisible ? 1 : 0)
                .clipped()
                .allowsHitTesting(chatVisible)
                .accessibilityHidden(!chatVisible)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 32).onEnded { value in
                        let drag = value.translation
                        // Folded, one-handed: a swipe from the leading edge opens the sidebar.
                        if NRWorkspaceNav.edgeSwipeOpensSidebar(startX: value.startLocation.x, dx: drag.width,
                                                                dy: drag.height, velocityX: value.velocity.width,
                                                                twoColumn: wide) {
                            showDrawer = true
                            return
                        }
                        guard mode == .multi, !wide, phonePage == 0,
                              drag.width < -64, abs(drag.width) > abs(drag.height) * 1.5 else { return }
                        withAnimation(.easeOut(duration: 0.2)) { phonePage = 1 }
                    }
                )
            if panesVisible {
                if wide {
                    stellaDivider(width: stellaWidth, total: total)
                }
                workspaceView(mode: current, width: wide ? max(0, width - chatWidth - 1) : width, height: height, wide: wide)
                    // Folded Multi-Terminal / Cyberdeck pages: a flick from the leading edge opens
                    // the sidebar there too (one-handed). Simultaneous and pass-through: it acts
                    // only on a fast swipe starting within 16 pt of the edge, so taps, text
                    // selection, map pans and Board scrolls work as before. Off when unfolded.
                    .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
                        if NRWorkspaceNav.edgeSwipeOpensSidebar(
                            startX: value.startLocation.x, dx: value.translation.width, dy: value.translation.height,
                            velocityX: value.velocity.width, twoColumn: wide, edge: NRWorkspaceNav.pageEdgeWidth) {
                            showDrawer = true
                        }
                    }, including: wide ? .subviews : .all)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Drag to give Stella or the workspace more room; double tap restores the default split.
    private func stellaDivider(width: CGFloat, total: CGFloat) -> some View {
        NRColumnDivider(label: "Resize Stella and the workspace", onDrag: { dx in
            let start = stellaDragStart ?? width
            if stellaDragStart == nil { stellaDragStart = width }
            duo.stellaFraction = NRAdaptiveLayout.stellaFraction(total: total, width: start + dx, textScale: textScale)
        }, onEnd: {
            stellaDragStart = nil
            duo.save()
        }, onReset: {
            duo.stellaFraction = NRAdaptiveLayout.defaultStellaFraction
        })
    }

    @ViewBuilder
    private func workspaceView(mode current: NRMode, width: CGFloat, height: CGFloat, wide: Bool) -> some View {
        if wide && showQuickhack {
            NRQuickhackView(tools: quickhackTools,
                            split: duo.mode == .expanded && width >= NRAdaptiveLayout.quickhackSplitMinWidth) {
                showQuickhack = false
            }
            .frame(width: width, height: height)
        } else if current == .map {
            cyberdeck(width: width, height: height, wide: wide)
        } else {
            panes(mode: current, wide: wide, width: width, height: height).frame(height: height)
        }
    }

    private func cyberdeck(width: CGFloat, height: CGFloat, wide: Bool) -> some View {
        // Expanded and wide enough: the Board and the selected plan's map side by side
        // (master-detail). Otherwise the Map/Board switch, with Board columns sharing the width.
        let split = NRCyberdeckFocus.mapBesideBoard(mode: duo.mode, showsBoard: cyberdeckView == .board, width: width)
        let boardWidth = split ? min(max(width * duo.boardFraction, 300), width - 320) : width
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Cyberdeck view", selection: $cyberdeckView) {
                    Text("Map").tag(CyberdeckView.map)
                    Text("Board").tag(CyberdeckView.board)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: wide ? 360 : .infinity)
                if wide { Spacer(minLength: 0) }
                Button("Runs") { showObservationRuns = true }
                    .frame(minHeight: 44)
                    .accessibilityLabel("Observation runs")
            }
            .padding(.horizontal, 14)
            // Map/Board stays on top of the Map: taps on Board were lost while the
            // Map laid out beneath it (runs 24-31).
            .zIndex(1)
            if cyberdeckView == .board {
                if let err = workspace.loadError {
                    Text(err).font(.footnote).foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("board.loadError")
                }
                if split {
                    HStack(spacing: 0) {
                        board(columnWidth: NRAdaptiveLayout.boardColumnWidth(available: boardWidth - 28, count: boardGraphs.count),
                              mapBesideBoard: true)
                            .frame(width: boardWidth)
                        NRColumnDivider(label: "Resize the Board and the map", onDrag: { dx in
                            let start = boardDragStart ?? boardWidth
                            if boardDragStart == nil { boardDragStart = boardWidth }
                            duo.boardFraction = min(max((start + dx) / width, 0.25), 0.75)
                        }, onEnd: {
                            boardDragStart = nil
                            duo.save()
                        }, onReset: { duo.boardFraction = 0.5 })
                        selectedPlanMap
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    board(columnWidth: wide ? NRAdaptiveLayout.boardColumnWidth(available: width - 28, count: boardGraphs.count)
                                            : NRAdaptiveLayout.boardColumnMinWidth,
                          mapBesideBoard: false)
                }
            } else {
                panes(mode: .map, wide: wide, width: width, height: height)
                    .clipped()
                    .contentShape(Rectangle())
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    /// `mapBesideBoard`: the selected plan's map is beside the Board (expanded split); otherwise
    /// a tapped card opens on the Map in place of the Board.
    private func board(columnWidth: CGFloat, mapBesideBoard: Bool) -> some View {
        NRPlanBoard(graphs: boardGraphs, selection: $duo.boardPlanID, columnWidth: columnWidth,
                    editPlans: openPlanStudio,
                    openNode: { plan, node in openBoardNode(planID: plan, nodeID: node, mapBesideBoard: mapBesideBoard) })
    }

    /// The detail beside the Board: the selected plan's map (the first plan when none is selected).
    @ViewBuilder
    private var selectedPlanMap: some View {
        let plan = boardGraphs.first { $0.id == boardPlanID } ?? boardGraphs.first
        if let plan {
            let context = mapContext()
            column(.graph(plan), mode: .map, environment: context.0, connections: context.1)
                .id(plan.id)
        } else {
            ContentUnavailableView("No plan selected", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("Saved plans appear on the Board; tap one to see its map here."))
        }
    }

    /// Persistent, collapsible project directory above Stella (two columns). Choosing a project
    /// orders its sessions first in Multi-Terminal and selects it on the Board and map.
    private func projectDirectory(maxHeight: CGFloat) -> some View {
        NRProjectDirectory(graphs: workspace.graphs,
                           selection: directorySelection,
                           collapsed: $directoryCollapsed,
                           maxHeight: maxHeight)
    }

    private func mapContext() -> (NRWebModel, NRMapConnections) {
        let localModelID = engine.installedModelID(preferredIDs: [engine.config.selectedModelID])
        let localModelName = engine.availableModels.first(where: { $0.id == localModelID })?.displayName
        let connections = NRMapConnections(localModelName: localModelName, savedModels: savedModels,
                                           providerInferenceAllowed: !isolated && allowProviderInference,
                                           arcConfigured: arcConfigured,
                                           arcAllowed: !isolated && arcEnabled)
        let environment = NRWebModel.environment(
            graphs: workspace.graphs,
            sessions: engine.sessionStore.sessionSummaries,
            connections: connections
        )
        return (environment, connections)
    }

    @ViewBuilder
    private func panes(mode current: NRMode, wide: Bool, width: CGFloat, height: CGFloat) -> some View {
        let all = paneSources(for: current)
        let focused = expanded.flatMap { id in
            all.first { $0.id == id } ?? workspace.graphs
                .first { $0.id.uuidString == id }
                .map(NRPaneSource.graph)
                ?? workspace.observationRuns.map(NRPaneSource.observation).first { $0.id == id }
        }
        let context = mapContext()
        let environment = context.0
        let connections = context.1
        let choices = pinChoices(for: current)
        if wide && current == .multi {
            // Expanded Multi-Terminal: 2-4 terminals stacked top to bottom, each independent,
            // with drag dividers. A focused terminal takes the whole height (fullscreen).
            // Fullscreen never changes the arrangement, so restore brings back the same terminals,
            // order and heights (NRTerminalFocus, unit tested).
            let byID = Dictionary((all + (focused.map { [$0] } ?? [])).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
            let shown = NRTerminalFocus.shown(slots: all.map(\.id), focused: focused?.id,
                                              visible: duo.arrangement.visibleCount(height: height))
            NRTerminalStack(ids: shown, height: height, layout: duo) { slot, id in
                if let s = byID[id] {
                    column(s, mode: current, environment: environment, connections: connections,
                           slot: focused == nil ? slot : nil, choices: choices)
                }
            }
        } else if wide || focused != nil || all.count == 1 {
            let sources = focused.map { [$0] } ?? all
            HStack(spacing: 0) {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                    column(s, mode: current, environment: environment, connections: connections).frame(maxWidth: .infinity)
                }
            }
        } else {
            let sources = all
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                        column(s, mode: current, environment: environment, connections: connections,
                               page: "\(i + 1)/\(sources.count)",
                               slot: current == .multi && focused == nil ? i : nil, choices: choices)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
        }
    }

    private func openObservationConsole(_ runID: UUID) {
        Task {
            await workspace.reloadObservationRuns()
            guard let run = workspace.observationRuns.first(where: { $0.id == runID }) else { return }
            setMode(.multi)
            phonePage = 1
            expanded = NRPaneSource.observation(run).id
            showObservationRuns = false
        }
    }

    private func column(_ s: NRPaneSource, mode current: NRMode, environment: NRWebModel, connections: NRMapConnections,
                        page: String = "", slot: Int? = nil, choices: [NRPaneSource] = []) -> some View {
        NRPane(source: s,
               engine: engine,
               environment: environment,
               connections: connections,
               openPlan: openPlan,
               initialMapSelection: expanded == s.id ? mapNodeID?.uuidString : nil,
               onInitialMapSelection: { mapNodeID = nil },
               page: page,
               showsMap: Binding(get: { workspace.paneView[s.id] ?? (current == .map) },
                                 set: { workspace.paneView[s.id] = $0 }),
               isExpanded: expanded == s.id,
               toggleExpand: {
                   mapNodeID = nil
                   withAnimation(.easeOut(duration: 0.2)) { expanded = NRTerminalFocus.toggled(expanded, s.id) }
               },
               sessionChoices: slot == nil ? [] : choices,
               pinnedHere: slot.map { duo.arrangement.pin(slot: $0) == s.id } ?? false,
               choose: { id in
                   guard let slot else { return }
                   duo.arrangement.setPin(id, slot: slot)
                   duo.save()
               })
    }

    /// The Cyberdeck selection (Board plan, directory project, plan open on the Map, Board or
    /// Map on screen) changes only through NRCyberdeckFocus (unit tested), so the Board and the
    /// Map always show the same plan.
    private func updateCyberdeck(_ change: (inout NRCyberdeckFocus) -> Void) {
        let mapKey = NRMode.map.rawValue
        var deck = NRCyberdeckFocus(showsBoard: cyberdeckView == .board, boardPlanID: duo.boardPlanID,
                                    directoryProjectID: duo.directoryProjectID, mapFocus: duo.focus[mapKey],
                                    mapNodeID: mapNodeID)
        change(&deck)
        let view: CyberdeckView = deck.showsBoard ? .board : .map
        if cyberdeckView != view { cyberdeckView = view }
        if duo.boardPlanID != deck.boardPlanID { duo.boardPlanID = deck.boardPlanID }
        if duo.directoryProjectID != deck.directoryProjectID { duo.directoryProjectID = deck.directoryProjectID }
        if duo.focus[mapKey] != deck.mapFocus { duo.focus[mapKey] = deck.mapFocus }
        if mapNodeID != deck.mapNodeID { mapNodeID = deck.mapNodeID }
    }

    /// The project directory (and the compact project picker): selects the project on the Board
    /// and moves an open map to it.
    private var directorySelection: Binding<UUID?> {
        Binding(get: { duo.directoryProjectID }, set: { id in updateCyberdeck { $0.selectProject(id) } })
    }

    private func openPlan(_ id: UUID) {
        guard workspace.graphs.contains(where: { $0.id == id }) else { return }
        setMode(.map)
        updateCyberdeck { $0.openPlan(id) }
    }

    /// A Board card: opens on the Map with the card selected (beside the Board when expanded,
    /// in place of the Board otherwise).
    private func openBoardNode(planID: UUID, nodeID: UUID, mapBesideBoard: Bool) {
        // The Board draws boardGraphs (which, in Debug snapshot tours, can be the sample plan), so the
        // card it shows must be validated against the same list.
        guard boardGraphs.contains(where: { graph in
            graph.id == planID && graph.nodes.contains { $0.id == nodeID }
        }) else {
            NRPerf.mark("cyberdeck.card_open", "refused: plan or card not loaded (\(boardGraphs.count) plans)")
            return
        }
        setMode(.map)
        // The map is the destination even if this pane was last switched to its console.
        workspace.paneView[planID.uuidString] = true
        updateCyberdeck { $0.openCard(planID: planID, nodeID: nodeID, mapBesideBoard: mapBesideBoard) }
        NRPerf.mark("cyberdeck.card_open", mapBesideBoard ? "beside" : "map")
    }

    private func openPlanStudio(planID: UUID?) {
        NotificationCenter.default.post(
            name: .nrOpenGraphStudio,
            object: nil,
            userInfo: planID.map { ["planID": $0] }
        )
    }

    private func setMode(_ m: NRMode) {
        NRPerf.mark("nav.mode", "\(mode)->\(m)")
        // Focused panes and selections stay with their workspace (NRDuoLayoutState.focus);
        // only the one-shot map hand-off is cleared.
        if m != mode { mapNodeID = nil }
        if m != .stella { duo.workspace = m.rawValue }
        mode = m
        phonePage = m == .stella ? 0 : 1
    }

    private func stopActiveWork() {
        guard StellaAppLock.shared.unlocked else { return }
        Task {
            do {
                let ticket = try StellaAppLock.sessionTicket()
                let wasGenerating = engine.isProcessing || engine.isModelGenerating ||
                    engine.inference.isGenerating || engine.coordinator.currentTransaction != nil
                engine.cancelActiveGeneration()
                let observation = try await StellaPlanStore.shared.requestStop(session: ticket)
                try StellaAppLock.validateTicket(ticket)
                let automatic = NetRunnerRunStore.shared.stopAllAutomatic()
                let sessions = NetRunnerAgentSessionStore.shared.stopAll()
                var requested: [String] = []
                if automatic > 0 { requested.append("\(automatic) Cyberdeck automatic run(s)") }
                if sessions > 0 { requested.append("\(sessions) local agent stream(s)") }
                if wasGenerating { requested.append("Stella’s current reply") }
                if observation != nil { requested.append("the active observation run") }
                var status = "No active local Stella reply, observation, automatic run or agent stream was found."
                if !requested.isEmpty {
                    status = "Stop requested for " + requested.joined(separator: " and ") + ". Remote effects must be reconciled independently."
                    do {
                        try await NetRunnerJournal.shared.record("device.stop", outcome: "requested",
                                                                 receipt: observation?.uuidString)
                    } catch {
                        status += " The operations journal could not save the request."
                    }
                }
                try StellaAppLock.validateTicket(ticket)
                stopStatus = status
                showStopStatus = true
            } catch {
                guard StellaAppLock.shared.unlocked else { return }
                stopStatus = error.localizedDescription
                showStopStatus = true
            }
        }
    }

    // MARK: Drawer

    @ViewBuilder private var drawerOverlay: some View {
        ZStack(alignment: .leading) {
            if showDrawer {
                Color.black.opacity(0.55).ignoresSafeArea()
                    .onTapGesture { showDrawer = false }
                    .transition(.opacity)
                drawer.frame(width: 280).transition(.move(edge: .leading))
                    // One-handed: swipe it back toward the edge to close.
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                        if value.translation.width < -60, abs(value.translation.width) > abs(value.translation.height) {
                            showDrawer = false
                        }
                    })
            }
        }
        .animation(.easeOut(duration: 0.2), value: showDrawer)
    }

    /// The expandable sidebar (folded: the compact navigation; unfolded: the rest of the menu).
    /// All four workspaces sit low, in the thumb's reach, above Stop and Lock.
    private var drawer: some View {
        let selected = NRWorkspaceNav.selected(mode: mode, saved: duo.workspace, showQuickhack: showQuickhack,
                                               twoColumn: isTwoColumn, phonePage: phonePage)
        return VStack(alignment: .leading, spacing: 0) {
            Text("NETRUNNER")
                .font(Theme.mono(13, weight: .semibold)).tracking(3)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 18)
            row("New chat", on: false) {
                setMode(.stella)
                post(.nrNewSession)
            }
            row("History", on: false) { post(.nrOpenHistory) }
            row("Settings", on: false) { showSettings = true }
            // Manual layout choice (Duo doc: manual selection and an accessible compact fallback).
            row("Layout: " + layoutOverride.title, on: false) {
                let all = NRLayoutOverride.allCases
                let next = all[((all.firstIndex(of: layoutOverride) ?? 0) + 1) % all.count]
                layoutOverrideRaw = next.rawValue
            }
            .accessibilityHint("Switches between automatic, compact, medium and expanded layout")
            #if DEBUG || NR_DIAGNOSTICS
            // DUO-DIAG: temporary development read-out.
            row("Layout diagnostics (dev)", on: showDiagnostics) { showDiagnostics.toggle() }
            #endif
            Spacer(minLength: 12)
            Text("WORKSPACES")
                .font(Theme.mono(11, weight: .semibold)).tracking(2)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 22).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(NRWorkspaceNav.items, id: \.self) { item in
                workspaceRow(item, on: item == selected)
            }
            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 12)
            row("Stop active work", on: false) { stopActiveWork() }
            row("Lock", on: false) { StellaAppLock.shared.lock() }
                .padding(.bottom, 12)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.bgElevated.ignoresSafeArea())
    }

    private func row(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            showDrawer = false
            action()
        } label: {
            Text(title)
                .font(.system(size: 17, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).frame(height: 46)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier("drawer." + title)
    }

    private func workspaceRow(_ item: NRWorkspace, on: Bool) -> some View {
        let off = item == .quickhack && !quickhackEnabled
        return Button {
            showDrawer = false
            perform(item)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: item.symbol)
                    .font(.system(size: 17, weight: on ? .semibold : .regular))
                    .frame(width: 24)
                Text(item.title)
                    .font(.system(size: 17, weight: on ? .semibold : .regular))
                Spacer(minLength: 0)
                if off {
                    Text("OFF").font(Theme.mono(10, weight: .semibold)).tracking(1)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .foregroundStyle(on ? Theme.textPrimary : (off ? Theme.textTertiary : Theme.textSecondary))
            .padding(.horizontal, 22).frame(height: 48)
            .background(on ? Theme.accentSubtle : .clear)
            .overlay(alignment: .leading) { Rectangle().fill(on ? Theme.accent : .clear).frame(width: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(off ? "Off" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(item.drawerID)
    }

    private func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }

    private func openSettingsDestination() {
        let destination = settingsDestination
        settingsDestination = nil
        if let destination, StellaAppLock.shared.unlocked { post(destination) }
    }
}

// Board: NRCyberdeckBoard.swift. Panes: NRTerminalPane.swift. Map: NRWebGraph.swift.

// MARK: - Stella's opening (Human Node, local evidence only)

struct StellaBriefingSummary {
    let previousUnlock: Date?
    let activity: [Date]
    let dataUnavailable: Bool

    var latestActivity: Date? { activity.max() }

    /// Something worth a line of its own: unreadable data, or activity newer than the last
    /// unlock (any saved activity when there is no previous unlock). The quiet case is left to
    /// the greeting ("Ready when you are.") on Stella's opening.
    var reportsNews: Bool {
        if dataUnavailable { return true }
        guard let previousUnlock else { return !activity.isEmpty }
        return activity.contains { $0 > previousUnlock }
    }

    var headline: String {
        if dataUnavailable { return "Some saved activity couldn’t be read." }
        guard let previousUnlock else {
            return activity.isEmpty ? "No saved activity yet." : "Recent activity on this iPhone."
        }
        return activity.contains { $0 > previousUnlock }
            ? "There’s new activity since your last unlock."
            : "No new activity since your last unlock."
    }
}

struct StellaBriefingView: View {
    private struct Refresh: Equatable {
        let phase: ScenePhase
        let revision: Int
    }

    let engine: AgentEngine
    var dismissBriefing: (() -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var latestDecision: StellaMemoryNote?
    @State private var latestRun: StellaPlan?
    @State private var availableRunDates: [UUID: Date] = [:]
    @State private var runsUnavailable = false
    @State private var refreshRevision = 0
    @State private var readingDecision: StellaMemoryNote?
    @State private var openRunAfterDismiss: UUID?
    @State private var loaded = false
    @State private var dataUnavailable = false

    private var previous: Date? { UserDefaults.standard.object(forKey: "netrunner.lock.previousUnlockAt") as? Date }
    private var compact: Bool { dismissBriefing != nil }
    private var lastConversation: ChatSessionSummary? {
        engine.sessionStore.sessionSummaries.max(by: { $0.updatedAt < $1.updatedAt })
    }
    private var summary: StellaBriefingSummary {
        StellaBriefingSummary(previousUnlock: previous,
                             activity: [lastConversation?.updatedAt, latestDecision?.created, latestRun?.updated].compactMap { $0 },
                             dataUnavailable: dataUnavailable)
    }

    private var sentence: String {
        guard loaded || dataUnavailable else { return "Checking saved activity…" }
        if let previous, !dataUnavailable, !summary.activity.contains(where: { $0 > previous }) {
            let since = Calendar.current.isDateInToday(previous)
                ? previous.formatted(.dateTime.hour().minute())
                : previous.formatted(date: .abbreviated, time: .shortened)
            return "No new chat, decision, or run updates since " + since + ". What should we focus on?"
        }
        return summary.headline
    }

    /// On the opening (not the compact re-entry line) the greeting carries the quiet case, so
    /// the briefing sentence appears only when it reports something.
    private var showsSentence: Bool { compact || ((loaded || dataUnavailable) && summary.reportsNews) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                NRGreetingCard()
                    .padding(.bottom, 6)
            }
            if showsSentence {
                HStack(alignment: .top, spacing: 8) {
                    Text(sentence)
                        .font(.body)
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let dismissBriefing {
                        Button(action: dismissBriefing) {
                            Image(systemName: "xmark")
                                .frame(width: 44, height: 44)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss briefing")
                    }
                }
            }
            featuredActivity
            if !compact { Spacer(minLength: 0) }
        }
        .padding(.horizontal, compact ? 0 : 28)
        .padding(.vertical, compact ? 6 : 28)
        .frame(maxWidth: 680, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: .nrSavedKnowledge)
            .merge(with: NotificationCenter.default.publisher(for: .nrObservationRunsChanged))
            .receive(on: RunLoop.main)) { _ in refreshRevision += 1 }
        .task(id: Refresh(phase: scenePhase, revision: refreshRevision)) {
            if scenePhase == .active { await load() }
        }
        .sheet(item: $readingDecision, onDismiss: {
            if let openRunAfterDismiss { openEvidence(openRunAfterDismiss) }
            openRunAfterDismiss = nil
        }) { decision in
            if let evidence = decision.evidence {
                NavigationStack {
                    List {
                        Section("Recorded " + decision.created.formatted(date: .abbreviated, time: .shortened)) {
                            Text(decision.text).textSelection(.enabled)
                        }
                        Section("Evidence at the time") {
                            Text("Run saved " + evidence.updated.formatted()).font(.caption)
                            ForEach(Array(evidence.checks.enumerated()), id: \.offset) { _, check in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(check.observation + " · " + check.state.title)
                                    if let result = check.verificationSummary {
                                        Text(result).font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text("Only the check status was saved.")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if runsUnavailable {
                                Text("The live observation store is unavailable.")
                            } else if let updated = availableRunDates[evidence.runID] {
                                Button(updated == evidence.updated ? "Open linked run" : "Open current run, updated since this decision") {
                                    openRunAfterDismiss = evidence.runID
                                    readingDecision = nil
                                }
                            } else {
                                Text("The original run is no longer saved on this iPhone.")
                            }
                        }
                    }
                    .navigationTitle(decision.title)
                    .toolbar { Button("Done") { readingDecision = nil } }
                }
            }
        }
    }

    @ViewBuilder private var featuredActivity: some View {
        let chat = engine.sessionStore.sessionSummaries
            .filter { $0.id != engine.sessionStore.currentSessionID }
            .max { $0.updatedAt < $1.updatedAt }
        let newest = [latestDecision?.created, latestRun?.updated, chat?.updatedAt].compactMap { $0 }.max()
        if let decision = latestDecision, decision.evidence != nil, decision.created == newest {
            activityButton(decision.title, detail: "Decision · " + decision.created.formatted(date: .abbreviated, time: .omitted)) {
                readingDecision = decision
            }
        } else if let run = latestRun, run.updated == newest {
            activityButton("Observation run", detail: run.updated.formatted(date: .abbreviated, time: .shortened)) {
                openEvidence(run.id)
            }
        } else if let chat {
            activityButton(chat.title, detail: "Resume conversation") {
                NotificationCenter.default.post(name: .nrOpenSession, object: nil, userInfo: ["id": chat.id])
            }
        }
    }

    private func activityButton(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            // Same card as the greeting items above it (NetRunnerGreeting.itemButton).
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openEvidence(_ id: UUID) {
        NotificationCenter.default.post(name: .nrOpenObservationRun, object: nil, userInfo: ["id": id])
    }

    private func load() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            var lostSource = false
            let notes: [StellaMemoryNote]
            let runs: [StellaPlan]
            do { notes = try await StellaKnowledgeStore.shared.notes() }
            catch { notes = []; lostSource = true }
            let runLoadFailed: Bool
            do { runs = try await StellaPlanStore.shared.list(); runLoadFailed = false }
            catch { runs = []; lostSource = true; runLoadFailed = true }
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            if let readingDecision, !notes.contains(where: { $0.id == readingDecision.id }) {
                self.readingDecision = nil
            }
            latestDecision = notes.filter { $0.evidence != nil }.max { $0.created < $1.created }
            latestRun = runs.filter { $0.records.contains(where: { $0.output != nil }) }.max { $0.updated < $1.updated }
            availableRunDates = Dictionary(runs.map { ($0.id, $0.updated) }, uniquingKeysWith: max)
            runsUnavailable = runLoadFailed
            dataUnavailable = lostSource
            loaded = true
        } catch is CancellationError {
            return
        } catch {
            latestRun = nil
            latestDecision = nil
            readingDecision = nil
            availableRunDates = [:]
            runsUnavailable = true
            loaded = false
            dataUnavailable = true
        }
    }
}

// MARK: - Settings (native list)

struct NRSettingsView: View {
    @Bindable var engine: AgentEngine
    let openDestination: (Notification.Name) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("netrunner.quickhack.enabled") private var quickhackEnabled = false
    @State private var authMessage = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Intelligence & Models") { NRIntelligenceSettings(engine: engine) }
                    NavigationLink("Memory & Knowledge") {
                        NRMemorySettings(engine: engine, openDestination: openDestination)
                    }
                    NavigationLink("Voice & Accessibility") { NRVoiceSettings(engine: engine) }
                } header: {
                    Text("Stella")
                }
                Section {
                    NavigationLink("Model & ARC Setup") { NetRunnerSetupView(engine: engine) }
                    NavigationLink("Accounts & Integrations") { SkillsManagerView(engine: engine, embedded: true) }
                    NavigationLink("Devices & Hardware") { NRDevicesSettings() }
                } header: {
                    Text("Connections")
                }
                Section {
                    NavigationLink("Privacy & Security") { NRPrivacySettings(close: { dismiss() }) }
                    NavigationLink("Operations Journal") {
                        // Same grouped list as the other Settings screens.
                        List { Section { NetRunnerOperationsSettings().padding(.vertical, 6) } }
                            .scrollContentBackground(.hidden).background(Theme.bg)
                            .navigationTitle("Operations Journal")
                    }
                    Toggle("Quickhack Mode", isOn: Binding(get: { quickhackEnabled }, set: setQuickhack))
                        .tint(Theme.accent)
                } header: {
                    Text("Security")
                } footer: {
                    Text(authMessage.isEmpty ? "Adds tools for networks and devices you own or are authorized to test. Off by default." : authMessage)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        #if DEBUG
        .task { await NRSnapshotTour.capturePresentedScreen("5-settings") }
        #endif
    }

    private func setQuickhack(_ on: Bool) {
        guard on else { quickhackEnabled = false; return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            authMessage = "Quickhack needs Face ID or a passcode on this iPhone."
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Enable Quickhack Mode") { ok, _ in
            Task { @MainActor in
                quickhackEnabled = ok
                authMessage = ok ? "Open Quickhack from the menu." : "Quickhack stays off. Authentication didn't succeed."
            }
        }
    }
}

private struct NRIntelligenceSettings: View {
    @Bindable var engine: AgentEngine
    var body: some View {
        List {
            Section("On this iPhone") {
                LabeledContent("Model", value: engine.catalog.selectedModel.displayName)
                LabeledContent("Status", value: engine.isModelLoaded ? "Loaded" : engine.modelCanLoad(engine.catalog.selectedModel.id) ? "Downloaded" : "Not downloaded")
                Toggle("Think before answering", isOn: $engine.config.enableThinking).tint(Theme.accent)
            }
            Section {
                NavigationLink("Models, downloads & providers") { ConfigurationsView(engine: engine) }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Intelligence & Models")
    }
}

private struct NRMemorySettings: View {
    let engine: AgentEngine
    let openDestination: (Notification.Name) -> Void
    var body: some View {
        List {
            Section {
                LabeledContent("Conversations", value: "\(engine.sessionStore.sessionSummaries.count)")
                Button("Open history") { openDestination(.nrOpenHistory) }
                Button("Plan drafts") { openDestination(.nrOpenGraphStudio) }
                NavigationLink("Decisions & evidence") {
                    ScrollView {
                        StellaKnowledgeSettings().padding()
                    }
                    .background(Theme.bg)
                    .navigationTitle("Decisions & Evidence")
                }
            } footer: { Text("Conversations and plans stay on this iPhone and are excluded from backups.") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Memory & Knowledge")
    }
}

private struct NRVoiceSettings: View {
    let engine: AgentEngine
    var body: some View {
        List {
            Section {
                LabeledContent("Offline speech", value: LiveModelDefinition.isAvailable ? "Installed" : "Not installed")
                NavigationLink("Download speech models") { ConfigurationsView(engine: engine) }
            } footer: { Text("Speech is transcribed on this iPhone. You review each transcript before it is sent. NetRunner has no keyboard input.") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Voice & Accessibility")
    }
}

private struct NRDevicesSettings: View {
    var body: some View {
        List {
            Section {
                LabeledContent("NFC", value: NRHardware.nfcAvailable ? "Available" : "Not available")
                LabeledContent("Bluetooth", value: "Asked on first use")
                LabeledContent("Local network", value: "Asked on first use")
                LabeledContent("Radio accessories", value: "None paired")
            } footer: { Text("Sub-GHz, infrared and 125 kHz RFID need an external accessory. The iPhone has no such radios.") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Devices & Hardware")
    }
}

private struct NRPrivacySettings: View {
    let close: () -> Void
    var body: some View {
        List {
            Section {
                LabeledContent("App lock", value: StellaAppLock.shared.method)
                Button("Lock now") { close(); StellaAppLock.shared.lock() }
            }
            Section {
                LabeledContent("Data leaving this iPhone", value: "Only to services you connect")
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Privacy & Security")
    }
}

// MARK: - Debug screenshot tour (evidence capture; DEBUG builds only)
#if DEBUG
enum NRSnapshotTour {
    /// Shown on the Board only during the debug tour when no plans are saved; never persisted.
    static let samplePlan: NetRunnerGoalGraph = {
        var g = NetRunnerGoalGraph.initial(title: "Tour sample (unsaved)")
        g.id = UUID(uuidString: "00000000-0000-4000-8000-00000000C0DE")!
        g.nodes[1].plan = "Build the feature"
        g.nodes[3].acceptance = "All tests pass on device"
        return g
    }()

    /// Simulator interaction tests (-NRDuoSeedPlans YES): two plans, never saved.
    static let seedPlans: [NetRunnerGoalGraph] = ["Duo seed Alpha", "Duo seed Beta"].enumerated().map { i, title in
        var g = NetRunnerGoalGraph.initial(title: title)
        g.id = UUID(uuidString: "00000000-0000-4000-8000-00000000D0E\(i)")!
        g.nodes[1].plan = "Step for \(title)"
        return g
    }

    @MainActor
    static func captureLockIfRequested() async {
        guard UserDefaults.standard.bool(forKey: "nrSnapshotTour") else { return }
        do {
            try await Task.sleep(for: .seconds(1))
            guard !StellaAppLock.shared.unlocked else { return }
            _ = capture("0-lock")
        } catch {
            return
        }
    }

    /// Launch with `-nrSnapshotTour YES`. After the owner unlocks with Face ID, captures
    /// each screen to Documents/nr-snapshots/*.png for `devicectl device copy from`.
    @MainActor
    static func runIfRequested(
        setMode: (NRMode) -> Void, setPage: (Int) -> Void, showBoard: () -> Void, openSettings: () -> Void
    ) async {
        guard UserDefaults.standard.bool(forKey: "nrSnapshotTour") else { return }
        func shot(_ name: String) async throws {
            // Retry briefly: right after unlock the window may not be key/foreground yet.
            for attempt in 1...6 {
                try await Task.sleep(for: .milliseconds(1500))
                let ok = StellaAppLock.shared.unlocked && capture(name)
                note("\(name) attempt \(attempt): \(ok ? "ok" : "failed") unlocked=\(StellaAppLock.shared.unlocked) state=\(UIApplication.shared.applicationState.rawValue)")
                if ok { return }
            }
            throw CancellationError()
        }
        note("tour task started unlocked=\(StellaAppLock.shared.unlocked)")
        do {
            // The root view now loads behind the lock terminal; wait for the owner's Face ID
            // unlock (up to 10 minutes) instead of giving up while still locked.
            var waited = 0
            while !StellaAppLock.shared.unlocked {
                guard waited < 600 else { return }
                try await Task.sleep(for: .seconds(1))
                waited += 1
            }
            note("unlocked after \(waited)s")
            try await shot("1-stella")
            setMode(.multi)
            setPage(1)
            try await shot("2-multi-columns")
            setPage(0)
            try await shot("3-multi-stella")
            setMode(.map)
            try await shot("4-map")
            showBoard()
            try await shot("4b-board")
            // Live run on the unsaved sample plan: pass the baseline, pass execution, fail evaluation.
            let runs = NetRunnerRunStore.shared
            runs.start(samplePlan)
            runs.verdict(samplePlan, passed: true)
            runs.verdict(samplePlan, passed: true)
            runs.verdict(samplePlan, passed: false)
            try await shot("4c-board-run")
            note("sample run: \(runs.run(for: samplePlan)?.state.status.rawValue ?? "none") \(runs.notice[samplePlan.id] ?? "")")
            runs.archive(samplePlan.id)
            setMode(.stella)
            try await Task.sleep(for: .milliseconds(800))
            guard StellaAppLock.shared.unlocked, UIApplication.shared.applicationState == .active else { return }
            openSettings()
        } catch {
            note("tour stopped: \(error)")
            return
        }
        note("tour finished")
    }

    /// Appends a line to Documents/nr-snapshots/tour.log so a failed tour can be diagnosed over USB.
    @MainActor
    static func note(_ line: String) {
        let dir = URL.documentsDirectory.appendingPathComponent("nr-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("tour.log")
        let text = ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }

    @MainActor
    static func capturePresentedScreen(_ name: String) async {
        guard UserDefaults.standard.bool(forKey: "nrSnapshotTour") else { return }
        do {
            try await Task.sleep(for: .seconds(1))
            guard StellaAppLock.shared.unlocked else { return }
            _ = capture(name)
        } catch {
            return
        }
    }

    @MainActor
    private static func capture(_ name: String) -> Bool {
        guard UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else {
            note("capture: no active scene/window (state=\(UIApplication.shared.applicationState.rawValue))")
            return false
        }
        let directory = URL.documentsDirectory.appendingPathComponent("nr-snapshots", isDirectory: true)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
#endif
