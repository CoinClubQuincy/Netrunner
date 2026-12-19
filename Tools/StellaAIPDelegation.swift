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

                // confirm: true is the operator's INTENT to attempt a consequential/destructive objective;
                // it is NOT the authorization. Each consequential action Arc proposes is authorized only by
                // a genuine owner biometric gesture at approval time (ArcBridge.delegateObjective). This gate
                // just stops an agent from launching such an objective without the operator having asked.
                let confirmed = (args["confirm"] as? Bool) == true
                if effect >= .consequential && !confirmed {
                    return failurePayload(error: "This objective would authorize \(effect.rawValue) actions. " +
                        "Re-issue with confirm: true to attempt it; each such action still needs your \(NetRunnerBiometricModality.currentName) " +
                        "approval before it runs. Nothing was sent to Arc.")
                }

                let spec = NetRunnerAIP.ObjectiveSpec(title: title, intent: intent, acceptance: acceptance,
                                                      maxEffect: effect, startCondition: startCondition,
                                                      maxIterations: maxIterations)
                guard case .success = NetRunnerAIP.build(spec) else {
                    return failurePayload(error: "Objective is not well-formed (check ids, title length, acceptance). Nothing was sent to Arc.")
                }
                return try await ArcBridge.delegateObjective(spec)
            }))
        registry.register(RegisteredTool(name: "stella-arc-objective-status",
            description: "Check a governed objective on the paired Arc: its state, evidence and the artifacts it " +
                "produced. Without an id, checks the most recent objective. A pending approval for an objective " +
                "this device submitted is put to the owner's biometric; any other objective is only read.",
            parameters: "id?: string (the objective id Arc returned)",
            requiredParameters: [], skipFollowUp: true, execute: { args in
                guard Set(args.keys).isSubset(of: ["id"]) else { throw StellaDeviceError.invalid }
                var id: String?
                if let raw = args["id"] {
                    guard let value = raw as? String, ArcBridge.validObjectiveID(value) else { throw StellaDeviceError.invalid }
                    id = value
                }
                return try await ArcBridge.objectiveStatus(id)
            }))
    }
}
