import Foundation

/// Quickhacks through Stella: list, create, modify and activate saved Quickhacks by
/// conversation. A Quickhack is either a named, versioned set of local read-only iPhone
/// observations (status, storage, network, clock, notifications) or a workflow: a saved
/// Cyberdeck plan template (C4). Creating or modifying one saves a new revision and runs
/// nothing. Activating loads it into Stella and runs nothing. Running a check Quickhack runs
/// the same bounded batch as the library: an unlocked session is required, every step leaves a
/// receipt, and nothing is sent, written or changed outside the app. Running a workflow only
/// puts a new copy of the plan on the Board; the owner starts it there.
enum StellaQuickhackTools {
    static let toolName = "stella-quickhack"

    static func register(into registry: ToolRegistry) {
        let ops = StellaPlanOperation.allCases.filter(StellaQuickhack.supportsOperation).map(\.rawValue)
        registry.register(RegisteredTool(
            name: toolName,
            description: "Saved Quickhacks (reusable local iPhone checks, or saved Cyberdeck plans): list them; create, modify or restore one (saves a revision, runs nothing); save_plan saves a Cyberdeck plan that completed successfully as a reusable Quickhack (runs nothing); activate one (loads it into the conversation, runs nothing); or run one (check Quickhack: runs its read-only checks now; plan Quickhack: puts a new copy of the plan on the Board without starting it).",
            parameters: "action: list | create | modify | restore | save_plan (save a successful Cyberdeck plan as a Quickhack) | activate (load into the conversation, runs nothing) | run (execute now); revision: earlier revision number (restore); name: Quickhack name (create, modify, restore, save_plan, activate, run); plan: title of the Cyberdeck plan to save (save_plan); new_name: optional rename (modify); operations: comma-separated, in order, from " + ops.joined(separator: ", ") + " (create; optional for modify of a check Quickhack)",
            requiredParameters: ["action"],
            skipFollowUp: true,
            requiredByAction: ["modify": ["name"], "run": ["name"], "activate": ["name"],
                               "restore": ["name", "revision"], "save_plan": ["name", "plan"]],
            contextResolver: { args, said in await resolveName(args, said: said) },
            execute: { args in
                do { return try await execute(args) }
                catch { return failurePayload(error: message(for: error)) }
            }))
    }

    /// A missing Quickhack name, taken from the owner's own words when they named exactly
    /// one saved Quickhack (longest name wins: "Evening sweep 2" over "Evening sweep").
    static func resolveName(_ args: [String: Any], said: String) async -> [String: Any] {
        guard (args["name"] as? String)?.isEmpty ?? true,
              let session = try? await MainActor.run(body: { try StellaAppLock.sessionTicket() }),
              let saved = try? await StellaPlanStore.shared.listQuickhacks(session: session) else { return args }
        let text = said.lowercased()
        let named = saved.map(\.name).filter { text.contains($0.lowercased()) }
        guard let best = named.max(by: { $0.count < $1.count }) else { return args }
        var out = args
        out["name"] = best
        return out
    }

    static func operations(from value: Any?) throws -> [StellaPlanOperation]? {
        guard let value else { return nil }
        let parts: [String]
        if let list = value as? [String] { parts = list }
        else if let text = value as? String { parts = text.split(whereSeparator: { $0 == "," || $0 == "\n" }).map(String.init) }
        else { throw StellaPlanError.invalidQuickhack }
        let ops = try parts.map { raw -> StellaPlanOperation in
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let op = StellaPlanOperation(rawValue: key) ?? plainWordOperation(key),
                  StellaQuickhack.supportsOperation(op) else {
                throw StellaPlanError.invalidQuickhack
            }
            return op
        }
        guard !ops.isEmpty, ops.count <= 8 else { throw StellaPlanError.invalidQuickhack }
        return ops
    }

