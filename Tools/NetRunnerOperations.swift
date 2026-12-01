import Foundation
import Network
import SwiftUI
import UserNotifications

// Passive path inspection; no packet capture, port scanning or reachability probes.
enum NetRunnerLocalDiagnostics {
    static func path() async -> [String: Any] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "netrunner.path.snapshot")
            let monitor = NWPathMonitor()
            var finished = false
            func finish(_ value: [String: Any]) {
                guard !finished else { return }
                finished = true
                monitor.cancel()
                continuation.resume(returning: value)
            }
            monitor.pathUpdateHandler = { path in
                var interfaces: [String] = []
                for (type, name) in [(NWInterface.InterfaceType.wifi, "wifi"), (.cellular, "cellular"),
                                     (.wiredEthernet, "ethernet"), (.loopback, "loopback"), (.other, "other")] {
                    if path.usesInterfaceType(type) { interfaces.append(name) }
                }
                let status: String
                switch path.status {
                case .satisfied: status = "satisfied"
                case .unsatisfied: status = "unsatisfied"
                case .requiresConnection: status = "requires_connection"
                @unknown default: status = "unknown"
                }
                finish(["status": status, "interfaces": interfaces, "expensive": path.isExpensive,
                        "constrained": path.isConstrained, "ipv4": path.supportsIPv4,
                        "ipv6": path.supportsIPv6, "dns": path.supportsDNS,
                        "note": "OS path state, not verified internet or Arc reachability."])
            }
            queue.asyncAfter(deadline: .now() + 2) { finish(["status": "unknown", "note": "Path monitor timed out."]) }
            monitor.start(queue: queue)
        }
    }

    static func snapshot() async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: await path(), options: [.sortedKeys])
        return successPayload(result: String(decoding: data, as: UTF8.self))
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "device-network-path", description: "Read passive iOS network connection state without sending probes.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                try await snapshot()
            }))
        registry.register(RegisteredTool(name: "device-notification-status", description: "Read notification authorization status for this app.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                return successPayload(result: "NetRunner notification authorization: \(settings.authorizationStatus.rawValue). 0=not determined, 1=denied, 2=authorized, 3=provisional, 4=ephemeral.")
            }))
        registry.register(RegisteredTool(name: "device-local-clock", description: "Read the phone's local clock and time zone.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let now = Date()
                let formatter = ISO8601DateFormatter()
                formatter.timeZone = .current
                return successPayload(result: formatter.string(from: now) + " [" + TimeZone.current.identifier + "]")
            }))
    }
}

// An explicit, narrow workflow engine. No free-form commands or automatic execution
// of text extracted from files or returned by an external service.
struct NetRunnerWorkflow: Codable, Identifiable {
    let id: String
    let kind: String
    let created: Date
    var updated: Date
    var next: Int
    var state: String
    var results: [String]
}

enum NetRunnerWorkflowError: LocalizedError {
    case invalid, missing, busy, limit
    var errorDescription: String? {
        switch self {
        case .invalid: return "Unsupported workflow or workflow state."
        case .missing: return "Workflow not found."
        case .busy: return "A workflow step is already running."
        case .limit: return "Workflow storage limit reached. Remove finished workflows in settings."
        }
    }
}

