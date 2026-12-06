import { describe, expect, it } from "vitest";
import { STELLA_SYSTEM_PROMPT, planRequest, stellaMessages, stellaRoute } from "./stella";
import { DEFAULT_SETTINGS, type ChatTurn } from "./state";
import { demoBackend } from "./backend";

const turn = (role: ChatTurn["role"], text: string, extra: Partial<ChatTurn> = {}): ChatTurn => ({ id: text, role, text, at: "", ...extra });

describe("Stella", () => {
  it("sends the system prompt and recent turns, skipping system notes and failures", () => {
    const m = stellaMessages([turn("owner", "a"), turn("system", "note"), turn("stella", "b"), turn("stella", "err", { failed: true }), turn("owner", "c")]);
    expect(m[0]).toEqual({ role: "system", content: STELLA_SYSTEM_PROMPT });
    expect(m.slice(1)).toEqual([
      { role: "user", content: "a" },
      { role: "assistant", content: "b" },
      { role: "user", content: "c" },
    ]);
  });
  it("bounds the context", () => {
    const many = Array.from({ length: 100 }, (_, i) => turn("owner", "x".repeat(2000) + i));
    const m = stellaMessages(many);
    expect(m.length).toBeLessThanOrEqual(25);
    expect(m[m.length - 1]!.content.endsWith("99")).toBe(true);
  });
  it("explains why it cannot answer until a model is chosen", () => {
    expect("problem" in stellaRoute(DEFAULT_SETTINGS)).toBe(true);
    const r = stellaRoute({ ...DEFAULT_SETTINGS, stella: { source: "ollama", model: "llama3.2" } });
    expect("target" in r && r.target).toEqual({ kind: "ollama", base: "http://127.0.0.1:11434" });
    expect("problem" in stellaRoute({ ...DEFAULT_SETTINGS, stella: { source: "gateway", gatewayId: "missing", model: "m" } })).toBe(true);
  });
  it("recognises dictated plans", () => {
    expect(planRequest("what is the weather")).toBeUndefined();
    const p = planRequest("plan: audit the API, then fix the failing tests, done when CI is green.")!;
    expect(p.doneWhen).toBe("CI is green");
    expect(p.steps.trim()).toBe("audit the API, then fix the failing tests,");
  });
});

describe("demo backend", () => {
  it("is offline, deterministic and labelled", async () => {
    const b = demoBackend(null);
    expect(b.mode).toBe("demo");
    await b.write("graphs", "[]");
    expect(await b.read("graphs")).toBe("[]");
    await expect(b.write("graphs", "{bad")).rejects.toThrow();
    const text = await new Promise<string>((resolve, reject) => {
      let out = "";
      void b.chatStart({ kind: "ollama", base: "http://127.0.0.1:11434" }, { messages: [{ role: "user", content: "hello" }] }, {
        onDelta: (d) => (out += d),
        onDone: () => resolve(out),
        onError: reject,
      });
    });
    expect(text).toContain("hello");
    expect(text).toMatch(/canned|demo/i);
  });
});
