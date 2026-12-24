import XCTest
import CryptoKit
import NetRunnerIsolation
@testable import PhoneClawGateway

// The Gateway's MCP tool surface, driven in-process: rules, approval binding, protected paths,
// redaction, audit and stop. Commands go to a spy here; GatewayToolIsolationTests runs real ones.

private final class SpyCommands: GatewayCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var builds: [String] = []
    private(set) var requests: [IsolatedCommandRequest] = []
    var output = "ok\n"
    var exitCode: Int32 = 0
    /// When set, a run reports this process id and waits until it is signalled to finish.
    var hold: DispatchSemaphore?
    var reportPid: pid_t?

    private func receipt(_ command: String, _ workspace: String) -> BuildReceipt {
        BuildReceipt(id: "run-test", command: command, workspace: workspace, backend: "spy", startedAt: Date(), endedAt: Date(),
                     exitCode: exitCode, timedOut: false, refused: nil, outputSHA256: "", outputPath: "")
    }

    func runBuild(workspace: String, command: String, receiptsDir: String, developerDir: String?,
                  onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        lock.lock(); builds.append(command); lock.unlock()
        return (receipt(command, workspace), Data(output.utf8))
    }

    func run(_ request: IsolatedCommandRequest,
             onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        lock.lock(); requests.append(request); lock.unlock()
        if let pid = reportPid { onStart(pid) }
        if let hold {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { hold.wait(); c.resume() }
            }
        }
        return (receipt(request.display, request.workspace), Data(output.utf8))
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
}

final class GatewayToolSurfaceTests: XCTestCase {
    private var root = ""
    private var home = ""
    private var project = ""
    private var stateDir = ""
    private var commands = SpyCommands()
    private var clock = TestClock()
    private var power = GatewayAgentSwitch(path: nil, initiallyOn: true)
    private var audit = GatewayToolAudit(directory: nil)
    private var surface: GatewayToolSurface!
    private let phone = SealedDeviceRecord(deviceID: "device-a", name: "Phone", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture)
    private let other = SealedDeviceRecord(deviceID: "device-b", name: "Other", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture)

