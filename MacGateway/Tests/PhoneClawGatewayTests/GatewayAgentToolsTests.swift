import XCTest
import NetRunnerIsolation
@testable import PhoneClawGateway

// agent_ask and agent_task on the tool surface, with a stand-in agent: no agent program is started
// and nothing is sent anywhere. What is proven here is the Gateway's side: the folder rule, the
// fingerprint rule, what the owner is shown, the single running slot, stop, and the account of
// changed files. That a real agent stays inside the folder is NOT proven here.

private final class StandInAgent: GatewayAgentRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var runs: [GatewayAgentRun] = []
    var cannotHold: [String: String] = [:]
    var reply = "The entry point is main.swift."
    var exitCode: Int32 = 0
    var timedOut = false
    var refuseAtStart: String?
    /// Done inside the folder while "running", as an agent's edits would be.
    var work: (@Sendable (String) -> Void)?
    var hold: DispatchSemaphore?
    var reportPid: pid_t?

    func refusal(_ agent: GatewayAgentKind, mode: AgentWorkMode) -> String? { cannotHold[agent.rawValue + ":" + mode.rawValue] }

    func run(_ run: GatewayAgentRun, onStart: @escaping @Sendable (pid_t) -> Void) async -> GatewayAgentResult {
        lock.lock(); runs.append(run); lock.unlock()
        if let refuseAtStart { return GatewayAgentResult(text: "", exitCode: nil, refused: refuseAtStart) }
        if let pid = reportPid { onStart(pid) }
        work?(run.workspace)
        if let hold {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { hold.wait(); c.resume() }
            }
        }
        return GatewayAgentResult(text: reply, exitCode: exitCode, timedOut: timedOut, receipt: "run-agent-test", rawOutput: Data(reply.utf8))
    }
}

private struct NoCommands: GatewayCommandRunning {
    func runBuild(workspace: String, command: String, receiptsDir: String, developerDir: String?,
                  onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        XCTFail("an agent tool must not run a build itself"); return (Self.receipt, Data())
    }
    func run(_ request: IsolatedCommandRequest,
             onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        XCTFail("an agent tool must not run a command itself"); return (Self.receipt, Data())
    }
    static let receipt = BuildReceipt(id: "x", command: "", workspace: "", backend: "none", startedAt: Date(), endedAt: Date(),
                                      exitCode: 0, timedOut: false, refused: nil, outputSHA256: "", outputPath: "")
}

final class GatewayAgentToolsTests: XCTestCase {
    private var root = ""
    private var home = ""
    private var project = ""
    private var stateDir = ""
    private var agent = StandInAgent()
    private var power = GatewayAgentSwitch(path: nil, initiallyOn: true)
    private var audit = GatewayToolAudit(directory: nil)
    private var surface: GatewayToolSurface!
    private let phone = SealedDeviceRecord(deviceID: "device-a", name: "Phone", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture)
    private let other = SealedDeviceRecord(deviceID: "device-b", name: "Other", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture)

