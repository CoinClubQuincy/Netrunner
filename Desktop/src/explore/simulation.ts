/**
 * Deterministic simulations for Explore Mode. Pure functions only: no timers, no I/O.
 *
 * They reuse the app's real contracts (the plan graph and the gateway request builder) so the
 * demonstration follows the same rules as operating mode, while every input is made up.
 */
import { spokenGraph, type GoalGraph, type GraphState } from "../contracts/graph";
import { requiresApproval, sessionTurnRequest, SessionRequestError, type AgentSession, type GatewayChatRequest, type WorkMode } from "../contracts/session";

/* ---- Plans -------------------------------------------------------------------------------- */

export function samplePlan(): GoalGraph {
  return spokenGraph({
    title: "Back up my photos",
    start: "Photos are only on this phone.",
    steps: ["Copy photos to the backup drive", "Record the backup's size and date"],
    evaluation: "Open three photos from at least a year ago, from the backup only.",
    doneWhen: "I can open three old photos from the backup.",
  });
}

export interface PlanFrame {
  graph: GoalGraph;
  focus?: string;
  narration: string;
  moment?: "failed-check" | "done";
}

/**
 * A run of the sample plan, one frame per change: start, each step, a failed independent check
 * that loops back to the last step, a passing check, and the protected end condition.
 */
export function planRunFrames(plan: GoalGraph): PlanFrame[] {
  const start = plan.nodes.find((n) => n.kind === "start")!;
  const end = plan.nodes.find((n) => n.kind === "end")!;
  const evaluation = plan.nodes.find((n) => n.role === "evaluator")!;
  const steps = plan.nodes.filter((n) => n.kind === "middle" && n.role !== "evaluator");
  const lastStep = steps[steps.length - 1]!;

  const states = new Map<string, GraphState>(plan.nodes.map((n) => [n.id, "ready" as GraphState]));
  const frames: PlanFrame[] = [];
  const snap = (focus: string | undefined, narration: string, moment?: PlanFrame["moment"]) => {
    frames.push({ graph: { ...plan, nodes: plan.nodes.map((n) => ({ ...n, state: states.get(n.id)! })) }, focus, narration, moment });
  };
  const set = (id: string, s: GraphState) => states.set(id, s);

  snap(undefined, "The plan is ready. Nothing has run yet.");
  set(start.id, "accepted");
  snap(start.id, "Starting conditions recorded: the photos are only on the phone.");
  for (const s of steps) {
    set(s.id, "active");
    snap(s.id, `Working: ${s.title.toLowerCase()}.`);
    set(s.id, "accepted");
    snap(s.id, `Done: ${s.title.toLowerCase()}.`);
  }
  set(evaluation.id, "active");
  snap(evaluation.id, "An independent check opens three old photos from the backup.");
  set(evaluation.id, "rejected");
  snap(evaluation.id, "Check failed: one photo would not open. The plan loops back to the last step with that reason.", "failed-check");
  set(lastStep.id, "active");
  set(evaluation.id, "ready");
  snap(lastStep.id, "Retrying the last step, knowing why the check failed.");
  set(lastStep.id, "accepted");
  set(evaluation.id, "active");
  snap(evaluation.id, "The independent check runs again.");
  set(evaluation.id, "accepted");
  snap(evaluation.id, "Check passed: all three photos open.");
  set(end.id, "active");
  snap(end.id, "Checking the protected end condition.");
  set(end.id, "accepted");
  snap(end.id, "End condition met. You get a receipt, not just a “done”.", "done");
  return frames;
}

export function frameAt(frames: PlanFrame[], moment: "failed-check" | "done"): number {
  const i = frames.findIndex((f) => f.moment === moment);
  return i < 0 ? frames.length - 1 : i;
}

/* ---- Terminal ------------------------------------------------------------------------------ */

export const SIMULATED_SESSION_ID = "00000000-0000-4000-8000-0000000000E1";

export function simulatedSession(title: string, workdir: string): AgentSession {
  return {
    id: SIMULATED_SESSION_ID,
    model: "claude/claude-code",
    gatewayId: "explore",
    gatewayName: "Simulated Mac",
    title,
    workdir,
    turns: [],
    createdAt: "2026-01-01T00:00:00.000Z",
  };
}

export type TurnCheck =
  | { ok: true; body: GatewayChatRequest; needsApproval: boolean }
  | { ok: false; reason: string };

/** What the real request builder says about a turn. The result is only displayed, never sent. */
export function checkTurn(session: AgentSession, prompt: string, mode: WorkMode, operations: string[]): TurnCheck {
  try {
    const body = sessionTurnRequest(session, prompt, mode, operations);
    return { ok: true, body, needsApproval: requiresApproval(mode, operations) };
  } catch (e) {
    if (e instanceof SessionRequestError) return { ok: false, reason: e.message };
    throw e;
  }
}

/* ---- Voice --------------------------------------------------------------------------------- */

/** Word-by-word reveal used by the simulated microphone. */
export function transcriptAt(utterance: string, step: number): string {
  const words = utterance.split(" ");
  return words.slice(0, Math.max(0, Math.min(words.length, step))).join(" ");
}
