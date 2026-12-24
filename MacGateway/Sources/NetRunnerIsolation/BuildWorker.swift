import Foundation
import CryptoKit

// NetRunner build worker.
//
// Claude Code's own shell stays in its agent sandbox. Commands the owner granted for one workspace
// (Face ID build grant on the phone, e.g. "swift test") are not run by the agent's shell: the agent
// calls this worker (an MCP tool started by the gateway for that one session), which
//   1. accepts only a command that exactly equals one of the granted commands,
//   2. runs it with no shell, a sanitized environment and its own temp folder,
//   3. inside an isolation backend (today: Seatbelt via sandbox-exec; replaceable),
//   4. in its own process group, killed as a whole on timeout,
//   5. and writes a durable receipt (command, workspace, times, exit, output digest) per run.

public struct BuildWorkerConfig: Sendable {
    public var workspace: String
    public var granted: [String]
    public var receiptsDir: String
    public var timeout: TimeInterval
    public var home: String
    public var developerDir: String?

    public init(workspace: String, granted: [String], receiptsDir: String, timeout: TimeInterval = 900,
                home: String = NSHomeDirectory(), developerDir: String? = nil) {
        self.workspace = BuildWorkerConfig.realPath(workspace)
        self.granted = granted
        self.receiptsDir = receiptsDir
        self.timeout = timeout
        self.home = home
        self.developerDir = developerDir
    }
}

extension BuildWorkerConfig {
    /// realpath(3): Foundation's resolvingSymlinksInPath drops "/private" from /private/var,
    /// which Seatbelt path rules would then not match.
    public static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }
}

public struct BuildReceipt: Codable, Equatable, Sendable {
    public var id: String
    public var command: String
    public var workspace: String
    public var backend: String
    public var startedAt: Date
    public var endedAt: Date
    public var exitCode: Int32?
    public var timedOut: Bool
    public var refused: String?
    public var outputSHA256: String
    public var outputPath: String

    public init(id: String, command: String, workspace: String, backend: String, startedAt: Date, endedAt: Date,
                exitCode: Int32?, timedOut: Bool, refused: String?, outputSHA256: String, outputPath: String) {
        self.id = id; self.command = command; self.workspace = workspace; self.backend = backend
        self.startedAt = startedAt; self.endedAt = endedAt; self.exitCode = exitCode; self.timedOut = timedOut
        self.refused = refused; self.outputSHA256 = outputSHA256; self.outputPath = outputPath
    }
}

public enum BuildWorkerError: Error, Equatable, CustomStringConvertible {
    case notGranted(String)
    case unsafe(String)
    case noExecutable(String)
    case spawnFailed(Int32)

    public var description: String {
        switch self {
        case .notGranted(let c): return "'\(c)' is not one of the commands the owner granted for this workspace."
        case .unsafe(let c): return "'\(c)' contains shell syntax; granted commands run without a shell."
        case .noExecutable(let c): return "No allowed executable for '\(c)'."
        case .spawnFailed(let e): return "Could not start the command (errno \(e))."
        }
    }
}

/// Replaceable isolation: wraps an argv so it runs inside the backend's boundary.
public protocol IsolationBackend: Sendable {
    var name: String { get }
    func wrap(argv: [String], workspace: String, tmp: String, home: String) throws -> [String]
}

/// Seatbelt (sandbox-exec). Deprecated by Apple but functional on macOS 26; kept behind the
/// protocol so it can be replaced (e.g. a VM or container backend) without touching the worker.
public struct SeatbeltBackend: IsolationBackend {
    public let name: String
    /// The build worker's boundary denies the network. The gateway's tool surface may lift that for
    /// one owner-approved external-effect command; nothing else about the boundary changes.
    public let allowNetwork: Bool
    /// Extra folders a general shell command may not read (the build profile's list plus these).
    public let strictReads: Bool
    public init() { name = "seatbelt"; allowNetwork = false; strictReads = false }
    public init(allowNetwork: Bool, strictReads: Bool) {
        self.name = allowNetwork ? "seatbelt+network" : "seatbelt"
        self.allowNetwork = allowNetwork
        self.strictReads = strictReads
    }

    /// Further credential and personal-data folders denied to general shell commands.
    public static let strictReadDenials = [
        "/.gnupg", "/.docker", "/.kube", "/.azure", "/.okta", "/.terraform.d", "/.npmrc", "/.pypirc",
        "/.vault-token", "/.zsh_history", "/.bash_history", "/.zsh_sessions",
        "/Library/Safari", "/Library/Cookies", "/Library/Containers", "/Library/Group Containers",
        "/Library/Mobile Documents", "/Library/CloudStorage", "/Library/Accounts", "/Pictures",
    ]

