import Foundation

/// Quickhacks through Stella: list, create, modify and activate saved Quickhacks by
/// conversation. A Quickhack is a named, versioned set of local read-only iPhone
/// observations (status, storage, network, clock, notifications). Creating or modifying one
/// saves a new revision and runs nothing. Activating runs the same bounded batch as the
/// library's Run button: an unlocked session is required, every step leaves a receipt, and
/// nothing is sent, written or changed outside the app.
enum StellaQuickhackTools {
    static let toolName = "stella-quickhack"

    static func register(into registry: ToolRegistry) {
        let ops = StellaPlanOperation.allCases.filter(StellaQuickhack.supportsOperation).map(\.rawValue)
        registry.register(RegisteredTool(
            name: toolName,
            description: "Saved Quickhacks (reusable local iPhone checks): list them; create, modify or restore one (saves a revision, runs nothing); activate one (loads it into the conversation, runs nothing); or run one (runs its read-only checks now).",
            parameters: "action: list | create | modify | restore | activate (load into the conversation, runs nothing) | run (execute now); revision: earlier revision number (restore); name: Quickhack name (create, modify, activate); new_name: optional rename (modify); operations: comma-separated, in order, from " + ops.joined(separator: ", ") + " (create; optional for modify)",
            requiredParameters: ["action"],
            skipFollowUp: true,
            execute: { args in
                do { return try await execute(args) }
                catch { return failurePayload(error: message(for: error)) }
            }))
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
        let action = normalizedAction(args["action"] as? String, hasOperations: checksValue(args) != nil)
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

        case "modify":
            guard !name.isEmpty, let current = try await store.quickhackNamed(name, session: session) else {
                return failurePayload(error: "No saved Quickhack named '\(name)'.")
            }
            let newName = (args["new_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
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
            return failurePayload(error: "Unknown Quickhack action. Use list, create, modify, restore, activate or run.")
        }
    }

    /// Small models phrase the action loosely ("create_quickhack", "save", "run it"). Map it to
    /// the actions; with no action, listed checks mean create. Never infer run.
    /// activate = load into the conversation (runs nothing); run = execute now.
    static func loadedText(_ q: StellaQuickhack) -> String {
        let checks = q.steps.map { NRQuickhackInspectSheet.title($0.operation) }.joined(separator: ", ")
        return "\(q.name) is loaded (revision \(q.revisionNumber)): \(checks). These are read-only checks on this iPhone; nothing is sent or changed. Say \"run it\" to run them now, or tell me what to change."
    }

    static func normalizedAction(_ raw: String?, hasOperations: Bool) -> String {
        let a = (raw ?? "").lowercased()
        // No action: listed checks mean create; otherwise list (read-only). Never activate.
        if a.isEmpty { return hasOperations ? "create" : "list" }
        if a.contains("list") || a.contains("show") { return "list" }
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
        q.steps.map(\.operation.rawValue).joined(separator: ", ")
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
