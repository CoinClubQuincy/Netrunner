import Foundation

@main
struct StellaFrontDoorTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let arc = StandInARC.fixture(now: now)
        let door = FrontDoor(arc: arc)

        // Missing behavior: a briefing names live, stuck, and needs-person facts with ages.
        let briefing = door.briefing(for: "person.a", now: now)
        precondition(briefing.live.contains(where: { $0.text.contains("build") && $0.age == "2 minutes ago" }),
                     "live fact must carry its age")
        precondition(briefing.stuck.contains(where: { $0.text.contains("Review") && $0.age == "1 hour ago" }),
                     "stuck fact must carry its age")
        precondition(briefing.needsPerson.contains(where: { $0.age == "5 minutes ago" }),
                     "needs-person fact must carry its age")

        let spoken = door.answer("What is live, what is stuck, and what needs me?", person: "person.a", now: now)
        precondition(spoken.contains("2 minutes ago") && spoken.contains("1 hour ago"),
                     "spoken briefing must include fact ages")

        // Unknown people see nothing.
        let stranger = door.briefing(for: "person.unknown", now: now)
        precondition(stranger.live.isEmpty && stranger.stuck.isEmpty && stranger.needsPerson.isEmpty,
                     "unknown person must see no facts")

        // A resident sees only their own facts. A director sees the team facts ARC allows.
        let resident = door.briefing(for: "person.b", now: now)
        precondition(resident.live.allSatisfy { $0.owner == "person.b" }, "resident must not see another person's live facts")
        let director = door.briefing(for: "person.a", now: now)
        precondition(director.live.contains(where: { $0.owner == "person.b" }), "director briefing may include allowed team facts")

        // A claimed identity does not replace the speaker.
        let attributed = door.attribute(claimed: "person.a", speaker: "person.b")
        precondition(attributed == "person.b", "a resident message stays under the resident")

        // Stella's own reasoning stays local. Delegated work may use a paid provider.
        precondition(FrontDoorModelCatalog.admit(cost: .paidRemote, use: .stellaReasoning) == false,
                     "paid remote model must be refused for Stella's reasoning")
        precondition(FrontDoorModelCatalog.admit(cost: .paidRemote, use: .delegatedWork) == true,
                     "delegated work may use a paid provider")
        precondition(FrontDoorModelCatalog.admit(cost: .local, use: .stellaReasoning) == true,
                     "local model is allowed for Stella's reasoning")

        // One contract, replaceable provider, https address only.
        precondition((try? ArcAddress("https://arc.test.example")) != nil, "https address should parse")
        precondition((try? ArcAddress("http://arc.test.example")) == nil, "plain http must be refused")
        precondition((try? ArcAddress("https://user:secret@arc.test.example")) == nil, "credentials in the address must be refused")

        let contract = FrontDoorContract(person: "person.a", role: .director, provider: "provider.local", arc: "arc.primary")
        precondition(contract.person == "person.a" && contract.role == .director && contract.provider == "provider.local",
                     "contract carries person, role, and provider")

        print("StellaFrontDoorTests passed")
    }
}
