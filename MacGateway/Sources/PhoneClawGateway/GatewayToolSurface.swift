import Foundation
import NetRunnerIsolation

// The Gateway's MCP tool surface (tools/list, tools/call) on the sealed, paired channel.
//
// A call is planned first: the tool validates its arguments against the registered folders and the
// protected paths and states exactly what it would do. The owner's rules (GatewayToolPolicy) then
// decide whether it runs now or waits for a fingerprint. A waiting action is held with the digest of
// everything it depends on; approval arrives on a separate sealed route, must repeat that digest,
// works once, and the action is planned again at that moment so a change since the preview is
// caught. Everything that leaves is secret-scanned, and every step is written to the audit trail.
//
// The surface ships off. Only this Mac's own interface turns it on.

struct GatewayToolOutput: Sendable {
    enum Keep: Sendable { case tail(Int), head(Int) }
    var text: String
    var isError: Bool = false
    var exitCode: Int32? = nil
    var timedOut: Bool = false
    var receipt: String? = nil
    var rawOutput: Data? = nil
    var keep: Keep = .tail(12_000)
}

struct GatewayToolRunContext: Sendable {
    let deviceID: String
    let deviceName: String
    let sessionID: String
    /// Call with the process group id of anything started, so the owner can stop it.
    let onProcessStart: @Sendable (pid_t) -> Void
}

struct GatewayToolPlan: Sendable {
    let toolClass: GatewayToolClass
    /// What the owner reads before approving. Written by the Gateway from validated values only.
    let preview: String
    /// What a session-long approval covers (build: folder + exact command).
    let shape: [String]
    /// Everything the action depends on. An approval is bound to the hash of this.
    let binding: [String]
    let run: @Sendable (GatewayToolRunContext) async -> GatewayToolOutput
}

struct GatewayToolRefusal: Error, Equatable, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

protocol GatewayTool: Sendable {
    var name: String { get }
    var summary: String { get }
    /// The class shown in the tool list. A call may plan into a stricter class, never a looser one.
    var toolClass: GatewayToolClass { get }
    var inputSchema: [String: Any] { get }
    /// Validates and resolves a call. No side effects.
    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan
}

protocol GatewayCommandRunning: Sendable {
    /// A build or test command: no shell, toolchain executables only, the build worker's boundary.
    func runBuild(workspace: String, command: String, receiptsDir: String, developerDir: String?,
                  onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data)
    func run(_ request: IsolatedCommandRequest,
             onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data)
}

/// Runs commands through the isolation library, off the cooperative thread pool (a run blocks).
struct IsolatedCommandRunner: GatewayCommandRunning {
    func runBuild(workspace: String, command: String, receiptsDir: String, developerDir: String?,
                  onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let worker = BuildWorker(config: BuildWorkerConfig(workspace: workspace, granted: [command],
                                                                   receiptsDir: receiptsDir, developerDir: developerDir))
                let (receipt, output) = worker.run(command, onStart: onStart)
                c.resume(returning: (receipt, Data(output.utf8)))
            }
        }
    }

    func run(_ request: IsolatedCommandRequest,
             onStart: @escaping @Sendable (pid_t) -> Void) async -> (receipt: BuildReceipt, output: Data) {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: IsolatedCommand.run(request, onStart: onStart))
            }
        }
    }
}

struct GatewayToolEnvironment: Sendable {
    let registry: GatewayWorkspaceRegistry
    let home: String
    let stateDir: String
    let developerDir: String?
    let commands: GatewayCommandRunning
    let clock: @Sendable () -> Date

    var receiptsDir: String { stateDir + "/tool-receipts" }
    var scratchDir: String { stateDir + "/tool-scratch" }
}

final class GatewayToolSurface: @unchecked Sendable {
    struct Limits: Sendable {
        /// A session ends after this long without a call, or this long in total; its approvals end with it.
        var sessionIdle: TimeInterval = 30 * 60
        var sessionMaxAge: TimeInterval = 4 * 3600
        /// How long an action waits for the owner before it lapses.
        var approvalTTL: TimeInterval = 120
    }

    private struct Running {
        let id: String
        let tool: String
        let deviceID: String
        let startedAt: Date
        var pid: pid_t?
        var stopRequested = false
    }

    static let protocolVersion = "2025-06-18"

