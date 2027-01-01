import Foundation
import SwiftUI
import Combine

// Real remote agent sessions for Multi-Terminal (roadmap M5.02-M5.04, M6).
// Stella stays the only interface the owner talks to; she dispatches into a
// persistent agent session on the paired Mac and the session's actual transcript shows in a
// column. Which agent runs a turn is chosen by the mode it needs, from the governed agents the
// gateway lists (NetRunnerAgentRoster); no agent is required by name.
// ARC sessions remain held (owner authorization); nothing here contacts ARC.

struct NetRunnerAgentTurn: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case owner, agent, system }
    var role: Role
    var text: String
    var at: Date
    /// Gateway mode requested for an owner turn ("plan", "build", "evaluate"); nil in older saves.
    var mode: String? = nil
}

struct NetRunnerAgentSession: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var provider: String          // gateway model of the agent that last ran it, e.g. "claude/claude-code"
    var macID: String
    var macName: String
    var title: String
    var workdir: String?
    var turns: [NetRunnerAgentTurn]
    var createdAt: Date
    /// Cyberdeck plan this session works for (nil for sessions started from Stella directly).
    /// Lets Multi-Terminal group a run's executor and evaluator under their project.
    var projectID: UUID? = nil
    /// Which side of a Cyberdeck run this session is. Saved explicitly from now on; older
    /// sessions fall back to the " · evaluator" title suffix (titles are cut at 60 characters,
    /// so the suffix alone is not reliable for long plan names).
    enum RunRole: String, Codable, Sendable { case executor, evaluator }
    var role: RunRole? = nil

    var runRole: RunRole? {
        if let role { return role }
        guard projectID != nil else { return nil }
        return title.hasSuffix(" · evaluator") ? .evaluator : .executor
    }
    /// Plain label for Multi-Terminal: "Build" for the executor, "Evaluation" for the evaluator.
    var roleLabel: String? {
        switch runRole {
        case .executor: return "Build"
        case .evaluator: return "Evaluation"
        case nil: return nil
        }
    }
    /// The plan name without the evaluator suffix (fallback when the plan itself is not loaded).
    var planTitleFallback: String {
        title.hasSuffix(" · evaluator") ? String(title.dropLast(" · evaluator".count)) : title
    }
}

enum NetRunnerSSE {
    /// One "data: {...}" line -> delta text; nil for keep-alives, [DONE] and non-data lines.
    static func delta(_ line: String) -> String? {
        guard line.hasPrefix("data: ") else { return nil }
        let payload = line.dropFirst(6)
        guard payload != "[DONE]", let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first,
              let delta = choice["delta"] as? [String: Any], let text = delta["content"] as? String else { return nil }
        return text
    }
}

@MainActor
final class NetRunnerAgentSessionStore: ObservableObject {
    static let shared = NetRunnerAgentSessionStore()
    @Published private(set) var sessions: [NetRunnerAgentSession] = []
    @Published private(set) var running: Set<UUID> = []
    /// Each session's work in flight (its dispatch task and the live stream of its request,
    /// whoever started it: Stella or a Cyberdeck run), so Stop on one pane cancels exactly that
    /// session and nothing else (NRSessionWork, unit tested).
    private let work = NRSessionWork<UUID>()

