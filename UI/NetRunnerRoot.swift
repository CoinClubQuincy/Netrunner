import Foundation
import SwiftUI
import UIKit

// MARK: - NetRunner root (UX reference v2, 2026-11-29)
//
// Three primary projections of one shared Stella conversation:
//   Stella Chat · Multi-Terminal · Cyberdeck Map
// Supporting capabilities live in the drawer and open through Stella.
// Data rule: panes show only real local state (graph drafts saved on this
// phone, this iPhone's observations). Slots without a registered session say
// so. Nothing here dispatches work; edits go through the shared conversation.

extension Notification.Name {
    static let nrOpenHistory = Notification.Name("netrunner.openHistory")
    static let nrOpenSettings = Notification.Name("netrunner.openSettings")
    static let nrOpenGraphStudio = Notification.Name("netrunner.openGraphStudio")
    static let nrSendPrompt = Notification.Name("netrunner.sendPrompt")
}

enum NRMode: String, CaseIterable, Identifiable {
    case stella, multi, map
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stella: return "Stella"
        case .multi: return "Multi-Terminal"
        case .map: return "Cyberdeck Map"
        }
    }
}

/// A pane's subject. Only real, local sources.
enum NRPaneSource: Identifiable, Equatable {
    case device
    case graph(NetRunnerGoalGraph)
    case empty(Int)

    var id: String {
        switch self {
        case .device: return "device"
        case .graph(let g): return g.id.uuidString
        case .empty(let i): return "empty-\(i)"
        }
    }
    var title: String {
        switch self {
        case .device: return "This iPhone"
        case .graph(let g): return g.title
        case .empty: return "Unassigned"
        }
    }
}

@MainActor
final class NRWorkspaceModel: ObservableObject {
    @Published var graphs: [NetRunnerGoalGraph] = []
    @Published var loadError: String?
    @Published var selectedProject: String?
    @Published var paneView: [String: Bool] = [:] // true = map

    static func storeURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent("NetRunnerGraphs", isDirectory: true).appendingPathComponent("graphs.json")
    }

    func reload() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            let file = try Self.storeURL()
            guard FileManager.default.fileExists(atPath: file.path) else { graphs = []; return }
            let data = try Data(contentsOf: file)
            guard data.count <= 8 * 1024 * 1024 else { throw NetRunnerGoalGraph.Invalid.graph }
            let stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
            try stored.forEach { try $0.validate() }
            try StellaAppLock.validateTicket(ticket)
            graphs = Array(stored.prefix(24))
            loadError = nil
        } catch {
            loadError = "Graph drafts unavailable: " + error.localizedDescription
        }
    }

    func sources(count: Int) -> [NRPaneSource] {
        var s: [NRPaneSource] = graphs.map { .graph($0) }
        s.append(.device)
        if let sel = selectedProject, let i = s.firstIndex(where: { $0.id == sel }) {
            let item = s.remove(at: i); s.insert(item, at: 0)
        }
        var out = Array(s.prefix(count))
        var n = 0
        while out.count < count { out.append(.empty(n)); n += 1 }
        return out
    }
}

struct NetRunnerRoot: View {
    @State private var mode: NRMode = .stella
    @State private var showDrawer = false
    @State private var paneCount = 3
    @State private var phoneShowsChat = true
    @StateObject private var workspace = NRWorkspaceModel()
    @StateObject private var net = LockTerminalProbe()
    @Environment(\.horizontalSizeClass) private var hSize