actor NetRunnerWorkflows {
    static let shared = NetRunnerWorkflows()
    static let presets = ["local-inventory", "local-file-integrity"]
    private var active = Set<String>()

    private func file() throws -> URL {
        var dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerWorkflows", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir.appendingPathComponent("workflows.json")
    }

    private func read() throws -> [NetRunnerWorkflow] {
        let url = try file()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var rows = try JSONDecoder().decode([NetRunnerWorkflow].self, from: Data(contentsOf: url))
        for index in rows.indices where rows[index].state == "running" && !active.contains(rows[index].id) {
            rows[index].state = "interrupted"
        }
        return rows
    }

    private func write(_ rows: [NetRunnerWorkflow]) throws {
        try JSONEncoder().encode(rows).write(to: file(), options: [.atomic, .completeFileProtection])
    }

    func list() throws -> [NetRunnerWorkflow] { try read() }

    func create(_ kind: String) throws -> NetRunnerWorkflow {
        guard Self.presets.contains(kind) else { throw NetRunnerWorkflowError.invalid }
        var rows = try read()
        guard rows.count < 24 else { throw NetRunnerWorkflowError.limit }
        let now = Date()
        let row = NetRunnerWorkflow(id: UUID().uuidString.lowercased(), kind: kind, created: now,
                                    updated: now, next: 0, state: "ready", results: [])
        rows.append(row)
        try write(rows)
        return row
    }

    func advance(_ id: String) async throws -> NetRunnerWorkflow {
        try await StellaAppLock.requireUnlocked()
        guard active.isEmpty else { throw NetRunnerWorkflowError.busy }
        var rows = try read()
        guard let index = rows.firstIndex(where: { $0.id == id }) else { throw NetRunnerWorkflowError.missing }
        var row = rows[index]
        guard ["ready", "interrupted", "failed"].contains(row.state), (0..<3).contains(row.next),
              row.results.count == row.next, Self.presets.contains(row.kind) else { throw NetRunnerWorkflowError.invalid }
        row.state = "running"
        row.updated = Date()
        rows[index] = row
        try write(rows)
        active.insert(id)
        defer { active.remove(id) }

        do {
            let value: String
            switch (row.kind, row.next) {
            case ("local-inventory", 0):
                value = "OS: " + ProcessInfo.processInfo.operatingSystemVersionString
                    + "; memory bytes: " + String(ProcessInfo.processInfo.physicalMemory)
            case ("local-inventory", 1):
                value = try await NetRunnerLocalDiagnostics.snapshot()
            case ("local-inventory", 2):
                value = "Workspace file count (bounded): " + String(try await NetRunnerWorkspace.shared.list().count)
            case ("local-file-integrity", 0):
                let names = try await NetRunnerWorkspace.shared.list()
                let selected = Array(names.prefix(20))
                value = try Self.encodeNames(selected)
            case ("local-file-integrity", 1):
                let names = try Self.decodeNames(row.results[0])
                var hashes: [String] = []
                for name in names {
                    try Task.checkCancellation()
                    let hash = try await NetRunnerWorkspace.shared.checksum(name)
                    hashes.append(name + ": " + hash)
                }
                value = hashes.joined(separator: "\n")
            case ("local-file-integrity", 2):
                let names = try Self.decodeNames(row.results[0])
                let current = Array((try await NetRunnerWorkspace.shared.list()).prefix(20))
                value = names == current ? "Selected names unchanged at final listing; contents were hashed at step 2, not continuously monitored."
                                         : "Selected names changed during workflow; integrity snapshot is not consistent."
            default: throw NetRunnerWorkflowError.invalid
            }
            try Task.checkCancellation()
            row.results.append(String(value.prefix(12000)))
            row.next += 1
            row.state = row.next == 3 ? "completed" : "ready"
        } catch {
            row.state = "failed"
        }
        row.updated = Date()
        // Re-read after actor suspension so an unrelated UI operation is not lost.
        var latest = try read()
        guard let position = latest.firstIndex(where: { $0.id == id }) else { throw NetRunnerWorkflowError.missing }
        latest[position] = row
        try write(latest)
        return row
    }

    private static func encodeNames(_ names: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
    }

    private static func decodeNames(_ text: String) throws -> [String] {
        let names = try JSONDecoder().decode([String].self, from: Data(text.utf8))
        guard names.count <= 20 else { throw NetRunnerWorkflowError.invalid }
        return names
    }

    func report(_ id: String) async throws -> String {
        guard let row = try read().first(where: { $0.id == id }), row.state == "completed" else {
            throw NetRunnerWorkflowError.invalid
        }
        let title = "NetRunner " + row.kind + " report\nWorkflow: " + row.id
        let content = title + "\n" + row.results.enumerated().map { "Step \($0.offset + 1):\n" + $0.element }.joined(separator: "\n\n")
        return try await NetRunnerWorkspace.shared.create("report-" + row.id + ".txt", text: content)
    }

    func remove(_ id: String) throws {
        guard !active.contains(id) else { throw NetRunnerWorkflowError.busy }
        try write(read().filter { $0.id != id })
    }
}

