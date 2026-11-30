import Foundation

// Typed plan contracts are independent of model, UI, networking and storage.
enum StellaPlanOperation: String, Codable, CaseIterable {
    case phoneStatus = "phone.status"
    case phoneStorage = "phone.storage"
    case phoneNetwork = "phone.network"
    case workspaceList = "workspace.list"
    case knowledgeStatus = "knowledge.status"
    case arcStatus = "arc.status"
    case arcStorage = "arc.storage"
    case arcInventory = "arc.inventory"
    case arcServices = "arc.services"
    case arcVMs = "arc.vms"
    case arcContainers = "arc.containers"
    case arcToolchain = "arc.toolchain"
    case arcSecurity = "arc.security"
    case arcBackup = "arc.backup"
    case arcMounts = "arc.mounts"
    case arcDevices = "arc.devices"
    case arcPackages = "arc.packages"
    case phoneClock = "phone.clock"
    case phoneNotifications = "phone.notifications"
    var remote: Bool { rawValue.hasPrefix("arc.") }
    // Only parameterless observations are admitted here; never dispatch arbitrary model text.
    var registeredObservation: String? {
        switch self {
        case .phoneStatus: return "device-local-status"
        case .phoneNetwork: return "device-network-path"
        case .workspaceList: return "workspace-list"
        case .knowledgeStatus: return "stella-knowledge-status"
        case .arcStatus: return "arc-system-status"
        case .arcStorage: return "arc-storage-status"
        case .arcInventory: return "arc-system-inventory"
        case .arcServices: return "arc-service-list"
        case .arcVMs: return "arc-vm-list"
        case .arcContainers: return "arc-container-list"
        case .arcToolchain: return "arc-toolchain-status"
        case .arcSecurity: return "arc-security-status"
        case .arcBackup: return "arc-backup-status"
        case .arcMounts: return "arc-storage-mounts"
        case .arcDevices: return "arc-storage-devices"
        case .arcPackages: return "arc-package-list"
        case .phoneClock: return "device-local-clock"
        case .phoneNotifications: return "device-notification-status"
        case .phoneStorage: return nil
        }
    }
}
struct StellaPlanStep: Codable, Equatable {
    let id: String
    let operation: StellaPlanOperation
    let dependencies: [String]
    // Optional typed predicates, each bound to its own local observation.
    var minimumAvailableStorageBytes: Int64? = nil
    var expectedNetworkPath: StellaNetworkPathGoal? = nil
    var expectedNotificationAuthorization: Int? = nil
    var hasGoal: Bool { minimumAvailableStorageBytes != nil || expectedNetworkPath != nil || expectedNotificationAuthorization != nil }
    var reviewDescription: String {
        if let minimum = minimumAvailableStorageBytes {
            return operation.rawValue + " — at least " + String(minimum) + " available bytes"
        }
        if let expected = expectedNetworkPath {
            return operation.rawValue + " — expected OS path: " + expected.rawValue
        }
        if let expected = expectedNotificationAuthorization {
            return operation.rawValue + " — expected authorization: " + String(expected)
        }
        return operation.rawValue
    }
}
enum StellaNetworkPathGoal: String, Codable {
    case satisfied, unsatisfied
    case requiresConnection = "requires_connection"
}
enum StellaStepState: String, Codable, CaseIterable {
    case ready, running, succeeded, failed, interrupted

    var title: String { rawValue.capitalized }
}
struct StellaPlanRecord: Codable, Equatable {
    let step: StellaPlanStep
    var state: StellaStepState = .ready
    var output: String? = nil
    var goalMismatch: Bool? = nil
}
struct StellaPlan: Codable, Identifiable, Equatable {
    let id: UUID
    let created: Date
    var updated: Date
    var records: [StellaPlanRecord]
    var recheckOf: UUID? = nil
    var quickhackID: UUID? = nil
    var quickhackRevision: Int? = nil
}

struct StellaQuickhack: Codable, Identifiable, Equatable {
    let id: UUID
    let version: Int
    let name: String
    let steps: [StellaPlanStep]
    private let revision: Int?
    let restoredFromRevision: Int?
    var revisionNumber: Int { revision ?? 1 }

    init(name: String, plan: StellaPlan) throws {
        guard Self.canSave(plan) else { throw StellaPlanError.notReady }
        try self.init(id: UUID(), name: name, steps: plan.records.map(\.step), revision: 1)
    }

    private init(id: UUID, name: String, steps: [StellaPlanStep], revision: Int, restoredFromRevision: Int? = nil) throws {
        self.id = id
        self.version = 1
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.steps = steps
        self.revision = revision
        self.restoredFromRevision = restoredFromRevision
        try validate()
    }

