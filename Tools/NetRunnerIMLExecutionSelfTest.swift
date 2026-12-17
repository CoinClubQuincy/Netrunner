#if DEBUG
import Foundation

// IML governed execution adapter — functional self-test (DEBUG + simulator only).
//
// Proves the governance: which reviewed IML actions the adapter will and will not delegate to ARC,
// and that it fail-closes (never fabricates a result) when ARC is unavailable. No live ARC gateway
// is required — the default posture (isolated, disabled) is itself the fail-closed path under test.
enum NetRunnerIMLExecutionSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() async -> Outcome {
        #if targetEnvironment(simulator)
        typealias Call = NetRunnerIMLActionCall
        let adapter = NetRunnerIMLExecutionAdapter.self

        let read = Call(binding: "arc", operation: "system.status", effect: "read")
        let write = Call(binding: "arc", operation: "system.status", effect: "write")
        let bogus = Call(binding: "arc", operation: "bogus.capability", effect: "read")
        let nonArc = Call(binding: "api", operation: "getForecast", effect: "read")

        // plan() — pure governance.
        guard case .success("system.status") = adapter.plan(read) else { return fail("advertised read not planned") }
        guard case .failure(.writeNotDelegable) = adapter.plan(write) else { return fail("write not refused") }
        guard case .failure(.notGoverned) = adapter.plan(bogus) else { return fail("unadvertised capability not refused") }
        guard case .failure(.notGoverned) = adapter.plan(nonArc) else { return fail("non-ARC binding not refused") }

        // execute() — confirmation + fail-closed delegation.
        if case .failure(.notConfirmed) = await adapter.execute(read, confirmed: false) {} else {
            return fail("unconfirmed call not refused")
        }
        if case .failure(.writeNotDelegable) = await adapter.execute(write, confirmed: true) {} else {
            return fail("confirmed write not refused")
        }
        // A confirmed, governed read with ARC in its default posture (isolated + disabled) must
        // fail-closed to .arcUnavailable — proving it genuinely delegates to ARC rather than acting.
        if case .failure(.arcUnavailable) = await adapter.execute(read, confirmed: true) {} else {
            return fail("ARC-unavailable not fail-closed")
        }

        return Outcome(ok: true, summary: "IMLEXEC PASS governed-through-ARC")
        #else
        return Outcome(ok: false, summary: "IMLEXEC simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "IMLEXEC FAIL \(why)") }
}
#endif
