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
    /// Second kind (C4): a saved Cyberdeck plan template. When present, `steps` is empty.
    /// Absent in older files, which decode as phone-check Quickhacks.
    let workflow: StellaWorkflowTemplate?
    var revisionNumber: Int { revision ?? 1 }
    var isWorkflow: Bool { workflow != nil }
    /// Checks for a phone-check Quickhack; ordered work steps for a workflow.
    var itemCount: Int { workflow?.stepTitles.count ?? steps.count }
    /// Same saved definition (name, checks, template); revisions and ids aside.
    func sameDefinition(as other: Self) -> Bool {
        name == other.name && steps == other.steps && workflow == other.workflow
    }

    init(name: String, plan: StellaPlan) throws {
        guard Self.canSave(plan) else { throw StellaPlanError.notReady }
        try self.init(id: UUID(), name: name, steps: plan.records.map(\.step), revision: 1)
    }

    private init(id: UUID, name: String, steps: [StellaPlanStep], revision: Int, restoredFromRevision: Int? = nil,
                 workflow: StellaWorkflowTemplate? = nil) throws {
        self.id = id
        self.version = 1
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.steps = steps
        self.revision = revision
        self.restoredFromRevision = restoredFromRevision
        self.workflow = workflow
        try validate()
    }

    /// A workflow Quickhack: a reusable Cyberdeck plan template. Saving runs nothing.
    init(name: String, workflow: StellaWorkflowTemplate) throws {
        try self.init(id: UUID(), name: name, steps: [], revision: 1, workflow: workflow)
    }

    /// Next revision of a workflow Quickhack from a newer template (nil keeps the current one).
    func revised(name: String, workflow template: StellaWorkflowTemplate?) throws -> Self {
        guard let current = workflow else { throw StellaPlanError.invalidQuickhack }
        return try nextRevision(name: name, steps: [], restoredFromRevision: nil, workflow: template ?? current)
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
        // A workflow holds a plan template, not checks: only a rename applies here.
        guard !isWorkflow || operations == nil else { throw StellaPlanError.invalidQuickhack }
        return try nextRevision(name: name, steps: operations.map(Self.steps(for:)) ?? steps)
    }

    static func supportsOperation(_ operation: StellaPlanOperation) -> Bool { supports(operation) }

    /// Resolve one spoken name, never silently choose between distinct matches.
    /// A shorter name is suppressed only when every occurrence is contained
    /// inside a longer matched name (e.g. Sweep versus Sweep 2).
    static func unambiguousSpokenName(_ text: String, names: [String]) -> String? {
        let normalized = text.lowercased()
        struct Match {
            let name: String
            let range: Range<String.Index>
        }
        var matches: [Match] = []
        for name in Set(names) where !name.isEmpty {
            let needle = name.lowercased()
            var start = normalized.startIndex
            while start < normalized.endIndex,
                  let range = normalized.range(of: needle, range: start..<normalized.endIndex) {
                let leftOK = range.lowerBound == normalized.startIndex ||
                    !normalized[normalized.index(before: range.lowerBound)].isLetter &&
                    !normalized[normalized.index(before: range.lowerBound)].isNumber
                let rightOK = range.upperBound == normalized.endIndex ||
                    !normalized[range.upperBound].isLetter && !normalized[range.upperBound].isNumber
                if leftOK && rightOK { matches.append(Match(name: name, range: range)) }
                start = normalized.index(after: range.lowerBound)
            }
        }
        let maximal = matches.filter { item in
            !matches.contains { other in
                other.range != item.range &&
                other.range.lowerBound <= item.range.lowerBound &&
                other.range.upperBound >= item.range.upperBound
            }
        }
        let distinct = Set(maximal.map(\.name))
        return distinct.count == 1 ? distinct.first : nil
    }

    func revised(name: String, using plan: StellaPlan?) throws -> Self {
        let newSteps: [StellaPlanStep]
        if let plan {
            guard !isWorkflow else { throw StellaPlanError.invalidQuickhack }
            guard Self.canSave(plan) else { throw StellaPlanError.notReady }
            newSteps = plan.records.map(\.step)
        } else {
            newSteps = steps
        }
        return try nextRevision(name: name, steps: newSteps)
    }

    func restoring(_ previous: Self) throws -> Self {
        guard previous.id == id, previous.revisionNumber < revisionNumber, previous.isWorkflow == isWorkflow else {
            throw StellaPlanError.quickhackChanged
        }
        return try nextRevision(name: previous.name, steps: previous.steps, restoredFromRevision: previous.revisionNumber,
                                workflow: previous.workflow)
    }

    private func nextRevision(name: String, steps: [StellaPlanStep], restoredFromRevision: Int? = nil) throws -> Self {
        try nextRevision(name: name, steps: steps, restoredFromRevision: restoredFromRevision, workflow: workflow)
    }

    private func nextRevision(name: String, steps: [StellaPlanStep], restoredFromRevision: Int?,
                              workflow: StellaWorkflowTemplate?) throws -> Self {
        let (next, overflow) = revisionNumber.addingReportingOverflow(1)
        guard !overflow else { throw StellaPlanError.capacity }
        return try Self(id: id, name: name, steps: steps, revision: next, restoredFromRevision: restoredFromRevision,
                        workflow: workflow)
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
        if let workflow {
            guard steps.isEmpty else { throw StellaPlanError.invalidQuickhack }
            try workflow.validate()
            return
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

/// A Cyberdeck plan saved as a reusable Quickhack (C4): the plan's shape only. Starting
/// conditions, ordered steps, independent evaluation, protected end condition and their links,
/// by position. No run state, card states, session ids or node ids are kept, so every Run
/// builds a fresh plan with new ids. Kinds, roles and link conditions are the raw values of
/// the Cyberdeck graph enums; anything else fails validation (and instantiation fails closed).
struct StellaWorkflowTemplate: Codable, Equatable {
    struct Node: Codable, Equatable {
        let kind: String
        let title: String
        let plan: String
        let acceptance: String
        let role: String
        /// Index of the parent card, if this card is nested.
        let parent: Int?
    }
    struct Edge: Codable, Equatable {
        let from: Int
        let to: Int
        let condition: String
    }
    /// Title of the plan the template was saved from (the title pattern shown to the owner).
    let sourceTitle: String
    let nodes: [Node]
    let edges: [Edge]

    static let kinds: Set<String> = ["start", "middle", "end"]
    static let roles: Set<String> = ["stella", "planner", "executor", "evaluator", "owner"]
    static let conditions: Set<String> = ["advance", "success", "failure", "dependency", "reassess"]
    /// Quickhacks share one 1 MiB file with every revision, so a template stays small.
    static let textLimit = 16_384

    func validate() throws {
        let fail = StellaPlanError.invalidQuickhack
        let text = nodes.reduce(sourceTitle.utf8.count) { $0 + $1.title.utf8.count + $1.plan.utf8.count + $1.acceptance.utf8.count }
        guard !sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, sourceTitle.count <= 120,
              (2...32).contains(nodes.count), edges.count <= 128, text <= Self.textLimit,
              nodes.filter({ $0.kind == "start" }).count == 1,
              nodes.filter({ $0.kind == "end" }).count == 1 else { throw fail }
        for (i, node) in nodes.enumerated() {
            guard Self.kinds.contains(node.kind), Self.roles.contains(node.role),
                  !node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  node.title.count <= 120, node.plan.count <= 8000, node.acceptance.count <= 8000,
                  node.parent == nil || node.kind == "middle" else { throw fail }
            var visited: Set<Int> = [i]
            var parent = node.parent
            while let p = parent {
                guard nodes.indices.contains(p), visited.insert(p).inserted, nodes[p].kind == "middle" else { throw fail }
                parent = nodes[p].parent
            }
        }
        var keys = Set<String>()
        for e in edges {
            guard nodes.indices.contains(e.from), nodes.indices.contains(e.to), Self.conditions.contains(e.condition),
                  keys.insert("\(e.from)>\(e.to):\(e.condition)").inserted else { throw fail }
        }
    }

    var startConditions: String { nodes.first { $0.kind == "start" }?.plan ?? "" }
    var stepTitles: [String] { nodes.filter { $0.kind == "middle" && $0.role == "executor" }.map(\.title) }
    var evaluation: String { nodes.first { $0.kind == "middle" && $0.role == "evaluator" }?.acceptance ?? "" }
    var endCondition: String { nodes.first { $0.kind == "end" }?.acceptance ?? "" }

    /// Title of a plan built from this template: "<name> · <date and time>", at most 120 characters.
    static func instanceTitle(name: String, date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "MMM d, HH:mm"
        let stamp = " · " + f.string(from: date)
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(base.prefix(max(1, 120 - stamp.count))) + stamp
    }

    /// Plain words for Stella: what the workflow does. Describing it runs nothing.
    var summary: String {
        var parts: [String] = []
        let start = startConditions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !start.isEmpty { parts.append("Starts from: " + start) }
        parts.append("Steps: " + stepTitles.joined(separator: "; "))
        let check = evaluation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !check.isEmpty { parts.append("Independent check: " + check) }
        parts.append("Done when: " + endCondition)
        return parts.joined(separator: ". ")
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

/// Plain words for known phone-check results (storage bytes, network path JSON). The raw
/// output stays in the run record as evidence; this is only what Stella says and shows.
enum StellaResultWording {
    static func plain(_ text: String) -> String? {
        let storagePrefix = "Phone available storage bytes (OS estimate): "
        if text.hasPrefix(storagePrefix), let bytes = Int64(text.dropFirst(storagePrefix.count)) {
            let gb = Double(bytes) / 1_000_000_000
            return String(format: gb >= 10 ? "%.0f GB free" : "%.1f GB free", gb) + " (OS estimate)"
        }
        guard let start = text.firstIndex(of: "{"),
              let obj = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any],
              let status = obj["status"] as? String,
              ["satisfied", "unsatisfied", "requires_connection", "unknown"].contains(status),
              obj["interfaces"] != nil || obj["note"] != nil, obj["result"] == nil
        else { return nil }   // not a network path (e.g. a tool envelope with its own status)
        let names = ["wifi": "Wi-Fi", "cellular": "cellular", "ethernet": "Ethernet", "loopback": "loopback", "other": "another interface"]
        let interfaces = ((obj["interfaces"] as? [String]) ?? []).filter { $0 != "loopback" }.map { names[$0] ?? $0 }
        switch status {
        case "satisfied":
            var line = interfaces.isEmpty ? "Connected" : "Connected over " + interfaces.joined(separator: " and ")
            var notes: [String] = []
            if obj["constrained"] as? Bool == true { notes.append("Low Data Mode") }
            if obj["expensive"] as? Bool == true { notes.append("metered") }
            if !notes.isEmpty { line += " (" + notes.joined(separator: ", ") + ")" }
            return line + "; internet not verified"
        case "unsatisfied": return "No network connection"
        case "requires_connection": return "Network needs a connection to be started"
        default: return "Network state unknown"
        }
    }
}
