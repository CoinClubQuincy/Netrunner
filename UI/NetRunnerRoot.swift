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

enum NRMode: String, CaseIterable, Identifiable {
    case stella, multi, map
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stella: return "Stella"
        case .multi: return "Multi-Terminal"
        case .map: return "Cyberdeck"
        }
    }
}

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
        guard twoColumn && mode == .stella else { return mode }
        return duo.workspace == NRMode.map.rawValue ? .map : .multi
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
            // DUO-DIAG: turn counts for the read-out and the continuity UI test.
            .onChange(of: engine.messagesRevision) { _, _ in if showDiagnostics { NRDuoEngineProbe.shared.update(engine: engine) } }
            .onChange(of: engine.isProcessing) { _, _ in if showDiagnostics { NRDuoEngineProbe.shared.update(engine: engine) } }
            .onChange(of: showDiagnostics, initial: true) { _, on in if on { NRDuoEngineProbe.shared.update(engine: engine) } }

    }

    private var rootBody: some View {
        GeometryReader { geo in
            // The layout follows the window's logical width (never the device idiom: the
            // foldable reports itself as an iPhone folded and unfolded).
            // Compact / medium / expanded from the usable size inside the safe areas, the text
            // size and each panel's minimum usable size (NRAdaptiveLayout).
            let layout = NRAdaptiveLayout.mode(width: geo.size.width, height: geo.size.height, textScale: textScale,
                                               previous: duo.mode, override: layoutOverride)
            let wide = layout.twoColumn
            let stellaWidth = NRAdaptiveLayout.stellaWidth(total: geo.size.width, fraction: duo.stellaFraction,
                                                           textScale: textScale)
            VStack(spacing: 0) {
                if wide {
                    expandedBar(stellaWidth: stellaWidth)
                } else if mode != .stella {
                    workBar(wide: false)
                }
                GeometryReader { workspaceArea in
                    content(width: workspaceArea.size.width, height: workspaceArea.size.height, wide: wide,
                            stellaWidth: stellaWidth, total: geo.size.width)
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .onChange(of: layout, initial: true) { _, new in duo.noteMode(new) }
            // DUO-DIAG: temporary development read-out of the real window geometry.
            .overlay(alignment: .top) {
                if showDiagnostics {
                    let barHeight: CGFloat = wide || mode != .stella ? 48 : 0
                    NRDuoDiagnosticsPanel(
                        metrics: NRDuoMetrics(
                            content: geo.size, insets: geo.safeAreaInsets, mode: layout, override: layoutOverride,
                            stellaWidth: wide ? stellaWidth : geo.size.width,
                            workspace: CGSize(width: wide ? geo.size.width - stellaWidth - 1 : geo.size.width,
                                              height: geo.size.height - barHeight),
                            terminalsShown: terminalsShown(wide: wide, height: geo.size.height - barHeight),
                            terminalsWanted: duo.arrangement.count),
                        switchCount: duo.switchCount)
                        .padding(.top, 56)
                }
            }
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
                    Picker("Project", selection: $duo.directoryProjectID) {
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

    /// One persistent bar over both columns: Stella's title above Stella, the workspaces as
    /// always-visible tabs above the workspace.
    private func expandedBar(stellaWidth: CGFloat) -> some View {
        let current = workspaceMode(expanded: true)
        return HStack(spacing: 0) {
            HStack(spacing: 2) {
                iconButton("line.3.horizontal", "Open navigation") { showDrawer = true }
                Text("Stella")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
            }
            .frame(width: stellaWidth, alignment: .leading)
            Rectangle().fill(Theme.border).frame(width: 1)
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    workspaceTab(NRMode.multi.title, symbol: "rectangle.split.1x2",
                                 selected: !showQuickhack && current == .multi) { selectWorkspace(.multi) }
                    workspaceTab(NRMode.map.title, symbol: "point.3.connected.trianglepath.dotted",
                                 selected: !showQuickhack && current == .map) { selectWorkspace(.map) }
                    if quickhackEnabled {
                        workspaceTab("Quickhacks", symbol: "hexagon", selected: showQuickhack) { showQuickhack = true }
                    }
                    workspaceTab("Settings", symbol: "gearshape", selected: false) { showSettings = true }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.hidden)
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

    private func workspaceTab(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selected ? Theme.accent : .clear).frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("nav.tab." + title)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Drag to give Stella or the workspace more room; double tap restores the default split.
    private func stellaDivider(width: CGFloat, total: CGFloat) -> some View {
        NRColumnDivider(label: "Resize Stella and the workspace", onDrag: { dx in
            let start = stellaDragStart ?? width
            if stellaDragStart == nil { stellaDragStart = width }
            duo.stellaFraction = NRAdaptiveLayout.stellaFraction(total: total, width: start + dx)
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
        let split = duo.mode == .expanded && cyberdeckView == .board && width >= NRAdaptiveLayout.cyberdeckSplitMinWidth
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
                        board(columnWidth: NRAdaptiveLayout.boardColumnWidth(available: boardWidth - 28, count: boardGraphs.count))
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
                                            : NRAdaptiveLayout.boardColumnMinWidth)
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

    private func board(columnWidth: CGFloat) -> some View {
        NRPlanBoard(graphs: boardGraphs, selection: $duo.boardPlanID, columnWidth: columnWidth,
                    editPlans: openPlanStudio,
                    openNode: openBoardNode)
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
                           selection: Binding(get: { directoryProjectID },
                                              set: { id in directoryProjectID = id; if let id { boardPlanID = id } }),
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
        let sources = focused.map { [$0] } ?? all
        let context = mapContext()
        let environment = context.0
        let connections = context.1
        let choices = pinChoices(for: current)
        if wide && current == .multi {
            // Expanded Multi-Terminal: 2-4 terminals stacked top to bottom, each independent,
            // with drag dividers. A focused terminal takes the whole height (fullscreen).
            let shown = Array(sources.prefix(focused == nil ? duo.arrangement.visibleCount(height: height) : 1))
            let byID = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            NRTerminalStack(ids: shown.map(\.id), height: height, layout: duo) { slot, id in
                if let s = byID[id] {
                    column(s, mode: current, environment: environment, connections: connections,
                           slot: focused == nil ? slot : nil, choices: choices)
                }
            }
        } else if wide || sources.count == 1 {
            HStack(spacing: 0) {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                    column(s, mode: current, environment: environment, connections: connections).frame(maxWidth: .infinity)
                }
            }
        } else {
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
                   withAnimation(.easeOut(duration: 0.2)) { expanded = expanded == s.id ? nil : s.id }
               },
               sessionChoices: slot == nil ? [] : choices,
               pinnedHere: slot.map { duo.arrangement.pin(slot: $0) == s.id } ?? false,
               choose: { id in
                   guard let slot else { return }
                   duo.arrangement.setPin(id, slot: slot)
                   duo.save()
               })
    }

    private func openPlan(_ id: UUID) {
        guard workspace.graphs.contains(where: { $0.id == id }) else { return }
        setMode(.map)
        expanded = id.uuidString
        boardPlanID = id
        directoryProjectID = id
    }

    private func openBoardNode(planID: UUID, nodeID: UUID) {
        guard workspace.graphs.contains(where: { graph in
            graph.id == planID && graph.nodes.contains { $0.id == nodeID }
        }) else { return }
        openPlan(planID)
        mapNodeID = nodeID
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
            }
        }
        .animation(.easeOut(duration: 0.2), value: showDrawer)
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("NETRUNNER")
                .font(Theme.mono(13, weight: .semibold)).tracking(3)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 18)
            row("Stella", on: mode == .stella) { setMode(.stella) }
            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 12)
            row("New chat", on: false) {
                setMode(.stella)
                post(.nrNewSession)
            }
            row("History", on: false) { post(.nrOpenHistory) }
            row("Settings", on: false) { showSettings = true }
            if quickhackEnabled { row("Quickhacks", on: false) { showQuickhack = true } }
            // Manual layout choice (Duo doc: manual selection and an accessible compact fallback).
            row("Layout: " + layoutOverride.title, on: false) {
                let all = NRLayoutOverride.allCases
                let next = all[((all.firstIndex(of: layoutOverride) ?? 0) + 1) % all.count]
                layoutOverrideRaw = next.rawValue
            }
            .accessibilityHint("Switches between automatic, compact, medium and expanded layout")
            // DUO-DIAG: temporary development read-out.
            row("Layout diagnostics (dev)", on: showDiagnostics) { showDiagnostics.toggle() }
            Spacer()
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

    private func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }

    private func openSettingsDestination() {
        let destination = settingsDestination
        settingsDestination = nil
        if let destination, StellaAppLock.shared.unlocked { post(destination) }
    }
}

// MARK: - Plan board

private struct NRPlanBoard: View {
    let graphs: [NetRunnerGoalGraph]
    @Binding var selection: UUID?
    /// 260 pt on the phone; wider columns share the expanded workspace (NRAdaptiveLayout).
    var columnWidth: CGFloat = NRAdaptiveLayout.boardColumnMinWidth
    let editPlans: (UUID?) -> Void
    let openNode: (UUID, UUID) -> Void
    @ObservedObject private var runs = NetRunnerRunStore.shared
    @State private var grantPlan: NetRunnerGoalGraph?
    @State private var voiceEdit: NRCardVoiceEdit?

    var body: some View {
        content
            .sheet(item: $grantPlan) { graph in NRBuildGrantSheet(graph: graph) }
            .sheet(item: $voiceEdit) { edit in
                if let graph = graphs.first(where: { $0.id == edit.planID }) {
                    NRCardVoiceSheet(edit: edit, graph: graph,
                                     endLocked: runActive(graph),
                                     cardBusy: edit.nodeID != nil && cardInProgress(graph, edit.nodeID!)) { text, confirmedEnd in
                        applyVoiceEdit(edit, text: text, confirmedEnd: confirmedEnd)
                    }
                } else {
                    Text("This plan is no longer saved.").padding()
                }
            }
    }

    /// A run of this plan is in progress (manual or automatic): the protected end condition
    /// cannot change until it stops or finishes.
    private func runActive(_ graph: NetRunnerGoalGraph) -> Bool {
        if runs.autoRunning.contains(graph.id) { return true }
        guard let status = runs.run(for: graph)?.state.status else { return false }
        return status == .running || status == .reconcileRequired
    }

    /// The card awaiting a result in an active run; its instruction stays as sent.
    private func cardInProgress(_ graph: NetRunnerGoalGraph, _ nodeID: UUID) -> Bool {
        runActive(graph) && (runs.run(for: graph)?.state.pendingAttempt == nodeID || runs.dispatching.contains(nodeID))
    }

    /// Saves a reviewed spoken edit to the same plan store the Board reads. Returns a refusal
    /// to show in the sheet, or nil once saved.
    private func applyVoiceEdit(_ edit: NRCardVoiceEdit, text: String, confirmedEnd: Bool) -> String? {
        guard let graph = graphs.first(where: { $0.id == edit.planID }) else { return "This plan is no longer saved." }
        if let nodeID = edit.nodeID {
            guard let node = graph.nodes.first(where: { $0.id == nodeID }) else { return "That card is no longer in this plan." }
            if node.kind == .end, runActive(graph) {
                return "A run of this plan is active. Stop it or let it finish before changing the protected end condition."
            }
            if cardInProgress(graph, nodeID) { return "This card is in progress. Record its result first." }
        }
        do {
            try NRBoardPlanStore.update(planID: edit.planID) { stored in
                if let nodeID = edit.nodeID {
                    return try stored.revisingNode(nodeID, instruction: text, confirmProtectedEnd: confirmedEnd)
                }
                return try stored.addingStep(text)
            }
            return nil
        } catch let refusal as NetRunnerGoalGraph.EditRefusal {
            return refusal.localizedDescription
        } catch {
            return "Not saved: the plan store could not be read or written while unlocked."
        }
    }

    @ViewBuilder
    private var content: some View {
        if graphs.isEmpty {
            ContentUnavailableView {
                Label("No saved plans", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("Save a plan to see its nodes on the map and board.")
            } actions: {
                Button("Open Plan Studio") { editPlans(nil) }
                    .tint(Theme.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // One column per project; every card is a real node of that project's plan.
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(graphs) { graph in
                            projectColumn(graph).id(graph.id)
                        }
                    }
                    .padding(14)
                }
                .defaultScrollAnchor(.leading)
                .onAppear { if let selection { proxy.scrollTo(selection, anchor: .leading) } }
                // The Board can already be on screen (or kept alive) when Stella or the
                // greeting opens a plan; bring that column into view then too (12-02 J6).
                .onChange(of: selection) { _, new in
                    guard let new else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(new, anchor: .leading) }
                }
            }
        }
    }

    /// Start first, then plans along their links (subplans under their parent), end last.
    static func planOrder(_ g: NetRunnerGoalGraph) -> [(node: NetRunnerGraphNode, depth: Int)] {
        let byID = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var topLevel: [UUID] = []
        var queue = g.nodes.filter { $0.kind == .start }.map(\.id)
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard seen.insert(id).inserted else { continue }
            if let n = byID[id], n.kind == .middle, n.parent == nil { topLevel.append(id) }
            queue += g.edges.filter { $0.from == id && ($0.condition == .advance || $0.condition == .success || $0.condition == .dependency) }.map(\.to)
        }
        topLevel += g.nodes.filter { $0.kind == .middle && $0.parent == nil && !topLevel.contains($0.id) }.map(\.id)
        var out: [(NetRunnerGraphNode, Int)] = g.nodes.filter { $0.kind == .start }.map { ($0, 0) }
        func addChildren(_ parent: UUID, _ depth: Int) {
            for child in g.nodes where child.parent == parent {
                out.append((child, depth)); addChildren(child.id, depth + 1)
            }
        }
        for id in topLevel { if let n = byID[id] { out.append((n, 0)); addChildren(id, 1) } }
        out += g.nodes.filter { $0.kind == .end }.map { ($0, 0) }
        return out
    }

    private func projectColumn(_ graph: NetRunnerGoalGraph) -> some View {
        let _ = runs.revision
        let run = runs.run(for: graph)
        let cards = run?.cards ?? [:]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(graph.title).font(.headline).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer()
                Button("Edit") { editPlans(graph.id) }.font(.footnote).tint(Theme.accent)
            }
            .accessibilityAddTraits(.isHeader)
            runControls(graph, run: run)
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Self.planOrder(graph), id: \.node.id) { item in
                        card(item.node, depth: item.depth, state: run == nil ? nil : (cards[item.node.id] ?? NetRunnerCardState()),
                             planID: graph.id)
                        Divider().overlay(Theme.border)
                    }
                    // "Add as many middle plans as necessary": a spoken step goes in before the evaluation.
                    Button { voiceEdit = NRCardVoiceEdit(planID: graph.id, nodeID: nil) } label: {
                        Label("Add step", systemImage: "plus.circle")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .disabled(graph.nodes.count >= 32)
                    .accessibilityIdentifier("board.addStep")
                    .accessibilityLabel("Add a step to \(graph.title) by voice")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board.column." + graph.title)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: columnWidth)
        .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selection == graph.id ? Theme.accent.opacity(0.6) : .clear))
    }

    @ViewBuilder
    private func runControls(_ graph: NetRunnerGoalGraph, run: NetRunnerGraphRun?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let run {
                let st = run.state
                Text(st.status.title + " · steps \(st.totalVisits)/\(run.budget.maxVisits) · loops \(st.loops)/\(run.budget.maxLoops)")
                    .font(Theme.mono(11))
                    .foregroundStyle(st.status == .accepted ? Theme.accentGreen
                                     : (st.status == .running || st.status == .reconcileRequired) ? Theme.cyan : Theme.warning)
                if let pending = st.pendingAttempt, runs.macAvailable,
                   let node = run.graph.nodes.first(where: { $0.id == pending }), node.role != .owner {
                    if runs.dispatching.contains(pending) {
                        Label("Claude Code working…", systemImage: "terminal").font(.footnote).foregroundStyle(Theme.cyan)
                    } else if st.pendingDispatched {
                        Text("Sent earlier; no result came back. Check the Mac session, then choose Passed or Failed, or Resend.")
                            .font(.footnote).foregroundStyle(Theme.warning)
                        Button { Task { await runs.dispatchToClaude(graph, resendUnknown: true) } } label: {
                            Label("Resend to Claude Code", systemImage: "arrow.clockwise")
                        }
                        .font(.footnote).tint(Theme.warning)
                        .accessibilityHint("First recovers a result the phone already has; sends again only if none is found. Use it only if the Mac session shows the earlier request did not run")
                    } else {
                        Button { Task { await runs.dispatchToClaude(graph) } } label: {
                            Label("Send to Claude Code", systemImage: "terminal")
                        }
                        .font(.footnote).tint(Theme.cyan)
                        .accessibilityHint("Sends this card's plan to Claude Code on your Mac; its explicit PASS or FAIL records the result")
                    }
                }
                HStack(spacing: 8) {
                    if let pending = st.pendingAttempt, !runs.dispatching.contains(pending) {
                        Button("Failed") { runs.verdict(graph, passed: false) }
                            .tint(Theme.warning)
                            .accessibilityHint("Records that the current card did not meet its plan and follows the failure link")
                        Button("Passed") { runs.verdict(graph, passed: true) }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                            .accessibilityHint("Records that the current card met its plan and moves on")
                    } else if st.status == .running {
                        Button("Next step") { runs.next(graph) }
                    } else {
                        Button("New run") { runs.start(graph) }
                    }
                }
                .font(.footnote)
            } else {
                Button("Start run") { runs.start(graph) }
                    .buttonStyle(.borderedProminent).tint(Theme.accent).font(.footnote)
                    .disabled((try? graph.validate()) == nil)
                    .accessibilityHint("Walks the plan card by card; each step waits for your verdict")
            }
            if runs.macAvailable {
                if let grant = runs.activeGrant(for: graph) {
                    HStack(spacing: 6) {
                        Text("BUILD GRANT · \(URL(fileURLWithPath: grant.workspace).lastPathComponent) · until \(grant.expiresAt.formatted(date: .omitted, time: .shortened))")
                            .font(Theme.mono(10)).foregroundStyle(Theme.cyan).lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Revoke", role: .destructive) { runs.revokeGrant(graph) }.font(.caption)
                    }
                    if runs.macAvailable {
                        if runs.autoRunning.contains(graph.id) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.mini).tint(Theme.cyan)
                                Text("Running on its own…").font(.footnote).foregroundStyle(Theme.cyan)
                                Spacer(minLength: 4)
                                Button("Stop") { runs.stopAutomatic(graph) }.font(.footnote).tint(Theme.warning)
                                    .accessibilityHint("Stops after the card in progress; the run can be resumed")
                            }
                        } else {
                            Button { Task { await runs.runAutomatically(graph) } } label: {
                                Label("Run automatically", systemImage: "play.circle")
                            }
                            .font(.footnote).buttonStyle(.borderedProminent).tint(Theme.cyan)
                            .accessibilityHint("Sends each card to Claude Code under this build permission until the end conditions pass or you are needed")
                        }
                    }
                } else {
                    Button("Allow build…") { grantPlan = graph }
                        .font(.caption).tint(Theme.cyan)
                        .accessibilityHint("Lets this plan's cards edit code and run chosen commands in one workspace on your Mac")
                }
            }
            if let notice = runs.notice[graph.id] {
                Text(notice).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
    }

    static func cardLabel(_ label: String, node: NetRunnerGraphNode, state: NetRunnerCardState?) -> String {
        var text = label + " · " + node.role.rawValue.uppercased()
        if let state, state.status != .waiting { text += " · " + state.status.title.uppercased() }
        if let visits = state?.visits, visits > 1 { text += " ×\(visits)" }
        return text
    }

    private func card(_ node: NetRunnerGraphNode, depth: Int, state: NetRunnerCardState?, planID: UUID) -> some View {
        let label = node.kind == .start ? "START" : node.kind == .end ? "END · PROTECTED" : depth > 0 ? "SUBPLAN" : "PLAN"
        let tint: Color = switch state?.status {
        case .running: Theme.cyan
        case .passed, .accepted: Theme.accentGreen
        case .failed, .blocked: Theme.warning
        default: Theme.textTertiary
        }
        return HStack(alignment: .top, spacing: 0) {
            Button { openNode(planID, node.id) } label: {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.cardLabel(label, node: node, state: state))
                            .font(Theme.mono(10)).foregroundStyle(tint).lineLimit(1)
                        Text(node.title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        if let evidence = state?.evidence, !evidence.isEmpty {
                            Text(evidence).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                        } else if let line = Self.instructionLine(node) {
                            Text(line).font(.caption).foregroundStyle(Theme.textTertiary).lineLimit(2)
                        }
                    }
                }
                .padding(.leading, CGFloat(depth) * 14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this card on the map")
            // Every card has its own microphone (C7): speak, review, then save.
            Button { voiceEdit = NRCardVoiceEdit(planID: planID, nodeID: node.id) } label: {
                Image(systemName: "mic")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("card.mic")
            .accessibilityLabel("Edit \(node.title) by voice")
            .accessibilityHint(node.kind == .end ? "Protected: changing the end condition asks for confirmation"
                                                 : "Speak a new instruction for this card, review it, then save")
        }
    }

    /// The instruction a card carries, under its title (omitted when it only repeats the title).
    static func instructionLine(_ node: NetRunnerGraphNode) -> String? {
        let text = NetRunnerGoalGraph.instruction(of: node).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        switch node.kind {
        case .end: return "Done when: " + text
        case .start: return text
        case .middle:
            if node.role == .evaluator { return "Check: " + text }
            return text == node.title ? nil : text
        }
    }
}

