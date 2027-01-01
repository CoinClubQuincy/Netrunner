import Foundation
import Testing
@testable import StellaFrontDoor

// N1 + N15: the contract with ARC, the briefing, and the rule that no piece
// assumes one user, one ARC, or one model provider.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func person(_ id: String) throws -> PersonID { try PersonID(id) }

private func fact(
    _ id: String,
    _ text: String,
    bucket: FactBucket,
    age: TimeInterval,
    source: String = "arc.stand-in",
    known: Bool = true
) -> Fact {
    Fact(
        id: id,
        text: text,
        source: source,
        observedAt: t0.addingTimeInterval(-age),
        bucket: bucket,
        known: known
    )
}

private func standIn() throws -> StandInArc {
    let quincy = try person("person.quincy")
    let resident = try person("person.resident")
    let arc = StandInArc(address: try ArcAddress("https://arc.test.example"))
    arc.setRole(Role(name: "director", maySee: ["briefing", "shared"], mayAsk: ["briefing"], mayApprove: ["release"], maySpend: false), for: quincy)
    arc.setRole(Role(name: "resident", maySee: ["briefing"], mayAsk: ["briefing"], mayApprove: [], maySpend: false), for: resident)
    arc.setBriefing(
        Briefing(
            person: quincy,
            live: [fact("live.search", "Search is live", bucket: .live, age: 120)],
            stuck: [fact("stuck.session", "Supervisor session is stuck", bucket: .stuck, age: 600)],
            needsPerson: [fact("need.sign", "Release signature waiting", bucket: .needsPerson, age: 90)],
            unknown: [fact("unk.watch", "Watch link", bucket: .unknown, age: 0, known: false)]
        ),
        for: quincy
    )
    arc.setBriefing(
        Briefing(
            person: resident,
            live: [fact("live.job", "Resident job is moving", bucket: .live, age: 30)],
            stuck: [],
            needsPerson: [fact("need.choice", "A choice only this resident can make", bucket: .needsPerson, age: 45)],
            unknown: []
        ),
        for: resident
    )
    return arc
}

