import SwiftUI

/// Pointy-top hexagon used for Quickhack tiles.
struct QuickhackHexShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, x = rect.minX, y = rect.minY
        var p = Path()
        p.move(to: CGPoint(x: x + w / 2, y: y))
        p.addLine(to: CGPoint(x: x + w, y: y + h * 0.25))
        p.addLine(to: CGPoint(x: x + w, y: y + h * 0.75))
        p.addLine(to: CGPoint(x: x + w / 2, y: y + h))
        p.addLine(to: CGPoint(x: x, y: y + h * 0.75))
        p.addLine(to: CGPoint(x: x, y: y + h * 0.25))
        p.closeSubpath()
        return p
    }
}

/// The Quickhack library as hexagons: tap one to see what it does, then activate it in
/// Stella (same conversation) or ask Stella to edit it. The Create tile and Edit open Stella
/// with a spoken request (voice-first, no form); this view only reads the saved library.
struct NRQuickhackHexLibrary: View {
    var onActivate: (StellaQuickhack) -> Void
    /// Create / Edit: open Stella with this request (NRStellaPrompt).
    var onPrompt: (String) -> Void = { _ in }
    /// Expanded workspace: a tapped tile shows beside the library instead of in a sheet.
    var onSelect: ((StellaQuickhack) -> Void)? = nil
    /// The tile shown beside the library (highlighted).
    var selectedID: UUID? = nil
    @State private var saved: [StellaQuickhack] = []
    @State private var selected: StellaQuickhack?
    @State private var message = ""

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if saved.isEmpty {
                Text("No Quickhacks yet. Tap Create, or ask Stella: \"Create a Quickhack called Morning check that checks storage and network.\"")
                    .font(.system(size: 14)).foregroundStyle(Theme.textTertiary)
            }
            // The Create tile is always in the grid, so the row never holds a lone tile: a List
            // row with a single accessibility element reports the whole row (390×140 pt) as that
            // element's frame (4.14, J4 runs 15 and 22). Each tile is its own element with its
            // own hexagon frame.
            LazyVGrid(columns: columns, spacing: 8) {
                // Create comes first: at the end of a long lazy grid it was never on screen.
                createTile
                    .onTapGesture { onPrompt(NRStellaPrompt.createQuickhack) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onPrompt(NRStellaPrompt.createQuickhack) }
                    .accessibilityLabel("Create Quickhack")
                    .accessibilityIdentifier("quickhack.create")
                    .accessibilityHint("Opens Stella to create one by voice")
                ForEach(saved) { q in
                    tile(q)
                        .onTapGesture { choose(q) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(selectedID == q.id ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { choose(q) }
                        .accessibilityLabel(q.name)
                        .accessibilityIdentifier("quickhack.hex")
                        .accessibilityHint(Self.hint(q))
                }
            }
            .accessibilityElement(children: .contain)
            if !message.isEmpty {
                Text(message).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .contain)
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .nrQuickhacksChanged)) { _ in Task { await load() } }
        .sheet(item: $selected) { q in
            NRQuickhackInspectSheet(quickhack: q, onActivate: {
                selected = nil
                onActivate(q)
            }, onEdit: {
                selected = nil
                onPrompt(NRStellaPrompt.edit(q))
            })
            .presentationDetents([.medium, .large])
        }
    }

    private func choose(_ q: StellaQuickhack) {
        if let onSelect { onSelect(q) } else { selected = q }
    }

    private func tile(_ q: StellaQuickhack) -> some View {
        ZStack {
            QuickhackHexShape().fill(selectedID == q.id ? Theme.bgHover : Theme.bgElevated)
            QuickhackHexShape().stroke(Theme.accent.opacity(selectedID == q.id ? 1 : 0.7), lineWidth: selectedID == q.id ? 2 : 1.2)
            VStack(spacing: 3) {
                Text(q.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                Text(Self.badge(q))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: 96, height: 110)
        .contentShape(QuickhackHexShape())
    }

    private static func badge(_ q: StellaQuickhack) -> String {
        q.isWorkflow ? "v\(q.revisionNumber) · plan \(q.itemCount)" : "v\(q.revisionNumber) · \(q.steps.count)"
    }

    private static func hint(_ q: StellaQuickhack) -> String {
        q.isWorkflow ? "Revision \(q.revisionNumber), saved Cyberdeck plan with \(q.itemCount) steps"
                     : "Revision \(q.revisionNumber), \(q.steps.count) checks"
    }

    private var createTile: some View {
        ZStack {
            QuickhackHexShape().stroke(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            VStack(spacing: 3) {
                Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent)
                Text("Create")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .frame(width: 96, height: 110)
        .contentShape(QuickhackHexShape())
    }

    private func load() async {
        do {
            let session = try StellaAppLock.sessionTicket()
            saved = try await StellaPlanStore.shared.listQuickhacks(session: session)
            #if DEBUG && targetEnvironment(simulator)
            // Simulator interaction tests only (-NRDuoSeedQuickhack "name"): one Quickhack with
            // two revisions, saved through the normal store (nothing runs).
            if saved.isEmpty, let name = UserDefaults.standard.string(forKey: "NRDuoSeedQuickhack"), !name.isEmpty {
                let first = try await StellaPlanStore.shared.createQuickhack(name: name, operations: [.phoneStorage], session: session)
                _ = try await StellaPlanStore.shared.reviseQuickhack(first, name: name, operations: [.phoneStorage, .phoneClock],
                                                                     session: session)
                saved = try await StellaPlanStore.shared.listQuickhacks(session: session)
            }
            #endif
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }
}

/// What a Quickhack does, before anything runs.
struct NRQuickhackInspectSheet: View {
    let quickhack: StellaQuickhack
    var onActivate: () -> Void
    /// Opens Stella with a request to change this Quickhack (no form).
    var onEdit: () -> Void = {}

    var body: some View {
        NavigationStack {
            List {
                if let workflow = quickhack.workflow {
                    workflowSections(workflow)
                } else {
                    Section {
                        ForEach(quickhack.steps, id: \.id) { step in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.title(step.operation)).foregroundStyle(Theme.textPrimary)
                                Text(step.reviewDescription).font(.caption.monospaced()).foregroundStyle(Theme.textTertiary)
                            }
                        }
                    } header: {
                        Text("Revision \(quickhack.revisionNumber) · read-only checks on this iPhone")
                    } footer: {
                        Text("Activating opens this Quickhack in Stella. Nothing runs until you tell Stella to run it; each check then keeps a receipt.")
                    }
                }
                Section {
                    Button {
                        onActivate()
                    } label: {
                        Label("Activate in Stella", systemImage: "waveform")
                    }
                    .accessibilityIdentifier("quickhack.activate")
                    Button {
                        onEdit()
                    } label: {
                        Label("Edit with Stella", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("quickhack.edit")
                } footer: {
                    Text("Edit opens Stella with this Quickhack; say what to change. Changes save a new revision.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(quickhack.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func workflowSections(_ workflow: StellaWorkflowTemplate) -> some View {
        Section {
            let start = workflow.startConditions.trimmingCharacters(in: .whitespacesAndNewlines)
            if !start.isEmpty { labeled("Starts from", start) }
            ForEach(Array(workflow.stepTitles.enumerated()), id: \.offset) { item in
                labeled("Step \(item.offset + 1)", item.element)
            }
            if !workflow.evaluation.isEmpty { labeled("Independent check", workflow.evaluation) }
            labeled("Done when", workflow.endCondition)
        } header: {
            Text("Revision \(quickhack.revisionNumber) · saved Cyberdeck plan")
        } footer: {
            Text("Activating opens this plan in Stella. Running it puts a new copy on the Board; nothing starts until you start it there.")
        }
    }

    private func labeled(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Theme.textTertiary)
            Text(value).foregroundStyle(Theme.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }

    static func title(_ op: StellaPlanOperation) -> String {
        switch op {
        case .phoneStatus: return "Phone status"
        case .phoneStorage: return "Free storage"
        case .phoneNetwork: return "Network path"
        case .phoneClock: return "Clock and time zone"
        case .phoneNotifications: return "Notification permission"
        default: return op.rawValue
        }
    }
}
