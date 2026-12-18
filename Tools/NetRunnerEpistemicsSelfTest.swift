#if DEBUG
import Foundation

// Epistemic discipline pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the reducible core of requirement #6 in the iOS runtime: Stella distinguishes verified facts
// from reports and inference, refuses to treat an unverified claim as settled (the "a deploy reporting
// success does not mean it works" rule), promotes to verified only with evidence (fail-closed), detects
// contradictions, and surfaces the claims it should challenge.
enum NetRunnerEpistemicsSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        let E = NetRunnerEpistemics.self
        let evidence = UUID()
        do {
            // A verified claim with no evidence is structurally invalid.
            var illegitimate = false
            do { try NRClaim(subject: "s", asserts: true, status: .verified, evidenceIDs: [], source: "x").validate() }
            catch NREpistemicError.insufficientEvidence { illegitimate = true }
            guard illegitimate else { return .init(ok: false, summary: "EPISTEMIC verified-no-evidence allowed") }

            // The deployment example: a reported success is not a trusted fact and needs corroboration.
            let deploy = NRClaim(subject: "deploy#42 works", asserts: true, status: .reported, source: "ci-agent")
            guard !E.isTrustedFact(deploy), E.needsCorroboration(deploy) else {
                return .init(ok: false, summary: "EPISTEMIC reported treated as fact")
            }
            // Verify fail-closed, then promotion with evidence makes it a trusted fact.
            var noEvidenceRefused = false
            do { _ = try E.verify(deploy, withEvidence: []) } catch NREpistemicError.insufficientEvidence { noEvidenceRefused = true }
            guard noEvidenceRefused else { return .init(ok: false, summary: "EPISTEMIC verify-no-evidence allowed") }
            let promoted = try E.verify(deploy, withEvidence: [evidence])
            guard E.isTrustedFact(promoted) else { return .init(ok: false, summary: "EPISTEMIC promotion failed") }

            // Contradiction detection + challenge set.
            let up = NRClaim(subject: "server up", asserts: true, status: .reported, source: "a")
            let down = NRClaim(subject: "server up", asserts: false, status: .observed, source: "b")
            let unrelated = NRClaim(subject: "disk full", asserts: true, status: .inferred, source: "c")
            let fact = NRClaim(subject: "paid", asserts: true, status: .verified, evidenceIDs: [evidence], source: "bank")
            guard E.contradictions([up, down, unrelated, fact]).count == 1 else {
                return .init(ok: false, summary: "EPISTEMIC contradiction detection wrong")
            }
            let challenge = E.toChallenge([up, down, unrelated, fact])
            guard challenge.contains(up.id), challenge.contains(down.id), challenge.contains(unrelated.id),
                  !challenge.contains(fact.id) else {
                return .init(ok: false, summary: "EPISTEMIC challenge set wrong")
            }

            return .init(ok: true, summary: "EPISTEMIC PASS verified-vs-inferred+contradiction+challenge")
        } catch {
            return .init(ok: false, summary: "EPISTEMIC error \(error)")
        }
        #else
        return .init(ok: false, summary: "EPISTEMIC simulator only")
        #endif
    }
}
#endif
