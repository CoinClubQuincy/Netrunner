import Foundation

// Codex CLI as an agent for governed sessions (doctrine D03): a second, independent agent for
// the planner role, so no engineering role depends on one provider.
//
// Held to Plan only. Codex's own read-only sandbox enforces Plan. Evaluate and Build are not
// offered: its workspace-write sandbox lets the model run any shell command inside the
// workspace, not only the owner's permitted commands, and routing those through the isolated
// build worker has not been verified for Codex. The policy refuses those modes for this agent
// before anything runs. Codex also cannot take a caller-chosen session id, so each turn is a
// fresh session (the request's context travels in the prompt).
//
// Flags checked against codex-cli 0.162.1 `codex exec --help`; output format as already read
// by LocalCLIProvider (item.completed / agent_message).

struct CodexAgentDialect: AgentDialect {
    var agentName: String { "Codex CLI" }
    var modelID: String { "codex-agent" }
    var enforceableModes: Set<AgentWorkMode> { [.plan] }
    var callerChosenSessions: Bool { false }
    var sessionsFile: String { "codex-sessions.json" }

    func searchDirectories(home: String) -> [String] {
        [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.codex/bin"]
    }

    func arguments(for request: AgentSessionRequest, grant: AgentGrant, resume: Bool, model: String) -> [String] {
        // Only Plan reaches here (the policy refuses the rest); the sandbox is read-only regardless.
        ["exec", "--json", "--skip-git-repo-check", "--ephemeral",
                // The owner's own Codex config (extra MCP servers, approval or sandbox defaults)
                // must not widen a governed session; sign-in still comes from CODEX_HOME.
                "--ignore-user-config",
                "--sandbox", "read-only",
                "--color", "never",
                "--cd", grant.cwd ?? NSTemporaryDirectory(),
                "--", request.prompt]
    }

    func text(fromLine line: String) -> (text: String, final: Bool)? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["type"] as? String) == "item.completed",
              let item = json["item"] as? [String: Any],
              (item["type"] as? String) == "agent_message",
              let text = item["text"] as? String, !text.isEmpty else { return nil }
        return (text, false)
    }
}

typealias CodexSessionProvider = AgentSessionProvider<CodexAgentDialect>

/// One configured agent tool offering both plain chat (its own models) and governed sessions
/// (`<agent>-agent`), routed by model id. Existing chat behaviour is unchanged.
struct ChatAndAgentProvider<Dialect: AgentDialect>: GatewayProvider {
    let plain: any GatewayProvider
    let agent: AgentSessionProvider<Dialect>
    var id: String { plain.id }

    func health() async -> GatewayProviderHealth {
        let h = await plain.health()
        guard h.reachable else { return h }
        return GatewayProviderHealth(reachable: true, models: h.models + [agent.dialect.modelID], detail: h.detail)
    }
    func listModels() async -> [String] { await plain.listModels() + [agent.dialect.modelID] }
    func listModelInfo() async -> [GatewayModelInfo] { await plain.listModelInfo() + agent.listModelInfo() }
    func prepare(model: String) async throws -> GatewayModelPrepareResult {
        if model == agent.dialect.modelID {
            return GatewayModelPrepareResult(status: "noop", detail: "Agent sessions need no loading.", loaded: false)
        }
        return try await plain.prepare(model: model)
    }
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
        if model == agent.dialect.modelID {
            try await agent.chat(model: model, body: body, yield: yield)
        } else {
            try await plain.chat(model: model, body: body, yield: yield)
        }
    }
}