struct N1N15FrontDoorTests {
    @Test func briefingNamesLiveStuckAndNeedsPersonWithAge() async throws {
        let door = FrontDoor(arc: try standIn(), address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let briefing = try await door.briefing(for: try person("person.quincy"))
        #expect(briefing.live.map(\.text) == ["Search is live"])
        #expect(briefing.stuck.map(\.text) == ["Supervisor session is stuck"])
        #expect(briefing.needsPerson.map(\.text) == ["Release signature waiting"])
        #expect(briefing.live[0].agePhrase(now: t0) == "2 minutes ago")
        #expect(briefing.stuck[0].agePhrase(now: t0) == "10 minutes ago")
        #expect(briefing.needsPerson[0].agePhrase(now: t0) == "1 minute ago")
    }

    @Test func unknownStaysUnknownAndOldEvidenceDoesNotFillAGap() async throws {
        let door = FrontDoor(arc: try standIn(), address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let briefing = try await door.briefing(for: try person("person.quincy"))
        #expect(briefing.unknown.count == 1)
        #expect(briefing.unknown[0].known == false)
        #expect(briefing.unknown[0].spoken(now: t0).contains("unknown"))
        #expect(!briefing.live.contains(where: { $0.id == "unk.watch" }))
    }

    @Test func sharedScreensShowTheThreeLists() async throws {
        let door = FrontDoor(arc: try standIn(), address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let screens = try await door.sharedScreens(for: try person("person.quincy"))
        #expect(screens.map(\.kind) == [.live, .stuck, .needsYou, .briefing])
        #expect(screens.count == 4)
        guard screens.count == 4, screens[0].rows.isEmpty == false, screens[1].rows.isEmpty == false else { return }
        #expect(screens[0].rows[0].line.contains("Search is live"))
        #expect(screens[0].rows[0].line.contains("2 minutes ago"))
        #expect(screens[1].rows[0].line.contains("stuck"))
        #expect(screens[2].title == "Needs you")
        #expect(screens[3].rows.contains(where: { $0.line.contains("unknown") }))
    }

    @Test func twoPeopleDoNotSeeEachOthersBriefing() async throws {
        let door = FrontDoor(arc: try standIn(), address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let a = try await door.briefing(for: try person("person.quincy"))
        let b = try await door.briefing(for: try person("person.resident"))
        #expect(a.live.map(\.id) == ["live.search"])
        #expect(b.live.map(\.id) == ["live.job"])
        #expect(!b.needsPerson.contains(where: { $0.id == "need.sign" }))
        #expect(!a.live.contains(where: { $0.id == "live.job" }))
    }

    @Test func aPersonCannotReadAnotherPersonsTalk() async throws {
        let store = TalkStore()
        let q = try person("person.quincy")
        let r = try person("person.resident")
        try store.append(person: q, text: "private to quincy")
        try store.append(person: r, text: "private to resident")
        #expect(try store.history(for: q, requestedBy: q).map(\.text) == ["private to quincy"])
        #expect(throws: FrontDoorError.forbidden) {
            try store.history(for: q, requestedBy: r)
        }
    }

    @Test func roleComesFromArcAndIsNotInvented() async throws {
        let arc = try standIn()
        let door = FrontDoor(arc: arc, address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let role = try await door.role(for: try person("person.resident"))
        #expect(role.name == "resident")
        #expect(role.mayApprove.isEmpty)
        await #expect(throws: FrontDoorError.unknownPerson) {
            try await door.role(for: try person("person.stranger"))
        }
    }

    @Test func movingArcIsOneAddress() async throws {
        let first = try standIn()
        let door = FrontDoor(arc: first, address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        #expect(door.address.url.host == "arc.test.example")
        let moved = StandInArc(address: try ArcAddress("https://arc-moved.test.example"))
        let q = try person("person.quincy")
        moved.setRole(Role(name: "director", maySee: ["briefing"], mayAsk: ["briefing"], mayApprove: [], maySpend: false), for: q)
        moved.setBriefing(
            Briefing(person: q, live: [fact("live.search", "Search is live", bucket: .live, age: 10)], stuck: [], needsPerson: [], unknown: []),
            for: q
        )
        let next = door.replacingArc(moved, address: try ArcAddress("https://arc-moved.test.example"))
        #expect(next.address.url.host == "arc-moved.test.example")
        let briefing = try await next.briefing(for: q)
        #expect(briefing.live[0].agePhrase(now: t0) == "10 seconds ago")
    }

    @Test func swappingAModelWorkerDoesNotChangeTheJobContract() async throws {
        let localA = RecordingWorker(workerID: "local.phone", locality: .onDevice, reply: "from phone")
        let localB = RecordingWorker(workerID: "local.arc", locality: .arcLocal, reply: "from arc local")
        var catalog = ModelCatalog(workers: [localA, localB], selectedID: "local.phone")
        let job = ModelJob(person: try person("person.quincy"), kind: "reason", input: "what is live")
        let first = try await catalog.runForStella(job)
        #expect(first.output == "from phone")
        #expect(first.proof.isEmpty == false)
        catalog.selectedID = "local.arc"
        let second = try await catalog.runForStella(job)
        #expect(second.output == "from arc local")
        #expect(second.workerID == "local.arc")
        #expect(first.cost.unit == second.cost.unit)
    }

    @Test func stellaReasoningRefusesAPaidWorker() async throws {
        let paid = RecordingWorker(workerID: "paid.remote", locality: .paidRemote, reply: "should not run")
        let catalog = ModelCatalog(workers: [paid], selectedID: "paid.remote")
        let job = ModelJob(person: try person("person.quincy"), kind: "reason", input: "argue")
        await #expect(throws: FrontDoorError.paidReasoningForbidden) {
            try await catalog.runForStella(job)
        }
        #expect(paid.calls == 0)
    }

    @Test func paidWorkerMayStillDoDelegatedWork() async throws {
        let paid = RecordingWorker(workerID: "paid.remote", locality: .paidRemote, reply: "agent work")
        let catalog = ModelCatalog(workers: [paid], selectedID: "paid.remote")
        let job = ModelJob(person: try person("person.quincy"), kind: "delegate", input: "write the patch")
        let result = try await catalog.runDelegated(job)
        #expect(result.output == "agent work")
        #expect(paid.calls == 1)
    }

    @Test func unreachableArcIsUnknownNotInventedLiveState() async throws {
        let arc = StandInArc(address: try ArcAddress("https://arc.test.example"))
        arc.reachable = false
        let door = FrontDoor(arc: arc, address: try ArcAddress("https://arc.test.example"), clock: { t0 })
        let briefing = try await door.briefing(for: try person("person.quincy"))
        #expect(briefing.live.isEmpty)
        #expect(briefing.stuck.isEmpty)
        #expect(briefing.needsPerson.isEmpty)
        #expect(briefing.unknown.contains(where: { $0.known == false && $0.text.contains("ARC") }))
    }

    @Test func addressRejectsCredentialsAndNonHttps() {
        #expect(throws: FrontDoorError.invalidAddress) { try ArcAddress("http://arc.test.example") }
        #expect(throws: FrontDoorError.invalidAddress) { try ArcAddress("https://user:secret@arc.test.example") }
        #expect(throws: FrontDoorError.invalidAddress) { try ArcAddress("https://arc.test.example/private/path") }
    }
}