    /// "free storage", "network", "the clock" → the check ID. Only the five local checks.
    static func plainWordOperation(_ key: String) -> StellaPlanOperation? {
        if key.contains("storage") || key.contains("space") || key.contains("disk") { return .phoneStorage }
        if key.contains("network") || key.contains("wifi") || key.contains("wi-fi") || key.contains("connect") { return .phoneNetwork }
        if key.contains("clock") || key.contains("time") { return .phoneClock }
        if key.contains("notification") { return .phoneNotifications }
        if key.contains("status") || key.contains("battery") || key.contains("device") { return .phoneStatus }
        return nil
    }

    /// The checks, under whichever name the model used for them.
    static func checksValue(_ args: [String: Any]) -> Any? {
        args["operations"] ?? args["checks"] ?? args["steps"] ?? args["operation"]
    }

    /// Carries out a deterministic command with the same code path, checks and receipts as the
    /// model's tool call, and returns the plain-language result or error.
    static func perform(_ command: QuickDialogueAct.QuickhackCommand) async -> String {
        var args: [String: Any] = [:]
        switch command {
        case .activate(let n): args = ["action": "activate", "name": n]
        case .run(let n): args = ["action": "run", "name": n]
        case .restore(let n, let r): args = ["action": "restore", "name": n, "revision": r]
        case .create(let n, let checks): args = ["action": "create", "name": n, "operations": checks.joined(separator: ",")]
        }
        do {
            let payload = try await execute(args)
            guard let data = payload.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return payload }
            return (json["result"] as? String) ?? (json["error"] as? String) ?? payload
        } catch {
            return "That didn't work: " + error.localizedDescription
        }
    }

    private static func execute(_ args: [String: Any]) async throws -> String {
        let session = try await MainActor.run { try StellaAppLock.sessionTicket() }
        let store = StellaPlanStore.shared
        let normalized = normalizedAction(args["action"] as? String, hasOperations: checksValue(args) != nil)
        // "create" naming a plan and no checks means save that plan.
        let action = normalized == "create" && args["plan"] != nil && checksValue(args) == nil ? "save_plan" : normalized
        NRPerf.mark("quickhack.tool", "action=\(action) raw=\((args["action"] as? String ?? "-").prefix(24)) keys=\(args.keys.sorted().joined(separator: ","))")
        let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        switch action {
        case "list":
            let all = try await store.listQuickhacks(session: session)
            guard !all.isEmpty else { return successPayload(result: "No saved Quickhacks yet.") }
            return successPayload(result: all.map(describe).joined(separator: "\n"))

        case "create":
            guard !name.isEmpty, let ops = try operations(from: checksValue(args)) else {
                return failurePayload(error: "Say the Quickhack's name and which checks it runs.")
            }
            let q = try await store.createQuickhack(name: name, operations: ops, session: session)
            NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
            return successPayload(result: "Saved Quickhack '\(q.name)' (revision 1) with \(q.steps.count) check(s): \(opsText(q)). Nothing ran.")

        case "save_plan":
            return try await savePlan(args, name: name, session: session)

        case "modify":
            guard !name.isEmpty, let current = try await store.quickhackNamed(name, session: session) else {
                return failurePayload(error: "No saved Quickhack named '\(name)'.")
            }
            let newName = (args["new_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.isWorkflow && checksValue(args) != nil {
                return failurePayload(error: "'\(current.name)' is a saved Cyberdeck plan, not a set of checks. To change its steps, save an updated plan under this name with action=save_plan.")
            }
            let ops = try operations(from: checksValue(args))
            let q = try await store.reviseQuickhack(current, name: (newName?.isEmpty == false ? newName! : current.name),
                                                     operations: ops, session: session)
            NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
            if q == current { return successPayload(result: "'\(q.name)' is unchanged (revision \(q.revisionNumber)).") }
            return successPayload(result: "Saved '\(q.name)' as revision \(q.revisionNumber): \(opsText(q)). Earlier revisions are kept.")

        case "restore":
            guard !name.isEmpty, let current = try await store.quickhackNamed(name, session: session) else {
                return failurePayload(error: "No saved Quickhack named '\(name)'.")
            }
            let wanted = (args["revision"] as? Int) ?? Int("\(args["revision"] ?? "")".filter(\.isNumber))
            guard let wanted, wanted > 0, wanted < current.revisionNumber else {
                return failurePayload(error: "Say which earlier revision of '\(current.name)' to restore (1–\(current.revisionNumber - 1)).")
            }
            let history = try await store.quickhackHistory(current.id, session: session)
            guard let old = history.first(where: { $0.revisionNumber == wanted }) else {
                return failurePayload(error: "'\(current.name)' has no revision \(wanted).")
            }
            let restored = try await store.restoreQuickhack(old, replacing: current, session: session)
            NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
            if restored == current { return successPayload(result: "'\(current.name)' already uses those checks.") }
            return successPayload(result: "Restored revision \(wanted) of '\(restored.name)' as revision \(restored.revisionNumber): \(opsText(restored)). Nothing ran; earlier revisions are kept.")

        case "activate":
            // Activation loads the Quickhack into this conversation; it runs nothing.
            guard !name.isEmpty, let q = try await store.quickhackNamed(name, session: session) else {
                return failurePayload(error: name.isEmpty ? "Say which Quickhack to activate." : "No saved Quickhack named '\(name)'.")
            }
            LoadedQuickhack.shared.name = q.name
            NRPerf.mark("quickhack.loaded", "via=voice")
            return successPayload(result: loadedText(q))

        case "run":
            guard !name.isEmpty else { return failurePayload(error: "Say which Quickhack to run.") }
            LoadedQuickhack.shared.name = nil
            return successPayload(result: try await activate(name: name, session: session))

        default:
            return failurePayload(error: "Unknown Quickhack action. Use list, create, modify, restore, save_plan, activate or run.")
        }
    }

    /// action=save_plan: a Cyberdeck plan whose current run passed its end conditions becomes a
    /// workflow Quickhack (template only: no run state, no session or card ids). Runs nothing.
    private static func savePlan(_ args: [String: Any], name rawName: String, session: UUID) async throws -> String {
        let planTitle = ((args["plan"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !planTitle.isEmpty else {
            return failurePayload(error: "Say which Cyberdeck plan to save, and what to call the Quickhack.")
        }
        let name = rawName.isEmpty ? String(planTitle.prefix(64)).trimmingCharacters(in: .whitespacesAndNewlines) : rawName
        let graph: NetRunnerGoalGraph
        switch try await StellaWorkflowPlans.successfulPlan(titled: planTitle) {
        case .missing:
            return failurePayload(error: "No saved Cyberdeck plan is called '\(planTitle)'.")
        case .ambiguous(let titles):
            return failurePayload(error: "Several plans match '\(planTitle)': \(titles.joined(separator: "; ")). Say the full title.")
        case .notSuccessful(let title, let status):
            return failurePayload(error: "'\(title)' has not completed successfully" + (status.map { " (its run is: \($0))" } ?? " (it has never been run)")
                                  + ". Only a plan whose end conditions passed can be saved as a Quickhack.")
        case .found(let g):
            graph = g
        }
        let template: StellaWorkflowTemplate
        do { template = try StellaWorkflowTemplate(graph: graph) }
        catch {
            return failurePayload(error: "'\(graph.title)' is too large to save as a Quickhack (up to 32 cards and \(StellaWorkflowTemplate.textLimit / 1024) KB of text).")
        }
        let store = StellaPlanStore.shared
        if let existing = try await store.quickhackNamed(name, session: session), !existing.isWorkflow {
            return failurePayload(error: "'\(existing.name)' is already a Quickhack of phone checks. Choose another name.")
        }
        let q = try await store.saveWorkflowQuickhack(name: name, template: template, session: session)
        NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
        return successPayload(result: "Saved Quickhack '\(q.name)' (revision \(q.revisionNumber)) from the plan '\(graph.title)': \(template.stepTitles.count) step(s), with its independent check and end condition. Nothing ran. Running it later puts a new copy of the plan on the Board; you start it there.")
    }

    /// Small models phrase the action loosely ("create_quickhack", "save", "run it"). Map it to
    /// the actions; with no action, listed checks mean create. Never infer run.
    /// activate = load into the conversation (runs nothing); run = execute now.
    static func loadedText(_ q: StellaQuickhack) -> String {
        if let workflow = q.workflow {
            return "\(q.name) is loaded (revision \(q.revisionNumber)): a saved Cyberdeck plan. \(workflow.summary). Running it puts a new copy of this plan on the Board; nothing starts until you start it there. Say \"run it\" to create the plan now, or tell me what to change."
        }
        let checks = q.steps.map { NRQuickhackInspectSheet.title($0.operation) }.joined(separator: ", ")
        return "\(q.name) is loaded (revision \(q.revisionNumber)): \(checks). These are read-only checks on this iPhone; nothing is sent or changed. Say \"run it\" to run them now, or tell me what to change."
    }

    static func normalizedAction(_ raw: String?, hasOperations: Bool) -> String {
        let a = (raw ?? "").lowercased()
        // No action: listed checks mean create; otherwise list (read-only). Never activate.
        if a.isEmpty { return hasOperations ? "create" : "list" }
        if a.contains("list") || a.contains("show") { return "list" }
        // "save_plan", "save plan", "create_from_plan", "save_workflow": checked before create.
        if (a.contains("plan") || a.contains("workflow")) && (a.contains("save") || a.contains("creat") || a.contains("from")) {
            return "save_plan"
        }
        if a.contains("creat") || a.contains("save") || a.contains("new") || a.contains("add_quickhack") { return "create" }
        if a.contains("modif") || a.contains("edit") || a.contains("updat") || a.contains("chang") || a.contains("revis") { return "modify" }
        if a.contains("restor") || a.contains("revert") || a.contains("roll") { return "restore" }
        if a.contains("run") || a.contains("execut") || a.contains("start") { return "run" }
        if a.contains("activ") || a.contains("load") || a.contains("open") { return "activate" }
        return a
    }

    /// Runs a saved Quickhack's checks now and returns the result in plain words. Used by the
    /// tool and by the library's Activate button (the owner's tap), so both report the same
    /// evidence and neither depends on the model's wording.
    static func activate(name: String, session: UUID) async throws -> String {
        let store = StellaPlanStore.shared
        guard let q = try await store.quickhackNamed(name, session: session) else {
            throw QuickhackLookupError.missing(name)
        }
        if let workflow = q.workflow {
            // Run of a workflow: a new plan from the template, saved and opened on the Board.
            // It does not start; the owner authorizes runs on the Board.
            let graph = try await StellaWorkflowPlans.createPlan(from: workflow, name: q.name, session: session)
            NRPerf.mark("quickhack.workflow.plan", "steps=\(workflow.stepTitles.count) revision=\(q.revisionNumber)")
            return "Created the plan '\(graph.title)' from '\(q.name)' revision \(q.revisionNumber) with \(workflow.stepTitles.count) step(s). It is on the Board; nothing has started. Start it there when you're ready."
        }
        NRPerf.mark("quickhack.activate", "steps=\(q.steps.count) revision=\(q.revisionNumber)")
        let run = try await store.runQuickhack(q, session: session)
        NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
        let ok = StellaPlanRules.complete(run.records)
        NRPerf.mark("quickhack.done", "ok=\(ok) steps=\(run.records.count)")
        let lines = run.records.map { r in
            "\(StellaQuickhackTools.checkTitle(r.step.operation)): \(r.state.title.lowercased())"
                + (r.output.map { " — " + readable($0) } ?? "")
        }
        return "Ran '\(q.name)' revision \(q.revisionNumber): " + (ok ? "all checks passed." : "stopped; see the evidence.")
            + "\n" + lines.joined(separator: "\n")
    }

    enum QuickhackLookupError: LocalizedError {
        case missing(String)
        var errorDescription: String? {
            if case .missing(let n) = self { return "No saved Quickhack named '\(n)'." }
            return nil
        }
    }

    /// Plain words for a check result: the "result" field of the observation's JSON when
    /// present, otherwise the text itself, kept short.
    static func readable(_ output: String) -> String {
        if let plain = StellaResultWording.plain(output) { return plain }
        if let start = output.firstIndex(of: "{"),
           let obj = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) as? [String: Any],
           let result = obj["result"] as? String, !result.isEmpty {
            return readable(result)
        }
        // A JSON object (e.g. the network path): "key value" pairs in plain words.
        if let start = output.firstIndex(of: "{"),
           let obj = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) as? [String: Any] {
            let parts = obj.keys.sorted().compactMap { key -> String? in
                switch obj[key] {
                case let b as Bool: return "\(key) \(b ? "yes" : "no")"
                case let n as NSNumber: return "\(key) \(n)"
                case let t as String: return "\(key) \(t)"
                case let a as [Any]: return "\(key) " + a.map { "\($0)" }.joined(separator: ", ")
                default: return nil
                }
            }
            return String(parts.joined(separator: "; ").prefix(200))
        }
        return String(output.prefix(200))
    }

    static func checkTitle(_ op: StellaPlanOperation) -> String {
        switch op {
        case .phoneStatus: return "Phone status"
        case .phoneStorage: return "Free storage"
        case .phoneNetwork: return "Network path"
        case .phoneClock: return "Clock"
        case .phoneNotifications: return "Notifications"
        default: return op.rawValue
        }
    }

    static func describe(_ q: StellaQuickhack) -> String {
        "\(q.name) · revision \(q.revisionNumber) · \(opsText(q))"
    }

    static func opsText(_ q: StellaQuickhack) -> String {
        if let workflow = q.workflow {
            return "Cyberdeck plan, steps: " + workflow.stepTitles.joined(separator: "; ")
        }
        return q.steps.map(\.operation.rawValue).joined(separator: ", ")
    }

    private static func message(for error: Error) -> String {
        switch error as? StellaPlanError {
        case .invalidQuickhack?: return "That Quickhack isn't valid. Use a name up to 64 characters and only these checks: phone.status, phone.storage, phone.network, phone.clock, phone.notifications."
        case .quickhackChanged?: return "A Quickhack with that name already exists, or it changed meanwhile. Ask again."
        case .capacity?: return "The Quickhack library is full (24)."
        case .busy?: return "Another check is running. Try again when it finishes."
        default: return error.localizedDescription
        }
    }
}

extension Notification.Name {
    static let nrQuickhacksChanged = Notification.Name("netrunner.quickhacksChanged")
}

extension Notification.Name {
    /// userInfo["name"]: the Quickhack the owner tapped Activate on.
    static let nrActivateQuickhack = Notification.Name("netrunner.activateQuickhack")
    /// userInfo["text"]: a request to put in front of Stella (library Create / Edit, row 4.13).
    /// Posted after `.nrSelectMode` switches to Stella. Voice-first: no form, the owner finishes
    /// the request by speaking. The app root handles it (one handler; see NRStellaPrompt).
    static let nrStellaPrompt = Notification.Name("netrunner.stellaPrompt")
}

/// Create / Edit from the Quickhack library open Stella with a spoken request, not a form.
enum NRStellaPrompt {
    static let createQuickhack = "I want to create a new Quickhack."

    static func edit(_ q: StellaQuickhack) -> String {
        if let workflow = q.workflow {
            return "I want to change my Quickhack “\(q.name)”. It is a saved Cyberdeck plan with these steps: "
                + workflow.stepTitles.joined(separator: "; ") + "."
        }
        let checks = q.steps.map { StellaQuickhackTools.checkTitle($0.operation) }.joined(separator: ", ")
        return "I want to change my Quickhack “\(q.name)”. It checks: \(checks)."
    }

    /// Switches to Stella, then hands her the request (same timing as library Activate).
    @MainActor
    static func open(_ text: String) {
        NotificationCenter.default.post(name: .nrSelectMode, object: NRMode.stella)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NotificationCenter.default.post(name: .nrStellaPrompt, object: nil, userInfo: ["text": text])
        }
    }
}

