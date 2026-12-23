// Agent sessions and the NetRunner Gateway chat contract (desktop port).
//
// Mirrors Tools/NetRunnerAgentSessions.swift and the request fields that
// MacGateway/Sources/PhoneClawGateway/ClaudeCodeProvider.swift reads:
//   netrunner_session   UUID: creates the Claude Code session once, resumes it afterwards
//   netrunner_mode      "plan" (read-only, default) | "build" | "evaluate"
//   netrunner_workdir   must be inside a root the owner registered on the Mac
//   netrunner_operations  commands requested for this turn; the gateway keeps only those
//                         on its own permitted list and never runs push/deploy/publish
// The gateway, not this client, is the enforcement point. The client's job is to show the
// owner exactly what will be sent and never to send a build turn without an explicit yes.

export type TurnRole = "owner" | "agent" | "system";
export type WorkMode = "plan" | "build" | "evaluate";
export const WORK_MODES: readonly WorkMode[] = ["plan", "evaluate", "build"];

export interface AgentTurn {
  role: TurnRole;
  text: string;
  /** ISO-8601 timestamp. */
  at: string;
  mode?: WorkMode;
}

export type RunRole = "executor" | "evaluator";

export interface AgentSession {
  id: string;
  /** Model id as the gateway lists it, for example "claude/claude-code". */
  model: string;
  gatewayId: string;
  gatewayName: string;
  title: string;
  workdir?: string;
  turns: AgentTurn[];
  createdAt: string;
  /** Cyberdeck plan this session works for, if any. */
  projectId?: string;
  role?: RunRole;
}

export const SESSION_LIMITS = {
  maxTurns: 400,
  maxTurnText: 200_000,
  maxTitle: 60,
  maxPrompt: 32_000,
} as const;

/** Plain label for Multi-Terminal: "Build" for the executor, "Evaluation" for the evaluator. */
export function roleLabel(s: AgentSession): string | undefined {
  if (s.role === "executor") return "Build";
  if (s.role === "evaluator") return "Evaluation";
  return undefined;
}

export interface ChatMessage {
  role: "system" | "user" | "assistant";
  content: string;
}

export interface GatewayChatRequest {
  model: string;
  stream: true;
  messages: ChatMessage[];
  netrunner_session?: string;
  netrunner_mode?: WorkMode;
  netrunner_workdir?: string;
  netrunner_operations?: string[];
}

/** Words the gateway refuses in any operation; the client refuses them earlier with a clear reason. */
export const FORBIDDEN_OPERATION_WORDS = ["push", "deploy", "publish", "release", "sudo", "rm -rf", "curl", "ssh", "scp"] as const;

export class SessionRequestError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SessionRequestError";
  }
}

/**
 * Builds the exact body sent for one owner turn in a persistent agent session. Only the new
 * prompt is sent: the gateway resumes the session's own context, so history is not repeated.
 */
export function sessionTurnRequest(session: AgentSession, prompt: string, mode: WorkMode, operations: string[] = []): GatewayChatRequest {
  const text = prompt.trim();
  if (text === "") throw new SessionRequestError("Write the instruction first.");
  if (text.length > SESSION_LIMITS.maxPrompt) throw new SessionRequestError("That instruction is too long for one turn.");
  for (const op of operations) {
    const lower = op.toLowerCase();
    const word = FORBIDDEN_OPERATION_WORDS.find((w) => lower.includes(w));
    if (word) throw new SessionRequestError(`"${op}" is never permitted through the gateway (${word}).`);
  }
  if (mode === "plan" && operations.length > 0) throw new SessionRequestError("Plan mode is read-only and runs no commands.");
  const body: GatewayChatRequest = {
    model: session.model,
    stream: true,
    messages: [{ role: "user", content: text }],
    netrunner_session: session.id.toLowerCase(),
    netrunner_mode: mode,
  };
  if (session.workdir) body.netrunner_workdir = session.workdir;
  if (operations.length > 0) body.netrunner_operations = operations;
  return body;
}

/** Whether a turn needs the owner's explicit approval before it is sent. */
export function requiresApproval(mode: WorkMode, operations: string[]): boolean {
  return mode === "build" || operations.length > 0;
}

/** Appends a turn, keeping the transcript bounded (oldest turns drop first). */
export function appendTurn(session: AgentSession, turn: AgentTurn): AgentSession {
  const bounded: AgentTurn = { ...turn, text: turn.text.slice(0, SESSION_LIMITS.maxTurnText) };
  const turns = [...session.turns, bounded];
  return { ...session, turns: turns.slice(Math.max(0, turns.length - SESSION_LIMITS.maxTurns)) };
}

/**
 * One server-sent-events line to the delta text it carries; undefined for keep-alives, [DONE],
 * comments and anything that is not an OpenAI-style chat delta. Same rule as `NetRunnerSSE.delta`.
 */
export function sseDelta(line: string): string | undefined {
  if (!line.startsWith("data: ")) return undefined;
  const payload = line.slice(6);
  if (payload === "[DONE]") return undefined;
  try {
    const json: unknown = JSON.parse(payload);
    if (typeof json !== "object" || json === null) return undefined;
    const choices = (json as { choices?: unknown }).choices;
    if (!Array.isArray(choices) || choices.length === 0) return undefined;
    const delta = (choices[0] as { delta?: unknown }).delta;
    if (typeof delta !== "object" || delta === null) return undefined;
    const content = (delta as { content?: unknown }).content;
    return typeof content === "string" ? content : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Incremental SSE splitter: feed it arbitrary chunks, get back complete deltas. Handles lines
 * split across chunks and CRLF line endings.
 */
export class SSEDecoder {
  private buffer = "";
  push(chunk: string): string[] {
    this.buffer += chunk;
    const out: string[] = [];
    let nl = this.buffer.indexOf("\n");
    while (nl >= 0) {
      const line = this.buffer.slice(0, nl).replace(/\r$/, "");
      this.buffer = this.buffer.slice(nl + 1);
      const d = sseDelta(line);
      if (d !== undefined) out.push(d);
      nl = this.buffer.indexOf("\n");
    }
    return out;
  }
  finish(): string[] {
    const rest = this.buffer.replace(/\r$/, "");
    this.buffer = "";
    const d = sseDelta(rest);
    return d === undefined ? [] : [d];
  }
}
