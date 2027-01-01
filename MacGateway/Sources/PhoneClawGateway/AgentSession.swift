import Foundation

// Governed agent sessions on this Mac, independent of which agent runs them (doctrine D03).
//
// The owner's rules live here, once, and hold whatever agent fills the role:
// - Plan reads only. Evaluate reads and runs permitted verification commands. Build edits only
//   inside a workspace the owner registered for Build. Deploying and publishing never run here.
// - The working directory must be inside an owner-configured root; anything else runs in a
//   scratch directory.
// - Permitted commands never run in the agent's own shell: they go through the isolated build
//   worker, which records a receipt for each.
//
// An agent command-line tool plugs in through an `AgentDialect`. A dialect states which modes it
// can actually enforce; a mode it cannot enforce is refused before anything runs, never run on
// trust. Which agent fills a role is the owner's configuration, not this file's.

/// Work modes (owner-governed).
enum AgentWorkMode: String, Sendable, CaseIterable {
    /// chat: reasoning only. No tools, no MCP servers, no files: Stella's brain on this Mac. Anything
    /// that touches the Mac goes through an explicit plan/evaluate/build session (owner, 2026-12-18).
    case chat, plan, build, evaluate

    /// The doctrine role each mode fills.
    var role: String {
        switch self {
        case .chat: return "reasoner"
        case .plan: return "planner"
        case .build: return "executor"
        case .evaluate: return "evaluator"
        }
    }
}

struct AgentSessionRequest: Equatable {
    var prompt: String
    var session: String?
    var workdir: String?
    var mode: AgentWorkMode = .chat
    var operations: [String] = []
    /// Chat mode only: the caller's system message(s), e.g. Stella's personality and rules, given
    /// to the agent as its system prompt so the personality holds whichever brain answers.
    var system: String? = nil
}

/// What a request was resolved to: the only directory and commands it may use.
struct AgentGrant: Equatable {
    var cwd: String?
    var operations: [String]
}

enum AgentSessionRefusal: Error, Equatable, CustomStringConvertible {
    case workspaceRequired(AgentWorkMode)
    case notBuildWorkspace(String)
    case modeNotEnforceable(AgentWorkMode, agent: String)
    var description: String {
        switch self {
        case .workspaceRequired(let m): return "\(m.rawValue) mode needs a workspace registered on this Mac. Nothing ran."
        case .notBuildWorkspace(let p): return "\(p) is not registered for Build on this Mac. Nothing ran."
        case .modeNotEnforceable(let m, let agent):
            return "\(agent) cannot be held to \(m.rawValue) mode on this Mac, so it is not offered for the \(m.role) role. Nothing ran."
        }
    }
}

/// The owner's rules for agent sessions on this Mac. Provider-neutral.
struct AgentSessionPolicy: Equatable, Sendable {
    let allowedRoots: [String]
    let buildRoots: [String]
    let permittedCommands: [String]

    static let defaultCommands = ["swift build", "swift test", "xcodebuild", "make", "npm test", "pnpm test", "pytest", "go test", "cargo test"]
    static let forbiddenWords = ["push", "deploy", "publish", "release", "sudo", "rm -rf", "curl", "ssh", "scp"]