    override func setUpWithError() throws {
        root = BuildWorkerConfig.realPath(NSTemporaryDirectory()) + "/gw-tools-" + UUID().uuidString
        home = root + "/home"
        project = home + "/code/app"
        stateDir = root + "/state"
        for dir in [project, stateDir, home + "/.ssh", home + "/Documents/notes"] {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        try "let a = 1\nlet b = 2\n".write(toFile: project + "/main.swift", atomically: true, encoding: .utf8)
        try "KEY=abc".write(toFile: project + "/.env", atomically: true, encoding: .utf8)
        try "PRIVATE".write(toFile: home + "/.ssh/id_ed25519", atomically: true, encoding: .utf8)
        commands = SpyCommands(); clock = TestClock()
        power = GatewayAgentSwitch(path: nil, initiallyOn: true)
        audit = GatewayToolAudit(directory: nil)
        let clock = self.clock
        let registry = GatewayWorkspaceRegistry(path: nil, home: home, stateDir: stateDir)
        let environment = GatewayToolEnvironment(registry: registry, home: home, stateDir: stateDir, developerDir: nil,
                                                 commands: commands, clock: { clock.now })
        surface = GatewayToolSurface(power: power, environment: environment, audit: audit, tools: GatewayTools.standard())
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    // MARK: Helpers

    private func rpc(_ method: String, _ params: [String: Any] = [:], device: SealedDeviceRecord? = nil) async -> [String: Any] {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return await surface.handle(body, device: device ?? phone) ?? [:]
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:], device: SealedDeviceRecord? = nil) async -> (text: String, isError: Bool, info: [String: Any]) {
        let reply = await rpc("tools/call", ["name": tool, "arguments": arguments], device: device)
        let result = reply["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, (result["isError"] as? Bool) ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }

    private func approve(_ info: [String: Any], digest: String? = nil, biometric: Bool = true,
                         device: SealedDeviceRecord? = nil) async -> (status: Int, body: [String: Any]) {
        let body = try! JSONSerialization.data(withJSONObject: ["pending_id": info["pending_id"] ?? "", "digest": digest ?? info["digest"] ?? "",
                                                                "biometric": biometric])
        return await surface.approve(body, device: device ?? phone)
    }

    private func text(_ body: [String: Any]) -> String {
        ((body["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    /// Registers the project folder the way the owner does: ask, then approve.
    private func registerProject() async {
        let asked = await call("workspace_register", ["path": project])
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 200, "\(done.body)")
    }

    // MARK: Off switch

    func testShipsOffAndRefusesEverythingWhileOff() async {
        XCTAssertFalse(GatewayAgentSwitch(path: stateDir + "/agent-tools.json").isOn, "the surface ships off")
        power.set(false)
        let list = await rpc("tools/list")
        XCTAssertEqual(((list["result"] as? [String: Any])?["tools"] as? [Any])?.count, 0)
        let result = await call("mac_status")
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.info["status"] as? String, "off")
        XCTAssertEqual(audit.records().last?.event, .switchedOff)
    }

    func testSwitchPersistsOnlyWhatTheMacWrote() {
        let path = stateDir + "/agent-tools.json"
        let sw = GatewayAgentSwitch(path: path)
        sw.set(true)
        XCTAssertTrue(GatewayAgentSwitch(path: path).isOn)
        try? "not json".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertFalse(GatewayAgentSwitch(path: path).isOn, "an unreadable setting means off")
    }

    func testTurningOffRefusesAnApprovalThatWasWaiting() async {
        let asked = await call("workspace_register", ["path": project])
        power.set(false)
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 409)
        power.set(true)
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 404, "the waiting action did not survive the off switch") }
        XCTAssertTrue(surface.environment.registry.all().isEmpty)
    }

    // MARK: Listing

    func testToolListNamesClassAndApprovalRule() async {
        let list = await rpc("tools/list")
        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"] as? String ?? "", $0) })
        XCTAssertEqual(Set(byName.keys), ["mac_status", "workspace_list", "workspace_register", "workspace_unregister", "files_list",
                                          "files_read", "files_write", "build_run", "shell_run", "simulator_list"])
        func rule(_ name: String) -> String? { (byName[name]?["_meta"] as? [String: Any])?["netrunner/approval"] as? String }
        XCTAssertEqual(rule("mac_status"), "none")
        XCTAssertEqual(rule("files_read"), "none")
        XCTAssertEqual(rule("build_run"), "first-time-in-session")
        XCTAssertEqual(rule("files_write"), "every-time")
        XCTAssertEqual(rule("shell_run"), "every-time")
        XCTAssertEqual(rule("workspace_register"), "every-time")
        for tool in tools {
            let name = tool["name"] as? String ?? ""
            XCTAssertNotNil(name.range(of: "^[a-zA-Z0-9_-]{1,64}$", options: .regularExpression), "\(name) must be a plain tool name")
        }
    }

    func testUnknownToolAndUnknownMethodAreErrors() async {
        let unknownTool = await rpc("tools/call", ["name": "format_disk"])
        XCTAssertEqual((unknownTool["error"] as? [String: Any])?["code"] as? Int, -32602)
        let unknownMethod = await rpc("resources/list")
        XCTAssertEqual((unknownMethod["error"] as? [String: Any])?["code"] as? Int, -32601)
        let garbage = await surface.handle(Data("not json".utf8), device: phone)
        XCTAssertEqual((garbage?["error"] as? [String: Any])?["code"] as? Int, -32700)
    }

    // MARK: Folders (D2: none to start)

    func testNothingIsRegisteredToStartSoNothingCanBeTouched() async {
        XCTAssertTrue(surface.environment.registry.all().isEmpty)
        for (tool, args) in [("files_read", ["workspace": project, "path": "main.swift"]),
                             ("files_list", ["workspace": project]),
                             ("build_run", ["workspace": project, "command": "swift test"]),
                             ("shell_run", ["workspace": project, "command": "ls"])] as [(String, [String: Any])] {
            let result = await call(tool, args)
            XCTAssertTrue(result.isError, tool)
            XCTAssertEqual(result.info["status"] as? String, "refused", tool)
            XCTAssertTrue(result.text.contains("not a registered folder"), result.text)
        }
        XCTAssertTrue(commands.builds.isEmpty && commands.requests.isEmpty)
    }

    func testRegisteringNeedsApprovalEveryTime() async {
        let asked = await call("workspace_register", ["path": project])
        XCTAssertFalse(asked.isError)
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        XCTAssertTrue((asked.info["preview"] as? String ?? "").contains(project))
        XCTAssertTrue(surface.environment.registry.all().isEmpty, "asking registers nothing")
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 200) }
        XCTAssertEqual(surface.environment.registry.all().map(\.path), [project])
        XCTAssertEqual(surface.environment.registry.all().first?.registeredBy, "Phone")
        let again = await call("workspace_register", ["path": project])
        XCTAssertEqual(again.info["status"] as? String, "approval_required", "registration asks every time")
    }

