import Foundation

// Real Claude Code sessions on this Mac for NetRunner Multi-Terminal (roadmap M5.04).
// - Persistent: a request carrying "netrunner_session" (UUID) creates that session the
//   first time and resumes it afterwards, so context is not repeated.
// - Scoped: default permission mode is "plan" (read-only). The working directory must be
//   inside an owner-configured allowlist; anything else runs in a scratch directory.
// - Streams assistant text as OpenAI-style SSE deltas; terminates the process on cancel.

struct ClaudeCodeSessionProvider: GatewayProvider {
    let id: String
    let command: String
    let allowedRoots: [String]
    let permissionMode: String

    init(id: String, command: String, allowedRoots: [String] = [], permissionMode: String = "plan") {
        self.id = id
        self.command = command
        self.allowedRoots = allowedRoots.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        self.permissionMode = ["plan", "default"].contains(permissionMode) ? permissionMode : "plan"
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
    }
    static func parseRequest(_ body: Data) -> Request? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let prompt = GatewayBody.lastUserContent(body), !prompt.isEmpty else { return nil }
        let session = (json["netrunner_session"] as? String).flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        return Request(prompt: prompt, session: session, workdir: json["netrunner_workdir"] as? String)
    }
    func workingDirectory(_ requested: String?) -> String? {
        guard let requested else { return nil }
        let path = URL(fileURLWithPath: requested).standardizedFileURL.resolvingSymlinksInPath().path
        return allowedRoots.contains { path == $0 || path.hasPrefix($0 + "/") } ? path : nil
    }
    func arguments(for request: Request, resume: Bool) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--permission-mode", permissionMode]
        if let s = request.session { args += resume ? ["--resume", s] : ["--session-id", s] }
        args += ["--", request.prompt]
        return args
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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments(for: request, resume: resume)
        let cwd = workingDirectory(request.workdir) ?? NSTemporaryDirectory()
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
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
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            for line in state.feed(chunk) {
                guard let (text, final) = Self.text(fromStreamLine: line) else { continue }
                if final {
                    // Only emit the final result if no assistant text streamed (avoids duplicates).
                    if !state.emittedAny { emit(text) }
                } else { state.markEmitted(); emit(text + "\n") }
            }
        }
        try await withTaskCancellationHandler {
            try process.run()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                process.terminationHandler = { _ in c.resume() }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        out.fileHandleForReading.readabilityHandler = nil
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
    }
}
