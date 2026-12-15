import { describe, it, expect } from "vitest";
import { RuntimeClient, decodeManifest, acceptanceDigest, type Objective, type Transport, type Criterion } from "./runtime";

const criteria: Criterion[] = [{ id: "check", description: "Test criterion", check: { kind: "manual" } }];
const manifest = {
  protocol: "aip", version: "0.1", runtime: { name: "fixture", version: "1", profile: "fixture" },
  auth: { schemes: ["bearer"] }, endpoints: { capabilities: "/aip/capabilities", objectives: "/aip/objectives" }, features: [],
};
async function objective(over: Partial<Objective> = {}): Promise<Objective> {
  return { id: "obj-1", client_request_id: "req-1", title: "Fixture", state: "verified",
    acceptance: criteria, acceptance_digest: await acceptanceDigest(criteria), iterations: 1, blockers: [],
    created_at: "2026-12-01T00:00:00Z", updated_at: "2026-12-01T00:00:00Z", ...over };
}
async function client(reply: Transport) {
  return RuntimeClient.discover((m,p,b,bytes) => p === "/.well-known/aip.json"
    ? Promise.resolve({ status: 200, body: manifest }) : reply(m,p,b,bytes));
}

describe("objective and transport boundaries", () => {
  it("refuses ambiguous manifest paths", () => {
    for (const path of ["//other.example/objectives", "/aip/../objectives", "/aip/./objectives"]) {
      expect(() => decodeManifest({ ...manifest, endpoints: { ...manifest.endpoints, objectives: path } })).toThrow();
    }
  });
  it("checks the returned objective and its actual acceptance digest", async () => {
    const wrong = await objective({ id: "other" });
    const a = await client(async () => ({ status: 200, body: wrong }));
    await expect(a.get("obj-1")).rejects.toThrow(/different objective/);
    const forged = await objective({ acceptance: [{ ...criteria[0]!, description: "Changed" }] });
    const b = await client(async () => ({ status: 200, body: forged }));
    await expect(b.get("obj-1")).rejects.toThrow(/different success criteria/);
  });
  it("remembers immutable acceptance across subsequent responses in this session", async () => {
    const first = await objective();
    const changed = [{ ...criteria[0]!, description: "Changed" }];
    const next = await objective({ acceptance: changed, acceptance_digest: await acceptanceDigest(changed) });
    let calls = 0;
    const a = await client(async () => ({ status: 200, body: calls++ ? next : first }));
    await a.get("obj-1");
    await expect(a.get("obj-1")).rejects.toThrow(/different success criteria/);
  });
  it("refuses evidence and events belonging to another objective", async () => {
    const a = await client(async (_m,path) => ({ status: 200, body: path.endsWith("/events")
      ? { events: [{ objective_id: "other", seq: 1, type: "objective.verified", data: {} }], next: "1" }
      : { evidence: [{ id: "e-1", objective_id: "other", acceptance_id: "check", result: "pass" }] } }));
    await expect(a.events("obj-1")).rejects.toThrow(/different objective/);
    await expect(a.evidence("obj-1")).rejects.toThrow(/different objective/);
  });
  it("refuses unsafe artifact paths before invoking transport", async () => {
    let called = false;
    const a = await client(async () => { called = true; return { status: 200, body: new Uint8Array() }; });
    await expect(a.artifactBytes({ id: "a", objective_id: "obj-1", name: "Fixture", media_type: "text/plain",
      bytes: 0, sha256: "sha256:" + "0".repeat(64), created_at: "", href: "//other.example/a" })).rejects.toThrow(/unsafe/);
    expect(called).toBe(false);
  });
});
