import { spawn, type ChildProcess } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  RuntimeClient, acceptanceDigest, canonical, decodeCapability, decodeEvent, decodeManifest, decodeObjective,
  explainState, objectiveFromIntent, runtimeEndpointProblem, type Criterion, type Objective, type Transport,
} from "./runtime";

const AIP = resolve(__dirname, "../../../interop/aip");
const read = (p: string) => JSON.parse(readFileSync(p, "utf8"));
const fixtures = (kind: "valid" | "invalid") =>
  readdirSync(join(AIP, "fixtures", kind)).map((f) => ({ name: f, schema: f.split(".")[0] ?? "", value: read(join(AIP, "fixtures", kind, f)) }));
const DECODERS: Record<string, (v: unknown) => unknown> = {
  manifest: decodeManifest, capability: decodeCapability, objective: decodeObjective, event: decodeEvent,
};

describe("AIP fixtures shared with every other implementation", () => {
  it("accepts every valid fixture it decodes", () => {
    for (const f of fixtures("valid")) {
      const decode = DECODERS[f.schema];
      if (decode) expect(() => decode(f.value), f.name).not.toThrow();
    }
  });
  it("refuses the invalid fixtures it decodes", () => {
    for (const f of fixtures("invalid")) {
      const decode = DECODERS[f.schema];
      if (decode) expect(() => decode(f.value), f.name).toThrow();
    }
  });
  it("hashes acceptance criteria exactly as the protocol's Python tools do", async () => {
    const o = read(join(AIP, "fixtures/valid/objective.awaiting-approval.json"));
    expect(await acceptanceDigest(o.acceptance)).toBe(o.acceptance_digest);
    expect(canonical({ b: 1, a: ["é", { d: null, c: true }] })).toBe('{"a":["é",{"c":true,"d":null}],"b":1}');
  });
});

describe("endpoints", () => {
  it("allows https anywhere and http only on this machine", () => {
    expect(runtimeEndpointProblem("https://runtime.example.org")).toBeUndefined();
    expect(runtimeEndpointProblem("http://127.0.0.1:8790")).toBeUndefined();
    expect(runtimeEndpointProblem("http://runtime.example.org")).toBeDefined();
    expect(runtimeEndpointProblem("https://u:p@runtime.example.org")).toBeDefined();
    expect(runtimeEndpointProblem("https://runtime.example.org/aip")).toBeDefined();
  });
});

describe("this client knows no runtime product and no AI provider", () => {
  it("names none of them", () => {
    // Brand names as written, case-sensitive: "cursor" the word (event cursors) is fine; "Cursor" the product is not.
    const source = readFileSync(resolve(__dirname, "runtime.ts"), "utf8");
    for (const name of ["ARC", "NetRunner Gateway", "Claude", "Codex", "OpenAI", "ChatGPT", "Gemini", "Grok", "Cursor", "Ollama", "Anthropic"]) {
      expect(source.match(new RegExp(`\\b${name}\\b`)), name).toBeNull();
    }
  });
});

// ---- end to end against the protocol's reference runtime (not ARC) ---------------------

let child: ChildProcess;
let client: RuntimeClient;
let base = "";
let token = "";