    private var isWide: Bool { hSize == .regular }
    private var offline: Bool { net.networkLine.value.contains("OFFLINE") }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            VStack(spacing: 0) {
                topBar(wide: wide)
                if mode != .stella && !wide {
                    phoneSwitcher
                }
                content(width: geo.size.width, wide: wide)
            }
            .background(Theme.bg.ignoresSafeArea())
            .overlay { drawerOverlay }
        }
        .task {
            net.start(biometryMethod: "", biometryMessage: "")
            await workspace.reload()
        }
        .onChange(of: mode) { _, _ in Task { await workspace.reload() } }
    }

    // MARK: Top bar

    private func topBar(wide: Bool) -> some View {
        HStack(spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.2)) { showDrawer = true } } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open navigation")

            Text(mode.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)

            if wide {
                HStack(spacing: 2) {
                    ForEach(NRMode.allCases) { m in modeButton(m) }
                }
                .padding(.leading, 8)
            }

            Spacer(minLength: 6)

            Text(offline ? "OFFLINE · PRIVATE" : "LOCAL · PRIVATE")
                .font(Theme.mono(10, weight: .medium)).tracking(1)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.border, lineWidth: 1))

            if mode != .stella {
                HStack(spacing: 4) {
                    ForEach(2...4, id: \.self) { n in
                        Button { paneCount = n } label: {
                            Text("\(n)").font(.system(size: 13, weight: .medium))
                                .foregroundStyle(paneCount == n ? Theme.textPrimary : Theme.textSecondary)
                                .frame(width: 30, height: 30)
                                .background(paneCount == n ? Theme.bgHover : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(n) panes")
                    }
                }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 14)
        .frame(height: 52)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func modeButton(_ m: NRMode) -> some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { setMode(m) } } label: {
            Text(m.title).font(.system(size: 14, weight: mode == m ? .medium : .regular))
                .foregroundStyle(mode == m ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 10).frame(height: 32)
                .background(mode == m ? Theme.bgHover : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private var phoneSwitcher: some View {
        HStack(spacing: 4) {
            segment("Stella chat", on: phoneShowsChat) { phoneShowsChat = true }
            segment(mode == .map ? "Map" : "Terminals / map", on: !phoneShowsChat) { phoneShowsChat = false }
        }
        .padding(4)
        .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func segment(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.easeOut(duration: 0.18)) { action() } }) {
            Text(title).font(.system(size: 15, weight: on ? .medium : .regular))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity).frame(height: 38)
                .background(on ? Theme.bgHover : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: Content
    // One ContentView instance for the life of the session; its frame changes with the mode.

    @ViewBuilder
    private func content(width: CGFloat, wide: Bool) -> some View {
        let chatVisible = mode == .stella || wide || phoneShowsChat
        let panesVisible = mode != .stella && (wide || !phoneShowsChat)
        let chatWidth: CGFloat = mode == .stella ? width : (wide ? min(340, width * 0.32) : width)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if mode != .stella { projectDirectory }
                ContentView()
            }
            .frame(width: chatVisible ? chatWidth : 0)
            .opacity(chatVisible ? 1 : 0)
            .clipped()
            .allowsHitTesting(chatVisible)
            .accessibilityHidden(!chatVisible)

            if panesVisible {
                if mode != .stella && wide { Rectangle().fill(Theme.border).frame(width: 1) }
                panes(wide: wide)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var projectDirectory: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PROJECTS / CHAT DIRECTORY")
                .font(Theme.mono(10, weight: .medium)).tracking(1.5)
                .foregroundStyle(Theme.textTertiary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(workspace.sources(count: workspace.graphs.count + 1).filter {
                        if case .empty = $0 { return false }; return true
                    }) { s in
                        let on = workspace.selectedProject == s.id
                        Button { workspace.selectedProject = on ? nil : s.id } label: {
                            Text(s.title).font(.system(size: 13, weight: on ? .medium : .regular))
                                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(on ? Theme.bgHover : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain)
                    }
                }
            }
            Text("Shared strategic conversation · selecting a project focuses it, it does not split the chat")
                .font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder
    private func panes(wide: Bool) -> some View {
        let sources = workspace.sources(count: paneCount)
        if wide {
            HStack(spacing: 0) {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                    NRPane(source: s, showsMap: binding(for: s, index: i))
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            TabView {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                    NRPane(source: s, showsMap: binding(for: s, index: i))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
        }
    }

    private func binding(for s: NRPaneSource, index: Int) -> Binding<Bool> {
        Binding(
            get: { workspace.paneView[s.id] ?? (mode == .map && index == 0) },
            set: { workspace.paneView[s.id] = $0 }
        )
    }

    private func setMode(_ m: NRMode) {
        mode = m
        if m == .map {
            phoneShowsChat = false
            if let first = workspace.sources(count: 1).first { workspace.paneView[first.id] = true }
        } else if m == .multi {
            phoneShowsChat = false
        }
    }

    // MARK: Drawer

    @ViewBuilder private var drawerOverlay: some View {
        ZStack(alignment: .leading) {
            if showDrawer {
                Color.black.opacity(0.6).ignoresSafeArea()
                    .onTapGesture { closeDrawer() }
                    .transition(.opacity)
                drawer
                    .frame(width: 300)
                    .transition(.move(edge: .leading))
                    .gesture(DragGesture().onEnded { if $0.translation.width < -40 { closeDrawer() } })
            }
        }
        .animation(.easeOut(duration: 0.2), value: showDrawer)
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(">_ NETRUNNER").font(Theme.mono(14, weight: .bold)).tracking(2).foregroundStyle(Theme.accent)
                Spacer()
                Button { closeDrawer() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.textSecondary).frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("Close navigation")
            }
            .padding(.leading, 20).padding(.trailing, 6).padding(.top, 8)
            rule
            eyebrow("PRIMARY")
            drawerRow("Stella Chat", "sparkle", on: mode == .stella) { setMode(.stella) }
            drawerRow("Multi-Terminal", "rectangle.split.3x1", on: mode == .multi) { setMode(.multi) }
            drawerRow("Cyberdeck Map", "point.3.connected.trianglepath.dotted", on: mode == .map) { setMode(.map) }
            rule
            eyebrow("SUPPORTING CAPABILITIES")
            drawerRow("Graph drafts", "square.and.pencil", on: false) { post(.nrOpenGraphStudio) }
            drawerRow("Knowledge & history", "clock.arrow.circlepath", on: false) { post(.nrOpenHistory) }
            drawerRow("Settings", "slider.horizontal.3", on: false) { post(.nrOpenSettings) }
            Text("Internet, devices and infrastructure are reached through Stella, not separate tabs.")
                .font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 20).padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            rule
            drawerRow("Lock NetRunner", "lock", on: false) { StellaAppLock.shared.lock() }
            Text("Three primary interfaces · one persistent conversation")
                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 20).padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity)
        .background(Theme.bgElevated.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1).ignoresSafeArea() }
    }

    private var rule: some View { Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 10) }

    private func eyebrow(_ t: String) -> some View {
        Text(t).font(Theme.mono(10, weight: .medium)).tracking(1.5)
            .foregroundStyle(Theme.textTertiary).padding(.horizontal, 20).padding(.bottom, 4)
    }

    private func drawerRow(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            closeDrawer()
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 22)
                    .foregroundStyle(on ? Theme.accent : Theme.textSecondary)
                Text(title).font(.system(size: 16, weight: on ? .medium : .regular))
                    .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 20).frame(height: 46)
            .background(on ? Theme.bgHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func closeDrawer() { withAnimation(.easeOut(duration: 0.2)) { showDrawer = false } }
    private func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }
}

