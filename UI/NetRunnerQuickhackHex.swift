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

/// The Quickhack library as hexagons: tap one to see what it checks, then activate it in
/// Stella (same conversation) or run it here. Creating and changing Quickhacks happens by
/// asking Stella; this view reads the saved library.
struct NRQuickhackHexLibrary: View {
    var onActivate: (StellaQuickhack) -> Void
    @State private var saved: [StellaQuickhack] = []
    @State private var selected: StellaQuickhack?
    @State private var message = ""

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if saved.isEmpty {
                Text("No Quickhacks yet. Ask Stella: \"Create a Quickhack called Morning check that checks storage and network.\"")
                    .font(.system(size: 14)).foregroundStyle(Theme.textTertiary)
            } else {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(saved) { q in
                        // Not a Button: inside a List row a lone button takes the whole row's frame
                        // (one-item library, simulator J4 run 15). The tile is its own element.
                        tile(q)
                            .onTapGesture { selected = q }
                            .accessibilityElement(children: .ignore)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { selected = q }
                            .accessibilityLabel(q.name)
                            .accessibilityIdentifier("quickhack.hex")
                            .accessibilityHint("Revision \(q.revisionNumber), \(q.steps.count) checks")
                    }
                }
                .accessibilityElement(children: .contain)
            }
            if !message.isEmpty {
                Text(message).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .nrQuickhacksChanged)) { _ in Task { await load() } }
        .sheet(item: $selected) { q in
            NRQuickhackInspectSheet(quickhack: q) {
                selected = nil
                onActivate(q)
            }
            .presentationDetents([.medium])
        }
    }

    private func tile(_ q: StellaQuickhack) -> some View {
        ZStack {
            QuickhackHexShape().fill(Theme.bgElevated)
            QuickhackHexShape().stroke(Theme.accent.opacity(0.7), lineWidth: 1.2)
            VStack(spacing: 3) {
                Text(q.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                Text("v\(q.revisionNumber) · \(q.steps.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: 96, height: 110)
        .contentShape(QuickhackHexShape())
    }

    private func load() async {
        do {
            let session = try StellaAppLock.sessionTicket()
            saved = try await StellaPlanStore.shared.listQuickhacks(session: session)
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

    var body: some View {
        NavigationStack {
            List {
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
                    Text("Activating opens this Quickhack in Stella. Nothing runs until you tell Stella to run it; each check then keeps a receipt. To change it, ask Stella.")
                }
                Section {
                    Button {
                        onActivate()
                    } label: {
                        Label("Activate in Stella", systemImage: "waveform")
                    }
                    .accessibilityIdentifier("quickhack.activate")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(quickhack.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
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
