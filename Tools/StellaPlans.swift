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
    func create(_ steps: [StellaPlanStep], recheckOf: UUID? = nil) throws -> StellaPlan {
        try StellaPlanRules.validate(steps)
        var rows = try read()
        guard rows.count < limit else { throw StellaPlanError.capacity }
        let now = Date()
        let row = StellaPlan(id: UUID(), created: now, updated: now,
                             records: steps.map { StellaPlanRecord(step: $0) }, recheckOf: recheckOf)
        rows.append(row)
        try write(rows)
        return row
    }
    func recheck(_ id: UUID) throws -> StellaPlan {
        guard active == nil else { throw StellaPlanError.busy }
        let previous = try get(id)
        return try create(previous.records.map(\.step), recheckOf: id)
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
    func advance(_ id: UUID, approved: [StellaPlanRecord], expectedStep: StellaPlanStep, retry: Bool = false, session: UUID, arcConfiguration expectedArc: [String]) async throws -> StellaPlan {
        try await StellaAppLock.validateTicket(session)
        guard active == nil else { throw StellaPlanError.busy }
        let rows = try read()
        guard let i = rows.firstIndex(where: { $0.id == id }) else { throw StellaPlanError.missing }
        guard rows[i].records == approved, let j = StellaPlanRules.next(rows[i].records, retry: retry), rows[i].records[j].step == expectedStep else { throw StellaPlanError.notReady }
        guard !expectedStep.operation.remote || (Self.arcConfiguration() == expectedArc && !NetRunnerNetworkPolicy.isolated) else { throw StellaPlanError.declined }
        active = id
        defer { active = nil }
        return try await performStep(id, rows: rows, i: i, j: j, session: session)
    }

    private func performStep(_ id: UUID, rows initial: [StellaPlan], i: Int, j: Int, session: UUID) async throws -> StellaPlan {
        var rows = initial
        let operation = rows[i].records[j].step.operation
        rows[i].records[j].state = .running
        rows[i].records[j].output = nil
        rows[i].records[j].goalMismatch = nil
        rows[i].updated = Date()
        try write(rows)
        var state: StellaStepState
        var output: String
        var mismatch = false
        do {
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            let value = try await execute(operation)
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            let evaluation = StellaPlanRules.evaluate(rows[i].records[j].step, payload: value)
            state = evaluation.satisfied ? .succeeded : .failed
            mismatch = evaluation.mismatch
            output = evaluation.explanation + "\n" + String(value.prefix(12000))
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
        latest[index].records[j].goalMismatch = mismatch
        latest[index].updated = Date()
        try write(latest)
        return latest[index]
    }
    // Single approval of an exact read-only sequence. Never retries or expands the graph.
    // Remote configuration is snapshotted at review time; any change stops the batch.
    nonisolated static func arcConfiguration() -> [String] {
        let d = UserDefaults.standard
        return [
            String(NetRunnerNetworkPolicy.isolated), String(d.bool(forKey: ArcBridge.enabledKey)),
            d.string(forKey: ArcBridge.endpointKey) ?? "",
            d.string(forKey: ArcBridge.tailnetKey) ?? "",
            d.string(forKey: ArcBridge.routeKey) ?? ""
        ]
    }

    func runBatch(_ id: UUID, approved: [StellaPlanRecord], session: UUID,
                  arcConfiguration expectedArc: [String]) async throws -> StellaPlan {
        try await StellaAppLock.validateTicket(session)
        guard active == nil else { throw StellaPlanError.busy }
        let initial = try get(id)
        guard initial.records == approved, let steps = StellaPlanRules.batch(approved), !steps.isEmpty
        else { throw StellaPlanError.notReady }
        let hasRemote = steps.contains { $0.operation.remote }
        guard !hasRemote || (Self.arcConfiguration() == expectedArc && !NetRunnerNetworkPolicy.isolated)
        else { throw StellaPlanError.declined }
        active = id
        defer { active = nil }
        return try await performBatch(initial, steps: steps, session: session, expectedArc: expectedArc)
    }

    private func performBatch(_ initial: StellaPlan, steps: [StellaPlanStep], session: UUID, expectedArc: [String]) async throws -> StellaPlan {
        let id = initial.id
        let hasRemote = steps.contains { $0.operation.remote }
        var latest = initial
        for step in steps {
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            guard !hasRemote || Self.arcConfiguration() == expectedArc else { throw StellaPlanError.declined }
            let rows = try read()
            guard let i = rows.firstIndex(where: { $0.id == id }),
                  rows[i].records == latest.records,
                  let j = StellaPlanRules.next(rows[i].records, retry: false),
                  rows[i].records[j].step == step else { throw StellaPlanError.notReady }
            latest = try await performStep(id, rows: rows, i: i, j: j, session: session)
            guard latest.records[j].state == .succeeded else { return latest }
        }
        return latest
    }

    // A bounded foreground loop over the same approved local read-only graph.
    // Only measured goal mismatches authorize another fresh attempt.
    func runReassessment(_ id: UUID, approved: [StellaPlanRecord], session: UUID) async throws -> StellaPlan {
        try await StellaAppLock.validateTicket(session)
        guard active == nil else { throw StellaPlanError.busy }
        var current = try get(id)
        guard current.records == approved, StellaPlanRules.canReassess(approved),
              let steps = StellaPlanRules.batch(approved), !steps.isEmpty else { throw StellaPlanError.notReady }
        guard try read().count <= limit - (StellaPlanRules.reassessmentLimit - 1) else { throw StellaPlanError.capacity }
        active = id
        defer { active = nil }
        for attempt in 1...StellaPlanRules.reassessmentLimit {
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            current = try await performBatch(current, steps: steps, session: session, expectedArc: [])
            if !StellaPlanRules.shouldReassess(current.records, attempts: attempt) { return current }
            try await Task.sleep(nanoseconds: 5_000_000_000)
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(session)
            guard try get(current.id).records == current.records else { throw StellaPlanError.notReady }
            current = try create(approved.map(\.step), recheckOf: current.id)
            active = current.id
        }
        return current
    }

    func report(_ id: UUID) async throws -> String {
        let row = try get(id)
        let text = (["Stella observation plan \(row.id.uuidString)",
                     "Complete: \(StellaPlanRules.complete(row.records))", "Recheck of: \(row.recheckOf?.uuidString ?? "none")", "Updated: \(row.updated.formatted())"] +
            row.records.map { "\($0.step.id) · \($0.step.reviewDescription) · \($0.state.rawValue)\n\($0.output ?? "No result")" })
            .joined(separator: "\n\n")
        let name = "stella-plan-" + UUID().uuidString.lowercased() + ".txt"
        return try await NetRunnerWorkspace.shared.create(name, text: text)
    }
}
enum StellaPlanTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-plan-create", description: "Draft a bounded typed observation plan for owner review; does not execute it.",
            parameters: "steps: JSON string array of objects with id, operation, dependencies (array of step IDs), optional goal fields: minimumAvailableStorageBytes (positive integer, phone.storage only), expectedNetworkPath (satisfied|unsatisfied|requires_connection, phone.network only), expectedNotificationAuthorization (0...4, phone.notifications only). Operations: " + StellaPlanOperation.allCases.map(\.rawValue).joined(separator: ", "),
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
    @State private var running = false
    @State private var batchTask: Task<Void, Never>?
    @State private var message = ""
    @State private var remove: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stella Plans").font(.headline)
            Text("Review model-drafted observation plans. Approve one step or an exact batch of remaining read-only observations. No arbitrary commands. A batch stops at its first failure and never retries.").font(.caption)
            Button("Refresh plans") { Task { await refresh() } }
            ForEach(plans) { plan in
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.id.uuidString).font(.caption2).textSelection(.enabled)
                    if let source = plan.recheckOf { Text("Recheck of " + source.uuidString).font(.caption2) }
                    ForEach(plan.records, id: \.step.id) { record in
                        Text(record.step.id + " · " + record.step.reviewDescription + " · " + record.state.rawValue).font(.caption)
                        if let output = record.output { Text(String(output.prefix(600))).font(.caption2).textSelection(.enabled) }
                    }
                    HStack {
                        Button("Run next step") { startSingle(plan, retry: false) }.disabled(running || StellaPlanRules.next(plan.records, retry: false) == nil)
                        Button("Retry interrupted / failed") { startSingle(plan, retry: true) }.disabled(running || StellaPlanRules.next(plan.records, retry: true) == nil)
                    }
                    Button("Review and run remaining observations") {
                        startBatch(plan)
                    }.disabled(running || (StellaPlanRules.batch(plan.records)?.isEmpty ?? true))
                    Button("Review and reassess local goals") { startReassessment(plan) }
                        .disabled(running || !StellaPlanRules.canReassess(plan.records))
                    Button("Draft fresh recheck") {
                        Task {
                            do {
                                let draft = try await StellaPlanStore.shared.recheck(plan.id)
                                message = "Fresh recheck drafted: " + draft.id.uuidString + ". Review before running."
                                await refresh()
                            } catch { message = error.localizedDescription }
                        }
                    }.disabled(running)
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
            if batchTask != nil { Button("Stop after current observation", role: .cancel) { batchTask?.cancel() } }
            if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
        }
        .task { await refresh() }
        .onDisappear { batchTask?.cancel() }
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
    private func startSingle(_ plan: StellaPlan, retry: Bool) {
        guard !running, let index = StellaPlanRules.next(plan.records, retry: retry) else { return }
        let step = plan.records[index].step
        running = true
        batchTask = Task {
            defer { running = false; batchTask = nil }
            do {
                let ticket = try await StellaAppLock.sessionTicket()
                let config = StellaPlanStore.arcConfiguration()
                let detail = step.reviewDescription + (step.operation.remote ? " — requests data from Arc" : " — local observation")
                guard await StellaNativeConsent.ask(title: retry ? "Retry this observation?" : "Run this observation?", detail: detail) else {
                    message = "Observation not approved."; return
                }
                try Task.checkCancellation()
                let updated = try await StellaPlanStore.shared.advance(plan.id, approved: plan.records,
                    expectedStep: step, retry: retry, session: ticket, arcConfiguration: config)
                message = StellaPlanRules.complete(updated.records) ? "All observations completed." : "Step recorded; review the updated plan."
            } catch { message = error.localizedDescription }
            await refresh()
        }
    }
    private func startBatch(_ plan: StellaPlan) {
        guard !running, let steps = StellaPlanRules.batch(plan.records), !steps.isEmpty else { return }
        running = true
        batchTask = Task {
            defer { running = false; batchTask = nil }
            do {
                let ticket = try await StellaAppLock.sessionTicket()
                let config = StellaPlanStore.arcConfiguration()
                let detail = steps.map { $0.id + ": " + $0.reviewDescription }.joined(separator: "\n") +
                    "\n\nOnly these observations will run in order. A failure stops the batch. Arc steps use the configured gateway."
                guard await StellaNativeConsent.ask(title: "Run these read-only observations?", detail: detail) else {
                    message = "Batch not approved."; return
                }
                try Task.checkCancellation()
                let result = try await StellaPlanStore.shared.runBatch(plan.id, approved: plan.records,
                    session: ticket, arcConfiguration: config)
                message = StellaPlanRules.complete(result.records) ? "All approved observations completed." :
                    "Batch stopped at a failed or interrupted observation. Review saved results."
            } catch { message = error.localizedDescription }
            await refresh()
        }
    }
    private func startReassessment(_ plan: StellaPlan) {
        guard !running, StellaPlanRules.canReassess(plan.records),
              let steps = StellaPlanRules.batch(plan.records) else { return }
        running = true
        batchTask = Task {
            defer { running = false; batchTask = nil }
            do {
                let ticket = try await StellaAppLock.sessionTicket()
                let detail = steps.map { $0.id + ": " + $0.reviewDescription }.joined(separator: "\n") +
                    "\n\nRun this exact local read-only graph up to three times, five seconds apart, only after a measured goal mismatch. Each attempt keeps separate evidence. Stops on success, unknown results, errors, lock or cancellation. No Arc requests or automatic corrective actions."
                guard await StellaNativeConsent.ask(title: "Reassess these local goals?", detail: detail) else {
                    message = "Reassessment not approved."; return
                }
                try Task.checkCancellation()
                let result = try await StellaPlanStore.shared.runReassessment(plan.id, approved: plan.records, session: ticket)
                message = StellaPlanRules.complete(result.records) ? "All approved observations and stated goals passed." :
                    "Reassessment stopped without verifying every goal. Inspect the saved attempts."
            } catch { message = error.localizedDescription }
            await refresh()
        }
    }
    private func refresh() async {
        do { plans = try await StellaPlanStore.shared.list() }
        catch { message = error.localizedDescription }
    }
}