    init(allowedRoots: [String] = [], buildRoots: [String] = [], permittedCommands: [String] = AgentSessionPolicy.defaultCommands) {
        let std = { (p: String) in URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        self.buildRoots = buildRoots.map(std)
        self.allowedRoots = allowedRoots.map(std) + self.buildRoots
        self.permittedCommands = permittedCommands.filter(Self.commandAcceptable)
    }

    /// Owner configuration lines: "/path" (plan/evaluate), "build:/path" (also build),
    /// "allow:<command prefix>" (replaces the default command list). Other lines are ignored here.
    static func configured(lines: [String]) -> AgentSessionPolicy {
        let roots = lines.filter { $0.hasPrefix("/") }
        let build = lines.filter { $0.hasPrefix("build:/") }.map { String($0.dropFirst(6)) }
        let allow = lines.filter { $0.hasPrefix("allow:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        return AgentSessionPolicy(allowedRoots: roots, buildRoots: build, permittedCommands: allow.isEmpty ? defaultCommands : allow)
    }

    /// True for a line that configures the policy rather than naming a model.
    static func isPolicyLine(_ line: String) -> Bool {
        line.hasPrefix("/") || line.hasPrefix("build:/") || line.hasPrefix("allow:")
    }

    static func commandAcceptable(_ c: String) -> Bool {
        let lower = c.lowercased()
        guard !c.isEmpty, c.count <= 80, !c.contains(where: { ";&|`$<>()\n\\*".contains($0) }) else { return false }
        return !forbiddenWords.contains { lower.contains($0) }
    }

    static func parseRequest(_ body: Data) -> AgentSessionRequest? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let prompt = GatewayBody.lastUserContent(body), !prompt.isEmpty else { return nil }
        let session = (json["netrunner_session"] as? String).flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        // No mode, or one this gateway does not know: least privilege (chat, no tools). Governed
        // sessions always name their mode; only those may read, evaluate or build.
        let mode = (json["netrunner_mode"] as? String).flatMap(AgentWorkMode.init(rawValue:)) ?? .chat
        let ops = (json["netrunner_operations"] as? [String]) ?? []
        guard mode == .chat else {
            return AgentSessionRequest(prompt: prompt, session: session, workdir: json["netrunner_workdir"] as? String, mode: mode, operations: ops)
        }
        // Chat is stateless per request: carry the caller's system message and earlier turns, so
        // the reply continues the same conversation with the same personality (2026-12-18).
        let (system, transcript) = chatContext(json["messages"] as? [[String: Any]] ?? [])
        return AgentSessionRequest(prompt: transcript ?? prompt, session: session, workdir: json["netrunner_workdir"] as? String,
                                   mode: mode, operations: ops, system: system)
    }

    /// (system prompt, prompt with earlier turns) from chat-completion messages. The transcript is nil
    /// when there are no earlier turns (the last user message is the whole prompt).
    static func chatContext(_ messages: [[String: Any]], maxCharacters: Int = 120_000) -> (String?, String?) {
        func text(_ m: [String: Any]) -> String { (m["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let system = messages.filter { ["system", "developer"].contains($0["role"] as? String ?? "") }.map(text)
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let turns = messages.filter { ["user", "assistant"].contains($0["role"] as? String ?? "") }
        guard let lastUser = turns.lastIndex(where: { ($0["role"] as? String) == "user" }) else {
            return (system.isEmpty ? nil : String(system.prefix(maxCharacters)), nil)
        }
        let earlier = turns[..<lastUser].map { m -> String in
            ((m["role"] as? String) == "user" ? "Owner: " : "You: ") + text(m)
        }
        var transcript: String? = nil
        if !earlier.isEmpty {
            // Oldest turns are dropped first when the history is too long.
            var lines = earlier
            while lines.count > 1, lines.joined(separator: "\n\n").count > maxCharacters { lines.removeFirst() }
            transcript = "Earlier in this conversation:\n\n" + lines.joined(separator: "\n\n")
                + "\n\nThe owner's new message:\n" + text(turns[lastUser])
        }
        return (system.isEmpty ? nil : String(system.prefix(maxCharacters)), transcript)
    }

    private static func inside(_ path: String, _ roots: [String]) -> Bool {
        roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func workingDirectory(_ requested: String?) -> String? {
        guard let requested else { return nil }
        let path = URL(fileURLWithPath: requested).standardizedFileURL.resolvingSymlinksInPath().path
        return Self.inside(path, allowedRoots) ? path : nil
    }

    /// Resolves the request to an exact, enforced invocation, or refuses before anything runs.
    /// `enforceable` is what the agent filling the role can actually be held to.
    func authorize(_ request: AgentSessionRequest, enforceable: Set<AgentWorkMode> = Set(AgentWorkMode.allCases),
                   agent: String = "This agent") throws -> AgentGrant {
        guard enforceable.contains(request.mode) else { throw AgentSessionRefusal.modeNotEnforceable(request.mode, agent: agent) }
        let cwd = workingDirectory(request.workdir)
        let ops = request.operations.filter { permittedCommands.contains($0) }
        switch request.mode {
        case .chat:
            return AgentGrant(cwd: nil, operations: [])
        case .plan:
            return AgentGrant(cwd: cwd, operations: [])
        case .evaluate:
            guard let cwd else { throw AgentSessionRefusal.workspaceRequired(.evaluate) }
            return AgentGrant(cwd: cwd, operations: ops)
        case .build:
            guard let cwd else { throw AgentSessionRefusal.workspaceRequired(.build) }
            guard Self.inside(cwd, buildRoots) else { throw AgentSessionRefusal.notBuildWorkspace(cwd) }
            return AgentGrant(cwd: cwd, operations: ops)
        }
    }
}

// MARK: - The isolated build worker (provider-neutral; an MCP stdio server)

enum AgentBuildWorker {
    /// The worker binary ships next to the gateway's executable in the app bundle.
    static var path: String {
        let dir = Bundle.main.executableURL?.deletingLastPathComponent().path ?? "/usr/local/bin"
        return dir + "/netrunner-build-worker"
    }
    static var receiptsRoot: String {
        NSHomeDirectory() + "/Library/Application Support/NetRunnerGateway/build-receipts"
    }
    static let serverName = "netrunner-build"
    static let toolName = "run_granted_command"

    static func arguments(workspace: String, granted: [String], session: String, receipts: String = receiptsRoot,
                          developerDir: String? = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
                            ?? "/Applications/Xcode.app/Contents/Developer") -> [String] {
        let safeSession = session.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        var args = ["--workspace", workspace, "--receipts", receipts + "/" + (safeSession.isEmpty ? "adhoc" : safeSession),
                    "--timeout", "900"]
        for g in granted { args += ["--granted", g] }
        if let d = developerDir { args += ["--developer-dir", d] }
        return args
    }

    static func note(_ operations: [String]) -> String {
        "NetRunner: to build or test, call the \(toolName) tool with exactly one of: "
            + operations.joined(separator: ", ")
            + ". It runs in an isolated build worker and returns the exit code and output. Do not run these commands in the shell; the shell sandbox cannot build."
    }
}

// MARK: - Dialects

/// How one agent command-line tool is driven. Everything owner-facing (modes, roots, commands)
/// stays in `AgentSessionPolicy`; a dialect only translates an already-authorized grant into
/// that tool's flags and reads its output.
protocol AgentDialect: Sendable {
    /// Plain name for messages and diagnostics.
    var agentName: String { get }
    /// Model id this provider lists for governed sessions.
    var modelID: String { get }
    /// Modes this tool can be held to by its own enforcement (flags, sandbox, tool allowlists).
    var enforceableModes: Set<AgentWorkMode> { get }
    /// True when the caller can choose the session id and later resume it.
    var callerChosenSessions: Bool { get }
    /// File (under the gateway's support folder) that records which session ids exist.
    var sessionsFile: String { get }
    /// Where to look for a bare command name.
    func searchDirectories(home: String) -> [String]
    func arguments(for request: AgentSessionRequest, grant: AgentGrant, resume: Bool, model: String) -> [String]
    /// Assistant text in one output line; `final` marks a whole-reply line that is shown only
    /// when nothing streamed before it.
    func text(fromLine line: String) -> (text: String, final: Bool)?
}

extension GatewayAgentCapability {
    init(enforceable: Set<AgentWorkMode>, sessions: Bool) {
        let ordered = AgentWorkMode.allCases.filter(enforceable.contains)
        self.init(modes: ordered.map(\.rawValue), roles: ordered.map(\.role), sessions: sessions)
    }
}

struct AgentSessionProvider<Dialect: AgentDialect>: GatewayProvider {
    typealias Request = AgentSessionRequest
    typealias Refusal = AgentSessionRefusal

    let id: String
    let command: String
    let policy: AgentSessionPolicy
    let dialect: Dialect

    init(id: String, command: String, policy: AgentSessionPolicy = AgentSessionPolicy(), dialect: Dialect) {
        self.id = id
        self.command = command
        self.policy = policy
        self.dialect = dialect
    }

    var allowedRoots: [String] { policy.allowedRoots }
    var buildRoots: [String] { policy.buildRoots }
    var permittedCommands: [String] { policy.permittedCommands }
    static var defaultCommands: [String] { AgentSessionPolicy.defaultCommands }
    static func parseRequest(_ body: Data) -> Request? { AgentSessionPolicy.parseRequest(body) }
    func workingDirectory(_ requested: String?) -> String? { policy.workingDirectory(requested) }

    func authorize(_ request: Request) throws -> AgentGrant {
        try policy.authorize(request, enforceable: dialect.enforceableModes, agent: dialect.agentName)
    }

    var capability: GatewayAgentCapability {
        GatewayAgentCapability(enforceable: dialect.enforceableModes, sessions: dialect.callerChosenSessions)
    }

    func health() async -> GatewayProviderHealth {
        guard let path = resolve() else {
            return GatewayProviderHealth(reachable: false, models: [], detail: "\(dialect.agentName) not found")
        }
        return GatewayProviderHealth(reachable: true, models: [dialect.modelID], detail: path)
    }
    func listModels() async -> [String] { [dialect.modelID] }
    func listModelInfo() async -> [GatewayModelInfo] {
        [GatewayModelInfo(id: dialect.modelID, displayName: "\(dialect.agentName) (Mac session)", agent: capability)]
    }

    func resolve() -> String? { Self.resolve(command, in: dialect.searchDirectories(home: NSHomeDirectory())) }

    static func resolve(_ command: String, in directories: [String]) -> String? {
        let fm = FileManager.default
        if command.hasPrefix("/") { return fm.isExecutableFile(atPath: command) ? command : nil }
        guard !command.contains("/") else { return nil }
        for dir in directories {
            let p = dir + "/" + command
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Login-item launches inherit the system default toolchain (Command Line Tools), which has
    /// no XCTest, so `swift test` fails. Prefer a full Xcode when one is installed and the
    /// caller did not choose a toolchain.
    static func childEnvironment(_ base: [String: String], xcode: String = "/Applications/Xcode.app/Contents/Developer",
                                 exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String: String] {
        var env = base
        if env["DEVELOPER_DIR"] == nil, exists(xcode) { env["DEVELOPER_DIR"] = xcode }
        return env
    }

    // MARK: Session bookkeeping (which ids already exist on this Mac)
    private var sessionsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRunnerGateway", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(dialect.sessionsFile)
    }
    private static var lock: NSLock { AgentSessionLock.shared }
    func known(_ id: String) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let list = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: sessionsURL))) ?? []
        return list.contains(id)
    }
    func remember(_ id: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var list = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: sessionsURL))) ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        if list.count > 200 { list.removeFirst(list.count - 200) }
        try? JSONEncoder().encode(list).write(to: sessionsURL, options: .atomic)
    }

