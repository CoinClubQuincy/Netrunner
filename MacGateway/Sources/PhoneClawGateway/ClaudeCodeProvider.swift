import Foundation

// Real Claude Code sessions on this Mac for NetRunner Multi-Terminal (roadmap M5.04).
// - Persistent: a request carrying "netrunner_session" (UUID) creates that session the
//   first time and resumes it afterwards, so context is not repeated.
// - Scoped: default permission mode is "plan" (read-only). The working directory must be
//   inside an owner-configured allowlist; anything else runs in a scratch directory.
// - Streams assistant text as OpenAI-style SSE deltas; terminates the process on cancel.

/// Work modes (owner-governed). Plan is read-only. Evaluate reads and runs permitted
/// verification commands but cannot edit. Build edits files only inside a workspace the
/// owner registered for Build on this Mac and runs only permitted commands. Deployment and
/// publishing commands are never permitted here.
enum ClaudeWorkMode: String, Sendable { case plan, build, evaluate }

struct ClaudeCodeSessionProvider: GatewayProvider {
    let id: String
    let command: String
    let allowedRoots: [String]
    let buildRoots: [String]
    let permittedCommands: [String]
    let permissionMode: String

    static let defaultCommands = ["swift build", "swift test", "xcodebuild", "make", "npm test", "pnpm test", "pytest", "go test", "cargo test"]
    static let forbiddenWords = ["push", "deploy", "publish", "release", "sudo", "rm -rf", "curl", "ssh", "scp"]

