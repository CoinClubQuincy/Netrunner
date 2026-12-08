import Foundation
import SwiftUI
import UIKit

// One Multi-Terminal pane (terminal or map) and its session transcript.
// Moved out of NetRunnerRoot.swift (Duo workstation refactor); per-terminal Stop and voice live here.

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
    /// This terminal's own voice channel (NRSpeech field id). Derived from the session, so the
    /// same terminal keeps its channel when a fold or unfold rebuilds this view mid-capture.
    private var voiceField: UUID { NRTerminalVoice.fieldID(for: source.id) }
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
        let address = NRVoiceAddress(sourceID: source.id, title: headerTitle, subtitle: headerSubtitle)
        guard let text = NRTerminalVoice.reviewLine(spoken, to: address) else { return }
        NotificationCenter.default.post(name: .nrReviewDraft, object: nil,
                                        userInfo: [NRTerminalVoice.textKey: text, NRTerminalVoice.targetKey: source.id])
    }

    /// Stops only this terminal's own work (NRTerminalStop, unit tested).
    private func stopThisTerminal() {
        let work: NRTerminalStop.Work
        switch source {
        case .agent(let a): work = .agent(a.id)
        case .session(let session): work = .conversation(session.id)
        case .observation(let run): work = .observation(run.id)
        default: work = .none
        }
        if case .observation(let runID) = work {
            // The plan store applies the same rule against the run actually in progress.
            Task {
                guard let ticket = try? StellaAppLock.sessionTicket() else { return }
                _ = try? await StellaPlanStore.shared.requestStop(session: ticket, run: runID)
            }
            return
        }
        switch NRTerminalStop.action(for: work, currentConversation: engine.sessionStore.currentSessionID,
                                     activeObservation: nil) {
        case .stopAgent(let id): agents.stop(id)
        case .cancelStellaReply: engine.cancelActiveGeneration()
        case .stopObservation, .nothing: break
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
