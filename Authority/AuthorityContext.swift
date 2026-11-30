import Foundation

// Minimal context envelope (roadmap §4 retrieval, M5.01).
// Exact project/identity/rule resolution first, then scoped lexical matching.
// Mandatory policy is never chosen by similarity; it comes from exact scope.

struct AuthorityContextEnvelope: Equatable, Sendable {
    var project: AuthorityProject?
    var identities: [AuthorityIdentity]
    var rules: [AuthorityRule]
    var decisions: [AuthorityDecision]
    var relationships: [AuthorityRelationship]
    var missing: [String]
    var policyRevision: Int

    /// Text safe to hand to a model: no credential references, sources cited by ID.
    var promptBlock: String {
        guard let project else {
            return "LOCAL AUTHORITY: no registered project matched this request." + (missing.isEmpty ? "" : " Missing: " + missing.joined(separator: "; "))
        }
        var lines = ["LOCAL AUTHORITY (policy revision \(policyRevision); mandatory rules are enforced by the device, not by you)",
                     "Project: \(project.name) [\(project.id)] - \(project.objective)"]
        for i in identities { lines.append("Identity: \(i.principal) (\(i.kindOfAccount.rawValue), \(i.provider)) [\(i.id)]") }
        for r in rules { lines.append("Rule \(r.id) v\(r.version) \(r.mandatory ? "MANDATORY" : "advisory"): \(r.ruleKind.rawValue) \(r.capability) = \(r.value)") }
        for d in decisions { lines.append("Decision [\(d.id)] \(Self.day(d.decidedAt)): \(d.text)") }
        for r in relationships {
            var status = r.stage
            if r.declined { status += ", DECLINED" }
            if r.optedOut { status += ", OPTED OUT" }
            if let last = r.lastContact { status += ", last contact " + Self.day(last) }
            lines.append("Relationship [\(r.id)] \(r.name): \(status) (checked \(Self.day(r.checkedAt)), source \(r.source))")
        }
        if !missing.isEmpty { lines.append("Missing: " + missing.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    private static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}

enum AuthorityContext {
    static func tokens(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "@" && $0 != "-" }.map(String.init))
    }

    static func resolveProject(_ text: String, in projects: [AuthorityProject]) -> AuthorityProject? {
        let lower = text.lowercased()
        let words = tokens(text)
        let scored = projects.compactMap { p -> (AuthorityProject, Int)? in
            let names = ([p.id, p.name] + p.aliases).map { $0.lowercased() }
            let best = names.map { n -> Int in
                if words.contains(n) { return 3 }
                if n.contains(" ") && lower.contains(n) { return 2 }
                return 0
            }.max() ?? 0
            return best > 0 ? (p, best) : nil
        }
        let top = scored.map(\.1).max()
        let winners = scored.filter { $0.1 == top }
        return winners.count == 1 ? winners[0].0 : nil
    }

    static func envelope(for text: String, store: AuthorityStore, projectHint: String? = nil) throws -> AuthorityContextEnvelope {
        let projects = try store.all(AuthorityProject.self)
        let project = projectHint.flatMap { id in projects.first { $0.id == id } } ?? resolveProject(text, in: projects)
        var missing: [String] = []
        guard let project else {
            if !projects.isEmpty { missing.append("which project this request belongs to") }
            return AuthorityContextEnvelope(project: nil, identities: [], rules: [], decisions: [], relationships: [],
                                            missing: missing, policyRevision: store.policyRevision)
        }
        let identities = try store.all(AuthorityIdentity.self).filter { project.identityIDs.contains($0.id) && $0.projectIDs.contains(project.id) }
        if identities.isEmpty { missing.append("a verified identity for \(project.name)") }
        let rules = try store.all(AuthorityRule.self).filter { $0.active && ($0.projectID == nil || $0.projectID == project.id) }
        let allDecisions = try store.all(AuthorityDecision.self).filter { $0.projectID == project.id }
        let superseded = Set(allDecisions.compactMap(\.supersedes))
        let decisions = allDecisions.filter { !superseded.contains($0.id) }.sorted { $0.decidedAt > $1.decidedAt }
        let words = tokens(text)
        let lower = text.lowercased()
        let relationships = try store.all(AuthorityRelationship.self).filter { r in
            r.projectID == project.id && (([r.name] + r.aliases).contains { lower.contains($0.lowercased()) } ||
                                          r.addresses.contains { words.contains($0) || words.contains { w in r.matches(w) } })
        }
        return AuthorityContextEnvelope(project: project, identities: identities, rules: rules, decisions: Array(decisions.prefix(12)),
                                        relationships: relationships, missing: missing, policyRevision: store.policyRevision)
    }

    /// Per-turn prompt text (M2.09). Only a matched project adds context, so ordinary
    /// conversation reaches the model unchanged. The owner's words stay last.
    static func augment(_ text: String, with envelope: AuthorityContextEnvelope?) -> String {
        guard let envelope, envelope.project != nil else { return text }
        return envelope.promptBlock + "\nFollow these facts; never act for another account.\n\nOwner: " + text
    }
}