    let power: GatewayAgentSwitch
    let environment: GatewayToolEnvironment
    let audit: GatewayToolAudit
    let limits: Limits
    private let tools: [String: GatewayTool]
    private let order: [String]
    private let pending = GatewayPendingActions()
    private let lock = NSLock()
    private var sessions: [String: GatewayToolSession] = [:]
    private var running: Running?
    /// Told when access is taken away: a device id for the phone's stop, nil for the Mac's "Stop all"
    /// and for the off switch. Lets what lives outside the surface (a screen control session) end too.
    private let onStop: (@Sendable (String?) -> Void)?

    init(power: GatewayAgentSwitch, environment: GatewayToolEnvironment, audit: GatewayToolAudit,
         tools: [GatewayTool], limits: Limits = Limits(), onStop: (@Sendable (String?) -> Void)? = nil) {
        self.onStop = onStop
        self.power = power
        self.environment = environment
        self.audit = audit
        self.limits = limits
        self.order = tools.map(\.name)
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var now: Date { environment.clock() }

    // MARK: Sessions

    private func record(_ event: GatewayAuditRecord.Event, device: SealedDeviceRecord, session: String?,
                        tool: String? = nil, toolClass: GatewayToolClass? = nil, digest: String? = nil,
                        pending: String? = nil, detail: String? = nil, output: GatewayToolOutput? = nil,
                        redactions: Int? = nil, seconds: Double? = nil) {
        audit.append(GatewayAuditRecord(
            time: now, event: event, device: device.deviceID, deviceName: device.name, session: session,
            tool: tool, toolClass: toolClass?.rawValue, digest: digest, pending: pending,
            detail: detail.map { String(GatewayOutputRedactor.redact($0).text.prefix(600)) },
            exitCode: output?.exitCode, timedOut: output.map(\.timedOut),
            outputSHA256: output.map { GatewayActionDigest.sha256($0.rawOutput ?? Data($0.text.utf8)) },
            redactions: redactions, seconds: seconds, receipt: output?.receipt))
    }

    /// Starts a fresh session for the device. Approvals and waiting actions of an earlier one end.
    @discardableResult
    private func startSession(_ device: SealedDeviceRecord) -> GatewayToolSession {
        let t = now
        let session = GatewayToolSession(id: "session-" + UUID().uuidString.lowercased(), deviceID: device.deviceID,
                                         startedAt: t, lastUsedAt: t)
        lock.lock()
        let old = sessions[device.deviceID]
        sessions[device.deviceID] = session
        lock.unlock()
        pending.removeAll(deviceID: device.deviceID)
        if let old { record(.sessionEnded, device: device, session: old.id, detail: "replaced by a new session") }
        record(.sessionStarted, device: device, session: session.id)
        return session
    }

    /// The device's live session, or nil when there is none or it has lapsed.
    private func currentSession(_ device: SealedDeviceRecord, touch: Bool) -> GatewayToolSession? {
        let t = now
        lock.lock(); defer { lock.unlock() }
        guard var session = sessions[device.deviceID] else { return nil }
        guard session.isLive(now: t, idle: limits.sessionIdle, maxAge: limits.sessionMaxAge) else {
            sessions[device.deviceID] = nil
            return nil
        }
        if touch { session.lastUsedAt = t; sessions[device.deviceID] = session }
        return session
    }

    private func liveSession(_ device: SealedDeviceRecord) -> GatewayToolSession {
        if let s = currentSession(device, touch: true) { return s }
        return startSession(device)
    }

    // MARK: MCP (JSON-RPC 2.0)

    /// Handles one JSON-RPC message. Returns nil for a notification (no reply is sent).
    func handle(_ body: Data?, device: SealedDeviceRecord) async -> [String: Any]? {
        guard let body, let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return Self.rpcError(id: nil, code: -32700, message: "Parse error")
        }
        guard let method = message["method"] as? String else {
            return Self.rpcError(id: message["id"], code: -32600, message: "Invalid request")
        }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let session = startSession(device)
            let on = power.isOn
            return Self.rpcResult(id: id, [
                "protocolVersion": (params["protocolVersion"] as? String) ?? Self.protocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "netrunner-gateway", "version": "1"],
                "instructions": on
                    ? "Tools on this Mac. Reading and looking run at once. Building, editing files, terminal commands, agent sessions and screen control wait for the owner's fingerprint on the phone: such a call returns status approval_required and changes nothing until the owner approves it. Only registered folders can be used. Output is scanned and secrets are removed before it is returned."
                    : "The Gateway's agent tools are turned off on this Mac.",
                "_meta": ["netrunner/session": session.id, "netrunner/enabled": on],
            ])
        case "notifications/initialized", "notifications/cancelled":
            return nil
        case "ping":
            return Self.rpcResult(id: id, [:])
        case "tools/list":
            return Self.rpcResult(id: id, ["tools": power.isOn ? order.compactMap { tools[$0] }.map(Self.describe) : []])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return Self.rpcError(id: id, code: -32602, message: "Missing tool name")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard power.isOn else {
                // Off means off for what was already granted, too.
                onStop?(nil)
                record(.switchedOff, device: device, session: nil, tool: name)
                return Self.rpcResult(id: id, Self.toolResult("The Gateway's agent tools are turned off on this Mac. Nothing ran.",
                                                              isError: true, structured: ["status": "off"]))
            }
            guard let tool = tools[name] else {
                return Self.rpcError(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            return Self.rpcResult(id: id, await call(tool, arguments: arguments, device: device))
        default:
            return id == nil ? nil : Self.rpcError(id: id, code: -32601, message: "Method not found")
        }
    }

