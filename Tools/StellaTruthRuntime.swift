import Foundation
import SwiftUI

/// The app's one Stella truth store: loaded once, persisted after each change (versioned JSON,
/// complete file protection, no credentials), and projected into every turn's prompt through
/// `StellaSituation`. Systems write observations here; the model only reads the labelled projection.
@MainActor
final class StellaTruthRuntime: ObservableObject {
    static let shared = StellaTruthRuntime()
    static let defaultScope = StellaScope(project: "netrunner", account: "owner")

    @Published private(set) var revision = 0
    private(set) var store: StellaTruthStore
    private(set) var loadError: String?
    let url: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        url = base.appendingPathComponent("Stella", isDirectory: true).appendingPathComponent("truth-v1.json")
        do {
            store = try StellaTruthPersistence.load(from: url)
        } catch {
            // Fail closed: an unreadable store is reported and not overwritten.
            store = StellaTruthStore()
            loadError = "Stella's state file could not be read (\(error)); it was left untouched."
        }
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "NRTruthFixture") { seedDeveloperFixture() }
        #endif
    }

    /// Source of the Intelligence Object answering now. Only the local object exists on this branch;
    /// a remote object, when configured, is reached through ARC and reported as REMOTE/FALLBACK.
    var source: StellaIntelligenceSource {
        StellaIntelligenceSource.route(developerMode: Self.developerMode, remoteConfigured: false,
                                       remoteReachable: false, localAvailable: loadError == nil)
    }

    /// Status suffix shown only in Developer Validation Mode; the marker is compiled out of release builds.
    static var developerLabel: String {
        #if DEBUG && targetEnvironment(simulator)
        return developerMode ? " · DEVELOPER_VALIDATION_MODE" : ""
        #else
        return ""
        #endif
    }
    static var developerMode: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return UserDefaults.standard.integer(forKey: "NRDeveloperGateway") > 0 || UserDefaults.standard.bool(forKey: "NRTruthFixture")
        #else
        return false
        #endif
    }

    @discardableResult
    func observe(_ kind: StellaEventKind = .observation, subject: String, attribute: String = "status", value: String,
                 source: String, authority: StellaSourceAuthority, evidence: StellaEvidenceClass,
                 validFor: TimeInterval? = nil, causedBy: [UUID] = [], note: String = "",
                 scope: StellaScope = StellaTruthRuntime.defaultScope, at: Date = Date()) -> StellaTruthEvent? {
        guard loadError == nil else { return nil }
        guard !StellaTruthPersistence.looksLikeCredential(value), !StellaTruthPersistence.looksLikeCredential(note) else { return nil }
        let e = store.record(kind, scope: scope, subject: subject, attribute: attribute, value: value, source: source,
                             authority: authority, evidence: evidence, observedAt: at, validFor: validFor,
                             causedBy: causedBy, note: note)
        persist()
        return e
    }

    func contextBlock(now: Date = Date()) -> String? {
        guard loadError == nil, !store.allEvents.isEmpty || !store.allIntents.isEmpty else { return nil }
        return "Intelligence Object \(source.rawValue). " + store.contextBlock(Self.defaultScope, now: now, maxBeliefs: 10, maxChars: 1400)
    }

    /// Persist after something wrote to the store directly (the MCP coordinator records
    /// attributed receipts and claims itself).
    func saveAfterExternalRecording() { guard loadError == nil else { return }; persist() }

    private func persist() {
        do { try StellaTruthPersistence.save(store, to: url) } catch { loadError = "Stella's state could not be saved: \(error)" }
        revision += 1
    }

    // MARK: Observations from connected systems

    func macConnection(name: String, connected: Bool, detail: String) {
        observe(subject: "mac.\(Self.slug(name))", value: connected ? "connected" : "unavailable", source: "netrunner.connect",
                authority: .system, evidence: Self.developerMode ? .fixture : .live, validFor: 3600, note: detail)
    }

    func arcObjective(id: String, title: String?, state: String, blocked: [String], evidence: [(String, String)]) {
        let subject = "arc.objective.\(id)"
        let stateEvent = observe(subject: subject, value: blocked.isEmpty ? state : "blocked", source: "arc.aip",
                                 authority: .system, evidence: .live, validFor: 6 * 3600,
                                 note: ([title ?? ""] + blocked).filter { !$0.isEmpty }.joined(separator: " | "))
        for (criterion, result) in evidence {
            observe(.verification, subject: subject, attribute: "acceptance.\(criterion)", value: result,
                    source: "arc.aip.evaluator", authority: .verifier, evidence: .live,
                    causedBy: stateEvent.map { [$0.id] } ?? [])
        }
    }

    static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Developer Validation Mode fixture: a small, labelled situation for UI journeys. Recorded once.
    private func seedDeveloperFixture() {
        let scope = Self.defaultScope
        guard !store.allEvents.contains(where: { $0.source.hasPrefix("fixture.") }) else { return }
        let t = Date().addingTimeInterval(-26 * 3600)
        _ = store.record(.observation, scope: scope, subject: "fixture.arc.health", value: "healthy", source: "fixture.arc.probe",
                         authority: .system, evidence: .fixture, observedAt: t, validFor: 900, note: "DEVELOPER_VALIDATION_MODE")
        _ = store.record(.observation, scope: scope, subject: "fixture.mac.gateway", value: "running", source: "fixture.launchd",
                         authority: .system, evidence: .fixture, observedAt: Date(), validFor: 3600, note: "DEVELOPER_VALIDATION_MODE")
        _ = store.record(.observation, scope: scope, subject: "fixture.mac.gateway", value: "unreachable", source: "fixture.duo",
                         authority: .system, evidence: .fixture, observedAt: Date(), validFor: 3600, note: "DEVELOPER_VALIDATION_MODE")
        _ = store.record(.claim, scope: scope, subject: "fixture.duo.install", value: "installed", source: "fixture.agent",
                         authority: .agent, evidence: .fixture, observedAt: Date(), note: "DEVELOPER_VALIDATION_MODE")
        persist()
    }
    #endif
}