// MARK: - Pane

struct NRPane: View {
    let source: NRPaneSource
    @Binding var showsMap: Bool
    @StateObject private var probe = LockTerminalProbe()
    @State private var selectedNode: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if showsMap { mapBody } else { terminalBody }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(Theme.border).frame(height: 1)
            Text(footer)
                .font(Theme.mono(10, weight: .medium)).tracking(1)
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).frame(height: 30)
        }
        .background(Theme.bg)
        .task { if case .device = source { probe.start(biometryMethod: "", biometryMessage: "") } }
        .onDisappear { probe.stop() }
    }

    private var footer: String {
        switch source {
        case .device: return "LOCAL OBSERVATION · THIS IPHONE"
        case .graph: return "LOCAL DRAFT · NOT DISPATCHED"
        case .empty: return "NO SESSION REGISTERED"
        }
    }

    private var identity: (String, String, Color) {
        switch source {
        case .device: return ("Stella · Local tools", "Observing", Theme.accentGreen)
        case .graph(let g):
            let accepted = g.nodes.filter { $0.state == .accepted }.count
            let blocked = g.nodes.contains { $0.state == .blocked }
            if blocked { return ("Planning draft", "Blocked node", Theme.warning) }
            return ("Planning draft", "\(accepted) / \(g.nodes.count) nodes accepted", Theme.textSecondary)
        case .empty: return ("No executor", "Waiting for an ARC session", Theme.textTertiary)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(source.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer()
                Circle().fill(identity.2).frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(identity.0).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Text(identity.1).font(.system(size: 13)).foregroundStyle(identity.2)
            }
            HStack(spacing: 4) {
                toggle("Terminal", on: !showsMap) { showsMap = false }
                toggle("Map", on: showsMap) { showsMap = true }
            }
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
        }
        .padding(12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func toggle(_ t: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 14, weight: on ? .medium : .regular))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(on ? Theme.bgHover : .clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain)
    }

    // Terminal: real lines only.
    private var lines: [(String, Color)] {
        switch source {
        case .device:
            var l: [(String, Color)] = [("$ observe --local", Theme.textPrimary)]
            for s in [probe.networkLine] + probe.lines where s.id != "arc" && s.id != "feed" && s.id != "bio" {
                let c: Color = s.level == .ok ? Theme.accentGreen : s.level == .warn ? Theme.warning : s.level == .fail ? Theme.accent : Theme.textSecondary
                l.append(("[\(s.level.rawValue.trimmingCharacters(in: .whitespaces))] \(s.label.lowercased()): \(s.value.lowercased())", c))
            }
            return l
        case .graph(let g):
            var l: [(String, Color)] = [("$ graph open \"\(g.title)\"", Theme.textPrimary)]
            for n in g.nodes {
                let c: Color = n.state == .accepted ? Theme.accentGreen : n.state == .blocked || n.state == .rejected ? Theme.warning : Theme.textSecondary
                l.append(("[\(n.state.rawValue.uppercased())] \(n.kind.rawValue) · \(n.title)", c))
            }
            l.append(("no execution session · draft only", Theme.textTertiary))
            return l
        case .empty:
            return [("$ session list", Theme.textPrimary),
                    ("no authorized session is registered for this pane", Theme.textTertiary),
                    ("connect an ARC session adapter to stream a real transcript here", Theme.textTertiary)]
        }
    }

    private var terminalBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.0).font(Theme.mono(13)).foregroundStyle(line.1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                if case .graph(let g) = source { evidence(g) }
                Text("_").font(Theme.mono(13, weight: .bold)).foregroundStyle(Theme.accent)
            }
            .padding(12)
        }
    }

    private func evidence(_ g: NetRunnerGoalGraph) -> some View {
        VStack(spacing: 0) {
            row("Execution evidence", nil, bold: true)
            Rectangle().fill(Theme.border).frame(height: 1)
            row("Accepted nodes", "\(g.nodes.filter { $0.state == .accepted }.count) / \(g.nodes.count)")
            Rectangle().fill(Theme.border).frame(height: 1)
            row("Scope", "not dispatched")
        }
        .background(Theme.bgElevated)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.top, 6)
    }

    private func row(_ l: String, _ r: String?, bold: Bool = false) -> some View {
        HStack {
            Text(l).font(.system(size: 13, weight: bold ? .semibold : .regular)).foregroundStyle(bold ? Theme.textPrimary : Theme.textSecondary)
            Spacer()
            if let r { Text(r).font(.system(size: 13)).foregroundStyle(Theme.textSecondary) }
        }.padding(.horizontal, 12).frame(height: 38)
    }

    // Map: vertical anchored layout of the real graph.
    @ViewBuilder private var mapBody: some View {
        switch source {
        case .graph(let g): graphMap(g)
        default:
            VStack(alignment: .leading, spacing: 10) {
                Text("GRAPH · NONE").font(Theme.mono(10, weight: .medium)).tracking(1.5).foregroundStyle(Theme.textTertiary)
                Text("No goal graph for this pane yet. Ask Stella to draft starting and end conditions, or open Graph drafts from the menu.")
                    .font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(14)
        }
    }

    private func ordered(_ g: NetRunnerGoalGraph) -> [NetRunnerGraphNode] {
        g.nodes.filter { $0.kind == .start } + g.nodes.filter { $0.kind == .middle } + g.nodes.filter { $0.kind == .end }
    }

    private func graphMap(_ g: NetRunnerGoalGraph) -> some View {
        let nodes = ordered(g)
        let hasReassess = g.edges.contains { $0.condition == .failure || $0.condition == .reassess }
        let sel = nodes.first { $0.id == selectedNode }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("GRAPH · LOCAL DRAFT").font(Theme.mono(10, weight: .medium)).tracking(1.5)
                        .foregroundStyle(Theme.textTertiary).padding(.bottom, 12)
                    HStack(alignment: .top, spacing: 10) {
                        if hasReassess {
                            Rectangle().strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .frame(width: 12).padding(.vertical, 30)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(nodes.enumerated()), id: \.element.id) { i, n in
                                if i > 0 { Rectangle().fill(Theme.border).frame(width: 1, height: 16) }
                                nodeCard(n)
                            }
                        }
                    }
                    if hasReassess {
                        Text("↺ Reassess on evidence mismatch").font(.system(size: 12)).foregroundStyle(Theme.accent).padding(.top, 10)
                    }
                }
                .padding(14)
            }
            .background(dots)
            if let n = sel {
                Rectangle().fill(Theme.border).frame(height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    Text("SELECTED NODE").font(Theme.mono(10, weight: .medium)).tracking(1.5).foregroundStyle(Theme.textTertiary)
                    Text(n.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(n.plan.isEmpty ? "No plan text yet." : n.plan).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(3)
                    if !n.acceptance.isEmpty {
                        Text("Acceptance: " + n.acceptance).font(.system(size: 12)).foregroundStyle(Theme.textTertiary).lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        pill("+ Condition via Stella") {
                            ask("For the \"\(g.title)\" graph, help me add a condition to the node \"\(n.title)\". Ask me what evidence should trigger it.")
                        }
                        pill("Challenge") {
                            ask("Challenge the node \"\(n.title)\" in the \"\(g.title)\" graph. What assumptions could be wrong, and what would falsify it?")
                        }
                    }.padding(.top, 4)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func nodeCard(_ n: NetRunnerGraphNode) -> some View {
        let on = n.id == selectedNode
        let stroke: Color = on ? Theme.accent : n.kind == .start ? Theme.accentGreen.opacity(0.7) : Theme.border
        return Button { selectedNode = on ? nil : n.id } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(n.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Text("\(n.role.rawValue) · \(n.state.rawValue)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: 240, alignment: .leading)
            .padding(12)
            .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(stroke, style: StrokeStyle(lineWidth: 1, dash: n.kind == .end ? [4, 3] : [])))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(n.title), \(n.kind.rawValue), \(n.state.rawValue)")
    }

    private func pill(_ t: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12).frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
        }.buttonStyle(.plain)
    }

    private var dots: some View {
        Canvas { ctx, size in
            var y: CGFloat = 8
            while y < size.height {
                var x: CGFloat = 8
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.2, height: 1.2)), with: .color(Theme.border))
                    x += 14
                }
                y += 14
            }
        }
    }

    private func ask(_ text: String) {
        NotificationCenter.default.post(name: .nrSendPrompt, object: nil, userInfo: ["text": text])
    }
}