    /// The profile this backend applies.
    public var effectiveProfile: String {
        var p = Self.profile
        if allowNetwork {
            p = p.replacingOccurrences(of: "(deny network*)\n", with: "")
                 .replacingOccurrences(of: "(allow network* (local unix-socket))\n", with: "")
        }
        if strictReads {
            let lines = Self.strictReadDenials.map { "  (subpath (string-append (param \"HOME\") \"\($0)\"))" }
            p += "\n(deny file-read*\n" + lines.joined(separator: "\n") + ")"
        }
        return p
    }

    public static let profile = """
    (version 1)
    (allow default)
    (deny network*)
    (allow network* (local unix-socket))
    (deny file-write*)
    (allow file-write*
      (subpath (param "WORKSPACE"))
      (subpath (param "TMP"))
      (subpath (string-append (param "UF") "/C/clang"))
      (subpath (string-append (param "UF") "/T/TemporaryItems"))
      (subpath (string-append (param "HOME") "/Library/Caches/org.swift.swiftpm"))
      (subpath (string-append (param "HOME") "/Library/org.swift.swiftpm"))
      (regex #"^/dev/"))
    (deny file-read*
      (subpath (string-append (param "HOME") "/.ssh"))
      (subpath (string-append (param "HOME") "/.aws"))
      (subpath (string-append (param "HOME") "/.config"))
      (subpath (string-append (param "HOME") "/.claude"))
      (subpath (string-append (param "HOME") "/.codex"))
      (literal (string-append (param "HOME") "/.netrc"))
      (literal (string-append (param "HOME") "/.gitconfig"))
      (subpath (string-append (param "HOME") "/Library/Keychains"))
      (subpath (string-append (param "HOME") "/Library/Messages"))
      (subpath (string-append (param "HOME") "/Library/Mail"))
      (subpath (string-append (param "HOME") "/Library/Application Support"))
      (subpath (string-append (param "HOME") "/Documents"))
      (subpath (string-append (param "HOME") "/Desktop"))
      (subpath (string-append (param "HOME") "/Downloads"))
      (subpath (string-append (param "HOME") "/reports")))
    (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc"))
    """

    /// Per-user /private/var/folders/xx/yyyy directory. Only two of its subfolders are writable:
    /// C/clang (module cache) and T/TemporaryItems (Foundation's atomic-replace staging, which
    /// SwiftPM uses regardless of TMPDIR). The rest of the shared per-user temp stays read-only.
    public static func userFolders() -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 else { return nil }
        let cache = BuildWorkerConfig.realPath(String(cString: buf))
        return (cache as NSString).deletingLastPathComponent
    }

    public func wrap(argv: [String], workspace: String, tmp: String, home: String) throws -> [String] {
        guard let uf = Self.userFolders() else { throw BuildWorkerError.noExecutable("sandbox-exec") }
        return ["/usr/bin/sandbox-exec", "-p", effectiveProfile,
                "-D", "WORKSPACE=" + workspace, "-D", "TMP=" + tmp, "-D", "UF=" + uf, "-D", "HOME=" + home] + argv
    }
}

public struct BuildWorker: Sendable {
    public let config: BuildWorkerConfig
    public let backend: IsolationBackend

    public init(config: BuildWorkerConfig, backend: IsolationBackend = SeatbeltBackend()) {
        self.config = config
        self.backend = backend
    }

    static let shellSyntax = Set(";&|`$<>()\n\\*?'\"~{}[]#!")

    /// Exact match only: "swift test" granted does not admit "swift test --filter X" or "swift build".
    public func authorize(_ command: String) throws -> [String] {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.contains(where: { Self.shellSyntax.contains($0) }) else { throw BuildWorkerError.unsafe(c) }
        guard config.granted.contains(c) else { throw BuildWorkerError.notGranted(c) }
        return c.split(separator: " ").map(String.init)
    }