    // MARK: Chat
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
        guard let path = resolve() else { throw GatewayProviderError.unsupportedCLI("\(dialect.agentName) not found.") }
        guard var request = Self.parseRequest(body) else { throw GatewayProviderError.invalidResponse }
        @Sendable func emit(_ text: String) {
            let payload: [String: Any] = ["choices": [["delta": ["content": text]]]]
            if let d = try? JSONSerialization.data(withJSONObject: payload), let s = String(data: d, encoding: .utf8) {
                yield("data: " + s + "\n"); yield("\n")
            }
        }
        let grant: AgentGrant
        do { grant = try authorize(request) } catch let refusal as Refusal {
            emit("[NetRunner gateway] " + refusal.description)
            yield("data: [DONE]\n"); yield("\n")
            return
        }
        // A tool that cannot resume a caller-chosen id starts fresh each turn; it is never told
        // an id it cannot honour.
        if !dialect.callerChosenSessions { request.session = nil }
        let resume = request.session.map(known) ?? false
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = dialect.arguments(for: request, grant: grant, resume: resume, model: model)
        process.currentDirectoryURL = URL(fileURLWithPath: grant.cwd ?? NSTemporaryDirectory())
        process.environment = Self.childEnvironment(ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()

        let state = AgentStreamState()
        @Sendable func consume(_ lines: [String]) {
            for line in lines {
                guard let (text, final) = dialect.text(fromLine: line) else { continue }
                if final {
                    // Only emit the final result if no assistant text streamed (avoids duplicates).
                    if !state.emittedAny { emit(text) }
                } else { state.markEmitted(); emit(text + "\n") }
            }
        }
        // One reader at a time: the handler holds `gate` while it reads and emits, so the final
        // drain below waits for a handler that already took the last chunk (J7 run 3: the reply
        // was emitted after [DONE] and the phone never saw it).
        let gate = NSLock()
        out.fileHandleForReading.readabilityHandler = { handle in
            gate.lock(); defer { gate.unlock() }
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            consume(state.feed(chunk))
        }
        // Cancellation (review M3, 12-07: revoking a device stops its agent run) terminates the
        // process. A cancel that lands before the process starts is caught after `run()`, and the
        // exit handler is installed before `run()` so a fast exit is never missed.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in c.resume() }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    c.resume(throwing: error)
                    return
                }
                if Task.isCancelled { process.terminate() }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        // A stopped run never ends with [DONE]: the caller must not read it as complete.
        if Task.isCancelled {
            out.fileHandleForReading.readabilityHandler = nil
            throw CancellationError()
        }
        // The last lines (often the only reply text, plus the result) can still be in the pipe
        // when the process exits; read them before closing the stream (J7 12-02: a Build card's
        // whole reply was dropped this way and the run stopped as "needs you").
        out.fileHandleForReading.readabilityHandler = nil
        gate.lock()
        consume(state.feed(out.fileHandleForReading.readDataToEndOfFile()) + state.flush())
        gate.unlock()
        if process.terminationStatus == 0, let s = request.session { remember(s) }
        if process.terminationStatus != 0 && !state.emittedAny {
            emit("[\(dialect.agentName) exited with status \(process.terminationStatus)]")
        }
        yield("data: [DONE]\n"); yield("\n")
    }
}

enum AgentSessionLock { static let shared = NSLock() }

final class AgentStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private(set) var emittedAny = false
    func feed(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        var lines: [String] = []
        while let i = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...i)
        }
        return lines
    }
    func markEmitted() { lock.lock(); emittedAny = true; lock.unlock() }
    /// A final line without a trailing newline.
    func flush() -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard !buffer.isEmpty else { return [] }
        defer { buffer.removeAll() }
        return [String(decoding: buffer, as: UTF8.self)]
    }
}
