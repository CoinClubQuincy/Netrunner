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
    static let nrOpenSettings = Notification.Name("netrunner.openSettings")
    static let nrOpenModels = Notification.Name("netrunner.openModels")
    static let nrOpenModelSwitcher = Notification.Name("netrunner.openModelSwitcher")
    static let nrOpenGraphStudio = Notification.Name("netrunner.openGraphStudio")
    static let nrOpenDrawer = Notification.Name("netrunner.openDrawer")
    static let nrOpenQuickhack = Notification.Name("netrunner.openQuickhack")
    static let nrNewSession = Notification.Name("netrunner.newSession")
    static let nrSendPrompt = Notification.Name("netrunner.sendPrompt")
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
        case .map: return "Cyberdeck Map"
        }
    }
}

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
        case .device: return "iPhone"
        case .graph(let g): return g.title
        case .empty: return "Empty"
        }
    }
    var agent: String {
        switch self {
        case .device: return "Stella · local"
        case .graph: return "Plan draft"
        case .empty: return "No session linked"
        }
    }
}

@MainActor
final class NRWorkspaceModel: ObservableObject {
    @Published var graphs: [NetRunnerGoalGraph] = []
    @Published var paneView: [String: Bool] = [:]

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
            guard data.count <= 8 * 1024 * 1024 else { return }
            let stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
            try stored.forEach { try $0.validate() }
            try StellaAppLock.validateTicket(ticket)
            graphs = Array(stored.prefix(24))
        } catch {
            graphs = []
        }
    }

    func sources(count: Int) -> [NRPaneSource] {
        var out: [NRPaneSource] = graphs.map { .graph($0) } + [.device]
        out = Array(out.prefix(count))
        var n = 0
        while out.count < count { out.append(.empty(n)); n += 1 }
        return out
    }
}

// MARK: - Root

