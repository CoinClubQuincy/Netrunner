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
    var remote: Bool { rawValue.hasPrefix("arc.") }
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
            let eligible = $0.state == .ready || (retry && [.failed, .interrupted].contains($0.state))
            return eligible && Set($0.step.dependencies).isSubset(of: finished)
        }
    }
    static func complete(_ records: [StellaPlanRecord]) -> Bool {
        !records.isEmpty && records.allSatisfy { $0.state == .succeeded }
    }
}
