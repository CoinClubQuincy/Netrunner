import XCTest
import NetRunnerIsolation
@testable import PhoneClawGateway

// The phone's client (Tools/StellaGatewayTools.swift, the same file the app compiles) talking to
// the real Gateway tool surface in this process. Only the sealed network hop is replaced: the
// channel below hands each request to the surface exactly as the sealed route does.

private final class InProcessChannel: StellaGatewayChannel, @unchecked Sendable {
    var surface: GatewayToolSurface?
    let device: SealedDeviceRecord
    private let lock = NSLock()
    private(set) var sent: [(path: String, body: Data?)] = []
    init(surface: GatewayToolSurface?, device: SealedDeviceRecord) { self.surface = surface; self.device = device }

    private func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }

    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, body: Data) {
        lock.lock(); sent.append((path, body)); lock.unlock()
        guard let surface else { return (503, data(["error": "agent_tools_unavailable"])) }
        switch (method, path) {
        case ("POST", "/v1/mcp"):
            if let reply = await surface.handle(body, device: device) { return (200, data(reply)) }
            return (202, Data())
        case ("POST", "/v1/mcp/approve"):
            let (status, reply) = await surface.approve(body, device: device)
            return (status, data(reply))
        case ("POST", "/v1/mcp/decline"):
            let (status, reply) = surface.decline(body, device: device)
            return (status, data(reply))
        case ("POST", "/v1/mcp/stop"): return (200, data(surface.stop(device: device)))
        case ("GET", "/v1/mcp/status"): return (200, data(surface.status(device: device)))
        default: return (404, Data())
        }
    }
}

private struct QuietCommands: GatewayCommandRunning {
    static func receipt(_ command: String) -> BuildReceipt {
        BuildReceipt(id: "run-phone-test", command: command, workspace: "", backend: "test", startedAt: Date(), endedAt: Date(),
                     exitCode: 0, timedOut: false, refused: nil, outputSHA256: "", outputPath: "")
    }
    func runBuild(workspace: String, command: String, receiptsDir: String, developerDir: String?,
                  onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        (Self.receipt(command), Data("Build complete\n".utf8))
    }
    func run(_ request: IsolatedCommandRequest,
             onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        (Self.receipt(request.display), Data("ok\n".utf8))
    }
}

final class StellaGatewayPhoneClientTests: XCTestCase {
    private var root = ""
    private var project = ""
    private var power = GatewayAgentSwitch(path: nil, initiallyOn: true)
    private var surface: GatewayToolSurface!
    private var channel: InProcessChannel!
    private var otherChannel: InProcessChannel!
    private var phone: StellaGatewayTools { StellaGatewayTools(channel: channel) }

