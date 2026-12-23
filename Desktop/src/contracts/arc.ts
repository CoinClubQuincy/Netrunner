// ARC client contract (desktop port of Tools/ArcBridge.swift).
//
// Read-only. The desktop can read ARC's status, its observation catalog, recent observation
// jobs and the event feed. It cannot submit work, change ARC, or use ARC as an executor:
// the roadmap keeps ARC execution on an owner authorization hold, and the desktop honours
// it the same way the phone does. The Rust side enforces every rule here again; this module
// exists so the interface can explain a refusal before anything leaves the machine.

export const ARC_SCHEMA = "netrunner.arc/v1";
export const ARC_MAX_RESPONSE_BYTES = 256 * 1024;

/** The twelve observations the ARC gateway serves; identical to `ArcBridge.observations`. */
export const ARC_OBSERVATIONS: ReadonlyArray<readonly [id: string, label: string]> = [
  ["system.status", "Arc system status"],
  ["system.inventory", "Arc hardware inventory"],
  ["storage.status", "Arc storage status"],
  ["service.list", "Arc service inventory"],
  ["vm.list", "Arc virtual machine inventory"],
  ["container.list", "Arc container inventory"],
  ["toolchain.status", "Arc toolchain availability"],
  ["security.status", "Arc security service posture"],
  ["backup.status", "Arc backup repository status"],
  ["storage.mounts", "Arc mounted filesystem inventory"],
  ["storage.devices", "Arc storage device inventory"],
  ["package.list", "Arc installed package inventory"],
];

export type ArcPath =
  | { kind: "status" }
  | { kind: "capabilities" }
  | { kind: "observe"; id: string }
  | { kind: "jobs" }
  | { kind: "events"; cursor: number };

export function arcPath(p: ArcPath): string {
  switch (p.kind) {
    case "status":
      return "/v1/status";
    case "capabilities":
      return "/v1/capabilities";
    case "observe":
      if (!ARC_OBSERVATIONS.some(([id]) => id === p.id)) throw new Error("Unknown ARC observation.");
      return "/v1/observe/" + p.id;
    case "jobs":
      return "/v1/jobs";
    case "events":
      if (!Number.isSafeInteger(p.cursor) || p.cursor < 0) throw new Error("Invalid event cursor.");
      return "/v1/events/" + String(p.cursor);
  }
}

/**
 * ARC endpoints must be https with no credentials, path, query or fragment in the URL, exactly
 * as `ArcBridge.statusURL` requires. Returns a reason when the endpoint is refused.
 */
export function arcEndpointProblem(input: string): string | undefined {
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return "Enter the ARC address as https://host or https://host:port.";
  }
  if (url.protocol !== "https:") return "ARC is reached over https only.";
  if (url.username || url.password) return "Do not put credentials in the address.";
  if (url.search || url.hash) return "The address cannot carry a query or fragment.";
  if (url.pathname !== "/" && url.pathname !== "") return "Give the server address only, without a path.";
  if (url.hostname === "") return "The address needs a host.";
  return undefined;
}

/** Same rule as `ArcBridge.storeCredential`: 32–4096 printable ASCII characters, no spaces. */
export function arcTokenProblem(token: string): string | undefined {
  if (token.length < 32 || token.length > 4096) return "The ARC token must be 32 to 4096 characters.";
  for (let i = 0; i < token.length; i++) {
    const c = token.charCodeAt(i);
    if (c < 33 || c > 126) return "The ARC token may contain printable ASCII only, without spaces.";
  }
  return undefined;
}

export interface ArcEnvelope {
  schema: typeof ARC_SCHEMA;
  ok: true;
  [key: string]: unknown;
}

/** Accepts only a successful `netrunner.arc/v1` envelope. */
export function decodeArcEnvelope(value: unknown): ArcEnvelope {
  if (typeof value !== "object" || value === null) throw new Error("ARC returned something that is not JSON.");
  const v = value as Record<string, unknown>;
  if (v.schema !== ARC_SCHEMA || v.ok !== true) throw new Error("ARC returned an unexpected or unsuccessful response.");
  return v as ArcEnvelope;
}
