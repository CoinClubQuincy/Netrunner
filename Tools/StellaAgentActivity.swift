import Foundation

/// Agent Stella: work that keeps running after the conversation moves on (ARC objectives this
/// device submitted that have not reached a terminal state, and agent sessions running now).
/// She has no conversation surface of her own; the console shows a small badge, and asking
/// Stella "what are you working on" answers from this state.
struct StellaAgentLedger: Equatable, Codable {
    struct Objective: Equatable, Codable {
        var id: String
        var title: String
        var state: String
    }

    /// In-flight ARC objectives, oldest first. Bounded so a stuck server can't grow it forever.
    private(set) var objectives: [Objective] = []
    static let capacity = 20

    mutating func submitted(id: String, title: String) {
        objectives.removeAll { $0.id == id }
        objectives.append(Objective(id: id, title: title, state: "submitted"))
        if objectives.count > Self.capacity { objectives.removeFirst(objectives.count - Self.capacity) }
    }

    /// A state read back from ARC. Terminal states leave the ledger; others update it.
    mutating func observed(id: String, state: String, terminal: Bool) {
        if terminal { objectives.removeAll { $0.id == id }; return }
        if let i = objectives.firstIndex(where: { $0.id == id }) { objectives[i].state = state }
    }

    /// Count shown on the badge: background objectives plus running agent sessions.
    func activeCount(runningSessions: Int) -> Int { objectives.count + max(0, runningSessions) }

    /// Plain-language answer to "what are you working on".
    func summary(runningSessions: Int) -> String {
        if objectives.isEmpty && runningSessions <= 0 { return "Nothing is running in the background." }
        var parts: [String] = []
        for o in objectives { parts.append("Arc objective \"\(o.title)\" is \(o.state.replacingOccurrences(of: "_", with: " ")).") }
        if runningSessions == 1 { parts.append("One agent session is running.") }
        if runningSessions > 1 { parts.append("\(runningSessions) agent sessions are running.") }
        return parts.joined(separator: " ")
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// App-wide Agent Stella state, persisted so background work survives a relaunch.
@MainActor
final class StellaAgentActivity: ObservableObject {
    static let shared = StellaAgentActivity()
    private static let key = "netrunner.stella.agentLedger"

    @Published private(set) var ledger: StellaAgentLedger

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(StellaAgentLedger.self, from: data) {
            ledger = saved
        } else {
            ledger = StellaAgentLedger()
        }
        #if DEBUG && targetEnvironment(simulator)
        // Simulator UI tests only (`-NRAgentFixture "<title>"`): one in-flight ARC objective, so
        // the Agent Stella surface can be exercised without submitting real work to ARC.
        if let title = UserDefaults.standard.string(forKey: "NRAgentFixture"), !title.isEmpty {
            ledger = StellaAgentLedger()
            ledger.submitted(id: "fixture-objective", title: String(title.prefix(80)))
            ledger.observed(id: "fixture-objective", state: "running", terminal: false)
        }
        #endif
    }

    func submitted(id: String, title: String) { ledger.submitted(id: id, title: title); save() }
    func observed(id: String, state: String, terminal: Bool) { ledger.observed(id: id, state: state, terminal: terminal); save() }

    private func save() {
        if let data = try? JSONEncoder().encode(ledger) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
#endif
