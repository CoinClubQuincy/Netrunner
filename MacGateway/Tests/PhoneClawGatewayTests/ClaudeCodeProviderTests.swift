import XCTest
@testable import PhoneClawGateway

final class ClaudeCodeProviderTests: XCTestCase {
    private func body(_ prompt: String, session: String? = nil, workdir: String? = nil) -> Data {
        var json: [String: Any] = ["model": "claude-code", "messages": [["role": "user", "content": prompt]]]
        if let session { json["netrunner_session"] = session }
        if let workdir { json["netrunner_workdir"] = workdir }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testRequestParsingNormalizesSessionAndRejectsNonUUID() {
        let id = UUID()
        XCTAssertEqual(ClaudeCodeSessionProvider.parseRequest(body("hi", session: id.uuidString))?.session, id.uuidString.lowercased())
        XCTAssertNil(ClaudeCodeSessionProvider.parseRequest(body("hi", session: "--dangerously-skip-permissions"))?.session)
        XCTAssertNil(ClaudeCodeSessionProvider.parseRequest(body("")))
    }

    func testArgumentsCreateThenResumeAndKeepPromptAfterSeparator() {
        let p = ClaudeCodeSessionProvider(id: "claude", command: "claude")
        let r = ClaudeCodeSessionProvider.Request(prompt: "--help me", session: "abc", workdir: nil)
        let first = p.arguments(for: r, resume: false)
        XCTAssertTrue(first.contains("--session-id") && !first.contains("--resume"))
        XCTAssertEqual(Array(first.suffix(2)), ["--", "--help me"], "prompt can never be parsed as a flag")
        XCTAssertTrue(p.arguments(for: r, resume: true).contains("--resume"))
        XCTAssertEqual(first[first.firstIndex(of: "--permission-mode")! + 1], "plan", "read-only by default")
    }

    func testUnsupportedPermissionModeFallsBackToPlan() {
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", permissionMode: "bypassPermissions")
        XCTAssertEqual(p.permissionMode, "plan")
    }

    func testWorkingDirectoryAllowlist() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nr-root-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("repo"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolvedRoot = root.resolvingSymlinksInPath().path
        let p = ClaudeCodeSessionProvider(id: "c", command: "claude", allowedRoots: [resolvedRoot])
        XCTAssertEqual(p.workingDirectory(resolvedRoot + "/repo"), resolvedRoot + "/repo")
        XCTAssertNil(p.workingDirectory(resolvedRoot + "/../"), "traversal out of root refused")
        XCTAssertNil(p.workingDirectory("/etc"))
        XCTAssertNil(p.workingDirectory(nil))
    }

    func testStreamLineParsing() {
        let a = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"tool_use","name":"Read"}]}}"#
        XCTAssertEqual(ClaudeCodeSessionProvider.text(fromStreamLine: a)?.0, "Hello")
        XCTAssertEqual(ClaudeCodeSessionProvider.text(fromStreamLine: #"{"type":"result","result":"Done","is_error":false}"#)?.1, true)
        XCTAssertNil(ClaudeCodeSessionProvider.text(fromStreamLine: #"{"type":"system","subtype":"init"}"#))
        XCTAssertNil(ClaudeCodeSessionProvider.text(fromStreamLine: "not json"))
    }

    /// Live: runs the real Claude Code CLI twice in one session. Opt-in (costs a request).
    func testLiveSessionContinuity() async throws {
        guard ProcessInfo.processInfo.environment["NETRUNNER_LIVE_CLAUDE"] == "1" else { throw XCTSkip("set NETRUNNER_LIVE_CLAUDE=1") }
        let p = ClaudeCodeSessionProvider(id: "claude", command: "claude")
        let session = UUID().uuidString
        final class Sink: @unchecked Sendable { var text = ""; let l = NSLock(); func add(_ s: String) { l.lock(); text += s; l.unlock() } }
        let first = Sink(), second = Sink()
        try await p.chat(model: "claude-code", body: body("Remember the codeword NEONFOX. Reply only OK.", session: session)) { first.add($0) }
        try await p.chat(model: "claude-code", body: body("What codeword did I give you? Reply with the word only.", session: session)) { second.add($0) }
        XCTAssertTrue(first.text.contains("[DONE]"))
        XCTAssertTrue(second.text.uppercased().contains("NEONFOX"), "second turn resumed the same session: \(second.text)")
    }
}