// MARK: - Workflow Quickhacks (C4): Cyberdeck plan ↔ template

extension StellaWorkflowTemplate {
    /// The plan's shape only: cards (kind, title, plan, acceptance, role, nesting) and links.
    /// Card states, run logs, session ids and card ids are not kept.
    init(graph: NetRunnerGoalGraph) throws {
        try graph.validate()
        var index: [UUID: Int] = [:]
        for (i, node) in graph.nodes.enumerated() { index[node.id] = i }
        let nodes = graph.nodes.map { n in
            Node(kind: n.kind.rawValue, title: n.title, plan: n.plan, acceptance: n.acceptance,
                 role: n.role.rawValue, parent: n.parent.flatMap { index[$0] })
        }
        let edges = try graph.edges.map { e -> Edge in
            guard let from = index[e.from], let to = index[e.to] else { throw StellaPlanError.invalidQuickhack }
            return Edge(from: from, to: to, condition: e.condition.rawValue)
        }
        self.init(sourceTitle: graph.title, nodes: nodes, edges: edges)
        try validate()
    }

    /// A new draft plan with fresh ids, titled "<name> · <date>". Every card starts as a draft.
    func instantiate(name: String, date: Date = Date()) throws -> NetRunnerGoalGraph {
        try validate()
        let ids = nodes.map { _ in UUID() }
        var built: [NetRunnerGraphNode] = []
        for (i, n) in nodes.enumerated() {
            guard let kind = NetRunnerGraphKind(rawValue: n.kind), let role = NetRunnerGraphRole(rawValue: n.role)
            else { throw StellaPlanError.invalidQuickhack }
            built.append(NetRunnerGraphNode(id: ids[i], kind: kind, title: n.title, plan: n.plan, acceptance: n.acceptance,
                                            role: role, parent: n.parent.map { ids[$0] }))
        }
        let links = try edges.map { e -> NetRunnerGraphEdge in
            guard let condition = NetRunnerGraphCondition(rawValue: e.condition) else { throw StellaPlanError.invalidQuickhack }
            return NetRunnerGraphEdge(from: ids[e.from], to: ids[e.to], condition: condition)
        }
        let graph = NetRunnerGoalGraph(title: Self.instanceTitle(name: name, date: date), nodes: built, edges: links)
        try graph.validate()
        return graph
    }
}