    private static func describe(_ tool: GatewayTool) -> [String: Any] {
        let readOnly = tool.toolClass.rule == .none
        return [
            "name": tool.name,
            "description": tool.summary,
            "inputSchema": tool.inputSchema,
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": !readOnly, "openWorldHint": tool.toolClass == .externalEffect],
            "_meta": ["netrunner/class": tool.toolClass.rawValue, "netrunner/approval": tool.toolClass.rule.rawValue],
        ]
    }

    private static func canonical(_ arguments: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    private static func digests(tool: String, plan: GatewayToolPlan) -> (shape: String, action: String) {
        (GatewayActionDigest.make(["shape", tool, plan.toolClass.rawValue] + plan.shape),
         GatewayActionDigest.make(["action", tool, plan.toolClass.rawValue] + plan.binding))
    }

    private func call(_ tool: GatewayTool, arguments: [String: Any], device: SealedDeviceRecord) async -> [String: Any] {
        let session = liveSession(device)
        let plan: GatewayToolPlan
        do { plan = try tool.plan(arguments, environment: environment) } catch {
            let message = "\(error)"
            record(.refused, device: device, session: session.id, tool: tool.name, toolClass: tool.toolClass, detail: message)
            return Self.toolResult(message, isError: true, structured: ["status": "refused"])
        }
        let (shape, digest) = Self.digests(tool: tool.name, plan: plan)
        switch GatewayToolPolicy.decide(plan.toolClass, shape: shape, session: session) {
        case .run:
            return await execute(plan, tool: tool.name, digest: digest, pendingID: nil, device: device, session: session)
        case .needsApproval:
            let t = now
            let action = GatewayPendingAction(
                id: "ask-" + UUID().uuidString.lowercased(), deviceID: device.deviceID, sessionID: session.id,
                tool: tool.name, toolClass: plan.toolClass, arguments: Self.canonical(arguments),
                preview: plan.preview, digest: digest, shape: shape, createdAt: t,
                expiresAt: t.addingTimeInterval(limits.approvalTTL))
            pending.add(action, now: t)
            record(.approvalRequired, device: device, session: session.id, tool: tool.name, toolClass: plan.toolClass,
                   digest: digest, pending: action.id)
            return Self.toolResult(
                "APPROVAL REQUIRED. Nothing has run. The owner must approve this on the phone:\n\n\(plan.toolClass.title)\n\(plan.preview)",
                isError: false, structured: Self.describe(action))
        }
    }

    private static func describe(_ action: GatewayPendingAction) -> [String: Any] {
        ["status": "approval_required", "pending_id": action.id, "tool": action.tool,
         "class": action.toolClass.rawValue, "title": action.toolClass.title, "rule": action.toolClass.rule.rawValue,
         "preview": action.preview, "digest": action.digest,
         "expires_at": action.expiresAt.timeIntervalSince1970]
    }

    // MARK: Approval (its own sealed route; never an MCP tool)

    /// The owner approved one waiting action on the phone. Returns an HTTP-style status and a body.
    func approve(_ body: Data?, device: SealedDeviceRecord) async -> (status: Int, body: [String: Any]) {
        guard let body, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let pendingID = obj["pending_id"] as? String, let digest = obj["digest"] as? String else {
            return (400, ["error": "malformed", "detail": "pending_id and digest are required"])
        }
        func refuse(_ e: GatewayApprovalError, _ status: Int, tool: String? = nil) -> (Int, [String: Any]) {
            record(.refused, device: device, session: currentSession(device, touch: false)?.id, tool: tool,
                   pending: pendingID, detail: "approval refused: \(e.code)")
            return (status, ["error": e.code, "detail": e.description])
        }
        guard power.isOn else {
            pending.remove(id: pendingID, deviceID: device.deviceID)
            record(.switchedOff, device: device, session: nil, pending: pendingID)
            return (409, ["error": "off", "detail": "The Gateway's agent tools are turned off on this Mac. Nothing ran."])
        }
        // Stated by the phone only after the owner's fingerprint or face. Without it the action
        // stays waiting; nothing is consumed and nothing runs.
        guard (obj["biometric"] as? Bool) == true else { return refuse(.biometricRequired, 403) }
        let session = currentSession(device, touch: true)
        let action: GatewayPendingAction
        do {
            action = try pending.take(id: pendingID, deviceID: device.deviceID, sessionID: session?.id, digest: digest, now: now)
        } catch let e as GatewayApprovalError {
            if e == .expired { record(.expired, device: device, session: session?.id, pending: pendingID) }
            return refuse(e, e == .unknown ? 404 : (e == .expired ? 410 : 403))
        } catch { return refuse(.unknown, 404) }
        guard let session, let tool = tools[action.tool],
              let arguments = try? JSONSerialization.jsonObject(with: action.arguments) as? [String: Any] else {
            return refuse(.unknown, 404, tool: action.tool)
        }
        // Plan again now. If a file, a folder or a setting changed since the owner saw the preview,
        // the digest differs and the approval does not carry over.
        let plan: GatewayToolPlan
        do { plan = try tool.plan(arguments, environment: environment) } catch {
            let message = "\(error)"
            record(.refused, device: device, session: session.id, tool: tool.name, toolClass: action.toolClass,
                   digest: action.digest, pending: action.id, detail: message)
            return (409, ["error": "refused", "detail": message])
        }
        let (shape, replanned) = Self.digests(tool: tool.name, plan: plan)
        guard replanned == action.digest, plan.toolClass == action.toolClass else {
            return refuse(.changedSincePreview, 409, tool: tool.name)
        }
        record(.approved, device: device, session: session.id, tool: tool.name, toolClass: plan.toolClass,
               digest: action.digest, pending: action.id)
        if plan.toolClass.rule == .sameShapeOncePerSession { remember(shape: shape, deviceID: device.deviceID, sessionID: session.id) }
        let result = await execute(plan, tool: tool.name, digest: action.digest, pendingID: action.id, device: device, session: session)
        return (200, result)
    }

    func decline(_ body: Data?, device: SealedDeviceRecord) -> (status: Int, body: [String: Any]) {
        guard let body, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let pendingID = obj["pending_id"] as? String else {
            return (400, ["error": "malformed", "detail": "pending_id is required"])
        }
        guard let action = pending.remove(id: pendingID, deviceID: device.deviceID) else {
            return (404, ["error": GatewayApprovalError.unknown.code, "detail": GatewayApprovalError.unknown.description])
        }
        record(.declined, device: device, session: action.sessionID, tool: action.tool, toolClass: action.toolClass,
               digest: action.digest, pending: action.id)
        return (200, ["ok": true, "status": "declined"])
    }

    // MARK: Running

    private func execute(_ plan: GatewayToolPlan, tool: String, digest: String, pendingID: String?,
                         device: SealedDeviceRecord, session: GatewayToolSession) async -> [String: Any] {
        let runID = "action-" + UUID().uuidString.lowercased()
        let started = now
        if plan.toolClass.isHeavy, let busy = beginHeavy(Running(id: runID, tool: tool, deviceID: device.deviceID, startedAt: started, pid: nil)) {
            let message = "Another action is still running on this Mac (\(busy)). Stop it or wait for it to finish; nothing ran."
            record(.refused, device: device, session: session.id, tool: tool, toolClass: plan.toolClass, digest: digest,
                   pending: pendingID, detail: message)
            return Self.toolResult(message, isError: true, structured: ["status": "busy"])
        }
        let context = GatewayToolRunContext(deviceID: device.deviceID, deviceName: device.name, sessionID: session.id,
                                            onProcessStart: { [weak self] pid in self?.noteProcess(pid, run: runID) })
        let output = await plan.run(context)
        let stopped = plan.toolClass.isHeavy ? endHeavy(runID) : false
        let kept: String
        switch output.keep {
        case .tail(let n): kept = output.text.count > n ? "[earlier output not shown]\n" + String(output.text.suffix(n)) : output.text
        case .head(let n): kept = output.text.count > n ? String(output.text.prefix(n)) + "\n[more not shown]" : output.text
        }
        let (text, redactions) = GatewayOutputRedactor.redact(kept)
        record(stopped ? .stopped : .ran, device: device, session: session.id, tool: tool, toolClass: plan.toolClass,
               digest: digest, pending: pendingID, output: output, redactions: redactions,
               seconds: now.timeIntervalSince(started))
        var structured: [String: Any] = ["status": stopped ? "stopped" : "done", "class": plan.toolClass.rawValue,
                                         "redactions": redactions]
        if let code = output.exitCode { structured["exit_code"] = Int(code) }
        if output.timedOut { structured["timed_out"] = true }
        if let receipt = output.receipt { structured["receipt"] = receipt }
        return Self.toolResult(text, isError: output.isError || stopped, structured: structured)
    }

    private func remember(shape: String, deviceID: String, sessionID: String) {
        lock.lock(); defer { lock.unlock() }
        if sessions[deviceID]?.id == sessionID { sessions[deviceID]?.approvedShapes.insert(shape) }
    }

    /// Claims the single heavy slot. Returns the tool already holding it, or nil when claimed.
    private func beginHeavy(_ run: Running) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let busy = running { return busy.tool }
        running = run
        return nil
    }

