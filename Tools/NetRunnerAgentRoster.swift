import Foundation

// Which governed agent on the paired Mac fills a role (doctrine D03, D04).
//
// The Mac gateway lists each governed agent session in /v1/models with "netrunner_agent": the
// modes it can be held to ("plan", "build", "evaluate"), the roles those fill, and whether a
// session can be resumed. The phone chooses from that by the mode a turn needs, never by
// provider name. When no listed agent can be held to the mode, nothing is sent: the owner is
// told, and no other agent is substituted.
//
// Pure Foundation: compiled and tested on its own by Scripts/netrunner_preflight.py.

struct NetRunnerAgentOffer: Equatable, Sendable {
    /// Gateway model id, "<provider>/<model>".
    let model: String
    let modes: [String]
    let roles: [String]
    let sessions: Bool
}

enum NetRunnerAgentChoice: Equatable, Sendable {
    /// Send to this model.
    case agent(String)
    /// The gateway predates agent listings; the one agent it has is the historical default.
    case legacy(String)
    /// Agents are listed and none can be held to the mode. Nothing is sent.
    case none(mode: String)

    var model: String? {
        switch self {
        case .agent(let m), .legacy(let m): return m
        case .none: return nil
        }
    }
}

enum NetRunnerAgentRoster {
    /// The only governed agent a gateway had before it listed agents.
    static let legacyModel = "claude/claude-code"

    /// Governed agents in a /v1/models reply; plain chat models are ignored.
    static func offers(fromModelsJSON data: Data) -> [NetRunnerAgentOffer] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty,
                  let agent = item["netrunner_agent"] as? [String: Any],
                  let modes = agent["modes"] as? [String] else { return nil }
            return NetRunnerAgentOffer(model: id, modes: modes, roles: (agent["roles"] as? [String]) ?? [],
                                       sessions: (agent["sessions"] as? Bool) ?? false)
        }
    }

    /// The agent for a turn in `mode`. Keeps the session's current agent when it can be held to
    /// the mode, so context carries over; otherwise prefers one that keeps session continuity.
    /// Missing or empty discovery is not evidence of any governed capability.
    /// Legacy gateways must advertise their capabilities before a turn is dispatched.
    static func choose(mode: String, offers: [NetRunnerAgentOffer]?, current: String?) -> NetRunnerAgentChoice {
        guard ["plan", "build", "evaluate"].contains(mode), let offers, !offers.isEmpty else {
            return .none(mode: mode)
        }
        // Conflicting duplicate identities cannot establish an unambiguous offer.
        let grouped = Dictionary(grouping: offers, by: \.model)
        let able = offers.filter { offer in
            grouped[offer.model]?.count == 1 && offer.modes.contains(mode)
        }
        if let current, let same = able.first(where: { $0.model == storedModel(current) }) { return .agent(same.model) }
        if let keeps = able.first(where: \.sessions) { return .agent(keeps.model) }
        if let any = able.first { return .agent(any.model) }
        return .none(mode: mode)
    }

    /// Sessions saved before agents were listed store the bare "claude-code".
    static func storedModel(_ provider: String) -> String {
        provider.contains("/") ? provider : (provider == "claude-code" ? legacyModel : provider)
    }

    static func refusal(mode: String, mac: String) -> String {
        "[No verified agent offer on \(mac) establishes \(mode) mode, so nothing was sent. Check the connection and gateway settings.]"
    }
}