    /// A Quickhack defined in conversation: a named list of supported local read-only
    /// observations. Saving runs nothing; activation runs the same bounded batch as the library.
    init(definedName name: String, operations: [StellaPlanOperation]) throws {
        try self.init(id: UUID(), name: name, steps: Self.steps(for: operations), revision: 1)
    }

    /// Steps for a conversational definition: s1…sN, independent, order kept.
    static func steps(for operations: [StellaPlanOperation]) -> [StellaPlanStep] {
        operations.enumerated().map { StellaPlanStep(id: "s\($0.offset + 1)", operation: $0.element, dependencies: []) }
    }

    /// Next revision with a new name and/or new observations (nil keeps the current steps).
    func revised(name: String, operations: [StellaPlanOperation]?) throws -> Self {
        try nextRevision(name: name, steps: operations.map(Self.steps(for:)) ?? steps)
    }

    static func supportsOperation(_ operation: StellaPlanOperation) -> Bool { supports(operation) }

    func revised(name: String, using plan: StellaPlan?) throws -> Self {
        let newSteps: [StellaPlanStep]
        if let plan {
            guard Self.canSave(plan) else { throw StellaPlanError.notReady }
            newSteps = plan.records.map(\.step)
        } else {
            newSteps = steps
        }
        return try nextRevision(name: name, steps: newSteps)
    }

    func restoring(_ previous: Self) throws -> Self {
        guard previous.id == id, previous.revisionNumber < revisionNumber else {
            throw StellaPlanError.quickhackChanged
        }
        return try nextRevision(name: previous.name, steps: previous.steps, restoredFromRevision: previous.revisionNumber)
    }

    private func nextRevision(name: String, steps: [StellaPlanStep], restoredFromRevision: Int? = nil) throws -> Self {
        let (next, overflow) = revisionNumber.addingReportingOverflow(1)
        guard !overflow else { throw StellaPlanError.capacity }
        return try Self(id: id, name: name, steps: steps, revision: next, restoredFromRevision: restoredFromRevision)
    }

    static func canSave(_ plan: StellaPlan) -> Bool {
        StellaPlanRules.complete(plan.records) && plan.records.allSatisfy {
            supports($0.step.operation) && $0.output?.isEmpty == false
        }
    }

    func validate() throws {
        guard version == 1, revisionNumber > 0,
              restoredFromRevision.map({ $0 > 0 && $0 < revisionNumber }) ?? true,
              (1...64).contains(name.count),
              name.utf8.count <= 256, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              steps.allSatisfy({ Self.supports($0.operation) }) else {
            throw StellaPlanError.invalidQuickhack
        }
        try StellaPlanRules.validate(steps)
    }

    private static func supports(_ operation: StellaPlanOperation) -> Bool {
        switch operation {
        case .phoneStatus, .phoneStorage, .phoneNetwork, .phoneClock, .phoneNotifications: return true
        default: return false
        }
    }
}