/// Reads and adds Cyberdeck plans in the same store the Board uses (graphs.json).
@MainActor
enum StellaWorkflowPlans {
    static let planLimit = 24

    enum Lookup {
        case found(NetRunnerGoalGraph)
        case missing
        case ambiguous([String])
        /// Title and the current run's status (nil: never run).
        case notSuccessful(String, String?)
    }

    enum Failure: LocalizedError {
        case unreadable, full
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The saved Cyberdeck plans could not be read; nothing was changed."
            case .full: return "24 saved plans is the limit. Remove one in Plan Studio first."
            }
        }
    }

    static func load() throws -> [NetRunnerGoalGraph] {
        let url = try NRWorkspaceModel.storeURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        guard data.count <= 8 * 1024 * 1024,
              let graphs = try? JSONDecoder().decode([NetRunnerGoalGraph].self, from: data) else { throw Failure.unreadable }
        return graphs
    }

    /// The plan with this title (exact, ignoring case; else a unique partial match) whose current
    /// run reached Accepted: the end conditions passed. Older archived runs are not consulted.
    static func successfulPlan(titled title: String) throws -> Lookup {
        let key = title.lowercased()
        let graphs = try load()
        var matches = graphs.filter { $0.title.lowercased() == key }
        if matches.isEmpty { matches = graphs.filter { $0.title.lowercased().contains(key) } }
        guard !matches.isEmpty else { return .missing }
        if Set(matches.map { $0.title.lowercased() }).count > 1 { return .ambiguous(matches.map(\.title)) }
        // Same title more than once: the most recently added plan that succeeded.
        if let good = matches.last(where: { NetRunnerRunStore.shared.run(for: $0)?.state.status == .accepted }) {
            return .found(good)
        }
        let last = matches[matches.count - 1]
        return .notSuccessful(last.title, NetRunnerRunStore.shared.run(for: last)?.state.status.title)
    }

    /// Saves a new plan built from the template and asks the root to open it on the Board.
    /// Nothing runs: starting it is the owner's decision on the Board.
    static func createPlan(from template: StellaWorkflowTemplate, name: String, session: UUID) throws -> NetRunnerGoalGraph {
        try StellaAppLock.validateTicket(session)
        var stored = try load()
        guard stored.count < planLimit else { throw Failure.full }
        let graph = try template.instantiate(name: name)
        stored.append(graph)
        let url = try NRWorkspaceModel.storeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StellaAppLock.validateTicket(session)
        try JSONEncoder().encode(stored).write(to: url, options: [.atomic, .completeFileProtection])
        // The root reloads and, once Stella's reply is done, opens this plan on the Board.
        NotificationCenter.default.post(name: .nrSavedGraphs, object: graph.id)
        return graph
    }
}