    override func setUpWithError() throws {
        root = BuildWorkerConfig.realPath(NSTemporaryDirectory()) + "/gw-agent-" + UUID().uuidString
        home = root + "/home"
        project = home + "/code/app"
        stateDir = root + "/state"
        for dir in [project, stateDir, home + "/.ssh", home + "/code/other"] {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        try "let a = 1\n".write(toFile: project + "/main.swift", atomically: true, encoding: .utf8)
        agent = StandInAgent()
        power = GatewayAgentSwitch(path: nil, initiallyOn: true)
        audit = GatewayToolAudit(directory: nil)
        let registry = GatewayWorkspaceRegistry(path: nil, home: home, stateDir: stateDir)
        let environment = GatewayToolEnvironment(registry: registry, home: home, stateDir: stateDir, developerDir: nil,
                                                 commands: NoCommands(), clock: { Date() })
        surface = GatewayToolSurface(power: power, environment: environment, audit: audit,
                                     tools: GatewayTools.standard() + GatewayTools.agents(runner: agent))
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    // MARK: Helpers

    private func call(_ tool: String, _ arguments: [String: Any] = [:], device: SealedDeviceRecord? = nil) async -> (text: String, isError: Bool, info: [String: Any]) {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                                "params": ["name": tool, "arguments": arguments]])
        let reply = await surface.handle(body, device: device ?? phone) ?? [:]
        let result = reply["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, (result["isError"] as? Bool) ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }

    private func approve(_ info: [String: Any], biometric: Bool = true, device: SealedDeviceRecord? = nil) async -> (status: Int, text: String, info: [String: Any]) {
        let body = try! JSONSerialization.data(withJSONObject: ["pending_id": info["pending_id"] ?? "", "digest": info["digest"] ?? "",
                                                                "biometric": biometric])
        let (status, reply) = await surface.approve(body, device: device ?? phone)
        let text = ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (status, text, reply["structuredContent"] as? [String: Any] ?? [:])
    }

    private func registerProject() async {
        let asked = await call("workspace_register", ["path": project])
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 200)
    }

    // MARK: Listing and the off switch

    func testAgentToolsAreListedWithTheAgentRule() async {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let reply = await surface.handle(body, device: phone) ?? [:]
        let tools = (reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        for name in ["agent_ask", "agent_task"] {
            let tool = tools.first { ($0["name"] as? String) == name }
            XCTAssertNotNil(tool, name)
            let meta = tool?["_meta"] as? [String: Any]
            XCTAssertEqual(meta?["netrunner/class"] as? String, "agent")
            XCTAssertEqual(meta?["netrunner/approval"] as? String, "first-time-in-session")
            XCTAssertEqual((tool?["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, false)
        }
    }

    func testNothingStartsWhileTheSurfaceIsOff() async {
        await registerProject()
        power.set(false)
        let result = await call("agent_ask", ["workspace": project, "question": "What is here?"])
        XCTAssertEqual(result.info["status"] as? String, "off")
        XCTAssertTrue(agent.runs.isEmpty)
    }

    // MARK: Folder rule (D2)

    func testAnAgentCannotBeStartedOutsideARegisteredFolder() async {
        for (tool, key) in [("agent_ask", "question"), ("agent_task", "task")] {
            for folder in [project, home, home + "/.ssh", home + "/code/other", "/etc"] {
                let result = await call(tool, ["workspace": folder, key: "Look around."])
                XCTAssertTrue(result.isError, "\(tool) \(folder)")
                XCTAssertEqual(result.info["status"] as? String, "refused", "\(tool) \(folder)")
            }
        }
        await registerProject()
        let sibling = await call("agent_ask", ["workspace": home + "/code/other", "question": "Look around."])
        XCTAssertEqual(sibling.info["status"] as? String, "refused", "registering one folder registers no other")
        XCTAssertTrue(agent.runs.isEmpty)
    }

    // MARK: agent_ask (D1: fingerprint per agent session)

    func testAskWaitsForTheFingerprintAndShowsTheQuestion() async {
        await registerProject()
        let asked = await call("agent_ask", ["workspace": project, "question": "Where does the app start?"])
        XCTAssertFalse(asked.isError)
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        let preview = asked.info["preview"] as? String ?? ""
        XCTAssertTrue(preview.contains("Folder: \(project)"))
        XCTAssertTrue(preview.contains("Claude Code"))
        XCTAssertTrue(preview.contains("Where does the app start?"))
        XCTAssertTrue(preview.contains("cannot edit files or run commands"))
        XCTAssertTrue(preview.contains("model service"), "the owner is told the question leaves this Mac")
        XCTAssertTrue(agent.runs.isEmpty, "nothing starts before approval")

        let withoutFinger = await approve(asked.info, biometric: false)
        XCTAssertEqual(withoutFinger.status, 403)
        XCTAssertTrue(agent.runs.isEmpty)

        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 200)
        XCTAssertEqual(agent.runs.count, 1)
        XCTAssertEqual(agent.runs[0].mode, .plan)
        XCTAssertEqual(agent.runs[0].workspace, project)
        XCTAssertEqual(agent.runs[0].prompt, "Where does the app start?")
        XCTAssertTrue(agent.runs[0].commands.isEmpty, "a question never grants a command")
        XCTAssertNotNil(agent.runs[0].conversation.flatMap(UUID.init(uuidString:)))
        XCTAssertTrue(done.text.contains("The entry point is main.swift."))
        XCTAssertTrue(done.text.contains("conversation \(agent.runs[0].conversation ?? "?")"))
        XCTAssertFalse(done.text.contains("FILES"), "a question reports no file changes")
    }

    func testAskDoesNotAskAgainInTheSameSessionForTheSameAgentAndFolder() async {
        await registerProject()
        let first = await call("agent_ask", ["workspace": project, "question": "One?"])
        _ = await approve(first.info)
        let second = await call("agent_ask", ["workspace": project, "question": "Two?"])
        XCTAssertEqual(second.info["status"] as? String, "done")
        XCTAssertEqual(agent.runs.map(\.prompt), ["One?", "Two?"])

        // Another agent on the same folder is another session to approve.
        let codex = await call("agent_ask", ["workspace": project, "question": "Three?", "agent": "codex"])
        XCTAssertEqual(codex.info["status"] as? String, "approval_required")

        // The phone's stop ends the session; the approval ends with it.
        _ = surface.stop(device: phone)
        let afterStop = await call("agent_ask", ["workspace": project, "question": "Four?"])
        XCTAssertEqual(afterStop.info["status"] as? String, "approval_required")
        XCTAssertEqual(agent.runs.count, 2)
    }

    func testAnApprovedAskDoesNotCoverATaskOrAnotherDevice() async {
        await registerProject()
        let ask = await call("agent_ask", ["workspace": project, "question": "One?"])
        _ = await approve(ask.info)
        let task = await call("agent_task", ["workspace": project, "task": "Rename a to b."])
        XCTAssertEqual(task.info["status"] as? String, "approval_required", "reading was approved, editing was not")
        let otherPhone = await call("agent_ask", ["workspace": project, "question": "One?"], device: other)
        XCTAssertEqual(otherPhone.info["status"] as? String, "approval_required")
        let stolen = await approve(task.info, device: other)
        XCTAssertNotEqual(stolen.status, 200, "one device cannot approve another device's request")
        XCTAssertEqual(agent.runs.count, 1)
    }

    func testAConversationCanBeContinuedOnlyWithAnIdOfTheRightForm() async {
        await registerProject()
        let first = await call("agent_ask", ["workspace": project, "question": "One?"])
        _ = await approve(first.info)
        let id = agent.runs[0].conversation ?? ""
        let next = await call("agent_ask", ["workspace": project, "question": "And then?", "conversation": id])
        XCTAssertEqual(next.info["status"] as? String, "done")
        XCTAssertEqual(agent.runs[1].conversation, id)
        let bad = await call("agent_ask", ["workspace": project, "question": "x", "conversation": "../../etc/passwd"])
        XCTAssertEqual(bad.info["status"] as? String, "refused")
        XCTAssertEqual(agent.runs.count, 2)
    }

    // MARK: agent_task (stricter than D1: every distinct task asks)

    func testEveryDistinctTaskAsksAndShowsTheExactTask() async {
        await registerProject()
        let asked = await call("agent_task", ["workspace": project, "task": "Rename a to b.", "commands": ["swift test"]])
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        let preview = asked.info["preview"] as? String ?? ""
        XCTAssertTrue(preview.contains("Task:\nRename a to b."))
        XCTAssertTrue(preview.contains("EDIT files in this folder"))
        XCTAssertTrue(preview.contains("  swift test"))
        XCTAssertTrue(preview.contains("cannot publish, deploy, push"))
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 200)
        XCTAssertEqual(agent.runs.last?.mode, .build)
        XCTAssertEqual(agent.runs.last?.commands, ["swift test"])

        let different = await call("agent_task", ["workspace": project, "task": "Delete main.swift.", "commands": ["swift test"]])
        XCTAssertEqual(different.info["status"] as? String, "approval_required", "a new task is a new approval")
        let moreCommands = await call("agent_task", ["workspace": project, "task": "Rename a to b.", "commands": ["swift test", "swift build"]])
        XCTAssertEqual(moreCommands.info["status"] as? String, "approval_required", "the same task with more commands is a new approval")
        XCTAssertEqual(agent.runs.count, 1)
    }

    func testATaskMayNameOnlyBuildAndTestCommands() async {
        await registerProject()
        for command in ["rm -rf .", "git push", "swift test; curl example.com", "swift test | sh", "sudo make", "make deploy",
                        "curl example.com", "swift test $(id)", "xcodebuild `id`", "swift test > /etc/hosts"] {
            let result = await call("agent_task", ["workspace": project, "task": "Run it.", "commands": [command]])
            XCTAssertEqual(result.info["status"] as? String, "refused", command)
        }
        let many = await call("agent_task", ["workspace": project, "task": "Run it.", "commands": Array(repeating: "swift test", count: 7)])
        XCTAssertEqual(many.info["status"] as? String, "refused")
        XCTAssertTrue(agent.runs.isEmpty)
    }

    func testTheReplyListsWhatTheAgentCreatedChangedAndRemoved() async throws {
        await registerProject()
        try "old".write(toFile: project + "/notes.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: project + "/.git", withIntermediateDirectories: true)
        agent.work = { folder in
            try? "let a = 1\nlet b = 2\n".write(toFile: folder + "/main.swift", atomically: true, encoding: .utf8)
            try? "new".write(toFile: folder + "/Added.swift", atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: folder + "/notes.txt")
            try? "ref".write(toFile: folder + "/.git/HEAD", atomically: true, encoding: .utf8)
        }
        agent.reply = "Done."
        let asked = await call("agent_task", ["workspace": project, "task": "Tidy up."])
        let done = await approve(asked.info)
        XCTAssertTrue(done.text.contains("CREATED (1):\n  Added.swift"), done.text)
        XCTAssertTrue(done.text.contains("CHANGED (1):\n  main.swift"), done.text)
        XCTAssertTrue(done.text.contains("REMOVED (1):\n  notes.txt"), done.text)
        XCTAssertFalse(done.text.contains(".git/HEAD"), "repository internals are not listed as the owner's files")
    }

    func testATaskThatTouchedNothingSaysSo() async {
        await registerProject()
        let asked = await call("agent_task", ["workspace": project, "task": "Look only."])
        let done = await approve(asked.info)
        XCTAssertTrue(done.text.contains("FILES: nothing in the folder was created, changed or removed."))
    }

    // MARK: Agents the runner cannot hold

    func testAnAgentThatCannotBeHeldToTheModeIsRefusedBeforeTheOwnerIsAsked() async {
        await registerProject()
        agent.cannotHold["codex:build"] = "Codex cannot be kept to editing one folder on this Mac, so it is not offered for tasks."
        let task = await call("agent_task", ["workspace": project, "task": "Rename a to b.", "agent": "codex"])
        XCTAssertEqual(task.info["status"] as? String, "refused")
        XCTAssertTrue(task.text.contains("not offered for tasks"))
        XCTAssertTrue(task.text.contains("Nothing ran."))
        let unknown = await call("agent_ask", ["workspace": project, "question": "x", "agent": "gemini"])
        XCTAssertEqual(unknown.info["status"] as? String, "refused")
        XCTAssertTrue(agent.runs.isEmpty)
    }

    func testAnAgentThatBecameUnavailableAfterApprovalStartsNothing() async {
        await registerProject()
        let asked = await call("agent_ask", ["workspace": project, "question": "One?"])
        agent.cannotHold["claude-code:plan"] = "Claude Code is not installed on this Mac."
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 409)
        XCTAssertTrue(agent.runs.isEmpty)
    }

    func testARunnerRefusalAtStartIsReportedAsNothingRan() async {
        await registerProject()
        agent.refuseAtStart = "Claude Code could not be started."
        let asked = await call("agent_task", ["workspace": project, "task": "Tidy up."])
        let done = await approve(asked.info)
        XCTAssertTrue(done.text.contains("REFUSED: Claude Code could not be started. Nothing ran."))
        XCTAssertFalse(done.text.contains("FILES"))
    }

    // MARK: Results

    func testAFailedTimedOutOrSilentAgentIsAnError() async {
        await registerProject()
        agent.exitCode = 3
        let failed = await approve((await call("agent_ask", ["workspace": project, "question": "One?"])).info)
        XCTAssertTrue(failed.text.contains("exit 3"))
        agent.exitCode = 0; agent.timedOut = true
        let late = await call("agent_ask", ["workspace": project, "question": "Two?", "timeout_seconds": 45])
        XCTAssertTrue(late.isError)
        XCTAssertTrue(late.text.contains("Stopped after 45 seconds"))
        agent.timedOut = false; agent.reply = "  \n"
        let silent = await call("agent_ask", ["workspace": project, "question": "Three?"])
        XCTAssertTrue(silent.isError)
        XCTAssertTrue(silent.text.contains("returned no text"))
    }

    func testSecretsInTheAgentsReplyAreRemovedBeforeItLeavesTheMac() async {
        await registerProject()
        agent.reply = "The key is " + "AKIA" + "IOSFODNN7EXAMPLE" + " as configured."
        let done = await approve((await call("agent_ask", ["workspace": project, "question": "One?"])).info)
        XCTAssertFalse(done.text.contains("AKIA" + "IOSFODNN7EXAMPLE"))
        XCTAssertGreaterThan(done.info["redactions"] as? Int ?? 0, 0)
    }

    func testTimeoutIsBoundedAndThePromptHasALimit() async {
        await registerProject()
        let asked = await call("agent_ask", ["workspace": project, "question": "One?", "timeout_seconds": 99_999])
        _ = await approve(asked.info)
        XCTAssertEqual(agent.runs.last?.timeout, 1800)
        let long = await call("agent_task", ["workspace": project, "task": String(repeating: "x", count: 20_001)])
        XCTAssertEqual(long.info["status"] as? String, "refused")
        let empty = await call("agent_task", ["workspace": project, "task": "   "])
        XCTAssertEqual(empty.info["status"] as? String, "refused")
    }

    // MARK: One at a time, and stop

    func testOnlyOneAgentRunsAtATimeAndThePhoneCanStopIt() async {
        await registerProject()
        let gate = DispatchSemaphore(value: 0)
        agent.hold = gate
        let first = await call("agent_ask", ["workspace": project, "question": "One?"])
        let surface = self.surface!
        let phone = self.phone
        let info = first.info
        let running = Task { () -> Int in
            let body = try! JSONSerialization.data(withJSONObject: ["pending_id": info["pending_id"] ?? "", "digest": info["digest"] ?? "", "biometric": true])
            return await surface.approve(body, device: phone).status
        }
        // Wait until the stand-in is inside its run.
        for _ in 0..<200 where agent.runs.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(agent.runs.count, 1)
        let second = await call("agent_ask", ["workspace": project, "question": "Two?"])
        XCTAssertEqual(second.info["status"] as? String, "busy")
        let status = surface.status(device: phone)
        XCTAssertEqual((status["running"] as? [String: Any])?["tool"] as? String, "agent_ask")
        let stopped = surface.stop(device: phone)
        XCTAssertEqual(stopped["stopped"] as? String, "agent_ask")
        gate.signal()
        let code = await running.value
        XCTAssertEqual(code, 200)
        XCTAssertEqual(audit.records().last { $0.tool == "agent_ask" && ($0.event == .ran || $0.event == .stopped) }?.event, .stopped)
        XCTAssertEqual(agent.runs.count, 1)
    }

    // MARK: Audit

    func testEveryStepOfAnAgentSessionIsInTheAuditTrailWithoutThePrompt() async {
        await registerProject()
        let asked = await call("agent_task", ["workspace": project, "task": "Use the word marmalade."])
        _ = await approve(asked.info)
        let events = audit.records().filter { $0.tool == "agent_task" }.map(\.event)
        XCTAssertEqual(events, [.approvalRequired, .approved, .ran])
        let all = audit.records().map { "\($0)" }.joined()
        XCTAssertFalse(all.contains("marmalade"), "the trail records that a task ran, not its text")
    }
}

// The real runner, with the program's launch replaced: what would be started, and when it refuses.
final class GatewayAgentRunnerTests: XCTestCase {
    private final class Launches: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [IsolatedCommandRequest] = []
        var output = #"{"type":"assistant","message":{"content":[{"type":"text","text":"It starts in main.swift."}]}}"# + "\n"
            + #"{"type":"result","result":"It starts in main.swift."}"# + "\n"
        var exitCode: Int32 = 0
        func add(_ r: IsolatedCommandRequest) { lock.lock(); requests.append(r); lock.unlock() }
    }

    private let launches = Launches()

    private func runner(version: String? = "2.1.320 (Claude Code)", installed: Bool = true,
                        conversations: GatewayAgentConversations = GatewayAgentConversations(path: nil)) -> GatewayAgentProcessRunner {
        let launches = self.launches
        return GatewayAgentProcessRunner(conversations: conversations, claudePath: { installed ? "/opt/agent/claude" : nil },
                                         claudeVersion: { _ in version },
                                         launch: { request, onStart in
            launches.add(request); onStart(4242)
            return (BuildReceipt(id: "run-1", command: request.display, workspace: request.workspace, backend: "test", startedAt: Date(),
                                 endedAt: Date(), exitCode: launches.exitCode, timedOut: false, refused: nil, outputSHA256: "", outputPath: ""),
                    Data(launches.output.utf8))
        })
    }

    private func run(_ mode: AgentWorkMode, commands: [String] = [], conversation: String? = "0b0e6a3e-5d0c-4c58-9d4c-0d6f1d2f9a11") -> GatewayAgentRun {
        GatewayAgentRun(agent: .claudeCode, mode: mode, workspace: "/Users/me/code/app", prompt: "--help; rm -rf /", conversation: conversation,
                        commands: commands, timeout: 300, receiptsDir: "/tmp/receipts", home: "/Users/me", developerDir: nil)
    }

    private func value(after flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    func testAskLaunchesWithReadingToolsOnlyAndNoShell() {
        let args = GatewayAgentInvocation.claudeCodeArguments(run(.plan), resume: false)
        XCTAssertEqual(value(after: "--tools", in: args), "Read,Grep,Glob")
        XCTAssertEqual(value(after: "--permission-mode", in: args), "dontAsk")
        XCTAssertEqual(value(after: "--disallowedTools", in: args), "mcp__*")
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertFalse(args.contains("--mcp-config"))
        XCTAssertFalse(args.contains("--allowedTools"), "nothing is pre-approved; reading inside the folder needs no rule")
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"))
        XCTAssertFalse(args.contains("--add-dir"))
    }

    func testTaskMayEditButHasNoShellAndRunsCommandsOnlyThroughTheWorker() throws {
        let plain = GatewayAgentInvocation.claudeCodeArguments(run(.build), resume: false)
        XCTAssertEqual(value(after: "--tools", in: plain), "Read,Grep,Glob,Edit,Write")
        XCTAssertEqual(value(after: "--permission-mode", in: plain), "acceptEdits")
        XCTAssertEqual(value(after: "--disallowedTools", in: plain), "mcp__*", "with no granted command there is no worker either")

        let granted = GatewayAgentInvocation.claudeCodeArguments(run(.build, commands: ["swift test"]), resume: false, worker: "/opt/gw/worker")
        XCTAssertEqual(value(after: "--tools", in: granted), "Read,Grep,Glob,Edit,Write")
        XCTAssertEqual(value(after: "--allowedTools", in: granted), "mcp__netrunner-build__run_granted_command")
        let config = try XCTUnwrap(value(after: "--mcp-config", in: granted))
        let servers = (try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])?["mcpServers"] as? [String: Any]
        XCTAssertEqual(servers?.keys.sorted(), ["netrunner-build"])
        let worker = servers?["netrunner-build"] as? [String: Any]
        XCTAssertEqual(worker?["command"] as? String, "/opt/gw/worker")
        let workerArgs = worker?["args"] as? [String] ?? []
        XCTAssertEqual(value(after: "--workspace", in: workerArgs), "/Users/me/code/app")
        XCTAssertEqual(value(after: "--granted", in: workerArgs), "swift test")
        for args in [plain, granted] {
            XCTAssertFalse(value(after: "--tools", in: args)?.contains("Bash") ?? true)
            XCTAssertTrue(args.contains("--strict-mcp-config"))
        }
    }

    func testEveryLaunchCarriesTheFolderLimitAndTheDenials() throws {
        for mode in [AgentWorkMode.plan, .build] {
            let args = GatewayAgentInvocation.claudeCodeArguments(run(mode), resume: false)
            let json = try XCTUnwrap(value(after: "--settings", in: args))
            let permissions = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["permissions"] as? [String: Any]
            XCTAssertEqual(permissions?["blockReadsOutsideWorkingDirectories"] as? Bool, true)
            XCTAssertEqual(permissions?["blockWritesOutsideWorkingDirectories"] as? Bool, true)
            let deny = Set(permissions?["deny"] as? [String] ?? [])
            for rule in ["Read(~/.ssh/**)", "Read(~/.aws/**)", "Read(~/.claude/**)", "Read(~/Documents/**)", "Read(~/Library/**)",
                         "Edit(~/.ssh/**)", "Read(**/.env)", "Read(**/*.pem)", "Edit(**/.git/**)", "Bash", "WebFetch", "WebSearch"] {
                XCTAssertTrue(deny.contains(rule), rule)
            }
            XCTAssertNil(permissions?["allow"], "the settings grant nothing")
        }
        for rel in GatewayProtectedPaths.homeRelative {
            XCTAssertTrue(GatewayAgentInvocation.denyRules().contains("Read(~/\(rel)/**)"), rel)
        }
    }

    func testThePromptIsTheLastArgumentAfterTheSeparator() {
        let args = GatewayAgentInvocation.claudeCodeArguments(run(.plan), resume: false)
        XCTAssertEqual(Array(args.suffix(2)), ["--", "--help; rm -rf /"], "a prompt that looks like a flag stays a prompt")
        XCTAssertEqual(value(after: "--session-id", in: args), "0b0e6a3e-5d0c-4c58-9d4c-0d6f1d2f9a11")
        let resumed = GatewayAgentInvocation.claudeCodeArguments(run(.plan), resume: true)
        XCTAssertEqual(value(after: "--resume", in: resumed), "0b0e6a3e-5d0c-4c58-9d4c-0d6f1d2f9a11")
        XCTAssertFalse(resumed.contains("--session-id"))
    }

    func testVersionGate() {
        XCTAssertEqual(GatewayAgentInvocation.parseVersion("2.1.320 (Claude Code)") ?? [], [2, 1, 320])
        XCTAssertNil(GatewayAgentInvocation.parseVersion("command not found"))
        for (version, ok) in [([2, 1, 314], true), ([2, 1, 313], false), ([2, 2, 0], true), ([3, 0, 0], true), ([1, 9, 999], false), ([2, 1], false)] {
            XCTAssertEqual(GatewayAgentInvocation.meetsMinimum(version), ok, "\(version)")
        }
        XCTAssertNil(runner().refusal(.claudeCode, mode: .plan))
        XCTAssertNil(runner().refusal(.claudeCode, mode: .build))
        XCTAssertTrue(runner(version: "2.1.300 (Claude Code)").refusal(.claudeCode, mode: .plan)?.contains("too old") ?? false)
        XCTAssertTrue(runner(version: nil).refusal(.claudeCode, mode: .plan)?.contains("could not be read") ?? false)
        XCTAssertTrue(runner(installed: false).refusal(.claudeCode, mode: .plan)?.contains("not installed") ?? false)
        XCTAssertNotNil(runner().refusal(.claudeCode, mode: .chat))
        XCTAssertNotNil(runner().refusal(.claudeCode, mode: .evaluate))
    }

    func testCodexIsNotOfferedInAnyMode() {
        for mode in AgentWorkMode.allCases {
            XCTAssertTrue(runner().refusal(.codex, mode: mode)?.contains("not offered") ?? false, mode.rawValue)
        }
    }

    func testARunStartsTheProgramInTheFolderAndReadsItsReply() async {
        let result = await runner().run(run(.plan), onStart: { _ in })
        XCTAssertEqual(result.text, "It starts in main.swift.", "streamed text is not repeated by the closing record")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.receipt, "run-1")
        let request = launches.requests[0]
        XCTAssertEqual(request.argv.first, "/opt/agent/claude")
        XCTAssertEqual(request.workspace, "/Users/me/code/app")
        XCTAssertEqual(request.timeout, 300)
        XCTAssertEqual(request.display, "claude-code ask", "the receipt names the kind of run, never the prompt")
        XCTAssertEqual(request.home, "/Users/me")
    }

    func testOnlyAConversationThisMacStartedInThatFolderIsResumed() async {
        let conversations = GatewayAgentConversations(path: nil)
        let r = runner(conversations: conversations)
        _ = await r.run(run(.plan), onStart: { _ in })
        XCTAssertTrue(launches.requests[0].argv.contains("--session-id"))
        _ = await r.run(run(.plan), onStart: { _ in })
        XCTAssertTrue(launches.requests[1].argv.contains("--resume"))
        var elsewhere = run(.plan); elsewhere.workspace = "/Users/me/code/other"
        _ = await r.run(elsewhere, onStart: { _ in })
        XCTAssertTrue(launches.requests[2].argv.contains("--session-id"), "the same id in another folder is a new conversation")

        launches.exitCode = 1
        _ = await r.run(run(.plan, conversation: "11111111-2222-4333-8444-555555555555"), onStart: { _ in })
        launches.exitCode = 0
        _ = await r.run(run(.plan, conversation: "11111111-2222-4333-8444-555555555555"), onStart: { _ in })
        XCTAssertTrue(launches.requests[4].argv.contains("--session-id"), "a conversation that failed to start is not resumed")
    }

    func testNothingIsLaunchedWhenTheProgramIsTooOldOrIsCodex() async {
        let old = await runner(version: "2.0.0").run(run(.build), onStart: { _ in })
        XCTAssertNotNil(old.refused)
        var codex = run(.plan); codex.agent = .codex
        let refused = await runner().run(codex, onStart: { _ in })
        XCTAssertNotNil(refused.refused)
        XCTAssertTrue(launches.requests.isEmpty)
    }

    func testReplyIgnoresLinesThatAreNotTheAgentsRecords() {
        let noise = "warning: something on stderr\n{\"type\":\"system\"}\n{\"type\":\"result\",\"result\":\"Only the result.\"}\n"
        XCTAssertEqual(GatewayAgentProcessRunner.reply(from: Data(noise.utf8)), "Only the result.")
        XCTAssertEqual(GatewayAgentProcessRunner.reply(from: Data("garbage".utf8)), "")
    }
}
