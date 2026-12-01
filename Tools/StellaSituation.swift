import Foundation

/// What Stella knows about herself and the moment, added to each turn's prompt (never to the
/// saved message or history). Compact by design: every character costs prefill time on the
/// phone. Facts only from local state; nothing here is sent anywhere by itself.
@MainActor
enum StellaSituation {
    static let capabilitiesMarker = "You are Stella, the voice of NetRunner"
    static let capabilities = """
    You are Stella, the voice of NetRunner on the owner's iPhone. You can: talk and answer; use the phone skills in your instructions; draft a Cyberdeck plan (starting conditions, steps, independent evaluation, done-when) with the plan tool, which the owner reviews and runs on the Board and Map; Board cards can go to Claude Code on the paired Mac, which edits code only inside a workspace the owner granted; Multi-Terminal shows those Mac sessions; Quickhacks when Quickhack mode is on. You never send, deploy, push or pay without the owner's approval.
    """

    static func block(engine: AgentEngine) -> String {
        var now: [String] = []
        // The backend actually running, not the preference: a GPU init failure falls back to CPU.
        let backend = (engine.coordinator.sessionState.activeBackend ?? engine.config.preferredBackend).uppercased()
        now.append("model \(engine.catalog.selectedModel.displayName) on this iPhone (\(backend))")
        if let mac = NetRunnerAgentSessionStore.pairedMac() {
            now.append("Mac \"\(mac.binding.name)\" paired")
        } else {
            now.append("no Mac paired")
        }
        now.append(NetRunnerNetworkPolicy.isolated ? "network isolation on" : "network isolation off")
        if UserDefaults.standard.bool(forKey: "netrunner.quickhack.enabled") { now.append("Quickhack mode on") }
        let plans = savedPlans()
        if plans.isEmpty {
            now.append("no plans on the Board")
        } else {
            let runs = NetRunnerRunStore.shared
            let lines = plans.prefix(3).map { g -> String in
                guard let r = runs.run(for: g) else { return "\"\(g.title)\" (not started)" }
                let s = r.state
                var line = "\"\(g.title)\" \(s.status.title.lowercased()), step \(s.totalVisits)/\(r.budget.maxVisits)"
                if let pending = s.pendingAttempt, let card = g.nodes.first(where: { $0.id == pending }) {
                    line += ", current card \"\(card.title)\""
                }
                if runs.activeGrant(for: g) != nil { line += ", build allowed" }
                return line
            }
            now.append("plans: " + lines.joined(separator: "; ") + (plans.count > 3 ? " (+\(plans.count - 3) more)" : ""))
        }
        return "Right now (use only if asked what is happening): " + now.joined(separator: "; ") + "."
    }

    /// The owner's words stay last.
    static func turnPrompt(_ text: String, engine: AgentEngine) -> String {
        "[" + block(engine: engine) + "]\n" + text
    }

    private static func savedPlans() -> [NetRunnerGoalGraph] {
        guard let url = try? NRWorkspaceModel.storeURL(),
              let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024,
              let graphs = try? JSONDecoder().decode([NetRunnerGoalGraph].self, from: data) else { return [] }
        return graphs
    }
}
