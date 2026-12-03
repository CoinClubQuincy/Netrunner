import Foundation

// This is a task transport, not an autonomous planner. Exact task, route and claims
// are included in the owner-approved ledger payload. Claims use coordinator-defined IDs.
struct StellaDelegatedTask: Codable, Equatable, Sendable {
    let connection: StellaConnection
    let capability: String
    let argumentsJSON: String
    let resources: [String]
    func canonicalPayload() throws -> String {
        guard !capability.isEmpty, capability.utf8.count <= 256, argumentsJSON.utf8.count <= 65536,
              (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) is [String: Any],
              resources.count <= 32, Set(resources).count == resources.count,
              resources.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else { throw StellaContinuityError.invalid }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
struct StellaStreamEvent: Sendable {
    let text: String
}
struct StellaDelegatedReceipt: Codable, Equatable, Sendable {
    let remoteID: String?
    let summary: String
}
protocol StellaTaskTransport: Sendable {
    var connection: StellaConnection { get }
    // The adapter must enforce actual authenticated identity and exact route on dispatch.
    // Callback is awaited: backpressure, no unbounded producer queue.
    func execute(_ task: StellaDelegatedTask, attemptID: UUID,
                 receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt
}
enum StellaStreamState: String, Codable, Sendable {
    case reserving, streaming, awaitingVerification, verified, unknown, rejected
    var holdsClaim: Bool { self == .reserving || self == .streaming || self == .awaitingVerification || self == .unknown }
}
struct StellaStreamRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let action: StellaAction
    let task: StellaDelegatedTask
    var attemptID: UUID?
    var state: StellaStreamState
    var sequence: Int = 0
    var tail: String = ""
    var truncated = false
    var receipt: StellaDelegatedReceipt?
    var diagnostic: String?
    var updatedAt = Date()
}
actor StellaDelegatedStreams {
    private let ledger: StellaAuthorityLedger
    private let url: URL
    private let maxConcurrent: Int
    private let maxRecords = 256
    private let tailLimit = 16_384
    private var rows: [StellaStreamRecord]
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var stopRequests = Set<UUID>()
    private var storageFailed = false
    private struct Observer {
        let project: String
        let account: String
        let continuation: AsyncStream<[StellaStreamRecord]>.Continuation
    }
    private var observers: [UUID: Observer] = [:]
    private var lastPublication = Date.distantPast
    init(ledger: StellaAuthorityLedger, url: URL, maxConcurrent: Int = 4) throws {
        self.ledger = ledger; self.url = url; self.maxConcurrent = max(1, min(maxConcurrent, 8))
        if FileManager.default.fileExists(atPath: url.path) {
            do { rows = try JSONDecoder().decode([StellaStreamRecord].self, from: Data(contentsOf: url)) }
            catch { throw StellaContinuityError.storage }
            for i in rows.indices where [StellaStreamState.streaming, .reserving].contains(rows[i].state) {
                rows[i].state = .unknown; rows[i].diagnostic = "Interrupted; reconcile remote execution before any repeat."
            }
            try Self.persist(rows, url: url)
        } else { rows = [] }
    }
    private static func persist(_ rows: [StellaStreamRecord], url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(rows)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
    private func flush() throws {
        do { try Self.persist(rows, url: url); publish(force: true) }
        catch { storageFailed = true; throw StellaContinuityError.storage }
    }
    private func index(_ id: UUID) throws -> Int {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { throw StellaContinuityError.invalid }; return i
    }
    func records(project: String, account: String) -> [StellaStreamRecord] {
        rows.filter { $0.action.project == project && $0.action.account == account }
    }
    // Live scoped snapshots, bounded to one pending update per subscriber.
    func observe(project: String, account: String) throws -> AsyncStream<[StellaStreamRecord]> {
        guard observers.count < 16 else { throw StellaContinuityError.capacity }
        let id = UUID()
        let (stream, continuation) = AsyncStream<[StellaStreamRecord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = .init(project: project, account: account, continuation: continuation)
        continuation.yield(records(project: project, account: account))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }
    private func removeObserver(_ id: UUID) { observers[id] = nil }
    private func publish(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublication) >= 0.05 else { return }
        lastPublication = now
        for observer in observers.values {
            observer.continuation.yield(records(project: observer.project, account: observer.account))
        }
    }
    // Repairs only the correlation ID after a crash between ledger consumption and
    // saving the local stream ID. Never resubmits work or manufactures evidence.
    func recoverAuthorityLinks() async throws {
        let authority = await ledger.records()
        for i in rows.indices where rows[i].state == .unknown && rows[i].attemptID == nil {
            if let original = authority.first(where: { $0.id == rows[i].id && $0.action == rows[i].action }) {
                rows[i].attemptID = original.attemptID
            }
        }
        try flush()
    }
    // Trusted UI passes the token; no model-callable approval method exists here.
    func start(record: StellaAuthorityRecord, token: UUID, task: StellaDelegatedTask,
               transport: any StellaTaskTransport) async throws -> UUID {
        guard !storageFailed else { throw StellaContinuityError.storage }
        guard record.action.project == task.connection.project, record.action.account == task.connection.account,
              task.connection == transport.connection, record.action.payload == (try task.canonicalPayload()) else { throw StellaContinuityError.scope }
        guard !rows.contains(where: { $0.id == record.id }) else { throw StellaContinuityError.duplicate }
        guard rows.count < maxRecords, rows.filter({ $0.state == .reserving || $0.state == .streaming }).count < maxConcurrent else { throw StellaContinuityError.capacity }
        let claims = Set(task.resources)
        guard !rows.contains(where: { $0.state.holdsClaim && !claims.isDisjoint(with: $0.task.resources) }) else { throw StellaContinuityError.blocked }
        let id = record.id
        rows.append(.init(id: id, action: record.action, task: task, state: .reserving)); try flush()
        let attempt: UUID
        do { attempt = try await ledger.begin(id, revision: record.revision, token: token, action: record.action, authenticatedAccount: transport.connection.account) }
        catch {
            // No dispatch occurred; rejected local reservations can be inspected, not retried automatically.
            if let i = try? index(id) { rows[i].state = .rejected; rows[i].diagnostic = "Authority rejected dispatch."; try flush() }
            throw error
        }
        let i = try index(id); rows[i].attemptID = attempt
        if stopRequests.remove(id) != nil || Task.isCancelled || storageFailed {
            rows[i].state = .unknown; rows[i].diagnostic = "Stopped before transport dispatch; approval consumed."
            try await ledger.markUnknown(id, attempt: attempt); try flush(); throw StellaContinuityError.blocked
        }
        rows[i].state = .streaming
        do { try flush() } catch { try? await ledger.markUnknown(id, attempt: attempt); throw error }
        workers[id] = Task { [weak self] in
            guard let self else { return }
            await self.run(id, attempt: attempt, task: task, transport: transport)
        }
        return id
    }
    private func append(_ id: UUID, event: StellaStreamEvent) throws {
        let i = try index(id)
        guard !storageFailed, rows[i].state == .streaming, !stopRequests.contains(id) else { throw CancellationError() }
        let bytes = event.text.utf8
        let piece = String(decoding: bytes.suffix(tailLimit), as: UTF8.self)
        let joined = rows[i].tail + piece
        rows[i].truncated = rows[i].truncated || bytes.count > tailLimit || joined.utf8.count > tailLimit
        rows[i].tail = String(decoding: joined.utf8.suffix(tailLimit), as: UTF8.self)
        rows[i].sequence += 1; rows[i].updatedAt = Date()
        // Coalesce disk IO; sequence gaps after a crash are explicitly unverified.
        if rows[i].sequence % 32 == 0 { try flush() } else { publish() }
    }
    private func run(_ id: UUID, attempt: UUID, task: StellaDelegatedTask, transport: any StellaTaskTransport) async {
        defer { workers[id] = nil; stopRequests.remove(id) }
        do {
            try Task.checkCancellation()
            let receipt = try await transport.execute(task, attemptID: attempt) { [weak self] event in
                guard let self else { throw CancellationError() }
                try await self.append(id, event: event)
            }
            try Task.checkCancellation()
            try await ledger.handlerReturned(id, attempt: attempt)
            let i = try index(id)
            guard !stopRequests.contains(id) else { throw CancellationError() }
            rows[i].state = .awaitingVerification
            rows[i].receipt = .init(remoteID: receipt.remoteID.map { String($0.prefix(512)) }, summary: String(receipt.summary.prefix(2048)))
            rows[i].updatedAt = Date(); try flush()
        } catch {
            // Never equate stopping a local stream with stopping the remote action.
            try? await ledger.markUnknown(id, attempt: attempt)
            if let i = try? index(id) {
                rows[i].state = .unknown; rows[i].diagnostic = "Transport interrupted or failed. Remote effects unverified; do not retry."
                rows[i].updatedAt = Date(); try? flush()
            }
        }
    }
    func stop(_ id: UUID) throws {
        let i = try index(id)
        guard rows[i].state == .streaming || rows[i].state == .reserving else { throw StellaContinuityError.blocked }
        stopRequests.insert(id); workers[id]?.cancel()
    }
    // Evidence is supplied by an independent authenticated adapter, never stream text/model output.
    func reconcile(_ id: UUID, evidence: StellaEvidence) async throws -> StellaStreamState {
        let i = try index(id)
        guard workers[id] == nil, let attempt = rows[i].attemptID,
              [.unknown, .awaitingVerification, .verified].contains(rows[i].state) else { throw StellaContinuityError.blocked }
        let status = try await ledger.reconcile(id, attempt: attempt, evidence: evidence)
        let j = try index(id); rows[j].state = status == .verified ? .verified : .unknown
        rows[j].updatedAt = Date(); try flush(); return rows[j].state
    }
}
