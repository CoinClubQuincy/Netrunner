import Foundation

@main
enum NetRunnerAgentRosterTests {
    static func check(_ good: Bool, _ label: String) {
        guard good else { FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8)); exit(1) }
        print("PASS " + label)
    }

    static func main() {
        // As the Mac gateway lists them: plain chat models carry no "netrunner_agent".
        let reply = #"""
        {"object":"list","data":[
          {"id":"codex/gpt-5","object":"model","owned_by":"codex"},
          {"id":"codex/codex-agent","object":"model","owned_by":"codex",
           "netrunner_agent":{"modes":["plan"],"roles":["planner"],"sessions":false}},
          {"id":"claude/claude-code","object":"model","owned_by":"claude",
           "netrunner_agent":{"modes":["plan","build","evaluate"],"roles":["planner","executor","evaluator"],"sessions":true}}
        ]}
        """#
        let offers = NetRunnerAgentRoster.offers(fromModelsJSON: Data(reply.utf8))
        check(offers.map(\.model) == ["codex/codex-agent", "claude/claude-code"], "only governed agents are offers")
        check(offers.first?.roles == ["planner"] && offers.first?.sessions == false, "roles and continuity are read")

        let codexOnly = offers.filter { $0.model == "codex/codex-agent" }
        check(NetRunnerAgentRoster.choose(mode: "plan", offers: codexOnly, current: "claude-code") == .agent("codex/codex-agent"),
              "planning works with no Claude Code on the Mac")
        check(NetRunnerAgentRoster.choose(mode: "build", offers: codexOnly, current: nil) == .none(mode: "build"),
              "no agent that can be held to Build: nothing is sent, nothing substituted")

        check(NetRunnerAgentRoster.choose(mode: "plan", offers: offers, current: nil) == .agent("claude/claude-code"),
              "an agent that keeps session continuity is preferred")
        check(NetRunnerAgentRoster.choose(mode: "plan", offers: offers, current: "codex/codex-agent") == .agent("codex/codex-agent"),
              "the session keeps its current agent when it can")
        check(NetRunnerAgentRoster.choose(mode: "evaluate", offers: offers, current: "codex/codex-agent") == .agent("claude/claude-code"),
              "a mode the current agent cannot be held to moves to one that can")

        check(NetRunnerAgentRoster.choose(mode: "build", offers: nil, current: nil) == .none(mode: "build"),
              "failed discovery cannot authorize a build")
        check(NetRunnerAgentRoster.choose(mode: "build", offers: [], current: "claude-code") == .none(mode: "build"),
              "empty discovery cannot authorize a historical agent")
        check(NetRunnerAgentRoster.choose(mode: "plan", offers: offers, current: "claude-code") == .agent("claude/claude-code"),
              "legacy saved identity is mapped only against an advertised offer")
        check(NetRunnerAgentRoster.choose(mode: "plan", offers: nil, current: "codex/codex-agent") == .none(mode: "plan"),
              "failed discovery cannot dispatch even to the previously selected agent")
        check(NetRunnerAgentRoster.choose(mode: "unknown", offers: offers, current: nil) == .none(mode: "unknown"),
              "unknown modes are refused")
        check(NetRunnerAgentRoster.choose(mode: "build", offers: offers + offers, current: nil) == .none(mode: "build"),
              "duplicate model identities do not establish a unique governed offer")
        check(NetRunnerAgentRoster.offers(fromModelsJSON: Data("not json".utf8)).isEmpty, "unreadable list is no offers")
        check(NetRunnerAgentRoster.refusal(mode: "build", mac: "Studio").contains("nothing was sent"), "refusal says nothing ran")
        print("NetRunnerAgentRoster: all checks passed")
    }
}
