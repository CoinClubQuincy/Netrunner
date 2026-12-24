import Foundation
import NetRunnerIsolation

// Agent sessions as Gateway tools: Stella asks a coding agent that is already signed in on this Mac
// to read a registered folder (agent_ask) or to work in it (agent_task).
//
// Founder decisions (2026-12-24):
//   D1  an agent session needs the owner's fingerprint, per session.
//   D2  only folders the owner registered.
//   D3  the result goes to Stella on the phone and nowhere else.
//   D4  the agent is a command-line tool already signed in on this Mac; no new model, key or account.
//   D7  "for the CLI": the agent runs terminal commands, driven from the phone.
//
// Stricter than D1 in one place, on purpose: a task (which may edit files) asks for the fingerprint
// for every distinct task, not once per session, and the owner reads the exact task first.
//
// The tools only plan and report. Starting the agent, and holding it to the folder, is the
// runner's job (GatewayAgentRunning); the tools refuse an agent the runner cannot hold to the mode.

enum GatewayAgentKind: String, Sendable, CaseIterable {
    case claudeCode = "claude-code"
    case codex = "codex"

    var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        }
    }
}

struct GatewayAgentRun: Sendable, Equatable {
    var agent: GatewayAgentKind
    /// `.plan` reads only; `.build` may edit files in the folder and run the granted commands.
    var mode: AgentWorkMode
    var workspace: String
    var prompt: String
    /// Continues an earlier conversation with the same agent; nil starts a new one.
    var conversation: String?
    /// Exact build or test commands the agent may run through the isolated build worker.
    var commands: [String]
    var timeout: TimeInterval
    var receiptsDir: String
    var home: String
    var developerDir: String?
}

struct GatewayAgentResult: Sendable {
    var text: String
    var exitCode: Int32?
    var timedOut: Bool = false
    var receipt: String? = nil
    var rawOutput: Data? = nil
    /// Set when nothing was started (the agent is missing, or could not be held to the mode).
    var refused: String? = nil
}

protocol GatewayAgentRunning: Sendable {
    /// Nil when this runner can start `agent` and hold it to `mode` inside one folder; otherwise the
    /// reason, in words the owner can read. Checked before anything is shown for approval.
    func refusal(_ agent: GatewayAgentKind, mode: AgentWorkMode) -> String?
    func run(_ run: GatewayAgentRun, onStart: @escaping @Sendable (pid_t) -> Void) async -> GatewayAgentResult
}

extension GatewayTools {
    /// The agent tools, added by the gateway when it has a runner.
    static func agents(runner: GatewayAgentRunning) -> [GatewayTool] {
        [AgentAskTool(runner: runner), AgentTaskTool(runner: runner)]
    }
}

// MARK: Shared planning

private enum AgentToolLimits {
    static let maxPromptBytes = 20_000
    static let defaultTimeout = 600
    static let maxTimeout = 1800
    static let maxCommands = 6
}

private func agentSchema(_ properties: [String: Any], required: [String]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
}

private let agentWorkspaceProperty: [String: Any] =
    ["type": "string", "description": "Full path of a registered folder (see workspace_list)."]
private let agentConversationProperty: [String: Any] =
    ["type": "string", "description": "Optional. The conversation id a previous call returned, to continue that conversation."]
private let agentTimeoutProperty: [String: Any] =
    ["type": "integer", "minimum": 30, "maximum": AgentToolLimits.maxTimeout,
     "description": "Seconds before the agent is stopped. Default \(AgentToolLimits.defaultTimeout)."]

private struct PlannedAgentCall {
    let run: GatewayAgentRun
    let promptDigest: String
}