struct NetRunnerRoot: View {
    @State private var mode: NRMode = .stella
    @State private var showDrawer = false
    @State private var showQuickhack = false
    @State private var paneCount = 3
    @State private var phonePage = 0 // 0 = Stella, 1 = columns
    @State private var expanded: String?
    @AppStorage("netrunner.quickhack.enabled") private var quickhackEnabled = false
    @StateObject private var workspace = NRWorkspaceModel()

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            VStack(spacing: 0) {
                if mode != .stella { workBar(wide: wide) }
                content(width: geo.size.width, wide: wide)
            }
            .background(Theme.bg.ignoresSafeArea())
        }
        .overlay { drawerOverlay }
        .fullScreenCover(isPresented: $showQuickhack) { NRQuickhackView() }
        .task { await workspace.reload() }
        .onChange(of: mode) { _, _ in Task { await workspace.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenDrawer)) { _ in showDrawer = true }
        .onReceive(NotificationCenter.default.publisher(for: .nrOpenQuickhack)) { _ in if quickhackEnabled { showQuickhack = true } }
        .onReceive(NotificationCenter.default.publisher(for: .nrSendPrompt)) { _ in phonePage = 0 }
        .environment(\.nrShowsChatHeader, mode == .stella)
        #if DEBUG
        .task { await NRSnapshotTour.runIfRequested(setMode: { setMode($0) }, setPage: { phonePage = $0 }) }
        #endif
    }

    private func workBar(wide: Bool) -> some View {
        HStack(spacing: 2) {
            iconButton("line.3.horizontal", "Open navigation") { showDrawer = true }
            Text(mode.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if !wide {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { phonePage = phonePage == 0 ? 1 : 0 }
                } label: {
                    Text(phonePage == 0 ? "Columns" : "Stella")
                        .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10).frame(height: 44)
                }.buttonStyle(.plain)
            }
            Menu {
                Picker("Columns", selection: $paneCount) {
                    ForEach(2...4, id: \.self) { Text("\($0) columns").tag($0) }
                }
            } label: {
                Image(systemName: "square.split.2x1")
                    .font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Number of columns")
        }
        .padding(.leading, 4).padding(.trailing, 6)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17)).foregroundStyle(Theme.textPrimary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    // One ContentView for the whole session; only its frame changes.
    @ViewBuilder
    private func content(width: CGFloat, wide: Bool) -> some View {
        let chatVisible = mode == .stella || wide || phonePage == 0
        let panesVisible = mode != .stella && (wide || phonePage == 1)
        let chatWidth: CGFloat = mode == .stella || !wide ? width : min(360, width * 0.3)
        HStack(spacing: 0) {
            ContentView()
                .frame(width: chatVisible ? chatWidth : 0)
                .opacity(chatVisible ? 1 : 0)
                .clipped()
                .allowsHitTesting(chatVisible)
                .accessibilityHidden(!chatVisible)
            if panesVisible {
                if wide { Rectangle().fill(Theme.border).frame(width: 1) }
                panes(wide: wide)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func panes(wide: Bool) -> some View {
        let all = workspace.sources(count: paneCount)
        let sources = expanded.flatMap { id in all.filter { $0.id == id } }.flatMap { $0.isEmpty ? nil : $0 } ?? all
        if wide || sources.count == 1 {
            HStack(spacing: 0) {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                    column(s, i).frame(maxWidth: .infinity)
                }
            }
        } else {
            TabView {
                ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in column(s, i) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    private func column(_ s: NRPaneSource, _ i: Int) -> some View {
        NRPane(source: s,
               showsMap: Binding(get: { workspace.paneView[s.id] ?? (mode == .map) },
                                 set: { workspace.paneView[s.id] = $0 }),
               isExpanded: expanded == s.id,
               toggleExpand: { withAnimation(.easeOut(duration: 0.2)) { expanded = expanded == s.id ? nil : s.id } })
    }

    private func setMode(_ m: NRMode) {
        mode = m
        expanded = nil
        phonePage = m == .stella ? 0 : 1
        for s in workspace.sources(count: paneCount) { workspace.paneView[s.id] = (m == .map) }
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
            row("Multi-Terminal", on: mode == .multi) { setMode(.multi) }
            row("Cyberdeck Map", on: mode == .map) { setMode(.map) }
            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 12)
            row("History", on: false) { post(.nrOpenHistory) }
            row("Settings", on: false) { post(.nrOpenSettings) }
            if quickhackEnabled { row("Quickhack", on: false) { showQuickhack = true } }
            Spacer()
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
    }

    private func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }
}

// MARK: - Column (terminal or map)

struct NRPane: View {
    let source: NRPaneSource
    @Binding var showsMap: Bool
    var isExpanded: Bool = false
    var toggleExpand: () -> Void = {}
    @StateObject private var probe = LockTerminalProbe()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: toggleExpand) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(source.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Text(source.agent)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(source.title), \(isExpanded ? "collapse" : "expand")")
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
            if showsMap { mapBody } else { terminal }
        }
        .background(Theme.bg)
        .task { if case .device = source { probe.start(biometryMethod: "", biometryMessage: "") } }
        .onDisappear { probe.stop() }
    }

    private var lines: [(String, Color)] {
        switch source {
        case .device:
            var l: [(String, Color)] = [("$ status", Theme.textPrimary)]
            for s in [probe.networkLine] + probe.lines where !["arc", "feed", "bio"].contains(s.id) {
                l.append(("\(s.label.lowercased())  \(s.value.lowercased())",
                          s.level == .warn ? Theme.warning : s.level == .fail ? Theme.accent : Theme.textSecondary))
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
        case .empty:
            return [("no session", Theme.textTertiary),
                    ("link a Claude Code, ChatGPT or ARC session in Settings", Theme.textTertiary)]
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
        if case .graph(let g) = source {
            NRWebGraph(graph: g)
        } else {
            Text("No plan yet. Ask Stella to draft one.")
                .font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Cyberdeck Map (web graph)

struct NRWebGraph: View {
    let graph: NetRunnerGoalGraph

    private struct GNode: Identifiable { let id: UUID; let title: String; let kind: Kind; let node: NetRunnerGraphNode? }
    private enum Kind { case objective, start, middle, sub, end }
    private struct GEdge { let a: UUID; let b: UUID; let style: Style }
    private enum Style { case link, execution, conditional, feedback }

    @State private var pos: [UUID: CGPoint] = [:]
    @State private var dragOrigin: [UUID: CGPoint] = [:]
    @State private var selected: UUID?
    @State private var collapsed: Set<UUID> = []
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero

    private var objectiveID: UUID { graph.id }

    private var allNodes: [GNode] {
        var n = [GNode(id: objectiveID, title: graph.title, kind: .objective, node: nil)]
        for g in graph.nodes {
            let k: Kind = g.kind == .start ? .start : g.kind == .end ? .end : (g.parent == nil ? .middle : .sub)
            n.append(GNode(id: g.id, title: g.title, kind: k, node: g))
        }
        return n
    }

    private var hidden: Set<UUID> {
        var h = Set<UUID>()
        var frontier = collapsed
        while !frontier.isEmpty {
            let kids = Set(graph.nodes.filter { $0.parent.map(frontier.contains) ?? false }.map(\.id))
            frontier = kids.subtracting(h); h.formUnion(kids)
        }
        return h
    }

    private var allEdges: [GEdge] {
        var e: [GEdge] = []
        for g in graph.nodes {
            e.append(GEdge(a: g.parent ?? objectiveID, b: g.id, style: .link))
        }
        for x in graph.edges {
            let s: Style
            switch x.condition {
            case .advance: s = .execution
            case .dependency: s = .link
            case .success: s = .conditional
            case .failure, .reassess: s = .feedback
            }
            e.append(GEdge(a: x.from, b: x.to, style: s))
        }
        return e
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let hide = hidden
            let nodes = allNodes.filter { !hide.contains($0.id) }
            let edges = allEdges.filter { !hide.contains($0.a) && !hide.contains($0.b) }
            ZStack {
                Theme.bg
                    .contentShape(Rectangle())
                    .onTapGesture { selected = nil }
                Canvas { ctx, _ in
                    for e in edges {
                        guard let a = screen(pos[e.a], size), let b = screen(pos[e.b], size) else { continue }
                        var p = Path(); p.move(to: a)
                        if e.style == .feedback {
                            let m = CGPoint(x: (a.x + b.x) / 2 + (b.y - a.y) * 0.3, y: (a.y + b.y) / 2 - (b.x - a.x) * 0.3)
                            p.addQuadCurve(to: b, control: m)
                        } else { p.addLine(to: b) }
                        let on = selected == e.a || selected == e.b
                        let color: Color = e.style == .feedback ? Theme.accent : e.style == .conditional ? Theme.warning : Theme.textSecondary
                        let dash: [CGFloat] = e.style == .conditional ? [3, 3] : []
                        ctx.stroke(p, with: .color(color.opacity(on ? 0.9 : (e.style == .link ? 0.25 : 0.5))),
                                   style: StrokeStyle(lineWidth: on ? 1.2 : 0.8, dash: dash))
                    }
                }
                .allowsHitTesting(false)
                ForEach(nodes) { n in
                    if let p = screen(pos[n.id], size) { nodeView(n).position(p) }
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
            .overlay(alignment: .bottom) { inspector }
            .onAppear { if pos.isEmpty { pos = layout(size) } }
            .onChange(of: graph) { _, _ in pos = layout(size) }
            .clipped()
        }
    }

    private func screen(_ p: CGPoint?, _ size: CGSize) -> CGPoint? {
        guard let p else { return nil }
        return CGPoint(x: size.width / 2 + p.x * scale + pan.width, y: size.height / 2 + p.y * scale + pan.height)
    }

    private func radius(_ k: Kind) -> CGFloat {
        switch k { case .objective: return 9; case .middle: return 6; case .start, .end: return 5.5; case .sub: return 4 }
    }

    private func color(_ n: GNode) -> Color {
        if n.node?.state == .blocked || n.node?.state == .rejected { return Theme.warning }
        if n.node?.state == .accepted { return Theme.accentGreen }
        switch n.kind {
        case .objective, .end: return Theme.textPrimary
        case .start: return Theme.accentGreen.opacity(0.85)
        case .middle: return Theme.textSecondary
        case .sub: return Theme.textTertiary
        }
    }

    private func nodeView(_ n: GNode) -> some View {
        let r = radius(n.kind)
        let on = selected == n.id
        let hasKids = graph.nodes.contains { $0.parent == n.id }
        return VStack(spacing: 4) {
            ZStack {
                if n.kind == .end {
                    Circle().strokeBorder(color(n), lineWidth: 1.2).frame(width: r * 2, height: r * 2)
                } else {
                    Circle().fill(color(n)).frame(width: r * 2, height: r * 2)
                }
                if on { Circle().strokeBorder(Theme.accent, lineWidth: 1.2).frame(width: r * 2 + 8, height: r * 2 + 8) }
                if collapsed.contains(n.id) {
                    Circle().strokeBorder(Theme.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: r * 2 + 8, height: r * 2 + 8)
                }
            }
            Text(n.title)
                .font(.system(size: n.kind == .objective ? 12 : 10, weight: n.kind == .objective ? .semibold : .regular))
                .foregroundStyle(on || n.kind == .objective ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1).fixedSize()
        }
        .padding(10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard hasKids else { return }
            if collapsed.contains(n.id) { collapsed.remove(n.id) } else { collapsed.insert(n.id) }
        }
        .onTapGesture { selected = n.id }
        .highPriorityGesture(DragGesture(minimumDistance: 6)
            .onChanged { v in
                guard n.kind != .objective else { return }
                let origin = dragOrigin[n.id] ?? pos[n.id] ?? .zero
                dragOrigin[n.id] = origin
                pos[n.id] = CGPoint(x: origin.x + v.translation.width / scale, y: origin.y + v.translation.height / scale)
            }
            .onEnded { _ in dragOrigin[n.id] = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n.title), \(n.node?.state.rawValue ?? "objective")")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var inspector: some View {
        if let id = selected, let n = allNodes.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(kindLabel(n)).font(Theme.mono(10, weight: .medium)).tracking(1.4).foregroundStyle(Theme.textTertiary)
                Text(n.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                if let g = n.node {
                    if !g.plan.isEmpty { Text(g.plan).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(3) }
                    if !g.acceptance.isEmpty { Text("Done when: " + g.acceptance).font(.system(size: 12)).foregroundStyle(Theme.textTertiary).lineLimit(2) }
                }
                HStack(spacing: 18) {
                    link("Challenge") { ask("Challenge \"\(n.title)\" in the \(graph.title) plan. What could be wrong, and what would prove it?") }
                    link("Revise with Stella") { ask("Help me revise \"\(n.title)\" in the \(graph.title) plan. Ask me what should change.") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.bgElevated)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
    }

    private func kindLabel(_ n: GNode) -> String {
        let k: String
        switch n.kind {
        case .objective: k = "OBJECTIVE"
        case .start: k = "STARTING CONDITION"
        case .middle: k = "PLAN"
        case .sub: k = "SUBPLAN"
        case .end: k = "END CONDITION"
        }
        return n.node.map { "\(k) · \($0.state.rawValue.uppercased())" } ?? k
    }

    private func link(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent).frame(height: 36) }
            .buttonStyle(.plain)
    }

    private func ask(_ text: String) {
        NotificationCenter.default.post(name: .nrSendPrompt, object: nil, userInfo: ["text": text])
    }

    /// Deterministic force-directed layout, origin at the canvas center.
    private func layout(_ size: CGSize) -> [UUID: CGPoint] {
        let nodes = allNodes
        let edges = allEdges
        let span = max(120, min(size.width, size.height) * 0.36)
        var p: [UUID: CGPoint] = [:]
        for (i, n) in nodes.enumerated() {
            if n.kind == .objective { p[n.id] = .zero; continue }
            let a = Double(i) * 2.399963
            let r = span * CGFloat(0.35 + 0.65 * Double(i) / Double(max(1, nodes.count)))
            p[n.id] = CGPoint(x: CGFloat(cos(a)) * r, y: CGFloat(sin(a)) * r)
        }
        let ideal = span * 0.42
        for _ in 0..<260 {
            var f: [UUID: CGPoint] = [:]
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
            for n in nodes where n.kind != .objective {
                var q = p[n.id]!
                let fv = f[n.id] ?? .zero
                q.x += max(-5, min(5, fv.x - q.x * 0.01))
                q.y += max(-5, min(5, fv.y - q.y * 0.01))
                p[n.id] = q
            }
        }
        return p
    }
}

// MARK: - Stella's opening (Human Node, local evidence only)

struct StellaBriefingView: View {
    let engine: AgentEngine
    let onPrompt: (String) -> Void
    let onOpenModels: () -> Void
    @StateObject private var work = NRWorkspaceModel()

    private var previous: Date? { UserDefaults.standard.object(forKey: "netrunner.lock.previousUnlockAt") as? Date }
    private var modelInstalled: Bool { engine.modelCanLoad(engine.catalog.selectedModel.id) }
    private var lastConversation: ChatSessionSummary? {
        engine.sessionStore.sessionSummaries
            .filter { $0.id != engine.sessionStore.currentSessionID }
            .max(by: { $0.updatedAt < $1.updatedAt })
    }

    private var heading: String { previous == nil ? "Hi, I'm Stella." : "Welcome back." }

    private var update: String {
        if !modelInstalled { return "I can't think on this iPhone yet because my model isn't downloaded." }
        var parts: [String] = []
        if !work.graphs.isEmpty {
            parts.append("You have \(work.graphs.count) plan\(work.graphs.count == 1 ? "" : "s") drafted. Nothing is running.")
        }
        if let last = lastConversation { parts.append("We last talked about \u{201C}\(last.title)\u{201D}.") }
        if parts.isEmpty { parts.append("Nothing new has reached me. No projects are linked yet.") }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(heading)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(update)
                .font(.system(size: 17))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            if !modelInstalled {
                Button(action: onOpenModels) {
                    Text("Download model").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.accent)
                }.buttonStyle(.plain)
            } else {
                Text("What should we focus on?")
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.textPrimary)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.top, 48)
        .frame(maxWidth: 680, alignment: .leading)
        .frame(maxWidth: .infinity)
        .task { await work.reload() }
    }
}

// MARK: - Settings (native list)

struct NRSettingsView: View {
    @Bindable var engine: AgentEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage("netrunner.quickhack.enabled") private var quickhackEnabled = false
    @State private var authMessage = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Intelligence & Models") { NRIntelligenceSettings(engine: engine) }
                    NavigationLink("Memory & Knowledge") { NRMemorySettings(engine: engine, close: { dismiss() }) }
                    NavigationLink("Voice & Accessibility") { NRVoiceSettings(engine: engine) }
                }
                Section {
                    NavigationLink("ARC & Cloud") { RemoteMacSettingsView(engine: engine) }
                    NavigationLink("Accounts & Integrations") { SkillsManagerView(engine: engine) }
                    NavigationLink("Devices & Hardware") { NRDevicesSettings() }
                }
                Section {
                    NavigationLink("Privacy & Security") { NRPrivacySettings(close: { dismiss() }) }
                    Toggle("Quickhack Mode", isOn: Binding(get: { quickhackEnabled }, set: setQuickhack))
                        .tint(Theme.accent)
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
    let close: () -> Void
    var body: some View {
        List {
            Section {
                LabeledContent("Conversations", value: "\(engine.sessionStore.sessionSummaries.count)")
                Button("Open history") {
                    close()
                    NotificationCenter.default.post(name: .nrOpenHistory, object: nil)
                }
                Button("Plan drafts") {
                    close()
                    NotificationCenter.default.post(name: .nrOpenGraphStudio, object: nil)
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
    /// Launch with `-nrSnapshotTour YES`. After the owner unlocks with Face ID, captures
    /// each screen to Documents/nr-snapshots/*.png for `devicectl device copy from`.
    @MainActor
    static func runIfRequested(setMode: @escaping (NRMode) -> Void, setPage: @escaping (Int) -> Void) async {
        guard UserDefaults.standard.bool(forKey: "nrSnapshotTour") else { return }
        while !StellaAppLock.shared.unlocked { try? await Task.sleep(nanoseconds: 300_000_000) }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nr-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func shot(_ name: String) async {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                  let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else { return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? image.pngData()?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        await shot("1-stella")
        setMode(.multi); await shot("2-multi-columns")
        setPage(0); await shot("3-multi-stella")
        setMode(.map); await shot("4-map")
        setMode(.stella)
        NotificationCenter.default.post(name: .nrOpenSettings, object: nil); await shot("5-settings")
    }
}
#endif