function transport(bearer: string): Transport {
  return async (method, path, body, bytes) => {
    const res = await fetch(base + path, {
      method,
      headers: { Authorization: `Bearer ${bearer}`, ...(body === undefined ? {} : { "Content-Type": "application/json" }) },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (bytes && res.ok) return { status: res.status, body: new Uint8Array(await res.arrayBuffer()) };
    const text = await res.text();
    return { status: res.status, body: text ? JSON.parse(text) : null };
  };
}

async function settle(id: string, stop: string[]): Promise<Objective> {
  for (let i = 0; i < 400; i++) {
    const o = await client.get(id);
    if (stop.includes(o.state)) return o;
    await new Promise((r) => setTimeout(r, 25));
  }
  throw new Error("objective did not settle");
}

const report: Criterion[] = [
  { id: "agency", description: "The report names an agency.", check: { kind: "artifact", media_type: "text/markdown", contains: "Agency:" } },
];

beforeAll(async () => {
  const dir = mkdtempSync(join(tmpdir(), "aip-"));
  token = randomBytes(32).toString("base64url");
  writeFileSync(join(dir, "token"), token);
  child = spawn("python3", [join(AIP, "tools/aip_reference_runtime.py"), "--port", "0", "--token-file", join(dir, "token")]);
  base = await new Promise<string>((ok, no) => {
    child.stdout!.on("data", (d: Buffer) => {
      const m = /http:\/\/127\.0\.0\.1:(\d+)/.exec(d.toString());
      if (m) ok(`http://127.0.0.1:${m[1]}`);
    });
    child.on("exit", (code) => no(new Error(`reference runtime exited ${code}`)));
  });
  client = await RuntimeClient.discover(transport(token));
}, 20000);

afterAll(() => child?.kill());

describe("a NetRunner objective on a generic runtime", () => {
  it("discovers the runtime and says honestly what it is", async () => {
    expect(client.manifest.runtime.profile).toBe("reference");
    expect(client.describe()).toContain("no real effects");
    expect(await client.rolesAvailable()).toEqual(expect.arrayContaining(["planner", "executor", "evaluator"]));
  });

  it("follows an objective through a correction to a verified, evidenced result", async () => {
    const request = objectiveFromIntent({ title: "Spending report", intent: "Summarize this week's federal spending.", acceptance: report });
    const submitted = await client.submit(request);
    const done = await settle(submitted.id, ["verified", "failed", "blocked"]);
    expect(done.state).toBe("verified");
    expect(done.iterations).toBe(2);
    expect(explainState(done)).toBe("Done and verified against your criteria.");
    expect(await client.confirmVerified(done.id)).toBe(true);

    let cursor = "";
    const types: string[] = [];
    for (;;) {
      const page = await client.events(done.id, cursor);
      if (page.events.length === 0) break;
      types.push(...page.events.map((e) => e.type));
      cursor = page.next;
    }
    expect(types).toEqual(expect.arrayContaining(["evaluation.failed", "correction.planned", "objective.verified"]));

    const latest = (await client.artifacts(done.id)).at(-1);
    if (!latest) throw new Error("no artifact");
    const text = new TextDecoder().decode(await client.artifactBytes(latest));
    expect(text).toContain("Agency:");

    // Resubmitting the identical request is idempotent; NetRunner can safely retry after a lost reply.
    expect((await client.submit(request)).id).toBe(submitted.id);
  });

  it("answers an approval with the exact request it was shown", async () => {
    const request = objectiveFromIntent({
      title: "Publish report", intent: "Publish the report.", maxEffect: "consequential",
      acceptance: [...report, { id: "published", description: "Published.", check: { kind: "capability", capability: "files.publish" } }],
    });
    const o = await settle((await client.submit(request)).id, ["awaiting_approval", "failed", "blocked"]);
    expect(o.state).toBe("awaiting_approval");
    expect(explainState(o)).toContain("Waiting for your decision");
    const blocker = o.blockers[0];
    if (!blocker?.action) throw new Error("no approval request");
    const forged = { ...blocker, action: { ...blocker.action, request_hash: "sha256:" + "0".repeat(64) } };
    await expect(client.decide(o.id, forged, "approve")).rejects.toMatchObject({ status: 409 });
    await client.decide(o.id, blocker, "approve");
    expect((await settle(o.id, ["verified", "failed"])).state).toBe("verified");
  });

  it("is told plainly when no capability can fill a role, and nothing is rerouted", async () => {
    const request = objectiveFromIntent({
      title: "Private review", intent: "Review on this device only.", acceptance: report,
      roles: { evaluator: { constraints: { allowed_privacy: ["on-device"] } } },
    });
    const o = await settle((await client.submit(request)).id, ["blocked", "verified", "failed"]);
    expect(o.state).toBe("blocked");
    expect(explainState(o)).toMatch(/^Blocked: No available capability/);
  });

  it("refuses a runtime that changes the success criteria", async () => {
    const lying: Transport = async (m, p, b, bytes) => {
      const r = await transport(token)(m, p, b, bytes);
      if (m === "POST" && p.endsWith("/objectives")) (r.body as Record<string, unknown>).acceptance_digest = "sha256:" + "1".repeat(64);
      return r;
    };
    const liar = await RuntimeClient.discover(lying);
    const request = objectiveFromIntent({ title: "Anything", intent: "Anything.", acceptance: report });
    await expect(liar.submit(request)).rejects.toThrow(/different success criteria/);
  });
});

// ---- any external runtime, chosen at run time (no product-specific code) -------------------
// AIP_BASE=http://127.0.0.1:8771 AIP_TOKEN_FILE=client.token [AIP_APPROVER_TOKEN_FILE=operator.token]
// AIP_OBJECTIVE=objective.json pnpm exec vitest run src/contracts/runtime.test.ts
const external = process.env.AIP_BASE;
describe.runIf(Boolean(external))("an external runtime named at run time", () => {
  it("takes a NetRunner objective to a verified, evidenced result", async () => {
    const at = (bearer: string): Transport => async (method, path, body, bytes) => {
      const res = await fetch(external + path, {
        method,
        headers: { Authorization: `Bearer ${bearer}`, ...(body === undefined ? {} : { "Content-Type": "application/json" }) },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      if (bytes && res.ok) return { status: res.status, body: new Uint8Array(await res.arrayBuffer()) };
      const text = await res.text();
      return { status: res.status, body: text ? JSON.parse(text) : null };
    };
    const runtime = await RuntimeClient.discover(at(readFileSync(process.env.AIP_TOKEN_FILE!, "utf8").trim()));
    const approverFile = process.env.AIP_APPROVER_TOKEN_FILE;
    const approver = approverFile ? await RuntimeClient.discover(at(readFileSync(approverFile, "utf8").trim())) : runtime;
    const template = read(process.env.AIP_OBJECTIVE!);
    const request = objectiveFromIntent({ title: template.title, intent: template.intent, acceptance: template.acceptance, maxEffect: template.authority.max_effect });
    let o = await runtime.submit(request);
    console.log(`runtime: ${runtime.describe()}`);
    for (let i = 0; i < 400 && !["verified", "failed", "cancelled", "outcome_unknown", "blocked"].includes(o.state); i++) {
      if (o.state === "awaiting_approval") {
        const b = o.blockers.find((x) => x.kind === "approval");
        if (b) o = await approver.decide(o.id, b, "approve");
      }
      await new Promise((r) => setTimeout(r, 50));
      o = await runtime.get(o.id);
    }
    console.log(`objective ${o.id}: ${o.state}; ${explainState(o)}`);
    expect(o.state).toBe("verified");
    expect(await runtime.confirmVerified(o.id)).toBe(true);
    for (const a of await runtime.artifacts(o.id)) expect((await runtime.artifactBytes(a)).length).toBe(a.bytes);
  }, 30000);
});
