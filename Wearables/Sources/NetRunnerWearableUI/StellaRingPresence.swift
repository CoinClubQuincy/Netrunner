import Foundation

/// What Stella's ring says she is doing on the smallest surfaces: the Dynamic Island, the Lock
/// Screen, a watch complication. One value at a time, chosen from the app's real state by
/// `StellaRingPresence.resolve`. Pure and testable; views only render it.
public enum StellaRingPhase: String, CaseIterable, Codable, Sendable {
    case idle
    case listening
    case processing
    case speaking
    case interrupted
    case agentWorking
    case waitingForApproval
    case completed
    /// A failed request or an unreachable endpoint. The detail line says which.
    case error

    /// One or two words, for the compact island and as the spoken state.
    public var label: String {
        switch self {
        case .idle: "Ready"
        case .listening: "Listening"
        case .processing: "Thinking"
        case .speaking: "Speaking"
        case .interrupted: "Interrupted"
        case .agentWorking: "Working"
        case .waitingForApproval: "Approval needed"
        case .completed: "Done"
        case .error: "Needs attention"
        }
    }

    public var tone: StellaRingTone {
        switch self {
        case .idle, .listening, .speaking, .interrupted: .signature
        case .processing, .agentWorking: .working
        case .completed: .success
        case .waitingForApproval: .approval
        case .error: .failure
        }
    }

    public var symbol: String {
        switch self {
        case .idle: "circle"
        case .listening: "mic.fill"
        case .processing: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        case .interrupted: "pause.fill"
        case .agentWorking: "gearshape.2.fill"
        case .waitingForApproval: "hand.raised.fill"
        case .completed: "checkmark"
        case .error: "exclamationmark"
        }
    }

    /// True for a state that is still so while NetRunner is locked: an approval waits for
    /// the owner, background work carries on elsewhere, a problem needs attention. Every other
    /// state needs the app running to end or clear it, and a locked app may be suspended at
    /// any moment, so none of them is left on screen once it locks.
    public var outlivesLock: Bool {
        switch self {
        case .waitingForApproval, .agentWorking, .error: true
        case .idle, .listening, .processing, .speaking, .interrupted, .completed: false
        }
    }

    /// True while something is under way that ends without the owner. If the app stops
    /// reporting during one of these, the last state can no longer be trusted.
    public var isInFlight: Bool {
        switch self {
        case .listening, .processing, .speaking, .agentWorking: true
        case .idle, .interrupted, .waitingForApproval, .completed, .error: false
        }
    }
}

/// The ring's five colors. Neon pink is Stella's own; the rest say what kind of moment it is.
/// Approval is violet, not amber: amber means "warning" everywhere else in NetRunner and in its
/// sibling products, and a request for the owner's decision is not a warning.
public enum StellaRingTone: String, CaseIterable, Codable, Sendable {
    case signature, working, success, approval, failure

    /// sRGB, 0...1.
    public var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .signature: (1.00, 0.18, 0.62)   // neon pink
        case .working: (0.20, 0.86, 0.95)     // cyan
        case .success: (0.30, 0.86, 0.50)     // green
        case .approval: (0.64, 0.34, 1.00)    // violet
        case .failure: (0.98, 0.30, 0.30)     // red
        }
    }

    public var name: String {
        switch self {
        case .signature: "pink"
        case .working: "cyan"
        case .success: "green"
        case .approval: "violet"
        case .failure: "red"
        }
    }
}

/// Why the ring shows `error`.
public enum StellaRingProblem: String, Codable, Sendable {
    /// No reasoning endpoint can be reached.
    case offline
    /// The last request failed.
    case failed
    /// Something needs setting up or fixing in the app.
    case attention
}

/// How the last turn ended, and when. Drives the two short-lived states.
public struct StellaRingTurnEnd: Equatable, Codable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case completed
        /// The owner stopped her.
        case interrupted
        /// NetRunner stopped the reply itself because the owner left: it stops a reply when it
        /// leaves the foreground, and it locks there.
        case stoppedOnLeaving
    }
    public var outcome: Outcome
    public var at: Date

    public init(_ outcome: Outcome, at: Date) {
        self.outcome = outcome
        self.at = at
    }
}

