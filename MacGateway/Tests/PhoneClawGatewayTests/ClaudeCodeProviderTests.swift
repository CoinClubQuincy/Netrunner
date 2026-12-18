import XCTest
@testable import PhoneClawGateway

final class ClaudeCodeProviderTests: XCTestCase {
    private func body(_ prompt: String, session: String? = nil, workdir: String? = nil) -> Data {
        var json: [String: Any] = ["model": "claude-code", "messages": [["role": "user", "content": prompt]]]
        if let session { json["netrunner_session"] = session }
        if let workdir { json["netrunner_workdir"] = workdir }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testRequestParsingNormalizesSessionAndRejectsNonUUID() {
        let id = UUID()
        XCTAssertEqual(ClaudeCodeSessionProvider.parseRequest(body("hi", session: id.uuidString))?.session, id.uuidString.lowercased())
        XCTAssertNil(ClaudeCodeSessionProvider.parseRequest(body("hi", session: "--dangerously-skip-permissions"))?.session)
        XCTAssertNil(ClaudeCodeSessionProvider.parseRequest(body("")))
    }

    func testArgumentsCreateThenResumeAndKeepPromptAfterSeparator() {
        let p = ClaudeCodeSessionProvider(id: "claude", command: "claude")
        let r = ClaudeCodeSessionProvider.Request(prompt: "--help me", session: "abc", workdir: nil)
        let first = p.arguments(for: r, resume: false)
        XCTAssertTrue(first.contains("--session-id") && !first.contains("--resume"))
        XCTAssertEqual(Array(first.suffix(2)), ["--", "--help me"], "prompt can never be parsed as a flag")
        XCTAssertTrue(p.arguments(for: r, resume: true).contains("--resume"))
        // No mode named: tool-less chat (Stella's brain). Plan (read-only) only when asked for.
        XCTAssertEqual(first[first.firstIndex(of: "--tools")! + 1], "", "no tools by default")
        XCTAssertTrue(first.contains("--strict-mcp-config"))
        let plan = ClaudeCodeSessionProvider.Request(prompt: "x", session: nil, workdir: nil, mode: .plan)
        let planArgs = p.arguments(for: plan, resume: false)
        XCTAssertEqual(planArgs[planArgs.firstIndex(of: "--permission-mode")! + 1], "plan", "explicit plan stays read-only")
    }

    func testUnsupportedPermissionModeFallsBackToPlan() {
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", permissionMode: "bypassPermissions")
        XCTAssertEqual(p.permissionMode, "plan")
    }

    func testWorkingDirectoryAllowlist() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nr-root-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("repo"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolvedRoot = root.resolvingSymlinksInPath().path
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", allowedRoots: [resolvedRoot])
        XCTAssertEqual(p.workingDirectory(resolvedRoot + "/repo"), resolvedRoot + "/repo")
        XCTAssertNil(p.workingDirectory(resolvedRoot + "/../"), "traversal out of root refused")
        XCTAssertNil(p.workingDirectory("/etc"))
        XCTAssertNil(p.workingDirectory(nil))
    }

    private func tempRoots() -> (plan: String, build: String, cleanup: () -> Void) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nr-modes-" + UUID().uuidString)
        for d in ["plan", "build/repo"] { try? FileManager.default.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true) }
        let r = base.resolvingSymlinksInPath().path
        return (r + "/plan", r + "/build", { try? FileManager.default.removeItem(at: base) })
    }

    func testConfigLinesAndCommandSafety() {
        let p = ClaudeCodeSessionProvider.configured(id: "c", command: "claude",
            lines: ["/tmp/a", "build:/tmp/b", "allow:swift test", "allow:git push", "allow:make; rm -rf /", "allow:npm run deploy"])
        XCTAssertEqual(p.permittedCommands, ["swift test"], "push, deploy and shell metacharacters never become permitted")
        XCTAssertTrue(p.buildRoots.contains { $0.hasSuffix("/b") } && p.allowedRoots.count == 2)
        XCTAssertEqual(ClaudeCodeSessionProvider.configured(id: "c", command: "claude", lines: []).permittedCommands,
                       ClaudeCodeSessionProvider.defaultCommands)
    }

    func testBuildOnlyInsideRegisteredBuildWorkspace() throws {
        let roots = tempRoots(); defer { roots.cleanup() }
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", allowedRoots: [roots.plan], buildRoots: [roots.build])
        var r = ClaudeCodeSessionProvider.Request(prompt: "x", session: nil, workdir: roots.plan, mode: .build, operations: ["swift test"])
        XCTAssertThrowsError(try p.authorize(r)) { XCTAssertEqual($0 as? ClaudeCodeSessionProvider.Refusal, .notBuildWorkspace(roots.plan)) }
        r.workdir = nil
        XCTAssertThrowsError(try p.authorize(r)) { XCTAssertEqual($0 as? ClaudeCodeSessionProvider.Refusal, .workspaceRequired(.build)) }
        r.workdir = roots.build + "/repo"
        r.operations = ["swift test", "git push origin main", "rm -rf /"]
        let ok = try p.authorize(r)
        XCTAssertEqual(ok.cwd, roots.build + "/repo")
        XCTAssertEqual(ok.operations, ["swift test"], "only permitted commands pass")
    }

    func testModeArgumentsEnforceToolScope() throws {
        let roots = tempRoots(); defer { roots.cleanup() }
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", allowedRoots: [roots.plan], buildRoots: [roots.build])
        let build = ClaudeCodeSessionProvider.Request(prompt: "do it", session: nil, workdir: roots.build, mode: .build, operations: ["swift test"])
        let ba = p.arguments(for: build, resume: false, operations: try p.authorize(build).operations)
        XCTAssertEqual(ba[ba.firstIndex(of: "--permission-mode")! + 1], "acceptEdits")
        XCTAssertTrue(ba.contains("Edit") && ba.contains("mcp__netrunner-build__run_granted_command") && ba.contains("Bash(git push:*)"))
        XCTAssertFalse(ba.contains("Bash(swift test:*)"), "granted commands go through the build worker, not the agent's shell")
        let mcp = try XCTUnwrap(ba.firstIndex(of: "--mcp-config").map { ba[$0 + 1] })
        XCTAssertTrue(mcp.contains("netrunner-build-worker") && mcp.contains("\"--granted\",\"swift test\""))
        XCTAssertTrue(ba.contains("--strict-mcp-config"), "no other MCP servers in build sessions")
        XCTAssertFalse(ba.contains("bypassPermissions") || ba.contains("--dangerously-skip-permissions"))
        XCTAssertEqual(Array(ba.suffix(2)), ["--", "do it"])
        let eval = ClaudeCodeSessionProvider.Request(prompt: "check", session: nil, workdir: roots.plan, mode: .evaluate, operations: ["swift test"])
        let ea = p.arguments(for: eval, resume: false, operations: try p.authorize(eval).operations)
        XCTAssertEqual(ea[ea.firstIndex(of: "--permission-mode")! + 1], "dontAsk")
        let disallowed = Array(ea[ea.firstIndex(of: "--disallowedTools")!...])
        XCTAssertTrue(disallowed.contains("Edit") && disallowed.contains("Write"), "evaluator cannot edit")
        let allowed = Array(ea[ea.firstIndex(of: "--allowedTools")!..<ea.firstIndex(of: "--disallowedTools")!])
        XCTAssertFalse(allowed.contains("Edit") || allowed.contains("Write"))
        XCTAssertNil(ClaudeCodeSessionProvider.parseRequest(body("x"))?.mode == .build ? 1 : nil, "mode defaults to plan")
    }

    func testBuildAndEvaluateKeepSandboxWithToolchainCaches() throws {
        let roots = tempRoots(); defer { roots.cleanup() }
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", allowedRoots: [roots.plan], buildRoots: [roots.build])
        for (mode, dir) in [(ClaudeWorkMode.build, roots.build), (.evaluate, roots.plan)] {
            let r = ClaudeCodeSessionProvider.Request(prompt: "x", session: nil, workdir: dir, mode: mode, operations: ["swift test"])
            let a = p.arguments(for: r, resume: false, operations: try p.authorize(r).operations)
            let json = try XCTUnwrap(a.firstIndex(of: "--settings").map { a[$0 + 1] })
            let settings = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let sandbox = try XCTUnwrap(settings["sandbox"] as? [String: Any])
            XCTAssertEqual(sandbox["allowUnsandboxedCommands"] as? Bool, false, "no unsandboxed retries")
            XCTAssertNil(sandbox["enabled"], "the gateway never turns the sandbox off")
            let writable = try XCTUnwrap((sandbox["filesystem"] as? [String: Any])?["allowWrite"] as? [String])
            XCTAssertTrue(writable.contains { $0.hasSuffix("/Library/Caches/org.swift.swiftpm") })
            XCTAssertTrue(writable.contains { $0.hasSuffix("/Library/org.swift.swiftpm") })
            XCTAssertEqual(Array(a.suffix(2)), ["--", "x"])
        }
        let plan = ClaudeCodeSessionProvider.Request(prompt: "x", session: nil, workdir: roots.plan, mode: .plan, operations: [])
        XCTAssertFalse(p.arguments(for: plan, resume: false).contains("--settings"))
        XCTAssertEqual(ClaudeCodeSessionProvider.toolchainSandboxSettings(home: "/h", userCacheDir: "/var/c/C"),
                       #"{"sandbox":{"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["/h/Library/Caches/org.swift.swiftpm","/h/Library/org.swift.swiftpm","/var/c/C/clang/ModuleCache"]}}}"#)
    }

    func testStreamLineParsing() {
        let a = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"tool_use","name":"Read"}]}}"#
        XCTAssertEqual(ClaudeCodeSessionProvider.text(fromStreamLine: a)?.0, "Hello")
        XCTAssertEqual(ClaudeCodeSessionProvider.text(fromStreamLine: #"{"type":"result","result":"Done","is_error":false}"#)?.1, true)
        XCTAssertNil(ClaudeCodeSessionProvider.text(fromStreamLine: #"{"type":"system","subtype":"init"}"#))
        XCTAssertNil(ClaudeCodeSessionProvider.text(fromStreamLine: "not json"))
    }

    /// Live: runs the real Claude Code CLI twice in one session. Opt-in (costs a request).
    func testLiveSessionContinuity() async throws {
        guard ProcessInfo.processInfo.environment["NETRUNNER_LIVE_CLAUDE"] == "1" else { throw XCTSkip("set NETRUNNER_LIVE_CLAUDE=1") }
        let p = ClaudeCodeSessionProvider(id: "claude", command: "claude")
        let session = UUID().uuidString
        final class Sink: @unchecked Sendable { var text = ""; let l = NSLock(); func add(_ s: String) { l.lock(); text += s; l.unlock() } }
        let first = Sink(), second = Sink()
        try await p.chat(model: "claude-code", body: body("Remember the codeword NEONFOX. Reply only OK.", session: session)) { first.add($0) }
        try await p.chat(model: "claude-code", body: body("What codeword did I give you? Reply with the word only.", session: session)) { second.add($0) }
        XCTAssertTrue(first.text.contains("[DONE]"))
        XCTAssertTrue(second.text.uppercased().contains("NEONFOX"), "second turn resumed the same session: \(second.text)")
    }

    func testChildEnvironmentPrefersInstalledXcode() {
        let env = ClaudeCodeSessionProvider.childEnvironment(["PATH": "/usr/bin"], xcode: "/X", exists: { $0 == "/X" })
        XCTAssertEqual(env["DEVELOPER_DIR"], "/X")
        XCTAssertEqual(ClaudeCodeSessionProvider.childEnvironment(["DEVELOPER_DIR": "/mine"], xcode: "/X", exists: { _ in true })["DEVELOPER_DIR"], "/mine")
        XCTAssertNil(ClaudeCodeSessionProvider.childEnvironment([:], xcode: "/X", exists: { _ in false })["DEVELOPER_DIR"])
    }

    /// J7 12-02: a reply written just before exit was dropped (handler cleared before the pipe
    /// was drained). A fake CLI prints its whole reply and exits at once, last line unterminated.
    func testReplyWrittenRightBeforeExitIsNeverDropped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-drain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("fake-claude")
        let long = String(repeating: "x", count: 300_000)   // longer than the pipe buffer: read in several chunks
        let assistant = #"{"type":"assistant","message":{"content":[{"type":"text","text":"add now works "# + long + #""}]}}"#
        let result = #"{"type":"result","result":"add now works\nRESULT: PASS"}"#
        try "#!/bin/sh\nprintf '%s\\n%s' '\(assistant)' '\(result)'; sleep 0.05\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let provider = ClaudeCodeSessionProvider(id: "claude", command: script.path)
        for _ in 0..<10 {
            let box = Box()
            // A slow send of the reply (as on a busy connection) must still land before [DONE].
            try await provider.chat(model: "claude-code", body: body("go")) { line in
                if line.contains("add now works") { usleep(300_000) }
                box.append(line)
            }
            // The connection closes at [DONE]: anything after it never reaches the phone.
            let text = box.text
            guard let done = text.range(of: "[DONE]") else { return XCTFail("no [DONE]") }
            XCTAssertTrue(text[..<done.lowerBound].contains("add now works"), "reply arrived after [DONE] or not at all")
        }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var parts: [String] = []
        func append(_ s: String) { lock.lock(); parts.append(s); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return parts.joined() }
    }
}
