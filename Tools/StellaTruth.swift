import Foundation

// Stella's truth-maintenance core: an append-only event history, a derived current-state
// projection, intents with verifiable acceptance, reconciliation of reports, causal chains,
// scoped handoffs and proactive attention. Foundation-only and deterministic: every query takes
// `now`, so the same events always yield the same answers (StellaContextBench relies on this).
// The language model never writes here directly; the app records observations, owner decisions,
// handoffs and receipts, and the model receives only the scoped, labelled projection.

// MARK: - Scope, sources, evidence

/// Context that belongs together. Nothing crosses scopes: queries, handoffs and attention
/// are always filtered by one scope.
struct StellaScope: Codable, Hashable, Sendable, CustomStringConvertible {
    let project: String
    let account: String
    var description: String { "\(project)/\(account)" }
}

/// How much a source can be trusted about the state of the world, highest first.
enum StellaSourceAuthority: Int, Codable, Comparable, Sendable, CaseIterable {
    case inference = 0   // Stella's or a model's own reasoning
    case agent = 1       // an agent or tool reporting its own work ("done", "deployed")
    case system = 2      // a system reporting its own observed state (health check, CI)
    case verifier = 3    // an independent check of the effect (test run, read-back, receipt match)
    case owner = 4       // the founder's explicit decision or statement
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Where the evidence was produced. Fixture and simulator evidence never counts as device evidence.
enum StellaEvidenceClass: String, Codable, Sendable {
    case automated, simulator, fixture, live, device, owner, reported, inferred
}

enum StellaEventKind: String, Codable, Sendable {
    case observation     // something was seen to be true at `observedAt`
    case claim           // someone asserts something without independent evidence
    case decision        // the owner decided something (rules, plans, choices)
    case handoff         // context was sent to another system
    case receipt         // that system answered
    case verification    // an independent check of an effect
    case retraction      // an earlier event is withdrawn (never deleted)
}

/// One immutable entry in the history. Never edited or removed; corrections are new events.
struct StellaTruthEvent: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let sequence: Int
    let kind: StellaEventKind
    let scope: StellaScope
    let subject: String          // canonical entity, e.g. "netrunner.gateway", "duo.ota-install"
    let attribute: String        // e.g. "status", "version", "deadline"
    let value: String
    let source: String           // canonical reporter, e.g. "arc.aip", "mac.gateway", "founder", "agent.codex"
    let authority: StellaSourceAuthority
    let evidence: StellaEvidenceClass
    let observedAt: Date
    let recordedAt: Date
    let validFor: TimeInterval?  // freshness: after this the value is STALE until revalidated
    let causedBy: [UUID]
    let intentID: UUID?
    let retracts: UUID?
    let note: String
}

// MARK: - Current-state projection

enum StellaBeliefStatus: String, Codable, Sendable {
    case current = "CURRENT"
    case stale = "STALE"
    case conflicted = "CONFLICTED"
    case unverified = "UNVERIFIED"
    case unknown = "UNKNOWN"
}

struct StellaBelief: Equatable, Sendable {
    let scope: StellaScope
    let subject: String
    let attribute: String
    let status: StellaBeliefStatus
    let value: String?
    let basis: StellaTruthEvent?          // the event the value comes from
    let competing: [StellaTruthEvent]     // equally authoritative, fresh, different values
    let disputedBy: [StellaTruthEvent]    // lower-authority disagreement (noted, not decisive)
    let reasons: [String]

    var key: String { "\(subject).\(attribute)" }
}

// MARK: - Intents

struct StellaAcceptance: Codable, Equatable, Sendable {
    let subject: String
    let attribute: String
    let expected: String
}

struct StellaIntent: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let scope: StellaScope
    let objective: String
    let desiredOutcome: String
    let constraints: [String]
    let urgency: String
    let authority: String              // who may approve consequential steps
    let tradeoffs: [String]
    let acceptance: [StellaAcceptance] // "done" means every one is independently verified
    let createdAt: Date
}