    /// Releases the heavy slot. True when the owner asked for this run to stop.
    private func endHeavy(_ runID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard running?.id == runID else { return false }
        let stopped = running?.stopRequested ?? false
        running = nil
        return stopped
    }

    private func noteProcess(_ pid: pid_t, run: String) {
        lock.lock()
        var late = false
        if running?.id == run {
            running?.pid = pid
            late = running?.stopRequested ?? false
        }
        lock.unlock()
        // Stop was asked before the process existed: end it now.
        if late { IsolatedCommand.signal(group: pid, force: false) }
    }

    /// Ends whatever is running. `deviceID` nil stops it whoever started it (the Mac's own control).
    @discardableResult
    private func stopRunning(deviceID: String?) -> String? {
        lock.lock()
        guard var r = running, deviceID == nil || r.deviceID == deviceID else { lock.unlock(); return nil }
        r.stopRequested = true
        running = r
        let pid = r.pid, id = r.id, tool = r.tool
        lock.unlock()
        if let pid {
            IsolatedCommand.signal(group: pid, force: false)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                // Still the same un-reaped run, so the group id is still ours to signal.
                self.lock.lock()
                let alive = self.running?.id == id ? self.running?.pid : nil
                self.lock.unlock()
                if let alive { IsolatedCommand.signal(group: alive, force: true) }
            }
        }
        return tool
    }

    /// The phone's stop: ends this device's running action, its waiting actions and its session.
    func stop(device: SealedDeviceRecord) -> [String: Any] {
        let stopped = stopRunning(deviceID: device.deviceID)
        onStop?(device.deviceID)
        pending.removeAll(deviceID: device.deviceID)
        lock.lock()
        let old = sessions.removeValue(forKey: device.deviceID)
        lock.unlock()
        if let old { record(.sessionEnded, device: device, session: old.id, detail: stopped.map { "stopped by the owner while \($0) was running" } ?? "stopped by the owner") }
        return ["ok": true, "stopped": stopped.map { $0 as Any } ?? NSNull(), "session_ended": old != nil]
    }

    /// The Mac's "Stop all": every running action, every waiting action, every session.
    func stopEverything() {
        stopRunning(deviceID: nil)
        onStop?(nil)
        pending.removeAll()
        lock.lock(); sessions.removeAll(); lock.unlock()
    }

    func status(device: SealedDeviceRecord) -> [String: Any] {
        let t = now
        let session = currentSession(device, touch: false)
        lock.lock()
        let r = running
        lock.unlock()
        var out: [String: Any] = [
            "enabled": power.isOn,
            "folders": environment.registry.all().map(\.path),
            "waiting": pending.waiting(deviceID: device.deviceID, now: t).map(Self.describe),
        ]
        if let session {
            out["session"] = ["id": session.id, "started_at": session.startedAt.timeIntervalSince1970,
                              "approved_this_session": session.approvedShapes.count]
        }
        if let r, r.deviceID == device.deviceID {
            out["running"] = ["tool": r.tool, "started_at": r.startedAt.timeIntervalSince1970]
        } else if r != nil {
            out["running"] = ["tool": "busy", "started_at": NSNull()]
        }
        return out
    }

    // MARK: Wire helpers

    static func toolResult(_ text: String, isError: Bool, structured: [String: Any]) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError, "structuredContent": structured]
    }

    static func rpcResult(id: Any?, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
    }

    static func rpcError(id: Any?, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }
}
