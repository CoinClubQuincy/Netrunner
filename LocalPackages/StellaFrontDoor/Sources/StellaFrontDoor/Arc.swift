import Foundation

/// The contract Netrunner uses with ARC. ARC itself is out of scope; stand-ins implement this.
public protocol ArcFrontDoor: Sendable {
    func briefing(for person: PersonID, now: Date) async throws -> Briefing
    func role(for person: PersonID) async throws -> Role
}

/// In-memory ARC stand-in. Holds per-person briefings and roles. Never invents a missing person.
public final class StandInArc: ArcFrontDoor, @unchecked Sendable {
    public var reachable = true
    public let address: ArcAddress
    private let lock = NSLock()
    private var roles: [PersonID: Role] = [:]
    private var briefings: [PersonID: Briefing] = [:]

    public init(address: ArcAddress) {
        self.address = address
    }

    public func setRole(_ role: Role, for person: PersonID) {
        lock.lock(); defer { lock.unlock() }
        roles[person] = role
    }

    public func setBriefing(_ briefing: Briefing, for person: PersonID) {
        lock.lock(); defer { lock.unlock() }
        briefings[person] = briefing
    }

    public func briefing(for person: PersonID, now: Date) async throws -> Briefing {
        try snapshotBriefing(for: person)
    }

    public func role(for person: PersonID) async throws -> Role {
        try snapshotRole(for: person)
    }

    private func snapshotBriefing(for person: PersonID) throws -> Briefing {
        lock.lock(); defer { lock.unlock() }
        guard reachable else { throw FrontDoorError.unreachable }
        guard roles[person] != nil else { throw FrontDoorError.unknownPerson }
        if let briefing = briefings[person] { return briefing }
        return Briefing(person: person, live: [], stuck: [], needsPerson: [], unknown: [])
    }

    private func snapshotRole(for person: PersonID) throws -> Role {
        lock.lock(); defer { lock.unlock() }
        guard reachable else { throw FrontDoorError.unreachable }
        guard let role = roles[person] else { throw FrontDoorError.unknownPerson }
        return role
    }
}

/// Talk history is per person. Nobody reads another person's private talks.
public struct TalkTurn: Equatable, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

public final class TalkStore: @unchecked Sendable {
    private let lock = NSLock()
    private var talks: [PersonID: [TalkTurn]] = [:]

    public init() {}

    public func append(person: PersonID, text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FrontDoorError.invalid }
        lock.lock(); defer { lock.unlock() }
        talks[person, default: []].append(TalkTurn(text: trimmed))
    }

    public func history(for person: PersonID, requestedBy: PersonID) throws -> [TalkTurn] {
        guard person == requestedBy else { throw FrontDoorError.forbidden }
        lock.lock(); defer { lock.unlock() }
        return talks[person] ?? []
    }
}