// MARK: - Stella opening briefing (Human Node, local evidence only)

struct StellaBriefingView: View {
    let engine: AgentEngine
    let onPrompt: (String) -> Void
    let onOpenModels: () -> Void

    @StateObject private var probe = LockTerminalProbe()
    @StateObject private var work = NRWorkspaceModel()

    private var previous: Date? { UserDefaults.standard.object(forKey: "netrunner.lock.previousUnlockAt") as? Date }
    private var offline: Bool { probe.networkLine.value.contains("OFFLINE") }
    private var lastConversation: ChatSessionSummary? {
        engine.sessionStore.sessionSummaries
            .filter { $0.id != engine.sessionStore.currentSessionID }
            .max(by: { $0.updatedAt < $1.updatedAt })
    }
    private var modelName: String { engine.catalog.selectedModel.displayName }
    private var modelInstalled: Bool { engine.modelCanLoad(engine.catalog.selectedModel.id) }

    private var opening: String {
        var parts: [String] = []
        if let p = previous { parts.append("Welcome back. Your last session was \(LockTerminalProbe.ago(p).lowercased()).") }
        else { parts.append("Welcome to NetRunner.") }
        if !modelInstalled {
            parts.append("I can't think offline yet: \(modelName) isn't on this phone. That's the first thing to fix.")
        } else if work.graphs.isEmpty {
            parts.append("There are no plans on this device yet. Tell me an objective and I'll help you define where we're starting and what done looks like.")
        } else {
            parts.append("I have \(work.graphs.count) local plan\(work.graphs.count == 1 ? "" : "s"). Nothing has been dispatched.")
        }
        parts.append("No ARC feed is linked, so I can only speak to what's on this phone.")
        return parts.joined(separator: " ")
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Where should we focus?")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.bottom, 18)
                Text("STELLA").font(Theme.mono(10, weight: .medium)).tracking(1.5)
                    .foregroundStyle(Theme.textTertiary).padding(.bottom, 6)
                Text(opening)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 18)

