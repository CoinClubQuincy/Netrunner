import SwiftUI

// Read-only observation surface for Stella's constructs (requirement #3 Intelligence Objects + #7 personas,
// integrated into the shipping app per "integrate all hardened logic cores into the actual application; the
// surfaces are observation surfaces for work Stella initiates"). It renders the live, durable state of the
// construct catalogs — which personality is active, which Intelligence Objects exist and which is active —
// so the operator can SEE Stella's constructs without a voice command. It is observation only: it never
// mutates a catalog (creation/selection/import stay in the biometric-gated Stella voice tools).
struct NetRunnerConstructsView: View {
    @State private var personas: NRPersonaCatalog?
    @State private var objects: NRIntelligenceObjectCatalog?
    @State private var loadError: String?

    var body: some View {
        List {
            if let loadError {
                Section { Text(loadError).font(.footnote).foregroundStyle(Theme.warning) }
            }

            Section {
                if let personas {
                    let active = personas.constructs.first { $0.id == personas.activeID }
                    ForEach(personas.constructs) { c in
                        constructRow(c, isActive: c.id == personas.activeID)
                    }
                    if let active {
                        Text("Active: \(active.name) — \(active.disclosedAIIdentity)")
                            .font(.caption).foregroundStyle(Theme.textTertiary)
                            .accessibilityIdentifier("constructs.active.persona")
                    }
                } else if loadError == nil {
                    Text("Loading…").foregroundStyle(Theme.textSecondary)
                }
            } header: {
                Text("Personality constructs")
            } footer: {
                Text("Each construct always discloses as an AI and can never act externally without your explicit authorization.")
                    .font(.caption2).foregroundStyle(Theme.textTertiary)
            }

            Section {
                if let objects {
                    ForEach(objects.objects) { o in
                        objectRow(o, isActive: o.id == objects.activeID)
                    }
                } else if loadError == nil {
                    Text("Loading…").foregroundStyle(Theme.textSecondary)
                }
            } header: {
                Text("Intelligence Objects")
            } footer: {
                Text("Each object keeps isolated knowledge, credentials and history. Cross-object retrieval requires an explicit, biometric-authorized grant.")
                    .font(.caption2).foregroundStyle(Theme.textTertiary)
            }

            Section {
                statusLine("Attention interpretation", "ready — awaiting live event ingestion")
                statusLine("Operational recovery", "ready — recover-not-duplicate")
                statusLine("Authentication handoff", "ready — present → authenticate → resume")
                statusLine("Epistemic discipline", "ready — verified vs inferred")
            } header: {
                Text("Stella's reasoning cores")
            } footer: {
                Text("Cores Stella uses to triage events, recover work, hand off authentication and separate facts from inference. Live per-source ingestion and remote resume are owner-gated.")
                    .font(.caption2).foregroundStyle(Theme.textTertiary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Stella Constructs")
        .task { await reload() }
    }

    @ViewBuilder private func constructRow(_ c: NRPersonaConstruct, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(c.name).foregroundStyle(Theme.textPrimary)
                if isActive {
                    Text("ACTIVE").font(.caption2).foregroundStyle(Theme.accentGreen)
                }
                if c.representsOwner {
                    Text("represents you").font(.caption2).foregroundStyle(Theme.textTertiary)
                }
                if c.archived {
                    Text("archived").font(.caption2).foregroundStyle(Theme.textTertiary)
                }
            }
            Text("voice \(c.voiceID) · \(c.reasoningStyle)")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder private func objectRow(_ o: NRIntelligenceObjectRef, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(o.name).foregroundStyle(Theme.textPrimary)
                if isActive {
                    Text("ACTIVE").font(.caption2).foregroundStyle(Theme.accentGreen)
                }
                Text(o.role.rawValue).font(.caption2).foregroundStyle(Theme.textTertiary)
                if o.archived {
                    Text("archived").font(.caption2).foregroundStyle(Theme.textTertiary)
                }
            }
            Text("store \(o.storeName) · namespace \(o.credentialNamespace)")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder private func statusLine(_ title: String, _ detail: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.textPrimary)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    private func reload() async {
        do {
            let p = try await NRPersonaCatalogStore.shared.load()
            let o = try await NRIntelligenceObjectCatalogStore.shared.load()
            await MainActor.run { personas = p; objects = o; loadError = nil }
        } catch {
            await MainActor.run { loadError = "Constructs are temporarily unavailable." }
        }
    }
}
