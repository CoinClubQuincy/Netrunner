// The pairing flow as the desktop interface drives it, as a pure state machine. The Rust core
// runs the three steps (`gateway_pair_begin`, `gateway_pair_finish`, `gateway_pair_confirm`);
// this reducer decides what the screen shows and, above all, when saving is allowed.
//
// H1 (CHANNEL-V1-REVIEW.md): the Mac's approval plus a sealed hello prove only that whatever
// answered holds the key it sent. The pairing is saved only after the owner types, on this
// computer, the 6-digit code their Mac showed, and it matches. The phone asks the same question
// as yes/no; typing it is the reviewer's recommended hardening and asks the same thing.

export type PairingState =
  | { phase: "idle" }
  | { phase: "starting"; address: string }
  /** The code is on screen; the owner compares it with the Mac's prompt and approves there. */
  | { phase: "awaitingMac"; handle: string; code: string; macID: string }
  /** The Mac approved and answered sealed. Nothing is saved yet. */
  | { phase: "confirm"; handle: string; code: string; macID: string; attempts: number; mismatch: boolean }
  | { phase: "saving"; handle: string; macID: string }
  | { phase: "saved"; macID: string; gatewayId: string }
  | { phase: "failed"; message: string }
  | { phase: "cancelled"; message: string };

export type PairingEvent =
  | { type: "start"; address: string }
  | { type: "begun"; handle: string; code: string; macID: string }
  | { type: "macApproved" }
  | { type: "typed"; code: string }
  | { type: "codesDiffer" }
  | { type: "saved"; gatewayId: string }
  | { type: "error"; message: string }
  | { type: "reset" };

export const MAX_CODE_ATTEMPTS = 3;

/** Same rule as `codeConfirmed` in gatewayClient.ts (the Rust core re-checks it). */
export function typedCodeMatches(expected: string, typed: string): boolean {
  const clean = typed.replace(/\s+/g, "");
  if (!/^\d{6}$/.test(clean) || clean.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < clean.length; i++) diff |= clean.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}

export function pairingReducer(state: PairingState, event: PairingEvent): PairingState {
  if (event.type === "reset") return { phase: "idle" };
  switch (state.phase) {
    case "idle":
    case "failed":
    case "cancelled":
    case "saved":
      return event.type === "start" ? { phase: "starting", address: event.address } : state;
    case "starting":
      if (event.type === "begun") return { phase: "awaitingMac", handle: event.handle, code: event.code, macID: event.macID };
      if (event.type === "error") return { phase: "failed", message: event.message };
      return state;
    case "awaitingMac":
      if (event.type === "macApproved") return { phase: "confirm", handle: state.handle, code: state.code, macID: state.macID, attempts: 0, mismatch: false };
      if (event.type === "error") return { phase: "failed", message: event.message };
      if (event.type === "codesDiffer") return { phase: "cancelled", message: "Cancelled: the codes did not match. Nothing was saved." };
      return state;
    case "confirm":
      if (event.type === "typed") {
        if (typedCodeMatches(state.code, event.code)) return { phase: "saving", handle: state.handle, macID: state.macID };
        const attempts = state.attempts + 1;
        if (attempts >= MAX_CODE_ATTEMPTS) return { phase: "cancelled", message: "The code did not match the Mac's. Nothing was saved." };
        return { ...state, attempts, mismatch: true };
      }
      if (event.type === "codesDiffer") return { phase: "cancelled", message: "Cancelled: the codes did not match. Nothing was saved." };
      if (event.type === "error") return { phase: "failed", message: event.message };
      return state;
    case "saving":
      if (event.type === "saved") return { phase: "saved", macID: state.macID, gatewayId: event.gatewayId };
      if (event.type === "error") return { phase: "failed", message: event.message };
      return state;
  }
}

/** The only state from which the interface may ask the core to save a pairing. */
export const maySave = (s: PairingState): boolean => s.phase === "saving";