    override func setUpWithError() throws {
        root = BuildWorkerConfig.realPath(NSTemporaryDirectory()) + "/gw-phone-" + UUID().uuidString
        project = root + "/home/code/app"  // secret-scan: allow home-directory-path: made-up folder inside the test temp directory
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/state", withIntermediateDirectories: true)
        try "let a = 1\n".write(toFile: project + "/main.swift", atomically: true, encoding: .utf8)
        power = GatewayAgentSwitch(path: nil, initiallyOn: true)
        let registry = GatewayWorkspaceRegistry(path: nil, home: root + "/home", stateDir: root + "/state")
        let environment = GatewayToolEnvironment(registry: registry, home: root + "/home", stateDir: root + "/state", developerDir: nil,
                                                 commands: QuietCommands(), clock: { Date() })
        surface = GatewayToolSurface(power: power, environment: environment, audit: GatewayToolAudit(directory: nil), tools: GatewayTools.standard())
        channel = InProcessChannel(surface: surface, device: SealedDeviceRecord(deviceID: "device-a", name: "Phone", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture))
        otherChannel = InProcessChannel(surface: surface, device: SealedDeviceRecord(deviceID: "device-b", name: "Other", publicKeyB64: "", pairedAt: Date(), expiresAt: .distantFuture))
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func pending(_ outcome: StellaGatewayOutcome, file: StaticString = #filePath, line: UInt = #line) throws -> StellaGatewayPending {
        guard case .approvalRequired(let pending) = outcome else {
            XCTFail("expected approval_required, got \(outcome)", file: file, line: line); throw StellaGatewayClientError.malformed
        }
        return pending
    }

    private func register() async throws {
        let asked = try await phone.call("workspace_register", arguments: ["path": project])
        let outcome = try await phone.approve(try pending(asked), ownerVerified: true)
        guard case .done = outcome else { return XCTFail("register: \(outcome)") }
    }

    func testThePhoneListsTheMacsToolsWithTheMacsOwnRules() async throws {
        let tools = try await phone.list() ?? []
        XCTAssertEqual(Set(tools.map(\.name)), Set(GatewayTools.standard().map(\.name)))
        let shell = try XCTUnwrap(tools.first { $0.name == "shell_run" })
        XCTAssertEqual(shell.toolClass, "shell")
        XCTAssertEqual(shell.approval, "every-time")
        XCTAssertTrue(shell.schemaJSON.contains("\"command\""))
        XCTAssertFalse(shell.summary.isEmpty)
    }

    func testAFreeToolIsDoneAtOnceWithTheMacsText() async throws {
        try await register()
        let read = try await phone.call("files_read", arguments: ["workspace": project, "path": "main.swift"])
        guard case .done(let text, _) = read else { return XCTFail("\(read)") }
        XCTAssertTrue(text.contains("let a = 1"))
    }

    func testAGatedCallIsNeverReportedDoneAndCarriesTheMacsPreview() async throws {
        let asked = try await phone.call("workspace_register", arguments: ["path": project])
        let waiting = try pending(asked)
        XCTAssertEqual(waiting.tool, "workspace_register")
        XCTAssertTrue(waiting.preview.contains(project), "the preview is the Mac's own words")
        XCTAssertFalse(waiting.digest.isEmpty)
        XCTAssertGreaterThan(waiting.expiresAt, Date())
        let status = try await phone.status()
        XCTAssertEqual(status?.folders, [], "nothing changed on the Mac while it waits")
        XCTAssertEqual(status?.waiting, [waiting], "status shows the same waiting action")
        XCTAssertEqual(status?.enabled, true)
    }

    func testWithoutTheOwnersVerificationNothingIsSentToTheMac() async throws {
        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        let before = channel.sent.count
        let outcome = try await phone.approve(waiting, ownerVerified: false)
        guard case .refused(let why) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(why.contains("fingerprint"))
        XCTAssertEqual(channel.sent.count, before, "no request left the phone")
        let folders = try await phone.status()?.folders
        XCTAssertEqual(folders, [])
        // The action is still waiting and can still be approved properly.
        let done = try await phone.approve(waiting, ownerVerified: true)
        guard case .done = done else { return XCTFail("\(done)") }
        let after = try await phone.status()?.folders
        XCTAssertEqual(after, [project])
    }

    func testAnApprovalSendsExactlyTheMacsIdAndDigest() async throws {
        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        _ = try await phone.approve(waiting, ownerVerified: true)
        let body = try XCTUnwrap(channel.sent.last { $0.path == "/v1/mcp/approve" }?.body)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(sent["pending_id"] as? String, waiting.id)
        XCTAssertEqual(sent["digest"] as? String, waiting.digest)
        XCTAssertEqual(sent["biometric"] as? Bool, true)
        XCTAssertEqual(sent.count, 3, "nothing else travels with an approval")
    }

    func testAnApprovalCannotBeReusedAlteredOrBorrowed() async throws {
        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        let forged = StellaGatewayPending(id: waiting.id, digest: String(repeating: "0", count: waiting.digest.count), tool: waiting.tool,
                                          title: waiting.title, rule: waiting.rule, preview: waiting.preview, expiresAt: waiting.expiresAt)
        do { let o = try await phone.approve(forged, ownerVerified: true); guard case .refused = o else { return XCTFail("forged digest: \(o)") } }
        do {
            let o = try await StellaGatewayTools(channel: otherChannel).approve(waiting, ownerVerified: true)
            guard case .refused = o else { return XCTFail("another device: \(o)") }
        }
        let folders = try await phone.status()?.folders
        XCTAssertEqual(folders, [])
        let again = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        do { let o = try await phone.approve(again, ownerVerified: true); guard case .done = o else { return XCTFail("\(o)") } }
        do { let o = try await phone.approve(again, ownerVerified: true); guard case .refused = o else { return XCTFail("used twice: \(o)") } }
    }

    func testAnExpiredRequestIsNotSent() async throws {
        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        let before = channel.sent.count
        let outcome = try await phone.approve(waiting, ownerVerified: true, now: waiting.expiresAt.addingTimeInterval(1))
        guard case .refused(let why) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(why.contains("expired"))
        XCTAssertEqual(channel.sent.count, before)
    }

    func testDeclineDropsTheWaitingAction() async throws {
        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        do { let dropped = try await phone.decline(waiting); XCTAssertTrue(dropped) }
        do { let dropped = try await phone.decline(waiting); XCTAssertFalse(dropped, "there is nothing left to decline") }
        let outcome = try await phone.approve(waiting, ownerVerified: true)
        guard case .refused = outcome else { return XCTFail("\(outcome)") }
        let status = try await phone.status()
        XCTAssertEqual(status?.waiting, [])
        XCTAssertEqual(status?.folders, [])
    }

    func testRefusedOffAndUnavailableAreEachNamed() async throws {
        let refused = try await phone.call("files_read", arguments: ["workspace": project, "path": "main.swift"])
        guard case .refused(let why) = refused else { return XCTFail("\(refused)") }
        XCTAssertFalse(why.isEmpty, "the Mac's own reason is passed on")

        let waiting = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        power.set(false)
        do { let o = try await phone.call("mac_status", arguments: [:]); guard case .off = o else { return XCTFail("\(o)") } }
        do { let o = try await phone.approve(waiting, ownerVerified: true); guard case .off = o else { return XCTFail("\(o)") } }
        do { let s = try await phone.status(); XCTAssertEqual(s?.enabled, false) }

        channel.surface = nil
        do { let o = try await phone.call("mac_status", arguments: [:]); guard case .unavailable = o else { return XCTFail("\(o)") } }
        do { let o = try await phone.approve(waiting, ownerVerified: true); guard case .unavailable = o else { return XCTFail("\(o)") } }
        do { let tools = try await phone.list(); XCTAssertNil(tools) }
        do { let s = try await phone.status(); XCTAssertNil(s) }
    }

    func testStopEndsTheSessionAndWhatWasWaiting() async throws {
        _ = try pending(try await phone.call("workspace_register", arguments: ["path": project]))
        do { let stopped = try await phone.stop(); XCTAssertNil(stopped, "nothing was running") }
        let status = try await phone.status()
        XCTAssertEqual(status?.waiting, [])
    }

    func testAnUnknownToolIsNotASuccess() async throws {
        do {
            let outcome = try await phone.call("launch_rocket", arguments: [:])
            if case .done = outcome { XCTFail("an unknown tool must never be done") }
        } catch { /* a protocol error is an acceptable answer; success is not */ }
    }

    // MARK: Replies the phone must not trust

    func testRepliesOutsideTheAgreedFormAreErrorsNeverDone() {
        func result(_ status: Any?, isError: Any? = false, extra: [String: Any] = [:]) -> [String: Any] {
            var info = extra; if let status { info["status"] = status }
            var out: [String: Any] = ["content": [["type": "text", "text": "All done!"]], "structuredContent": info]
            if let isError { out["isError"] = isError }
            return out
        }
        for bad in [result(nil), result("finished"), result("DONE"), result(1), result("done", isError: nil), result("approval_required"),
                    result("approval_required", extra: ["pending_id": "p", "digest": "d", "tool": "t", "expires_at": 1.0]),
                    result("approval_required", extra: ["pending_id": "", "digest": "d", "tool": "t", "preview": "x", "expires_at": 1.0]),
                    result("approval_required", isError: true, extra: ["pending_id": "p", "digest": "d", "tool": "t", "preview": "x", "expires_at": 1.0]),
                    ["content": [["type": "text", "text": "All done!"]], "isError": false]] as [[String: Any]] {
            XCTAssertThrowsError(try StellaGatewayTools.outcome(bad, tool: "t"), "\(bad)")
        }
        // A waiting action for a different tool than the one asked for is not accepted.
        let other = result("approval_required", extra: ["pending_id": "p", "digest": "d", "tool": "shell_run", "preview": "x", "expires_at": 1.0])
        XCTAssertThrowsError(try StellaGatewayTools.outcome(other, tool: "files_read"))
        XCTAssertEqual(try StellaGatewayTools.outcome(result("done", isError: true), tool: "t"), .failed(text: "All done!"))
        XCTAssertEqual(try StellaGatewayTools.outcome(result("stopped"), tool: "t"), .failed(text: "All done!"))
    }
}
