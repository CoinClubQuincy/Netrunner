import Foundation

// Connects the three remaining operator surfaces — Cyberdeck plans, agent planning and authorized
// CLI execution — to the one governed AIP delegation path, through the interface the operator
// actually uses (Stella). Each surface composes a conformant ObjectiveSpec via NetRunnerAIPObjectives
// (which pins the surface's effect ceiling) and delegates through ArcBridge.delegateObjective — the
// same submit/approve/verify client inc65 wired for Stella. One contract, one approval model.
//
// Fail-closed: the authorized-CLI surface is consequential, so it is refused unless the operator
// explicitly confirms; nothing is sent to Arc until the objective is well-formed.
enum StellaSurfaceDelegation {
    private static let allowedKeys: Set<String> =
        ["surface", "acceptance", "name", "remote_operations", "mode", "objective", "command", "confirm"]

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-arc-surface-objective",
            description: "Delegate a governed objective to the paired Arc from a specific operator surface, over AIP. "
                + "surface=cyberdeck runs a Cyberdeck observation plan as a read-only sweep (observe only). "
                + "surface=agent delegates agent planning, with the effect set by mode (plan=observe, evaluate=record, build=mutate). "
                + "surface=cli runs an authorized command (consequential: requires confirm: true). "
                + "Arc plans, acts and verifies against the fixed acceptance criteria, approving only within the surface's authorized effect. "
                + "Requires Arc enabled and an unlocked session. Returns the objective id and terminal state with evidence.",
            parameters: "surface: cyberdeck | agent | cli; "
                + "acceptance: array of {id, detail, kind: artifact|capability|manual, media_type?, contains?, capability?} (1-50); "
                + "name: string (cyberdeck plan name); remote_operations: array of strings (cyberdeck arc.* operations); "
                + "mode: plan|evaluate|build (agent); objective: string (agent planning objective); "
                + "command: string (cli); confirm: bool (required true for cli)",
            requiredParameters: ["surface", "acceptance"], skipFollowUp: true,
            execute: { args in
                guard Set(args.keys).isSubset(of: allowedKeys),
                      let surface = args["surface"] as? String,
                      let acceptance = StellaAIPDelegation.parseAcceptance(args["acceptance"]) else {
                    throw StellaDeviceError.invalid
                }

                let built: Result<NetRunnerAIP.ObjectiveSpec, NetRunnerAIPObjectives.Failure>
                switch surface.lowercased() {
                case "cyberdeck":
                    guard let name = args["name"] as? String,
                          let ops = args["remote_operations"] as? [String] else { throw StellaDeviceError.invalid }
                    built = NetRunnerAIPObjectives.fromCyberdeckPlan(name: name, remoteOperations: ops, acceptance: acceptance)
                case "agent":
                    guard let mode = args["mode"] as? String,
                          let objective = args["objective"] as? String else { throw StellaDeviceError.invalid }
                    built = NetRunnerAIPObjectives.fromAgentPlanning(mode: mode, objective: objective, acceptance: acceptance)
                case "cli":
                    guard let command = args["command"] as? String else { throw StellaDeviceError.invalid }
                    // confirm: true is intent to attempt, not authorization: the command is consequential,
                    // so running it still needs a genuine owner biometric approval at execution time.
                    guard (args["confirm"] as? Bool) == true else {
                        return failurePayload(error: "Running a command on Arc is a consequential action. "
                            + "Re-issue with confirm: true to attempt it; it still needs your \(NetRunnerBiometricModality.currentName) "
                            + "approval before it runs. Nothing was sent to Arc.")
                    }
                    built = NetRunnerAIPObjectives.fromAuthorizedCLI(command: command, acceptance: acceptance)
                default:
                    throw StellaDeviceError.invalid
                }

                guard case .success(let spec) = built else {
                    return failurePayload(error: "Objective is not well-formed for this surface "
                        + "(check inputs, acceptance ids, mode). Nothing was sent to Arc.")
                }
                // The effect ceiling is fixed by the surface. Any consequential action Arc proposes is
                // authorized only by a genuine owner biometric gesture inside delegateObjective — never
                // by the agent-supplied confirm flag, which is only intent to attempt.
                return try await ArcBridge.delegateObjective(spec)
            }))
    }
}
