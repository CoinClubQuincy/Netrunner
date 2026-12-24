import Foundation
import NetRunnerIsolation

// MCP stdio server with one tool, run_granted_command. The gateway starts one per Claude Code
// build/evaluate session with that session's workspace and granted commands:
//   netrunner-build-worker --workspace <dir> --granted "swift test" [--granted ...]
//                          --receipts <dir> [--timeout <seconds>] [--developer-dir <dir>]

var workspace = "", receipts = "", timeout: TimeInterval = 900, granted: [String] = [], developerDir: String?
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--workspace": workspace = it.next() ?? ""
    case "--granted": if let g = it.next() { granted.append(g) }
    case "--receipts": receipts = it.next() ?? ""
    case "--timeout": timeout = TimeInterval(it.next() ?? "") ?? 900
    case "--developer-dir": developerDir = it.next()
    default: break
    }
}
guard workspace.hasPrefix("/"), receipts.hasPrefix("/") else {
    FileHandle.standardError.write(Data("netrunner-build-worker: --workspace and --receipts must be absolute paths\n".utf8))
    exit(2)
}
let worker = BuildWorker(config: BuildWorkerConfig(workspace: workspace, granted: granted, receiptsDir: receipts,
                                                   timeout: timeout, developerDir: developerDir))

func send(_ obj: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
    FileHandle.standardOutput.write(d + Data("\n".utf8))
}

let toolSchema: [String: Any] = [
    "name": "run_granted_command",
    "description": "Runs one command the owner granted for this workspace (exactly as granted: "
        + granted.joined(separator: ", ")
        + ") in NetRunner's isolated build worker: no shell, no network, no credentials, writes only inside the workspace. Returns the exit code and the output tail, and records a receipt.",
    "inputSchema": ["type": "object",
                    "properties": ["command": ["type": "string", "enum": granted]],
                    "required": ["command"]],
]

while let line = readLine(strippingNewline: true) {
    guard let data = line.data(using: .utf8),
          let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let method = msg["method"] as? String else { continue }
    let id = msg["id"]
    switch method {
    case "initialize":
        let version = ((msg["params"] as? [String: Any])?["protocolVersion"] as? String) ?? "2025-06-18"
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": [
            "protocolVersion": version, "capabilities": ["tools": [:]],
            "serverInfo": ["name": "netrunner-build", "version": "1"]]])
    case "tools/list":
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": ["tools": [toolSchema]]])
    case "tools/call":
        let params = msg["params"] as? [String: Any]
        let command = ((params?["arguments"] as? [String: Any])?["command"] as? String) ?? ""
        let (r, output) = worker.run(command)
        let tail = String(output.suffix(12_000))
        let text: String
        if let refused = r.refused {
            text = "REFUSED: \(refused)\nreceipt: \(r.id)"
        } else {
            text = "exit \(r.exitCode.map(String.init) ?? "?")\(r.timedOut ? " (timed out, process group killed)" : "")\nreceipt: \(r.id)\n\n" + tail
        }
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": [
            "content": [["type": "text", "text": text]],
            "isError": r.refused != nil || r.timedOut || r.exitCode != 0]])
    case "ping":
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": [:]])
    default:
        if id != nil {
            send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "method not found"]])
        }
    }
}