enum StellaIntentStatus: String, Codable, Sendable {
    case open = "OPEN"
    case inProgress = "IN_PROGRESS"
    case claimedNotVerified = "CLAIMED_NOT_VERIFIED"
    case blocked = "BLOCKED"
    case failed = "FAILED"
    case done = "DONE_VERIFIED"
}

struct StellaIntentReport: Equatable, Sendable {
    let intent: StellaIntent
    let status: StellaIntentStatus
    let met: [StellaAcceptance]
    let unmet: [(StellaAcceptance, StellaBelief)]
    let nextStep: String

    static func == (a: Self, b: Self) -> Bool {
        a.intent == b.intent && a.status == b.status && a.met == b.met && a.nextStep == b.nextStep
            && a.unmet.map(\.0) == b.unmet.map(\.0)
    }
}

// MARK: - Reconciliation, handoff, attention

enum StellaReconciliation: String, Codable, Sendable {
    case advanced = "ADVANCED", unchanged = "UNCHANGED", regressed = "REGRESSED"
    case contradicted = "CONTRADICTED", blocked = "BLOCKED", unknown = "UNKNOWN", proposed = "PROPOSED"
}

struct StellaHandoff: Codable, Equatable, Sendable {
    let id: UUID
    let target: String
    let scope: StellaScope
    let objective: String
    let desiredOutcome: String
    let constraints: [String]
    let authority: String
    let allowedTools: [String]
    let prohibited: [String]
    let acceptance: [StellaAcceptance]
    let evidence: [String]       // labelled current beliefs, e.g. "[STALE] duo.ota.status = staged (…)"
    let expectedReceipt: String

    var text: String {
        var lines = ["HANDOFF \(id.uuidString.prefix(8)) → \(target) · scope \(scope)",
                     "Objective: \(objective)", "Done when: \(desiredOutcome)"]
        if !constraints.isEmpty { lines.append("Constraints: " + constraints.joined(separator: "; ")) }
        lines.append("Authority: \(authority)")
        if !allowedTools.isEmpty { lines.append("Allowed tools: " + allowedTools.joined(separator: ", ")) }
        if !prohibited.isEmpty { lines.append("Prohibited: " + prohibited.joined(separator: "; ")) }
        lines.append("Acceptance: " + acceptance.map { "\($0.subject).\($0.attribute) = \($0.expected)" }.joined(separator: "; "))
        if !evidence.isEmpty { lines.append("Current evidence:"); lines += evidence.map { "  " + $0 } }
        lines.append("Reply with: \(expectedReceipt)")
        return lines.joined(separator: "\n")
    }
}

struct StellaAttentionItem: Equatable, Sendable {
    enum Kind: String, Sendable { case conflict, stale, unverifiedCompletion, partialProgress, ruleConflict, blocked }
    let kind: Kind
    let scope: StellaScope
    let message: String
}

// MARK: - The store

/// Append-only history with deterministic projections. Thread-safe; persistence is the caller's
/// (see `StellaTruthPersistence`).
final class StellaTruthStore: @unchecked Sendable {
    static let schemaVersion = 1
    private let lock = NSLock()
    private var events: [StellaTruthEvent] = []
    private var intents: [UUID: StellaIntent] = [:]

    init(events: [StellaTruthEvent] = [], intents: [StellaIntent] = []) {
        self.events = events.sorted { $0.sequence < $1.sequence }
        for i in intents { self.intents[i.id] = i }
    }

