import Foundation
import CryptoKit

// One command run for the gateway's tool surface, inside the same isolation backend the build worker
// uses. The caller has already decided the command may run (owner approval, registered folder); this
// only enforces the boundary while it runs:
//   - writes land only in the registered folder and a private temp folder,
//   - credential and personal-data folders cannot be read,
//   - the network is off unless the owner approved this one command as an external effect,
//   - the environment is rebuilt from scratch (nothing inherited from the gateway),
//   - the whole process group is killed on timeout or on stop,
//   - and a receipt (command, folder, times, exit, output digest) is written per run.

public struct IsolatedCommandRequest: Sendable {
    public var argv: [String]
    public var display: String
    public var workspace: String
    public var receiptsDir: String
    public var allowNetwork: Bool
    public var timeout: TimeInterval
    public var maxOutput: Int
    public var home: String
    public var developerDir: String?
    public var extraPath: [String]

    public init(argv: [String], display: String, workspace: String, receiptsDir: String, allowNetwork: Bool = false,
                timeout: TimeInterval = 120, maxOutput: Int = 2 * 1024 * 1024, home: String = NSHomeDirectory(),
                developerDir: String? = nil, extraPath: [String] = []) {
        self.argv = argv
        self.display = display
        self.workspace = BuildWorkerConfig.realPath(workspace)
        self.receiptsDir = receiptsDir
        self.allowNetwork = allowNetwork
        self.timeout = timeout
        self.maxOutput = maxOutput
        self.home = home
        self.developerDir = developerDir
        self.extraPath = extraPath
    }
}

public enum IsolatedCommand {
    /// Runs the request and blocks until it ends. `onStart` receives the process group id.
    public static func run(_ request: IsolatedCommandRequest, backend: IsolationBackend? = nil,
                           onStart: ((pid_t) -> Void)? = nil) -> (receipt: BuildReceipt, output: Data) {
        let backend = backend ?? SeatbeltBackend(allowNetwork: request.allowNetwork, strictReads: true)
        let id = "run-" + UUID().uuidString.lowercased()
        let started = Date()
        try? FileManager.default.createDirectory(atPath: request.receiptsDir, withIntermediateDirectories: true)
        let outPath = request.receiptsDir + "/" + id + ".log"
        func finish(exit: Int32?, timedOut: Bool, refused: String?, output: Data) -> (BuildReceipt, Data) {
            FileManager.default.createFile(atPath: outPath, contents: output)
            let digest = SHA256.hash(data: output).map { String(format: "%02x", $0) }.joined()
            let r = BuildReceipt(id: id, command: request.display, workspace: request.workspace, backend: backend.name,
                                 startedAt: started, endedAt: Date(), exitCode: exit, timedOut: timedOut,
                                 refused: refused, outputSHA256: digest, outputPath: outPath)
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]; enc.dateEncodingStrategy = .iso8601
            if let d = try? enc.encode(r) {
                FileManager.default.createFile(atPath: request.receiptsDir + "/" + id + ".json", contents: d)
            }
            return (r, output)
        }
        guard let exe = request.argv.first, exe.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: exe) else {
            return finish(exit: nil, timedOut: false, refused: "\(BuildWorkerError.noExecutable(request.argv.first ?? ""))", output: Data())
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.workspace, isDirectory: &isDir), isDir.boolValue else {
            return finish(exit: nil, timedOut: false, refused: "The folder does not exist.", output: Data())
        }
        let tmpRequested = (NSTemporaryDirectory() as NSString).appendingPathComponent(id)
        try? FileManager.default.createDirectory(atPath: tmpRequested, withIntermediateDirectories: true)
        let tmp = BuildWorkerConfig.realPath(tmpRequested)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let wrapped: [String]
        do { wrapped = try backend.wrap(argv: request.argv, workspace: request.workspace, tmp: tmp, home: request.home) }
        catch { return finish(exit: nil, timedOut: false, refused: "\(error)", output: Data()) }

        var path = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        if let d = request.developerDir { path.insert(d + "/usr/bin", at: 0) }
        path += request.extraPath
        var env = ["HOME": request.home, "PATH": path.joined(separator: ":"), "TMPDIR": tmp + "/",
                   "LANG": "en_US.UTF-8", "NETRUNNER_GATEWAY_TOOL": "1"]
        if let d = request.developerDir { env["DEVELOPER_DIR"] = d }

        switch BuildWorker.spawn(wrapped, cwd: request.workspace, env: env, timeout: request.timeout,
                                 maxOutput: request.maxOutput, onStart: onStart) {
        case .failure(let e): return finish(exit: nil, timedOut: false, refused: "\(e)", output: Data())
        case .success(let r): return finish(exit: r.status, timedOut: r.timedOut, refused: nil, output: r.output)
        }
    }

    /// Signals a running command's whole process group. The caller must still hold the run (the
    /// child is not reaped yet), so the group id cannot have been reused.
    public static func signal(group pid: pid_t, force: Bool) {
        guard pid > 1 else { return }
        kill(-pid, force ? SIGKILL : SIGTERM)
    }
}
