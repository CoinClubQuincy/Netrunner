import Foundation
import NetRunnerIsolation

// The tools the Gateway offers over MCP. Each one only plans: it checks its arguments against the
// registered folders and the protected paths and states exactly what it would do. Whether it runs
// now or waits for the owner's fingerprint is GatewayToolPolicy's decision, not the tool's.

enum GatewayTools {
    /// Terminal, file, build and status tools. Agent sessions and screen control are added by the
    /// gateway when their backends are available.
    static func standard() -> [GatewayTool] {
        [MacStatusTool(), WorkspaceListTool(), WorkspaceRegisterTool(), WorkspaceUnregisterTool(),
         FilesListTool(), FilesReadTool(), FilesWriteTool(), BuildRunTool(), ShellRunTool(), SimulatorListTool()]
    }
}

// MARK: Argument helpers

private func requiredString(_ args: [String: Any], _ key: String) throws -> String {
    guard let value = args[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw GatewayToolRefusal("'\(key)' is required. Nothing ran.")
    }
    return value
}

private func schema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
}

private let workspaceProperty: [String: Any] =
    ["type": "string", "description": "Full path of a registered folder (see workspace_list)."]

private func prettyJSON(_ object: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
}

// MARK: Status (observe)

struct MacStatusTool: GatewayTool {
    let name = "mac_status"
    let summary = "This Mac's condition: system version, uptime, memory, free disk, heat and power state, whether Xcode is present, and how many folders are registered. Reads only."
    let toolClass = GatewayToolClass.observe
    var inputSchema: [String: Any] { schema([:]) }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let home = environment.home, developerDir = environment.developerDir, registry = environment.registry
        return GatewayToolPlan(toolClass: .observe, preview: "Read this Mac's status.", shape: [], binding: []) { _ in
            let info = ProcessInfo.processInfo
            var out: [String: Any] = [
                "system": info.operatingSystemVersionString,
                "uptime_hours": (info.systemUptime / 360).rounded() / 10,
                "memory_gb": Double(info.physicalMemory) / 1_073_741_824,
                "processors": info.activeProcessorCount,
                "low_power_mode": info.isLowPowerModeEnabled,
                "registered_folders": registry.all().count,
            ]
            switch info.thermalState {
            case .nominal: out["heat"] = "normal"
            case .fair: out["heat"] = "warm"
            case .serious: out["heat"] = "hot"
            case .critical: out["heat"] = "critical"
            @unknown default: out["heat"] = "unknown"
            }
            if let values = try? URL(fileURLWithPath: home).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
                if let free = values.volumeAvailableCapacityForImportantUsage { out["disk_free_gb"] = (Double(free) / 1e8).rounded() / 10 }
                if let total = values.volumeTotalCapacity { out["disk_total_gb"] = (Double(total) / 1e8).rounded() / 10 }
            }
            out["xcode"] = developerDir.map { FileManager.default.fileExists(atPath: $0) } ?? false
            return GatewayToolOutput(text: prettyJSON(out))
        }
    }
}

// MARK: Folders

struct WorkspaceListTool: GatewayTool {
    let name = "workspace_list"
    let summary = "The folders the owner registered for tools on this Mac. Reads only."
    let toolClass = GatewayToolClass.observe
    var inputSchema: [String: Any] { schema([:]) }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let registry = environment.registry
        return GatewayToolPlan(toolClass: .observe, preview: "List the registered folders.", shape: [], binding: []) { _ in
            let list = registry.all()
            guard !list.isEmpty else {
                return GatewayToolOutput(text: "No folder is registered on this Mac yet. Ask the owner which project folder to register, then call workspace_register.")
            }
            return GatewayToolOutput(text: list.map(\.path).joined(separator: "\n"))
        }
    }
}

