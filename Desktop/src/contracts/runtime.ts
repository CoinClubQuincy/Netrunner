// Generic runtime client: the Augmentation Interop Protocol (AIP) 0.1, interop/aip/README.md.
//
// NetRunner uses this to hand an objective to any conforming runtime and follow it to a verified
// result: discover the runtime from its manifest, read its capabilities, submit, follow events,
// answer approval requests with the exact request hash, read artifacts and evidence, cancel.
//
// Nothing here knows which runtime product is on the other end, and nothing names an AI provider:
// roles are asked for by skills and constraints (AIP rule R6/R7). The same code talks to the
// protocol's reference runtime or to any other runtime that passes the conformance suite.
//
// Transport is injected. In the app it is the Rust backend (credentials stay in the OS credential
// store); in tests it is fetch against the reference runtime.

export const AIP_VERSION = "0.1";
export const EFFECTS = ["observe", "record", "mutate", "consequential", "destructive"] as const;
export const ROLES = ["planner", "executor", "evaluator", "researcher", "orchestrator"] as const;
export type Effect = (typeof EFFECTS)[number];
export type Role = (typeof ROLES)[number];
export type Profile = "native" | "fixture" | "reference";
export type ObjectiveState =
  | "accepted" | "planning" | "running" | "awaiting_approval" | "blocked"
  | "verifying" | "verified" | "failed" | "cancelled" | "outcome_unknown";

export const TERMINAL: ReadonlySet<ObjectiveState> = new Set(["verified", "failed", "cancelled", "outcome_unknown"]);
const STATES: ReadonlySet<string> = new Set([
  "accepted", "planning", "running", "awaiting_approval", "blocked", "verifying", "verified", "failed", "cancelled", "outcome_unknown",
]);
const HASH = /^sha256:[0-9a-f]{64}$/;
const ID = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;
const REL = /^\/[A-Za-z0-9._/-]*$/;

export interface Manifest {
  protocol: "aip";
  version: typeof AIP_VERSION;
  runtime: { name: string; version: string; profile: Profile; description?: string };
  auth: { schemes: Array<"bearer" | "none"> };
  endpoints: { capabilities: string; objectives: string };
  features: string[];
}

export interface Capability {
  id: string;
  kind: "tool" | "factory" | "intelligence" | "agent" | "runtime";
  title: string;
  summary?: string;
  effect: Effect;
  roles?: Role[];
  skills?: string[];
  availability: "available" | "degraded" | "unavailable";
  locality: "local" | "remote";
  constraints?: { cost_class?: string; privacy?: string; context_tokens?: number };
  provider?: string;
}

export interface Criterion {
  id: string;
  description: string;
  check: { kind: "artifact" | "capability" | "manual"; media_type?: string; contains?: string; capability?: string; expect?: Record<string, unknown> };
}

export interface RoleRequirement {
  skills?: string[];
  constraints?: { max_cost_class?: "free" | "metered" | "subscription"; allowed_privacy?: Array<"on-device" | "runtime-host" | "third-party">; context_tokens?: number };
}

export interface ObjectiveRequest {
  client_request_id: string;
  title: string;
  intent: string;
  start_condition?: string;
  acceptance: Criterion[];
  authority: { max_effect: Effect };
  scope?: { project?: string; resources?: string[] };
  constraints?: { max_iterations?: number; deadline?: string; budget?: { unit: "usd" | "tokens" | "minutes"; limit: number } };
  roles?: Partial<Record<Role, RoleRequirement>>;
  context?: Array<{ kind: "note" | "document" | "reference"; title?: string; content?: string; uri?: string }>;
}

export interface ApprovalAction { capability: string; effect: Effect; summary: string; request_hash: string }
export interface Blocker { kind: string; detail: string; approval_id?: string; action?: ApprovalAction }

export interface Objective {
  id: string;
  client_request_id: string;
  title: string;
  state: ObjectiveState;
  acceptance: Criterion[];
  acceptance_digest: string;
  plan?: { revision: number; steps: Array<{ id: string; title: string; state: string; role?: Role; capability?: string }> };
  iterations: number;
  blockers: Blocker[];
  created_at: string;
  updated_at: string;
}

