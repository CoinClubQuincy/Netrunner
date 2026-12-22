import Foundation

// Stella's MCP coordination layer: many MCP endpoints (ARC, Claude, ChatGPT, other services)
// coordinated through one governed path. Built on the existing capability directory and MCP
// adapter; adds endpoint routing, ordered/parallel waves with context passing, per-call
// timeouts and cancellation, bounded retries for read-only calls only, owner approval for
// consequential calls, and reconciliation of every result into Stella's truth store.
//
// An MCP result is a receipt from that system, never proof of an external effect: results are
// recorded as claims attributed to the endpoint, so completion still needs independent evidence.

enum StellaMCPEffect: String, Codable, Sendable { case read, consequential }

/// One bounded operation on one endpoint.
struct StellaMCPCall: Sendable {
    let id: String
    let endpoint: String                     // StellaConnection.id, e.g. "arc", "claude", "chatgpt"
    let tool: String
    let effect: StellaMCPEffect
    let after: [String]                      // ids of calls whose results this one needs
    let timeout: TimeInterval
    /// Builds the JSON arguments from earlier results (id → output text): how context passes.
    let arguments: @Sendable ([String: String]) -> String
    /// Optional: what this call's output means for Stella's state (subject/attribute/value).
    let records: (@Sendable (String) -> StellaAcceptance?)?

    init(id: String, endpoint: String, tool: String, effect: StellaMCPEffect = .read, after: [String] = [],
         timeout: TimeInterval = 30, arguments: @escaping @Sendable ([String: String]) -> String = { _ in "{}" },
         records: (@Sendable (String) -> StellaAcceptance?)? = nil) {
        self.id = id; self.endpoint = endpoint; self.tool = tool; self.effect = effect; self.after = after
        self.timeout = timeout; self.arguments = arguments; self.records = records
    }
}

enum StellaMCPCallOutcome: Equatable, Sendable {
    case completed(output: String, attempts: Int)
    case refused(String)            // wrong endpoint, unknown tool, missing approval, dependency failed
    case unavailable(String)        // endpoint offline / transport failure (read calls retried first)
    case timedOut
    case cancelled
    case unknownEffect(String)      // a consequential call failed after dispatch: never auto-retried
}

struct StellaMCPCallResult: Sendable {
    let call: StellaMCPCall
    let outcome: StellaMCPCallOutcome
    let statement: StellaStatement
}

/// Connected endpoints, keyed by connection id; each is the existing MCP adapter.
struct StellaMCPEndpoints: Sendable {
    let adapters: [String: StellaMCPDirectoryAdapter]
    init(_ adapters: [StellaMCPDirectoryAdapter]) {
        self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.connection.id, $0) })
    }
}

final class StellaMCPCoordinator: @unchecked Sendable {
    let directory: StellaCapabilityDirectory
    let endpoints: StellaMCPEndpoints
    let store: StellaTruthStore
    let scope: StellaScope
    /// Owner approval for a consequential call (the app supplies a biometric prompt). Never a model.
    let approve: @Sendable (StellaMCPCall) async -> Bool
    let readRetries: Int

    init(directory: StellaCapabilityDirectory, endpoints: StellaMCPEndpoints, store: StellaTruthStore, scope: StellaScope,
         readRetries: Int = 1, approve: @escaping @Sendable (StellaMCPCall) async -> Bool) {
        self.directory = directory; self.endpoints = endpoints; self.store = store; self.scope = scope
        self.readRetries = readRetries; self.approve = approve
    }

    /// Discovers every endpoint's tools in parallel; records each endpoint's health.
    func discover(now: Date) async -> [StellaCapabilityRefresh] {
        var rows = await directory.refreshAll(Array(endpoints.adapters.values))
        // One retry for endpoints that failed discovery (read-only, safe to repeat).
        let failed = rows.filter { !$0.succeeded }.compactMap { endpoints.adapters[$0.connection.id] }
        if !failed.isEmpty {
            let again = await directory.refreshAll(failed)
            rows = rows.filter { $0.succeeded } + again
        }
        for r in rows {
            store.record(.observation, scope: scope, subject: "mcp.\(r.connection.id)", value: r.succeeded ? "connected" : "unavailable",
                         source: "stella.mcp", authority: .system, evidence: .live, observedAt: now, validFor: 900,
                         note: r.succeeded ? "\(r.count) tool(s)" : "discovery failed")
        }
        return rows.sorted { $0.connection.id < $1.connection.id }
    }