    private static func url() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerAgentSessions", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return dir.appendingPathComponent("sessions.json")
    }
    init() { load() }
    func load() {
        guard let url = try? Self.url(), let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([NetRunnerAgentSession].self, from: data) else { return }
        sessions = list
    }
    private func save() {
        guard let url = try? Self.url(), let data = try? JSONEncoder().encode(sessions) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func pairedMac(id: String? = nil) -> (binding: MacBinding, base: URL, token: String)? {
        for b in BindingStore().all() {
            if let id, b.macID != id { continue }
            let token = b.secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let ep = b.endpoint, let root = URL(string: ep), !token.isEmpty, token != "(pending-handshake)" else { continue }
            return (b, root.appendingPathComponent("v1"), token)
        }
        return nil
    }

    func create(title: String, workdir: String?, projectID: UUID? = nil,
                role: NetRunnerAgentSession.RunRole? = nil) throws -> NetRunnerAgentSession {
        guard let mac = Self.pairedMac() else { throw StellaDeviceError.unavailable }
        let s = NetRunnerAgentSession(id: UUID(), provider: "claude-code", macID: mac.binding.macID, macName: mac.binding.name,
                                      title: String(title.prefix(60)), workdir: workdir, turns: [], createdAt: Date(),
                                      projectID: projectID, role: role)
        if sessions.count >= Self.maxSessions {
            // Full: let the oldest idle session go (newest first, so the last idle one is the oldest). A session
            // that is streaming is never dropped; if every one is busy the store stays full.
            guard let oldest = Self.evictionIndex(sessions, running: running) else { throw StellaContinuityError.capacity }
            sessions.remove(at: oldest)
        }
        sessions.insert(s, at: 0)
        save()
        return s
    }

    static let maxSessions = 12

    /// Index of the session to drop when the store is full: the oldest one not currently streaming.
    static func evictionIndex(_ sessions: [NetRunnerAgentSession], running: Set<UUID>) -> Int? {
        sessions.lastIndex { !running.contains($0.id) }
    }

    /// Attach an older session (saved before projectID existed) to its Cyberdeck plan.
    func tag(_ id: UUID, projectID: UUID, role: NetRunnerAgentSession.RunRole? = nil) {
        guard let i = sessions.firstIndex(where: { $0.id == id }),
              sessions[i].projectID != projectID || (role != nil && sessions[i].role != role) else { return }
        sessions[i].projectID = projectID
        if let role { sessions[i].role = role }
        save()
    }

    func find(_ ref: String) -> NetRunnerAgentSession? {
        sessions.first { $0.id.uuidString.lowercased() == ref.lowercased() } ??
            sessions.first { $0.title.lowercased() == ref.lowercased() }
    }

    private func append(_ id: UUID, _ turn: NetRunnerAgentTurn) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].turns.append(turn)
        if sessions[i].turns.count > 400 { sessions[i].turns.removeFirst(sessions[i].turns.count - 400) }
    }
    private func extendLast(_ id: UUID, _ text: String) {
        guard let i = sessions.firstIndex(where: { $0.id == id }), !sessions[i].turns.isEmpty else { return }
        sessions[i].turns[sessions[i].turns.count - 1].text += text
    }

    /// Sends and streams into the transcript. Returns the agent's full reply.
    func send(_ sessionID: UUID, prompt: String, mode: String = "plan", workdir: String? = nil,
              operations: [String] = []) async throws -> String {
        let ticket = try StellaAppLock.sessionTicket()
        guard !NetRunnerNetworkPolicy.isolated else { throw StellaDeviceError.unavailable }
        guard let session = sessions.first(where: { $0.id == sessionID }) else { throw StellaDeviceError.invalid }
        guard !running.contains(sessionID), running.count < 4 else { throw StellaDeviceError.busy }
        guard let mac = Self.pairedMac(id: session.macID) else { throw StellaDeviceError.unavailable }
        // The paired address may be stale after a network change; find the Mac again first.
        let base = await LANConnectionManager().liveRoot(for: mac.binding)?.appendingPathComponent("v1") ?? mac.base
        // Pillar 5: prefer the HPKE-sealed channel when this Mac is sealed-paired. Fail-closed —
        // expired sealed credentials refuse rather than downgrade to the Bearer-token path.
        let sessionMacID = session.macID
        let sealedCreds = GatewayCredentialVault.load(macID: sessionMacID)
        let sealedRoot = (base.lastPathComponent == "v1") ? base.deletingLastPathComponent() : base
        if let sc = sealedCreds {
            let decision = NetRunnerRemoteTransport.decide(sealedChannelReady: !sc.expired, credentialsExpired: sc.expired)
            guard case .useSealed = decision else { throw StellaDeviceError.unavailable }
        }
        try StellaAppLock.validateTicket(ticket)
        guard !NetRunnerNetworkPolicy.isolated, Self.pairedMac(id: session.macID)?.token == mac.token else { throw StellaDeviceError.unavailable }
        guard !running.contains(sessionID), running.count < 4 else { throw StellaDeviceError.busy }
        var req = URLRequest(url: base.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 900
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + mac.token, forHTTPHeaderField: "Authorization")
        // Choose the agent by the mode this turn needs. None that can be held to it: nothing is sent.
        let offers: [NetRunnerAgentOffer]?
        if let sc = sealedCreds { offers = await Self.agentOffersSealed(root: sealedRoot, creds: sc) }
        else { offers = await Self.agentOffers(base: base, token: mac.token) }
        // Discovery suspended this task. Revalidate the exact session and authority
        // before recording the turn or handing any user content to the gateway.
        try Task.checkCancellation()
        try StellaAppLock.validateTicket(ticket)
        guard !NetRunnerNetworkPolicy.isolated,
              Self.pairedMac(id: session.macID)?.token == mac.token,
              sessions.contains(where: { $0.id == sessionID && $0.macID == session.macID }) else {
            throw StellaDeviceError.unavailable
        }
        guard !running.contains(sessionID), running.count < 4 else { throw StellaDeviceError.busy }
        guard let model = NetRunnerAgentRoster.choose(mode: mode, offers: offers, current: session.provider).model else {
            append(sessionID, .init(role: .owner, text: prompt, at: Date(), mode: mode))
            append(sessionID, .init(role: .system, text: NetRunnerAgentRoster.refusal(mode: mode, mac: mac.binding.name), at: Date()))
            save()
            throw StellaDeviceError.unavailable
        }
        try StellaAppLock.validateTicket(ticket)
        guard !running.contains(sessionID), running.count < 4 else { throw StellaDeviceError.busy }
        if let i = sessions.firstIndex(where: { $0.id == sessionID }), sessions[i].provider != model { sessions[i].provider = model }
        var body: [String: Any] = ["model": model, "stream": true,
                                   "messages": [["role": "user", "content": prompt]],
                                   "netrunner_session": session.id.uuidString]
        if let w = workdir ?? session.workdir { body["netrunner_workdir"] = w }
        // The Mac gateway enforces mode, workspace and commands itself; this only requests them.
        body["netrunner_mode"] = mode
        if !operations.isEmpty { body["netrunner_operations"] = operations }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let request = req

        append(sessionID, .init(role: .owner, text: prompt, at: Date(), mode: mode))
        append(sessionID, .init(role: .agent, text: "", at: Date()))
        running.insert(sessionID)
        defer { running.remove(sessionID); save() }
        // Persist the requested turn before dispatch; do not claim remote completion.
        try JSONEncoder().encode(sessions).write(to: Self.url(), options: [.atomic, .completeFileProtection])
        // The stream runs in its own task so `stop(_:)` can cancel this session alone, even when
        // the caller is a Cyberdeck run rather than `dispatch`.
        let stream = Task<String, Error> { [weak self] in
            var reply = ""
            var pending = ""
            var completion = StellaStreamCompletion()
            var lastUpdate = ContinuousClock.now
            var lastCheckpoint = ContinuousClock.now
            defer { if !pending.isEmpty { self?.extendLast(sessionID, pending) } }
            // Shared SSE parsing for both transports. Returns true when the stream is complete.
            @MainActor func process(_ line: String) throws -> Bool {
                try Task.checkCancellation()
                try StellaAppLock.validateTicket(ticket)
                guard !NetRunnerNetworkPolicy.isolated else { throw StellaDeviceError.cancelled }
                if sealedCreds != nil {
                    guard GatewayCredentialVault.load(macID: sessionMacID) != nil else { throw StellaDeviceError.unavailable }
                }
                if completion.accept(line) { return true }
                if let d = NetRunnerSSE.delta(line) {
                    guard reply.utf8.count + d.utf8.count <= 512 * 1024 else { throw StellaContinuityError.capacity }
                    reply += d; pending += d
                    let now = ContinuousClock.now
                    if lastUpdate.duration(to: now) >= .milliseconds(50) || pending.utf8.count >= 8192 {
                        self?.extendLast(sessionID, pending); pending = ""; lastUpdate = now
                        if lastCheckpoint.duration(to: now) >= .seconds(2) { self?.save(); lastCheckpoint = now }
                    }
                }
                return false
            }
            if let sc = sealedCreds {
                // Pillar 5: stream over the HPKE-sealed channel. Fail-closed — no token downgrade.
                do {
                    outer: for try await frame in GatewayClient(root: sealedRoot, credentials: sc)
                        .stream("POST", "/v1/chat/completions", body: request.httpBody ?? Data(), timeout: 900) {
                        let text = String(decoding: frame, as: UTF8.self)
                        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                            if try process(String(raw)) { break outer }
                        }
                    }
                } catch let e as GatewayClientError {
                    if case .rejected(let code, _) = e, code == 401 || code == 403 || code == 426 {
                        self?.extendLast(sessionID, "[The Mac no longer accepts this phone. Pair again in Settings › Intelligence & Models › Connect to a Mac.]")
                    } else {
                        self?.extendLast(sessionID, "[Mac gateway error: \(e.localizedDescription)]")
                    }
                    throw StellaDeviceError.unavailable
                }
            } else {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    if code == 401 || code == 403 {
                        self?.extendLast(sessionID, "[The Mac no longer accepts this phone. Pair again in Settings › Intelligence & Models › Connect to a Mac.]")
                        throw StellaDeviceError.unavailable
                    }
                    self?.extendLast(sessionID, "[Mac gateway returned HTTP \(code)]")
                    throw StellaDeviceError.unavailable
                }
                for try await line in bytes.lines {
                    if try process(line) { break }
                }
            }
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            try completion.requireComplete()
            return reply
        }
        let streamToken = work.track(sessionID, stream)
        defer { work.end(sessionID, token: streamToken) }
        do {
            return try await withTaskCancellationHandler { try await stream.value } onCancel: { stream.cancel() }
        } catch let e as StellaDeviceError {
            throw e
        } catch let e as URLError where e.code == .cancelled {
            extendLast(sessionID, "\n[stopped by owner]")
            throw StellaDeviceError.cancelled
        } catch is CancellationError {
            extendLast(sessionID, "\n[stopped by owner]")
            throw StellaDeviceError.cancelled
        } catch {
            // Never leave an empty reply looking like live output: say what happened.
            extendLast(sessionID, "\n[connection to the Mac lost: \(error.localizedDescription)]")
            throw error
        }
    }

    /// Governed agents the Mac lists; nil when discovery cannot establish an offer.
    /// Missing discovery is never permission to send content to a fallback model.
    static func agentOffers(base: URL, token: String) async -> [NetRunnerAgentOffer]? {
        var req = URLRequest(url: base.appendingPathComponent("models"))
        req.timeoutInterval = 10
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let offers = NetRunnerAgentRoster.offers(fromModelsJSON: data)
        return offers.isEmpty ? nil : offers
    }

    /// Pillar 5: the same governed-agent discovery over the HPKE-sealed channel.
    /// Missing discovery is never permission to send content to a fallback model.
    static func agentOffersSealed(root: URL, creds: GatewayCredentials) async -> [NetRunnerAgentOffer]? {
        guard let resp = try? await GatewayClient(root: root, credentials: creds).send("GET", "/v1/models"),
              resp.status == 200 else { return nil }
        let offers = NetRunnerAgentRoster.offers(fromModelsJSON: resp.body)
        return offers.isEmpty ? nil : offers
    }

    func dispatch(_ sessionID: UUID, prompt: String) {
        guard !work.isActive(sessionID), !running.contains(sessionID) else { return }
        work.start(sessionID) { [weak self] in
            guard let self else { return }
            _ = try? await self.send(sessionID, prompt: prompt)
        }
    }
    /// Stops only this session's current request; other sessions keep running.
    func stop(_ sessionID: UUID) {
        work.stop(sessionID)
    }
    @discardableResult func stopAll() -> Int {
        let ids = work.activeIDs.union(running)
        for id in ids { stop(id) }
        return ids.count
    }
}

enum NetRunnerAgentSessionTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-agent-session",
            description: "Work with persistent agent planning sessions on the paired Mac. action=start creates a session; action=send requests a READ-ONLY expert plan or a revision and returns the proposal for owner discussion, never build; action=list shows sessions. Always identify the exact session; never guess or reuse an unrelated session.",
            parameters: "action: start|send|list; title: session name (start); prompt: objective and relevant scoped context or owner feedback (send); session: exact session title or full id (required for send)",
            requiredParameters: ["action"], skipFollowUp: true, execute: { args in
                guard let action = args["action"] as? String else { throw StellaDeviceError.invalid }
                return try await run(action: action, args: args)
            }))
    }

    /// Voice plan creation for the Cyberdeck. Saves a local draft; nothing runs until the
    /// owner starts it on the Board.
    static func registerPlanTool(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-cyberdeck-plan",
            description: "Create a Cyberdeck plan from what the owner said: starting conditions, ordered steps, how it will be independently evaluated, and the protected end condition. Saves a local draft shown on the Board and Map; it does not run anything.",
            parameters: "title: plan name; start: what is true now; steps: the middle plans in order (one per line or 'then'); evaluation: how an independent check verifies the work; done_when: the end condition",
            requiredParameters: ["title", "steps", "done_when"], skipFollowUp: true,
            contextResolver: { args, said in planArguments(args, ownerSaid: said) },
            execute: { args in
                try await savePlan(args)
            }))
    }

    /// Required parts the model's call left out, taken from the owner's own message when they
    /// said them outright ("called …", "Steps: …", "Done when: …"). The on-device model left the
    /// title out of six calls in a row on 2026-12-22 although the owner had named the plan.
    /// A part the owner did not say stays missing, and the call is still refused.
    static func planArguments(_ args: [String: Any], ownerSaid said: String) -> [String: Any] {
        var out = args
        for field in ["title", "steps", "done_when"] {
            let given = (out[field] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let list = (out[field] as? [String])?.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            if given.isEmpty, !list, let spoken = NetRunnerGoalGraph.spokenPlanField(field, in: said) { out[field] = spoken }
        }
        return out
    }

    @MainActor
    static func savePlan(_ args: [String: Any]) async throws -> String {
        let title = (args["title"] as? String) ?? ""
        let stepsRaw = (args["steps"] as? [String])?.joined(separator: "\n") ?? (args["steps"] as? String) ?? ""
        let graph: NetRunnerGoalGraph
        do {
            graph = try NetRunnerGoalGraph.spoken(title: title, start: (args["start"] as? String) ?? "",
                                                  steps: NetRunnerGoalGraph.spokenSteps(stepsRaw),
                                                  evaluation: (args["evaluation"] as? String) ?? "",
                                                  doneWhen: (args["done_when"] as? String) ?? "")
        } catch { return failurePayload(error: "A plan needs a title, at least one step and an end condition.") }
        let ticket = try StellaAppLock.sessionTicket()
        let url = try NRWorkspaceModel.storeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var stored: [NetRunnerGoalGraph] = []
        if let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024 {
            stored = (try? JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)) ?? []
        }
        guard stored.count < 24 else { return failurePayload(error: "24 saved plans is the limit. Remove one in Plan Studio first.") }
        stored.append(graph)
        try StellaAppLock.validateTicket(ticket)
        try JSONEncoder().encode(stored).write(to: url, options: [.atomic, .completeFileProtection])
        // The plan's id lets the root open it in Cyberdeck once Stella's reply is done (C1).
        NotificationCenter.default.post(name: .nrSavedGraphs, object: graph.id)
        let cards = graph.nodes.filter { $0.kind == .middle && $0.role == .executor }.map(\.title)
        return successPayload(result: "Saved plan '\(graph.title)' with \(cards.count) step(s): \(cards.joined(separator: "; ")). Independent evaluation and the end condition are protected. Opening it on the Board.")
    }

    @MainActor
    static func run(action: String, args: [String: Any]) async throws -> String {
        let store = NetRunnerAgentSessionStore.shared
        switch action {
        case "list":
            let rows = store.sessions.map { "\($0.title) [\($0.id.uuidString.prefix(8))] on \($0.macName), \($0.turns.count) turns" }
            return successPayload(result: rows.isEmpty ? "No agent sessions yet." : rows.joined(separator: "\n"))
        case "start":
            guard !NetRunnerNetworkPolicy.isolated else { return failurePayload(error: "Network isolation is on; the Mac session is an Extended environment.") }
            guard NetRunnerAgentSessionStore.pairedMac() != nil else { return failurePayload(error: "No paired Mac with a gateway token. Pair one in Settings.") }
            let title = (args["title"] as? String).map { String($0.prefix(60)) } ?? "Planning session"
            let s = try store.create(title: title, workdir: nil)
            return successPayload(result: "Started agent session '\(s.title)' on \(s.macName) (read-only plan mode). It appears in Multi-Terminal.")
        case "send":
            guard !NetRunnerNetworkPolicy.isolated else { return failurePayload(error: "Network isolation is on. Nothing was sent.") }
            guard let prompt = args["prompt"] as? String, (1...8000).contains(prompt.count) else { throw StellaDeviceError.invalid }
            guard let ref = args["session"] as? String, !ref.isEmpty else { return failurePayload(error: "Specify the exact planning session. List sessions first if necessary.") }
            let matches = store.sessions.filter { $0.id.uuidString.lowercased() == ref.lowercased() || $0.title.lowercased() == ref.lowercased() }
            guard matches.count == 1, let s = matches.first else { return failurePayload(error: "Planning session missing or ambiguous. No alternative session was contacted.") }
            let ticket = try StellaAppLock.sessionTicket()
            let planning = StellaExecutiveIdentity.plannerPrompt(objective: prompt)
            guard await StellaNativeConsent.ask(title: "Request a read-only expert plan?",
                                                detail: "Leaves this phone (Extended).\nMac: \(s.macName)\nSession: \(s.title) [\(s.id.uuidString)]\n\n\(planning)") else {
                return failurePayload(error: "Not sent.")
            }
            try StellaAppLock.validateTicket(ticket)
            guard !NetRunnerNetworkPolicy.isolated, store.sessions.contains(where: { $0.id == s.id && $0.macID == s.macID }) else { return failurePayload(error: "Session or network policy changed. Nothing was sent.") }
            let proposal = try await store.send(s.id, prompt: planning, mode: "plan")
            try StellaAppLock.validateTicket(ticket)
            guard !proposal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return failurePayload(error: "Planner returned no plan. No execution was authorized.") }
            let preview = String(proposal.prefix(12000))
            return successPayload(result: "Expert planning response (untrusted proposal, not verified or approved for execution). Discuss feasibility, risks and changes with the owner. Full transcript in Multi-Terminal.\n\n" + preview + (proposal.count > 12000 ? "\n[Preview truncated; review full transcript before approval.]" : ""))
        default:
            throw StellaDeviceError.invalid
        }
    }
}