/// What the app knows right now. Every field comes from state the app already holds.
public struct StellaRingInputs: Equatable, Sendable {
    /// The console's own reading of Stella (listening, thinking, speaking, executing...).
    public var activity: StellaActivity
    /// Background work under way: delegated objectives plus running agent sessions.
    public var agentTasks: Int
    /// Actions waiting for the owner's yes.
    public var approvalsWaiting: Int
    public var problem: StellaRingProblem?
    public var lastTurn: StellaRingTurnEnd?

    public init(activity: StellaActivity = .ready, agentTasks: Int = 0, approvalsWaiting: Int = 0,
                problem: StellaRingProblem? = nil, lastTurn: StellaRingTurnEnd? = nil) {
        self.activity = activity
        self.agentTasks = agentTasks
        self.approvalsWaiting = approvalsWaiting
        self.problem = problem
        self.lastTurn = lastTurn
    }
}

extension StellaRingInputs {
    /// The same reading once NetRunner has locked. The lock stops a recording or a reply that
    /// is under way, so neither is shown as still happening, and it is noted as stopped on
    /// leaving at `now`. Background work, approvals waiting and problems are unchanged.
    public func endedByLock(at now: Date) -> StellaRingInputs {
        var reading = self
        switch activity {
        case .listening, .thinking, .executing, .speaking:
            reading.activity = .ready
            reading.lastTurn = StellaRingTurnEnd(.stoppedOnLeaving, at: now)
        case .ready, .attention:
            break
        }
        return reading
    }
}

/// What a small surface shows. `detail` is written for a locked phone that anyone can pick up:
/// it describes the state and never carries what was said, asked, found or run.
public struct StellaRingSnapshot: Equatable, Codable, Hashable, Sendable {
    public var phase: StellaRingPhase
    public var detail: String
    public var agentTasks: Int
    public var approvalsWaiting: Int

    public init(phase: StellaRingPhase, detail: String, agentTasks: Int = 0, approvalsWaiting: Int = 0) {
        self.phase = phase
        self.detail = detail
        self.agentTasks = agentTasks
        self.approvalsWaiting = approvalsWaiting
    }

    public var accessibilityLabel: String { "Stella, \(phase.label). \(detail)" }

    public static let idle = StellaRingSnapshot(phase: .idle, detail: "Ready when you are")
}

public enum StellaRingPresence {
    /// How long "Interrupted" and "Done" stay up before the ring returns to rest.
    public static let interruptedLinger: TimeInterval = 4
    public static let completedLinger: TimeInterval = 6

    /// The one state to show, and when to ask again because it will change with no new input
    /// (a short-lived state running out).
    ///
    /// Order, first match wins:
    ///  1. the live exchange (listening, speaking): it is what is happening this second;
    ///  2. an approval waiting: nothing else moves until the owner answers;
    ///  3. a problem;
    ///  4. Stella thinking or running a tool in the conversation;
    ///  5. background work;
    ///  6. the end of the last turn, briefly;
    ///  7. rest.
    public static func resolve(_ inputs: StellaRingInputs, now: Date) -> (snapshot: StellaRingSnapshot, recheckAt: Date?) {
        let tasks = max(0, inputs.agentTasks)
        let approvals = max(0, inputs.approvalsWaiting)
        func show(_ phase: StellaRingPhase, _ detail: String, recheckAt: Date? = nil) -> (StellaRingSnapshot, Date?) {
            (StellaRingSnapshot(phase: phase, detail: detail, agentTasks: tasks, approvalsWaiting: approvals), recheckAt)
        }

        switch inputs.activity {
        case .listening: return show(.listening, "Listening to you")
        case .speaking: return show(.speaking, "Replying")
        case .ready, .thinking, .executing, .attention: break
        }
        if approvals > 0 {
            return show(.waitingForApproval,
                        approvals == 1 ? "1 action is waiting for you. Open NetRunner to review it."
                                       : "\(approvals) actions are waiting for you. Open NetRunner to review them.")
        }
        if let problem = inputs.problem ?? (inputs.activity == .attention ? .attention : nil) {
            switch problem {
            case .offline: return show(.error, "Can't reach an endpoint. Open NetRunner to reconnect.")
            case .failed: return show(.error, "The last request failed. Open NetRunner to see why.")
            case .attention: return show(.error, "Something needs setting up. Open NetRunner.")
            }
        }
        switch inputs.activity {
        case .thinking: return show(.processing, "Working out a reply")
        case .executing: return show(.processing, "Running a step")
        case .ready, .listening, .speaking, .attention: break
        }
        if tasks > 0 {
            return show(.agentWorking, tasks == 1 ? "1 task in the background" : "\(tasks) tasks in the background")
        }
        if let end = inputs.lastTurn {
            let linger = end.outcome == .completed ? completedLinger : interruptedLinger
            let until = end.at.addingTimeInterval(linger)
            // A turn stamped in the future (clock change) is not shown.
            if now < until, end.at <= now {
                switch end.outcome {
                case .completed: return show(.completed, "Finished", recheckAt: until)
                case .interrupted: return show(.interrupted, "Stopped at your request", recheckAt: until)
                // A reply the lock cut off is never shown as finished.
                case .stoppedOnLeaving: return show(.interrupted, "Stopped when you left NetRunner", recheckAt: until)
                }
            }
        }
        return (StellaRingSnapshot.idle, nil)
    }
}