    /// Which endpoints offer a tool (by exact name). Used to refuse misrouted calls.
    func endpoints(offering tool: String) async -> [String] {
        let hits = await directory.search(project: scope.project, account: scope.account, query: tool, limit: 50)
        return Array(Set(hits.filter { $0.name == tool }.map(\.connection.id))).sorted()
    }

    /// Runs calls in dependency waves: independent calls in parallel, dependents after their
    /// inputs, with earlier outputs passed in. A failed dependency refuses its dependents.
    func run(_ calls: [StellaMCPCall], now: Date) async -> [StellaMCPCallResult] {
        var done: [String: StellaMCPCallResult] = [:]
        var outputs: [String: String] = [:]
        var pending = calls
        while !pending.isEmpty {
            if Task.isCancelled {
                for c in pending { done[c.id] = result(c, .cancelled) }
                break
            }
            let ready = pending.filter { c in c.after.allSatisfy { done[$0] != nil } }
            guard !ready.isEmpty else {   // cycle or unknown dependency
                for c in pending { done[c.id] = result(c, .refused("dependency \(c.after.joined(separator: ",")) never resolved")) }
                break
            }
            pending.removeAll { c in ready.contains { $0.id == c.id } }
            let inputs = outputs
            let wave = await withTaskGroup(of: StellaMCPCallResult.self) { group in
                for c in ready {
                    let blocked = c.after.first { id in
                        if case .completed = done[id]?.outcome { return false } else { return true }
                    }
                    group.addTask { [self] in
                        if let blocked { return result(c, .refused("needs \(blocked), which did not complete")) }
                        return await execute(c, inputs: inputs)
                    }
                }
                var rows: [StellaMCPCallResult] = []
                for await r in group { rows.append(r) }
                return rows
            }
            for r in wave {
                done[r.call.id] = r
                if case .completed(let out, _) = r.outcome { outputs[r.call.id] = out }
                reconcile(r, now: now)
            }
        }
        return calls.compactMap { done[$0.id] }
    }

    private func execute(_ c: StellaMCPCall, inputs: [String: String]) async -> StellaMCPCallResult {
        guard let adapter = endpoints.adapters[c.endpoint] else {
            return result(c, .refused("\(c.endpoint) is not connected"))
        }
        guard await directory.isFresh(adapter.connection) else {
            // Discovery has not succeeded: its tools are unknown, which is not the same as absent.
            return result(c, .unavailable("\(c.endpoint) has not been reached; its tools are unknown"))
        }
        let offering = await endpoints(offering: c.tool)
        guard offering.contains(c.endpoint) else {
            let other = offering.isEmpty ? "no connected system offers it" : "it is offered by \(offering.joined(separator: ", "))"
            return result(c, .refused("\(c.endpoint) does not offer \(c.tool); \(other)"))
        }
        if c.effect == .consequential {
            guard await approve(c) else { return result(c, .refused("needs your approval: \(c.tool) on \(c.endpoint)")) }
        }
        let task = StellaDelegatedTask(connection: adapter.connection, capability: c.tool,
                                       argumentsJSON: c.arguments(inputs), resources: [])
        let attempts = c.effect == .read ? 1 + readRetries : 1
        var last: StellaMCPCallOutcome = .unavailable("not attempted")
        for attempt in 1...attempts {
            if Task.isCancelled { return result(c, .cancelled) }
            last = await once(adapter, task, timeout: c.timeout, attempt: attempt)
            switch last {
            case .completed, .cancelled, .refused: return result(c, last)
            case .timedOut, .unavailable, .unknownEffect:
                if c.effect == .consequential {
                    // The call may have taken effect; never resubmit automatically.
                    return result(c, .unknownEffect("\(c.tool) on \(c.endpoint) failed after dispatch (\(last)); verify its effect before trying again"))
                }
            }
        }
        return result(c, last)
    }

