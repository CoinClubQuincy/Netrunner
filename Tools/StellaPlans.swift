import Foundation
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let nrObservationRunsChanged = Notification.Name("netrunner.observationRunsChanged")
}

actor StellaPlanStore {
    private struct QuickhackFile: Codable {
        var revisions: [StellaQuickhack] = []
        var recoveryReceipts: [NetRunnerJournalEntry] = []
    }

    static let shared = StellaPlanStore()
    private var active: UUID?
    private var stopRequested = false
    private var observationTask: Task<String, Error>?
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
        NotificationCenter.default.post(name: .nrObservationRunsChanged, object: nil)
    }
    func list() throws -> [StellaPlan] { try read() }

    /// Retention: past runs are history, kept up to the limit. Before a new run, the oldest
    /// finished runs (no step ready or running) make room; unfinished runs are never dropped.
    /// Without this, 24 runs in total left every later Quickhack run failing with "library is
    /// full" (J4, run 47).
    private func makeRoom(for count: Int, keeping keep: UUID? = nil) throws {
        var rows = try read()
        let excess = rows.count + count - limit
        guard excess > 0 else { return }
        let removable = rows.enumerated()
            .filter { _, r in
                r.id != active && r.id != keep &&
                !r.records.contains { $0.state == .ready || $0.state == .running }
            }
            .sorted { $0.element.updated < $1.element.updated }
            .prefix(excess)
            .map(\.element.id)
        guard !removable.isEmpty else { return }
        let drop = Set(removable)
        rows.removeAll { drop.contains($0.id) }
        try write(rows)
        NRPerf.mark("plans.retention", "dropped=\(drop.count)")
    }
    func get(_ id: UUID) throws -> StellaPlan {
        guard let row = try read().first(where: { $0.id == id }) else { throw StellaPlanError.missing }
        return row
    }
    func create(_ steps: [StellaPlanStep], recheckOf: UUID? = nil, quickhack: StellaQuickhack? = nil) throws -> StellaPlan {
        try StellaPlanRules.validate(steps)
        try makeRoom(for: 1)
        var rows = try read()
        guard rows.count < limit else { throw StellaPlanError.capacity }
        let now = Date()
        let row = StellaPlan(id: UUID(), created: now, updated: now,
                             records: steps.map { StellaPlanRecord(step: $0) }, recheckOf: recheckOf,
                             quickhackID: quickhack?.id, quickhackRevision: quickhack?.revisionNumber)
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

    private func quickhacksFile() throws -> URL {
        try file().deletingLastPathComponent().appendingPathComponent("quickhacks.json")
    }

    func listQuickhacks(session: UUID) async throws -> [StellaQuickhack] {
        try await StellaAppLock.validateTicket(session)
        var seen = Set<UUID>()
        return try readQuickhacks().reversed().filter { seen.insert($0.id).inserted }.reversed()
    }

    func quickhackHistory(_ id: UUID, session: UUID) async throws -> [StellaQuickhack] {
        try await StellaAppLock.validateTicket(session)
        return try readQuickhacks().filter { $0.id == id }.reversed()
    }

    private func readQuickhacks() throws -> [StellaQuickhack] {
        try readQuickhackFile().revisions
    }

    func quickhackRecoveryReceipts() throws -> [NetRunnerJournalEntry] {
        try readQuickhackFile().recoveryReceipts
    }

    private func readQuickhackFile() throws -> QuickhackFile {
        let url = try quickhacksFile()
        guard FileManager.default.fileExists(atPath: url.path) else { return QuickhackFile() }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        guard data.count <= 1_048_576 else { throw StellaPlanError.corrupt }
        let decoder = JSONDecoder()
        let state: QuickhackFile
        if let decoded = try? decoder.decode(QuickhackFile.self, from: data) {
            state = decoded
        } else if let legacy = try? decoder.decode([StellaQuickhack].self, from: data) {
            state = QuickhackFile(revisions: legacy)
        } else { throw StellaPlanError.corrupt }
        var revisions: [UUID: Int] = [:]
        for row in state.revisions {
            try row.validate()
            guard row.revisionNumber == revisions[row.id, default: 0] + 1 else { throw StellaPlanError.corrupt }
            revisions[row.id] = row.revisionNumber
        }
        guard revisions.count <= limit, state.recoveryReceipts.count <= NetRunnerJournalEntry.retentionLimit,
              Set(state.recoveryReceipts.map(\.id)).count == state.recoveryReceipts.count else {
            throw StellaPlanError.corrupt
        }
        return state
    }

    private func writeQuickhacks(_ state: QuickhackFile) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= 1_048_576 else { throw StellaPlanError.capacity }
        try data.write(to: quickhacksFile(), options: [.atomic, .completeFileProtection])
    }

    func saveQuickhack(from runID: UUID, name: String, session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        let quickhack = try StellaQuickhack(name: name, plan: get(runID))
        var state = try readQuickhackFile()
        guard Set(state.revisions.map(\.id)).count < limit else { throw StellaPlanError.capacity }
        state.revisions.append(quickhack)
        try writeQuickhacks(state)
        return quickhack
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Simulator journeys only (launch argument -NRResetQuickhacks YES): start from an empty
    /// library so synthetic test Quickhacks don't pile up against the 24 limit.
    func resetQuickhacksForSimulatorTests() {
        try? FileManager.default.removeItem(at: quickhacksFile())
    }
    #endif

    /// Latest revision whose name matches (case-insensitive), if any.
    func quickhackNamed(_ name: String, session: UUID) async throws -> StellaQuickhack? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await listQuickhacks(session: session).first { $0.name.lowercased() == key }
    }

    /// Saves a Quickhack defined in conversation. Names are unique; saving runs nothing.
    func createQuickhack(name: String, operations: [StellaPlanOperation], session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        let quickhack = try StellaQuickhack(definedName: name, operations: operations)
        var state = try readQuickhackFile()
        var latest: [UUID: StellaQuickhack] = [:]
        for row in state.revisions { latest[row.id] = row }
        guard !latest.values.contains(where: { $0.name.lowercased() == quickhack.name.lowercased() }) else {
            throw StellaPlanError.quickhackChanged
        }
        guard latest.count < limit else { throw StellaPlanError.capacity }
        state.revisions.append(quickhack)
        try writeQuickhacks(state)
        return quickhack
    }

    /// Saves a Cyberdeck plan template as a workflow Quickhack (C4). A new name creates
    /// revision 1; the name of an existing workflow saves the template as its next revision.
    /// The name of a phone-check Quickhack is refused. Saving runs nothing.
    func saveWorkflowQuickhack(name: String, template: StellaWorkflowTemplate, session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        var state = try readQuickhackFile()
        var latest: [UUID: StellaQuickhack] = [:]
        for row in state.revisions { latest[row.id] = row }
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let saved: StellaQuickhack
        if let existing = latest.values.first(where: { $0.name.lowercased() == key }) {
            guard existing.isWorkflow else { throw StellaPlanError.quickhackChanged }
            let updated = try existing.revised(name: existing.name, workflow: template)
            guard !updated.sameDefinition(as: existing) else { return existing }
            saved = updated
        } else {
            guard latest.count < limit else { throw StellaPlanError.capacity }
            saved = try StellaQuickhack(name: name, workflow: template)
        }
        state.revisions.append(saved)
        try writeQuickhacks(state)
        return saved
    }

    /// New revision from conversation (rename and/or replace observations).
    func reviseQuickhack(_ expected: StellaQuickhack, name: String, operations: [StellaPlanOperation]?, session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        var state = try readQuickhackFile()
        guard state.revisions.last(where: { $0.id == expected.id }) == expected else { throw StellaPlanError.quickhackChanged }
        let updated = try expected.revised(name: name, operations: operations)
        guard !updated.sameDefinition(as: expected) else { return expected }
        state.revisions.append(updated)
        try writeQuickhacks(state)
        return updated
    }

    func reviseQuickhack(_ expected: StellaQuickhack, name: String, sourceRunID: UUID?, session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        var state = try readQuickhackFile()
        guard state.revisions.last(where: { $0.id == expected.id }) == expected else { throw StellaPlanError.quickhackChanged }
        let source = try sourceRunID.map { try get($0) }
        let updated = try expected.revised(name: name, using: source)
        guard !updated.sameDefinition(as: expected) else { return expected }
        state.revisions.append(updated)
        try writeQuickhacks(state)
        return updated
    }

    func removeQuickhack(_ expected: StellaQuickhack, session: UUID) async throws {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        var state = try readQuickhackFile()
        guard state.revisions.last(where: { $0.id == expected.id }) == expected else { throw StellaPlanError.quickhackChanged }
        state.revisions.removeAll { $0.id == expected.id }
        try writeQuickhacks(state)
    }

    func restoreQuickhack(_ revision: StellaQuickhack, replacing expected: StellaQuickhack, session: UUID) async throws -> StellaQuickhack {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        var state = try readQuickhackFile()
        guard state.revisions.last(where: { $0.id == expected.id }) == expected, state.revisions.contains(revision) else {
            throw StellaPlanError.quickhackChanged
        }
        let restored = try expected.restoring(revision)
        guard !restored.sameDefinition(as: expected) else { return expected }
        state.revisions.append(restored)
        state.recoveryReceipts.append(NetRunnerJournalEntry(
            capability: "quickhack.restore", outcome: "restored revision \(revision.revisionNumber) as \(restored.revisionNumber)",
            receipt: restored.id.uuidString))
        state.recoveryReceipts = Array(state.recoveryReceipts.suffix(NetRunnerJournalEntry.retentionLimit))
        try writeQuickhacks(state)
        return restored
    }

    func runQuickhack(_ approved: StellaQuickhack, session: UUID) async throws -> StellaPlan {
        try await StellaAppLock.validateTicket(session)
        try Task.checkCancellation()
        guard active == nil else { throw StellaPlanError.busy }
        // A workflow Quickhack runs by building a new Cyberdeck plan, never as observations.
        guard !approved.isWorkflow else { throw StellaPlanError.invalidQuickhack }
        guard try readQuickhacks().last(where: { $0.id == approved.id }) == approved else { throw StellaPlanError.quickhackChanged }
        let run = try create(approved.steps, quickhack: approved)
        guard let steps = StellaPlanRules.batch(run.records) else { throw StellaPlanError.notReady }
        active = run.id
        defer { endRun() }
        return try await performBatch(run, steps: steps, session: session, expectedArc: [])
    }

    func requestStop(session: UUID) async throws -> UUID? {
        try await StellaAppLock.validateTicket(session)
        guard let active else { return nil }
        stopRequested = true
        observationTask?.cancel()
        return active
    }

    /// Stop from one terminal: stops `run` only if it is the run in progress, never another one
    /// (NRTerminalStop, unit tested).
    func requestStop(session: UUID, run: UUID) async throws -> UUID? {
        try await StellaAppLock.validateTicket(session)
        guard case .stopObservation = NRTerminalStop.action(for: .observation(run), currentConversation: nil,
                                                            activeObservation: active) else { return nil }
        return try await requestStop(session: session)
    }

    private func endRun() {
        active = nil
        stopRequested = false
        observationTask = nil
    }

    private func checkStop() throws {
        try Task.checkCancellation()
        if stopRequested { throw CancellationError() }
    }

    private func execute(_ op: StellaPlanOperation) async throws -> String {
        try checkStop()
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
            try checkStop()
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
        defer { endRun() }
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
            try checkStop()
            try await StellaAppLock.validateTicket(session)
            try checkStop()
            let task = Task { try await execute(operation) }
            observationTask = task
            defer { observationTask = nil }
            let value = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try await StellaAppLock.validateTicket(session)
            try checkStop()
            let evaluation = StellaPlanRules.evaluate(rows[i].records[j].step, payload: value)
            state = evaluation.satisfied ? .succeeded : .failed
            mismatch = evaluation.mismatch
            output = evaluation.explanation + "\n" + String(value.prefix(12000))
            if value.count > 12000 { output += "\n[Display truncated]" }
        } catch {
            if stopRequested || Task.isCancelled || error is CancellationError {
                state = .interrupted
                output = "Cancelled or interrupted; no completion was verified."
            } else {
                state = .failed
                output = "Observation failed: " + String(error.localizedDescription.prefix(300))
            }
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
        defer { endRun() }
        return try await performBatch(initial, steps: steps, session: session, expectedArc: expectedArc)
    }

    private func performBatch(_ initial: StellaPlan, steps: [StellaPlanStep], session: UUID, expectedArc: [String]) async throws -> StellaPlan {
        let id = initial.id
        let hasRemote = steps.contains { $0.operation.remote }
        var latest = initial
        for step in steps {
            try checkStop()
            try await StellaAppLock.validateTicket(session)
            try checkStop()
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
        try makeRoom(for: StellaPlanRules.reassessmentLimit - 1, keeping: id)
        guard try read().count <= limit - (StellaPlanRules.reassessmentLimit - 1) else { throw StellaPlanError.capacity }
        active = id
        defer { endRun() }
        for attempt in 1...StellaPlanRules.reassessmentLimit {
            try checkStop()
            try await StellaAppLock.validateTicket(session)
            try checkStop()
            current = try await performBatch(current, steps: steps, session: session, expectedArc: [])
            if !StellaPlanRules.shouldReassess(current.records, attempts: attempt) { return current }
            try await Task.sleep(nanoseconds: 5_000_000_000)
            try checkStop()
            try await StellaAppLock.validateTicket(session)
            try checkStop()
            guard try get(current.id).records == current.records else { throw StellaPlanError.notReady }
            current = try create(approved.map(\.step), recheckOf: current.id)
            active = current.id
        }
        return current
    }

    func report(_ id: UUID) async throws -> String {
        let row = try get(id)
        var header = ["Stella observation plan \(row.id.uuidString)",
                      "Complete: \(StellaPlanRules.complete(row.records))",
                      "Recheck of: \(row.recheckOf?.uuidString ?? "none")", "Updated: \(row.updated.formatted())"]
        if let quickhackID = row.quickhackID {
            header.append("Quickhack \(quickhackID.uuidString), revision \(row.quickhackRevision ?? 1)")
        }
        let text = (header +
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
                return successPayload(result: "Draft saved for review in Cyberdeck → Runs. Plan ID: " + row.id.uuidString)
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
    var showsExecutionGraph = false
    var openConsole: ((UUID) -> Void)?
    var initialRunID: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @State private var plans: [StellaPlan] = []
    @State private var mappedPlan: UUID?
    @State private var viewingBoard = false
    @State private var selectedStep: String?
    @State private var running = false
    @State private var batchTask: Task<Void, Never>?
    @State private var message = ""
    @State private var remove: UUID?
    @State private var quickhackSource: UUID?
    @State private var quickhackName = ""
    private var displayedPlans: [StellaPlan] {
        guard let initialRunID, let linked = plans.first(where: { $0.id == initialRunID }) else { return plans }
        return [linked] + plans.filter { $0.id != initialRunID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !showsExecutionGraph { Text("Stella Plans").font(.headline) }
            Text("Review and approve read-only checks. A batch stops at its first failure.").font(.caption)
            if showsExecutionGraph {
                HStack {
                    Button("Draft iPhone storage check") { draftStorageCheck() }.disabled(running)
                    Spacer()
                    NavigationLink("Saved Quickhacks") { StellaQuickhackLibrary() }.disabled(running)
                }
            }
            Button("Refresh plans") { Task { await refresh() } }
            ForEach(displayedPlans) { plan in
                VStack(alignment: .leading, spacing: 8) {
                    runHeader(plan)
                    if showsExecutionGraph {
                        Button(mappedPlan == plan.id ? "Hide map" : "Show run map") {
                            mappedPlan = mappedPlan == plan.id ? nil : plan.id
                            viewingBoard = false
                            selectedStep = nil
                        }
                        if mappedPlan == plan.id {
                            Picker("Run view", selection: $viewingBoard) {
                                Text("Map").tag(false)
                                Text("Board").tag(true)
                            }
                            .pickerStyle(.segmented)
                            if viewingBoard {
                                runBoard(plan)
                            } else {
                                NRWebGraph(model: .observation(plan), selection: $selectedStep)
                                    .frame(height: 320)
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
                                    .id(plan.id)
                            }
                        }
                        if let openConsole {
                            Button("Open in Multi-Terminal") { openConsole(plan.id) }.disabled(running)
                        }
                    }
                    ForEach(plan.records, id: \.step.id) { record in
                        stepRow(record)
                    }
                    // Only the actions that apply now; the rest appear when they do.
                    if StellaPlanRules.next(plan.records, retry: false) != nil {
                        Button("Run next step") { startSingle(plan, retry: false) }.disabled(running)
                    }
                    if StellaPlanRules.next(plan.records, retry: true) != nil,
                       plan.records.contains(where: { $0.state == .failed || $0.state == .interrupted }) {
                        Button("Retry interrupted / failed") { startSingle(plan, retry: true) }.disabled(running)
                    }
                    if !(StellaPlanRules.batch(plan.records)?.isEmpty ?? true) {
                        Button("Review and run remaining observations") { startBatch(plan) }.disabled(running)
                    }
                    if StellaPlanRules.canReassess(plan.records) {
                        Button("Review and reassess local goals") { startReassessment(plan) }.disabled(running)
                    }
                    Menu("More") {
                    Button("Draft fresh recheck") {
                        Task {
                            do {
                                let draft = try await StellaPlanStore.shared.recheck(plan.id)
                                message = "Fresh recheck drafted: " + draft.id.uuidString + ". Review before running."
                                await refresh()
                            } catch { message = error.localizedDescription }
                        }
                    }.disabled(running)
                        Button("Save evidence report") {
                            Task {
                                do { message = "Saved " + (try await StellaPlanStore.shared.report(plan.id)) }
                                catch { message = error.localizedDescription }
                            }
                        }
                        Button("Remove plan", role: .destructive) { remove = plan.id }.disabled(running)
                    }
                    if showsExecutionGraph && StellaQuickhack.canSave(plan) {
                        if quickhackSource == plan.id {
                            NRSpokenField("Quickhack name", text: $quickhackName)
                            HStack {
                                Button("Save Quickhack") { saveQuickhack(from: plan.id) }
                                    .disabled(running || quickhackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Cancel") { quickhackSource = nil }.disabled(running)
                            }
                        } else {
                            Button("Save as Quickhack") {
                                quickhackName = ""
                                quickhackSource = plan.id
                            }.disabled(running)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let source = plan.recheckOf { Text("Recheck of " + source.uuidString) }
                        Text(plan.id.uuidString)
                    }
                    .font(.caption2).foregroundStyle(Theme.textTertiary).textSelection(.enabled)
                }
                .font(.subheadline)   // action links; header and steps set their own sizes
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            }
            if batchTask != nil { Button("Stop observations", role: .cancel) { batchTask?.cancel() } }
            if !message.isEmpty { Text(message).font(.caption).textSelection(.enabled) }
        }
        .task {
            await refresh()
            if let initialRunID {
                if plans.contains(where: { $0.id == initialRunID }) { mappedPlan = initialRunID }
                else if message.isEmpty { message = "The linked observation run is no longer saved on this iPhone." }
            }
        }
        .task(id: running && showsExecutionGraph) {
            guard running && showsExecutionGraph else { return }
            while running && !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                    try await reload()
                } catch {
                    return
                }
            }
        }
        .onDisappear { batchTask?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { batchTask?.cancel() }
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

    private func runHeader(_ plan: StellaPlan) -> some View {
        let passed = plan.records.filter { $0.state == .succeeded }.count
        let kind = plan.quickhackID != nil ? "Quickhack run · revision \(plan.quickhackRevision ?? 1)"
            : plan.recheckOf != nil ? "Recheck" : "Observation run"
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(kind).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text(plan.updated.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text("\(passed)/\(plan.records.count) passed").font(Theme.mono(11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func stepRow(_ record: StellaPlanRecord) -> some View {
        let (symbol, tint): (String, Color) = switch record.state {
        case .succeeded: ("checkmark.circle.fill", Theme.accentGreen)
        case .failed: ("xmark.circle.fill", Theme.warning)
        case .interrupted: ("exclamationmark.circle", Theme.warning)
        case .running: ("circle.dotted", Theme.cyan)
        case .ready: ("circle", Theme.textTertiary)
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.caption).foregroundStyle(tint)
                Text(record.step.reviewDescription).font(.caption).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(record.state.title).font(Theme.mono(10)).foregroundStyle(tint)
            }
            .accessibilityElement(children: .combine)
            if let output = record.output {
                DisclosureGroup("Evidence") {
                    Text(output).font(.caption2).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                }
                .font(.caption)
                .padding(.leading, 20)
            }
        }
    }

    private func saveQuickhack(from runID: UUID) {
        guard !running else { return }
        let name = quickhackName
        running = true
        batchTask = Task {
            defer { running = false; batchTask = nil }
            do {
                let ticket = try StellaAppLock.sessionTicket()
                let saved = try await StellaPlanStore.shared.saveQuickhack(from: runID, name: name, session: ticket)
                try StellaAppLock.validateTicket(ticket)
                quickhackSource = nil
                message = "Saved “\(saved.name)” to Quickhacks."
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
    }

    private func runBoard(_ plan: StellaPlan) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(StellaStepState.allCases, id: \.self) { state in
                    let records = plan.records.filter { $0.state == state }
                    if !records.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(state.title).font(.headline)
                            ForEach(records, id: \.step.id) { record in
                                Button {
                                    selectedStep = record.step.id
                                    viewingBoard = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(record.step.id).foregroundStyle(Theme.textPrimary)
                                        Text(record.step.reviewDescription)
                                            .font(.caption).foregroundStyle(Theme.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this step on the map")
                            }
                        }
                        .frame(width: 180, alignment: .leading)
                        .padding(12)
                        .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private func draftStorageCheck() {
        guard !running else { return }
        running = true
        batchTask = Task {
            defer { running = false; batchTask = nil }
            do {
                let ticket = try StellaAppLock.sessionTicket()
                try Task.checkCancellation()
                let step = StellaPlanStep(id: "storage", operation: .phoneStorage, dependencies: [],
                                          minimumAvailableStorageBytes: 1_073_741_824)
                let plan = try await StellaPlanStore.shared.create([step])
                try Task.checkCancellation()
                try StellaAppLock.validateTicket(ticket)
                mappedPlan = plan.id
                message = "Drafted a check for at least 1 GiB of available iPhone storage."
                await refresh()
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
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
        do { try await reload() }
        catch is CancellationError { return }
        catch { message = error.localizedDescription }
    }

    private func reload() async throws {
        let ticket = try StellaAppLock.sessionTicket()
        let saved = try await StellaPlanStore.shared.list()
        try Task.checkCancellation()
        try StellaAppLock.validateTicket(ticket)
        plans = saved
    }
}

struct StellaQuickhackLibrary: View {
    private enum Sheet: Identifiable {
        case edit(StellaQuickhack)
        case history(StellaQuickhack)

        var id: String {
            switch self {
            case .edit(let item): "edit-" + item.id.uuidString
            case .history(let item): "history-" + item.id.uuidString
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var saved: [StellaQuickhack] = []
    @State private var task: Task<Void, Never>?
    @State private var result: StellaPlan?
    @State private var removal: StellaQuickhack?
    @State private var sheet: Sheet?
    @State private var message = ""

    var body: some View {
        List {
            Section("On this iPhone") {
                ForEach(saved) { quickhack in
                    HStack {
                        Button { run(quickhack) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(quickhack.name)
                                Text("Revision \(quickhack.revisionNumber)").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        Menu {
                            Button("Edit") { sheet = .edit(quickhack) }
                            Button("Version history") { sheet = .history(quickhack) }
                            ShareLink(item: quickhack, preview: SharePreview(quickhack.name)) {
                                Label("Export definition", systemImage: "square.and.arrow.up")
                            }
                            Button("Remove", role: .destructive) { removal = quickhack }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Options for \(quickhack.name)")
                    }
                    .disabled(task != nil)
                }
                if saved.isEmpty {
                    Text("Save a completed iPhone check from Cyberdeck → Runs.")
                        .foregroundStyle(.secondary)
                }
            }
            if let result {
                Section("Latest run") {
                    Text(StellaPlanRules.complete(result.records) ? "All checks passed." : "Run stopped. See the saved evidence.")
                    ForEach(result.records, id: \.step.id) { record in
                        LabeledContent(record.step.id, value: record.state.title)
                    }
                    Text("Evidence is available in Cyberdeck → Runs.").font(.caption)
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .navigationTitle("Saved Quickhacks")
        .toolbar {
            if task != nil { Button("Stop", role: .cancel) { task?.cancel() } }
        }
        .task { await refresh() }
        .sheet(item: $sheet, onDismiss: { Task { await refresh() } }) { item in
            NavigationStack {
                switch item {
                case .edit(let quickhack): StellaQuickhackEditor(quickhack: quickhack)
                case .history(let quickhack): StellaQuickhackHistory(quickhack: quickhack)
                }
            }
        }
        .onDisappear { task?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { task?.cancel() }
        }
        .confirmationDialog("Remove saved Quickhack?", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } })) {
                Button("Remove", role: .destructive) {
                    guard let item = removal, task == nil else { return }
                    removal = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            let ticket = try StellaAppLock.sessionTicket()
                            try await StellaPlanStore.shared.removeQuickhack(item, session: ticket)
                            await refresh()
                        } catch is CancellationError {
                            return
                        } catch { message = error.localizedDescription }
                    }
                }
            }
    }

    private func run(_ quickhack: StellaQuickhack) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            result = nil
            message = ""
            do {
                let ticket = try StellaAppLock.sessionTicket()
                if let workflow = quickhack.workflow {
                    // Run = a new plan on the Board from the template; nothing executes here.
                    let detail = "Revision \(quickhack.revisionNumber)\n\n" + workflow.summary +
                        "\n\nCreates a new plan on the Cyberdeck Board. Nothing runs until you start it there."
                    guard await StellaNativeConsent.ask(title: "Create a plan from “\(quickhack.name)”?", detail: detail) else { return }
                    try Task.checkCancellation()
                    message = try await StellaQuickhackTools.activate(name: quickhack.name, session: ticket)
                    return
                }
                guard let order = StellaPlanRules.batch(quickhack.steps.map { StellaPlanRecord(step: $0) }) else {
                    throw StellaPlanError.invalidQuickhack
                }
                let steps = order.map { $0.id + ": " + $0.reviewDescription }.joined(separator: "\n")
                let detail = "Revision \(quickhack.revisionNumber) on this iPhone\n\n" + steps +
                    "\n\nThe run stops at the first failed check."
                guard await StellaNativeConsent.ask(title: "Run “\(quickhack.name)”?", detail: detail) else { return }
                try Task.checkCancellation()
                let run = try await StellaPlanStore.shared.runQuickhack(quickhack, session: ticket)
                try StellaAppLock.validateTicket(ticket)
                result = run
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
    }

    private func refresh() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            let items = try await StellaPlanStore.shared.listQuickhacks(session: ticket)
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            saved = items
        } catch is CancellationError {
            return
        } catch { message = error.localizedDescription }
    }
}

private struct StellaQuickhackEditor: View {
    let quickhack: StellaQuickhack
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var candidates: [StellaPlan] = []
    @State private var source: UUID?
    @State private var message = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        Form {
            NRSpokenField("Quickhack name", text: $name)
            if let workflow = quickhack.workflow {
                Section("Cyberdeck plan template") {
                    Text(workflow.summary).font(.caption)
                    Text("To change the steps, ask Stella to save an updated plan under this name.").font(.caption2)
                }
            } else {
                Picker("Steps", selection: $source) {
                    Text("Keep current steps").tag(UUID?.none)
                    ForEach(candidates) { plan in
                        let labels = plan.records.map { $0.step.id }.joined(separator: ", ")
                        Text(labels + " · " + plan.updated.formatted()).tag(Optional(plan.id))
                    }
                }
            }
            if let candidate = candidates.first(where: { $0.id == source }) {
                Section("Replacement checks") {
                    ForEach(candidate.records, id: \.step.id) { record in Text(record.step.reviewDescription) }
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .navigationTitle("Edit Quickhack")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save revision") { save() }
                    .disabled(saveTask != nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task {
            name = quickhack.name
            do {
                let ticket = try StellaAppLock.sessionTicket()
                let plans = try await StellaPlanStore.shared.list()
                try Task.checkCancellation()
                try StellaAppLock.validateTicket(ticket)
                candidates = plans.filter(StellaQuickhack.canSave).sorted { $0.updated > $1.updated }
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
        .onDisappear { saveTask?.cancel() }
    }

    private func save() {
        guard saveTask == nil else { return }
        let editedName = name
        let sourceRunID = source
        saveTask = Task {
            defer { saveTask = nil }
            do {
                let ticket = try StellaAppLock.sessionTicket()
                _ = try await StellaPlanStore.shared.reviseQuickhack(quickhack, name: editedName,
                                                                     sourceRunID: sourceRunID, session: ticket)
                try StellaAppLock.validateTicket(ticket)
                dismiss()
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
    }
}

struct StellaQuickhackHistory: View {
    let quickhack: StellaQuickhack
    /// Shown inside the expanded Quickhacks workspace (no Done button).
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var revisions: [StellaQuickhack] = []
    @State private var message = ""
    @State private var pendingRestore: StellaQuickhack?
    @State private var restoreTask: Task<Void, Never>?

    var body: some View {
        List {
            ForEach(revisions, id: \.revisionNumber) { revision in
                DisclosureGroup("Revision \(revision.revisionNumber) · \(revision.name)") {
                    if let source = revision.restoredFromRevision {
                        Text("Restored from revision \(source)").font(.caption)
                    }
                    if let workflow = revision.workflow {
                        Text(workflow.summary).font(.caption)
                    }
                    ForEach(revision.steps, id: \.id) { step in Text(step.reviewDescription) }
                    ShareLink(item: revision, preview: SharePreview(revision.name)) {
                        Label("Export definition", systemImage: "square.and.arrow.up")
                    }
                    if let latest = revisions.first, revision.revisionNumber < latest.revisionNumber {
                        Button("Restore as new revision") { pendingRestore = revision }
                            .disabled(restoreTask != nil)
                    }
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .navigationTitle("Version history")
        .toolbar { if !embedded { Button("Done") { dismiss() } } }
        .task(id: quickhack.id) { await refresh() }
        .onDisappear { restoreTask?.cancel() }
        .confirmationDialog("Restore this Quickhack?", isPresented: Binding(get: { pendingRestore != nil },
            set: { if !$0 { pendingRestore = nil } }), presenting: pendingRestore) { revision in
                Button("Restore revision \(revision.revisionNumber)") { restore(revision) }
            } message: { _ in
                Text("Your previous revisions and run evidence will stay in history. Running the restored steps requires approval.")
            }
    }

    private func refresh() async {
        do {
            let ticket = try StellaAppLock.sessionTicket()
            let saved = try await StellaPlanStore.shared.quickhackHistory(quickhack.id, session: ticket)
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            revisions = saved
        } catch is CancellationError {
            return
        } catch { message = error.localizedDescription }
    }

    private func restore(_ revision: StellaQuickhack) {
        guard restoreTask == nil, let latest = revisions.first else { return }
        pendingRestore = nil
        restoreTask = Task {
            defer { restoreTask = nil }
            do {
                let ticket = try StellaAppLock.sessionTicket()
                let restored = try await StellaPlanStore.shared.restoreQuickhack(revision, replacing: latest, session: ticket)
                try StellaAppLock.validateTicket(ticket)
                message = restored == latest ? "The current revision already uses these checks." :
                    "Revision \(revision.revisionNumber) was restored as revision \(restored.revisionNumber)."
                NotificationCenter.default.post(name: .nrQuickhacksChanged, object: nil)
                if restored != latest {
                    do {
                        try await NetRunnerJournal.shared.reconcileRecovery(session: ticket)
                    } catch { message += " The Operations Journal will retry the saved receipt." }
                }
                await refresh()
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
    }
}

extension StellaQuickhack: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { quickhack in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(quickhack)
        }
        .suggestedFileName { "NetRunner-Quickhack-r\($0.revisionNumber)" }
    }
}
