#if DEBUG
import Foundation

// Unified event & attention pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the REAL interpretation engine in the iOS runtime against an injected, mixed batch of events
// (the mandate explicitly permits injected events/fixtures where live ingestion is unavailable). Proves
// that Stella interprets rather than forwards: it deduplicates, classifies by the founder's event->behavior
// table, prioritizes, and — fail-closed — never auto-acts on a consequential commitment, always escalates a
// security incident, requests authentication for an auth challenge, and surfaces the unclassifiable.
enum NetRunnerAttentionSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        func e(_ src: NRAttentionSource, _ cat: NRAttentionCategory, _ sev: NRAttentionSeverity,
               _ key: String, _ off: TimeInterval) -> NRAttentionEvent {
            NRAttentionEvent(source: src, category: cat, severity: sev, summary: "\(src.rawValue):\(cat.rawValue)",
                             dedupeKey: key, at: t.addingTimeInterval(off))
        }
        // A realistic morning batch, including a duplicated deploy alert.
        let batch: [NRAttentionEvent] = [
            e(.email, .routine, .low, "mail-1", 0),
            e(.deploy, .recoverableFailure, .medium, "deploy-42", 10),
            e(.deploy, .recoverableFailure, .high, "deploy-42", 20),     // duplicate of the same failure
            e(.crm, .importantResponse, .medium, "crm-7", 30),
            e(.security, .securityIncident, .high, "sec-1", 40),
            e(.auth, .authChallenge, .medium, "auth-portal", 50),
            e(.arc, .completedTask, .info, "task-9", 60),
            e(.crm, .financialCommitment, .low, "invoice-3", 70),        // must NOT auto-act
            e(.system, .unknown, .medium, "weird-1", 80),
        ]

        let triaged = NetRunnerAttention.triage(batch)

        // 1) The duplicate deploy alert collapsed into one item, keeping the higher severity.
        let deployItems = triaged.filter { $0.event.dedupeKey == "deploy-42" }
        guard deployItems.count == 1, deployItems[0].collapsed == 2, deployItems[0].event.severity == .high,
              deployItems[0].disposition == .actWithinAuthority else {
            return .init(ok: false, summary: "ATTENTION dedup/classify deploy wrong")
        }
        // 2) Fail-closed: the financial commitment requests authorization, never acts.
        guard let fin = triaged.first(where: { $0.event.dedupeKey == "invoice-3" }),
              fin.disposition == .requestAuthorization else {
            return .init(ok: false, summary: "ATTENTION financial not gated")
        }
        // 3) Security escalates; auth challenge requests authentication; unknown is surfaced (notify).
        guard triaged.first(where: { $0.event.dedupeKey == "sec-1" })?.disposition == .escalate,
              triaged.first(where: { $0.event.dedupeKey == "auth-portal" })?.disposition == .requestAuthentication,
              triaged.first(where: { $0.event.dedupeKey == "weird-1" })?.disposition == .notify else {
            return .init(ok: false, summary: "ATTENTION escalate/auth/unknown wrong")
        }
        // 4) Prioritization: the security escalation is first; the routine email processes without interrupt.
        guard triaged.first?.disposition == .escalate,
              triaged.first(where: { $0.event.dedupeKey == "mail-1" })?.disposition == .process else {
            return .init(ok: false, summary: "ATTENTION priority wrong")
        }
        // 5) Interruptions are exactly the ones needing judgment/auth/awareness/escalation (not background).
        let interrupts = NetRunnerAttention.interrupting(batch)
        // escalate(sec) + requestAuthentication(auth) + requestAuthorization(invoice) + notify(crm) + notify(unknown)
        guard interrupts.count == 5, interrupts.allSatisfy({ $0.disposition.interrupts }),
              interrupts.first?.disposition == .escalate else {
            return .init(ok: false, summary: "ATTENTION interrupt set wrong (\(interrupts.count))")
        }
        // 6) Background items (deploy correction + mail + completed task) do not interrupt.
        let background = triaged.filter { !$0.disposition.interrupts }
        guard background.count == 3 else { return .init(ok: false, summary: "ATTENTION background set wrong") }

        return .init(ok: true, summary: "ATTENTION PASS interpret+dedup+prioritize+failclosed")
        #else
        return .init(ok: false, summary: "ATTENTION simulator only")
        #endif
    }
}
#endif