export interface RuntimeEvent { objective_id: string; seq: number; at: string; type: string; data: Record<string, unknown> }
export interface Artifact { id: string; objective_id: string; name: string; media_type: string; bytes: number; sha256: string; created_at: string; href: string }
export interface Evidence {
  id: string; objective_id: string; acceptance_id: string; result: "pass" | "fail" | "unknown";
  method: string; producer?: string; candidate?: string; observed?: Record<string, unknown>; iteration?: number; recorded_at: string;
}

// ---- decoding: refuse anything a conforming runtime would not send ----------------------

function obj(v: unknown, what: string): Record<string, unknown> {
  if (typeof v !== "object" || v === null || Array.isArray(v)) throw new Error(`The runtime sent an invalid ${what}.`);
  return v as Record<string, unknown>;
}

function str(v: unknown, what: string, pattern?: RegExp): string {
  if (typeof v !== "string" || v.length === 0 || (pattern && !pattern.test(v))) throw new Error(`The runtime sent an invalid ${what}.`);
  return v;
}

function relativePath(value: unknown, what: string): string {
  const path = str(value, what, REL);
  if (path.includes("//") || path.split("/").some(p => p === "." || p === "..")) {
    throw new Error(`The runtime sent an unsafe ${what}.`);
  }
  return path;
}

export function decodeManifest(value: unknown): Manifest {
  const m = obj(value, "manifest");
  if (m.protocol !== "aip") throw new Error("This address does not serve an AIP runtime.");
  if (m.version !== AIP_VERSION) throw new Error(`The runtime speaks AIP ${String(m.version)}; NetRunner speaks ${AIP_VERSION}.`);
  const runtime = obj(m.runtime, "manifest");
  if (!["native", "fixture", "reference"].includes(runtime.profile as string)) throw new Error("The runtime did not declare a valid profile.");
  str(runtime.name, "runtime name", ID);
  const auth = obj(m.auth, "manifest");
  if (!Array.isArray(auth.schemes) || auth.schemes.length === 0 || !auth.schemes.every((s) => s === "bearer" || s === "none")) {
    throw new Error("The runtime declared no usable authentication scheme.");
  }
  const endpoints = obj(m.endpoints, "manifest");
  relativePath(endpoints.capabilities, "capabilities path");
  relativePath(endpoints.objectives, "objectives path");
  if (!Array.isArray(m.features)) throw new Error("The runtime sent an invalid manifest.");
  return m as unknown as Manifest;
}

export function decodeCapability(value: unknown): Capability {
  const c = obj(value, "capability");
  str(c.id, "capability id", ID);
  if (!["tool", "factory", "intelligence", "agent", "runtime"].includes(c.kind as string)) throw new Error("The runtime sent an invalid capability.");
  if (!EFFECTS.includes(c.effect as Effect)) throw new Error("The runtime sent an invalid capability.");
  if (!["available", "degraded", "unavailable"].includes(c.availability as string)) throw new Error("The runtime sent an invalid capability.");
  if (c.roles !== undefined && (!Array.isArray(c.roles) || !c.roles.every((r) => ROLES.includes(r as Role)))) {
    throw new Error("The runtime sent an invalid capability.");
  }
  return c as unknown as Capability;
}

export function decodeObjective(value: unknown): Objective {
  const o = obj(value, "objective");
  str(o.id, "objective id", ID);
  str(o.client_request_id, "client request id", ID);
  if (!STATES.has(o.state as string)) throw new Error("The runtime sent an unknown objective state.");
  str(o.acceptance_digest, "acceptance digest", HASH);
  if (!Array.isArray(o.acceptance) || o.acceptance.length === 0) throw new Error("The runtime sent an objective without acceptance criteria.");
  const criteria = new Set<string>();
  for (const entry of o.acceptance as unknown[]) {
    const criterion = obj(entry, "acceptance criterion");
    const id = str(criterion.id, "acceptance id", ID);
    if (criteria.has(id)) throw new Error("The runtime sent duplicate acceptance criteria.");
    criteria.add(id);
    str(criterion.description, "acceptance description");
    obj(criterion.check, "acceptance check");
  }
  if (!Array.isArray(o.blockers) || !Number.isSafeInteger(o.iterations) || (o.iterations as number) < 0) throw new Error("The runtime sent an invalid objective.");
  for (const b of o.blockers as unknown[]) {
    const blocker = obj(b, "blocker");
    if (blocker.kind === "approval") {
      const action = obj(blocker.action, "approval request");
      str(action.request_hash, "approval request hash", HASH);
      str(blocker.approval_id, "approval id", ID);
    }
  }
  return o as unknown as Objective;
}