/// Which card a spoken edit targets; nodeID nil means "add a step".
private struct NRCardVoiceEdit: Identifiable {
    let id = UUID()
    let planID: UUID
    let nodeID: UUID?
}

/// Reads and writes the one plan store (graphs.json) the Board, Map and Stella share. Applies
/// the edit to the saved copy, validates, saves, then tells every screen to reload.
@MainActor
private enum NRBoardPlanStore {
    static func update(planID: UUID, _ edit: (NetRunnerGoalGraph) throws -> NetRunnerGoalGraph) throws {
        let ticket = try StellaAppLock.sessionTicket()
        let url = try NRWorkspaceModel.storeURL()
        let data = try Data(contentsOf: url)
        guard data.count <= 8 * 1024 * 1024 else { throw NetRunnerGoalGraph.Invalid.graph }
        var stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
        guard let i = stored.firstIndex(where: { $0.id == planID }) else { throw NetRunnerGoalGraph.EditRefusal.unknownCard }
        let revised = try edit(stored[i])
        guard revised.id == planID else { throw NetRunnerGoalGraph.EditRefusal.invalid }
        do { try revised.validate() } catch { throw NetRunnerGoalGraph.EditRefusal.invalid }
        stored[i] = revised
        try StellaAppLock.validateTicket(ticket)
        try JSONEncoder().encode(stored).write(to: url, options: [.atomic, .completeFileProtection])
        NotificationCenter.default.post(name: .nrSavedGraphs, object: nil)
    }
}

