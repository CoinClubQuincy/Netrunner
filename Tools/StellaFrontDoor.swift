import Foundation

// Front door contract: one person, one role, one provider, one ARC stand-in.
// Netrunner shows a briefing. The stand-in decides what that person may see.
// Stella's own reasoning stays on a local model. A paid provider is allowed only
// for work she hands to someone else. This file does not connect to a live ARC.

enum FrontDoorRole: String, Equatable, Sendable {
    case director
    case resident
}

enum FactBucket: String, Equatable, Sendable {
    case live
    case stuck
    case needsPerson
    case unknown
}

enum ModelCost: String, Equatable, Sendable {
    case local
    case paidRemote
}

enum ModelUse: String, Equatable, Sendable {
    case stellaReasoning
    case delegatedWork
}

struct FrontDoorContract: Equatable, Sendable {
    var person: String
    var role: FrontDoorRole
    var provider: String
    var arc: String
}

struct FrontDoorFact: Equatable, Sendable {
    var id: String
    var bucket: FactBucket
    var text: String
    var observedAt: Date
    var owner: String
    var age: String
}

struct Briefing: Equatable, Sendable {
    var live: [FrontDoorFact]
    var stuck: [FrontDoorFact]
    var needsPerson: [FrontDoorFact]
    var unknown: [FrontDoorFact]
}

enum FactAge {
    static func phrase(observedAt: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(observedAt)))
        if seconds < 60 { return "just now" }
        if seconds < 3600 {
            let minutes = seconds / 60
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        }
        if seconds < 86_400 {
            let hours = seconds / 3600
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        let days = seconds / 86_400
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }
}

struct ArcAddress: Equatable, Sendable {
    var raw: String

    init(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "https" else { throw FrontDoorError.invalidAddress }
        guard url.user == nil, url.password == nil else { throw FrontDoorError.invalidAddress }
        guard url.query == nil, url.fragment == nil else { throw FrontDoorError.invalidAddress }
        let path = url.path
        guard path.isEmpty || path == "/" else { throw FrontDoorError.invalidAddress }
        guard let host = url.host, !host.isEmpty else { throw FrontDoorError.invalidAddress }
        self.raw = trimmed
    }
}

enum FrontDoorError: Error, Equatable {
    case invalidAddress
}

enum FrontDoorModelCatalog {
    static func admit(cost: ModelCost, use: ModelUse) -> Bool {
        switch (cost, use) {
        case (.paidRemote, .stellaReasoning):
            return false
        case (.local, _), (.paidRemote, .delegatedWork):
            return true
        }
    }
}

struct StandInPerson: Equatable, Sendable {
    var id: String
    var role: FrontDoorRole
}

struct StandInARC: Sendable {
    var people: [StandInPerson]
    var facts: [FrontDoorFact]

    static func fixture(now: Date) -> StandInARC {
        func fact(_ id: String, _ bucket: FactBucket, _ text: String, age: TimeInterval, owner: String) -> FrontDoorFact {
            let observed = now.addingTimeInterval(-age)
            return FrontDoorFact(
                id: id,
                bucket: bucket,
                text: text,
                observedAt: observed,
                owner: owner,
                age: FactAge.phrase(observedAt: observed, now: now)
            )
        }
        return StandInARC(
            people: [
                StandInPerson(id: "person.a", role: .director),
                StandInPerson(id: "person.b", role: .resident),
            ],
            facts: [
                fact("fact.live.team", .live, "Team build is running.", age: 120, owner: "person.b"),
                fact("fact.stuck.team", .stuck, "Review is waiting.", age: 3600, owner: "person.b"),
                fact("fact.need.team", .needsPerson, "A decision is waiting.", age: 300, owner: "person.a"),
                fact("fact.live.own", .live, "Your note is open.", age: 60, owner: "person.a"),
            ]
        )
    }

    func person(_ id: String) -> StandInPerson? {
        people.first { $0.id == id }
    }

    /// ARC decides visibility. A resident sees only their own facts.
    /// A director sees team facts. An unknown person sees nothing.
    func visibleFacts(for personID: String, now: Date) -> [FrontDoorFact] {
        guard let person = person(personID) else { return [] }
        let allowed: [FrontDoorFact]
        switch person.role {
        case .resident:
            allowed = facts.filter { $0.owner == personID }
        case .director:
            allowed = facts
        }
        return allowed.map { fact in
            var copy = fact
            copy.age = FactAge.phrase(observedAt: fact.observedAt, now: now)
            return copy
        }
    }
}

struct FrontDoor: Sendable {
    var arc: StandInARC

    func briefing(for person: String, now: Date) -> Briefing {
        let facts = arc.visibleFacts(for: person, now: now)
        return Briefing(
            live: facts.filter { $0.bucket == .live },
            stuck: facts.filter { $0.bucket == .stuck },
            needsPerson: facts.filter { $0.bucket == .needsPerson },
            unknown: facts.filter { $0.bucket == .unknown }
        )
    }

    func answer(_ question: String, person: String, now: Date) -> String {
        let briefing = briefing(for: person, now: now)
        if briefing.live.isEmpty && briefing.stuck.isEmpty && briefing.needsPerson.isEmpty {
            return "I do not have a briefing for this person."
        }
        let lowered = question.lowercased()
        var lines: [String] = []
        if lowered.contains("live") || lowered.contains("needs me") || lowered.contains("stuck") || lowered.contains("what needs") {
            if lowered.contains("live") { lines.append(contentsOf: linesFor("Live", briefing.live)) }
            if lowered.contains("stuck") { lines.append(contentsOf: linesFor("Stuck", briefing.stuck)) }
            if lowered.contains("needs") { lines.append(contentsOf: linesFor("Needs you", briefing.needsPerson)) }
        }
        if lines.isEmpty {
            lines.append(contentsOf: linesFor("Live", briefing.live))
            lines.append(contentsOf: linesFor("Stuck", briefing.stuck))
            lines.append(contentsOf: linesFor("Needs you", briefing.needsPerson))
        }
        return lines.joined(separator: " ")
    }

    /// The speaker stays the speaker. A claimed name does not replace them.
    func attribute(claimed: String, speaker: String) -> String {
        _ = claimed
        return speaker
    }

    private func linesFor(_ title: String, _ facts: [FrontDoorFact]) -> [String] {
        if facts.isEmpty { return ["\(title): nothing recorded."] }
        return facts.map { "\(title): \($0.text) (\($0.age))." }
    }
}
