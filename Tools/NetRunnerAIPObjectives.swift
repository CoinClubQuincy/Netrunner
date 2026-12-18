import Foundation

// Surface adapters for the one validated governed-delegation path (AIP 0.1).
//
// inc65 connected Stella to Arc through NetRunnerAIP.ObjectiveSpec + ArcBridge.delegateObjective.
// This file connects the remaining operator surfaces named in the program objective — Cyberdeck
// plans, agent planning and authorized CLI execution — to that SAME path. There is exactly one
// governed objective contract (NetRunnerAIP) and one submit/approve/verify client; each surface
// only composes a conformant ObjectiveSpec and hands it to ArcBridge. No surface gets its own
// contract, its own approval logic, or its own effect model.
//
// The value each adapter adds over the generic Stella authoring tool is a FIXED effect ceiling
// that matches what the surface is allowed to authorize:
//   * A Cyberdeck observation plan is read-only. Its objective is pinned to .observe and can
//     never carry authority to change anything on Arc, whatever the operator says.
//   * Agent planning authorizes by mode: plan -> .observe, evaluate -> .record, build -> .mutate.
//     A build never silently reaches consequential/destructive from the planning surface.
//   * Running a command is consequential by nature, so an authorized-CLI objective always carries
//     a consequential authority — the governed path then requires an explicit approval with the
//     exact action hash (R4). Voice is never authorization.
//
// Pure Foundation; references only NetRunnerAIP. Symlinked into the Mac gateway package so the
// reference-runtime tests exercise each surface's objective end-to-end.
public enum NetRunnerAIPObjectives {

    public enum Failure: Swift.Error, Equatable { case emptyInput, unknownMode, malformed }

    /// Agent-planning mode -> the highest effect that mode may authorize.
    public static func effectCeiling(forMode mode: String) -> NetRunnerAIP.Effect? {
        switch mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "plan": return .observe
        case "evaluate": return .record
        case "build": return .mutate
        default: return nil
        }
    }

    /// A Cyberdeck observation plan delegated to Arc as a read-only sweep. Effect is pinned to
    /// .observe; the plan can be run without approval and never carries authority to mutate.
    public static func fromCyberdeckPlan(name: String, remoteOperations: [String],
                                         acceptance: [NetRunnerAIP.AcceptanceCriterion])
        -> Result<NetRunnerAIP.ObjectiveSpec, Failure> {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ops = remoteOperations.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !title.isEmpty, !ops.isEmpty, !acceptance.isEmpty else { return .failure(.emptyInput) }
        let spec = NetRunnerAIP.ObjectiveSpec(
            title: String("Cyberdeck observation: \(title)".prefix(200)),
            intent: "Observe and record the paired Arc for the Cyberdeck plan ‘\(title)’ "
                + "(\(ops.joined(separator: ", "))). Read-only; nothing is changed.",
            acceptance: acceptance, maxEffect: .observe)
        return validate(spec)
    }

    /// Agent planning delegated to Arc. The effect ceiling follows the planning mode.
    public static func fromAgentPlanning(mode: String, objective: String,
                                         acceptance: [NetRunnerAIP.AcceptanceCriterion])
        -> Result<NetRunnerAIP.ObjectiveSpec, Failure> {
        let intent = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        let modeKey = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let ceiling = effectCeiling(forMode: modeKey) else { return .failure(.unknownMode) }
        guard !intent.isEmpty, !acceptance.isEmpty else { return .failure(.emptyInput) }
        let spec = NetRunnerAIP.ObjectiveSpec(
            title: String("Agent \(modeKey): \(intent)".prefix(200)),
            intent: intent, acceptance: acceptance, maxEffect: ceiling)
        return validate(spec)
    }

    /// An authorized CLI command delegated to Arc. Always consequential: the governed path
    /// requires an explicit, exact-hash approval before the command is allowed to run.
    public static func fromAuthorizedCLI(command: String,
                                         acceptance: [NetRunnerAIP.AcceptanceCriterion])
        -> Result<NetRunnerAIP.ObjectiveSpec, Failure> {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty, !acceptance.isEmpty else { return .failure(.emptyInput) }
        let spec = NetRunnerAIP.ObjectiveSpec(
            title: String("Authorized CLI: \(cmd)".prefix(200)),
            intent: "Run the authorized command on the paired Arc and record its result: \(cmd)",
            acceptance: acceptance, maxEffect: .consequential)
        return validate(spec)
    }

    private static func validate(_ spec: NetRunnerAIP.ObjectiveSpec) -> Result<NetRunnerAIP.ObjectiveSpec, Failure> {
        switch NetRunnerAIP.build(spec) {
        case .success: return .success(spec)
        case .failure: return .failure(.malformed)
        }
    }
}