/// One card's instruction and a spoken field: speak (or paste), review the transcript, Save.
/// No keyboard. The protected end condition needs an explicit confirmation and is locked
/// while a run of its plan is active.
private struct NRCardVoiceSheet: View {
    let edit: NRCardVoiceEdit
    let graph: NetRunnerGoalGraph
    let endLocked: Bool
    let cardBusy: Bool
    let save: (String, Bool) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var refusal: String?
    @State private var confirmEnd = false

    init(edit: NRCardVoiceEdit, graph: NetRunnerGoalGraph, endLocked: Bool, cardBusy: Bool,
         save: @escaping (String, Bool) -> String?) {
        self.edit = edit
        self.graph = graph
        self.endLocked = endLocked
        self.cardBusy = cardBusy
        self.save = save
    }

    private var node: NetRunnerGraphNode? { edit.nodeID.flatMap { id in graph.nodes.first { $0.id == id } } }
    private var isEnd: Bool { node?.kind == .end }
    private var locked: Bool { (isEnd && endLocked) || cardBusy }
    private var current: String { node.map(NetRunnerGoalGraph.instruction(of:)) ?? "" }
    private var heading: String {
        guard let node else { return "Add step" }
        switch node.kind {
        case .start: return "Starting conditions"
        case .end: return "End condition · protected"
        case .middle: return node.role == .evaluator ? "Independent evaluation" : node.title
        }
    }
    private var canSave: Bool {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !locked && !t.isEmpty && t != current
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if node == nil {
                        Text("A new step goes in before the independent evaluation.")
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                    } else {
                        Text(current.isEmpty ? "No instruction yet." : current)
                            .foregroundStyle(current.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("card.current")
                    }
                } header: { Text(graph.title) } footer: {
                    if node?.role == .evaluator {
                        Text("This card stays the independent evaluator; only how it checks the work changes.")
                    }
                }
                Section {
                    NRSpokenField(node == nil ? "New step" : "New instruction", text: $draft, multiline: true, pasteIcon: false)
                        .disabled(locked)
                    PasteButton(payloadType: String.self) { values in
                        guard let value = values.first else { return }
                        Task { @MainActor in draft = String(value.prefix(8000)) }
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(locked)
                    .accessibilityLabel("Paste instruction")
                } header: { Text("Speak, then review") } footer: {
                    if isEnd {
                        Text(endLocked ? "A run of this plan is active. The protected end condition can't change until it stops or finishes."
                                       : "This is the plan's protected end condition. Saving asks you to confirm, and any build permission for this plan stops applying.")
                            .foregroundStyle(Theme.warning)
                    } else if cardBusy {
                        Text("This card is in progress. Record its result first.").foregroundStyle(Theme.warning)
                    }
                }
                if let refusal {
                    Section { Text(refusal).font(.footnote).foregroundStyle(Theme.warning) }
                }
            }
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if isEnd { confirmEnd = true } else { commit(confirmedEnd: false) }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("card.save")
                }
            }
            .alert("This changes the protected end condition", isPresented: $confirmEnd) {
                Button("Change end condition", role: .destructive) { commit(confirmedEnd: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The plan is done only when:\n\(draft.trimmingCharacters(in: .whitespacesAndNewlines))\n\nWas:\n\(current)")
            }
        }
    }

    private func commit(confirmedEnd: Bool) {
        if let message = save(draft, confirmedEnd) { refusal = message } else { dismiss() }
    }
}

