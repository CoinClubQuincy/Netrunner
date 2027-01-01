import { describe, expect, it } from "vitest";
import { MAX_CODE_ATTEMPTS, maySave, pairingReducer, typedCodeMatches, type PairingEvent, type PairingState } from "./pairing";

const run = (events: PairingEvent[], from: PairingState = { phase: "idle" }) => events.reduce(pairingReducer, from);
const begun: PairingEvent = { type: "begun", handle: "h1", code: "929299", macID: "mac-vector" };

describe("pairing state machine (H1)", () => {
  it("saves only after the Mac approved and the owner typed the matching code here", () => {
    const s = run([{ type: "start", address: "http://192.168.1.20:18080" }, begun, { type: "macApproved" }, { type: "typed", code: "929299" }]); // secret-scan: allow private-address: pairing state-machine fixture address
    expect(s).toEqual({ phase: "saving", handle: "h1", macID: "mac-vector" });
    expect(maySave(s)).toBe(true);
    expect(run([{ type: "saved", gatewayId: "G" }], s)).toEqual({ phase: "saved", macID: "mac-vector", gatewayId: "G" });
  });

  it("never reaches saving from any state without the Mac's approval and the typed code", () => {
    const all: PairingEvent[] = [
      { type: "start", address: "a" },
      begun,
      { type: "macApproved" },
      { type: "typed", code: "000000" },
      { type: "typed", code: "929299" },
      { type: "codesDiffer" },
      { type: "saved", gatewayId: "G" },
      { type: "error", message: "x" },
      { type: "reset" },
    ];
    // Exhaustive walk of every event sequence up to length 5: a "saving" state is only ever
    // reached by an event "typed" with the right code, immediately in the confirm phase.
    const walk = (s: PairingState, depth: number) => {
      if (depth === 0) return;
      for (const e of all) {
        const next = pairingReducer(s, e);
        if (next.phase === "saving" && s.phase !== "saving") {
          expect(s.phase).toBe("confirm");
          expect(e).toEqual({ type: "typed", code: "929299" });
        }
        if (next.phase === "saved") expect(["saving", "saved"]).toContain(s.phase);
        walk(next, depth - 1);
      }
    };
    walk({ phase: "idle" }, 5);
  });

  it("typing before the Mac approved does nothing", () => {
    const s = run([{ type: "start", address: "a" }, begun, { type: "typed", code: "929299" }]);
    expect(s.phase).toBe("awaitingMac");
    expect(maySave(s)).toBe(false);
  });

  it("a wrong code keeps asking, then cancels after the limit; nothing is saved", () => {
    let s = run([{ type: "start", address: "a" }, begun, { type: "macApproved" }, { type: "typed", code: "123456" }]);
    expect(s).toMatchObject({ phase: "confirm", attempts: 1, mismatch: true });
    for (let i = 1; i < MAX_CODE_ATTEMPTS; i++) s = pairingReducer(s, { type: "typed", code: "123456" });
    expect(s.phase).toBe("cancelled");
    expect(maySave(s)).toBe(false);
  });

  it("'codes differ' cancels at either step", () => {
    expect(run([{ type: "start", address: "a" }, begun, { type: "codesDiffer" }]).phase).toBe("cancelled");
    expect(run([{ type: "start", address: "a" }, begun, { type: "macApproved" }, { type: "codesDiffer" }]).phase).toBe("cancelled");
  });

  it("errors fail the attempt; a new attempt starts clean", () => {
    const failed = run([{ type: "start", address: "a" }, { type: "error", message: "Pairing failed: the Mac's owner declined" }]);
    expect(failed).toEqual({ phase: "failed", message: "Pairing failed: the Mac's owner declined" });
    expect(run([{ type: "start", address: "b" }], failed)).toEqual({ phase: "starting", address: "b" });
  });

  it("code rule", () => {
    expect(typedCodeMatches("929299", " 929 299 ")).toBe(true);
    expect(typedCodeMatches("929299", "92929")).toBe(false);
    expect(typedCodeMatches("929299", "92929a")).toBe(false);
    expect(typedCodeMatches("012345", "012345")).toBe(true);
  });
});