/// What to do with the Live Activity after each reading. Kept apart from ActivityKit so the
/// rules can be tested: when the ring appears, when it changes, when it leaves, and when a
/// reading stops being trustworthy.
public struct StellaRingLivePolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        /// Show the ring. `staleAfter` is when the system should mark it out of date if no
        /// update follows.
        case start(StellaRingSnapshot, staleAfter: Date?)
        case update(StellaRingSnapshot, staleAfter: Date?)
        case end
    }

    /// The ring stays this long at rest, then leaves the island. iOS decides where a Live
    /// Activity appears and this app does not try to hold the space when nothing is happening.
    public var restLinger: TimeInterval
    /// An in-flight state not refreshed within this time is marked out of date by the system.
    public var inFlightStaleAfter: TimeInterval

    public private(set) var isShowing = false
    public private(set) var shown: StellaRingSnapshot?
    public private(set) var restingSince: Date?

    public init(restLinger: TimeInterval = 90, inFlightStaleAfter: TimeInterval = 120) {
        self.restLinger = restLinger
        self.inFlightStaleAfter = inFlightStaleAfter
    }

    /// When to call `next` again if nothing changes, so a resting ring can leave on time.
    public var recheckAt: Date? {
        guard isShowing, let since = restingSince else { return nil }
        return since.addingTimeInterval(restLinger)
    }

    /// - Parameter locked: NetRunner is locked. It stops recording and replying when it
    ///   locks, and iOS may suspend it at any moment afterwards, so it cannot count on
    ///   running again to clear a short notice or to take a resting ring away. The ring
    ///   therefore leaves at once unless the state is one that `outlivesLock`.
    public mutating func next(_ snapshot: StellaRingSnapshot, now: Date, locked: Bool = false) -> Action {
        if locked, !snapshot.phase.outlivesLock {
            guard isShowing else { return .none }
            reset()
            return .end
        }
        let staleAfter = snapshot.phase.isInFlight ? now.addingTimeInterval(inFlightStaleAfter) : nil
        guard isShowing else {
            // Never raise the ring just to say nothing is happening.
            guard snapshot.phase != .idle else { return .none }
            isShowing = true
            shown = snapshot
            restingSince = nil
            return .start(snapshot, staleAfter: staleAfter)
        }
        if snapshot.phase == .idle {
            let since = restingSince ?? now
            restingSince = since
            if now.timeIntervalSince(since) >= restLinger {
                reset()
                return .end
            }
        } else {
            restingSince = nil
        }
        // An in-flight state is sent again even when unchanged: that is what keeps it fresh.
        if snapshot == shown, !snapshot.phase.isInFlight { return .none }
        shown = snapshot
        return .update(snapshot, staleAfter: staleAfter)
    }

    /// The ring was removed by the owner or the system, or could not be shown.
    public mutating func reset() {
        isShowing = false
        shown = nil
        restingSince = nil
    }
}