enum NetRunnerWorkflowTools {
    private static func payload(_ row: NetRunnerWorkflow) throws -> String {
        successPayload(result: String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
    }
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "workflow-list", description: "List saved local workflows, their IDs, and current state.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let rows = try await NetRunnerWorkflows.shared.list()
                return successPayload(result: rows.map { $0.id + " " + $0.kind + " " + $0.state + " step " + String($0.next) + "/3" }.joined(separator: "\n"))
            }))
        registry.register(RegisteredTool(name: "workflow-create", description: "Create a local inventory or local file integrity workflow.",
            parameters: "kind: local-inventory or local-file-integrity", requiredParameters: ["kind"], skipFollowUp: true, execute: { args in
                guard let kind = args["kind"] as? String, args.count == 1 else { throw NetRunnerWorkflowError.invalid }
                return try await payload(NetRunnerWorkflows.shared.create(kind))
            }))
        registry.register(RegisteredTool(name: "workflow-step", description: "Advance one step in a saved local workflow. No automatic retries.",
            parameters: "id: exact workflow ID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard let id = args["id"] as? String, args.count == 1 else { throw NetRunnerWorkflowError.invalid }
                return try await payload(NetRunnerWorkflows.shared.advance(id))
            }))
        registry.register(RegisteredTool(name: "workflow-report", description: "Save a completed local workflow report in the offline workspace.",
            parameters: "id: exact workflow ID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard let id = args["id"] as? String, args.count == 1 else { throw NetRunnerWorkflowError.invalid }
                let name = try await NetRunnerWorkflows.shared.report(id)
                return successPayload(result: "Created local report: " + name)
            }))
    }
}

struct NetRunnerOperationsSettings: View {
    @State private var workflows: [NetRunnerWorkflow] = []
    @State private var journal: [NetRunnerJournalEntry] = []
    @State private var message = ""
    @State private var removal: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Operations dashboard").font(.headline)
            Button("Refresh local records") { Task { await refresh() } }
            Button("Read network path") {
                Task { do { message = try await NetRunnerLocalDiagnostics.snapshot() }
                       catch { message = error.localizedDescription } }
            }
            Text("Saved local workflows").font(.subheadline)
            ForEach(workflows) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.kind)
                        Text(row.state + " · " + String(row.next) + "/3").font(.caption)
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { removal = row.id }
                }
            }
            Text("Operations Journal").font(.subheadline)
            ForEach(journal.suffix(15).reversed()) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.capability).font(.subheadline).foregroundStyle(Theme.textPrimary)
                    Text(row.outcome + " · " + row.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    if let receipt = row.receipt {
                        Text(receipt).font(.caption2).foregroundStyle(Theme.textTertiary).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
            if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
        }
        .task { await refresh() }
        .confirmationDialog("Remove saved workflow record?", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } })) {
                Button("Remove", role: .destructive) {
                    guard let id = removal else { return }
                    removal = nil
                    Task {
                        do { try await NetRunnerWorkflows.shared.remove(id); await refresh() }
                        catch { message = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) { removal = nil }
            }
    }

    private func refresh() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            var messages: [String] = []
            var currentJournal: [NetRunnerJournalEntry] = []
            var currentWorkflows: [NetRunnerWorkflow] = []
            do {
                let view = try await NetRunnerJournal.shared.entriesIncludingRecovery(session: ticket)
                currentJournal = view.rows
                if view.incomplete { messages.append("Some recovery receipts couldn’t be read.") }
            } catch { messages.append(error.localizedDescription) }
            do { currentWorkflows = try await NetRunnerWorkflows.shared.list() }
            catch { messages.append(error.localizedDescription) }
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            workflows = currentWorkflows
            journal = currentJournal
            message = messages.joined(separator: "\n")
        } catch { message = error.localizedDescription }
    }
}
