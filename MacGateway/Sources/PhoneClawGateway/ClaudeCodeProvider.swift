import Foundation

// Claude Code as one replaceable agent for governed sessions (roadmap M5.04, doctrine D03).
// The owner's rules (modes, roots, permitted commands, the isolated build worker) are in
// AgentSession.swift and apply to every agent; this file only says how Claude Code's own
// permission modes, tool allowlists and OS sandbox hold it to an already-authorized grant.
// - Persistent: a request carrying "netrunner_session" (UUID) creates that session the first
//   time and resumes it afterwards, so context is not repeated.
// - Streams assistant text as OpenAI-style SSE deltas; terminates the process on cancel.

typealias ClaudeWorkMode = AgentWorkMode
typealias ClaudeCodeSessionProvider = AgentSessionProvider<ClaudeCodeDialect>

struct ClaudeCodeDialect: AgentDialect {
    var agentName: String { "Claude Code" }
    var modelID: String { "claude-code" }
    /// Plan: Claude Code's plan permission mode. Evaluate: read-only tools plus the build worker,
    /// edits disallowed. Build: edits accepted, other tools disallowed, Bash in its OS sandbox.
    var enforceableModes: Set<AgentWorkMode> { [.chat, .plan, .evaluate, .build] }
    var callerChosenSessions: Bool { true }
    var sessionsFile: String { "claude-sessions.json" }

    func searchDirectories(home: String) -> [String] {
        [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.claude/local"]
    }

    func arguments(for request: AgentSessionRequest, grant: AgentGrant, resume: Bool, model: String) -> [String] {
        Self.arguments(for: request, resume: resume, operations: grant.operations, workdir: grant.cwd)
    }

    static func arguments(for request: AgentSessionRequest, resume: Bool, operations: [String] = [], workdir: String? = nil) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose"]
        let readOnly = ["Read", "Glob", "Grep", "Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)"]
        // Granted commands never run in the agent's shell: they go through the isolated build worker.
        let worker = operations.isEmpty || request.mode == .plan || request.mode == .chat ? [] : ["mcp__\(AgentBuildWorker.serverName)__\(AgentBuildWorker.toolName)"]
        let neverHere = ["WebFetch", "WebSearch", "Bash(git push:*)"]
        switch request.mode {
        case .chat:
            // No built-in tools and no MCP servers (not the owner's connectors either): text in, text out.
            args += ["--tools", "", "--strict-mcp-config", "--permission-mode", "dontAsk", "--no-session-persistence"]
            // The caller's personality replaces Claude Code's coding-agent system prompt.
            if let system = request.system, !system.isEmpty { args += ["--system-prompt", system] }
        case .plan:
            args += ["--permission-mode", "plan"]
        case .evaluate:
            args += ["--permission-mode", "dontAsk", "--allowedTools"] + readOnly + worker
            args += ["--disallowedTools", "Edit", "Write", "NotebookEdit"] + neverHere
        case .build:
            args += ["--permission-mode", "acceptEdits", "--allowedTools"] + readOnly + ["Edit", "Write"] + worker
            args += ["--disallowedTools", "NotebookEdit"] + neverHere
        }
        if request.mode == .evaluate || request.mode == .build {
            args += ["--settings", toolchainSandboxSettings()]
            if !worker.isEmpty, let cwd = workdir ?? request.workdir {
                args += ["--strict-mcp-config", "--mcp-config", buildWorkerMCPConfig(workspace: cwd, granted: operations,
                                                                                    session: request.session ?? "adhoc"),
                         "--append-system-prompt", AgentBuildWorker.note(operations)]
            }
        }
        if let s = request.session { args += resume ? ["--resume", s] : ["--session-id", s] }
        args += ["--", request.prompt]
        return args
    }

