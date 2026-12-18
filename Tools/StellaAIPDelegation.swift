import Foundation

// Stella -> ARC governed objective delegation (AIP 0.1), exposed as a Stella tool so the operator can
// direct real computational work on ARC from the Duo through Stella. Stella describes the work as an
// ObjectiveSpec with FIXED acceptance criteria and an authorized max effect; ArcBridge builds the
// conformant objective, submits it to ARC's AIP runtime, and answers approvals with the exact action
// hash, never above the authorized effect (R4). The same ObjectiveSpec entry point serves Cyberdeck
// plans, agent planning and authorized CLI execution — one validated governed path, not one per surface.
//
// Fail-closed: an objective authorizing a consequential or destructive effect is refused unless the
// operator explicitly confirms, so Stella can never silently authorize a high-effect action.
enum StellaAIPDelegation {
    private static let allowedKeys: Set<String> =
        ["title", "intent", "acceptance", "max_effect", "confirm", "start_condition", "max_iterations"]

    static func parseAcceptance(_ raw: Any?) -> [NetRunnerAIP.AcceptanceCriterion]? {
        guard let rows = raw as? [[String: Any]], (1...50).contains(rows.count) else { return nil }
        var criteria: [NetRunnerAIP.AcceptanceCriterion] = []
        for row in rows {
            guard Set(row.keys).isSubset(of: ["id", "detail", "kind", "media_type", "contains", "capability"]),
                  let id = row["id"] as? String, let detail = row["detail"] as? String,
                  let kindRaw = row["kind"] as? String,
                  let kind = NetRunnerAIP.AcceptanceCriterion.CheckKind(rawValue: kindRaw) else { return nil }
            criteria.append(.init(id: id, detail: detail, kind: kind,
                                  mediaType: row["media_type"] as? String,
                                  contains: row["contains"] as? String,
                                  capability: row["capability"] as? String))
        }
        return criteria
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-arc-objective",
            description: "Delegate a governed objective to the paired Arc over AIP: Arc plans, acts and " +
                "verifies against fixed acceptance criteria, approving only actions within the authorized " +
                "effect. Requires Arc enabled and an unlocked session; a consequential or destructive " +
                "authority needs confirm: true. Returns the objective id and terminal state with evidence.",
            parameters: "title: string; intent: string; acceptance: array of {id, detail, kind: artifact|capability|manual, " +
                "media_type?, contains?, capability?} (1-50); max_effect: observe|record|mutate|consequential|destructive " +
                "(default record); confirm: bool (required true for consequential/destructive); " +
                "start_condition?: string; max_iterations?: int 1-100",
            requiredParameters: ["title", "intent", "acceptance"], skipFollowUp: true, execute: { args in
                guard Set(args.keys).isSubset(of: allowedKeys),
                      let title = args["title"] as? String,
                      let intent = args["intent"] as? String,
                      let acceptance = parseAcceptance(args["acceptance"]) else { throw StellaDeviceError.invalid }

                let effect: NetRunnerAIP.Effect
                if let raw = args["max_effect"] {
                    guard let value = raw as? String, let parsed = NetRunnerAIP.Effect(rawValue: value) else {
                        throw StellaDeviceError.invalid
                    }
                    effect = parsed
                } else { effect = .record }

                var maxIterations: Int?
                if let raw = args["max_iterations"] {
                    guard let n = raw as? Int, (1...100).contains(n) else { throw StellaDeviceError.invalid }
                    maxIterations = n
                }
                var startCondition: String?
                if let raw = args["start_condition"] {
                    guard let s = raw as? String, !s.isEmpty else { throw StellaDeviceError.invalid }
                    startCondition = s
                }

                let confirmed = (args["confirm"] as? Bool) == true
                if effect >= .consequential && !confirmed {
                    return failurePayload(error: "This objective authorizes \(effect.rawValue) actions. " +
                        "Re-issue with confirm: true to authorize approvals at that effect. Nothing was sent to Arc.")
                }

                let spec = NetRunnerAIP.ObjectiveSpec(title: title, intent: intent, acceptance: acceptance,
                                                      maxEffect: effect, startCondition: startCondition,
                                                      maxIterations: maxIterations)
                guard case .success = NetRunnerAIP.build(spec) else {
                    return failurePayload(error: "Objective is not well-formed (check ids, title length, acceptance). Nothing was sent to Arc.")
                }
                // Approvals at/under the authorized effect are auto-answered; the confirm gate above
                // is what authorizes a consequential/destructive authority in the first place.
                return try await ArcBridge.delegateObjective(spec, approveWithinAuthority: true)
            }))
    }
}
