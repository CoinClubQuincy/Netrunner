import Foundation
import SwiftUI
import UIKit

// Cyberdeck Board: plan cards in status columns, voice card edits and the build grant sheet.
// Moved out of NetRunnerRoot.swift unchanged (Duo workstation refactor).

struct NRPlanBoard: View {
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
            Button {
                NRPerf.mark("board.card_tap")
                openNode(planID, node.id)
            } label: {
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
            .accessibilityIdentifier("board.card")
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
