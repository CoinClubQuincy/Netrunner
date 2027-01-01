import XCTest
@testable import PhoneClawGateway

/// Doctrine D03: the owner's rules for agent sessions hold whichever agent fills the role, and an
/// agent is offered only for the modes it can actually be held to.
final class AgentSessionTests: XCTestCase {
    private func body(_ prompt: String, mode: String? = nil, session: String? = nil, workdir: String? = nil,
                      operations: [String]? = nil) -> Data {
        var json: [String: Any] = ["model": "x", "messages": [["role": "user", "content": prompt]]]
        if let mode { json["netrunner_mode"] = mode }
        if let session { json["netrunner_session"] = session }
        if let workdir { json["netrunner_workdir"] = workdir }
        if let operations { json["netrunner_operations"] = operations }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    private func tempDir(_ name: String) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nr-\(name)-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("repo"), withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath().path
    }

    /// A stand-in agent CLI: records its arguments and prints `output`.
    private func fakeAgent(_ dir: String, output: String) throws -> (path: String, argsFile: String) {
        let script = dir + "/fake-agent", argsFile = dir + "/args.txt"
        try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\" >> '\(argsFile)'; done\nprintf '%s\\n' '\(output)'\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        return (script, argsFile)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var parts: [String] = []
        func append(_ s: String) { lock.lock(); parts.append(s); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return parts.joined() }
    }

    /// Stella's brain (owner decision 2026-12-18): a turn that names no mode, or an unknown one, is
    /// reasoning-only — Claude Code runs with no built-in tools and no MCP servers, and no workspace.
    func testUnnamedOrUnknownModeIsToolLessChat() throws {
        let plain = try XCTUnwrap(AgentSessionPolicy.parseRequest(body("hi")))
        XCTAssertEqual(plain.mode, .chat)
        let odd = try XCTUnwrap(AgentSessionPolicy.parseRequest(body("hi", mode: "sudo")))
        XCTAssertEqual(odd.mode, .chat, "an unknown mode never widens to a tool-capable one")
        let grant = try AgentSessionPolicy(allowedRoots: ["/tmp"]).authorize(
            AgentSessionRequest(prompt: "hi", workdir: "/tmp", mode: .chat, operations: ["swift build"]))
        XCTAssertNil(grant.cwd); XCTAssertTrue(grant.operations.isEmpty)
        let args = ClaudeCodeDialect.arguments(for: plain, resume: false)
        let tools = try XCTUnwrap(args.firstIndex(of: "--tools"))
        XCTAssertEqual(args[tools + 1], "", "no built-in tools")
        XCTAssertTrue(args.contains("--strict-mcp-config"), "no MCP servers, including the owner's connectors")
        XCTAssertFalse(args.contains("--mcp-config")); XCTAssertFalse(args.contains("--settings"))
        XCTAssertFalse(args.contains("plan"), "not plan mode (plan may read files)")
        XCTAssertEqual(Array(args.suffix(2)), ["--", "hi"], "the prompt is never a flag")
        XCTAssertFalse(CodexAgentDialect().enforceableModes.contains(.chat), "Codex is not offered for tool-less chat")
    }