    func testProtectedAndBroadFoldersCannotBeRegistered() async throws {
        try FileManager.default.createDirectory(atPath: home + "/code/other/.git", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: project + "/.git", withIntermediateDirectories: true)
        let outside = root + "/elsewhere"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/code/keys", withDestinationPath: home + "/.ssh")
        for path in [home, home + "/.ssh", home + "/Documents/notes", home + "/code", outside, stateDir,
                     home + "/code/keys", home + "/missing", "relative/path", project + "/main.swift"] {
            let result = await call("workspace_register", ["path": path])
            XCTAssertTrue(result.isError, "\(path) must be refused")
            XCTAssertEqual(result.info["status"] as? String, "refused", path)
        }
        XCTAssertTrue(surface.environment.registry.all().isEmpty)
    }

    // MARK: Reading (no prompt, protected paths, redaction)

    func testReadingRunsWithoutApprovalAndIsAudited() async {
        await registerProject()
        let listed = await call("files_list", ["workspace": project])
        XCTAssertFalse(listed.isError)
        XCTAssertTrue(listed.text.contains("main.swift"))
        XCTAssertTrue(listed.text.contains(".env") && listed.text.contains("not available to tools"))
        let read = await call("files_read", ["workspace": project, "path": "main.swift"])
        XCTAssertFalse(read.isError)
        XCTAssertTrue(read.text.contains("let a = 1"))
        XCTAssertEqual(read.info["status"] as? String, "done")
        XCTAssertEqual(audit.records().filter { $0.event == .ran && $0.tool == "files_read" }.count, 1)
    }

    func testSecretFilesAndEscapesAreRefused() async throws {
        await registerProject()
        try FileManager.default.createSymbolicLink(atPath: project + "/keys", withDestinationPath: home + "/.ssh")
        try FileManager.default.createSymbolicLink(atPath: project + "/outside.txt", withDestinationPath: home + "/.ssh/id_ed25519")
        try FileManager.default.createDirectory(atPath: project + "/.git", withIntermediateDirectories: true)
        try "[remote]".write(toFile: project + "/.git/config", atomically: true, encoding: .utf8)
        for path in [".env", "../../.ssh/id_ed25519", home + "/.ssh/id_ed25519", "keys/id_ed25519", "outside.txt",
                     ".git/config", "deploy.pem", "sub/../../../.ssh/id_ed25519"] {
            let result = await call("files_read", ["workspace": project, "path": path])
            XCTAssertTrue(result.isError, "\(path) must be refused")
            XCTAssertFalse(result.text.contains("PRIVATE"), path)
            XCTAssertFalse(result.text.contains("KEY=abc"), path)
        }
    }

