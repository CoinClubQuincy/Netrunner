import Foundation

// NetRunner persistent-autonomy pillar — host-side durable task ledger (pure logic).
//
// Host-side work continues when the Duo backgrounds, disconnects, or NetRunner is killed: the
// ledger here is event-sourced and device-agnostic — there is no "device connected" input, so
// task progress never depends on the phone staying awake. On restart, recovery re-derives state
// from the durable event log and flags work that was mid-run as `interrupted` (resumable), rather
// than silently losing or double-running it. Terminal states are idempotent and yield a
// secret-free completion receipt. Notifications are derived from transitions (completion,
// failure, approval-needed) for delivery to the device on reconnect or via push.
//
// The daemon host (MacGateway task runner), BGTask/APNs delivery and the on-disk event store are
// app-target and in the native-build register. Pure Foundation; unit-tested by netrunner_preflight.py.

public enum HostTaskState: Equatable, Sendable {
    case queued, running, awaitingAuthorization, interrupted, succeeded, failed, cancelled

    public var isTerminal: Bool {
        switch self { case .succeeded, .failed, .cancelled: return true; default: return false }
    }
}

public enum HostTaskEvent: Equatable, Sendable {
    case enqueue, start, awaitAuthorization, authorize, succeed, fail(reason: String), cancel
}

public struct TaskReceipt: Equatable, Sendable, Codable {
    public let taskID: String
    public let outcome: String   // "succeeded" | "failed" | "cancelled"
    public let at: Date
    // Deliberately no payload, no command text, no secret material.
}

public enum TaskNotificationKind: Equatable, Sendable { case completed, failed, needsApproval, cancelled }

public struct TaskNotification: Equatable, Sendable {
    public let taskID: String
    public let kind: TaskNotificationKind
}

public struct HostTaskLedger: Equatable, Sendable {
    public private(set) var states: [String: HostTaskState] = [:]
    public private(set) var receipts: [String: TaskReceipt] = [:]
    public init() {}

    public enum LedgerError: Error, Equatable {
        case invalid(from: HostTaskState?, event: HostTaskEvent)
        case alreadyTerminal(HostTaskState)
    }

    /// Apply one event to a task, validating the transition. Returns the notifications it emits.
    @discardableResult
    public mutating func apply(_ id: String, _ event: HostTaskEvent, at: Date) throws -> [TaskNotification] {
        let current = states[id]
        if let c = current, c.isTerminal { throw LedgerError.alreadyTerminal(c) }

        func set(_ s: HostTaskState) { states[id] = s }
        switch (current, event) {
        case (nil, .enqueue), (.interrupted, .enqueue):
            set(.queued)
        case (.queued, .start), (.interrupted, .start), (.awaitingAuthorization, .authorize):
            set(.running)
        case (.running, .awaitAuthorization):
            set(.awaitingAuthorization)
            return [TaskNotification(taskID: id, kind: .needsApproval)]
        case (.running, .succeed):
            set(.succeeded); receipts[id] = TaskReceipt(taskID: id, outcome: "succeeded", at: at)
            return [TaskNotification(taskID: id, kind: .completed)]
        case (.running, .fail(_)):
            set(.failed); receipts[id] = TaskReceipt(taskID: id, outcome: "failed", at: at)
            return [TaskNotification(taskID: id, kind: .failed)]
        case (.queued, .cancel), (.running, .cancel), (.awaitingAuthorization, .cancel), (.interrupted, .cancel):
            set(.cancelled); receipts[id] = TaskReceipt(taskID: id, outcome: "cancelled", at: at)
            return [TaskNotification(taskID: id, kind: .cancelled)]
        default:
            throw LedgerError.invalid(from: current, event: event)
        }
        return []
    }

    /// Re-derive after a host restart: any task caught mid-run becomes `interrupted` (resumable).
    /// Durable pauses (awaitingAuthorization) and terminal states are preserved.
    public mutating func recoverAfterRestart() {
        for (id, state) in states where state == .running {
            states[id] = .interrupted
        }
    }
}