extension AgentEngine {
    /// The owner tapped Activate in the Quickhack library: run it now (the tap is the
    /// approval) and record the request and the real results in the current Stella
    /// conversation. No model turn, so the reply can't claim something that didn't run.
    /// Library "Activate in Stella": opens the Quickhack in the conversation and asks before
    /// running anything, even read-only checks.
    func activateQuickhackFromLibrary(name: String) async {
        guard !isProcessing, let session = try? StellaAppLock.sessionTicket() else { return }
        let text: String
        if let q = try? await StellaPlanStore.shared.quickhackNamed(name, session: session) {
            text = StellaQuickhackTools.loadedText(q)
            loadedQuickhack = q.name
        } else {
            text = "I couldn't find a saved Quickhack named \(name)."
            loadedQuickhack = nil
        }
        messages.append(ChatMessage(role: .assistant, content: text, skillName: "netrunner-quickhack"))
        NRPerf.mark("quickhack.loaded", "found=\(loadedQuickhack != nil)")
        flushPendingSessionSave()
        await resetKVSession()
    }

    /// Runs the loaded Quickhack after the owner confirms; the reply carries the real results.
    func runLoadedQuickhack(_ name: String, userText: String) async {
        guard let session = try? StellaAppLock.sessionTicket() else { return }
        messages.append(ChatMessage(role: .user, content: userText))
        messages.append(ChatMessage(role: .assistant, content: "Running \(name)…", skillName: "netrunner-quickhack"))
        let index = messages.count - 1
        isProcessing = true
        let text: String
        do { text = try await StellaQuickhackTools.activate(name: name, session: session) }
        catch { text = "Couldn't run \(name): " + error.localizedDescription }
        if messages.indices.contains(index) { messages[index].update(content: text) }
        isProcessing = false
        flushPendingSessionSave()
        // The model's cache doesn't hold these messages; rebuild the prompt next turn.
        await resetKVSession()
    }
}


/// The Quickhack waiting in Stella for "run it". One slot shared by the voice tool and the
/// library button, so activation behaves the same whichever way it was started.
final class LoadedQuickhack: @unchecked Sendable {
    static let shared = LoadedQuickhack()
    private let lock = NSLock()
    private var value: String?
    var name: String? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
