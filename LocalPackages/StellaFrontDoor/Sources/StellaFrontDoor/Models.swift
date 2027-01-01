import Foundation

public enum ModelLocality: String, Sendable {
    case onDevice
    case arcLocal
    case paidRemote
}

public struct ModelJob: Sendable {
    public var person: PersonID
    public var kind: String
    public var input: String

    public init(person: PersonID, kind: String, input: String) {
        self.person = person
        self.kind = kind
        self.input = input
    }
}

public struct ModelCost: Equatable, Sendable {
    public var unit: String
    public var amount: Double
    public init(unit: String, amount: Double) {
        self.unit = unit
        self.amount = amount
    }
}

/// Job in, result, proof and cost out. Which worker ran stays visible for checking.
public struct ModelResult: Sendable {
    public var output: String
    public var proof: String
    public var cost: ModelCost
    public var workerID: String

    public init(output: String, proof: String, cost: ModelCost, workerID: String) {
        self.output = output
        self.proof = proof
        self.cost = cost
        self.workerID = workerID
    }
}

public protocol ModelWorker: Sendable {
    var workerID: String { get }
    var locality: ModelLocality { get }
    func run(_ job: ModelJob) async throws -> ModelResult
}

/// Test worker. Counts calls so a refused paid reasoning job can be shown not to have run.
public final class RecordingWorker: ModelWorker, @unchecked Sendable {
    public let workerID: String
    public let locality: ModelLocality
    private let lock = NSLock()
    private var _calls = 0
    public var calls: Int {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }
    let reply: String

    public init(workerID: String, locality: ModelLocality, reply: String) {
        self.workerID = workerID
        self.locality = locality
        self.reply = reply
    }

    public func run(_ job: ModelJob) async throws -> ModelResult {
        recordCall()
        return ModelResult(
            output: reply,
            proof: "stand-in:\(workerID):\(job.kind)",
            cost: ModelCost(unit: "token", amount: Double(job.input.utf8.count)),
            workerID: workerID
        )
    }

    private func recordCall() {
        lock.lock(); _calls += 1; lock.unlock()
    }
}

/// Replaceable workers behind one contract. Stella's own reasoning uses local workers only.
public struct ModelCatalog: Sendable {
    public var selectedID: String
    private let workers: [String: any ModelWorker]

    public init(workers: [any ModelWorker], selectedID: String) {
        var map: [String: any ModelWorker] = [:]
        for worker in workers { map[worker.workerID] = worker }
        self.workers = map
        self.selectedID = selectedID
    }

    public func runForStella(_ job: ModelJob) async throws -> ModelResult {
        let worker = try selected()
        guard worker.locality != .paidRemote else { throw FrontDoorError.paidReasoningForbidden }
        return try await worker.run(job)
    }

    public func runDelegated(_ job: ModelJob) async throws -> ModelResult {
        try await selected().run(job)
    }

    private func selected() throws -> any ModelWorker {
        guard let worker = workers[selectedID] else { throw FrontDoorError.unknownWorker }
        return worker
    }
}
