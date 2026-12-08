import Foundation
import SwiftUI
import UIKit

// MARK: - Foldable ("Duo") layout support
//
// NetRunnerRoot owns one NRDuoLayoutState above the compact/expanded switch. It holds only
// geometry preferences (divider positions, the Multi-Terminal arrangement) and the current
// layout mode. Conversations, generations, agent sessions, plans and runs stay in their own
// stores (AgentEngine, NetRunnerAgentSessionStore, NetRunnerRunStore), which never depend on
// the layout. The pure rules are in NRAdaptiveLayout.swift (unit tested).

@MainActor
final class NRDuoLayoutState: ObservableObject {
    static let arrangementKey = "nr.duo.terminalArrangement.v1"
    static let stellaFractionKey = "nr.duo.stellaFraction"
    static let boardFractionKey = "nr.duo.cyberdeckBoardFraction"
    static let overrideKey = "nr.duo.layoutOverride"
    static let selectionsKey = "nr.duo.selections.v1"

    /// The layout in use. Also the hysteresis memory for the next measurement.
    @Published private(set) var mode: NRLayoutMode = .compact
    /// Compact <-> expanded switches since launch (diagnostics and continuity tests).
    @Published private(set) var switchCount = 0
    @Published var arrangement: NRTerminalArrangement
    @Published var stellaFraction: CGFloat
    /// Board share of the Cyberdeck workspace when Board and Map sit side by side.
    @Published var boardFraction: CGFloat

    // Workspace selections: kept across mode changes, fold/unfold and launches.
    /// The fullscreen (focused) pane per workspace ("multi", "map"); switching workspace never
    /// clears another workspace's focus.
    @Published var focus: [String: String] = [:] { didSet { saveSelections() } }
    @Published var directoryProjectID: UUID? { didSet { saveSelections() } }
    @Published var boardPlanID: UUID? { didSet { saveSelections() } }
    /// The workspace shown beside Stella when Stella itself is the selected mode.
    @Published var workspace: String = "multi" { didSet { saveSelections() } }

    private struct Selections: Codable {
        var focus: [String: String] = [:]
        var directoryProjectID: UUID?
        var boardPlanID: UUID?
        var workspace = "multi"
    }

    init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.arrangementKey),
           let saved = try? JSONDecoder().decode(NRTerminalArrangement.self, from: data) {
            arrangement = saved
        } else {
            arrangement = NRTerminalArrangement(count: 3)
        }
        let s = d.double(forKey: Self.stellaFractionKey)
        stellaFraction = s > 0 ? CGFloat(s) : NRAdaptiveLayout.defaultStellaFraction
        let b = d.double(forKey: Self.boardFractionKey)
        boardFraction = b > 0 ? CGFloat(b) : 0.5
        if let data = d.data(forKey: Self.selectionsKey),
           let saved = try? JSONDecoder().decode(Selections.self, from: data) {
            focus = saved.focus
            directoryProjectID = saved.directoryProjectID
            boardPlanID = saved.boardPlanID
            workspace = saved.workspace
        }
    }

    private func saveSelections() {
        let value = Selections(focus: focus, directoryProjectID: directoryProjectID, boardPlanID: boardPlanID,
                               workspace: workspace)
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: Self.selectionsKey) }
    }

    func noteMode(_ new: NRLayoutMode) {
        guard new != mode else { return }
        mode = new
        switchCount += 1
        NRPerf.mark("duo.layout", "\(new) switches=\(switchCount)")
    }

    /// Saved when a drag ends (not on every frame).
    func save() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(arrangement) { d.set(data, forKey: Self.arrangementKey) }
        d.set(Double(stellaFraction), forKey: Self.stellaFractionKey)
        d.set(Double(boardFraction), forKey: Self.boardFractionKey)
    }
}

/// Counts how many times a view's state was created. A @StateObject's initializer runs once per
/// view identity, so if a fold/unfold ever rebuilt Stella's conversation view (losing its draft,
/// recording and scroll state) the count would rise. Read by the diagnostics view and the
/// continuity UI test.
@MainActor
final class NRViewLifetime: ObservableObject {
    private(set) static var created: [String: Int] = [:]
    let name: String

    init(_ name: String) {
        self.name = name
        Self.created[name, default: 0] += 1
    }
}

// MARK: Dividers

/// The vertical 1 pt line between two columns with a 24 pt drag area. Double tap resets.
struct NRColumnDivider: View {
    let label: String
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    var onReset: () -> Void = {}
    @State private var dragging = false