/// Scope for a standing Build grant: one Mac workspace and exact commands. Deploy, push and
/// ARC are never offered. Paste or dictate the path; no keyboard composer for Stella herself.
private struct NRBuildGrantSheet: View {
    let graph: NetRunnerGoalGraph
    @Environment(\.dismiss) private var dismiss
    @State private var workspace = ""
    @State private var chosen: Set<String> = ["swift test", "swift build"]
    private let commands = ["swift test", "swift build", "xcodebuild", "npm test", "pnpm test", "make"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Plan") { Text(graph.title) }
                Section {
                    NRSpokenField("/Users/you/code/project", text: $workspace, exact: true)
                } header: { Text("Workspace on your Mac") } footer: {
                    Text("Must also be listed as build:/path in the Mac gateway's Claude Code settings. The gateway refuses anything else.")
                }
                Section("Commands Claude may run") {
                    ForEach(commands, id: \.self) { c in
                        Toggle(c, isOn: Binding(get: { chosen.contains(c) }, set: { on in if on { chosen.insert(c) } else { chosen.remove(c) } }))
                            .font(Theme.mono(13))
                    }
                }
                Section { Text("Valid 8 hours, for this plan and its current end condition. Never deploy, publish, push or ARC.").font(.footnote) }
            }
            .navigationTitle("Allow build")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Review") {
                        Task {
                            if await NetRunnerRunStore.shared.grantBuild(graph, workspace: workspace, operations: commands.filter(chosen.contains)) { dismiss() }
                        }
                    }
                    .disabled(!workspace.hasPrefix("/") || chosen.isEmpty)
                }
            }
        }
    }
}

// MARK: - Column (terminal or map)

struct NRPane: View {
    let source: NRPaneSource
    let engine: AgentEngine
    let environment: NRWebModel
    let connections: NRMapConnections
    let openPlan: (UUID) -> Void
    var initialMapSelection: String?
    var onInitialMapSelection: (() -> Void)?
    var page: String = ""
    @Binding var showsMap: Bool
    var isExpanded: Bool = false
    var toggleExpand: () -> Void = {}
    /// Multi-Terminal: sessions this terminal can be switched to (empty = no chooser).
    var sessionChoices: [NRPaneSource] = []
    /// This terminal is pinned to its session (otherwise it follows the automatic order).
    var pinnedHere = false
    /// Pins this terminal to a session id, or unpins it (nil).
    var choose: (String?) -> Void = { _ in }
    @StateObject private var probe = LockTerminalProbe()
    @ObservedObject private var speech = NRSpeech.shared
    /// This terminal's own voice channel (NRSpeech field id).
    @State private var voiceField = UUID()
    @ObservedObject private var runs = NetRunnerRunStore.shared
    @ObservedObject private var agents = NetRunnerAgentSessionStore.shared

    // MARK: Agent panes (C2): plan, role, live status, current card, per-pane Stop

    /// The session as the store has it now (the pane source is a snapshot).
    private var liveAgent: NetRunnerAgentSession? {
        guard case .agent(let a) = source else { return nil }
        return agents.sessions.first { $0.id == a.id } ?? a
    }

    /// The Cyberdeck run this session works for, read from its durable run log.
    private var agentRun: NetRunnerGraphRun? {
        guard let id = liveAgent?.projectID else { return nil }
        let _ = runs.revision
        return runs.run(forPlanID: id)
    }

    private var headerTitle: String {
        if let a = liveAgent, a.projectID != nil { return agentRun?.graph.title ?? a.planTitleFallback }
        return source.title
    }

    private var headerSubtitle: String {
        if let a = liveAgent, let role = a.roleLabel { return "\(role) · Claude Code · \(a.macName)" }
        return source.agent
    }

    private func agentStatus(_ a: NetRunnerAgentSession, run: NetRunnerGraphRun?) -> NetRunnerAgentPaneStatus {
        var awaiting = false
        if let run, let role = a.runRole, let pending = run.state.pendingAttempt,
           let node = run.graph.nodes.first(where: { $0.id == pending }), node.role != .owner,
           !runs.dispatching.contains(pending), !runs.autoRunning.contains(run.graph.id) {
            let cardRole: NetRunnerAgentSession.RunRole = (node.role == .evaluator || node.kind == .end) ? .evaluator : .executor
            awaiting = cardRole == role
        }
        return .of(hasTurns: !a.turns.isEmpty, lastAgentText: a.turns.last(where: { $0.role == .agent })?.text,
                   isRunning: agents.running.contains(a.id), awaitingOwner: awaiting)
    }

    private func cardLine(_ run: NetRunnerGraphRun) -> String {
        let st = run.state
        var parts: [String] = []
        if let id = st.pendingAttempt ?? st.current, let node = run.graph.nodes.first(where: { $0.id == id }) {
            parts.append("Card: \(node.title)")
            if let v = st.visits[node.id], v > 1 { parts.append("attempt \(v)") }
        }
        parts.append("loops \(st.loops)/\(run.budget.maxLoops)")
        if st.status != .running { parts.append(st.status.title) }
        return parts.joined(separator: " · ")
    }

