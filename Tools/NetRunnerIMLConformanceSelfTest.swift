#if DEBUG
import Foundation

// IML conformance self-test (DEBUG + simulator only).
//
// Runs the native NetRunnerIML validator against the CANONICAL public conformance vectors
// (bundled in NetRunnerIMLConformanceVectors) rather than hand-written fixtures: every valid
// vector must validate, and every invalid vector must surface the code(s) the published suite
// expects. This is conformance to the public spec, not self-consistency. (Vectors that exercise
// only the deferred checks — RFC 8785 digest and OpenAPI/ABI binding binding — are not bundled yet.)
enum NetRunnerIMLConformanceSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        var checked = 0
        for v in NetRunnerIMLConformanceVectors.all {
            guard let data = Data(base64Encoded: v.b64) else { return fail("\(v.name): bad base64") }
            let result = NetRunnerIML.validate(data)
            if v.expect.isEmpty {
                guard result.isValid else {
                    return fail("valid \(v.name) rejected: \(result.codes.map(\.rawValue))")
                }
            } else {
                for code in v.expect {
                    guard result.codes.contains(where: { $0.rawValue == code }) else {
                        return fail("\(v.name) missing \(code); got \(result.codes.map(\.rawValue))")
                    }
                }
            }
            checked += 1
        }
        guard checked > 0 else { return fail("no vectors") }
        return Outcome(ok: true, summary: "IMLCONF PASS \(checked)")
        #else
        return Outcome(ok: false, summary: "IMLCONF simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "IMLCONF FAIL \(why)") }
}
#endif
