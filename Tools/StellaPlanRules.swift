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
}
enum StellaStepState: String, Codable {
    case ready, running, succeeded, failed, interrupted
}
struct StellaPlanRecord: Codable, Equatable {
    let step: StellaPlanStep
    var state: StellaStepState = .ready
    var output: String? = nil
}
struct StellaPlan: Codable, Identifiable {
    let id: UUID
    let created: Date
    var updated: Date
    var records: [StellaPlanRecord]
}
enum StellaPlanError: LocalizedError {
    case invalid, cycle, missing, busy, capacity, notReady, declined, corrupt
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
                  !step.dependencies.contains(step.id), Set(step.dependencies).isSubset(of: ids)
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