export function decodeEvent(value: unknown): RuntimeEvent {
  const e = obj(value, "event");
  if (!Number.isSafeInteger(e.seq) || (e.seq as number) < 1) throw new Error("The runtime sent an invalid event.");
  str(e.objective_id, "event objective id", ID);
  str(e.type, "event type");
  obj(e.data, "event");
  return e as unknown as RuntimeEvent;
}

// ---- canonical JSON and hashes (AIP section 11) ---------------------------------------

export function canonical(value: unknown): string {
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return "[" + value.map(canonical).join(",") + "]";
  const keys = Object.keys(value as Record<string, unknown>).sort();
  return "{" + keys.map((k) => JSON.stringify(k) + ":" + canonical((value as Record<string, unknown>)[k])).join(",") + "}";
}

export async function sha256(data: string | Uint8Array): Promise<string> {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return "sha256:" + Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

export const acceptanceDigest = (acceptance: Criterion[]) => sha256(canonical(acceptance));

// ---- endpoint rule -------------------------------------------------------------------

/** https anywhere; plain http only to this machine. No credentials, path, query or fragment. */
export function runtimeEndpointProblem(input: string): string | undefined {
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return "Enter the runtime address as https://host or https://host:port.";
  }
  const loopback = url.hostname === "127.0.0.1" || url.hostname === "localhost" || url.hostname === "[::1]";
  if (url.protocol !== "https:" && !(url.protocol === "http:" && loopback)) return "Runtimes are reached over https (plain http only on this machine).";
  if (url.username || url.password) return "Do not put credentials in the address.";
  if (url.search || url.hash) return "The address cannot carry a query or fragment.";
  if (url.pathname !== "/" && url.pathname !== "") return "Give the server address only, without a path.";
  return undefined;
}

// ---- building objectives --------------------------------------------------------------

export function newRequestId(): string {
  return "nr-" + crypto.randomUUID();
}

/** An objective as Stella would phrase it. The acceptance list is fixed once submitted (R1). */
export function objectiveFromIntent(input: {
  title: string;
  intent: string;
  acceptance: Criterion[];
  maxEffect?: Effect;
  startCondition?: string;
  roles?: ObjectiveRequest["roles"];
  maxIterations?: number;
}): ObjectiveRequest {
  if (!input.title.trim() || !input.intent.trim()) throw new Error("An objective needs a title and an intent.");
  if (input.acceptance.length === 0) throw new Error("An objective needs at least one acceptance criterion.");
  const request: ObjectiveRequest = {
    client_request_id: newRequestId(),
    title: input.title.trim(),
    intent: input.intent.trim(),
    acceptance: input.acceptance,
    authority: { max_effect: input.maxEffect ?? "record" },
  };
  if (input.startCondition) request.start_condition = input.startCondition;
  if (input.roles) request.roles = input.roles;
  if (input.maxIterations) request.constraints = { max_iterations: input.maxIterations };
  return request;
}

// ---- the client ----------------------------------------------------------------------

export interface TransportResponse { status: number; body: unknown }
/** `bytes` set: return the raw response body (artifacts). */
export type Transport = (method: "GET" | "POST", path: string, body?: unknown, bytes?: boolean) => Promise<TransportResponse>;

export class RuntimeError extends Error {
  constructor(readonly status: number, readonly code: string, message: string) {
    super(message);
  }
}

function fail(r: TransportResponse): never {
  const e = (r.body as { error?: { code?: string; message?: string } } | null)?.error;
  throw new RuntimeError(r.status, e?.code ?? "unknown", e?.message ?? `The runtime answered ${r.status}.`);
}

export class RuntimeClient {
  private readonly bindings = new Map<string, { digest: string; requestId: string }>();
  private constructor(private readonly transport: Transport, readonly manifest: Manifest) {}