struct WorkspaceRegisterTool: GatewayTool {
    let name = "workspace_register"
    let summary = "Asks the owner to register one project folder for tools. Needs the owner's fingerprint every time. Credential folders, personal folders and folders that hold several projects cannot be registered."
    let toolClass = GatewayToolClass.registerFolder
    var inputSchema: [String: Any] {
        schema(["path": ["type": "string", "description": "Full path of one project folder inside the home folder."]], required: ["path"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let requested = try requiredString(arguments, "path")
        let real: String
        do { real = try environment.registry.validateForRegistration(requested) }
        catch { throw GatewayToolRefusal("\(error)") }
        let registry = environment.registry, clock = environment.clock
        let preview = "Folder: \(real)\nTools will be able to read files in it without asking, and to build, edit files and run commands in it with your fingerprint. Nothing outside it becomes available."
        return GatewayToolPlan(toolClass: .registerFolder, preview: preview, shape: [real], binding: [real]) { context in
            registry.add(real, by: context.deviceName, now: clock())
            return GatewayToolOutput(text: "Registered \(real).")
        }
    }
}

struct WorkspaceUnregisterTool: GatewayTool {
    let name = "workspace_unregister"
    let summary = "Removes a folder from the registered list, so tools can no longer use it. Deletes nothing on disk. Runs without a prompt because it only takes access away."
    let toolClass = GatewayToolClass.observe
    var inputSchema: [String: Any] { schema(["path": workspaceProperty], required: ["path"]) }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let requested = try requiredString(arguments, "path")
        let registry = environment.registry
        return GatewayToolPlan(toolClass: .observe, preview: "Stop using \(requested).", shape: [], binding: []) { _ in
            registry.remove(requested)
                ? GatewayToolOutput(text: "\(requested) is no longer registered. Nothing on disk was changed.")
                : GatewayToolOutput(text: "\(requested) was not registered. Nothing was changed.", isError: true)
        }
    }
}

// MARK: Files

private func resolveInWorkspace(_ arguments: [String: Any], pathKey: String, defaultPath: String? = nil,
                                environment: GatewayToolEnvironment) throws -> (workspace: String, path: String, shown: String) {
    let requestedWorkspace = try requiredString(arguments, "workspace")
    let requestedPath = (arguments[pathKey] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultPath
    guard let requestedPath else { throw GatewayToolRefusal("'\(pathKey)' is required. Nothing ran.") }
    do {
        let workspace = try environment.registry.workspace(requestedWorkspace)
        let path = try environment.registry.resolve(requestedPath, in: workspace)
        let shown = path == workspace ? "." : String(path.dropFirst(workspace.count + 1))
        return (workspace, path, shown)
    } catch { throw GatewayToolRefusal("\(error)") }
}

struct FilesListTool: GatewayTool {
    let name = "files_list"
    let summary = "Lists one folder inside a registered folder: names, kinds and sizes. Reads only."
    let toolClass = GatewayToolClass.workspaceRead
    var inputSchema: [String: Any] {
        schema(["workspace": workspaceProperty,
                "path": ["type": "string", "description": "Folder to list, relative to the registered folder. Default: the registered folder itself."]],
               required: ["workspace"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let (_, path, shown) = try resolveInWorkspace(arguments, pathKey: "path", defaultPath: ".", environment: environment)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw GatewayToolRefusal("'\(shown)' is not a folder in the registered folder. Nothing ran.")
        }
        return GatewayToolPlan(toolClass: .workspaceRead, preview: "List \(path).", shape: [], binding: []) { _ in
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
            var lines: [String] = []
            for name in names.prefix(500) {
                let attributes = try? FileManager.default.attributesOfItem(atPath: path + "/" + name)
                let type = attributes?[.type] as? FileAttributeType
                let kind = type == .typeDirectory ? "folder" : (type == .typeSymbolicLink ? "link" : "file")
                let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
                let note = name == ".git" || GatewayProtectedPaths.isSecretName(name) ? "  (not available to tools)" : ""
                lines.append(kind == "file" ? "\(name)  \(size) bytes\(note)" : "\(name)/  \(kind)\(note)")
            }
            if names.count > 500 { lines.append("… \(names.count - 500) more not shown") }
            return GatewayToolOutput(text: lines.isEmpty ? "(empty folder)" : lines.joined(separator: "\n"), keep: .head(60_000))
        }
    }
}

struct FilesReadTool: GatewayTool {
    let name = "files_read"
    let summary = "Reads a text file inside a registered folder. Files that normally hold secrets are refused, and anything that looks like a secret in the text is removed before it is returned. Reads only."
    let toolClass = GatewayToolClass.workspaceRead
    static let defaultBytes = 100_000
    static let maxBytes = 400_000
    var inputSchema: [String: Any] {
        schema(["workspace": workspaceProperty,
                "path": ["type": "string", "description": "File to read, relative to the registered folder."],
                "offset": ["type": "integer", "minimum": 0, "description": "Byte to start at. Default 0."],
                "max_bytes": ["type": "integer", "minimum": 1, "maximum": Self.maxBytes, "description": "Most bytes to return. Default \(Self.defaultBytes)."]],
               required: ["workspace", "path"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let (_, path, shown) = try resolveInWorkspace(arguments, pathKey: "path", environment: environment)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            throw GatewayToolRefusal("'\(shown)' is not a file in the registered folder. Nothing ran.")
        }
        let offset = max(0, (arguments["offset"] as? Int) ?? 0)
        let limit = min(Self.maxBytes, max(1, (arguments["max_bytes"] as? Int) ?? Self.defaultBytes))
        return GatewayToolPlan(toolClass: .workspaceRead, preview: "Read \(path).", shape: [], binding: []) { _ in
            guard let handle = FileHandle(forReadingAtPath: path) else {
                return GatewayToolOutput(text: "'\(shown)' could not be opened.", isError: true)
            }
            defer { try? handle.close() }
            let total = (try? handle.seekToEnd()) ?? 0
            guard UInt64(offset) <= total else {
                return GatewayToolOutput(text: "'\(shown)' has \(total) bytes; offset \(offset) is past the end.", isError: true)
            }
            try? handle.seek(toOffset: UInt64(offset))
            var data = (try? handle.read(upToCount: limit)) ?? Data()
            // A cut in the middle of a character is not a reason to call the file binary.
            var text = String(data: data, encoding: .utf8)
            var trimmed = 0
            while text == nil, trimmed < 3, !data.isEmpty { data.removeLast(); trimmed += 1; text = String(data: data, encoding: .utf8) }
            guard let text, !data.contains(0) else {
                return GatewayToolOutput(text: "'\(shown)' is not a text file (\(total) bytes). It was not returned.", isError: true)
            }
            let end = offset + data.count
            let header = "\(shown): bytes \(offset)–\(end) of \(total)" + (UInt64(end) < total ? " (more remains; read again with offset \(end))" : "")
            return GatewayToolOutput(text: header + "\n\n" + text, rawOutput: data, keep: .head(Self.maxBytes + 400))
        }
    }
}

enum GatewayDiff {
    private static func clip(_ line: String) -> String { line.count > 160 ? String(line.prefix(160)) + "…" : line }

    /// A bounded, readable account of how `new` differs from `old` (nil = the file does not exist).
    static func preview(path: String, old: String?, new: String, maxChanged: Int = 40) -> String {
        let after = new.components(separatedBy: "\n")
        guard let old else {
            let shown = after.prefix(maxChanged).map { "+ " + clip($0) }.joined(separator: "\n")
            let more = after.count > maxChanged ? "\n… \(after.count - maxChanged) more lines" : ""
            return "NEW FILE \(path) (\(after.count) lines, \(new.utf8.count) bytes)\n" + shown + more
        }
        let before = old.components(separatedBy: "\n")
        guard before.count <= 4000, after.count <= 4000 else {
            return "CHANGE \(path): \(before.count) lines → \(after.count) lines, \(old.utf8.count) → \(new.utf8.count) bytes (too large to show line by line)"
        }
        var rows: [(order: Int, text: String)] = []
        var removed = 0, added = 0
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, let element, _):
                removed += 1; rows.append((offset * 2, "- \(offset + 1): " + clip(element)))
            case .insert(let offset, let element, _):
                added += 1; rows.append((offset * 2 + 1, "+ \(offset + 1): " + clip(element)))
            }
        }
        rows.sort { $0.order < $1.order }
        let shown = rows.prefix(maxChanged).map(\.text).joined(separator: "\n")
        let more = rows.count > maxChanged ? "\n… \(rows.count - maxChanged) more changed lines" : ""
        return "CHANGE \(path): \(removed) lines removed, \(added) added\n" + shown + more
    }
}

struct FilesWriteTool: GatewayTool {
    let name = "files_write"
    let summary = "Creates or replaces text files inside a registered folder, as one batch. Needs the owner's fingerprint for every batch; the owner is shown what changes in each file. If a file changes after the preview, the batch is refused. Files that normally hold secrets and repository internals cannot be written."
    let toolClass = GatewayToolClass.workspaceWrite
    static let maxFiles = 20
    static let maxBytes = 512_000
    var inputSchema: [String: Any] {
        schema(["workspace": workspaceProperty,
                "edits": ["type": "array", "minItems": 1, "maxItems": Self.maxFiles,
                          "items": ["type": "object",
                                    "properties": ["path": ["type": "string", "description": "File path relative to the registered folder."],
                                                   "content": ["type": "string", "description": "The complete new text of the file."]],
                                    "required": ["path", "content"]]]],
               required: ["workspace", "edits"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let requestedWorkspace = try requiredString(arguments, "workspace")
        guard let edits = arguments["edits"] as? [[String: Any]], !edits.isEmpty else {
            throw GatewayToolRefusal("'edits' needs at least one file. Nothing ran.")
        }
        guard edits.count <= Self.maxFiles else {
            throw GatewayToolRefusal("A batch holds at most \(Self.maxFiles) files; this one has \(edits.count). Nothing ran.")
        }
        let workspace: String
        do { workspace = try environment.registry.workspace(requestedWorkspace) } catch { throw GatewayToolRefusal("\(error)") }
        var writes: [(path: String, content: String)] = []
        var previews: [String] = []
        var binding = [workspace]
        var seen = Set<String>()
        for edit in edits {
            guard let requested = edit["path"] as? String, !requested.isEmpty, let content = edit["content"] as? String else {
                throw GatewayToolRefusal("Every edit needs a 'path' and its full new 'content'. Nothing ran.")
            }
            guard content.utf8.count <= Self.maxBytes else {
                throw GatewayToolRefusal("'\(requested)' is larger than \(Self.maxBytes) bytes. Nothing ran.")
            }
            let path: String
            do { path = try environment.registry.resolve(requested, in: workspace) } catch { throw GatewayToolRefusal("\(error)") }
            guard path != workspace, seen.insert(path).inserted else {
                throw GatewayToolRefusal("'\(requested)' appears twice or is not a file path. Nothing ran.")
            }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            guard !(exists && isDir.boolValue) else { throw GatewayToolRefusal("'\(requested)' is a folder. Nothing ran.") }
            var old: String? = nil
            var oldHash = "absent"
            if exists {
                guard let data = FileManager.default.contents(atPath: path) else {
                    throw GatewayToolRefusal("'\(requested)' could not be read. Nothing ran.")
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw GatewayToolRefusal("'\(requested)' is not a text file, so it is not replaced. Nothing ran.")
                }
                old = text
                oldHash = GatewayActionDigest.sha256(data)
            }
            guard old != content else { throw GatewayToolRefusal("'\(requested)' already has exactly this content. Nothing ran.") }
            let shown = String(path.dropFirst(workspace.count + 1))
            previews.append(GatewayDiff.preview(path: shown, old: old, new: content))
            binding += [path, oldHash, GatewayActionDigest.sha256(Data(content.utf8))]
            writes.append((path, content))
        }
        let preview = "Folder: \(workspace)\n\(writes.count) file\(writes.count == 1 ? "" : "s") in this batch.\n\n" + previews.joined(separator: "\n\n")
        let planned = writes.map { [$0.path, $0.content] }
        return GatewayToolPlan(toolClass: .workspaceWrite, preview: preview, shape: [workspace], binding: binding) { _ in
            var done: [String] = []
            for pair in planned {
                let path = pair[0], content = pair[1]
                do {
                    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try Data(content.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
                    done.append(String(path.dropFirst(workspace.count + 1)))
                } catch {
                    let finished = done.isEmpty ? "none" : done.joined(separator: ", ")
                    return GatewayToolOutput(text: "Stopped at '\(path)': it could not be written. Written before the stop: \(finished). The rest of the batch was not written.", isError: true)
                }
            }
            return GatewayToolOutput(text: "Wrote \(done.count) file\(done.count == 1 ? "" : "s"): " + done.joined(separator: ", "))
        }
    }
}

// MARK: Build and terminal

struct BuildRunTool: GatewayTool {
    let name = "build_run"
    let summary = "Runs one build, test or simulator command in a registered folder, isolated: no shell, no network, toolchain programs only, writes only inside the folder. Needs the owner's fingerprint the first time each exact command runs in a session. Commands it accepts start with: " + BuildRunTool.prefixes.joined(separator: "; ") + "."
    let toolClass = GatewayToolClass.build
    /// Build and test commands the owner's policy already names, plus simulator control that changes
    /// no simulator's contents (erase and delete are not offered here).
    static let prefixes = AgentSessionPolicy.defaultCommands + [
        "xcrun simctl list", "xcrun simctl boot", "xcrun simctl shutdown", "xcrun simctl install",
        "xcrun simctl launch", "xcrun simctl terminate", "xcrun simctl io",
    ]
    var inputSchema: [String: Any] {
        schema(["workspace": workspaceProperty,
                "command": ["type": "string", "description": "The exact command, with no shell syntax (no pipes, quotes or redirection)."]],
               required: ["workspace", "command"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let requestedWorkspace = try requiredString(arguments, "workspace")
        let command = try requiredString(arguments, "command").trimmingCharacters(in: .whitespaces)
        let workspace: String
        do { workspace = try environment.registry.workspace(requestedWorkspace) } catch { throw GatewayToolRefusal("\(error)") }
        guard Self.prefixes.contains(where: { command == $0 || command.hasPrefix($0 + " ") }) else {
            throw GatewayToolRefusal("'\(command)' is not a build, test or simulator command this tool accepts. Use shell_run for anything else (it asks the owner every time). Nothing ran.")
        }
        guard command.count <= 400, AgentSessionPolicy.forbiddenWords.allSatisfy({ !command.lowercased().contains($0) }) else {
            throw GatewayToolRefusal("'\(command)' names something a build may not do (publishing, deploying, elevated rights, network transfer). Nothing ran.")
        }
        let worker = BuildWorker(config: BuildWorkerConfig(workspace: workspace, granted: [command], receiptsDir: environment.receiptsDir,
                                                           developerDir: environment.developerDir))
        do { _ = try worker.authorize(command) } catch { throw GatewayToolRefusal("\(error) Nothing ran.") }
        let commands = environment.commands, receipts = environment.receiptsDir, developerDir = environment.developerDir
        let preview = "Folder: \(workspace)\nCommand: \(command)\nIsolated: no shell, no network, writes only inside this folder.\nThis exact command will not ask again in this session."
        return GatewayToolPlan(toolClass: .build, preview: preview, shape: [workspace, command], binding: [workspace, command]) { context in
            let (receipt, output) = await commands.runBuild(workspace: workspace, command: command, receiptsDir: receipts,
                                                            developerDir: developerDir, onStart: context.onProcessStart)
            return commandOutput(receipt: receipt, output: output)
        }
    }
}

private func commandOutput(receipt: BuildReceipt, output: Data) -> GatewayToolOutput {
    let text = String(decoding: output, as: UTF8.self)
    if let refused = receipt.refused {
        return GatewayToolOutput(text: "REFUSED: \(refused)\nreceipt: \(receipt.id)", isError: true, receipt: receipt.id, rawOutput: output)
    }
    let head = "exit \(receipt.exitCode.map(String.init) ?? "?")" + (receipt.timedOut ? " (timed out; the whole process group was ended)" : "")
        + "\nreceipt: \(receipt.id)\n\n"
    return GatewayToolOutput(text: head + text, isError: receipt.timedOut || receipt.exitCode != 0, exitCode: receipt.exitCode,
                             timedOut: receipt.timedOut, receipt: receipt.id, rawOutput: output, keep: .tail(12_000 + head.count))
}

struct ShellRunTool: GatewayTool {
    let name = "shell_run"
    let summary = "Runs one terminal command in a registered folder. Needs the owner's fingerprint for every command; the owner is shown the exact command. It runs isolated: writes only inside the folder, credential and personal folders unreadable, no elevated rights, and no network unless 'network' is true (which the owner is told, and which is never retried automatically)."
    let toolClass = GatewayToolClass.shell
    static let defaultTimeout = 120
    static let maxTimeout = 900
    /// Never run, whatever the owner is shown: elevated rights and the system's service manager.
    static let refusedWords: Set<String> = ["sudo", "su", "doas", "launchctl", "csrutil", "spctl", "tccutil"]
    var inputSchema: [String: Any] {
        schema(["workspace": workspaceProperty,
                "command": ["type": "string", "description": "The command line, exactly as it should run."],
                "network": ["type": "boolean", "description": "True only if the command must reach the network. Default false."],
                "timeout_seconds": ["type": "integer", "minimum": 5, "maximum": Self.maxTimeout, "description": "Default \(Self.defaultTimeout)."]],
               required: ["workspace", "command"])
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let requestedWorkspace = try requiredString(arguments, "workspace")
        let command = try requiredString(arguments, "command")
        guard command.utf8.count <= 4000, !command.contains("\0") else {
            throw GatewayToolRefusal("The command is too long (over 4000 bytes) or holds a NUL byte. Nothing ran.")
        }
        let workspace: String
        do { workspace = try environment.registry.workspace(requestedWorkspace) } catch { throw GatewayToolRefusal("\(error)") }
        let words = command.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).map { $0.lowercased() }
        if let word = words.first(where: Self.refusedWords.contains) {
            throw GatewayToolRefusal("'\(word)' is never run by this tool (elevated rights and system services stay with the owner). Nothing ran.")
        }
        let network = (arguments["network"] as? Bool) ?? false
        let timeout = min(Self.maxTimeout, max(5, (arguments["timeout_seconds"] as? Int) ?? Self.defaultTimeout))
        let toolClass: GatewayToolClass = network ? .externalEffect : .shell
        let commands = environment.commands, receipts = environment.receiptsDir, home = environment.home, developerDir = environment.developerDir
        let preview = "Folder: \(workspace)\nCommand:\n\(command)\n"
            + (network ? "Network: ON. This command can send data off this Mac. It is not retried automatically."
                       : "Network: off.")
            + "\nIsolated: writes only inside this folder; credential and personal folders cannot be read. Stops after \(timeout) seconds."
        let binding = [workspace, command, network ? "network" : "offline", String(timeout)]
        return GatewayToolPlan(toolClass: toolClass, preview: preview, shape: binding, binding: binding) { context in
            let request = IsolatedCommandRequest(argv: ["/bin/zsh", "-f", "-c", command], display: command, workspace: workspace,
                                                 receiptsDir: receipts, allowNetwork: network, timeout: TimeInterval(timeout),
                                                 home: home, developerDir: developerDir,
                                                 extraPath: ["/opt/homebrew/bin", "/usr/local/bin"])
            let (receipt, output) = await commands.run(request, onStart: context.onProcessStart)
            return commandOutput(receipt: receipt, output: output)
        }
    }
}

struct SimulatorListTool: GatewayTool {
    let name = "simulator_list"
    let summary = "The iOS simulators on this Mac: name, identifier, state and system version. Reads only."
    let toolClass = GatewayToolClass.observe
    var inputSchema: [String: Any] { schema([:]) }

    /// "name | identifier | state | system" lines from `simctl list devices --json`.
    static func summarize(_ json: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let devices = root["devices"] as? [String: [[String: Any]]] else { return nil }
        var lines: [String] = []
        for runtime in devices.keys.sorted() {
            let system = runtime.components(separatedBy: "SimRuntime.").last?.replacingOccurrences(of: "-", with: ".") ?? runtime
            for device in devices[runtime] ?? [] where (device["isAvailable"] as? Bool) != false {
                lines.append("\(device["name"] as? String ?? "?") | \(device["udid"] as? String ?? "?") | \(device["state"] as? String ?? "?") | \(system)")
            }
        }
        return lines.isEmpty ? "No simulator is available on this Mac." : lines.joined(separator: "\n")
    }

    func plan(_ arguments: [String: Any], environment: GatewayToolEnvironment) throws -> GatewayToolPlan {
        let commands = environment.commands, receipts = environment.receiptsDir, home = environment.home, developerDir = environment.developerDir
        return GatewayToolPlan(toolClass: .observe, preview: "List the simulators.", shape: [], binding: []) { context in
            let scratch = (NSTemporaryDirectory() as NSString).appendingPathComponent("netrunner-gateway-scratch")
            try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
            let request = IsolatedCommandRequest(argv: ["/usr/bin/xcrun", "simctl", "list", "devices", "--json"],
                                                 display: "xcrun simctl list devices --json", workspace: scratch,
                                                 receiptsDir: receipts, timeout: 60, home: home, developerDir: developerDir)
            let (receipt, output) = await commands.run(request, onStart: context.onProcessStart)
            guard receipt.refused == nil, receipt.exitCode == 0, let summary = Self.summarize(output) else {
                return GatewayToolOutput(text: "The simulator list could not be read (exit \(receipt.exitCode.map(String.init) ?? "?")).\n"
                                         + String(decoding: output.suffix(2000), as: UTF8.self), isError: true, exitCode: receipt.exitCode,
                                         receipt: receipt.id, rawOutput: output)
            }
            return GatewayToolOutput(text: summary, exitCode: 0, receipt: receipt.id, rawOutput: output, keep: .head(40_000))
        }
    }
}
