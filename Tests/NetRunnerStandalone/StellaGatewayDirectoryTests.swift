import Foundation

// The Mac Gateway as a tool system in Stella's directory, with the sealed channel replaced by a
// script of replies in the Gateway's own form. The phone client itself is tested against the real
// Gateway in MacGateway/Tests (StellaGatewayPhoneClientTests).

final class ScriptedChannel: StellaGatewayChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(Int, [String: Any])] = []
    private(set) var requests: [[String: Any]] = []
    func queue(_ status: Int, _ result: [String: Any]) { lock.lock(); replies.append((status, result)); lock.unlock() }
    private func take(_ request: [String: Any]) -> (Int, [String: Any])? {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        return replies.isEmpty ? nil : replies.removeFirst()
    }
    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, body: Data) {
        let request = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let next = take(request)
        guard let (status, result) = next else { throw StellaContinuityError.transport }
        let envelope: [String: Any] = status == 200 ? ["jsonrpc": "2.0", "id": request["id"] ?? NSNull(), "result": result] : result
        return (status, try JSONSerialization.data(withJSONObject: envelope))
    }
}

@main
enum StellaGatewayDirectoryTests {
    static func check(_ good: Bool, _ label: String) {
        if !good { print("FAIL: " + label); exit(1) }
        print("PASS: " + label)
    }
    static func tool(_ text: String, _ status: String, isError: Bool = false, extra: [String: Any] = [:]) -> [String: Any] {
        var info = extra; info["status"] = status
        return ["content": [["type": "text", "text": text]], "isError": isError, "structuredContent": info]
    }

    static func main() async throws {
        let mac = StellaConnection(id: "mac-gateway", project: "mac", account: "owner", endpoint: "sealed:mac")
        let elsewhere = StellaConnection(id: "other", project: "x", account: "y", endpoint: "https://example.invalid")
        let channel = ScriptedChannel()
        let transport = StellaGatewayTaskTransport(connection: mac, channel: channel)
        let task = StellaDelegatedTask(connection: mac, capability: "files_read", argumentsJSON: #"{"path":"main.swift","workspace":"/w"}"#, resources: [])

        // Listing goes through the existing directory.
        channel.queue(200, ["tools": [["name": "files_read", "description": "Reads a file.", "inputSchema": ["type": "object"]],
                                      ["name": "shell_run", "description": "Runs a command.", "inputSchema": ["type": "object"]]]])
        let directory = StellaCapabilityDirectory()
        let count = try await directory.refresh(transport)
        check(count == 2, "the Mac's tools enter Stella's directory")
        check(channel.requests.last?["method"] as? String == "tools/list", "listing uses tools/list")

        // Done is done, with the Mac's receipt.
        final class Seen: @unchecked Sendable { var text = "" }
        let seen = Seen()
        channel.queue(200, tool("let a = 1", "done", extra: ["receipt": "run-7"]))
        let receipt = try await transport.execute(task, attemptID: UUID()) { seen.text = $0.text }
        check(receipt.remoteID == "run-7" && seen.text == "let a = 1", "a finished call returns the Mac's text and receipt")
        let params = channel.requests.last?["params"] as? [String: Any]
        check(params?["name"] as? String == "files_read" && (params?["arguments"] as? [String: Any])?["path"] as? String == "main.swift",
              "the exact tool and arguments are sent")
        check(receipt.summary.contains("not independent proof"), "the receipt is not presented as proof")

        // Waiting for the owner on the Mac's terms is never a finished task.
        func outcome(_ label: String, _ status: Int, _ reply: [String: Any], expect: StellaContinuityError) async {
            channel.queue(status, reply)
            seen.text = ""
            do {
                _ = try await transport.execute(task, attemptID: UUID()) { seen.text = $0.text }
                check(false, label)
            } catch let error as StellaContinuityError {
                check(error == expect && seen.text.isEmpty, label)
            } catch { check(false, label) }
        }
        await outcome("a call held for the fingerprint is blocked, not done", 200,
                      tool("Waiting for approval.", "approval_required",
                           extra: ["pending_id": "p1", "digest": "d1", "tool": "files_read", "preview": "Read main.swift", "expires_at": 4_000_000_000.0]),
                      expect: .blocked)
        await outcome("a refused call is blocked", 200, tool("Not a registered folder. Nothing ran.", "refused", isError: true), expect: .blocked)
        await outcome("a busy Mac is blocked", 200, tool("Another task is running.", "busy", isError: true), expect: .blocked)
        await outcome("tools switched off is blocked", 200, tool("Turned off.", "off", isError: true), expect: .blocked)
        await outcome("a tool that failed is a failure", 200, tool("exit 1", "done", isError: true), expect: .transport)
        await outcome("a stopped tool is a failure", 200, tool("Stopped.", "stopped"), expect: .transport)
        await outcome("a reply in no agreed form is a failure", 200, tool("All done!", "finished"), expect: .transport)
        await outcome("a Mac without tools is a failure", 503, ["error": "agent_tools_unavailable"], expect: .transport)
        await outcome("a waiting action for another tool is a failure", 200,
                      tool("Waiting.", "approval_required",
                           extra: ["pending_id": "p1", "digest": "d1", "tool": "shell_run", "preview": "rm", "expires_at": 4_000_000_000.0]),
                      expect: .transport)

        // A task addressed to another system is never sent to the Mac.
        let before = channel.requests.count
        do {
            _ = try await transport.execute(StellaDelegatedTask(connection: elsewhere, capability: "files_read", argumentsJSON: "{}", resources: []),
                                            attemptID: UUID()) { _ in }
            check(false, "a task for another connection is refused")
        } catch { check(channel.requests.count == before, "a task for another connection is refused before anything is sent") }
    }
}
