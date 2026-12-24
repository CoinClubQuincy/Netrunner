import Foundation
import NetRunnerIsolation

// Starts a coding agent's command-line tool for the Gateway's agent tools, and states exactly how
// it is held to one folder.
//
// What holds Claude Code (its own documented controls, set on every launch):
//   - the built-in tool set is cut to file reading (ask) or file reading and editing (task). There
//     is no shell tool at all: commands go only through the isolated build worker.
//   - file tools are blocked outside the working folder (reads and writes), and the protected
//     locations and secret-bearing files are denied by rule on top of that.
//   - no connectors: only the build worker is offered, and only when the owner granted commands.
//   - anything that would need a prompt is denied, because nobody is there to answer it.
// These controls need Claude Code 2.1.314 or later; an older or unreadable version is refused.
//
// What does NOT hold it, stated so nobody assumes otherwise:
//   - the agent is not inside the Gateway's own sandbox (it needs its sign-in and its model service).
//     The boundary is the agent's own enforcement, as configured here.
//   - the owner's own Claude Code settings still load (instructions files, hooks). They can add
//     denials; they cannot remove the ones set here.
//   - none of this has been run against the real program from this code. See the tests: they check
//     the launch line, not the agent's behaviour.
//
// Codex is not offered: its read-only mode can read the whole disk and its write mode can run any
// shell command, and nothing here can confine either to one folder.

struct AgentOwnEnforcementBackend: IsolationBackend {
    let name = "agent-own-enforcement"
    func wrap(argv: [String], workspace: String, tmp: String, home: String) throws -> [String] { argv }
}

enum GatewayAgentInvocation {
    /// First version with both hard limits on file tools outside the working folder.
    static let minimumClaudeCode = [2, 1, 314]

    static func parseVersion(_ text: String) -> [Int]? {
        guard let match = text.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { return nil }
        return text[match].split(separator: ".").compactMap { Int($0) }
    }

    static func meetsMinimum(_ version: [Int]) -> Bool {
        for (have, need) in zip(version, minimumClaudeCode) where have != need { return have > need }
        return version.count >= minimumClaudeCode.count
    }

    /// Denials on top of the working-folder limit: the protected locations, and files that
    /// normally hold a secret wherever they sit.
    static func denyRules() -> [String] {
        var rules: [String] = []
        for rel in GatewayProtectedPaths.homeRelative {
            rules += ["Read(~/\(rel))", "Read(~/\(rel)/**)", "Edit(~/\(rel))", "Edit(~/\(rel)/**)"]
        }
        for pattern in ["**/.env", "**/.env.*", "**/*.pem", "**/*.key", "**/*.p12", "**/*.p8", "**/*.mobileprovision",
                        "**/id_rsa", "**/id_ed25519", "**/credentials.json", "**/.npmrc", "**/.netrc", "**/.git-credentials"] {
            rules += ["Read(\(pattern))", "Edit(\(pattern))"]
        }
        rules += ["Edit(**/.git/**)", "Edit(**/.claude/**)", "WebFetch", "WebSearch", "Bash"]
        return rules
    }

    static func settings() -> String {
        let settings: [String: Any] = ["permissions": ["deny": denyRules(),
                                                       "blockReadsOutsideWorkingDirectories": true,
                                                       "blockWritesOutsideWorkingDirectories": true]]
        let data = (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The exact arguments for Claude Code. `resume` continues a conversation this Mac started.
    static func claudeCodeArguments(_ run: GatewayAgentRun, resume: Bool, worker: String = AgentBuildWorker.path) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--disable-slash-commands", "--strict-mcp-config",
                    "--settings", settings()]
        let workerTool = "mcp__\(AgentBuildWorker.serverName)__\(AgentBuildWorker.toolName)"
        switch run.mode {
        case .build:
            args += ["--tools", "Read,Grep,Glob,Edit,Write", "--permission-mode", "acceptEdits"]
            if run.commands.isEmpty {
                args += ["--disallowedTools", "mcp__*"]
            } else {
                args += ["--mcp-config", ClaudeCodeDialect.buildWorkerMCPConfig(workspace: run.workspace, granted: run.commands,
                                                                               session: run.conversation ?? "adhoc", worker: worker,
                                                                               receipts: run.receiptsDir, developerDir: run.developerDir),
                         "--allowedTools", workerTool,
                         "--append-system-prompt", AgentBuildWorker.note(run.commands)]
            }
        default:
            // Everything that is not a task reads only.
            args += ["--tools", "Read,Grep,Glob", "--permission-mode", "dontAsk", "--disallowedTools", "mcp__*"]
        }
        if let id = run.conversation { args += resume ? ["--resume", id] : ["--session-id", id] }
        args += ["--", run.prompt]
        return args
    }
}