  private async boundObjective(value: unknown, expectedId?: string, expectedRequest?: { digest: string; requestId: string }): Promise<Objective> {
    const o = decodeObjective(value);
    if (expectedId !== undefined && o.id !== expectedId) throw new Error("The runtime returned a different objective.");
    const digest = await acceptanceDigest(o.acceptance);
    const prior = this.bindings.get(o.id);
    if (o.acceptance_digest !== digest ||
        (expectedRequest && (expectedRequest.digest !== digest || expectedRequest.requestId !== o.client_request_id)) ||
        (prior && (prior.digest !== digest || prior.requestId !== o.client_request_id))) {
      throw new Error("The runtime recorded different success criteria or request identity from the ones bound to this objective.");
    }
    this.bindings.set(o.id, { digest, requestId: o.client_request_id });
    return o;
  }

  static async discover(transport: Transport): Promise<RuntimeClient> {
    const r = await transport("GET", "/.well-known/aip.json");
    if (r.status !== 200) throw new Error("No AIP runtime answers at this address.");
    return new RuntimeClient(transport, decodeManifest(r.body));
  }

  /** Plain words for the Connections view; a fixture or reference runtime is never presented as doing real work. */
  describe(): string {
    const { name, version, profile } = this.manifest.runtime;
    const what = profile === "native" ? "runs real work on its host"
      : profile === "fixture" ? "runs demonstrations only; nothing it does is real"
      : "is a test runtime with no AI and no real effects";
    return `${name} ${version} ${what}.`;
  }

  private o(path = "") {
    return this.manifest.endpoints.objectives + path;
  }

  async capabilities(): Promise<Capability[]> {
    const r = await this.transport("GET", this.manifest.endpoints.capabilities);
    if (r.status !== 200) fail(r);
    return (obj(r.body, "capability list").capabilities as unknown[]).map(decodeCapability);
  }

  /** Roles this runtime could fill right now, by capability, never by provider. */
  async rolesAvailable(): Promise<Role[]> {
    const caps = await this.capabilities();
    return ROLES.filter((role) => caps.some((c) => c.availability === "available" && c.roles?.includes(role)));
  }

  /**
   * Submit and check the runtime recorded exactly the success criteria NetRunner sent (R1).
   * A runtime that changes them is refused here, before anything else is trusted.
   */
  async submit(request: ObjectiveRequest): Promise<Objective> {
    // Bind the actual submitted snapshot before awaiting transport.
    const snapshot = JSON.parse(JSON.stringify(request)) as ObjectiveRequest;
    const expected = { digest: await acceptanceDigest(snapshot.acceptance), requestId: snapshot.client_request_id };
    const r = await this.transport("POST", this.o(), snapshot);
    if (r.status !== 201 && r.status !== 200) fail(r);
    return this.boundObjective(r.body, undefined, expected);
  }

  async get(id: string): Promise<Objective> {
    const r = await this.transport("GET", this.o("/" + encodeURIComponent(str(id, "objective id", ID))));
    if (r.status !== 200) fail(r);
    return this.boundObjective(r.body, id);
  }

  /** One page of events after `cursor`; returns the next cursor. */
  async events(id: string, cursor = ""): Promise<{ events: RuntimeEvent[]; next: string }> {
    const q = cursor ? `?after=${encodeURIComponent(cursor)}` : "";
    const r = await this.transport("GET", this.o(`/${encodeURIComponent(str(id, "objective id", ID))}/events${q}`));
    if (r.status !== 200) fail(r);
    const body = obj(r.body, "event page");
    if (!Array.isArray(body.events)) throw new Error("The runtime sent an invalid event page.");
    const events = body.events.map(decodeEvent);
    if (events.some(e => e.objective_id !== id)) throw new Error("The runtime returned events for a different objective.");
    for (let i = 1; i < events.length; i++) {
      if (events[i]!.seq !== events[i - 1]!.seq + 1) throw new Error("The runtime's events are out of order.");
    }
    return { events, next: String(body.next ?? cursor) };
  }