    /// Stella stays Stella on any brain (founder invariant 2026-12-18): chat carries her system
    /// message as Claude Code's system prompt and the earlier turns ahead of the new message.
    func testChatCarriesPersonalityAndEarlierTurns() throws {
        let messages: [[String: Any]] = [
            ["role": "system", "content": "You are Stella."],
            ["role": "user", "content": "My dog is called Rex."],
            ["role": "assistant", "content": "Noted."],
            ["role": "user", "content": "What is my dog called?"]]
        let data = try JSONSerialization.data(withJSONObject: ["model": "claude-code", "messages": messages])
        let r = try XCTUnwrap(AgentSessionPolicy.parseRequest(data))
        XCTAssertEqual(r.mode, .chat)
        XCTAssertEqual(r.system, "You are Stella.")
        XCTAssertTrue(r.prompt.contains("Owner: My dog is called Rex.") && r.prompt.contains("You: Noted."))
        XCTAssertTrue(r.prompt.hasSuffix("The owner's new message:\nWhat is my dog called?"))
        let args = ClaudeCodeDialect.arguments(for: r, resume: false)
        let sp = try XCTUnwrap(args.firstIndex(of: "--system-prompt"))
        XCTAssertEqual(args[sp + 1], "You are Stella.")
        XCTAssertTrue(args.contains("--no-session-persistence"), "chat is not written to disk on the Mac")
        XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "--tools")) + 1], "", "still no tools")
        XCTAssertEqual(args.last, r.prompt)
        // A single-turn chat is just the message; governed modes never take a caller system prompt.
        let single = try XCTUnwrap(AgentSessionPolicy.parseRequest(body("hi")))
        XCTAssertEqual(single.prompt, "hi"); XCTAssertNil(single.system)
        let plan = try XCTUnwrap(AgentSessionPolicy.parseRequest(try JSONSerialization.data(withJSONObject:
            ["messages": messages, "netrunner_mode": "plan"])))
        XCTAssertNil(plan.system); XCTAssertEqual(plan.prompt, "What is my dog called?")
        XCTAssertFalse(ClaudeCodeDialect.arguments(for: plan, resume: false).contains("--system-prompt"))
    }

    func testOnePolicyGovernsEveryAgentTheSameWay() {
        let root = tempDir("policy"); defer { try? FileManager.default.removeItem(atPath: root) }
        let policy = AgentSessionPolicy(allowedRoots: [root])
        let claude = ClaudeCodeSessionProvider(id: "a", command: "x", policy: policy, dialect: ClaudeCodeDialect())
        let codex = CodexSessionProvider(id: "b", command: "x", policy: policy, dialect: CodexAgentDialect())
        for dir in [root + "/repo", root + "/../", "/etc", nil] {
            XCTAssertEqual(claude.workingDirectory(dir), codex.workingDirectory(dir), String(describing: dir))
        }
        let plan = AgentSessionRequest(prompt: "x", session: nil, workdir: root + "/repo", mode: .plan, operations: ["swift test"])
        XCTAssertEqual(try claude.authorize(plan), try codex.authorize(plan))
        XCTAssertEqual(try codex.authorize(plan).operations, [], "Plan never runs commands, for any agent")
    }

    func testAnAgentIsRefusedForAModeItCannotBeHeldTo() {
        let root = tempDir("modes"); defer { try? FileManager.default.removeItem(atPath: root) }
        let codex = CodexSessionProvider(id: "b", command: "x", policy: AgentSessionPolicy(buildRoots: [root]), dialect: CodexAgentDialect())
        for mode in [AgentWorkMode.build, .evaluate] {
            let r = AgentSessionRequest(prompt: "x", session: nil, workdir: root + "/repo", mode: mode, operations: ["swift test"])
            XCTAssertThrowsError(try codex.authorize(r)) {
                XCTAssertEqual($0 as? AgentSessionRefusal, .modeNotEnforceable(mode, agent: "Codex CLI"))
            }
        }
        XCTAssertTrue(AgentSessionRefusal.modeNotEnforceable(.build, agent: "Codex CLI").description.contains("Nothing ran"))
    }

    func testCapabilitiesAreAdvertisedByRoleNotBrand() async {
        let claude = ClaudeCodeSessionProvider(id: "a", command: "x")
        let codex = CodexSessionProvider(id: "b", command: "x", dialect: CodexAgentDialect())
        XCTAssertEqual(claude.capability, GatewayAgentCapability(modes: ["chat", "plan", "build", "evaluate"], roles: ["reasoner", "planner", "executor", "evaluator"], sessions: true))
        XCTAssertEqual(codex.capability, GatewayAgentCapability(modes: ["plan"], roles: ["planner"], sessions: false))
        let info = await codex.listModelInfo()
        XCTAssertEqual(info.first?.agent?.json["roles"] as? [String], ["planner"])
    }

    func testCodexPlanArgumentsAreReadOnlyAndThePromptIsNeverAFlag() {
        let a = CodexAgentDialect().arguments(for: AgentSessionRequest(prompt: "--help me", session: "s", workdir: nil),
                                              grant: AgentGrant(cwd: "/w", operations: []), resume: true, model: "codex-agent")
        XCTAssertEqual(a.first, "exec")
        XCTAssertEqual(a[a.firstIndex(of: "--sandbox")! + 1], "read-only")
        XCTAssertEqual(a[a.firstIndex(of: "--cd")! + 1], "/w")
        XCTAssertTrue(a.contains("--ignore-user-config"), "the owner's own Codex config cannot widen a governed session")
        XCTAssertEqual(Array(a.suffix(2)), ["--", "--help me"])
        XCTAssertFalse(a.contains("resume") || a.contains("s"), "no session id it cannot honour")
        XCTAssertFalse(a.contains { $0.contains("danger") || $0 == "workspace-write" })
    }

    func testCodexOutputParsing() {
        let d = CodexAgentDialect()
        XCTAssertEqual(d.text(fromLine: #"{"type":"item.completed","item":{"type":"agent_message","text":"Plan: 3 steps"}}"#)?.text, "Plan: 3 steps")
        XCTAssertNil(d.text(fromLine: #"{"type":"item.completed","item":{"type":"command_execution","command":"ls"}}"#))
        XCTAssertNil(d.text(fromLine: #"{"type":"thread.started"}"#))
        XCTAssertNil(d.text(fromLine: "not json"))
    }

    func testCodexAgentRunsInPlanAndStreamsItsReply() async throws {
        let root = tempDir("codex-run"); defer { try? FileManager.default.removeItem(atPath: root) }
        let fake = try fakeAgent(root, output: #"{"type":"item.completed","item":{"type":"agent_message","text":"Here is the plan."}}"#)
        let provider = CodexSessionProvider(id: "codex", command: fake.path, policy: AgentSessionPolicy(allowedRoots: [root]), dialect: CodexAgentDialect())
        let box = Box()
        try await provider.chat(model: "codex-agent", body: body("Plan the fix", mode: "plan", session: UUID().uuidString, workdir: root + "/repo")) { box.append($0) }
        XCTAssertTrue(box.text.contains("Here is the plan.") && box.text.hasSuffix("data: [DONE]\n\n"))
        let args = try String(contentsOfFile: fake.argsFile, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(args[args.firstIndex(of: "--cd")! + 1], root + "/repo")
        XCTAssertEqual(Array(args.suffix(2)), ["--", "Plan the fix"])
    }

    func testARefusedModeRunsNothing() async throws {
        let root = tempDir("codex-refuse"); defer { try? FileManager.default.removeItem(atPath: root) }
        let fake = try fakeAgent(root, output: "unreachable")
        let provider = CodexSessionProvider(id: "codex", command: fake.path, policy: AgentSessionPolicy(buildRoots: [root]), dialect: CodexAgentDialect())
        let box = Box()
        try await provider.chat(model: "codex-agent", body: body("Change it", mode: "build", workdir: root + "/repo", operations: ["swift test"])) { box.append($0) }
        XCTAssertTrue(box.text.contains("cannot be held to build mode") && box.text.contains("[DONE]"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.argsFile), "the agent was never started")
    }

    func testChatAndAgentRoutesByModelAndKeepsPlainChat() async throws {
        let root = tempDir("route"); defer { try? FileManager.default.removeItem(atPath: root) }
        let fake = try fakeAgent(root, output: #"{"type":"item.completed","item":{"type":"agent_message","text":"agent"}}"#)
        let p = ChatAndAgentProvider(plain: EchoProvider(id: "codex"),
                                     agent: CodexSessionProvider(id: "codex", command: fake.path, dialect: CodexAgentDialect()))
        let models = await p.listModelInfo()
        XCTAssertTrue(models.contains { $0.id == "codex-agent" && $0.agent != nil })
        XCTAssertTrue(models.contains { $0.id != "codex-agent" && $0.agent == nil }, "plain chat models are still listed")
        let agent = Box(), plain = Box()
        try await p.chat(model: "codex-agent", body: body("hi", mode: "plan")) { agent.append($0) }
        XCTAssertTrue(agent.text.contains(#""content":"agent"#))
        let plainModel = try XCTUnwrap(models.first { $0.agent == nil }?.id)
        try await p.chat(model: plainModel, body: body("hi")) { plain.append($0) }
        XCTAssertTrue(plain.text.contains("echo[echo]"), "plain chat still reaches the plain provider")
        XCTAssertFalse(plain.text.contains(#""content":"agent"#), "plain chat never reaches the governed agent")
    }

    /// A stand-in agent that works for 20 s, then leaves a marker. Stopping it must kill it.
    private func slowAgent(_ dir: String) throws -> (path: String, marker: String) {
        let script = dir + "/slow-agent", marker = dir + "/finished"
        try "#!/bin/sh\nsleep 20\necho done > '\(marker)'\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        return (script, marker)
    }

    /// M3 (review 12-07): a cancelled agent run (its device was revoked) stops at once, whether
    /// the cancel lands while it runs or before it starts, and never ends with [DONE].
    func testCancellingAnAgentRunStopsItsProcessAndNeverReadsAsComplete() async throws {
        for cancelBeforeStart in [false, true] {
            let root = tempDir("agent-cancel"); defer { try? FileManager.default.removeItem(atPath: root) }
            let agent = try slowAgent(root)
            let provider = CodexSessionProvider(id: "codex", command: agent.path, policy: AgentSessionPolicy(allowedRoots: [root]),
                                                dialect: CodexAgentDialect())
            let box = Box()
            let request = body("Plan it", mode: "plan", workdir: root + "/repo")
            let began = Date()
            let run = Task { try await provider.chat(model: "codex-agent", body: request) { box.append($0) } }
            if cancelBeforeStart { run.cancel() } else {
                try await Task.sleep(nanoseconds: 500_000_000)
                run.cancel()
            }
            var threw = false
            do { try await run.value } catch { threw = true }
            XCTAssertLessThan(Date().timeIntervalSince(began), 5, "stopped promptly (cancel before start: \(cancelBeforeStart))")
            XCTAssertTrue(threw, "a stopped run reports that it was stopped (cancel before start: \(cancelBeforeStart))")
            XCTAssertFalse(box.text.contains("[DONE]"), "a stopped run never reads as complete")
            XCTAssertFalse(FileManager.default.fileExists(atPath: agent.marker), "the agent process did not run on")
        }
    }

    /// M3: the CLI providers' blocking wait ends the child process when its task is cancelled.
    func testCLIWaitTerminatesTheProcessWhenCancelled() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["20"]
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let began = Date()
        let wait = Task { try LocalCLIProvider.waitForExit(process, exited, timeout: 300) }
        try await Task.sleep(nanoseconds: 200_000_000)
        wait.cancel()
        do { try await wait.value; XCTFail("a cancelled wait returned normally") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal, "the child was terminated")
    }

    func testPolicyLinesAreNotModelNames() {
        XCTAssertTrue(["/p", "build:/p", "allow:swift test"].allSatisfy(AgentSessionPolicy.isPolicyLine))
        XCTAssertFalse(["gpt-5", "o3", "build", "allow"].contains(where: AgentSessionPolicy.isPolicyLine))
    }

    func testTheGovernanceCoreNamesNoProvider() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PhoneClawGateway/AgentSession.swift"), encoding: .utf8)
        for name in ["Claude", "Codex", "OpenAI", "Anthropic", "Gemini", "ChatGPT", "Ollama"] {
            XCTAssertNil(source.range(of: name), "\(name) in the provider-neutral core")
        }
    }
}