    func testSecretsInReturnedTextAreRedacted() async throws {
        await registerProject()
        let body = "token = \"gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789\"\nurl = https://user:hunter2pass@example.com/x\nplain line\n"
        try body.write(toFile: project + "/config.txt", atomically: true, encoding: .utf8)
        let read = await call("files_read", ["workspace": project, "path": "config.txt"])
        XCTAssertFalse(read.text.contains("gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789"))
        XCTAssertFalse(read.text.contains("hunter2pass"))
        XCTAssertTrue(read.text.contains("plain line"))
        XCTAssertGreaterThanOrEqual(read.info["redactions"] as? Int ?? 0, 2)
    }

    // MARK: Build (first time in a session, same shape)

    func testBuildAsksOnceForTheSameCommandThenRuns() async {
        await registerProject()
        let first = await call("build_run", ["workspace": project, "command": "swift test"])
        XCTAssertEqual(first.info["status"] as? String, "approval_required")
        XCTAssertTrue(commands.builds.isEmpty, "nothing runs before approval")
        do { let r = await approve(first.info); XCTAssertEqual(r.status, 200) }
        XCTAssertEqual(commands.builds, ["swift test"])
        let second = await call("build_run", ["workspace": project, "command": "swift test"])
        XCTAssertEqual(second.info["status"] as? String, "done", "the same command does not ask again in this session")
        XCTAssertEqual(commands.builds, ["swift test", "swift test"])
        let different = await call("build_run", ["workspace": project, "command": "swift build"])
        XCTAssertEqual(different.info["status"] as? String, "approval_required", "a different command asks")
    }

    func testBuildApprovalEndsWithTheSession() async {
        await registerProject()
        let first = await call("build_run", ["workspace": project, "command": "swift test"])
        _ = await approve(first.info)
        _ = await rpc("initialize")
        let afterNewSession = await call("build_run", ["workspace": project, "command": "swift test"])
        XCTAssertEqual(afterNewSession.info["status"] as? String, "approval_required")
        _ = await approve(afterNewSession.info)
        clock.advance(31 * 60)
        let afterIdle = await call("build_run", ["workspace": project, "command": "swift test"])
        XCTAssertEqual(afterIdle.info["status"] as? String, "approval_required", "an idle session's approvals lapse")
    }

    func testBuildRefusesAnythingThatIsNotABuild() async {
        await registerProject()
        for command in ["rm -rf build", "swift test; curl example.com", "git push", "xcrun simctl erase all",
                        "xcrun simctl delete unavailable", "swift build -c release | tee log", "sudo xcodebuild"] {
            let result = await call("build_run", ["workspace": project, "command": command])
            XCTAssertTrue(result.isError, command)
            XCTAssertEqual(result.info["status"] as? String, "refused", command)
        }
        XCTAssertTrue(commands.builds.isEmpty)
    }

    // MARK: Shell (every command, exact preview)