                VStack(spacing: 0) {
                    cardRow(title: "Human Node · briefing", status: nil, color: Theme.textPrimary, header: true)
                    line
                    Button(action: modelInstalled ? {} : onOpenModels) {
                        cardRow(title: modelName,
                                status: engine.isModelLoaded ? "Ready" : modelInstalled ? "Loading" : "Download",
                                color: engine.isModelLoaded ? Theme.accentGreen : modelInstalled ? Theme.warning : Theme.accent)
                    }.buttonStyle(.plain).disabled(modelInstalled)
                    line
                    cardRow(title: "Network", status: offline ? "Air-gapped" : "Connected",
                            color: Theme.textSecondary)
                    line
                    cardRow(title: "Local plans", status: work.graphs.isEmpty ? "None" : "\(work.graphs.count) draft\(work.graphs.count == 1 ? "" : "s")",
                            color: work.graphs.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                    if let last = lastConversation {
                        line
                        Button { engine.loadSession(id: last.id) } label: {
                            cardRow(title: last.title, status: "Resume", color: Theme.warning)
                        }.buttonStyle(.plain)
                    }
                    line
                    cardRow(title: "ARC", status: "Not linked", color: Theme.textTertiary)
                }
                .background(Theme.bgElevated)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(spacing: 8) {
                    suggestion("Help me define an objective: where we are and what done looks like")
                    suggestion("Challenge my plan for today")
                    suggestion("Check this phone's storage, battery and network")
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            probe.start(biometryMethod: "", biometryMessage: "")
            await work.reload()
        }
        .onDisappear { probe.stop() }
    }

    private var line: some View { Rectangle().fill(Theme.border).frame(height: 1) }

    private func cardRow(title: String, status: String?, color: Color, header: Bool = false) -> some View {
        HStack {
            Text(title).font(.system(size: 15, weight: header ? .semibold : .regular))
                .foregroundStyle(Theme.textPrimary).lineLimit(1)
            Spacer(minLength: 12)
            if let status { Text(status).font(.system(size: 15)).foregroundStyle(color) }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
    }

    private func suggestion(_ text: String) -> some View {
        Button { onPrompt(text) } label: {
            HStack {
                Text(text).font(.system(size: 15)).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