    var allEvents: [StellaTruthEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var allIntents: [StellaIntent] { lock.lock(); defer { lock.unlock() }; return intents.values.sorted { $0.createdAt < $1.createdAt } }

    // MARK: Recording

    @discardableResult
    func record(_ kind: StellaEventKind, scope: StellaScope, subject: String, attribute: String = "status",
                value: String, source: String, authority: StellaSourceAuthority, evidence: StellaEvidenceClass,
                observedAt: Date, recordedAt: Date? = nil, validFor: TimeInterval? = nil, causedBy: [UUID] = [],
                intentID: UUID? = nil, retracts: UUID? = nil, note: String = "") -> StellaTruthEvent {
        lock.lock(); defer { lock.unlock() }
        let e = StellaTruthEvent(id: UUID(), sequence: (events.last?.sequence ?? 0) + 1, kind: kind, scope: scope,
                                 subject: subject, attribute: attribute, value: value, source: source,
                                 authority: authority, evidence: evidence, observedAt: observedAt,
                                 recordedAt: recordedAt ?? observedAt, validFor: validFor, causedBy: causedBy,
                                 intentID: intentID, retracts: retracts, note: note)
        events.append(e)
        return e
    }

    func add(_ intent: StellaIntent) { lock.lock(); intents[intent.id] = intent; lock.unlock() }

    // MARK: History

    func history(_ scope: StellaScope, subject: String? = nil, attribute: String? = nil) -> [StellaTruthEvent] {
        allEvents.filter { $0.scope == scope && (subject == nil || $0.subject == subject) && (attribute == nil || $0.attribute == attribute) }
    }

    /// Full-text search over one scope's history (case-insensitive), newest first.
    func search(_ scope: StellaScope, _ query: String) -> [StellaTruthEvent] {
        let terms = query.lowercased().split(separator: " ").map(String.init).filter { $0.count > 2 }
        guard !terms.isEmpty else { return [] }
        return history(scope).filter { e in
            let hay = "\(e.subject) \(e.attribute) \(e.value) \(e.note) \(e.source)".lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }.reversed()
    }

    // MARK: Projection

    func belief(_ scope: StellaScope, _ subject: String, _ attribute: String = "status", now: Date) -> StellaBelief {
        let all = history(scope, subject: subject, attribute: attribute)
        let retracted = Set(allEvents.filter { $0.scope == scope }.compactMap(\.retracts))
        let live = all.filter { !retracted.contains($0.id) && $0.kind != .retraction && $0.kind != .handoff }
        guard !live.isEmpty else {
            return StellaBelief(scope: scope, subject: subject, attribute: attribute, status: .unknown, value: nil,
                                basis: nil, competing: [], disputedBy: [], reasons: ["no evidence recorded in \(scope)"])
        }
        // The latest word from each source.
        var latest: [String: StellaTruthEvent] = [:]
        for e in live where latest[e.source].map({ e.observedAt >= $0.observedAt }) ?? true { latest[e.source] = e }
        let fresh = latest.values.filter { !Self.isStale($0, now: now) }
        let pool = fresh.isEmpty ? Array(latest.values) : fresh
        let top = pool.map(\.authority).max()!
        let leaders = pool.filter { $0.authority == top }.sorted { ($0.observedAt, $0.sequence) > ($1.observedAt, $1.sequence) }
        let basis = leaders[0]
        let competing = leaders.dropFirst().filter { $0.value != basis.value }
        let disputed = pool.filter { $0.authority < top && $0.value != basis.value && $0.observedAt >= basis.observedAt }
        var reasons = ["\(basis.value) per \(basis.source) (\(basis.authority), \(basis.evidence.rawValue)) observed \(Self.stamp(basis.observedAt))"]
        let status: StellaBeliefStatus
        if !competing.isEmpty {
            status = .conflicted
            reasons.append("equally authoritative sources disagree: " + competing.map { "\($0.source) says \($0.value) (\(Self.stamp($0.observedAt)))" }.joined(separator: "; "))
            reasons.append("needs: an independent verification or an owner decision on which source is authoritative")
        } else if fresh.isEmpty {
            status = .stale
            reasons.append("last validated \(Self.stamp(basis.observedAt)); freshness window \(Int((basis.validFor ?? 0) / 60)) min has passed")
            reasons.append("needs: revalidation before it is used as current")
        } else if basis.authority <= .agent || basis.kind == .claim {
            status = .unverified
            reasons.append("reported by \(basis.source) without independent verification")
        } else {
            status = .current
        }
        for d in disputed { reasons.append("disputed by \(d.source) (\(d.authority)): \(d.value)") }
        return StellaBelief(scope: scope, subject: subject, attribute: attribute, status: status, value: basis.value,
                            basis: basis, competing: Array(competing), disputedBy: disputed, reasons: reasons)
    }

    /// Every (subject, attribute) known in a scope, projected.
    func state(_ scope: StellaScope, now: Date) -> [StellaBelief] {
        var keys: [String: (String, String)] = [:]
        for e in history(scope) where e.kind != .handoff { keys["\(e.subject)\u{1}\(e.attribute)"] = (e.subject, e.attribute) }
        return keys.values.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { belief(scope, $0.0, $0.1, now: now) }
    }

    static func isStale(_ e: StellaTruthEvent, now: Date) -> Bool {
        guard let ttl = e.validFor else { return false }
        return now.timeIntervalSince(e.observedAt) > ttl
    }

    // MARK: Intents

    func report(_ intent: StellaIntent, now: Date) -> StellaIntentReport {
        var met: [StellaAcceptance] = [], unmet: [(StellaAcceptance, StellaBelief)] = []
        var claimed = false, blocked = false, failed = false
        for a in intent.acceptance {
            let b = belief(intent.scope, a.subject, a.attribute, now: now)
            if b.status == .current, b.value == a.expected, let basis = b.basis, basis.authority >= .system {
                met.append(a)
            } else {
                unmet.append((a, b))
                if b.value == a.expected && b.status == .unverified { claimed = true }
                if b.value == "blocked" { blocked = true }
                if b.value == "failed" && b.status != .stale { failed = true }
            }
        }
        let status: StellaIntentStatus
        if unmet.isEmpty { status = .done }
        else if failed { status = .failed }
        else if blocked { status = .blocked }
        else if claimed { status = .claimedNotVerified }
        else if !met.isEmpty || unmet.contains(where: { $0.1.status != .unknown }) { status = .inProgress }
        else { status = .open }
        let next: String
        if let (a, b) = unmet.first {
            switch b.status {
            case .unverified: next = "independently verify \(a.subject).\(a.attribute) (claimed \(b.value ?? "?") by \(b.basis?.source ?? "?"))"
            case .stale: next = "revalidate \(a.subject).\(a.attribute); last evidence is stale"
            case .conflicted: next = "resolve the conflict on \(a.subject).\(a.attribute)"
            case .unknown: next = "obtain evidence for \(a.subject).\(a.attribute)"
            case .current: next = b.value == "blocked" ? "clear the blocker on \(a.subject)" : "\(a.subject).\(a.attribute) is \(b.value ?? "?"), expected \(a.expected)"
            }
        } else { next = "none: every acceptance criterion is independently verified" }
        return StellaIntentReport(intent: intent, status: status, met: met, unmet: unmet, nextStep: next)
    }

    // MARK: Reconciliation

    /// Classify an incoming report against what was believed before it, then record it.
    func reconcile(_ incoming: StellaTruthEvent, now: Date) -> StellaReconciliation {
        let before = belief(incoming.scope, incoming.subject, incoming.attribute, now: now)
        let verdict: StellaReconciliation
        let expected = allIntents.filter { $0.scope == incoming.scope }.flatMap(\.acceptance)
            .first { $0.subject == incoming.subject && $0.attribute == incoming.attribute }?.expected
        if incoming.value == "blocked" { verdict = .blocked }
        else if incoming.kind == .claim || incoming.authority <= .agent {
            if let b = before.basis, b.authority > incoming.authority, before.status == .current, b.value != incoming.value {
                verdict = .contradicted
            } else { verdict = .proposed }
        } else if before.status == .unknown { verdict = incoming.value == expected ? .advanced : .unknown }
        else if before.value == incoming.value { verdict = .unchanged }
        else if let b = before.basis, b.authority > incoming.authority, before.status == .current { verdict = .contradicted }
        else if let exp = expected { verdict = incoming.value == exp ? .advanced : (before.value == exp ? .regressed : .advanced) }
        else { verdict = .advanced }
        lock.lock()
        let e = StellaTruthEvent(id: incoming.id, sequence: (events.last?.sequence ?? 0) + 1, kind: incoming.kind,
                                 scope: incoming.scope, subject: incoming.subject, attribute: incoming.attribute,
                                 value: incoming.value, source: incoming.source, authority: incoming.authority,
                                 evidence: incoming.evidence, observedAt: incoming.observedAt, recordedAt: now,
                                 validFor: incoming.validFor, causedBy: incoming.causedBy, intentID: incoming.intentID,
                                 retracts: incoming.retracts, note: incoming.note)
        events.append(e)
        lock.unlock()
        return verdict
    }

    // MARK: Causality and explanation

    /// "A because B, which was caused by C": walks `causedBy` back from the current basis.
    func explainCause(_ scope: StellaScope, _ subject: String, _ attribute: String = "status", now: Date) -> String {
        let b = belief(scope, subject, attribute, now: now)
        guard let basis = b.basis else { return "\(subject).\(attribute) is UNKNOWN: no evidence in \(scope)." }
        let byID = Dictionary(uniqueKeysWithValues: history(scope).map { ($0.id, $0) })
        var chain: [StellaTruthEvent] = [], frontier = basis.causedBy, seen = Set<UUID>()
        while let id = frontier.first {
            frontier.removeFirst()
            guard !seen.contains(id), let e = byID[id] else { continue }
            seen.insert(id); chain.append(e); frontier += e.causedBy
        }
        var s = "\(subject).\(attribute) is \(basis.value) [\(b.status.rawValue)]"
        for (i, e) in chain.enumerated() {
            s += (i == 0 ? " because " : ", which was caused by ") + "\(e.subject).\(e.attribute) was \(e.value) (\(e.source))"
        }
        if b.status != .current { s += ". Conclusion is \(b.status.rawValue.lowercased()): " + b.reasons.dropFirst().joined(separator: "; ") }
        return s + "."
    }

    /// Why Stella believes something, what could change it, and what to do next.
    func why(_ scope: StellaScope, _ subject: String, _ attribute: String = "status", now: Date) -> [String] {
        let b = belief(scope, subject, attribute, now: now)
        var out = ["\(b.key) = \(b.value ?? "?") [\(b.status.rawValue)]"] + b.reasons
        if let basis = b.basis {
            let higher = StellaSourceAuthority.allCases.filter { $0 > basis.authority }.map { "\($0)" }
            out.append("would change if: " + (higher.isEmpty ? "the owner records a different decision" : "a fresh \(higher.joined(separator: " or ")) report says otherwise")
                + (basis.validFor != nil ? ", or the value goes stale" : ""))
        }
        return out
    }

    // MARK: Handoff

    func handoff(_ intent: StellaIntent, to target: String, allowedTools: [String], prohibited: [String],
                 now: Date, maxEvidence: Int = 12) -> StellaHandoff {
        let subjects = Set(intent.acceptance.map(\.subject))
        let relevant = state(intent.scope, now: now).filter { subjects.contains($0.subject) }
        let evidence = relevant.prefix(maxEvidence).map { b in
            "[\(b.status.rawValue)] \(b.key) = \(b.value ?? "?") (\(b.basis.map { "\($0.source), \(Self.stamp($0.observedAt))" } ?? "no source"))"
        }
        let h = StellaHandoff(id: UUID(), target: target, scope: intent.scope, objective: intent.objective,
                              desiredOutcome: intent.desiredOutcome, constraints: intent.constraints, authority: intent.authority,
                              allowedTools: allowedTools, prohibited: prohibited, acceptance: intent.acceptance,
                              evidence: Array(evidence),
                              expectedReceipt: "a receipt naming handoff \(intent.id.uuidString.prefix(8)), what was changed, and evidence Stella can verify independently")
        record(.handoff, scope: intent.scope, subject: "handoff.\(target)", attribute: "sent", value: h.id.uuidString,
               source: "stella", authority: .system, evidence: .automated, observedAt: now, intentID: intent.id,
               note: "objective: \(intent.objective)")
        return h
    }

    // MARK: Attention

    /// What deserves the owner's attention now, in one scope, without noise: conflicts, stale
    /// evidence an intent depends on, unverified completion claims, partial progress, owner-rule conflicts.
    func attention(_ scope: StellaScope, now: Date) -> [StellaAttentionItem] {
        var items: [StellaAttentionItem] = []
        let beliefs = state(scope, now: now)
        for b in beliefs where b.status == .conflicted {
            items.append(.init(kind: .conflict, scope: scope, message: "Sources disagree on \(b.key): " + b.reasons.dropFirst().first!))
        }
        let rules = beliefs.filter { $0.subject.hasPrefix("rule.") && $0.basis?.authority == .owner }
        for intent in allIntents where intent.scope == scope {
            let r = report(intent, now: now)
            for (a, b) in r.unmet where b.status == .stale {
                items.append(.init(kind: .stale, scope: scope, message: "“\(intent.objective)” relies on \(a.subject).\(a.attribute), last validated \(b.basis.map { Self.stamp($0.observedAt) } ?? "?"); it needs revalidation."))
            }
            if r.status == .claimedNotVerified {
                items.append(.init(kind: .unverifiedCompletion, scope: scope, message: "“\(intent.objective)” is reported done but not independently verified: \(r.nextStep)."))
            }
            if !r.met.isEmpty, let blocked = r.unmet.first(where: { $0.1.value == "blocked" }) {
                items.append(.init(kind: .partialProgress, scope: scope, message: "\(r.met.map { "\($0.subject) is \($0.expected)" }.joined(separator: ", ")), but \(blocked.0.subject) is still blocked."))
            } else if r.status == .blocked, let blocked = r.unmet.first(where: { $0.1.value == "blocked" }) {
                items.append(.init(kind: .blocked, scope: scope, message: "“\(intent.objective)” is blocked at \(blocked.0.subject)."))
            }
            for rule in rules {
                let ruleText = rule.value ?? ""
                if intent.constraints.contains(where: { $0.lowercased().contains("override:" + rule.subject) }) { continue }
                if Self.conflicts(rule: ruleText, objective: intent.objective) {
                    items.append(.init(kind: .ruleConflict, scope: scope, message: "“\(intent.objective)” conflicts with your standing rule \(rule.subject): \(ruleText)"))
                }
            }
        }
        return items
    }

    /// Minimal deterministic rule matcher: a rule "no <verb> <object>" or "freeze <object>" conflicts with
    /// an objective that performs that verb on that object.
    static func conflicts(rule: String, objective: String) -> Bool {
        let r = rule.lowercased(), o = objective.lowercased()
        let words = r.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard let k = words.firstIndex(where: { $0 == "no" || $0 == "never" || $0 == "freeze" }), k + 1 < words.count else { return false }
        let rest = words[(k + 1)...].filter { !["the", "a", "to", "on", "any", "until", "before", "after"].contains($0) }
        guard let first = rest.first else { return false }
        func stem(_ w: String) -> String { w.count > 4 && w.hasSuffix("s") ? String(w.dropLast()) : w }
        if words[k] == "freeze" {
            // "freeze deploys …" freezes that activity; the words after it are the condition.
            return o.contains(stem(first))
        }
        // "no/never <verb> <object…>": every word of the prohibited action must appear in the objective.
        return rest.allSatisfy { o.contains(stem($0)) }
    }

    // MARK: Prompt context

    /// The bounded, labelled block given to a reasoning model for one scope. Only current scope,
    /// every value labelled with its status and source; never raw history.
    func contextBlock(_ scope: StellaScope, now: Date, maxBeliefs: Int = 16, maxChars: Int = 2400) -> String {
        var lines = ["[Stella state · \(scope) · \(Self.stamp(now))]"]
        let beliefs = state(scope, now: now).sorted { Self.rank($0.status) < Self.rank($1.status) }
        for b in beliefs.prefix(maxBeliefs) {
            lines.append("\(b.status.rawValue) \(b.key) = \(b.value ?? "?") (\(b.basis.map { "\($0.source), \(Self.stamp($0.observedAt))" } ?? "-"))")
        }
        for i in allIntents where i.scope == scope {
            let r = report(i, now: now)
            lines.append("INTENT \(r.status.rawValue): \(i.objective) → next: \(r.nextStep)")
        }
        for a in attention(scope, now: now).prefix(6) { lines.append("ATTENTION: \(a.message)") }
        lines.append("Rules: state UNKNOWN/STALE/CONFLICTED/UNVERIFIED values as such; never call work done unless DONE_VERIFIED.")
        var text = lines.joined(separator: "\n")
        if text.count > maxChars { text = String(text.prefix(maxChars)) + "\n…" }
        return text
    }

    private static func rank(_ s: StellaBeliefStatus) -> Int {
        switch s { case .conflicted: 0; case .stale: 1; case .unverified: 2; case .current: 3; case .unknown: 4 }
    }

    static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f.string(from: d)
    }
}