    var body: some View {
        Rectangle()
            .fill(dragging ? Theme.textSecondary : Theme.border)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 24)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .onChanged { v in dragging = true; onDrag(v.translation.width) }
                            .onEnded { _ in dragging = false; onEnd() }
                    )
                    .onTapGesture(count: 2) { onReset(); onEnd() }
            }
            .zIndex(2)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityHint("Drag to resize. Double tap to reset.")
            .accessibilityIdentifier("duo.divider.column")
    }
}

/// The horizontal divider between two stacked terminals: a 12 pt grab bar.
struct NRRowDivider: View {
    let label: String
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    let onStep: (CGFloat) -> Void
    @State private var dragging = false

    var body: some View {
        ZStack {
            Theme.bg
            Rectangle().fill(dragging ? Theme.textSecondary : Theme.border).frame(height: 1)
            Capsule().fill(dragging ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                .frame(width: 36, height: 4)
        }
        .frame(height: NRTerminalArrangement.dividerHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle().inset(by: -6))
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in dragging = true; onDrag(v.translation.height) }
                .onEnded { _ in dragging = false; onEnd() }
        )
        .onTapGesture(count: 2) { onReset(); onEnd() }
        .zIndex(2)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityHint("Drag to resize the terminals. Double tap to make them equal.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(24)
            case .decrement: onStep(-24)
            @unknown default: break
            }
            onEnd()
        }
        .accessibilityIdentifier("duo.divider.row")
    }
}

// MARK: Multi-Terminal (expanded): 2-4 vertically stacked terminals

/// Stacks the visible terminals with drag dividers. Each row is one independent NRPane (its own
/// session, Console/Map toggle, Stop, fullscreen). Heights come from the arrangement in
/// NRDuoLayoutState, so they survive fold/unfold.
struct NRTerminalStack<Pane: View>: View {
    /// Source ids of the visible slots, top to bottom (unique).
    let ids: [String]
    let height: CGFloat
    @ObservedObject var layout: NRDuoLayoutState
    @ViewBuilder let pane: (Int, String) -> Pane
    @State private var dragStart: [Double]?

    var body: some View {
        let visible = ids.count
        let heights = layout.arrangement.heights(visible: visible, height: height)
        VStack(spacing: 0) {
            ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                pane(i, id)
                    .frame(maxWidth: .infinity)
                    .frame(height: i < heights.count ? heights[i] : 0)
                    .clipped()
                if i < visible - 1 {
                    NRRowDivider(
                        label: "Resize terminals \(i + 1) and \(i + 2)",
                        onDrag: { dy in
                            let start = dragStart ?? layout.arrangement.currentFractions
                            dragStart = start
                            layout.arrangement.resize(divider: i, delta: dy, from: start, visible: visible, height: height)
                        },
                        onEnd: { dragStart = nil; layout.save() },
                        onReset: { layout.arrangement.resetHeights() },
                        onStep: { dy in
                            layout.arrangement.resize(divider: i, delta: dy, from: layout.arrangement.currentFractions,
                                                      visible: visible, height: height)
                        }
                    )
                }
            }
        }
        .frame(height: height, alignment: .top)
    }
}

extension NRLayoutOverride {
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .compact: return "Compact"
        case .medium: return "Medium"
        case .expanded: return "Expanded"
        }
    }
}

// MARK: Project directory

/// The projects (saved plans) as a persistent, collapsible list: one header row when collapsed,
/// a scrolling list with each project's run status when open.
struct NRProjectDirectory: View {
    let graphs: [NetRunnerGoalGraph]
    @Binding var selection: UUID?
    @Binding var collapsed: Bool
    let maxHeight: CGFloat
    @ObservedObject private var runs = NetRunnerRunStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { collapsed.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                        .frame(width: 14)
                    Text("PROJECTS · \(graphs.count)")
                        .font(Theme.mono(11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    if collapsed, let current = graphs.first(where: { $0.id == selection }) {
                        Text(current.title).font(.footnote).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(collapsed ? "Show projects" : "Hide projects")
            .accessibilityValue("\(graphs.count) projects")
            .accessibilityIdentifier("duo.projects.toggle")
            if !collapsed {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(graphs) { project in row(project) }
                    }
                }
                .frame(maxHeight: min(maxHeight, CGFloat(graphs.count) * 44))
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project directory")
    }

    private func row(_ project: NetRunnerGoalGraph) -> some View {
        let _ = runs.revision
        let on = selection == project.id
        let status = runs.run(for: project)?.state.status.title
        return Button { selection = project.id } label: {
            HStack(spacing: 8) {
                Rectangle().fill(on ? Theme.accent : .clear).frame(width: 2, height: 22)
                Text(project.title)
                    .font(.footnote.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let status {
                    Text(status).font(Theme.mono(10)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("duo.project." + project.title)
    }
}
