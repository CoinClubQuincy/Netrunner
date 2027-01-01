import Foundation
import SwiftUI
import UIKit

// Cyberdeck Map: the Obsidian-style web model and its canvas view.
// Moved out of NetRunnerRoot.swift unchanged (Duo workstation refactor).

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
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("map.inspector")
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