    private func agentStrip(_ a: NetRunnerAgentSession) -> some View {
        let run = agentRun
        let status = agentStatus(a, run: run)
        let color: Color = switch status {
        case .running: Theme.cyan
        case .failed, .waitingForApproval: Theme.warning
        default: Theme.textTertiary
        }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(status.label).font(Theme.mono(11)).foregroundStyle(color).lineLimit(1)
                if let run {
                    Text(cardLine(run)).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if status == .running {
                // Stops this session's request only; other panes and plans keep running.
                Button("Stop") { agents.stop(a.id) }
                    .font(.footnote).tint(Theme.warning)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Stop \(a.roleLabel ?? "this") session")
                    .accessibilityHint("Stops only this session; other sessions keep running")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var hasObservedActivity: Bool {
        switch source {
        case .session(let session):
            return session.id == engine.sessionStore.currentSessionID && engine.isProcessing
        case .agent(let a):
            return agents.running.contains(a.id)
        case .observation(let run):
            return run.records.contains { $0.state == .running }
        default:
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: toggleExpand) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasObservedActivity ? Theme.textPrimary : Theme.textTertiary)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(headerTitle)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary).lineLimit(1)
                            Text(headerSubtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(headerTitle), \(headerSubtitle), \(isExpanded ? "collapse" : "expand")")
                .accessibilityValue(hasObservedActivity ? "Running" : "")
                if !page.isEmpty {
                    Text(page).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                }
                if hasObservedActivity, liveAgent == nil {
                    // Per-terminal Stop (agent terminals keep theirs in the status strip).
                    Button("Stop", action: stopThisTerminal)
                        .font(.footnote).tint(Theme.warning)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Stop \(headerTitle)")
                        .accessibilityHint("Stops only this terminal's work")
                        .accessibilityIdentifier("terminal.stop")
                }
                if speech.available && voiceTarget {
                    let listening = speech.activeField == voiceField
                    Button {
                        speech.toggle(field: voiceField) { spoken in routeVoice(spoken) }
                    } label: {
                        Image(systemName: listening ? "stop.fill" : "mic")
                            .font(.system(size: 13))
                            .foregroundStyle(listening ? Theme.accent : Theme.textTertiary)
                            .frame(width: 36, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(speech.busy || (speech.activeField != nil && !listening))
                    .accessibilityLabel(listening ? "Stop speaking to \(headerTitle)" : "Speak to \(headerTitle)")
                    .accessibilityHint("Your words go to Stella's review box addressed to this terminal; nothing is sent until you send it")
                    .accessibilityIdentifier("terminal.voice")
                }
                if !sessionChoices.isEmpty {
                    Menu {
                        ForEach(sessionChoices) { choice in
                            Button { choose(choice.id) } label: {
                                Label(choice.title + " · " + choice.agent,
                                      systemImage: choice.id == source.id ? "checkmark" : "")
                            }
                        }
                        if pinnedHere {
                            Divider()
                            Button("Follow automatic order") { choose(nil) }
                        }
                    } label: {
                        Image(systemName: pinnedHere ? "pin.fill" : "list.bullet")
                            .font(.system(size: 13))
                            .foregroundStyle(pinnedHere ? Theme.textPrimary : Theme.textTertiary)
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel(pinnedHere ? "Change pinned session" : "Choose session for this terminal")
                    .accessibilityIdentifier("terminal.choose")
                }
                Button(action: toggleExpand) {
                    Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13))
                        .foregroundStyle(isExpanded ? Theme.textPrimary : Theme.textTertiary)
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Restore terminals" : "Full screen")
                .accessibilityIdentifier(isExpanded ? "terminal.restore" : "terminal.fullscreen")
                Button { showsMap.toggle() } label: {
                    Image(systemName: showsMap ? "terminal" : "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 14))
                        .foregroundStyle(showsMap ? Theme.textPrimary : Theme.textTertiary)
                        .frame(width: 40, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsMap ? "Show terminal" : "Show map")
            }
            .padding(.leading, 14).padding(.trailing, 4)
            .frame(height: 54)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            if let a = liveAgent { agentStrip(a) }
            if showsMap {
                mapBody
            } else if case .session(let session) = source {
                NRSessionTranscript(session: session, engine: engine)
            } else if case .agent(let a) = source {
                NRAgentSessionTranscript(sessionID: a.id)
            } else if case .arc = source {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        NetRunnerArcJobsView()
                        NetRunnerArcEventView()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            } else {
                terminal
            }
        }
        .background(Theme.bg)
        .task { if case .device = source { probe.start() } }
        .onDisappear { probe.stop() }
    }

    /// Terminals that hold real work can be spoken to (not the device status or an empty slot).
    private var voiceTarget: Bool {
        switch source {
        case .agent, .session, .graph, .observation, .arc: return true
        case .device, .empty: return false
        }
    }

    /// Per-terminal voice routing: the transcript goes to Stella's review box, addressed to this
    /// terminal's session. Stella then uses the existing approval flow for anything it changes;
    /// nothing is dispatched from here.
    private func routeVoice(_ spoken: String) {
        let text = "For \(headerTitle) (\(headerSubtitle)): \(spoken)"
        NotificationCenter.default.post(name: .nrReviewDraft, object: nil, userInfo: ["text": text])
    }

    /// Stops only this terminal's own work.
    private func stopThisTerminal() {
        switch source {
        case .agent(let a):
            agents.stop(a.id)
        case .session(let session):
            guard session.id == engine.sessionStore.currentSessionID else { return }
            engine.cancelActiveGeneration()
        case .observation:
            Task {
                guard let ticket = try? StellaAppLock.sessionTicket() else { return }
                _ = try? await StellaPlanStore.shared.requestStop(session: ticket)
            }
        default:
            break
        }
    }

    private var lines: [(String, Color)] {
        switch source {
        case .device:
            var l: [(String, Color)] = [("$ status", Theme.textPrimary)]
            for s in [probe.networkLine] + probe.lines where !s.isPreUnlockFeed && s.id != "last" {
                l.append(("\(s.label.lowercased())  \(s.value.lowercased())",
                          s.level == .warn ? Theme.warning : s.level == .fail ? Theme.accent : Theme.textSecondary))
            }
            if let prev = UserDefaults.standard.object(forKey: "netrunner.lock.previousUnlockAt") as? Date {
                l.append(("previous session  \(LockTerminalProbe.ago(prev).lowercased())", Theme.textSecondary))
            }
            return l
        case .graph(let g):
            var l: [(String, Color)] = [("$ plan \(g.title.lowercased())", Theme.textPrimary)]
            for n in g.nodes {
                l.append(("\(n.state.rawValue)  \(n.title)",
                          n.state == .accepted ? Theme.accentGreen : n.state == .blocked ? Theme.warning : Theme.textSecondary))
            }
            l.append(("draft only · nothing dispatched", Theme.textTertiary))
            return l
        case .observation(let run):
            return run.records.flatMap { record -> [(String, Color)] in
                let resultColor: Color = switch record.state {
                case .succeeded: Theme.accentGreen
                case .failed, .interrupted: Theme.warning
                case .running: Theme.cyan
                case .ready: Theme.textSecondary
                }
                var evidence: [(String, Color)] = [("\(record.state.title)  \(record.step.reviewDescription)", resultColor)]
                if let output = record.output { evidence.append((output, Theme.textSecondary)) }
                return evidence
            }
        case .empty:
            return [("no session", Theme.textTertiary),
                    ("Start a conversation with Stella to fill this column.", Theme.textTertiary)]
        case .session, .arc, .agent:
            return []
        }
    }

    private var terminal: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.0).font(Theme.mono(12)).foregroundStyle(line.1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder private var mapBody: some View {
        switch source {
        case .graph(let g):
            NRWebGraph(model: .plan(g, cards: { let _ = runs.revision; return runs.run(for: g)?.cards }()), openPlan: openPlan, initialSelection: initialMapSelection,
                       onInitialSelection: onInitialMapSelection)
                .id(g.id)
        case .observation(let run):
            NRWebGraph(model: .observation(run)).id(run.id)
        case .session(let session):
            NRWebGraph(model: .environment(graphs: [], sessions: [session], connections: connections), openPlan: openPlan)
        case .arc: NRWebGraph(model: environment, openPlan: openPlan, initialSelection: "arc")
        case .device, .empty, .agent: NRWebGraph(model: environment, openPlan: openPlan)
        }
    }
}

private struct NRSessionTranscript: View {
    let session: ChatSessionSummary
    let engine: AgentEngine
    @State private var savedItems: [DisplayItem] = []

    private struct Revision: Equatable {
        let summary: ChatSessionSummary
        let isCurrent: Bool
    }

    private var isCurrent: Bool { engine.sessionStore.currentSessionID == session.id }

    private var items: [DisplayItem] {
        if isCurrent {
            return buildDisplayItems(from: engine.messages, isProcessing: engine.isProcessing)
        }
        return savedItems
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(items) { item in
                        switch item {
                        case .user(let message):
                            let text = message.content.isEmpty ? "Attachment" : message.content
                            entry("You", text)
                        case .response(let response):
                            if let text = response.responseText { entry("Stella", text) }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Open in Stella") {
                NotificationCenter.default.post(name: .nrOpenSession, object: nil, userInfo: ["id": session.id])
            }
            .font(.system(size: 15, weight: .medium))
            .frame(minHeight: 44)
        }
        .task(id: Revision(summary: session, isCurrent: isCurrent)) {
            guard !isCurrent else { return }
            let messages = engine.sessionStore.loadSessionRecord(id: session.id)?.messages ?? []
            savedItems = buildDisplayItems(from: messages, isProcessing: false)
        }
    }

    private func entry(_ speaker: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(speaker).font(Theme.mono(12, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Text(text).font(Theme.mono(12)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
        }
    }
}

// MARK: - Cyberdeck Map (web graph)

enum NRWebKind { case center, cluster, start, plan, sub, end, item, absent }
enum NRWebStyle: Hashable { case hierarchy, link, execution, conditional, feedback }

struct NRWebNode: Identifiable, Equatable {
    let id: String
    let title: String
    let kind: NRWebKind
    var label: String
    var detail: String = ""
    var state: String? = nil
    var parent: String? = nil
    var sessionID: UUID? = nil
    var planID: UUID? = nil
}

struct NRWebEdge: Hashable {
    let a: String
    let b: String
    let style: NRWebStyle
    var directed = false
}

struct NRMapConnections {
    let localModelName: String?
    let savedModels: [NetRunnerSetupProvider: String]
    let providerInferenceAllowed: Bool
    let arcConfigured: Bool
    let arcAllowed: Bool
}

struct NRWebModel: Equatable {
    let title: String
    var nodes: [NRWebNode]
    var edges: [NRWebEdge]

    static func observation(_ plan: StellaPlan) -> NRWebModel {
        let title = "Observation run"
        let center = NRWebNode(id: "run:" + plan.id.uuidString, title: title, kind: .center, label: "EXECUTION",
                               detail: "\(plan.records.filter { $0.state == .succeeded }.count) of \(plan.records.count) observations completed.")
        var nodes = [center]
        var edges: [NRWebEdge] = []
        for record in plan.records {
            let step = record.step
            let achieved = record.state == .succeeded && step.hasGoal
            let label = achieved ? "GOAL PASSED" : step.hasGoal ? "GOAL CHECK" : "OBSERVATION"
            let detail = ([step.reviewDescription] + (record.output.map { [$0] } ?? [])).joined(separator: "\n")
            nodes.append(NRWebNode(id: step.id, title: step.id, kind: .item, label: label,
                                   detail: detail, state: record.state.rawValue))
            if step.dependencies.isEmpty {
                edges.append(NRWebEdge(a: center.id, b: step.id, style: .hierarchy))
            }
            for dependency in step.dependencies {
                edges.append(NRWebEdge(a: dependency, b: step.id, style: .execution, directed: true))
            }
        }
        return NRWebModel(title: title, nodes: nodes, edges: edges)
    }

    /// A goal graph: objective at the center, start/plan/subplan/end around it, typed links.
    static func plan(_ g: NetRunnerGoalGraph, cards: [UUID: NetRunnerCardState]? = nil) -> NRWebModel {
        let center = "objective"
        var nodes = [NRWebNode(id: center, title: g.title, kind: .center, label: "OBJECTIVE")]
        var edges: [NRWebEdge] = []
        for n in g.nodes {
            let k: NRWebKind = n.kind == .start ? .start : n.kind == .end ? .end : (n.parent == nil ? .plan : .sub)
            let label = (k == .start ? "STARTING CONDITION" : k == .end ? "END CONDITION" : k == .plan ? "PLAN" : "SUBPLAN")
            var detail = n.plan
            if !n.acceptance.isEmpty { detail += (detail.isEmpty ? "" : "\n") + "Done when: " + n.acceptance }
            // With a live run, the run's event log decides the node's state; otherwise the manual status.
            var state: String? = n.state.rawValue
            if let cards {
                let card = cards[n.id] ?? NetRunnerCardState()
                state = card.status.mapState
                if card.visits > 0 { detail += (detail.isEmpty ? "" : "\n") + "Run: \(card.status.title.lowercased()), visit \(card.visits)" }
                if !card.evidence.isEmpty { detail += "\n" + card.evidence }
            }
            nodes.append(NRWebNode(id: n.id.uuidString, title: n.title, kind: k, label: label, detail: detail,
                                   state: state, parent: n.parent?.uuidString))
            edges.append(NRWebEdge(a: n.parent?.uuidString ?? center, b: n.id.uuidString, style: .hierarchy))
        }
        for e in g.edges {
            let s: NRWebStyle
            switch e.condition {
            case .advance: s = .execution
            case .dependency: s = .link
            case .success: s = .conditional
            case .failure, .reassess: s = .feedback
            }
            edges.append(NRWebEdge(a: e.from.uuidString, b: e.to.uuidString, style: s, directed: true))
        }
        return NRWebModel(title: g.title, nodes: nodes, edges: edges)
    }

    /// The whole environment, built only from what exists on this iPhone.
    static func environment(graphs: [NetRunnerGoalGraph], sessions: [ChatSessionSummary],
                            connections: NRMapConnections) -> NRWebModel {
        var nodes = [NRWebNode(id: "netrunner", title: "NetRunner", kind: .center, label: "ENVIRONMENT",
                               detail: "Models, saved connections, and local work on this iPhone.")]
        var edges: [NRWebEdge] = []
        func cluster(_ id: String, _ title: String) {
            nodes.append(NRWebNode(id: id, title: title, kind: .cluster, label: "CLUSTER"))
            edges.append(NRWebEdge(a: "netrunner", b: id, style: .hierarchy))
        }
        cluster("intelligence", "Intelligence")
        cluster("devices", "Devices")
        cluster("conversations", "Conversations")
        cluster("plans", "Plans")
        cluster("infrastructure", "Infrastructure")

        let localModelName = connections.localModelName
        nodes.append(NRWebNode(id: "stella", title: "Stella", kind: .item, label: "IPHONE MODEL",
                               detail: localModelName.map { "\($0) is available on this iPhone." } ?? "Download a local model in Settings.",
                               state: localModelName == nil ? "missing" : "available"))
        edges.append(NRWebEdge(a: "intelligence", b: "stella", style: .hierarchy))
        for provider in NetRunnerSetupProvider.allCases {
            let id = "model-" + provider.id
            let model = connections.savedModels[provider]
            let allowed = connections.providerInferenceAllowed
            let label = model == nil ? "NOT SET UP" : allowed ? "SAVED MODEL" : "INFERENCE OFF"
            let detail = model.map { name in
                allowed ? "\(name) is saved. Availability is checked when used."
                        : "\(name) is saved. Connected inference is off in Settings."
            } ?? "Add a model in Model & ARC Setup."
            nodes.append(NRWebNode(id: id, title: provider.title, kind: model == nil ? .absent : .item,
                                   label: label, detail: detail))
            edges.append(NRWebEdge(a: "intelligence", b: id, style: .hierarchy))
        }
        nodes.append(NRWebNode(id: "iphone", title: "This iPhone", kind: .item, label: "DEVICE", detail: "Runs Stella and NetRunner's native tools."))
        edges.append(NRWebEdge(a: "devices", b: "iphone", style: .hierarchy))
        edges.append(NRWebEdge(a: "stella", b: "iphone", style: .execution))
        let arcLabel = !connections.arcConfigured ? "NOT SET UP" : connections.arcAllowed ? "GATEWAY SAVED" : "GATEWAY OFF"
        nodes.append(NRWebNode(id: "arc", title: "ARC", kind: connections.arcConfigured ? .item : .absent,
                               label: arcLabel, detail: "Check the gateway in Model & ARC Setup. The check is read-only."))
        edges.append(NRWebEdge(a: "infrastructure", b: "arc", style: .hierarchy))

        for s in sessions.prefix(12) {
            let id = "s-" + s.id.uuidString
            nodes.append(NRWebNode(id: id, title: s.title, kind: .item, label: "CONVERSATION",
                                   detail: s.preview, sessionID: s.id))
            edges.append(NRWebEdge(a: "conversations", b: id, style: .hierarchy))
            edges.append(NRWebEdge(a: id, b: "stella", style: .link))
        }
        if sessions.isEmpty {
            nodes.append(NRWebNode(id: "no-sessions", title: "None yet", kind: .absent, label: "CONVERSATIONS", detail: "Talk to Stella to start one."))
            edges.append(NRWebEdge(a: "conversations", b: "no-sessions", style: .hierarchy))
        }
        for g in graphs {
            let id = "g-" + g.id.uuidString
            let accepted = g.nodes.filter { $0.state == .accepted }.count
            nodes.append(NRWebNode(id: id, title: g.title, kind: .plan, label: "PLAN",
                                   detail: "\(accepted) of \(g.nodes.count) nodes accepted. Draft only, nothing dispatched.",
                                   planID: g.id))
            edges.append(NRWebEdge(a: "plans", b: id, style: .hierarchy))
            edges.append(NRWebEdge(a: id, b: "stella", style: .execution))
        }
        if graphs.isEmpty {
            nodes.append(NRWebNode(id: "no-plans", title: "None yet", kind: .absent, label: "PLANS", detail: "Ask Stella to draft a plan with starting and end conditions."))
            edges.append(NRWebEdge(a: "plans", b: "no-plans", style: .hierarchy))
        }
        return NRWebModel(title: "NetRunner", nodes: nodes, edges: edges)
    }
}

struct NRWebGraph: View {
    let model: NRWebModel
    var openPlan: ((UUID) -> Void)?
    var initialSelection: String?
    var onInitialSelection: (() -> Void)?
    var selection: Binding<String?>?
    var showsInspector = true

    @State private var pos: [String: CGPoint] = [:]
    @State private var dragOrigin: [String: CGPoint] = [:]
    @State private var internalSelection: String?
    @State private var collapsed: Set<String> = []
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero

    private struct Topology: Equatable {
        let nodeIDs: Set<String>
        let edges: Set<NRWebEdge>
    }

    private var topology: Topology {
        Topology(nodeIDs: Set(model.nodes.map(\.id)), edges: Set(model.edges))
    }

    private var selected: String? {
        if let selection { return selection.wrappedValue }
        return internalSelection
    }

    private func select(_ id: String?) {
        if let selection { selection.wrappedValue = id }
        else { internalSelection = id }
    }

    private func revealSelection() {
        var parent = model.nodes.first { $0.id == selected }?.parent
        while let id = parent {
            collapsed.remove(id)
            parent = model.nodes.first { $0.id == id }?.parent
        }
    }

    private var children: [String: [String]] {
        var result: [String: [String]] = [:]
        for edge in model.edges where edge.style == .hierarchy {
            result[edge.a, default: []].append(edge.b)
        }
        return result
    }

    private var hidden: Set<String> {
        var h = Set<String>()
        var frontier = Array(collapsed)
        let kids = children
        while let f = frontier.popLast() {
            for child in kids[f] ?? [] where h.insert(child).inserted {
                frontier.append(child)
            }
        }
        return h
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let hide = hidden
            let nodes = model.nodes.filter { !hide.contains($0.id) }
            let edges = model.edges.filter { !hide.contains($0.a) && !hide.contains($0.b) }
            let radii = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, radius($0.kind)) })
            ZStack {
                Theme.bg.contentShape(Rectangle()).onTapGesture { select(nil) }
                Canvas { ctx, _ in
                    for e in edges {
                        guard let a = screen(pos[e.a], size), let b = screen(pos[e.b], size) else { continue }
                        let (line, arrow) = edgePaths(e, from: a, to: b, targetRadius: radii[e.b] ?? 0)
                        let on = selected == e.a || selected == e.b
                        let color: Color = e.style == .feedback ? Theme.accent : e.style == .conditional ? Theme.warning : Theme.textSecondary
                        let faint = !e.directed && (e.style == .hierarchy || e.style == .link)
                        let paint = color.opacity(on ? 0.9 : faint ? 0.22 : 0.5)
                        ctx.stroke(line, with: .color(paint),
                                   style: StrokeStyle(lineWidth: on ? 1.2 : 0.7, dash: e.style == .conditional ? [3, 3] : []))
                        if let arrow { ctx.fill(arrow, with: .color(paint)) }
                    }
                }
                .allowsHitTesting(false)
                let crowded = nodes.filter { Self.isLeaf($0.kind) }.count > Self.leafLabelLimit
                ForEach(nodes) { n in
                    if let p = screen(pos[n.id], size) { nodeView(n, crowded: crowded).position(p) }
                }
            }
            .gesture(SimultaneousGesture(
                MagnifyGesture()
                    .onChanged { scale = min(3, max(0.4, baseScale * $0.magnification)) }
                    .onEnded { _ in baseScale = scale },
                DragGesture(minimumDistance: 10)
                    .onChanged { pan = CGSize(width: basePan.width + $0.translation.width, height: basePan.height + $0.translation.height) }
                    .onEnded { _ in basePan = pan }
            ))
            .overlay(alignment: .bottom) { if showsInspector { inspector } }
            // Layout runs off the main thread: 280 O(n²) passes over ~45 nodes held the main
            // thread long enough to drop taps on the Map/Board switch (runs 24-32).
            .task(id: LayoutKey(topology: topology, size: size)) {
                let ids = model.nodes.map { ($0.id, $0.kind == .center) }
                let links = model.edges.map { ($0.a, $0.b) }
                let t0 = Date()
                let p = await Task.detached(priority: .userInitiated) {
                    NRWebGraph.computeLayout(nodes: ids, edges: links, size: size)
                }.value
                guard !Task.isCancelled else { return }
                NRPerf.mark("map.layout", "nodes=\(ids.count) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
                pos = p
                revealSelection()
            }
            .onAppear {
                if let initialSelection {
                    select(initialSelection)
                    onInitialSelection?()
                }
                revealSelection()
            }
            .onChange(of: selected) { _, _ in revealSelection() }
            // Expanded Cyberdeck keeps the map beside the Board: a newly tapped card selects
            // its node in the map already on screen.
            .onChange(of: initialSelection) { _, new in
                guard let new else { return }
                select(new)
                onInitialSelection?()
            }
            .clipped()
        }
    }

    private func edgePaths(_ edge: NRWebEdge, from a: CGPoint, to b: CGPoint,
                           targetRadius: CGFloat) -> (Path, Path?) {
        var line = Path()
        line.move(to: a)
        let approach: CGPoint
        if edge.a == edge.b {
            approach = CGPoint(x: b.x + 28, y: b.y - 34)
            line.addCurve(to: b, control1: CGPoint(x: a.x - 28, y: a.y - 34), control2: approach)
        } else if edge.style == .feedback {
            approach = CGPoint(x: (a.x + b.x) / 2 + (b.y - a.y) * 0.3,
                               y: (a.y + b.y) / 2 - (b.x - a.x) * 0.3)
            line.addQuadCurve(to: b, control: approach)
        } else {
            approach = a
            line.addLine(to: b)
        }
        let dx = b.x - approach.x, dy = b.y - approach.y
        let length = hypot(dx, dy)
        let gap = targetRadius + 6
        guard edge.directed, length > gap + 5 else { return (line, nil) }
        let ux = dx / length, uy = dy / length
        let tip = CGPoint(x: b.x - gap * ux, y: b.y - gap * uy)
        let base = CGPoint(x: tip.x - 5 * ux, y: tip.y - 5 * uy)
        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: base.x - 2.5 * uy, y: base.y + 2.5 * ux))
        arrow.addLine(to: CGPoint(x: base.x + 2.5 * uy, y: base.y - 2.5 * ux))
        arrow.closeSubpath()
        return (line, arrow)
    }

    private func screen(_ p: CGPoint?, _ size: CGSize) -> CGPoint? {
        guard let p else { return nil }
        return CGPoint(x: size.width / 2 + p.x * scale + pan.width, y: size.height / 2 + p.y * scale + pan.height)
    }

    private func radius(_ k: NRWebKind) -> CGFloat {
        switch k {
        case .center: return 9
        case .cluster, .plan: return 6
        case .start, .end, .item: return 5
        case .sub, .absent: return 4
        }
    }

    private func color(_ n: NRWebNode) -> Color {
        switch n.state {
        case "blocked", "rejected", "missing", "failed", "interrupted": return Theme.warning
        case "accepted", "succeeded": return Theme.accentGreen
        case "running": return Theme.cyan
        default: break
        }
        switch n.kind {
        case .center, .end, .cluster: return Theme.textPrimary
        case .start: return Theme.accentGreen.opacity(0.85)
        case .plan, .item: return Theme.textSecondary
        case .sub, .absent: return Theme.textTertiary
        }
    }

    /// Past this many leaf nodes their labels overlap at the default zoom; they show again
    /// when selected or zoomed in (the accessibility label always carries the title).
    static let leafLabelLimit = 14
    static func isLeaf(_ k: NRWebKind) -> Bool { k == .plan || k == .item || k == .sub }

    private func nodeView(_ n: NRWebNode, crowded: Bool) -> some View {
        let r = radius(n.kind)
        let on = selected == n.id
        let showLabel = !crowded || !Self.isLeaf(n.kind) || on || scale >= 1.6
        let hollow = n.kind == .end || n.kind == .absent
        return ZStack {
            if hollow {
                Circle().strokeBorder(color(n), style: StrokeStyle(lineWidth: 1.1, dash: n.kind == .absent ? [2, 2] : []))
                    .frame(width: r * 2, height: r * 2)
            } else {
                Circle().fill(color(n)).frame(width: r * 2, height: r * 2)
            }
            if on { Circle().strokeBorder(Theme.accent, lineWidth: 1.2).frame(width: r * 2 + 8, height: r * 2 + 8) }
            if collapsed.contains(n.id) {
                Circle().strokeBorder(Theme.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: r * 2 + 8, height: r * 2 + 8)
            }
        }
        .frame(width: 120, height: 44)
        .overlay {
            Text(n.title)
                .font(.system(size: n.kind == .center ? 12 : n.kind == .cluster ? 11 : 10,
                              weight: n.kind == .center || n.kind == .cluster ? .semibold : .regular))
                .foregroundStyle(on || n.kind == .center ? Theme.textPrimary : n.kind == .absent ? Theme.textTertiary : Theme.textSecondary)
                .lineLimit(1)
                .offset(y: r + 12)
                .opacity(showLabel ? 1 : 0)
        }
        .contentShape(CyberdeckNodeHitArea(labelOffset: r + 12))
        .onTapGesture(count: 2) {
            guard !(children[n.id] ?? []).isEmpty else { return }
            if collapsed.contains(n.id) { collapsed.remove(n.id) } else { collapsed.insert(n.id) }
        }
        .onTapGesture { select(n.id) }
        .highPriorityGesture(DragGesture(minimumDistance: 6)
            .onChanged { v in
                guard n.kind != .center else { return }
                let origin = dragOrigin[n.id] ?? pos[n.id] ?? .zero
                dragOrigin[n.id] = origin
                pos[n.id] = CGPoint(x: origin.x + v.translation.width / scale, y: origin.y + v.translation.height / scale)
            }
            .onEnded { _ in dragOrigin[n.id] = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n.title), \(n.label.lowercased())")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select(n.id) }
    }

    private struct CyberdeckNodeHitArea: Shape {
        let labelOffset: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addRect(CGRect(x: rect.midX - 22, y: rect.midY - 22, width: 44, height: 44))
            path.addRect(CGRect(x: rect.minX, y: rect.midY + labelOffset - 8, width: rect.width, height: 16))
            return path
        }
    }

    @ViewBuilder private var inspector: some View {
        if let id = selected, !hidden.contains(id), let n = model.nodes.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(n.label + (n.state.map { " · " + $0.uppercased() } ?? ""))
                    .font(Theme.mono(10, weight: .medium)).tracking(1.4).foregroundStyle(Theme.textTertiary)
                Text(n.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                if !n.detail.isEmpty {
                    Text(n.detail).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(4)
                }
                HStack(spacing: 18) {
                    if let sid = n.sessionID {
                        link("Open") { NotificationCenter.default.post(name: .nrOpenSession, object: nil, userInfo: ["id": sid]) }
                    }
                    if let id = n.planID, let openPlan {
                        link("Open Plan") { openPlan(id) }
                    }
                    link("Challenge") { ask("Challenge \"\(n.title)\" in \(model.title). What could be wrong, and what would prove it?") }
                    link("Ask Stella") { ask("Tell me about \"\(n.title)\" in \(model.title) and what it depends on.") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.bgElevated)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
    }

    private func link(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent).frame(height: 36) }
            .buttonStyle(.plain)
    }

    private func ask(_ text: String) {
        NotificationCenter.default.post(name: .nrSendPrompt, object: nil, userInfo: ["text": text])
    }

    /// Deterministic force-directed layout, origin at the canvas center.
    private struct LayoutKey: Equatable {
        let topology: Topology
        let size: CGSize
    }

    nonisolated static func computeLayout(nodes rawNodes: [(String, Bool)], edges rawEdges: [(String, String)],
                                          size: CGSize) -> [String: CGPoint] {
        struct N { let id: String; let center: Bool }
        struct E { let a: String; let b: String }
        let nodes = rawNodes.map { N(id: $0.0, center: $0.1) }
        let edges = rawEdges.map { E(a: $0.0, b: $0.1) }
        let span = max(120, min(size.width, size.height) * 0.38)
        var p: [String: CGPoint] = [:]
        for (i, n) in nodes.enumerated() {
            if n.center { p[n.id] = .zero; continue }
            let a = Double(i) * 2.399963
            let r = span * CGFloat(0.35 + 0.65 * Double(i) / Double(max(1, nodes.count)))
            p[n.id] = CGPoint(x: CGFloat(cos(a)) * r, y: CGFloat(sin(a)) * r)
        }
        let ideal = span * (nodes.count > 14 ? 0.42 : nodes.count > 8 ? 0.56 : 0.75)
        let horizontalInset = min(64, size.width * 0.25)
        let verticalInset = min(40, size.height * 0.25)
        for _ in 0..<280 {
            var f: [String: CGPoint] = [:]
            for i in 0..<nodes.count {
                for j in (i + 1)..<nodes.count {
                    let a = p[nodes[i].id]!, b = p[nodes[j].id]!
                    var dx = a.x - b.x, dy = a.y - b.y
                    if abs(dx) + abs(dy) < 0.01 { dx = 0.5; dy = 0.3 }
                    let d2 = max(dx * dx + dy * dy, 1), d = sqrt(d2)
                    let k = ideal * ideal / d2 * 1.2
                    f[nodes[i].id, default: .zero].x += dx / d * k; f[nodes[i].id, default: .zero].y += dy / d * k
                    f[nodes[j].id, default: .zero].x -= dx / d * k; f[nodes[j].id, default: .zero].y -= dy / d * k
                }
            }
            for e in edges {
                guard let a = p[e.a], let b = p[e.b] else { continue }
                let dx = b.x - a.x, dy = b.y - a.y, d = max(sqrt(dx * dx + dy * dy), 1)
                let k = (d - ideal) * 0.06
                f[e.a, default: .zero].x += dx / d * k; f[e.a, default: .zero].y += dy / d * k
                f[e.b, default: .zero].x -= dx / d * k; f[e.b, default: .zero].y -= dy / d * k
            }
            for n in nodes where !n.center {
                var q = p[n.id]!
                let fv = f[n.id] ?? .zero
                q.x += max(-5, min(5, fv.x - q.x * 0.01))
                q.y += max(-5, min(5, fv.y - q.y * 0.01))
                // keep inside the visible canvas
                q.x = max(-size.width / 2 + horizontalInset, min(size.width / 2 - horizontalInset, q.x))
                q.y = max(-size.height / 2 + verticalInset, min(size.height / 2 - verticalInset, q.y))
                p[n.id] = q
            }
        }
        return p
    }
}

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
