#if DEBUG
import Foundation

// Personality constructs pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the REAL persona catalog + durable store in the iOS runtime against a temp file, and the two
// structural security invariants of requirement #7. Proves: (1) seed yields Stella (active) + Ghost, both
// built-in; (2) every construct refuses unauthorized external action (synthetic voice confers no
// authority); (3) Ghost represents the owner yet always discloses as an AI (no impersonation); (4) a
// construct separates voice / bound object / reasoning from the shared engine; (5) switching the active
// construct persists; (6) a custom construct is added and persisted; (7) a voice collision is rejected;
// (8) a built-in cannot be archived; (9) a corrupt catalog file is fail-closed (never silently reset).
enum NetRunnerPersonaSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() async -> Outcome {
        #if targetEnvironment(simulator)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("persona-selftest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = NRPersonaCatalogStore(fileURL: url)
        do {
            // 1) Seed.
            let c0 = try await store.load()
            guard c0.constructs.count == 2, c0.active()?.name == "Stella",
                  c0.constructs.allSatisfy({ $0.builtIn }),
                  let ghost = c0.construct(NRPersonaIdentity.ghost),
                  let stella = c0.construct(NRPersonaIdentity.stella) else {
                return .init(ok: false, summary: "PERSONA seed mismatch")
            }
            // 2) Invariant: no construct acts externally without authorization.
            guard c0.constructs.allSatisfy({ !$0.canSendExternalWithoutAuthorization() }) else {
                return .init(ok: false, summary: "PERSONA external-authority invariant broken")
            }
            // 3) Ghost represents owner but discloses as AI.
            guard ghost.representsOwner, !ghost.disclosedAIIdentity.isEmpty, !stella.representsOwner else {
                return .init(ok: false, summary: "PERSONA disclosure invariant wrong")
            }
            // 4) Separation of voice / object / reasoning.
            guard stella.voiceID != ghost.voiceID, stella.boundObjectID != ghost.boundObjectID,
                  stella.reasoningStyle != ghost.reasoningStyle else {
                return .init(ok: false, summary: "PERSONA separation wrong")
            }
            // 5) Switch persists.
            _ = try await store.mutate { try $0.selecting(NRPersonaIdentity.ghost) }
            guard try await store.load().activeID == NRPersonaIdentity.ghost else {
                return .init(ok: false, summary: "PERSONA select not persisted")
            }
            // 6) Add custom persists.
            let custom = NRPersonaConstruct(id: UUID(), name: "Negotiator",
                boundObjectID: NRIntelligenceObjectIdentity.bureauify, voiceID: "nego",
                reasoningStyle: "cautious", disclosedAIIdentity: "an authorized AI representative",
                representsOwner: true, builtIn: false)
            _ = try await store.mutate { try $0.adding(custom) }
            guard try await store.load().constructs.count == 3 else {
                return .init(ok: false, summary: "PERSONA custom not persisted")
            }
            // 7) Voice collision rejected (and not persisted).
            var voiceRejected = false
            let dupVoice = NRPersonaConstruct(id: UUID(), name: "Dup",
                boundObjectID: NRIntelligenceObjectIdentity.bureauify, voiceID: "stella",
                reasoningStyle: "x", disclosedAIIdentity: "an AI", representsOwner: false, builtIn: false)
            do { _ = try await store.mutate { try $0.adding(dupVoice) } }
            catch NRPersonaError.voiceCollision { voiceRejected = true }
            guard voiceRejected, try await store.load().constructs.count == 3 else {
                return .init(ok: false, summary: "PERSONA voice collision not enforced")
            }
            // 8) Built-in cannot be archived.
            var builtInProtected = false
            do { _ = try await store.mutate { try $0.archiving(NRPersonaIdentity.stella) } }
            catch NRPersonaError.cannotArchiveBuiltIn { builtInProtected = true }
            guard builtInProtected else { return .init(ok: false, summary: "PERSONA built-in archivable") }
            // 9) Corrupt file fail-closed.
            try Data("not a persona catalog".utf8).write(to: url, options: .atomic)
            var corruptThrew = false
            do { _ = try await store.load() } catch NRPersonaStoreError.corrupt { corruptThrew = true } catch {}
            guard corruptThrew else { return .init(ok: false, summary: "PERSONA corrupt not fail-closed") }

            return .init(ok: true, summary: "PERSONA PASS stella+ghost+invariants+switch")
        } catch {
            return .init(ok: false, summary: "PERSONA error \(error)")
        }
        #else
        return .init(ok: false, summary: "PERSONA simulator only")
        #endif
    }
}
#endif