private func planAgentCall(_ arguments: [String: Any], promptKey: String, mode: AgentWorkMode, defaultAgent: GatewayAgentKind,
                           commands: [String], runner: GatewayAgentRunning,
                           environment: GatewayToolEnvironment) throws -> PlannedAgentCall {
    guard let requestedWorkspace = arguments["workspace"] as? String, !requestedWorkspace.isEmpty else {
        throw GatewayToolRefusal("'workspace' is required. Nothing ran.")
    }
    guard let prompt = (arguments[promptKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
        throw GatewayToolRefusal("'\(promptKey)' is required. Nothing ran.")
    }
    guard prompt.utf8.count <= AgentToolLimits.maxPromptBytes, !prompt.contains("\0") else {
        throw GatewayToolRefusal("'\(promptKey)' is too long (over \(AgentToolLimits.maxPromptBytes) bytes) or holds a NUL byte. Nothing ran.")
    }
    let agent: GatewayAgentKind
    if let name = arguments["agent"] as? String {
        guard let known = GatewayAgentKind(rawValue: name) else {
            throw GatewayToolRefusal("'\(name)' is not an agent on this Mac. Choose one of: \(GatewayAgentKind.allCases.map(\.rawValue).joined(separator: ", ")). Nothing ran.")
        }
        agent = known
    } else { agent = defaultAgent }
    var conversation: String? = nil
    if let given = arguments["conversation"] as? String, !given.isEmpty {
        guard let id = UUID(uuidString: given) else {
            throw GatewayToolRefusal("'conversation' is not an id this Mac issued. Leave it out to start a new conversation. Nothing ran.")
        }
        conversation = id.uuidString.lowercased()
    }
    let workspace: String
    do { workspace = try environment.registry.workspace(requestedWorkspace) } catch { throw GatewayToolRefusal("\(error)") }
    if let reason = runner.refusal(agent, mode: mode) { throw GatewayToolRefusal(reason + " Nothing ran.") }
    let timeout = min(AgentToolLimits.maxTimeout, max(30, (arguments["timeout_seconds"] as? Int) ?? AgentToolLimits.defaultTimeout))
    let run = GatewayAgentRun(agent: agent, mode: mode, workspace: workspace, prompt: prompt, conversation: conversation,
                              commands: commands, timeout: TimeInterval(timeout), receiptsDir: environment.receiptsDir,
                              home: environment.home, developerDir: environment.developerDir)
    return PlannedAgentCall(run: run, promptDigest: GatewayActionDigest.sha256(Data(prompt.utf8)))
}

private func agentOutput(_ result: GatewayAgentResult, run: GatewayAgentRun, conversation: String, changes: String?) -> GatewayToolOutput {
    if let refused = result.refused {
        return GatewayToolOutput(text: "REFUSED: \(refused) Nothing ran.", isError: true, receipt: result.receipt, rawOutput: result.rawOutput)
    }
    let reply = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    var head = "\(run.agent.title) · conversation \(conversation)"
    if result.timedOut { head += "\nStopped after \(Int(run.timeout)) seconds; the agent and everything it started were ended." }
    else if let code = result.exitCode, code != 0 { head += "\nThe agent ended with exit \(code)." }
    if let receipt = result.receipt { head += "\nreceipt: \(receipt)" }
    let body = reply.isEmpty ? "(The agent returned no text.)" : reply
    let tail = changes.map { "\n\n" + $0 } ?? ""
    let failed = result.timedOut || (result.exitCode ?? 1) != 0 || reply.isEmpty
    return GatewayToolOutput(text: head + "\n\n" + body + tail, isError: failed, exitCode: result.exitCode, timedOut: result.timedOut,
                             receipt: result.receipt, rawOutput: result.rawOutput, keep: .tail(24_000))
}

// MARK: agent_ask (reads only)

struct AgentAskTool: GatewayTool {
    let runner: GatewayAgentRunning
    let name = "agent_ask"
    let summary = "Asks a coding agent already signed in on this Mac a question about one registered folder. The agent may read files in that folder; it cannot edit files or run commands. Needs the owner's fingerprint the first time each agent is used on each folder in a session. The question and what the agent reads go to that agent's own model service; the answer comes back only to the phone."
    let toolClass = GatewayToolClass.agent
    var inputSchema: [String: Any] {
        agentSchema(["workspace": agentWorkspaceProperty,
                     "question": ["type": "string", "description": "What to ask about the folder."],
                     "agent": ["type": "string", "enum": GatewayAgentKind.allCases.map(\.rawValue), "description": "Default claude-code."],
                     "conversation": agentConversationProperty,
                     "timeout_seconds": agentTimeoutProperty],
                    required: ["workspace", "question"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let planned = try planAgentCall(arguments, promptKey: "question", mode: .plan, defaultAgent: .claudeCode, commands: [],
                                        runner: runner, environment: environment)
        let run = planned.run, runner = self.runner
        let preview = "Folder: \(run.workspace)\nAgent: \(run.agent.title), already signed in on this Mac.\n"
            + "It may read files in this folder. It cannot edit files or run commands.\n"
            + "Your question and the files it reads are sent to \(run.agent.title)'s own model service. The answer returns only to this phone.\n"
            + "More questions to \(run.agent.title) about this folder will not ask again in this session.\n\n"
            + "Question:\n\(run.prompt)"
        let shape = [run.workspace, run.agent.rawValue, "ask"]
        return GatewayToolPlan(toolClass: .agent, preview: preview, shape: shape,
                               binding: shape + [planned.promptDigest, run.conversation ?? "new", String(Int(run.timeout))]) { context in
            var started = run
            let conversation = run.conversation ?? UUID().uuidString.lowercased()
            started.conversation = conversation
            let result = await runner.run(started, onStart: context.onProcessStart)
            return agentOutput(result, run: started, conversation: conversation, changes: nil)
        }
    }
}

// MARK: agent_task (may edit files in the folder)

struct AgentTaskTool: GatewayTool {
    let runner: GatewayAgentRunning
    let name = "agent_task"
    let summary = "Gives a coding agent already signed in on this Mac a task in one registered folder. The agent may read and edit files in that folder and run the exact build or test commands listed in 'commands', each isolated. It cannot publish, deploy, push or use elevated rights. Needs the owner's fingerprint for every task; the owner is shown the exact task. Afterwards the reply lists which files were created, changed or removed."
    let toolClass = GatewayToolClass.agent
    var inputSchema: [String: Any] {
        agentSchema(["workspace": agentWorkspaceProperty,
                     "task": ["type": "string", "description": "What the agent should do in the folder."],
                     "commands": ["type": "array", "maxItems": AgentToolLimits.maxCommands, "items": ["type": "string"],
                                  "description": "Exact build or test commands the agent may run (for example \"swift test\"). Default: none."],
                     "agent": ["type": "string", "enum": GatewayAgentKind.allCases.map(\.rawValue), "description": "Default claude-code."],
                     "conversation": agentConversationProperty,
                     "timeout_seconds": agentTimeoutProperty],
                    required: ["workspace", "task"])
    }

    /// The same commands build_run accepts, by the same rules.
    static func validated(_ requested: [String]) throws -> [String] {
        guard requested.count <= AgentToolLimits.maxCommands else {
            throw GatewayToolRefusal("A task may name at most \(AgentToolLimits.maxCommands) commands; this one names \(requested.count). Nothing ran.")
        }
        var out: [String] = []
        for raw in requested {
            let command = raw.trimmingCharacters(in: .whitespaces)
            guard AgentSessionPolicy.defaultCommands.contains(where: { command == $0 || command.hasPrefix($0 + " ") }),
                  command.count <= 200, !command.contains(where: { ";&|`$<>()\n\\*\"'".contains($0) }),
                  AgentSessionPolicy.forbiddenWords.allSatisfy({ !command.lowercased().contains($0) }) else {
                throw GatewayToolRefusal("'\(command)' is not a build or test command an agent may run here. Nothing ran.")
            }
            if !out.contains(command) { out.append(command) }
        }
        return out
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let commands = try Self.validated((arguments["commands"] as? [String]) ?? [])
        let planned = try planAgentCall(arguments, promptKey: "task", mode: .build, defaultAgent: .claudeCode, commands: commands,
                                        runner: runner, environment: environment)
        let run = planned.run, runner = self.runner
        let commandLine = commands.isEmpty ? "It may not run any command." : "It may run only these commands, each isolated (no network, writes only inside this folder):\n"
            + commands.map { "  " + $0 }.joined(separator: "\n")
        let preview = "Folder: \(run.workspace)\nAgent: \(run.agent.title), already signed in on this Mac.\n"
            + "It may read and EDIT files in this folder. You are not shown each change beforehand; the reply lists every file it created, changed or removed.\n"
            + commandLine + "\n"
            + "It cannot publish, deploy, push or use elevated rights.\n"
            + "Your task and the files it reads are sent to \(run.agent.title)'s own model service. The reply returns only to this phone.\n"
            + "Stops after \(Int(run.timeout)) seconds.\n\n"
            + "Task:\n\(run.prompt)"
        // The task itself is part of the shape, so every distinct task asks again.
        let shape = [run.workspace, run.agent.rawValue, "task", planned.promptDigest] + commands
        return GatewayToolPlan(toolClass: .agent, preview: preview, shape: shape,
                               binding: shape + [run.conversation ?? "new", String(Int(run.timeout))]) { context in
            var started = run
            let conversation = run.conversation ?? UUID().uuidString.lowercased()
            started.conversation = conversation
            let before = GatewayFolderSnapshot.take(run.workspace)
            let result = await runner.run(started, onStart: context.onProcessStart)
            let changes = result.refused == nil ? GatewayFolderSnapshot.describe(from: before, to: GatewayFolderSnapshot.take(run.workspace)) : nil
            return agentOutput(result, run: started, conversation: conversation, changes: changes)
        }
    }
}

// MARK: What changed in the folder

/// Sizes and modification times of the files in a folder, so a task's reply can say what the agent
/// touched. It is an account for the owner, not a control: the folder boundary is the runner's job.
struct GatewayFolderSnapshot: Sendable {
    struct Entry: Equatable, Sendable { let size: Int; let modified: Date }
    var files: [String: Entry] = [:]
    /// True when the folder holds more files than are tracked; the account is then incomplete.
    var truncated = false

    static let limit = 20_000
    /// Folders that hold build output or repository internals, not the owner's source.
    static let skipped: Set<String> = [".git", ".build", "node_modules", "DerivedData", "Pods", ".swiftpm", "build", "dist"]

    static func take(_ root: String) -> GatewayFolderSnapshot {
        var snapshot = GatewayFolderSnapshot()
        let rootURL = URL(fileURLWithPath: root)
        guard let walker = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                                                         options: [], errorHandler: { _, _ in true }) else { return snapshot }
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) { walker.skipDescendants(); continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            if snapshot.files.count >= limit { snapshot.truncated = true; break }
            let path = url.path
            let shown = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
            snapshot.files[shown] = Entry(size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast)
        }
        return snapshot
    }

    static func describe(from before: GatewayFolderSnapshot, to after: GatewayFolderSnapshot, maxShown: Int = 40) -> String {
        let created = after.files.keys.filter { before.files[$0] == nil }.sorted()
        let removed = before.files.keys.filter { after.files[$0] == nil }.sorted()
        let changed = after.files.filter { key, entry in before.files[key].map { $0 != entry } ?? false }.keys.sorted()
        let note = before.truncated || after.truncated
            ? "\n(This folder holds more than \(limit) files; files beyond that were not compared.)" : ""
        guard !(created.isEmpty && removed.isEmpty && changed.isEmpty) else {
            return "FILES: nothing in the folder was created, changed or removed." + note
        }
        func list(_ title: String, _ items: [String]) -> String? {
            guard !items.isEmpty else { return nil }
            let shown = items.prefix(maxShown).map { "  " + $0 }.joined(separator: "\n")
            let more = items.count > maxShown ? "\n  … \(items.count - maxShown) more" : ""
            return "\(title) (\(items.count)):\n" + shown + more
        }
        let parts = [list("CREATED", created), list("CHANGED", changed), list("REMOVED", removed)].compactMap { $0 }
        return "FILES\n" + parts.joined(separator: "\n") + note
    }
}
