import Foundation

/// Netrunner's front door: one person, one ARC address, briefing with fact age.
public struct FrontDoor: Sendable {
    public let address: ArcAddress
    private let arc: any ArcFrontDoor
    private let clock: @Sendable () -> Date

    public init(arc: any ArcFrontDoor, address: ArcAddress, clock: @escaping @Sendable () -> Date) {
        self.arc = arc
        self.address = address
        self.clock = clock
    }

    public func replacingArc(_ arc: any ArcFrontDoor, address: ArcAddress) -> FrontDoor {
        FrontDoor(arc: arc, address: address, clock: clock)
    }

    public func briefing(for person: PersonID) async throws -> Briefing {
        let now = clock()
        do {
            return try await arc.briefing(for: person, now: now)
        } catch FrontDoorError.unreachable {
            return Briefing.unreachable(person: person, now: now)
        }
    }

    public func role(for person: PersonID) async throws -> Role {
        try await arc.role(for: person)
    }

    public func sharedScreens(for person: PersonID) async throws -> [SharedScreen] {
        let now = clock()
        let briefing = try await briefing(for: person)
        return SharedScreens.render(briefing, now: now)
    }
}
