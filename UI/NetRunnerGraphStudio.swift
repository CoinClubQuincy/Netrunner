import SwiftUI
import Foundation

// Local drafts only. Nothing in this view dispatches remote agents or executes a node.
@MainActor
struct NetRunnerGraphStudio: View {
    @Environment(\.dismiss) private var dismiss
    @State private var graphs: [NetRunnerGoalGraph] = []
    @State private var graphID: UUID?
    @State private var selected: UUID?
    @State private var linkTarget: UUID?
    @State private var linkCondition: NetRunnerGraphCondition = .advance
    @State private var message = ""
    @State private var loaded = false

    private var index: Int? { graphs.firstIndex { $0.id == graphID } }
    private var graph: NetRunnerGoalGraph? { index.map { graphs[$0] } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Starting conditions → adaptive plans → verified end conditions")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Picker("Graph", selection: $graphID) {
                            Text("Select").tag(UUID?.none)
                            ForEach(graphs) { Text($0.title).tag(Optional($0.id)) }
                        }
                        Button("New graph") { addGraph() }.disabled(!loaded || graphs.count >= 24)
                    }
                    if let i = index {
                        NRSpokenField("Graph title", text: $graphs[i].title)
                        NetRunnerGraphCanvas(graph: graphs[i], selected: selected) { selected = $0; linkTarget = nil }
                        HStack {
                            Button("Add middle plan") { addNode(parent: nil) }
                            Button("Save graph") { save() }
                        }.buttonStyle(.bordered)
                        if let n = graphs[i].nodes.firstIndex(where: { $0.id == selected }) {
                            editor(graphIndex: i, nodeIndex: n)
                        }
                        Text("Links").font(.headline)
                        ForEach(graphs[i].edges) { edge in
                            HStack {
                                Text(nodeTitle(edge.from) + " → " + nodeTitle(edge.to) + " · " + edge.condition.rawValue)
                                    .font(.caption)
                                Spacer()
                                Button(role: .destructive) { graphs[i].edges.removeAll { $0.id == edge.id } } label: {
                                    Image(systemName: "trash")
                                }.accessibilityLabel("Remove link")
                            }
                        }
                    }
                    if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
                    Text("Local planning draft. Saving or marking a node accepted does not execute work or verify an outcome.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding()
            }
            .navigationTitle("Graph Studio")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .task { await load() }
        .onChange(of: graphID) { _, _ in selected = nil; linkTarget = nil }
    }

    private func editor(graphIndex i: Int, nodeIndex n: Int) -> some View {
        let node = graphs[i].nodes[n]
        return VStack(alignment: .leading, spacing: 10) {
            Text(node.kind.rawValue.capitalized + " plan").font(.headline)
            NRSpokenField("Node title", text: $graphs[i].nodes[n].title)
            Text("Plan / current conditions").font(.caption)
            NRSpokenField("Plan", text: $graphs[i].nodes[n].plan, multiline: true).frame(minHeight: 90).border(.secondary.opacity(0.3))
            Text("Acceptance criteria / evidence required").font(.caption)
            NRSpokenField("Done when", text: $graphs[i].nodes[n].acceptance, multiline: true).frame(minHeight: 90).border(.secondary.opacity(0.3))
            Picker("Assigned role", selection: $graphs[i].nodes[n].role) {
                ForEach(NetRunnerGraphRole.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Picker("Manual status", selection: $graphs[i].nodes[n].state) {
                ForEach(NetRunnerGraphState.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            if node.kind == .middle {
                Button("Add nested middle plan") { addNode(parent: node.id) }
                Button("Remove middle plan", role: .destructive) {
                    do { try graphs[i].removeNode(node.id); selected = nil }
                    catch { message = error.localizedDescription }
                }
            }
            Picker("Connect to", selection: $linkTarget) {
                Text("Choose node").tag(UUID?.none)
                ForEach(graphs[i].nodes) { Text($0.title).tag(Optional($0.id)) }
            }
            Picker("Condition", selection: $linkCondition) {
                ForEach(NetRunnerGraphCondition.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Button("Add directed link") {
                guard let target = linkTarget else { return }
                var candidate = graphs[i]
                candidate.edges.append(.init(from: node.id, to: target, condition: linkCondition))
                do { try candidate.validate(); graphs[i] = candidate; message = "" }
                catch { message = error.localizedDescription }
            }.disabled(linkTarget == nil)
        }.padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func nodeTitle(_ id: UUID) -> String { graph?.nodes.first { $0.id == id }?.title ?? "Unknown" }
    private func addGraph() {
        guard loaded, graphs.count < 24 else { return }
        let item = NetRunnerGoalGraph.initial()
        graphs.append(item)
        graphID = item.id
    }
    private func addNode(parent: UUID?) {
        guard let i = index, graphs[i].nodes.count < 32 else { message = "Node limit reached."; return }
        let node = NetRunnerGraphNode(kind: .middle, title: "Middle plan", role: .executor, parent: parent)
        graphs[i].nodes.append(node)
        selected = node.id
        linkTarget = nil
    }
    private func url() throws -> URL {
        var dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("NetRunnerGraphs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir.appendingPathComponent("graphs.json")
    }
    private func load() async {
        guard !loaded else { return }
        do {
            let ticket = try await StellaAppLock.sessionTicket()
            let file = try url()
            if FileManager.default.fileExists(atPath: file.path) {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data()
                guard data.count <= 8 * 1024 * 1024 else { throw NetRunnerGoalGraph.Invalid.graph }
                let stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
                guard stored.count <= 24, Set(stored.map(\.id)).count == stored.count else { throw NetRunnerGoalGraph.Invalid.graph }
                try stored.forEach { try $0.validate() }
                try await StellaAppLock.validateTicket(ticket)
                graphs = stored
            }
            loaded = true
            if graphs.isEmpty { addGraph() } else { graphID = graphs.first?.id }
        } catch { message = "Unable to load graph store: " + error.localizedDescription }
    }
    private func save() {
        Task {
            do {
                let ticket = try await StellaAppLock.sessionTicket()
                guard loaded, graphs.count <= 24 else { throw NetRunnerGoalGraph.Invalid.graph }
                try graphs.forEach { try $0.validate() }
                let data = try JSONEncoder().encode(graphs)
                guard data.count <= 8 * 1024 * 1024 else { throw NetRunnerGoalGraph.Invalid.graph }
                try await StellaAppLock.validateTicket(ticket)
                try data.write(to: url(), options: [.atomic, .completeFileProtection])
                message = "Saved local graph drafts."
            } catch { message = error.localizedDescription }
        }
    }
}

private struct NetRunnerGraphCanvas: View {
    let graph: NetRunnerGoalGraph
    let selected: UUID?
    let select: (UUID) -> Void

    var body: some View {
        let extent = CGFloat(max(340, graph.nodes.count * 32))
        ScrollView([.horizontal, .vertical]) {
            ZStack {
                Canvas { context, size in
                    let points = positions(size)
                    for edge in graph.edges {
                        guard let a = points[edge.from], let b = points[edge.to] else { continue }
                        let color: Color = edge.condition == .failure ? .orange : edge.condition == .success ? .green : .secondary
                        if edge.from == edge.to {
                            let rect = CGRect(x: a.x - 25, y: a.y - 48, width: 50, height: 50)
                            context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.5)
                        } else {
                            let dx = b.x - a.x, dy = b.y - a.y
                            let length = max(1, hypot(dx, dy))
                            let ux = dx / length, uy = dy / length
                            let start = CGPoint(x: a.x + ux * 27, y: a.y + uy * 27)
                            let end = CGPoint(x: b.x - ux * 30, y: b.y - uy * 30)
                            var p = Path(); p.move(to: start); p.addLine(to: end)
                            p.move(to: CGPoint(x: end.x - ux * 8 - uy * 4, y: end.y - uy * 8 + ux * 4))
                            p.addLine(to: end)
                            p.addLine(to: CGPoint(x: end.x - ux * 8 + uy * 4, y: end.y - uy * 8 - ux * 4))
                            context.stroke(p, with: .color(color), lineWidth: 1.5)
                        }
                    }
                }
                ForEach(graph.nodes) { node in
                    let p = positions(CGSize(width: extent, height: extent))[node.id] ?? .zero
                    Button { select(node.id) } label: {
                        VStack(spacing: 2) {
                            Text(node.title).font(.caption2.bold()).lineLimit(2)
                            Text(node.role.rawValue).font(.system(size: 9))
                        }.padding(5).frame(width: 82, height: 49)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(node.id == selected ? Color.accentColor : Color.secondary, lineWidth: node.id == selected ? 2 : 1))
                    }.buttonStyle(.plain).position(p).accessibilityLabel(node.title + ", " + node.kind.rawValue)
                }
            }.frame(width: extent, height: extent)
        }.frame(height: min(extent, 440))
    }

    private func positions(_ size: CGSize) -> [UUID: CGPoint] {
        let radius = max(20, min(size.width, size.height) / 2 - 50)
        return Dictionary(uniqueKeysWithValues: graph.nodes.enumerated().map { i, node in
            let angle = Double(i) * 2 * Double.pi / Double(max(1, graph.nodes.count)) - Double.pi / 2
            return (node.id, CGPoint(x: size.width / 2 + radius * CGFloat(cos(angle)),
                                     y: size.height / 2 + radius * CGFloat(sin(angle))))
        })
    }
}