/// "What Stella knows": the current projection, labelled, with attention items. Read-only.
struct StellaStateSettings: View {
    @ObservedObject private var runtime = StellaTruthRuntime.shared

    var body: some View {
        let now = Date()
        let scope = StellaTruthRuntime.defaultScope
        let beliefs = runtime.store.state(scope, now: now)
        let attention = runtime.store.attention(scope, now: now)
        VStack(alignment: .leading, spacing: 8) {
            Text("What Stella knows").font(.headline).accessibilityIdentifier("stella.state.title")
            Text("Intelligence Object: \(runtime.source.rawValue)" + StellaTruthRuntime.developerLabel)
                .font(.caption).foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("stella.state.source")
            if let e = runtime.loadError { Text(e).font(.caption).foregroundStyle(Theme.danger) }
            if beliefs.isEmpty {
                Text("Nothing observed yet. Stella records what connected systems report, labelled by source and freshness.")
                    .font(.caption).foregroundStyle(Theme.textTertiary)
            }
            ForEach(attention.indices, id: \.self) { i in
                Text("Attention: " + attention[i].message).font(.caption).foregroundStyle(Theme.accent)
            }
            ForEach(beliefs, id: \.key) { b in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(b.status.rawValue).font(.caption2.monospaced()).foregroundStyle(color(b.status))
                        .frame(width: 92, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(b.key) = \(b.value ?? "?")").font(.caption.monospaced())
                        Text(b.basis.map { "\($0.source) · \($0.evidence.rawValue) · \(StellaTruthStore.stamp($0.observedAt))" } ?? "no source")
                            .font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("stella.state.\(b.key)")
            }
        }
        .id(runtime.revision)
    }

    private func color(_ s: StellaBeliefStatus) -> Color {
        switch s {
        case .current: Theme.accentGreen
        case .stale, .unverified: Theme.warning
        case .conflicted: Theme.danger
        case .unknown: Theme.textTertiary
        }
    }
}