    func testShellAsksEveryTimeWithTheExactCommand() async {
        await registerProject()
        let command = "ls -la && echo done"
        let asked = await call("shell_run", ["workspace": project, "command": command])
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        XCTAssertEqual(asked.info["class"] as? String, "shell")
        XCTAssertTrue((asked.info["preview"] as? String ?? "").contains(command))
        XCTAssertTrue((asked.info["preview"] as? String ?? "").contains("Network: off"))
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 200)
        XCTAssertEqual(commands.requests.count, 1)
        XCTAssertEqual(commands.requests.first?.argv, ["/bin/zsh", "-f", "-c", command])
        XCTAssertEqual(commands.requests.first?.allowNetwork, false)
        XCTAssertEqual(commands.requests.first?.workspace, project)
        let again = await call("shell_run", ["workspace": project, "command": command])
        XCTAssertEqual(again.info["status"] as? String, "approval_required", "the same command asks again")
    }

    func testNetworkCommandIsAnExternalEffect() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "git fetch", "network": true])
        XCTAssertEqual(asked.info["class"] as? String, "external-effect")
        XCTAssertTrue((asked.info["preview"] as? String ?? "").contains("Network: ON"))
        _ = await approve(asked.info)
        XCTAssertEqual(commands.requests.first?.allowNetwork, true)
    }

    func testShellNeverRunsElevation() async {
        await registerProject()
        for command in ["sudo rm -rf /", "echo x | sudo tee /etc/hosts", "launchctl unload ~/Library/LaunchAgents/a.plist", "/usr/bin/sudo -n true"] {
            let result = await call("shell_run", ["workspace": project, "command": command])
            XCTAssertEqual(result.info["status"] as? String, "refused", command)
        }
        XCTAssertTrue(commands.requests.isEmpty)
    }

    func testCommandOutputIsRedactedBeforeItLeaves() async {
        await registerProject()
        commands.output = "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMIK7" + "MDENGbPxRfiCYEXAMPLEKEY\nAK" + "IAIOSFODNN7EXAMPLE\nfine\n"
        let asked = await call("shell_run", ["workspace": project, "command": "env"])
        let done = await approve(asked.info)
        let out = text(done.body)
        XCTAssertFalse(out.contains("wJalrXUtn" + "FEMI"))
        XCTAssertFalse(out.contains("AK" + "IAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(out.contains("fine"))
    }

    // MARK: Approval binding

    func testApprovalWorksOnceAndOnlyWithTheShownDigest() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "ls"])
        let wrong = await approve(asked.info, digest: String(repeating: "0", count: 64))
        XCTAssertEqual(wrong.status, 403)
        XCTAssertEqual(wrong.body["error"] as? String, "digest_mismatch")
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 404, "a wrong digest uses the request up") }
        XCTAssertTrue(commands.requests.isEmpty)

        let second = await call("shell_run", ["workspace": project, "command": "ls"])
        do { let r = await approve(second.info); XCTAssertEqual(r.status, 200) }
        do { let r = await approve(second.info); XCTAssertEqual(r.status, 404, "an approval cannot be replayed") }
        XCTAssertEqual(commands.requests.count, 1)
    }

    func testApprovalNeedsBiometricAndTheSameDeviceAndSession() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "ls"])
        let noBio = await approve(asked.info, biometric: false)
        XCTAssertEqual(noBio.body["error"] as? String, "biometric_required")
        let otherDevice = await approve(asked.info, device: other)
        XCTAssertEqual(otherDevice.body["error"] as? String, "wrong_device")
        XCTAssertTrue(commands.requests.isEmpty)
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 200, "neither refusal used the request up") }

        let stale = await call("shell_run", ["workspace": project, "command": "ls"])
        _ = await rpc("initialize")
        do { let r = await approve(stale.info); XCTAssertEqual(r.status, 404, "a new session drops what was waiting") }
    }

    func testApprovalExpires() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "ls"])
        clock.advance(121)
        let late = await approve(asked.info)
        XCTAssertEqual(late.status, 410)
        XCTAssertTrue(commands.requests.isEmpty)
        XCTAssertTrue(audit.records().contains { $0.event == .expired })
    }

    func testDeclineRemovesTheAction() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "ls"])
        let body = try! JSONSerialization.data(withJSONObject: ["pending_id": asked.info["pending_id"] ?? ""])
        XCTAssertEqual(surface.decline(body, device: phone).status, 200)
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 404) }
        XCTAssertTrue(commands.requests.isEmpty)
        XCTAssertTrue(audit.records().contains { $0.event == .declined })
    }

    // MARK: Writing (per batch, with a diff, bound to current contents)

    func testWriteShowsADiffAndWritesOnlyAfterApproval() async throws {
        await registerProject()
        let asked = await call("files_write", ["workspace": project, "edits": [
            ["path": "main.swift", "content": "let a = 1\nlet b = 3\n"], ["path": "docs/new.md", "content": "# New\n"]]])
        XCTAssertEqual(asked.info["status"] as? String, "approval_required")
        let preview = asked.info["preview"] as? String ?? ""
        XCTAssertTrue(preview.contains("- 2: let b = 2") && preview.contains("+ 2: let b = 3"), preview)
        XCTAssertTrue(preview.contains("NEW FILE docs/new.md"), preview)
        XCTAssertEqual(try String(contentsOfFile: project + "/main.swift", encoding: .utf8), "let a = 1\nlet b = 2\n")
        do { let r = await approve(asked.info); XCTAssertEqual(r.status, 200) }
        XCTAssertEqual(try String(contentsOfFile: project + "/main.swift", encoding: .utf8), "let a = 1\nlet b = 3\n")
        XCTAssertEqual(try String(contentsOfFile: project + "/docs/new.md", encoding: .utf8), "# New\n")
    }

    func testWriteIsRefusedWhenTheFileChangedAfterThePreview() async throws {
        await registerProject()
        let asked = await call("files_write", ["workspace": project, "edits": [["path": "main.swift", "content": "let a = 9\n"]]])
        try "someone else edited this\n".write(toFile: project + "/main.swift", atomically: true, encoding: .utf8)
        let done = await approve(asked.info)
        XCTAssertEqual(done.status, 409)
        XCTAssertEqual(done.body["error"] as? String, "changed_since_preview")
        XCTAssertEqual(try String(contentsOfFile: project + "/main.swift", encoding: .utf8), "someone else edited this\n")
    }

    func testWriteRefusesSecretsRepositoryInternalsAndEscapes() async throws {
        await registerProject()
        try FileManager.default.createSymbolicLink(atPath: project + "/keys", withDestinationPath: home + "/.ssh")
        for path in [".env", ".git/hooks/pre-commit", "../outside.txt", "keys/authorized_keys", "cert.p12", home + "/.ssh/config"] {
            let result = await call("files_write", ["workspace": project, "edits": [["path": path, "content": "x"]]])
            XCTAssertEqual(result.info["status"] as? String, "refused", path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/.ssh/authorized_keys"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/code/outside.txt"))
    }

    // MARK: One at a time, stop, revoke

    func testOnlyOneHeavyActionRunsAndStopEndsIt() async throws {
        await registerProject()
        let hold = DispatchSemaphore(value: 0)
        commands.hold = hold
        let asked = await call("shell_run", ["workspace": project, "command": "sleep 100"])
        let second = await call("shell_run", ["workspace": project, "command": "ls"])
        let surface = self.surface!, phone = self.phone
        let body = try JSONSerialization.data(withJSONObject: ["pending_id": asked.info["pending_id"] ?? "", "digest": asked.info["digest"] ?? "", "biometric": true])
        let running = Task { await surface.approve(body, device: phone) }
        // Wait until the first command holds the slot.
        for _ in 0..<200 where (surface.status(device: phone)["running"] == nil) { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual((surface.status(device: phone)["running"] as? [String: Any])?["tool"] as? String, "shell_run")
        let blocked = await approve(second.info)
        XCTAssertEqual((blocked.body["structuredContent"] as? [String: Any])?["status"] as? String, "busy")

        let stopped = surface.stop(device: phone)
        XCTAssertEqual(stopped["stopped"] as? String, "shell_run")
        hold.signal()
        let result = await running.value
        XCTAssertEqual((result.body["structuredContent"] as? [String: Any])?["status"] as? String, "stopped")
        XCTAssertTrue(audit.records().contains { $0.event == .stopped && $0.tool == "shell_run" })
        XCTAssertNil(surface.status(device: phone)["session"], "stop ends the session")
    }

    // MARK: Audit

    func testAuditRecordsEveryStepAndTheChainHolds() async {
        await registerProject()
        let asked = await call("shell_run", ["workspace": project, "command": "ls"])
        _ = await approve(asked.info)
        _ = await call("files_read", ["workspace": project, "path": ".env"])
        let events = audit.records().map(\.event)
        XCTAssertEqual(events, [.sessionStarted, .approvalRequired, .approved, .ran, .approvalRequired, .approved, .ran, .refused])
        let shell = audit.records().filter { $0.tool == "shell_run" }
        XCTAssertEqual(Set(shell.compactMap(\.digest)).count, 1, "request, approval and run carry the same digest")
        XCTAssertEqual(shell.last?.exitCode, 0)
        XCTAssertNotNil(shell.last?.outputSHA256)
        XCTAssertTrue(GatewayToolAudit.chainIntact(audit.lines()))
        var tampered = audit.lines(); tampered.remove(at: 2)
        XCTAssertFalse(GatewayToolAudit.chainIntact(tampered), "a removed line breaks the chain")
    }

    func testAuditOnDiskIsAppendOnlyAcrossInstances() throws {
        let dir = stateDir + "/tool-audit"
        func record(_ event: GatewayAuditRecord.Event) -> GatewayAuditRecord {
            GatewayAuditRecord(time: clock.now, event: event, device: "d", deviceName: "Phone")
        }
        GatewayToolAudit(directory: dir).append(record(.sessionStarted))
        let second = GatewayToolAudit(directory: dir)
        second.append(record(.ran)); second.append(record(.sessionEnded))
        XCTAssertEqual(second.records().map(\.event), [.sessionStarted, .ran, .sessionEnded])
        XCTAssertTrue(GatewayToolAudit.chainIntact(second.lines()))
    }
}

