import Foundation
import SwiftUI

actor StellaPlanStore {
    static let shared = StellaPlanStore()
    private var active: UUID?
    private let limit = 24
    private func file() throws -> URL {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("StellaPlans", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root.appendingPathComponent("plans.json")
    }
    private func read() throws -> [StellaPlan] {
        let url = try file()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data()
        guard data.count <= 8 * 1024 * 1024,
              var rows = try? JSONDecoder().decode([StellaPlan].self, from: data),
              rows.count <= limit else { throw StellaPlanError.corrupt }
        for i in rows.indices {
            try StellaPlanRules.validate(rows[i].records.map(\.step))
            if rows[i].id != active {
                for j in rows[i].records.indices where rows[i].records[j].state == .running {
                    rows[i].records[j].state = .interrupted
                }
            }
        }
        return rows
    }
    private func write(_ rows: [StellaPlan]) throws {
        let data = try JSONEncoder().encode(rows)
        guard data.count <= 8 * 1024 * 1024 else { throw StellaPlanError.capacity }
        try data.write(to: file(), options: [.atomic, .completeFileProtection])
    }
    func list() throws -> [StellaPlan] { try read() }
    func get(_ id: UUID) throws -> StellaPlan {
        guard let row = try read().first(where: { $0.id == id }) else { throw StellaPlanError.missing }
        return row
    }
    func create(_ steps: [StellaPlanStep]) throws -> StellaPlan {
        try StellaPlanRules.validate(steps)
        var rows = try read()
        guard rows.count < limit else { throw StellaPlanError.capacity }
        let now = Date()
        let row = StellaPlan(id: UUID(), created: now, updated: now,
                             records: steps.map { StellaPlanRecord(step: $0) })
        rows.append(row)
        try write(rows)
        return row
    }
    func remove(_ id: UUID) throws {
        guard active != id else { throw StellaPlanError.busy }
        try write(read().filter { $0.id != id })
    }

    private func execute(_ op: StellaPlanOperation) async throws -> String {
        if let name = op.registeredObservation {
            guard let tool = ToolRegistry.shared.find(name: name), tool.isParameterless else {
                throw StellaPlanError.invalid
            }
            // Registered handler applies biometric session checks and persistent receipts.
            return try await ToolRegistry.shared.execute(name: name, args: [:])
        }
        // The one special local storage projection has no standalone zero-argument handler.
        guard op == .phoneStorage else { throw StellaPlanError.invalid }
        let ticket = try await StellaAppLock.sessionTicket()
        let receipt = try await StellaToolAudit.shared.begin("plan:phone.storage")
        let result: String
        do {
            try await StellaAppLock.validateTicket(ticket)
            result = try await StellaSystemRouter.local(.storage)
            try await StellaAppLock.validateTicket(ticket)
        } catch {
            try? await StellaToolAudit.shared.finish(receipt, outcome: .unknown)
            throw error
        }
        do {
            try await StellaToolAudit.shared.finish(receipt, outcome: StellaToolAudit.outcome(result))
        } catch { throw StellaToolAudit.recordFailure() }
        try await StellaAppLock.validateTicket(ticket)
        return result
    }

    // Only the UI invokes advance. Model-created plans cannot self-execute.
    func advance(_ id: UUID, expectedStep: String, retry: Bool = false) async throws -> StellaPlan {
        let session = try await StellaAppLock.sessionTicket()
        guard active == nil else { throw StellaPlanError.busy }
        var rows = try read()
        guard let i = rows.firstIndex(where: { $0.id == id }) else { throw StellaPlanError.missing }
        guard let j = StellaPlanRules.next(rows[i].records, retry: retry), rows[i].records[j].step.id == expectedStep else { throw StellaPlanError.notReady }
        let operation = rows[i].records[j].step.operation
        active = id
        defer { active = nil }
        rows[i].records[j].state = .running
        rows[i].records[j].output = nil
        rows[i].updated = Date()
        try write(rows)
        var state: StellaStepState
        var output: String
        do {
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            let value = try await execute(operation)
            try await StellaAppLock.validateTicket(session)
            state = StellaSystemRouter.isSuccess(value) ? .succeeded : .failed
            output = String(value.prefix(12000))
            if value.count > 12000 { output += "\n[Display truncated]" }
        } catch is CancellationError {
            state = .interrupted
            output = "Cancelled or interrupted; no completion was verified."
        } catch {
            state = .failed
            output = "Observation failed: " + String(error.localizedDescription.prefix(300))
        }
        // Read again after suspension to avoid overwriting unrelated plan edits.
        var latest = try read()
        guard let index = latest.firstIndex(where: { $0.id == id }) else { throw StellaPlanError.missing }
        latest[index].records[j].state = state
        latest[index].records[j].output = output
        latest[index].updated = Date()
        try write(latest)
        return latest[index]
    }
    func report(_ id: UUID) async throws -> String {
        let row = try get(id)
        let text = (["Stella observation plan \(row.id.uuidString)",
                     "Complete: \(StellaPlanRules.complete(row.records))", "Updated: \(row.updated.formatted())"] +
            row.records.map { "\($0.step.id) · \($0.step.operation.rawValue) · \($0.state.rawValue)\n\($0.output ?? "No result")" })
            .joined(separator: "\n\n")
        let name = "stella-plan-" + UUID().uuidString.lowercased() + ".txt"
        return try await NetRunnerWorkspace.shared.create(name, text: text)
    }
}
enum StellaPlanTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-plan-create", description: "Draft a bounded typed observation plan for owner review; does not execute it.",
            parameters: "steps: JSON string array of objects with id, operation, dependencies (array of step IDs). Operations: " + StellaPlanOperation.allCases.map(\.rawValue).joined(separator: ", "),
            requiredParameters: ["steps"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let text = args["steps"] as? String, text.utf8.count <= 8192 else {
                    throw StellaPlanError.invalid
                }
                let steps = try JSONDecoder().decode([StellaPlanStep].self, from: Data(text.utf8))
                let row = try await StellaPlanStore.shared.create(steps)
                return successPayload(result: "Draft saved. Review and run it in Stella Plans in General settings. No observation has executed. Plan ID: " + row.id.uuidString)
            }))
        registry.register(RegisteredTool(name: "stella-plan-list", description: "List saved typed observation plan IDs and completion counts.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let plans = try await StellaPlanStore.shared.list()
                return successPayload(result: plans.map { "\($0.id.uuidString) · \($0.records.filter { $0.state == .succeeded }.count)/\($0.records.count)" }.joined(separator: "\n"))
            }))
        registry.register(RegisteredTool(name: "stella-plan-status", description: "Read a saved plan's steps and states; does not run it.",
            parameters: "id: plan UUID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard args.count == 1, let text = args["id"] as? String, let id = UUID(uuidString: text) else {
                    throw StellaPlanError.invalid
                }
                let row = try await StellaPlanStore.shared.get(id)
                return successPayload(result: row.records.map { "\($0.step.id): \($0.step.operation.rawValue) · \($0.state.rawValue)" }.joined(separator: "\n"))
            }))
    }
}
struct StellaPlanSettings: View {
    @State private var plans: [StellaPlan] = []
    @State private var selected: StellaPlan?
    @State private var retry = false
    @State private var running = false
    @State private var message = ""
    @State private var remove: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stella Plans").font(.headline)
            Text("Review model-drafted observation plans. Each step runs only after your approval. No arbitrary commands. Arc steps contact only the configured gateway.").font(.caption)
            Button("Refresh plans") { Task { await refresh() } }
            ForEach(plans) { plan in
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.id.uuidString).font(.caption2).textSelection(.enabled)
                    ForEach(plan.records, id: \.step.id) { record in
                        Text(record.step.id + " · " + record.step.operation.rawValue + " · " + record.state.rawValue).font(.caption)
                    }
                    HStack {
                        Button("Run next step") { retry = false; selected = plan }.disabled(running || StellaPlanRules.next(plan.records, retry: false) == nil)
                        Button("Retry interrupted / failed") { retry = true; selected = plan }.disabled(running || StellaPlanRules.next(plan.records, retry: true) == nil)
                    }
                    HStack {
                        Button("Save evidence report") {
                            Task {
                                do { message = "Saved " + (try await StellaPlanStore.shared.report(plan.id)) }
                                catch { message = error.localizedDescription }
                            }
                        }
                        Button("Remove plan", role: .destructive) { remove = plan.id }.disabled(running)
                    }
                }.padding(.vertical, 4)
            }
            if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
        }
        .task { await refresh() }
        .confirmationDialog("Run this observation?", isPresented: Binding(get: { selected != nil },
            set: { if !$0 { selected = nil } }), titleVisibility: .visible) {
                Button("Run one step") {
                    guard let plan = selected, let index = StellaPlanRules.next(plan.records, retry: retry) else { return }
                    let expectedStep = plan.records[index].step.id
                    let retryFlag = retry
                    selected = nil
                    running = true
                    Task {
                        do {
                            let updated = try await StellaPlanStore.shared.advance(plan.id, expectedStep: expectedStep, retry: retryFlag)
                            message = StellaPlanRules.complete(updated.records) ? "All observations completed." : "Step recorded; review the updated plan."
                        } catch { message = error.localizedDescription }
                        running = false
                        await refresh()
                    }
                }
                Button("Cancel", role: .cancel) { selected = nil }
            } message: {
                if let plan = selected, let index = StellaPlanRules.next(plan.records, retry: retry) {
                    Text(plan.records[index].step.operation.rawValue + (plan.records[index].step.operation.remote ? " — requests data from Arc" : " — local observation"))
                }
            }
        .confirmationDialog("Remove saved plan and its evidence?", isPresented: Binding(get: { remove != nil },
            set: { if !$0 { remove = nil } })) {
                Button("Remove", role: .destructive) {
                    guard let id = remove else { return }
                    remove = nil
                    Task {
                        do { try await StellaPlanStore.shared.remove(id); await refresh() }
                        catch { message = error.localizedDescription }
                    }
                }
            }
    }
    private func refresh() async {
        do { plans = try await StellaPlanStore.shared.list() }
        catch { message = error.localizedDescription }
    }
}