    init(id: String, command: String, allowedRoots: [String] = [], buildRoots: [String] = [],
         permittedCommands: [String] = ClaudeCodeSessionProvider.defaultCommands, permissionMode: String = "plan") {
        self.id = id
        self.command = command
        let std = { (p: String) in URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        self.buildRoots = buildRoots.map(std)
        self.allowedRoots = (allowedRoots.map(std) + self.buildRoots)
        self.permittedCommands = permittedCommands.filter(Self.commandAcceptable)
        self.permissionMode = "plan" // default for requests without a mode; Build/Evaluate are per request via authorize()
    }

    /// Owner configuration lines: "/path" (plan/evaluate), "build:/path" (also build),
    /// "allow:<command prefix>" (replaces the default command list).
    static func configured(id: String, command: String, lines: [String]) -> ClaudeCodeSessionProvider {
        let roots = lines.filter { $0.hasPrefix("/") }
        let build = lines.filter { $0.hasPrefix("build:/") }.map { String($0.dropFirst(6)) }
        let allow = lines.filter { $0.hasPrefix("allow:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        return ClaudeCodeSessionProvider(id: id, command: command, allowedRoots: roots, buildRoots: build,
                                         permittedCommands: allow.isEmpty ? defaultCommands : allow)
    }

    static func commandAcceptable(_ c: String) -> Bool {
        let lower = c.lowercased()
        guard !c.isEmpty, c.count <= 80, !c.contains(where: { ";&|`$<>()\n\\*".contains($0) }) else { return false }
        return !forbiddenWords.contains { lower.contains($0) }
    }

    func health() async -> GatewayProviderHealth {
        guard let path = Self.resolve(command) else {
            return GatewayProviderHealth(reachable: false, models: [], detail: "Claude Code CLI not found")
        }
        return GatewayProviderHealth(reachable: true, models: ["claude-code"], detail: path)
    }
    func listModels() async -> [String] { ["claude-code"] }
    func listModelInfo() async -> [GatewayModelInfo] { [GatewayModelInfo(id: "claude-code", displayName: "Claude Code (Mac session)")] }

    static func resolve(_ command: String) -> String? {
        let fm = FileManager.default
        if command.hasPrefix("/") { return fm.isExecutableFile(atPath: command) ? command : nil }
        let home = fm.homeDirectoryForCurrentUser.path
        for dir in [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.claude/local"] {
            let p = dir + "/" + command
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    // MARK: Session bookkeeping (which IDs already exist on this Mac)
    private static let sessionsURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRunnerGateway", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("claude-sessions.json")
    }()
    private static let lock = NSLock()
    static func known(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let list = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: sessionsURL))) ?? []
        return list.contains(id)
    }
    static func remember(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        var list = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: sessionsURL))) ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        if list.count > 200 { list.removeFirst(list.count - 200) }
        try? JSONEncoder().encode(list).write(to: sessionsURL, options: .atomic)
    }

    // MARK: Pure helpers (unit-tested)
    struct Request: Equatable {
        var prompt: String
        var session: String?
        var workdir: String?
        var mode: ClaudeWorkMode = .plan
        var operations: [String] = []
    }
    static func parseRequest(_ body: Data) -> Request? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let prompt = GatewayBody.lastUserContent(body), !prompt.isEmpty else { return nil }
        let session = (json["netrunner_session"] as? String).flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        let mode = (json["netrunner_mode"] as? String).flatMap(ClaudeWorkMode.init(rawValue:)) ?? .plan
        let ops = (json["netrunner_operations"] as? [String]) ?? []
        return Request(prompt: prompt, session: session, workdir: json["netrunner_workdir"] as? String, mode: mode, operations: ops)
    }
    private static func inside(_ path: String, _ roots: [String]) -> Bool {
        roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
    func workingDirectory(_ requested: String?) -> String? {
        guard let requested else { return nil }
        let path = URL(fileURLWithPath: requested).standardizedFileURL.resolvingSymlinksInPath().path
        return Self.inside(path, allowedRoots) ? path : nil
    }

    enum Refusal: Error, Equatable, CustomStringConvertible {
        case workspaceRequired(ClaudeWorkMode)
        case notBuildWorkspace(String)
        var description: String {
            switch self {
            case .workspaceRequired(let m): return "\(m.rawValue) mode needs a workspace registered on this Mac. Nothing ran."
            case .notBuildWorkspace(let p): return "\(p) is not registered for Build on this Mac. Nothing ran."
            }
        }
    }

    /// Resolves the request to an exact, enforced invocation, or refuses before anything runs.
    func authorize(_ request: Request) throws -> (cwd: String?, operations: [String]) {
        let cwd = workingDirectory(request.workdir)
        let ops = request.operations.filter { permittedCommands.contains($0) }
        switch request.mode {
        case .plan:
            return (cwd, [])
        case .evaluate:
            guard let cwd else { throw Refusal.workspaceRequired(.evaluate) }
            return (cwd, ops)
        case .build:
            guard let cwd else { throw Refusal.workspaceRequired(.build) }
            guard Self.inside(cwd, buildRoots) else { throw Refusal.notBuildWorkspace(cwd) }
            return (cwd, ops)
        }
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

    func arguments(for request: Request, resume: Bool, operations: [String] = []) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose"]
        let readOnly = ["Read", "Glob", "Grep", "Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)"]
        let commands = operations.map { "Bash(\($0):*)" }
        let neverHere = ["WebFetch", "WebSearch", "Bash(git push:*)"]
        switch request.mode {
        case .plan:
            args += ["--permission-mode", "plan"]
        case .evaluate:
            args += ["--permission-mode", "dontAsk", "--allowedTools"] + readOnly + commands
            args += ["--disallowedTools", "Edit", "Write", "NotebookEdit"] + neverHere
        case .build:
            args += ["--permission-mode", "acceptEdits", "--allowedTools"] + readOnly + ["Edit", "Write"] + commands
            args += ["--disallowedTools", "NotebookEdit"] + neverHere
        }
        if request.mode != .plan {
            args += ["--settings", Self.toolchainSandboxSettings(granted: operations)]
            if !operations.isEmpty { args += ["--append-system-prompt", Self.grantedCommandNote(operations)] }
        }
        if let s = request.session { args += resume ? ["--resume", s] : ["--session-id", s] }
        args += ["--", request.prompt]
        return args
    }

    /// The owner's Claude Code settings run Bash in its OS sandbox. SwiftPM cannot build inside it
    /// (its own sandbox-exec is refused and llbuild/swift-build writes fail; J7, 12-02), so a build
    /// card could never be verified. Only the commands the owner granted for this workspace (Face ID
    /// build grant) run outside the sandbox, still limited by --allowedTools; everything else stays
    /// sandboxed, the toolchain caches are writable, and no command may retry unsandboxed.
    static func toolchainSandboxSettings(granted: [String] = [], home: String = NSHomeDirectory(),
                                         userCacheDir: String? = darwinUserCacheDir()) -> String {
        var writable = [home + "/Library/Caches/org.swift.swiftpm", home + "/Library/org.swift.swiftpm"]
        if let c = userCacheDir { writable.append((c.hasSuffix("/") ? c : c + "/") + "clang/ModuleCache") }
        var sandbox: [String: Any] = ["filesystem": ["allowWrite": writable], "allowUnsandboxedCommands": false]
        if !granted.isEmpty { sandbox["excludedCommands"] = granted.flatMap { [$0, $0 + " *"] } }
        let data = (try? JSONSerialization.data(withJSONObject: ["sandbox": sandbox], options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Exclusions match the command text only; cd, pipes or redirects keep a call sandboxed.
    static func grantedCommandNote(_ operations: [String]) -> String {
        "NetRunner: the working directory is already the granted workspace. Run the granted commands ("
            + operations.joined(separator: ", ")
            + ") as plain single commands: no cd, no pipes, no redirects, no && chains. Other shell commands run in a sandbox."
    }

    static func darwinUserCacheDir() -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 else { return nil }
        return String(cString: buf)
    }
    /// Extracts assistant text from one stream-json line; returns (text, isFinalResult).
    static func text(fromStreamLine line: String) -> (String, Bool)? {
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

    // MARK: Chat
    func chat(model: String, body: Data, yield: @Sendable @escaping (String) -> Void) async throws {
        guard let path = Self.resolve(command) else { throw GatewayProviderError.unsupportedCLI("Claude Code CLI not found.") }
        guard let request = Self.parseRequest(body) else { throw GatewayProviderError.invalidResponse }
        let resume = request.session.map(Self.known) ?? false
        let grant: (cwd: String?, operations: [String])
        do { grant = try authorize(request) } catch let refusal as Refusal {
            let payload: [String: Any] = ["choices": [["delta": ["content": "[NetRunner gateway] " + refusal.description]]]]
            if let d = try? JSONSerialization.data(withJSONObject: payload), let s = String(data: d, encoding: .utf8) {
                yield("data: " + s + "\n"); yield("\n")
            }
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments(for: request, resume: resume, operations: grant.operations)
        let cwd = grant.cwd ?? NSTemporaryDirectory()
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.environment = Self.childEnvironment(ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()

        let state = StreamState()
        @Sendable func emit(_ text: String) {
            let payload: [String: Any] = ["choices": [["delta": ["content": text]]]]
            if let d = try? JSONSerialization.data(withJSONObject: payload), let s = String(data: d, encoding: .utf8) {
                yield("data: " + s + "\n"); yield("\n")
            }
        }
        @Sendable func consume(_ lines: [String]) {
            for line in lines {
                guard let (text, final) = Self.text(fromStreamLine: line) else { continue }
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
        try await withTaskCancellationHandler {
            try process.run()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                process.terminationHandler = { _ in c.resume() }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        // The last lines (often the only reply text, plus the result) can still be in the pipe
        // when the process exits; read them before closing the stream (J7 12-02: a Build card's
        // whole reply was dropped this way and the run stopped as "needs you").
        out.fileHandleForReading.readabilityHandler = nil
        gate.lock()
        consume(state.feed(out.fileHandleForReading.readDataToEndOfFile()) + state.flush())
        gate.unlock()
        if process.terminationStatus == 0, let s = request.session { Self.remember(s) }
        if process.terminationStatus != 0 && !state.emittedAny {
            emit("[Claude Code exited with status \(process.terminationStatus)]")
        }
        yield("data: [DONE]\n"); yield("\n")
    }

    final class StreamState: @unchecked Sendable {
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
}