// MARK: - Persistence (versioned, local, OS-encrypted; never credentials)

struct StellaTruthSnapshot: Codable, Sendable {
    let schemaVersion: Int
    let events: [StellaTruthEvent]
    let intents: [StellaIntent]
}

enum StellaTruthPersistence {
    enum Failure: Error, Equatable { case unsupportedSchema(Int), credentialLike(String) }

    /// Refuses to persist anything that looks like a credential: the store is memory, not a vault.
    static func encode(_ store: StellaTruthStore) throws -> Data {
        for e in store.allEvents where looksLikeCredential(e.value) || looksLikeCredential(e.note) {
            throw Failure.credentialLike("\(e.subject).\(e.attribute)")
        }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]; enc.dateEncodingStrategy = .iso8601
        return try enc.encode(StellaTruthSnapshot(schemaVersion: StellaTruthStore.schemaVersion,
                                                  events: store.allEvents, intents: store.allIntents))
    }

    static func decode(_ data: Data) throws -> StellaTruthStore {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let snap = try dec.decode(StellaTruthSnapshot.self, from: data)
        guard snap.schemaVersion == StellaTruthStore.schemaVersion else { throw Failure.unsupportedSchema(snap.schemaVersion) }
        return StellaTruthStore(events: snap.events, intents: snap.intents)
    }

    /// Writes atomically with complete file protection (encrypted at rest while the device is locked).
    static func save(_ store: StellaTruthStore, to url: URL) throws {
        let data = try encode(store)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    static func load(from url: URL) throws -> StellaTruthStore {
        guard FileManager.default.fileExists(atPath: url.path) else { return StellaTruthStore() }
        return try decode(Data(contentsOf: url))
    }

    static func looksLikeCredential(_ s: String) -> Bool {
        let patterns = [#"(?i)\bbearer\s+[A-Za-z0-9._~+/-]{16,}"#, #"\bsk-[A-Za-z0-9_-]{16,}"#, #"\bgh[pousr]_[A-Za-z0-9]{20,}"#,
                        #"\bAKIA[0-9A-Z]{16}\b"#, #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, #"(?i)(password|secret|token)\s*[:=]\s*\S{8,}"#]
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }
}

// MARK: - Intelligence source routing

/// Which Intelligence Object answers. LOCAL in Developer Mode or with no remote configured;
/// REMOTE when configured and reachable; FALLBACK (local cache, labelled) when configured but
/// unreachable; UNAVAILABLE when nothing can answer. Remote results never overwrite local
/// history: they enter the store as attributed events and are reconciled.
enum StellaIntelligenceSource: String, Codable, Sendable {
    case local = "LOCAL", remote = "REMOTE", fallback = "FALLBACK", unavailable = "UNAVAILABLE"

    static func route(developerMode: Bool, remoteConfigured: Bool, remoteReachable: Bool, localAvailable: Bool) -> Self {
        if developerMode { return localAvailable ? .local : .unavailable }
        if !remoteConfigured { return localAvailable ? .local : .unavailable }
        if remoteReachable { return .remote }
        return localAvailable ? .fallback : .unavailable
    }
}

// MARK: - Remote Intelligence Object boundary

/// Adapter contract for a remote Intelligence Object. None is configured on this branch: a real
/// adapter (endpoint, credentials, schema) needs the owner's authorization. Until then routing
/// reports LOCAL, and these types are exercised only with fixtures.
protocol StellaRemoteIntelligenceObject: Sendable {
    var id: String { get }
    func fetch(scope: StellaScope, since: Date?) async throws -> [StellaRemoteFact]
}

struct StellaRemoteFact: Codable, Equatable, Sendable {
    let subject: String
    let attribute: String
    let value: String
    let observedAt: Date
    let provenance: String
    let validFor: TimeInterval?
}

enum StellaRemoteError: Error, Equatable { case unreachable, unauthorized, malformed }

struct StellaRemoteSyncResult: Sendable {
    let source: StellaIntelligenceSource
    let imported: [(key: String, verdict: StellaReconciliation)]
    let note: String
}

enum StellaRemoteSync {
    /// Brings a remote object's facts into the local store. They are appended as attributed
    /// observations from `remote.<id>` and reconciled; nothing local is overwritten or deleted,
    /// and the owner's decisions still outrank them. Failure falls back to the local object.
    static func sync(_ store: StellaTruthStore, remote: StellaRemoteIntelligenceObject?, scope: StellaScope,
                     developerMode: Bool, now: Date) async -> StellaRemoteSyncResult {
        guard let remote, !developerMode else {
            return .init(source: .local, imported: [], note: developerMode ? "Developer Mode: local only" : "no remote Intelligence Object configured")
        }
        do {
            let facts = try await remote.fetch(scope: scope, since: store.history(scope).last?.observedAt)
            var verdicts: [(String, StellaReconciliation)] = []
            for f in facts {
                let e = StellaTruthEvent(id: UUID(), sequence: 0, kind: .observation, scope: scope, subject: f.subject,
                                         attribute: f.attribute, value: f.value, source: "remote.\(remote.id)",
                                         authority: .system, evidence: .live, observedAt: f.observedAt, recordedAt: now,
                                         validFor: f.validFor, causedBy: [], intentID: nil, retracts: nil, note: f.provenance)
                verdicts.append(("\(f.subject).\(f.attribute)", store.reconcile(e, now: now)))
            }
            return .init(source: .remote, imported: verdicts.map { (key: $0.0, verdict: $0.1) }, note: "\(facts.count) fact(s) from \(remote.id)")
        } catch {
            store.record(.observation, scope: scope, subject: "io.remote.\(remote.id)", value: "unavailable", source: "stella",
                         authority: .system, evidence: .automated, observedAt: now, validFor: 900, note: "\(error)")
            return .init(source: .fallback, imported: [], note: "\(remote.id) unavailable (\(error)); answering from the local object")
        }
    }
}