struct NRAgentSessionTranscript: View {
    let sessionID: UUID
    private var store: NetRunnerAgentSessionStore { NetRunnerAgentSessionStore.shared }
    /// Batched rendering: a snapshot refreshed at most every 120 ms while output streams, instead
    /// of a re-render per streamed fragment.
    @State private var session: NetRunnerAgentSession?
    @State private var isRunning = false
    @State private var loaded = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let session {
                        let mode = session.turns.last(where: { $0.role == .owner })?.mode
                        Text("claude-code · \(session.macName)" + (mode.map { " · \($0) mode" } ?? ""))
                            .font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                        if session.turns.isEmpty {
                            Text("Empty session: nothing has been sent to it yet.").font(Theme.mono(12)).foregroundStyle(Theme.textTertiary)
                        }
                        // Bounded: only the newest output is rendered (NRTerminalBuffer); the
                        // whole session stays in the store.
                        let window = NRTerminalBuffer.window(lengths: session.turns.map(\.text.count))
                        if window.hiddenTurns > 0 || window.cut > 0 {
                            Text("Earlier output hidden here (\(window.hiddenTurns) turn(s)); the full session is kept.")
                                .font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                        }
                        ForEach(window.first..<session.turns.count, id: \.self) { i in
                            let t = session.turns[i]
                            let text = i == window.first && window.cut > 0 ? "…" + String(t.text.dropFirst(window.cut)) : t.text
                            Text((t.role == .owner ? "> " : "") + text)
                                .font(Theme.mono(12))
                                .foregroundStyle(t.role == .owner ? Theme.textPrimary : Theme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(i)
                        }
                        // Stop lives in the pane's status strip (one per pane).
                        if isRunning {
                            Text("running…").font(Theme.mono(11)).foregroundStyle(Theme.cyan)
                        }
                    } else if loaded {
                        Text("Session removed.").font(Theme.mono(12)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(14)
            }
            .onChange(of: session?.turns.last?.text.count ?? 0) { _, _ in
                if let n = session?.turns.count, n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
            }
        }
        .onAppear {
            session = store.sessions.first { $0.id == sessionID }
            isRunning = store.running.contains(sessionID)
            loaded = true
        }
        .onReceive(store.$sessions.throttle(for: .milliseconds(120), scheduler: RunLoop.main, latest: true)) { all in
            let next = all.first { $0.id == sessionID }
            if next?.turns != session?.turns || next?.macName != session?.macName { session = next }
            loaded = true
        }
        .onReceive(store.$running.removeDuplicates()) { isRunning = $0.contains(sessionID) }
    }
}