/// Turns the app's readings into Live Activity actions and says when to look again. This is
/// everything the ActivityKit side needs to decide; that side only carries the actions out.
public struct StellaRingLiveDriver: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public var action: StellaRingLivePolicy.Action
        /// Call `tick` at this time if nothing is reported first.
        public var recheckAt: Date?
    }

    public private(set) var policy: StellaRingLivePolicy
    public private(set) var inputs = StellaRingInputs()
    /// NetRunner was locked at the last report.
    public private(set) var locked = false

    public init(policy: StellaRingLivePolicy = StellaRingLivePolicy()) {
        self.policy = policy
    }

    /// The app's state changed, or it locked or unlocked. While NetRunner is locked nothing
    /// is being recorded, written or spoken, whatever a console that is still winding down
    /// reports, and the ring is shown only for what `outlivesLock`.
    public mutating func report(_ inputs: StellaRingInputs, locked: Bool = false, now: Date) -> Step {
        self.locked = locked
        self.inputs = locked ? inputs.endedByLock(at: now) : inputs
        return tick(now: now)
    }

    /// Time passed with no new report: a short-lived state may have run out, the ring may be
    /// due to leave, or an in-flight state may need refreshing so it is not marked out of date.
    public mutating func tick(now: Date) -> Step {
        let resolved = StellaRingPresence.resolve(inputs, now: now)
        let action = policy.next(resolved.snapshot, now: now, locked: locked)
        // With no ring on screen there is nothing that time alone will change.
        guard policy.isShowing else { return Step(action: action, recheckAt: nil) }
        var times = [resolved.recheckAt, policy.recheckAt].compactMap { $0 }
        if policy.isShowing, resolved.snapshot.phase.isInFlight {
            times.append(now.addingTimeInterval(policy.inFlightStaleAfter / 2))
        }
        return Step(action: action, recheckAt: times.min())
    }

    /// The owner or the system removed the ring, or it could not be shown. It may be raised
    /// again by the next state that is not rest.
    public mutating func surfaceLost() {
        policy.reset()
    }
}

/// A snapshot as a surface should present it, given whether the system has marked it out of
/// date. A reading that is out of date never claims to be current: the ring loses its color,
/// and the words say it is the last known state.
public struct StellaRingReading: Equatable, Sendable {
    public let snapshot: StellaRingSnapshot
    public let isStale: Bool

    public init(_ snapshot: StellaRingSnapshot, isStale: Bool) {
        self.snapshot = snapshot
        self.isStale = isStale
    }

    public var phase: StellaRingPhase { snapshot.phase }

    public var label: String {
        isStale ? "Last known: \(snapshot.phase.label)" : snapshot.phase.label
    }

    public var detail: String {
        isStale ? "Not updated recently. Open NetRunner to refresh." : snapshot.detail
    }

    /// nil when out of date: draw the ring without color.
    public var tone: StellaRingTone? { isStale ? nil : snapshot.phase.tone }

    public var symbol: String { isStale ? "clock.arrow.circlepath" : snapshot.phase.symbol }

    /// The number worth showing beside the ring, if any.
    public var count: Int? {
        guard !isStale else { return nil }
        switch snapshot.phase {
        case .agentWorking: return snapshot.agentTasks > 0 ? snapshot.agentTasks : nil
        case .waitingForApproval: return snapshot.approvalsWaiting > 0 ? snapshot.approvalsWaiting : nil
        default: return nil
        }
    }

    public var accessibilityLabel: String { "Stella, \(label). \(detail)" }
}

/// Notes how Stella's last turn ended, so the ring can say "Done" or "Interrupted" for a
/// moment. A turn is open while a reply is being written or spoken. It is fed the app's
/// two facts whenever either changes, and told when the owner stops her.
///
/// Recording and transcribing are the owner's half of the exchange: they never open a turn,
/// so a recording that is thrown away is not reported as "Done".
public struct StellaRingTurnTracker: Equatable, Sendable {
    public private(set) var lastTurn: StellaRingTurnEnd?
    public private(set) var isOpen = false
    private var cutShort = false
    private var stoppedOnLeaving = false

    public init() {}

    /// - Parameters:
    ///   - replying: a reply is being generated now.
    ///   - speaking: Stella is speaking now.
    public mutating func update(replying: Bool, speaking: Bool, at now: Date) {
        if replying || speaking {
            if !isOpen {
                isOpen = true
                cutShort = false
                stoppedOnLeaving = false
            }
            return
        }
        guard isOpen else { return }
        isOpen = false
        lastTurn = StellaRingTurnEnd(cutShort ? .interrupted : stoppedOnLeaving ? .stoppedOnLeaving : .completed, at: now)
        cutShort = false
        stoppedOnLeaving = false
    }

    /// NetRunner left the foreground, or locked, while a reply was open: it stops the reply
    /// there, so the reply did not finish. Does nothing between turns.
    public mutating func leftForeground() {
        if isOpen { stoppedOnLeaving = true }
    }

    /// The owner stopped Stella: Stop, or talking over her. Does nothing between turns.
    public mutating func ownerInterrupted() {
        if isOpen { cutShort = true }
    }
}