    /// Executables come from fixed system and toolchain locations only, never the agent's PATH.
    func resolve(_ tool: String) -> String? {
        var dirs = ["/usr/bin", "/bin"]
        if let d = config.developerDir { dirs.insert(d + "/usr/bin", at: 0) }
        return dirs.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func environment(tmp: String) -> [String: String] {
        var env = ["HOME": config.home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": tmp + "/",
                   "LANG": "en_US.UTF-8", "NETRUNNER_BUILD_WORKER": "1"]
        if let d = config.developerDir { env["DEVELOPER_DIR"] = d }
        return env
    }

    /// Runs one granted command. Refusals also leave a receipt.
    public func run(_ command: String, maxOutput: Int = 2 * 1024 * 1024,
                    onStart: ((pid_t) -> Void)? = nil) -> (receipt: BuildReceipt, output: String) {
        let id = "run-" + UUID().uuidString.lowercased()
        let started = Date()
        try? FileManager.default.createDirectory(atPath: config.receiptsDir, withIntermediateDirectories: true)
        let outPath = config.receiptsDir + "/" + id + ".log"
        func finish(exit: Int32?, timedOut: Bool, refused: String?, output: Data) -> (BuildReceipt, String) {
            FileManager.default.createFile(atPath: outPath, contents: output)
            let digest = SHA256.hash(data: output).map { String(format: "%02x", $0) }.joined()
            let r = BuildReceipt(id: id, command: command, workspace: config.workspace, backend: backend.name,
                                 startedAt: started, endedAt: Date(), exitCode: exit, timedOut: timedOut,
                                 refused: refused, outputSHA256: digest, outputPath: outPath)
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]; enc.dateEncodingStrategy = .iso8601
            if let d = try? enc.encode(r) {
                FileManager.default.createFile(atPath: config.receiptsDir + "/" + id + ".json", contents: d)
            }
            return (r, String(decoding: output, as: UTF8.self))
        }
        let argv: [String]
        do {
            var parts = try authorize(command)
            guard let exe = resolve(parts[0]) else { throw BuildWorkerError.noExecutable(parts[0]) }
            parts[0] = exe
            // SwiftPM's own nested sandbox cannot start inside the worker's; the worker's is the boundary.
            if exe.hasSuffix("/swift"), parts.count > 1, ["build", "test", "run"].contains(parts[1]) {
                parts.insert("--disable-sandbox", at: 2)
            }
            argv = parts
        } catch {
            return finish(exit: nil, timedOut: false, refused: "\(error)", output: Data())
        }
        let tmpRequested = (NSTemporaryDirectory() as NSString).appendingPathComponent(id)
        try? FileManager.default.createDirectory(atPath: tmpRequested, withIntermediateDirectories: true)
        let tmp = BuildWorkerConfig.realPath(tmpRequested)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let wrapped: [String]
        do { wrapped = try backend.wrap(argv: argv, workspace: config.workspace, tmp: tmp, home: config.home) }
        catch { return finish(exit: nil, timedOut: false, refused: "\(error)", output: Data()) }

        let result = Self.spawn(wrapped, cwd: config.workspace, env: environment(tmp: tmp),
                                timeout: config.timeout, maxOutput: maxOutput, onStart: onStart)
        switch result {
        case .failure(let e): return finish(exit: nil, timedOut: false, refused: "\(e)", output: Data())
        case .success(let r): return finish(exit: r.status, timedOut: r.timedOut, refused: nil, output: r.output)
        }
    }

    struct SpawnResult { var status: Int32; var timedOut: Bool; var output: Data }

    /// posix_spawn in a new process group; on timeout the whole group gets SIGTERM, then SIGKILL.
    /// `onStart` receives the child's process id (also its process group id) as soon as it exists.
    static func spawn(_ argv: [String], cwd: String, env: [String: String], timeout: TimeInterval,
                      maxOutput: Int, onStart: ((pid_t) -> Void)? = nil) -> Result<SpawnResult, BuildWorkerError> {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return .failure(.spawnFailed(errno)) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        posix_spawn_file_actions_addclose(&actions, fds[0])
        posix_spawn_file_actions_addclose(&actions, fds[1])
        posix_spawn_file_actions_addchdir_np(&actions, cwd)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        posix_spawn_file_actions_addinherit_np(&actions, 0)
        posix_spawn_file_actions_addinherit_np(&actions, 1)
        posix_spawn_file_actions_addinherit_np(&actions, 2)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); return .failure(.spawnFailed(rc)) }
        onStart?(pid)

        let lock = NSLock()
        var output = Data()
        let reader = Thread {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fds[0], &buf, buf.count)
                if n <= 0 { break }
                lock.lock()
                if output.count < maxOutput { output.append(contentsOf: buf[0..<min(n, maxOutput - output.count)]) }
                lock.unlock()
            }
            close(fds[0])
        }
        reader.start()

        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        var timedOut = false
        while true {
            let w = waitpid(pid, &status, WNOHANG)
            if w == pid { break }
            if w < 0 { break }
            if Date() >= deadline, !timedOut {
                timedOut = true
                kill(-pid, SIGTERM)
                usleep(2_000_000)
                kill(-pid, SIGKILL)
            }
            usleep(50_000)
        }
        // Children that outlived the leader belong to the same group.
        kill(-pid, SIGKILL)
        while !reader.isFinished { usleep(10_000) }
        lock.lock(); defer { lock.unlock() }
        let exit: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return .success(SpawnResult(status: exit, timedOut: timedOut, output: output))
    }
}
