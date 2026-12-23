import { describe, expect, it } from "vitest";
import { SSEDecoder, appendTurn, requiresApproval, sessionTurnRequest, sseDelta, SESSION_LIMITS, type AgentSession } from "./session";

const session: AgentSession = {
  id: "8E2F2C2A-4B7B-4C1B-9E33-1A2B3C4D5E6F",
  model: "claude/claude-code",
  gatewayId: "G",
  gatewayName: "Studio",
  title: "API",
  workdir: "/Users/me/code/api",
  turns: [],
  createdAt: "2026-12-06T00:00:00.000Z",
};

describe("SSE deltas (same rule as NetRunnerSSE.delta)", () => {
  it("extracts content and ignores everything else", () => {
    expect(sseDelta('data: {"choices":[{"delta":{"content":"hi"}}]}')).toBe("hi");
    expect(sseDelta("data: [DONE]")).toBeUndefined();
    expect(sseDelta(": keep-alive")).toBeUndefined();
    expect(sseDelta("data: {not json")).toBeUndefined();
    expect(sseDelta('data: {"choices":[]}')).toBeUndefined();
    expect(sseDelta('data: {"choices":[{"delta":{"role":"assistant"}}]}')).toBeUndefined();
  });
  it("reassembles lines split across chunks and CRLF endings", () => {
    const d = new SSEDecoder();
    const a = d.push('data: {"choices":[{"delta":{"con');
    const b = d.push('tent":"Hel"}}]}\r\n\r\ndata: {"choices":[{"delta":{"content":"lo"}}]}\n');
    const c = d.push('data: {"choices":[{"delta":{"content":"!"}}]}');
    expect([...a, ...b, ...c, ...d.finish()].join("")).toBe("Hello!");
  });
});

describe("session turn requests", () => {
  it("sends only the new prompt with the session id lower-cased, as the gateway expects", () => {
    const body = sessionTurnRequest(session, "  list the routes  ", "plan");
    expect(body).toEqual({
      model: "claude/claude-code",
      stream: true,
      messages: [{ role: "user", content: "list the routes" }],
      netrunner_session: "8e2f2c2a-4b7b-4c1b-9e33-1a2b3c4d5e6f",
      netrunner_mode: "plan",
      netrunner_workdir: "/Users/me/code/api",
    });
  });
  it("refuses commands the gateway never permits, and commands in plan mode", () => {
    expect(() => sessionTurnRequest(session, "x", "build", ["git push origin main"])).toThrow(/never permitted/);
    expect(() => sessionTurnRequest(session, "x", "build", ["curl example.com"])).toThrow(/never permitted/);
    expect(() => sessionTurnRequest(session, "x", "plan", ["swift test"])).toThrow(/read-only/);
    expect(() => sessionTurnRequest(session, "   ", "plan")).toThrow();
    expect(sessionTurnRequest(session, "x", "evaluate", ["swift test"]).netrunner_operations).toEqual(["swift test"]);
  });
  it("needs approval for build and for any commands", () => {
    expect(requiresApproval("plan", [])).toBe(false);
    expect(requiresApproval("evaluate", [])).toBe(false);
    expect(requiresApproval("evaluate", ["swift test"])).toBe(true);
    expect(requiresApproval("build", [])).toBe(true);
  });
  it("keeps transcripts bounded", () => {
    let s = session;
    for (let i = 0; i < SESSION_LIMITS.maxTurns + 5; i++) s = appendTurn(s, { role: "agent", text: String(i), at: "" });
    expect(s.turns).toHaveLength(SESSION_LIMITS.maxTurns);
    expect(s.turns[0]!.text).toBe("5");
  });
});
