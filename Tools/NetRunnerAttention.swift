import Foundation

// Unified event & attention management (requirement #1): the interpretation layer that turns a stream of
// events from the connected world (email, CRM, calendar, GitHub, deploys, infrastructure, security, auth
// challenges, ARC task outcomes) into Stella's behavior. Stella does NOT merely forward notifications; it
// deduplicates, classifies by significance, prioritizes, and decides — for each event — whether to handle
// it in the background, act within established authority, inform the owner, or interrupt for judgment,
// authentication or authorization.
//
// This is the interpretation CORE, exercised with injected events/fixtures (the live ingestion of each
// source through ARC is a separate, owner/infra-gated integration). Pure Foundation, independently
// testable. Fail-closed: anything consequential (financial/contractual/destructive) ALWAYS requires
// explicit owner authorization and is never auto-acted; security incidents escalate; unknown/ambiguous
// events are surfaced to the owner, never silently processed or acted upon.

enum NRAttentionSource: String, Codable, CaseIterable, Sendable {
    case email, crm, calendar, github, deploy, infrastructure, security, auth, arc, task, system
}

// What kind of thing happened — the semantic category that drives Stella's behavior (the founder's
// event -> behavior table).
enum NRAttentionCategory: String, Codable, CaseIterable, Sendable {
    case routine              // ordinary email / low-signal update -> contextualize in background
    case importantResponse    // a customer / counterparty response that matters -> research+prepare+notify
    case recoverableFailure   // a deploy/infra failure with an authorized correction -> act within authority
    case securityIncident     // unresolved security problem -> escalate immediately
    case authChallenge        // a login / auth step requiring the owner -> request owner interaction
    case completedTask        // a background task finished -> record the result
    case contradiction        // conflicting requirements/instructions -> request clarification
    case financialCommitment  // money movement -> request explicit authorization
    case contractualCommitment// a binding commitment -> request explicit authorization
    case unknown              // unclassified -> fail-closed to owner awareness
}

enum NRAttentionSeverity: Int, Codable, Comparable, Sendable {
    case info = 0, low = 1, medium = 2, high = 3, critical = 4
    static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
}

// Stella's decided behavior for an event.
enum NRAttentionDisposition: String, Codable, Sendable {
    case process               // handle/contextualize in the background; no interruption
    case actWithinAuthority    // initiate already-authorized corrective work; no interruption
    case notify                // inform the owner (awareness); no decision required
    case requestClarification  // contradictory/ambiguous -> ask the owner
    case requestAuthorization  // consequential (financial/contractual/destructive) -> explicit owner authorization
    case requestAuthentication // an auth challenge -> owner performs the authentication
    case escalate              // security / critical -> interrupt immediately

    // Whether this disposition should interrupt the owner now (vs. be handled silently/in background).
    var interrupts: Bool {
        switch self {
        case .process, .actWithinAuthority: return false
        case .notify, .requestClarification, .requestAuthorization, .requestAuthentication, .escalate: return true
        }
    }
    // Urgency rank for prioritization (higher = more urgent).
    var urgency: Int {
        switch self {
        case .escalate: return 6
        case .requestAuthentication: return 5
        case .requestAuthorization: return 4
        case .requestClarification: return 3
        case .actWithinAuthority: return 2
        case .notify: return 1
        case .process: return 0
        }
    }
}

struct NRAttentionEvent: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let source: NRAttentionSource
    let category: NRAttentionCategory
    let severity: NRAttentionSeverity
    let summary: String
    let dedupeKey: String     // events sharing this key within a batch are the same underlying thing
    let at: Date

    init(id: UUID = UUID(), source: NRAttentionSource, category: NRAttentionCategory,
         severity: NRAttentionSeverity, summary: String, dedupeKey: String, at: Date) {
        self.id = id; self.source = source; self.category = category; self.severity = severity
        self.summary = summary; self.dedupeKey = dedupeKey; self.at = at
    }
}

struct NRAttentionItem: Equatable, Sendable {
    let event: NRAttentionEvent
    let disposition: NRAttentionDisposition
    let collapsed: Int        // how many duplicate events this item represents (1 = no duplicates)
}

enum NetRunnerAttention {

    // The classification rule — the founder's event -> behavior table, fail-closed.
    static func disposition(for event: NRAttentionEvent) -> NRAttentionDisposition {
        // Consequential commitments ALWAYS require explicit authorization — never auto-acted, even if
        // low severity. Checked first so nothing downgrades them.
        switch event.category {
        case .financialCommitment, .contractualCommitment:
            return .requestAuthorization
        case .securityIncident:
            return .escalate
        case .authChallenge:
            return .requestAuthentication
        case .contradiction:
            return .requestClarification
        case .recoverableFailure:
            // Act within established authority — UNLESS it is critical, which warrants interruption.
            return event.severity >= .critical ? .escalate : .actWithinAuthority
        case .importantResponse:
            return .notify
        case .completedTask:
            return .process
        case .routine:
            // A routine item that is nonetheless high/critical severity is surfaced, not buried.
            return event.severity >= .high ? .notify : .process
        case .unknown:
            // Fail-closed: never silently process or act on something we could not classify.
            return .notify
        }
    }

    // Collapse duplicates (same dedupeKey), keeping the highest-severity representative (latest on a tie)
    // and counting how many were collapsed.
    static func deduplicate(_ events: [NRAttentionEvent]) -> [(event: NRAttentionEvent, count: Int)] {
        var order: [String] = []
        var best: [String: NRAttentionEvent] = [:]
        var counts: [String: Int] = [:]
        for e in events {
            counts[e.dedupeKey, default: 0] += 1
            if let cur = best[e.dedupeKey] {
                if e.severity > cur.severity || (e.severity == cur.severity && e.at > cur.at) {
                    best[e.dedupeKey] = e
                }
            } else {
                best[e.dedupeKey] = e
                order.append(e.dedupeKey)
            }
        }
        return order.map { (best[$0]!, counts[$0]!) }
    }

    // Full triage: deduplicate -> classify -> prioritize (most urgent first; higher severity, then more
    // recent, as tiebreakers). Deterministic ordering.
    static func triage(_ events: [NRAttentionEvent]) -> [NRAttentionItem] {
        let deduped = deduplicate(events)
        let items = deduped.map { NRAttentionItem(event: $0.event, disposition: disposition(for: $0.event), collapsed: $0.count) }
        return items.sorted { a, b in
            if a.disposition.urgency != b.disposition.urgency { return a.disposition.urgency > b.disposition.urgency }
            if a.event.severity != b.event.severity { return a.event.severity > b.event.severity }
            return a.event.at > b.event.at
        }
    }

    // The items that should interrupt the owner now, in priority order.
    static func interrupting(_ events: [NRAttentionEvent]) -> [NRAttentionItem] {
        triage(events).filter { $0.disposition.interrupts }
    }
}
