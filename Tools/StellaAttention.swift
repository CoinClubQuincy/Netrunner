import Foundation

// Voice-native access to the attention interpretation engine (requirement #4 applied to #1): the operator
// (or a delegated process supplying events) asks Stella what needs attention, and Stella returns the
// deduplicated, classified, prioritized triage — what it will handle in the background, what it is acting
// on within authority, and what needs the owner's judgment, authentication or authorization.
//
// This is read-only interpretation (observe tier): it classifies and orders events, it does not itself
// perform any consequential action — each disposition names what SHOULD happen, and the consequential ones
// (requestAuthorization / requestAuthentication / escalate) are carried out through their own gated tools.
// Events are supplied inline (by ARC's event bridge or a fixture); live per-source ingestion is a separate
// owner/infra-gated integration.
enum StellaAttention {
    private static let allowedKeys: Set<String> = ["action", "events"]

    private static func parseEvent(_ raw: [String: Any]) -> NRAttentionEvent? {
        guard let srcStr = raw["source"] as? String, let source = NRAttentionSource(rawValue: srcStr),
              let catStr = raw["category"] as? String, let category = NRAttentionCategory(rawValue: catStr),
              let summary = raw["summary"] as? String, !summary.isEmpty,
              let dedupeKey = raw["dedupe_key"] as? String, !dedupeKey.isEmpty else { return nil }
        // severity accepts a name ("high") or an int (0-4); defaults to medium.
        let severity: NRAttentionSeverity
        if let s = raw["severity"] as? String {
            switch s.lowercased() {
            case "info": severity = .info; case "low": severity = .low; case "medium": severity = .medium
            case "high": severity = .high; case "critical": severity = .critical
            default: return nil
            }
        } else if let n = raw["severity"] as? Int, let s = NRAttentionSeverity(rawValue: n) {
            severity = s
        } else { severity = .medium }
        return NRAttentionEvent(source: source, category: category, severity: severity,
                                summary: summary, dedupeKey: dedupeKey, at: Date())
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-attention",
            description: "Interpret a batch of world events into what needs the owner's attention. "
                + "action=triage deduplicates, classifies (routine/importantResponse/recoverableFailure/securityIncident/"
                + "authChallenge/completedTask/contradiction/financialCommitment/contractualCommitment/unknown), prioritizes, "
                + "and returns each event's disposition (process | actWithinAuthority | notify | requestClarification | "
                + "requestAuthorization | requestAuthentication | escalate) plus whether it should interrupt the owner now. "
                + "Read-only: it decides what should happen; consequential actions are carried out through their own gated tools. "
                + "Requires an unlocked session.",
            parameters: "action: triage; "
                + "events: array of {source, category, severity?(info|low|medium|high|critical), summary, dedupe_key}",
            requiredParameters: ["action", "events"], skipFollowUp: true,
            execute: { args in
                guard Set(args.keys).isSubset(of: allowedKeys),
                      let action = args["action"] as? String, action.lowercased() == "triage",
                      let rawEvents = args["events"] as? [[String: Any]] else { throw StellaDeviceError.invalid }
                try await StellaAppLock.requireUnlocked()
                guard !rawEvents.isEmpty, rawEvents.count <= 500 else {
                    return failurePayload(error: "Provide 1–500 events to triage.")
                }
                let events = rawEvents.compactMap(parseEvent)
                guard events.count == rawEvents.count else {
                    return failurePayload(error: "One or more events were malformed (check source, category, summary, dedupe_key).")
                }
                let triaged = NetRunnerAttention.triage(events)
                let items: [[String: Any]] = triaged.map {
                    ["summary": $0.event.summary, "source": $0.event.source.rawValue,
                     "category": $0.event.category.rawValue, "severity": $0.event.severity.rawValue,
                     "disposition": $0.disposition.rawValue, "interrupts": $0.disposition.interrupts,
                     "collapsed": $0.collapsed]
                }
                let interrupting = triaged.filter { $0.disposition.interrupts }.count
                return successPayload(result: "\(triaged.count) distinct item(s); \(interrupting) need your attention now.",
                                      extras: ["items": items, "interrupting": interrupting, "total": triaged.count])
            }))
    }
}