    private func once(_ adapter: StellaMCPDirectoryAdapter, _ task: StellaDelegatedTask, timeout: TimeInterval,
                      attempt: Int) async -> StellaMCPCallOutcome {
        final class Buffer: @unchecked Sendable {
            private var text = ""; private let lock = NSLock()
            func append(_ s: String) { lock.lock(); text += s; lock.unlock() }
            func snapshot() -> String { lock.lock(); defer { lock.unlock() }; return text }
        }
        let buffer = Buffer()
        do {
            return try await withThrowingTaskGroup(of: StellaMCPCallOutcome.self) { group in
                group.addTask {
                    _ = try await adapter.execute(task, attemptID: UUID()) { event in buffer.append(event.text) }
                    return .completed(output: String(Self.text(of: buffer.snapshot()).prefix(16_384)), attempts: attempt)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return .timedOut
                }
                let first = try await group.next() ?? .timedOut
                group.cancelAll()
                return first
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .unavailable("\(error)")
        }
    }

    /// The human-readable part of an MCP tool result: its text content blocks, or the raw body.
    static func text(of body: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let content = object["content"] as? [[String: Any]] else { return body }
        let texts = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        return texts.isEmpty ? body : texts.joined(separator: "\n")
    }

    private func result(_ c: StellaMCPCall, _ o: StellaMCPCallOutcome) -> StellaMCPCallResult {
        let s: StellaStatement
        switch o {
        case .completed(let out, let n):
            s = .init(label: .agentResult, text: "[\(c.endpoint)] \(c.tool): \(out.prefix(400))\(n > 1 ? " (after \(n) attempts)" : "")")
        case .refused(let why): s = .init(label: .supervisorDecision, text: "[\(c.endpoint)] \(c.tool) not run: \(why)")
        case .unavailable(let why): s = .init(label: .unknown, text: "[\(c.endpoint)] unavailable for \(c.tool): \(why)")
        case .timedOut: s = .init(label: .unknown, text: "[\(c.endpoint)] \(c.tool) timed out after \(Int(c.timeout)) s")
        case .cancelled: s = .init(label: .unknown, text: "[\(c.endpoint)] \(c.tool) cancelled")
        case .unknownEffect(let why): s = .init(label: .unknown, text: "[\(c.endpoint)] \(why)")
        }
        return .init(call: c, outcome: o, statement: s)
    }

    /// Every result enters Stella's state attributed to its endpoint. Outputs that state a value
    /// are claims (agent authority): they never outrank a verifier or the owner, and two endpoints
    /// that disagree show up as a conflict.
    private func reconcile(_ r: StellaMCPCallResult, now: Date) {
        let c = r.call
        switch r.outcome {
        case .completed(let out, _):
            let receipt = store.record(.receipt, scope: scope, subject: "mcp.\(c.endpoint).\(c.tool)", attribute: "receipt",
                                       value: String(out.prefix(500)), source: "mcp.\(c.endpoint)", authority: .agent,
                                       evidence: .reported, observedAt: now, note: "call \(c.id)")
            if let a = c.records?(out) {
                store.record(.claim, scope: scope, subject: a.subject, attribute: a.attribute, value: a.expected,
                             source: "mcp.\(c.endpoint)", authority: .agent, evidence: .reported, observedAt: now,
                             causedBy: [receipt.id], note: "from \(c.tool)")
            }
        case .unavailable, .timedOut:
            store.record(.observation, scope: scope, subject: "mcp.\(c.endpoint)", value: "unavailable", source: "stella.mcp",
                         authority: .system, evidence: .live, observedAt: now, validFor: 900, note: "\(c.tool): \(r.outcome)")
        case .unknownEffect(let why):
            store.record(.observation, scope: scope, subject: "mcp.\(c.endpoint).\(c.tool)", value: "unknown effect", source: "stella.mcp",
                         authority: .system, evidence: .live, observedAt: now, note: why)
        case .refused, .cancelled:
            break
        }
    }
}