  async artifacts(id: string): Promise<Artifact[]> {
    const r = await this.transport("GET", this.o(`/${encodeURIComponent(str(id, "objective id", ID))}/artifacts`));
    if (r.status !== 200) fail(r);
    const list = obj(r.body, "artifact list").artifacts;
    if (!Array.isArray(list)) throw new Error("The runtime sent an invalid artifact list.");
    return list.map(value => {
      const artifact = obj(value, "artifact");
      if (artifact.objective_id !== id) throw new Error("The runtime returned an artifact for a different objective.");
      str(artifact.id, "artifact id", ID);
      str(artifact.sha256, "artifact hash", HASH);
      relativePath(artifact.href, "artifact path");
      if (!Number.isSafeInteger(artifact.bytes) || (artifact.bytes as number) < 0) throw new Error("Invalid artifact size.");
      return artifact as unknown as Artifact;
    });
  }

  /** The artifact's bytes, refused unless they hash to what the runtime declared (R9). */
  async artifactBytes(a: Artifact): Promise<Uint8Array> {
    const r = await this.transport("GET", relativePath(a.href, "artifact path"), undefined, true);
    if (r.status !== 200) fail(r);
    const bytes = r.body as Uint8Array;
    if ((await sha256(bytes)) !== a.sha256 || bytes.length !== a.bytes) throw new Error(`${a.name} does not match its declared hash.`);
    return bytes;
  }

  async evidence(id: string): Promise<Evidence[]> {
    const r = await this.transport("GET", this.o(`/${encodeURIComponent(str(id, "objective id", ID))}/evidence`));
    if (r.status !== 200) fail(r);
    const list = obj(r.body, "evidence list").evidence;
    if (!Array.isArray(list)) throw new Error("The runtime sent an invalid evidence list.");
    return list.map(value => {
      const e = obj(value, "evidence");
      if (e.objective_id !== id) throw new Error("The runtime returned evidence for a different objective.");
      str(e.id, "evidence id", ID);
      str(e.acceptance_id, "evidence acceptance id", ID);
      if (!["pass", "fail", "unknown"].includes(e.result as string)) throw new Error("Invalid evidence result.");
      return e as unknown as Evidence;
    });
  }

  /** Answer exactly the request the runtime showed; a different hash is refused by the runtime (R4). */
  async decide(id: string, blocker: Blocker, decision: "approve" | "deny"): Promise<Objective> {
    if (blocker.kind !== "approval" || !blocker.approval_id || !blocker.action) throw new Error("That is not an approval request.");
    str(blocker.action.request_hash, "approval request hash", HASH);
    const r = await this.transport("POST", this.o(`/${encodeURIComponent(str(id, "objective id", ID))}/approvals/${encodeURIComponent(str(blocker.approval_id, "approval id", ID))}`),
      { decision, request_hash: blocker.action.request_hash });
    if (r.status !== 200) fail(r);
    return this.boundObjective(r.body, id);
  }

  async cancel(id: string): Promise<Objective> {
    const r = await this.transport("POST", this.o(`/${encodeURIComponent(str(id, "objective id", ID))}/cancel`), {});
    if (r.status !== 200) fail(r);
    return this.boundObjective(r.body, id);
  }

  /** Verified means verified: the state says so AND every criterion has passing evidence (R2). */
  async confirmVerified(id: string): Promise<boolean> {
    const o = await this.get(id);
    if (o.state !== "verified") return false;
    const passed = new Set((await this.evidence(id)).filter((e) => e.result === "pass").map((e) => e.acceptance_id));
    return o.acceptance.every((c) => passed.has(c.id));
  }
}

/** Plain-language status for Stella and the Plan Board. */
export function explainState(o: Objective): string {
  switch (o.state) {
    case "accepted":
    case "planning":
      return "Accepted; the runtime is planning.";
    case "running":
      return o.iterations > 1 ? `Working (attempt ${o.iterations}, after a correction).` : "Working.";
    case "verifying":
      return "Checking the result against your criteria.";
    case "awaiting_approval":
      return `Waiting for your decision: ${o.blockers.find((b) => b.kind === "approval")?.action?.summary ?? "an action needs approval"}.`;
    case "blocked":
      return `Blocked: ${o.blockers[0]?.detail ?? "something it needs is missing"}.`;
    case "verified":
      return "Done and verified against your criteria.";
    case "failed":
      return "Stopped without meeting your criteria.";
    case "cancelled":
      return "Cancelled.";
    case "outcome_unknown":
      return "Outcome unknown: something may or may not have happened. Nothing will be retried until it is checked.";
  }
}