/// Remembers which conversation ids this Mac started, so only those are ever resumed.
final class GatewayAgentConversations: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var memory: [String] = []

    init(path: String?) { self.url = path.map { URL(fileURLWithPath: $0) } }

    private func load() -> [String] {
        guard let url else { return memory }
        return (try? JSONDecoder().decode([String].self, from: Data(contentsOf: url))) ?? []
    }

    func known(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return load().contains(key) }

    func remember(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        var list = load()
        guard !list.contains(key) else { return }
        list.append(key)
        if list.count > 200 { list.removeFirst(list.count - 200) }
        memory = list
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: url, options: .atomic)
    }
}

struct GatewayAgentProcessRunner: GatewayAgentRunning {
    typealias Launch = @Sendable (IsolatedCommandRequest, @escaping @Sendable (pid_t) -> Void) -> (receipt: BuildReceipt, output: Data)

    let conversations: GatewayAgentConversations
    /// Full path of the Claude Code program, or nil when it is not installed.
    let claudePath: @Sendable () -> String?
    /// The program's own version line (`--version`), or nil when it could not be read.
    let claudeVersion: @Sendable (String) -> String?
    let launch: Launch

    init(conversations: GatewayAgentConversations,
         claudePath: @escaping @Sendable () -> String? = {
             ClaudeCodeSessionProvider.resolve("claude", in: ClaudeCodeDialect().searchDirectories(home: NSHomeDirectory()))
         },
         claudeVersion: @escaping @Sendable (String) -> String? = GatewayAgentProcessRunner.readVersion,
         launch: @escaping Launch = { request, onStart in
             IsolatedCommand.run(request, backend: AgentOwnEnforcementBackend(), onStart: onStart)
         }) {
        self.conversations = conversations
        self.claudePath = claudePath
        self.claudeVersion = claudeVersion
        self.launch = launch
    }

    /// Runs `<program> --version`. It starts no session and contacts nothing.
    static func readVersion(_ path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    func refusal(_ agent: GatewayAgentKind, mode: AgentWorkMode) -> String? {
        switch agent {
        case .codex:
            return "Codex cannot be kept to one folder on this Mac (its reading mode can read the whole disk, its editing mode can run any command), so it is not offered."
        case .claudeCode:
            guard mode == .plan || mode == .build else { return "Claude Code is offered here only for questions and tasks." }
            guard let path = claudePath() else { return "Claude Code is not installed on this Mac." }
            guard let version = claudeVersion(path).flatMap(GatewayAgentInvocation.parseVersion) else {
                return "Claude Code's version could not be read, so it cannot be shown to respect the folder limit."
            }
            guard GatewayAgentInvocation.meetsMinimum(version) else {
                let need = GatewayAgentInvocation.minimumClaudeCode.map(String.init).joined(separator: ".")
                return "Claude Code \(version.map(String.init).joined(separator: ".")) is too old to be kept to one folder; \(need) or later is needed."
            }
            return nil
        }
    }

    func run(_ run: GatewayAgentRun, onStart: @escaping @Sendable (pid_t) -> Void) async -> GatewayAgentResult {
        // Checked again at the moment of starting: the program may have changed since the preview.
        if let reason = refusal(run.agent, mode: run.mode) { return GatewayAgentResult(text: "", exitCode: nil, refused: reason) }
        guard let path = claudePath() else { return GatewayAgentResult(text: "", exitCode: nil, refused: "Claude Code is not installed on this Mac.") }
        let key = run.conversation.map { run.workspace + "\n" + $0 }
        let resume = key.map(conversations.known) ?? false
        let argv = [path] + GatewayAgentInvocation.claudeCodeArguments(run, resume: resume)
        let request = IsolatedCommandRequest(argv: argv, display: "\(run.agent.rawValue) \(run.mode == .build ? "task" : "ask")",
                                             workspace: run.workspace, receiptsDir: run.receiptsDir, allowNetwork: true,
                                             timeout: run.timeout, maxOutput: 8 * 1024 * 1024, home: run.home,
                                             developerDir: run.developerDir, extraPath: ["/opt/homebrew/bin", "/usr/local/bin"])
        let launch = self.launch
        let (receipt, output) = await withCheckedContinuation { (c: CheckedContinuation<(receipt: BuildReceipt, output: Data), Never>) in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: launch(request, onStart)) }
        }
        if let refused = receipt.refused { return GatewayAgentResult(text: "", exitCode: nil, receipt: receipt.id, refused: refused) }
        if receipt.exitCode == 0, let key { conversations.remember(key) }
        return GatewayAgentResult(text: Self.reply(from: output), exitCode: receipt.exitCode, timedOut: receipt.timedOut,
                                  receipt: receipt.id, rawOutput: output)
    }

    /// The agent's text from its line-by-line output. Lines that are not its own records are ignored.
    static func reply(from output: Data) -> String {
        var streamed: [String] = []
        var final: String?
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            guard let (text, isFinal) = ClaudeCodeDialect.text(fromStreamLine: String(line)) else { continue }
            if isFinal { final = text } else { streamed.append(text) }
        }
        return streamed.isEmpty ? (final ?? "") : streamed.joined(separator: "\n")
    }
}
