import Foundation

// The logic behind the phone's approval sheet for one waiting action on the Mac. The view draws
// what this holds; every decision is here so it can be tested without a screen.
//
// Rules:
//   - One action at a time. The owner sees the Mac's own preview, word for word, and approves
//     exactly the action that is on screen. Others wait their turn.
//   - Approving means: fingerprint or face, checked for this one action, then one request to the
//     Mac. A check that fails or is cancelled sends nothing and leaves the action on screen.
//   - There is no way to approve with words. Nothing in this file takes text as an answer, so a
//     voice or a line in a tool's output cannot say yes.
//   - Closing the sheet without answering is a no: the Mac is told to drop the action.
//   - If the request to the Mac fails after it was sent, the sheet says it does not know whether
//     the action ran. It never guesses either way.

protocol StellaOwnerVerifying: Sendable {
    /// A fresh fingerprint or face check. `reason` is the app's own fixed sentence.
    func verifyOwner(reason: String) async -> Bool
}

enum StellaGatewayApprovalState: Equatable, Sendable {
    case idle
    /// On screen, waiting for the owner.
    case showing(StellaGatewayPending)
    case verifying(StellaGatewayPending)
    case sending(StellaGatewayPending)
    /// The Mac answered. `outcome` is the Mac's answer, not the phone's opinion.
    case finished(tool: String, outcome: StellaGatewayOutcome)
    case declined(tool: String)
    case expired(tool: String)
    /// The request left the phone and no usable answer came back.
    case unknown(tool: String)
}

struct StellaGatewayApprovalDisplay: Equatable, Sendable {
    let heading: String
    let tool: String
    let rule: String
    /// The Mac's preview, unchanged.
    let preview: String
    let source: String
    let secondsLeft: Int
    let canApprove: Bool
}

actor StellaGatewayApprovalSheet {
    static let verifyReason = "Approve one action on your Mac"
    static let maxWaiting = 8

    private let tools: StellaGatewayTools
    private let verifier: any StellaOwnerVerifying
    private let clock: @Sendable () -> Date
    private(set) var state: StellaGatewayApprovalState = .idle
    private var waiting: [StellaGatewayPending] = []

    init(tools: StellaGatewayTools, verifier: any StellaOwnerVerifying, clock: @escaping @Sendable () -> Date = Date.init) {
        self.tools = tools
        self.verifier = verifier
        self.clock = clock
    }

    var waitingCount: Int { waiting.count }

    private var busy: StellaGatewayPending? {
        switch state {
        case .showing(let p), .verifying(let p), .sending(let p): return p
        default: return nil
        }
    }

    /// A new waiting action from the Mac. Shown now if the sheet is free, otherwise queued.
    /// Returns false when it was not taken (already known, already expired, or the queue is full).
    @discardableResult
    func present(_ pending: StellaGatewayPending) -> Bool {
        guard clock() < pending.expiresAt, busy?.id != pending.id, !waiting.contains(where: { $0.id == pending.id }) else { return false }
        if busy == nil { state = .showing(pending); return true }
        guard waiting.count < Self.maxWaiting else { return false }
        waiting.append(pending)
        return true
    }

    /// What the view draws. Nil when nothing is on screen.
    func display() -> StellaGatewayApprovalDisplay? {
        guard let pending = busy else { return nil }
        let left = max(0, Int(pending.expiresAt.timeIntervalSince(clock()).rounded(.down)))
        let showing: Bool
        if case .showing = state { showing = true } else { showing = false }
        return StellaGatewayApprovalDisplay(heading: pending.title.isEmpty ? "Your Mac asks for approval" : pending.title,
                                            tool: pending.tool, rule: pending.rule, preview: pending.preview,
                                            source: "Written by your Mac. Read it before you approve.",
                                            secondsLeft: left, canApprove: showing && left > 0)
    }

    /// Called by the view's timer. Moves an action whose time ran out off the screen.
    func tick() {
        let now = clock()
        waiting.removeAll { now >= $0.expiresAt }
        if case .showing(let pending) = state, now >= pending.expiresAt { state = .expired(tool: pending.tool) }
    }

    /// The owner pressed Approve on the action that is on screen.
    func approve() async {
        guard case .showing(let pending) = state else { return }
        guard clock() < pending.expiresAt else { state = .expired(tool: pending.tool); return }
        state = .verifying(pending)
        let verified = await verifier.verifyOwner(reason: Self.verifyReason)
        // The sheet may have been closed while the check was up.
        guard case .verifying(let current) = state, current == pending else { return }
        guard verified else { state = .showing(pending); return }
        guard clock() < pending.expiresAt else { state = .expired(tool: pending.tool); return }
        state = .sending(pending)
        do {
            let outcome = try await tools.approve(pending, ownerVerified: true, now: clock())
            state = .finished(tool: pending.tool, outcome: outcome)
        } catch {
            state = .unknown(tool: pending.tool)
        }
    }

    /// The owner pressed Decline, or closed the sheet without answering.
    func decline() async {
        switch state {
        case .showing(let pending), .verifying(let pending):
            state = .declined(tool: pending.tool)
            // If the Mac cannot be reached the action still ends: it expires there by itself.
            _ = try? await tools.decline(pending)
        default: return
        }
    }

    /// The owner has read the result. Shows the next waiting action, if any.
    func next() {
        switch state {
        case .showing, .verifying, .sending: return
        default: break
        }
        let now = clock()
        waiting.removeAll { now >= $0.expiresAt }
        state = waiting.isEmpty ? .idle : .showing(waiting.removeFirst())
    }

    /// One plain sentence for the result screen.
    static func sentence(_ state: StellaGatewayApprovalState) -> String {
        switch state {
        case .idle: return ""
        case .showing: return "Waiting for your answer."
        case .verifying: return "Checking it is you."
        case .sending: return "Sent to your Mac. Waiting for it to finish."
        case .declined: return "Declined. Nothing ran."
        case .expired: return "This request ran out of time. Nothing ran."
        case .unknown: return "Your Mac did not answer. It is not known whether this ran. Check the Mac before trying again."
        case .finished(_, let outcome):
            switch outcome {
            case .done: return "Your Mac reports this done."
            case .failed: return "It ran on your Mac and did not succeed."
            case .refused(let why): return why.isEmpty ? "Your Mac refused. Nothing ran." : why
            case .busy: return "Your Mac is busy with another task. Nothing ran."
            case .off: return "The tools are switched off on your Mac. Nothing ran."
            case .unavailable: return "This Mac does not offer tools. Nothing ran."
            case .approvalRequired: return "Your Mac asks again. Nothing ran yet."
            }
        }
    }
}
