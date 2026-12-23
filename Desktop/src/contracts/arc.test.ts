import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { ARC_OBSERVATIONS, arcEndpointProblem, arcPath, arcTokenProblem, decodeArcEnvelope } from "./arc";

describe("ARC contract", () => {
  it("lists exactly the observations the phone lists", () => {
    const swift = readFileSync(join(__dirname, "../../../Tools/ArcBridge.swift"), "utf-8");
    const catalog = swift.split("static let observations = [")[1]!.split("]")[0]!;
    const ids = [...catalog.matchAll(/\("([a-z0-9_.]+)",\s*"([^"]+)"\)/g)].map((m) => [m[1], m[2]]);
    expect(ids).toEqual(ARC_OBSERVATIONS.map(([id, label]) => [id, label]));
  });
  it("builds read-only paths only", () => {
    expect(arcPath({ kind: "status" })).toBe("/v1/status");
    expect(arcPath({ kind: "observe", id: "vm.list" })).toBe("/v1/observe/vm.list");
    expect(arcPath({ kind: "events", cursor: 42 })).toBe("/v1/events/42");
    expect(() => arcPath({ kind: "observe", id: "../jobs" })).toThrow();
    expect(() => arcPath({ kind: "events", cursor: -1 })).toThrow();
  });
  it("requires https endpoints without credentials or paths", () => {
    expect(arcEndpointProblem("https://arc.example.net")).toBeUndefined();
    expect(arcEndpointProblem("https://arc.example.net:8443/")).toBeUndefined();
    expect(arcEndpointProblem("http://arc.example.net")).toMatch(/https/);
    expect(arcEndpointProblem("https://u:p@arc.example.net")).toMatch(/credentials/);
    expect(arcEndpointProblem("https://arc.example.net/v1")).toMatch(/path/);
    expect(arcEndpointProblem("https://arc.example.net/?a=1")).toMatch(/query/);
  });
  it("applies the phone's token rule", () => {
    expect(arcTokenProblem("a".repeat(32))).toBeUndefined();
    expect(arcTokenProblem("a".repeat(31))).toBeDefined();
    expect(arcTokenProblem("a".repeat(40) + " b")).toBeDefined();
  });
  it("accepts only successful netrunner.arc/v1 envelopes", () => {
    expect(decodeArcEnvelope({ schema: "netrunner.arc/v1", ok: true }).ok).toBe(true);
    expect(() => decodeArcEnvelope({ schema: "netrunner.arc/v1", ok: false })).toThrow();
    expect(() => decodeArcEnvelope({ schema: "other", ok: true })).toThrow();
    expect(() => decodeArcEnvelope(null)).toThrow();
  });
});