final class GatewayOutputRedactorTests: XCTestCase {
    func testEachKindOfSecretIsRemoved() {
        let samples: [(String, String)] = [
            ("-----BEGIN OPENSSH PRIV" + "ATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIV" + "ATE KEY-----", "b3Blbn" + "NzaC1rZXk"),
            ("id AK" + "IAIOSFODNN7EXAMPLE end", "AK" + "IAIOSFODNN7EXAMPLE"),
            ("gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789", "gh" + "p_abcdefghij"),
            ("key s" + "k-ant-api03-abcdefghijklmnopqrstuvwxyz012345", "s" + "k-ant-api03"),
            ("xo" + "xb-123456789012-abcdefghijklmnop", "xo" + "xb-1234"),
            ("AI" + "zaSyA1234567890abcdefghijklmnopqrstuv", "AI" + "zaSyA12345"),
            ("ts" + "key-auth-kABCDEFG1CNTRL-abcdefghijklmnop", "ts" + "key-auth"),
            ("ey" + "JhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV", "ey" + "JhbGciOiJIUzI1NiJ9.eyJz"),
            ("Authorization: Bearer abcdefghijklmnopqrstuvwxyz123456", "abcdefghijklmnopqrstuvwxyz123456"),
            ("https://deploy:s3cret" + "Passw0rd@git.example.com/repo.git", "s3cret" + "Passw0rd"),
            ("DB_PASSWORD=correct-horse-battery", "correct-horse-battery"),
            ("\"api_key\": \"9f8e7d6c5b4a39281706\"", "9f8e7d6c5b4a39281706"),
        ]
        for (input, secret) in samples {
            let (out, count) = GatewayOutputRedactor.redact(input)
            XCTAssertFalse(out.contains(secret), "left a secret in: \(out)")
            XCTAssertGreaterThanOrEqual(count, 1, input)
            XCTAssertTrue(out.contains("[redacted: "), out)
        }
    }

    func testOrdinaryTextIsLeftAlone() {
        let text = "Build succeeded in 12.3s\nlet count = items.count\nhttps://example.com/path?x=1\nsha256 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08\n"
        let (out, count) = GatewayOutputRedactor.redact(text)
        XCTAssertEqual(out, text)
        XCTAssertEqual(count, 0)
    }
}