enum StellaPlanError: LocalizedError {
    case invalid, cycle, missing, busy, capacity, notReady, declined, corrupt, invalidQuickhack, quickhackChanged
    var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid plan. Use supported observation operations, unique IDs and valid dependencies."
        case .cycle: return "The plan contains a dependency cycle."
        case .missing: return "Plan not found."
        case .busy: return "A plan operation is already running."
        case .capacity: return "Plan storage limit reached."
        case .notReady: return "No eligible step is ready; inspect the plan for failed or interrupted dependencies."
        case .declined: return "Plan execution was not approved."
        case .corrupt: return "The local plan store is unreadable."
        case .invalidQuickhack: return "Use a name of up to 64 characters and supported on-device checks."
        case .quickhackChanged: return "The saved Quickhack changed. Reopen it and review the steps again."
        }
    }
}
enum StellaPlanRules {
    static func validate(_ steps: [StellaPlanStep]) throws {
        guard (1...12).contains(steps.count) else { throw StellaPlanError.invalid }
        let ids = Set(steps.map(\.id))
        guard ids.count == steps.count else { throw StellaPlanError.invalid }
        for step in steps {
            guard (1...32).contains(step.id.utf8.count),
                  step.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }),
                  Set(step.dependencies).count == step.dependencies.count,
                  !step.dependencies.contains(step.id), Set(step.dependencies).isSubset(of: ids),
                  step.minimumAvailableStorageBytes.map({ step.operation == .phoneStorage && $0 > 0 }) ?? true,
                  step.expectedNetworkPath.map({ _ in step.operation == .phoneNetwork }) ?? true,
                  step.expectedNotificationAuthorization.map({ step.operation == .phoneNotifications && (0...4).contains($0) }) ?? true
            else { throw StellaPlanError.invalid }
        }
        var visited = Set<String>()
        var remaining = steps
        while !remaining.isEmpty {
            let ready = remaining.filter { Set($0.dependencies).isSubset(of: visited) }
            guard !ready.isEmpty else { throw StellaPlanError.cycle }
            visited.formUnion(ready.map(\.id))
            remaining.removeAll { visited.contains($0.id) }
        }
    }
    // A successful tool call is not a verified goal. Parse only known local observation formats,
    // never infer an external action from arbitrary model or remote text.
    static func evaluate(_ step: StellaPlanStep, payload: String) -> (satisfied: Bool, explanation: String, mismatch: Bool) {
        struct Envelope: Decodable {
            let success: Bool
        }
        struct StorageEnvelope: Decodable { let result: String }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(payload.utf8)),
              envelope.success else { return (false, "Observation did not report success.", false) }
        if let expected = step.expectedNetworkPath {
            struct Path: Decodable { let status: StellaNetworkPathGoal }
            guard step.operation == .phoneNetwork,
                  let result = (try? JSONDecoder().decode(StorageEnvelope.self, from: Data(payload.utf8)))?.result,
                  let path = try? JSONDecoder().decode(Path.self, from: Data(result.utf8))
            else { return (false, "OS network path could not be verified.", false) }
            return (path.status == expected, "OS path: observed " + path.status.rawValue +
                    "; required " + expected.rawValue + ". This does not verify Internet reachability or radio isolation.", path.status != expected)
        }
        if let expected = step.expectedNotificationAuthorization {
            let prefix = "NetRunner notification authorization: "
            let suffix = ". 0=not determined, 1=denied, 2=authorized, 3=provisional, 4=ephemeral."
            guard step.operation == .phoneNotifications, (0...4).contains(expected),
                  let result = (try? JSONDecoder().decode(StorageEnvelope.self, from: Data(payload.utf8)))?.result,
                  result.hasPrefix(prefix), result.hasSuffix(suffix),
                  let observed = Int(result.dropFirst(prefix.count).dropLast(suffix.count)),
                  (0...4).contains(observed),
                  result == prefix + String(observed) + suffix
            else { return (false, "Notification authorization could not be verified.", false) }
            return (observed == expected, "Notification authorization: observed " + String(observed) +
                    "; required " + String(expected) + ". This does not verify delivery.", observed != expected)
        }
        guard let minimum = step.minimumAvailableStorageBytes else {
            return (true, "Observation reported success; no additional goal was specified.", false)
        }
        let prefix = "Phone available storage bytes (OS estimate): "
        guard step.operation == .phoneStorage, minimum > 0,
              let result = (try? JSONDecoder().decode(StorageEnvelope.self, from: Data(payload.utf8)))?.result,
              result.hasPrefix(prefix) else { return (false, "Storage goal could not be verified.", false) }
        let raw = result.dropFirst(prefix.count)
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let available = Int64(raw) else { return (false, "Storage goal could not be verified.", false) }
        return (available >= minimum, "Storage goal: observed " + String(available) +
                " bytes; required " + String(minimum) + " bytes (OS estimate).", available < minimum)
    }
    static let reassessmentLimit = 3
    static func canReassess(_ records: [StellaPlanRecord]) -> Bool {
        (try? validate(records.map(\.step))) != nil &&
        records.allSatisfy { $0.state == .ready && !$0.step.operation.remote } &&
        records.contains { $0.step.hasGoal }
    }
    static func shouldReassess(_ records: [StellaPlanRecord], attempts: Int) -> Bool {
        guard (1..<reassessmentLimit).contains(attempts),
              (try? validate(records.map(\.step))) != nil,
              records.allSatisfy({ !$0.step.operation.remote && $0.state != .interrupted && $0.state != .running }) else { return false }
        let failures = records.filter { $0.state == .failed }
        return failures.count == 1 && failures[0].step.hasGoal && failures[0].goalMismatch == true
    }
    static func next(_ records: [StellaPlanRecord], retry: Bool) -> Int? {
        let finished = Set(records.filter { $0.state == .succeeded }.map { $0.step.id })
        return records.firstIndex {
            let eligible = retry ? [.failed, .interrupted].contains($0.state) : $0.state == .ready
            return eligible && Set($0.step.dependencies).isSubset(of: finished)
        }
    }
    // Compute the exact dependency-respecting order to present for approval.
    // Failed/interrupted observations must be resolved explicitly, not retried here.
    static func batch(_ records: [StellaPlanRecord]) -> [StellaPlanStep]? {
        guard (1...12).contains(records.count),
              records.allSatisfy({ $0.state == .ready || $0.state == .succeeded }),
              (try? validate(records.map(\.step))) != nil else { return nil }
        var projected = records
        var steps: [StellaPlanStep] = []
        while let i = next(projected, retry: false) {
            steps.append(projected[i].step)
            projected[i].state = .succeeded
        }
        return complete(projected) ? steps : nil
    }
    static func complete(_ records: [StellaPlanRecord]) -> Bool {
        !records.isEmpty && records.allSatisfy { $0.state == .succeeded }
    }
}
