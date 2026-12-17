import Foundation

// MARK: - Real ACP transport over a spawned agent process (macOS, MacGateway)
//
// The owner's already-authenticated agent CLI (`claude --acp`, `codex`, `gemini`, …) speaks JSON-RPC
// 2.0 over stdio, one compact message per line. ProcessACPTransport spawns it and frames messages as
// newline-delimited JSON, so ACPClient drives it exactly as it drives the in-memory test transport.
//
// This is the "native-build register" piece of ACP: it runs a real subprocess, so it lives on the
// Mac (not the iOS app). It carries no credential surface — it only launches the owner's install,
// which authenticates itself. A live agent install is required for a real answer; the transport
// itself is exercised against a scripted subprocess in ACPProcessTransportTests.

final class ProcessACPTransport: ACPByteTransport, @unchecked Sendable {
    private let process: Process
    private let stdin: FileHandle
    private let stdout: FileHandle
    private let lock = NSLock()
    private var buffer = Data()

    init(launch argv: [String]) throws {
        guard let first = argv.first, !first.isEmpty else { throw ACPAgentUnavailable() }
        let p = Process()
        // Resolve the command on PATH via /usr/bin/env so the owner's install is found as installed.
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = argv
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        try p.run()
        self.process = p
        self.stdin = inPipe.fileHandleForWriting
        self.stdout = outPipe.fileHandleForReading
    }

    func send(_ message: Data) async throws {
        var line = message
        line.append(0x0A)   // newline-framed
        try stdin.write(contentsOf: line)
    }

    func receive() async throws -> Data? {
        while true {
            if let line = takeBufferedLine() { return line }
            let chunk = stdout.availableData   // blocks until data or EOF
            if chunk.isEmpty { return takeBufferedLine() ?? nil }   // EOF: flush any trailing line
            lock.lock(); buffer.append(chunk); lock.unlock()
        }
    }

    private func takeBufferedLine() -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let nl = buffer.firstIndex(of: 0x0A) else { return nil }
        let line = buffer.subdata(in: buffer.startIndex..<nl)
        buffer.removeSubrange(buffer.startIndex...nl)
        return line.isEmpty ? takeBufferedLineLocked() : line
    }
    // Skip blank lines without recursing into the lock.
    private func takeBufferedLineLocked() -> Data? {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { return line }
        }
        return nil
    }

    func terminate() {
        if process.isRunning { process.terminate() }
        try? stdin.close()
    }
}

/// An ACP host backed by a spawned agent process. openChannel() launches a fresh agent for one turn.
struct ProcessACPAgentHost: ACPAgentHost {
    let descriptor: ACPAgentDescriptor
    func openChannel() throws -> ACPByteTransport {
        try ProcessACPTransport(launch: descriptor.launch)
    }
}
