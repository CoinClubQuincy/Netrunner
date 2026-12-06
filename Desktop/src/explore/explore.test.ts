import { readFileSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { validate } from "../contracts/graph";
import { CAPABILITIES, CHAPTERS, MODEL_SOURCES, ENVIRONMENTS, EVIDENCE, PRIVACY_LINKS, PRIVACY_NODES, STELLA_SCRIPT, TERMINAL_SCRIPTS, VOCABULARY, WORKFLOWS, layers, term, ARCHITECTURE, DEVICES } from "./content";
import { checkTurn, frameAt, planRunFrames, samplePlan, simulatedSession, transcriptAt } from "./simulation";

const here = __dirname;
const sources = readdirSync(here).filter((f) => /\.(ts|tsx)$/.test(f) && !f.endsWith(".test.ts"));
const repo = resolve(here, "../../..");

describe("simulation isolation", () => {
  it("never imports the backend, the app state, Tauri or the network", () => {
    for (const f of sources) {
      const text = readFileSync(join(here, f), "utf8");
      const imports = [...text.matchAll(/from\s+"([^"]+)"/g)].map((m) => m[1]!);
      for (const spec of imports) {
        expect(spec, `${f} imports ${spec}`).not.toMatch(/lib\/backend|lib\/state|@tauri-apps|lib\/stella/);
        if (spec.startsWith(".")) expect(spec, `${f} imports ${spec}`).toMatch(/^\.\/|^\.\.\/contracts\/|^\.\.\/components\/(GraphCanvas|ui)$/);
      }
      expect(text, `${f} uses fetch`).not.toMatch(/\bfetch\(|XMLHttpRequest|WebSocket|EventSource|localStorage|sessionStorage|indexedDB|getUserMedia/);
    }
  });

  it("is entered without touching operating mode: App renders it with no backend props", () => {
    const app = readFileSync(join(here, "../App.tsx"), "utf8");
    expect(app).toMatch(/<Explore onExit=\{\(\) => setExploring\(false\)\} \/>/);
  });

  it("only uses on-device voices for read-aloud", () => {
    const voice = readFileSync(join(here, "voice.ts"), "utf8");
    expect(voice).toContain("localService");
  });
});

describe("content", () => {
  it("has every chapter body and a simple introduction", () => {
    const explore = readFileSync(join(here, "Explore.tsx"), "utf8");
    for (const c of CHAPTERS) {
      expect(c.intro.simple.length).toBeGreaterThan(20);
      expect(explore).toMatch(new RegExp(`\\b${c.id}: \\w+Chapter`));
    }
  });

  it("refers only to defined glossary terms", () => {
    const ids = new Set(VOCABULARY.map((t) => t.id));
    const chapters = readFileSync(join(here, "chapters.tsx"), "utf8");
    for (const m of chapters.matchAll(/<T id="([^"]+)"/g)) expect(ids.has(m[1]!), m[1]).toBe(true);
    expect(() => term("nope")).toThrow();
  });

  it("keeps the shared vocabulary in step with Docs/explore/VOCABULARY.md", () => {
    const doc = readFileSync(join(repo, "Docs/explore/VOCABULARY.md"), "utf8");
    for (const t of VOCABULARY.filter((v) => v.shared)) {
      expect(doc, t.term).toContain(`| ${t.term} | ${t.text.simple} |`);
    }
  });

  it("never claims more than the README status table", () => {
    for (const c of CAPABILITIES) {
      expect(c.evidence.length).toBeGreaterThan(0);
      for (const e of c.evidence) expect(EVIDENCE[e]).toBeDefined();
      expect(c.evidence).not.toContain("simulated");
    }
    const readme = readFileSync(join(repo, "README.md"), "utf8");
    expect(readme).toMatch(/\| ARC observations \| SOURCE/);
    expect(CAPABILITIES.find((c) => c.id === "arc")!.evidence).not.toContain("live");
    expect(CAPABILITIES.find((c) => c.id === "companions")!.evidence).toEqual(["planned"]);
    // The desktop README rates its Ollama and gateway routes SOURCE + PREVIEW: nothing live yet.
    for (const s of Object.values(MODEL_SOURCES)) expect(s.evidence).toEqual(["source"]);
  });

  it("shows more as the reader asks for more", () => {
    const t = term("graph").text;
    expect(layers(t, "simple")).toHaveLength(1);
    expect(layers(t, "detailed")).toHaveLength(2);
    expect(layers(t, "technical")).toHaveLength(3);
  });

  it("diagram links point at nodes that exist", () => {
    for (const d of [DEVICES, ARCHITECTURE, { nodes: PRIVACY_NODES, links: PRIVACY_LINKS }]) {
      const ids = new Set(d.nodes.map((n) => n.id));
      for (const l of d.links) expect(ids.has(l.from) && ids.has(l.to), `${l.from}>${l.to}`).toBe(true);
    }
    for (const env of Object.values(ENVIRONMENTS)) for (const r of env.reach) expect(PRIVACY_NODES.some((n) => n.id === r)).toBe(true);
    expect(ENVIRONMENTS.offline.reach).toEqual(["phone"]);
  });

  it("workflow visuals refer to real scripts", () => {
    for (const w of WORKFLOWS)
      for (const s of w.steps) {
        if (s.visual.kind === "terminal") expect(TERMINAL_SCRIPTS.some((t) => t.id === (s.visual as { script: string }).script)).toBe(true);
        if (s.visual.kind === "stella") expect(STELLA_SCRIPT.some((t) => t.id === (s.visual as { exchange: string }).exchange)).toBe(true);
      }
  });
});

describe("simulations", () => {
  it("runs the sample plan through a failed check, a retry and the end condition", () => {
    const plan = samplePlan();
    const frames = planRunFrames(plan);
    for (const f of frames) expect(() => validate(f.graph)).not.toThrow();
    expect(frames[0]!.graph.nodes.every((n) => n.state === "ready")).toBe(true);
    const failed = frames[frameAt(frames, "failed-check")]!;
    expect(failed.graph.nodes.find((n) => n.role === "evaluator")!.state).toBe("rejected");
    const done = frames[frameAt(frames, "done")]!;
    expect(done).toBe(frames[frames.length - 1]);
    expect(done.graph.nodes.every((n) => n.state === "accepted")).toBe(true);
    expect(frameAt(frames, "failed-check")).toBeLessThan(frameAt(frames, "done"));
  });

  it("uses the real gateway rules for the terminal demonstration", () => {
    const s = simulatedSession("demo", "~/demo");
    expect(checkTurn(s, "x", "build", ["git push"])).toMatchObject({ ok: false });
    expect(checkTurn(s, "x", "plan", ["npm test"])).toMatchObject({ ok: false });
    expect(checkTurn(s, "x", "build", ["npm test"])).toMatchObject({ ok: true, needsApproval: true });
    expect(checkTurn(s, "x", "plan", [])).toMatchObject({ ok: true, needsApproval: false });
    const build = TERMINAL_SCRIPTS.find((t) => t.approval)!;
    const r = checkTurn(s, build.approval!.prompt, build.mode, build.approval!.operations);
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.body.netrunner_session).toBe(s.id.toLowerCase());
  });

  it("reveals the simulated transcription word by word", () => {
    expect(transcriptAt("a b c", 0)).toBe("");
    expect(transcriptAt("a b c", 2)).toBe("a b");
    expect(transcriptAt("a b c", 9)).toBe("a b c");
  });
});