    /// Claude Code (2.1.3xx) runs Bash in its OS sandbox by default. Swift builds and tests also
    /// write SwiftPM's caches and clang's per-user module cache outside the workspace, so without
    /// these paths `swift test` cannot compile and a build card can never be verified (J7, 12-02).
    /// The sandbox stays on; only these toolchain cache folders are added, and commands may not
    /// retry outside the sandbox.
    static func toolchainSandboxSettings(home: String = NSHomeDirectory(), userCacheDir: String? = darwinUserCacheDir()) -> String {
        var writable = [home + "/Library/Caches/org.swift.swiftpm", home + "/Library/org.swift.swiftpm"]
        if let c = userCacheDir { writable.append((c.hasSuffix("/") ? c : c + "/") + "clang/ModuleCache") }
        let settings: [String: Any] = ["sandbox": ["filesystem": ["allowWrite": writable],
                                                   "allowUnsandboxedCommands": false]]
        let data = (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func buildWorkerMCPConfig(workspace: String, granted: [String], session: String,
                                     worker: String = AgentBuildWorker.path, receipts: String = AgentBuildWorker.receiptsRoot,
                                     developerDir: String? = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
                                        ?? "/Applications/Xcode.app/Contents/Developer") -> String {
        let args = AgentBuildWorker.arguments(workspace: workspace, granted: granted, session: session,
                                              receipts: receipts, developerDir: developerDir)
        let cfg: [String: Any] = ["mcpServers": [AgentBuildWorker.serverName: ["command": worker, "args": args]]]
        let data = (try? JSONSerialization.data(withJSONObject: cfg, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func darwinUserCacheDir() -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 else { return nil }
        return String(cString: buf)
    }

    func text(fromLine line: String) -> (text: String, final: Bool)? { Self.text(fromStreamLine: line) }

    /// Extracts assistant text from one stream-json line; returns (text, isFinalResult).
    static func text(fromStreamLine line: String) -> (text: String, final: Bool)? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        if type == "assistant", let message = json["message"] as? [String: Any],
           let content = message["content"] as? [[String: Any]] {
            let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined()
            return text.isEmpty ? nil : (text, false)
        }
        if type == "result" {
            if (json["is_error"] as? Bool) == true { return ("[Claude Code error] " + ((json["result"] as? String) ?? "unknown"), true) }
            return ((json["result"] as? String) ?? "", true)
        }
        return nil
    }
}

/// The names existing callers and tests use for the Claude Code adapter.
extension AgentSessionProvider where Dialect == ClaudeCodeDialect {
    init(id: String, command: String, allowedRoots: [String] = [], buildRoots: [String] = [],
         permittedCommands: [String] = AgentSessionPolicy.defaultCommands, permissionMode: String = "plan") {
        // permissionMode is accepted for source compatibility and ignored: requests without a mode
        // are Plan; Build and Evaluate are per request through authorize().
        self.init(id: id, command: command,
                  policy: AgentSessionPolicy(allowedRoots: allowedRoots, buildRoots: buildRoots, permittedCommands: permittedCommands),
                  dialect: ClaudeCodeDialect())
    }

    static func configured(id: String, command: String, lines: [String]) -> ClaudeCodeSessionProvider {
        ClaudeCodeSessionProvider(id: id, command: command, policy: .configured(lines: lines), dialect: ClaudeCodeDialect())
    }

    var permissionMode: String { "plan" }
    static func known(_ id: String) -> Bool { ClaudeCodeSessionProvider(id: "", command: "").known(id) }
    static func remember(_ id: String) { ClaudeCodeSessionProvider(id: "", command: "").remember(id) }
    static var forbiddenWords: [String] { AgentSessionPolicy.forbiddenWords }
    static func commandAcceptable(_ c: String) -> Bool { AgentSessionPolicy.commandAcceptable(c) }
    static func resolve(_ command: String) -> String? {
        resolve(command, in: ClaudeCodeDialect().searchDirectories(home: NSHomeDirectory()))
    }

    func arguments(for request: Request, resume: Bool, operations: [String] = [], workdir: String? = nil) -> [String] {
        ClaudeCodeDialect.arguments(for: request, resume: resume, operations: operations, workdir: workdir)
    }
    static func text(fromStreamLine line: String) -> (String, Bool)? {
        ClaudeCodeDialect.text(fromStreamLine: line).map { ($0.text, $0.final) }
    }
    static func toolchainSandboxSettings(home: String = NSHomeDirectory(),
                                         userCacheDir: String? = ClaudeCodeDialect.darwinUserCacheDir()) -> String {
        ClaudeCodeDialect.toolchainSandboxSettings(home: home, userCacheDir: userCacheDir)
    }
    static func buildWorkerMCPConfig(workspace: String, granted: [String], session: String,
                                     worker: String = AgentBuildWorker.path, receipts: String = AgentBuildWorker.receiptsRoot,
                                     developerDir: String? = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
                                        ?? "/Applications/Xcode.app/Contents/Developer") -> String {
        ClaudeCodeDialect.buildWorkerMCPConfig(workspace: workspace, granted: granted, session: session,
                                               worker: worker, receipts: receipts, developerDir: developerDir)
    }
    static func buildWorkerNote(_ operations: [String]) -> String { AgentBuildWorker.note(operations) }
    static var buildWorkerPath: String { AgentBuildWorker.path }
    static var receiptsRoot: String { AgentBuildWorker.receiptsRoot }
}
