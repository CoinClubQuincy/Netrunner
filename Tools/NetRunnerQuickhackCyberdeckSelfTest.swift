#if DEBUG
import Foundation

// Quickhacks + Cyberdecks — governed-core functional self-test (DEBUG + simulator only).
//
// The full Quickhack/Cyberdeck lifecycles are exercised by the live-model golden journeys
// (GoldenJourney4QuickhackTests, GoldenJourney3CyberdeckTests). This proves the deterministic,
// fail-closed cores those journeys rely on but do not assert at their edges:
//   • StellaQuickhackTools.operations — a Quickhack admits only the five read-only local phone
//     checks, 1…8 of them; unknown ops, remote (arc.*) ops, empty sets, over-long sets and
//     non-list/non-string input all fail closed.
//   • normalizedAction — maps model/spoken verbs to a canonical action; empty with no checks is
//     the read-only "list", never "activate"; "save plan" is distinguished from "create".
//   • unambiguousSpokenName — resolves exactly one saved name or refuses (never silently picks
//     between two distinct matches; a shorter name contained in a longer match is suppressed).
//   • StellaWorkflowTemplate.validate — the Cyberdeck plan shape: exactly one start and one end,
//     known kinds/roles/link-conditions, in-range unique edges, a protected end condition.
enum NetRunnerQuickhackCyberdeckSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        // ---- Quickhack: operations(from:) fail-closed ----
        func opsThrew(_ v: Any?) -> Bool {
            do { _ = try StellaQuickhackTools.operations(from: v); return false } catch { return true }
        }
        func opsValue(_ v: Any?) -> [StellaPlanOperation]? { (try? StellaQuickhackTools.operations(from: v)) ?? nil }

        guard opsValue(["phone.storage", "phone.network"]) == [.phoneStorage, .phoneNetwork] else { return fail("ops raw list") }
        guard opsValue("free storage, the network, the clock") == [.phoneStorage, .phoneNetwork, .phoneClock] else { return fail("ops plain words") }
        guard opsThrew("teleport") else { return fail("unknown op accepted") }
        guard opsThrew(["arc.status"]) else { return fail("remote arc op accepted in quickhack") }
        guard opsThrew("") else { return fail("empty op set accepted") }
        guard opsThrew("storage,network,clock,notifications,status,storage,network,clock,status") else { return fail(">8 ops accepted") }
        guard opsThrew(42) else { return fail("non-string/list accepted") }
        guard !opsThrew(nil), opsValue(nil) == nil else { return fail("nil should yield nil, not throw") }

        // ---- normalizedAction ----
        let NA = StellaQuickhackTools.normalizedAction
        guard NA("", false) == "list",          // no verb, no checks → read-only list
              NA("", true) == "create",          // no verb, checks present → create
              NA("save plan", false) == "save_plan",
              NA("please run it now", false) == "run",
              NA("load it", false) == "activate",
              NA("modify", false) == "modify",
              NA("restore", false) == "restore" else { return fail("normalizedAction mapping") }

        // ---- unambiguousSpokenName ----
        let UN = StellaQuickhack.unambiguousSpokenName
        guard UN("run sweep", ["Sweep"]) == "Sweep",
              UN("run sweep 2", ["Sweep", "Sweep 2"]) == "Sweep 2",       // shorter contained in longer → suppressed
              UN("do the thing", ["Sweep", "Nightly"]) == nil,           // no match
              UN("run sweep then nightly", ["Sweep", "Nightly"]) == nil  // two distinct → refuse
        else { return fail("unambiguousSpokenName") }

        // ---- Cyberdeck: StellaWorkflowTemplate.validate() ----
        typealias Node = StellaWorkflowTemplate.Node
        typealias Edge = StellaWorkflowTemplate.Edge
        func node(_ kind: String, _ role: String, _ title: String, _ acc: String = "") -> Node {
            Node(kind: kind, title: title, plan: "plan", acceptance: acc, role: role, parent: nil)
        }
        let validNodes = [
            node("start", "planner", "Baseline"),
            node("middle", "executor", "Implement"),
            node("middle", "evaluator", "Verify", "tests pass"),
            node("end", "owner", "Done", "all acceptance tests pass"),
        ]
        let validEdges = [Edge(from: 0, to: 1, condition: "advance"),
                          Edge(from: 1, to: 2, condition: "advance"),
                          Edge(from: 2, to: 3, condition: "success")]
        func tmpl(_ n: [Node], _ e: [Edge]) -> StellaWorkflowTemplate {
            StellaWorkflowTemplate(sourceTitle: "Task Library", nodes: n, edges: e)
        }
        func valid(_ t: StellaWorkflowTemplate) -> Bool { (try? t.validate()) != nil }

        let good = tmpl(validNodes, validEdges)
        guard valid(good) else { return fail("valid cyberdeck plan rejected") }
        guard good.endCondition == "all acceptance tests pass" else { return fail("end condition not read") }

        // two start nodes, no end
        var twoStart = validNodes; twoStart[3] = node("start", "owner", "Done", "x")
        guard !valid(tmpl(twoStart, validEdges)) else { return fail("two-start plan accepted") }
        // edge referencing a non-existent node
        guard !valid(tmpl(validNodes, validEdges + [Edge(from: 0, to: 9, condition: "advance")])) else { return fail("out-of-range edge accepted") }
        // unknown role
        var badRole = validNodes; badRole[1] = node("middle", "wizard", "Implement")
        guard !valid(tmpl(badRole, validEdges)) else { return fail("unknown role accepted") }
        // too few nodes (below the 2…32 bound, no end)
        guard !valid(tmpl([node("start", "planner", "Only")], [])) else { return fail("single-node plan accepted") }
        // duplicate edge (same from>to:condition)
        guard !valid(tmpl(validNodes, validEdges + [Edge(from: 0, to: 1, condition: "advance")])) else { return fail("duplicate edge accepted") }

        return Outcome(ok: true, summary: "QHCD PASS quickhack+cyberdeck")
        #else
        return Outcome(ok: false, summary: "QHCD simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "QHCD FAIL \(why)") }
}
#endif
