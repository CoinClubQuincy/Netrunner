// The device side of nr-gateway/1: the TypeScript reference port of
// LLM/Backends/Remote/GatewayClient.swift and the pairing/verification rules of LANBinding.swift.
//
// In the app the Rust core runs this logic (src-tauri/src/gateway.rs) and the web view only
// sees pairing codes and outcomes. This file is the tested reference for it, with the transport
// injected so the tests can put a stand-in Mac, a rogue Mac or an unsealed refusal behind it.
//
// Invariants (CHANNEL-V1-REVIEW.md, 2026-12-07):
// - H1: a pairing is saved only after the owner confirms on this device that the Mac showed the
//   same 6-digit code. A sealed hello proves only that the responder holds the key IT sent.
// - H2: only a sealed inner 401 from the paired Mac, or an expired credential, removes a pairing.
//   An unsealed 401/403/426 (anything at the Mac's address can send one) never does.
// - M1: rotate only in the last 7 days of the credential, only while it is still valid, through
//   the current key; save the new credential at once; a failed rotation keeps the old key.
// - Legacy: there is no bearer-token path. Only /pair/start, /pair/finish and /v1/sealed are ever
//   requested, never with an Authorization header, and a pre-v1 secret is never sent anywhere.

import {
  ChannelError,
  FrameOpener,
  SEALED_CONTENT_TYPE,
  commitment,
  comparisonCode,
  decodeCredentials,
  decodePublicKey,
  encodeCredentials,
  encodePublicKey,
  equalBytes,
  fromBase64,
  generatePrivateKey,
  isExpired,
  makeEnvelope,
  needsRotation,
  randomBytes,
  seal,
  toBase64,
  utf8,
  type Credentials,
  type PrivateKey,
  type ResponseHead,
} from "./channel";

// ---------------------------------------------------------------------------------------
// Transport

export interface HttpReply {
  status: number;
  /** The body as it arrives. */
  body: AsyncIterable<Uint8Array>;
}

/** One HTTP POST to the gateway at a fixed origin. The Rust core uses reqwest without redirects. */
export interface Transport {
  post(path: string, headers: Record<string, string>, body: Uint8Array, timeoutSeconds: number): Promise<HttpReply>;
}

/** The only gateway paths a NetRunner device requests. */
export const CHANNEL_PATHS = ["/pair/start", "/pair/finish", "/v1/sealed"] as const;
export type ChannelPath = (typeof CHANNEL_PATHS)[number];

/**
 * Fail-closed request guard: refuses any path outside the channel, any Authorization header
 * and an unsealed /v1/sealed. The old bearer routes (/pair, /v1/models, /v1/chat/completions
 * in the clear) can never be built through it.
 */
export function assertChannelRequest(path: string, headers: Record<string, string>): asserts path is ChannelPath {
  if (!(CHANNEL_PATHS as readonly string[]).includes(path)) throw new GatewayError("legacy", `refused: ${path} is not a nr-gateway/1 path`);
  for (const name of Object.keys(headers)) {
    if (name.toLowerCase() === "authorization") throw new GatewayError("legacy", "refused: no bearer token is ever sent to a gateway");
  }
  if (path === "/v1/sealed") {
    const type = Object.entries(headers).find(([k]) => k.toLowerCase() === "content-type")?.[1];
    const device = Object.entries(headers).find(([k]) => k.toLowerCase() === "x-netrunner-device")?.[1];
    if (type !== SEALED_CONTENT_TYPE || !device) throw new GatewayError("legacy", "refused: /v1/sealed carries sealed bodies only");
  }
}

async function guardedPost(t: Transport, path: string, headers: Record<string, string>, body: Uint8Array, timeout: number) {
  assertChannelRequest(path, headers);
  try {
    return await t.post(path, headers, body, timeout);
  } catch (e) {
    if (e instanceof GatewayError) throw e;
    throw new GatewayError("unreachable", e instanceof Error ? e.message : String(e));
  }
}

async function readAll(body: AsyncIterable<Uint8Array>, cap: number): Promise<Uint8Array> {
  const parts: Uint8Array[] = [];
  let n = 0;
  for await (const c of body) {
    n += c.length;
    if (n > cap) throw new GatewayError("untrusted", "the answer was larger than allowed");
    parts.push(c);
  }
  const out = new Uint8Array(n);
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

// ---------------------------------------------------------------------------------------
// Errors (`GatewayClientError`)

export type GatewayErrorKind =
  /** The paired Mac refused in a sealed, authenticated answer. */
  | "rejected"
  /** Something at the Mac's address refused in an UNSEALED reply: never acted on. */
  | "refusedUnverified"
  | "unreachable"
  /** The answer was not a valid sealed response from the paired Mac. */
  | "untrusted"
  | "pairing"
  /** A pre-v1 (bearer) pairing or request: refused before anything is sent. */
  | "legacy";

export class GatewayError extends Error {
  constructor(
    readonly kind: GatewayErrorKind,
    readonly detail: string,
    readonly status?: number,
  ) {
    super(`${kind}${status !== undefined ? ` (${status})` : ""}: ${detail}`);
    this.name = "GatewayError";
  }
}

function jsonOf(bytes: Uint8Array): Record<string, unknown> | null {
  try {
    const v = JSON.parse(new TextDecoder().decode(bytes));
    return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

/** `GatewayClient.outerFailure`: an unsealed reply is reported, never trusted. */
export function outerFailure(status: number, body: Uint8Array): GatewayError {
  const message = String(jsonOf(body)?.error ?? "").slice(0, 200);
  if (status === 401 || status === 403 || status === 426) return new GatewayError("refusedUnverified", message, status);
  return new GatewayError("unreachable", `HTTP ${status}`, status);
}

// ---------------------------------------------------------------------------------------
// Client

export interface GatewayResponse {
  status: number;
  contentType: string;
  body: Uint8Array;
  json: Record<string, unknown> | null;
}

const MAX_WHOLE_RESPONSE = 1 << 20;
const MAX_STREAM_RESPONSE = 64 << 20;

export class GatewayClient {
  constructor(
    private readonly transport: Transport,
    private creds: Credentials,
    private readonly now: () => number = () => Date.now() / 1000,
  ) {}

  get credentials(): Credentials {
    return this.creds;
  }

  private async post(method: string, path: string, body: Uint8Array | null, timeout: number) {
    const envelope = makeEnvelope(method, path, body, this.now());
    const sealed = await seal(envelope, this.creds.macPublicKey, this.creds.deviceKey, this.creds.macID, this.creds.deviceID);
    const reply = await guardedPost(
      this.transport,
      "/v1/sealed",
      { "Content-Type": SEALED_CONTENT_TYPE, "X-NetRunner-Device": this.creds.deviceID },
      sealed.wire,
      timeout,
    );
    if (reply.status !== 200) throw outerFailure(reply.status, await readAll(reply.body, 4096).catch(() => new Uint8Array(0)));
    return { reply, opener: new FrameOpener(sealed.responseKey) };
  }

  /** One sealed request, whole response. Inner status is returned, not thrown. */
  async send(method: string, path: string, body: Uint8Array | null = null, timeout = 10): Promise<GatewayResponse> {
    const { reply, opener } = await this.post(method, path, body, timeout);
    let frames: Uint8Array[];
    try {
      frames = await opener.feed(await readAll(reply.body, MAX_WHOLE_RESPONSE));
      opener.finish();
    } catch (e) {
      if (e instanceof GatewayError) throw e;
      throw new GatewayError("untrusted", e instanceof ChannelError ? e.failure : String(e));
    }
    const head = parseHead(frames[0]);
    const rest = frames.slice(1);
    const out = new Uint8Array(rest.reduce((n, f) => n + f.length, 0));
    let at = 0;
    for (const f of rest) {
      out.set(f, at);
      at += f.length;
    }
    return { status: head.status, contentType: head.contentType, body: out, json: jsonOf(out) };
  }

  /**
   * One sealed request whose body arrives in frames (chat streams): yields each frame's text.
   * A non-200 inner status ends with `rejected`, sealed, so it is the Mac's own answer.
   */
  async *stream(method: string, path: string, body: Uint8Array | null = null, timeout = 300): AsyncGenerator<Uint8Array> {
    const { reply, opener } = await this.post(method, path, body, timeout);
    let head: ResponseHead | undefined;
    const errorParts: Uint8Array[] = [];
    let total = 0;
    try {
      for await (const chunk of reply.body) {
        total += chunk.length;
        if (total > MAX_STREAM_RESPONSE) throw new GatewayError("untrusted", "the answer was larger than allowed");
        for (const frame of await opener.feed(chunk)) {
          if (!head) head = parseHead(frame);
          else if (head.status === 200) {
            if (frame.length > 0) yield frame;
          } else errorParts.push(frame);
        }
      }
      opener.finish();
    } catch (e) {
      if (e instanceof GatewayError) throw e;
      throw new GatewayError("untrusted", e instanceof ChannelError ? e.failure : String(e));
    }
    if (!head) throw new GatewayError("untrusted", "missing response head");
    if (head.status !== 200) {
      const joined = errorParts.reduce((a, b) => {
        const o = new Uint8Array(a.length + b.length);
        o.set(a);
        o.set(b, a.length);
        return o;
      }, new Uint8Array(0));
      throw new GatewayError("rejected", String(jsonOf(joined)?.error ?? ""), head.status);
    }
  }

  /** Confirms that the paired Mac answers and still accepts this device. */
  async hello(): Promise<Record<string, unknown>> {
    const r = await this.send("GET", "/v1/hello");
    if (r.status !== 200) throw new GatewayError("rejected", String(r.json?.error ?? ""), r.status);
    // Sealed by the paired key, yet naming another Mac or device: not verified, and not a
    // refusal either (Swift reads this case as verified; the desktop does not).
    if (!r.json || r.json.mac_id !== this.creds.macID || r.json.device_id !== this.creds.deviceID) {
      throw new GatewayError("untrusted", "the Mac answered for another pairing");
    }
    if (typeof r.json.expires_at === "number") this.creds = { ...this.creds, expiresAt: r.json.expires_at };
    return r.json;
  }

  /**
   * Replaces this device's key (review M1). Refused locally unless rotation is due and the key
   * is still valid. The caller must save the returned credentials at once; until then the
   * previous key keeps working for the 24 h grace.
   */
  async rotate(): Promise<Credentials> {
    const now = this.now();
    if (isExpired(this.creds, now)) throw new GatewayError("rejected", "credential expired; pair again");
    if (!needsRotation(this.creds, now)) throw new GatewayError("pairing", "rotation is not due yet");
    const next = await generatePrivateKey();
    const r = await this.send("POST", "/v1/device/rotate", utf8(JSON.stringify({ device_public_key: encodePublicKey(next.publicRaw) })));
    if (r.status !== 200 || typeof r.json?.expires_at !== "number") throw new GatewayError("rejected", String(r.json?.error ?? ""), r.status);
    this.creds = { ...this.creds, deviceKey: next, expiresAt: r.json.expires_at };
    return this.creds;
  }

  /** Tells the Mac to forget this device. Best effort: the caller deletes its key either way. */
  async unpair(): Promise<void> {
    try {
      await this.send("POST", "/v1/device/revoke", null, 5);
    } catch {
      /* best effort */
    }
  }
}

function parseHead(frame: Uint8Array | undefined): ResponseHead {
  const j = frame ? jsonOf(frame) : null;
  if (!j || typeof j.status !== "number" || typeof j.contentType !== "string") throw new GatewayError("untrusted", "missing response head");
  return { status: j.status, contentType: j.contentType };
}

// ---------------------------------------------------------------------------------------
// Verification and removal decisions (LANBinding.check / verify), with H2 applied.

export type PairCheck = "verified" | "rejected" | "refusedUnverified" | "unreachable";

/** Maps one hello attempt to a check result. Only a SEALED inner 401 reads as rejected. */
export function pairCheckOf(error: GatewayError | null): PairCheck {
  if (!error) return "verified";
  if (error.kind === "rejected") return error.status === 401 ? "rejected" : "unreachable";
  if (error.kind === "refusedUnverified") return "refusedUnverified";
  return "unreachable";
}

export async function check(transport: Transport, creds: Credentials, now: () => number = () => Date.now() / 1000): Promise<PairCheck> {
  if (isExpired(creds, now())) return "rejected";
  try {
    await new GatewayClient(transport, creds, now).hello();
    return "verified";
  } catch (e) {
    return pairCheckOf(e instanceof GatewayError ? e : new GatewayError("unreachable", String(e)));
  }
}

/** H2: the one rule for deleting a saved pairing. */
export function shouldRemovePairing(result: PairCheck): boolean {
  return result === "rejected";
}

/** A saved secret that is not an nrk1 credential is a pre-v1 bearer token: refuse, never send. */
export async function credentialsOrRefuse(secret: string | null): Promise<Credentials> {
  const creds = secret ? await decodeCredentials(secret.trim()) : null;
  if (!creds) throw new GatewayError("legacy", "This pairing is from an older NetRunner version. Forget the Mac and pair again.");
  return creds;
}

/**
 * `LANConnectionManager.verify`: check the pairing, remove it only on a sealed refusal or an
 * expired key, rotate when due. `store` is the device's credential store for this Mac.
 */
export interface CredentialSlot {
  load(): Promise<string | null>;
  save(secret: string): Promise<void>;
  remove(): Promise<void>;
}

export async function verify(transport: Transport, slot: CredentialSlot, now: () => number = () => Date.now() / 1000): Promise<PairCheck> {
  const creds = await credentialsOrRefuse(await slot.load());
  const result = await check(transport, creds, now);
  if (shouldRemovePairing(result)) await slot.remove();
  if (result === "verified" && needsRotation(creds, now())) await rotateAndSave(transport, slot, creds, now);
  return result;
}

/** Rotates and saves; any failure keeps the old key, which works until it expires. */
export async function rotateAndSave(transport: Transport, slot: CredentialSlot, creds: Credentials, now: () => number): Promise<boolean> {
  if (!needsRotation(creds, now()) || isExpired(creds, now())) return false;
  try {
    const rotated = await new GatewayClient(transport, creds, now).rotate();
    await slot.save(encodeCredentials(rotated));
    return true;
  } catch {
    return false;
  }
}

// ---------------------------------------------------------------------------------------
// Pairing (`GatewayPairing`)

export interface PairingStart {
  macID: string;
  pairingID: string;
  code: string;
  macPublicKey: Uint8Array;
  deviceKey: PrivateKey;
  deviceNonce: Uint8Array;
}

async function postJSON(t: Transport, path: "/pair/start" | "/pair/finish", body: Record<string, string>, timeout: number) {
  const reply = await guardedPost(t, path, { "Content-Type": "application/json" }, utf8(JSON.stringify(body)), timeout);
  const bytes = await readAll(reply.body, 16 * 1024).catch(() => new Uint8Array(0));
  const json = jsonOf(bytes) ?? {};
  if (reply.status !== 200) {
    throw new GatewayError(
      "pairing",
      reply.status === 403 ? "the Mac's owner declined" : `HTTP ${reply.status} ${String(json.error ?? "").slice(0, 200)}`,
      reply.status,
    );
  }
  return json;
}

/** Step 1: commit to a fresh key, learn the Mac's key and nonce, compute the code. */
export async function beginPairing(t: Transport, deviceName: string): Promise<PairingStart> {
  const deviceKey = await generatePrivateKey();
  const deviceNonce = randomBytes(16);
  const json = await postJSON(t, "/pair/start", { name: deviceName, commitment: await commitment(deviceKey.publicRaw, deviceNonce) }, 10);
  const macNonce = typeof json.mac_nonce === "string" ? fromBase64(json.mac_nonce) : null;
  let macPublicKey: Uint8Array | null = null;
  try {
    macPublicKey = typeof json.mac_public_key === "string" ? await decodePublicKey(json.mac_public_key) : null;
  } catch {
    macPublicKey = null;
  }
  if (typeof json.pairing_id !== "string" || typeof json.mac_id !== "string" || !macPublicKey || !macNonce || macNonce.length < 16) {
    throw new GatewayError("pairing", "the Mac's answer was incomplete");
  }
  const code = await comparisonCode(json.mac_id, macPublicKey, deviceKey.publicRaw, deviceNonce, macNonce);
  return { macID: json.mac_id, pairingID: json.pairing_id, code, macPublicKey, deviceKey, deviceNonce };
}

/**
 * Step 2: reveal the key (the Mac checks the commitment and asks its owner), then prove the keys
 * with a sealed hello. Returns credentials that are NOT saved: see `confirmPairing`.
 */
export async function finishPairing(t: Transport, p: PairingStart, now: () => number = () => Date.now() / 1000): Promise<Credentials> {
  const json = await postJSON(
    t,
    "/pair/finish",
    { pairing_id: p.pairingID, device_public_key: encodePublicKey(p.deviceKey.publicRaw), device_nonce: toBase64(p.deviceNonce) },
    150,
  );
  if (typeof json.device_id !== "string" || typeof json.expires_at !== "number") throw new GatewayError("pairing", "the Mac's answer was incomplete");
  const creds: Credentials = { macID: p.macID, deviceID: json.device_id, macPublicKey: p.macPublicKey, deviceKey: p.deviceKey, expiresAt: json.expires_at };
  // The pairing answer is unauthenticated; a sealed round trip proves the keys work end to end.
  const client = new GatewayClient(t, creds, now);
  await client.hello();
  return client.credentials;
}

/** H1: the typed code must equal the code this device computed (constant time). */
export function codeConfirmed(expected: string, typed: string): boolean {
  const clean = typed.replace(/\s+/g, "");
  return /^\d{6}$/.test(clean) && equalBytes(utf8(expected), utf8(clean));
}

export interface PairingUI {
  /** Show the code while the owner approves on the Mac. */
  showCode(code: string): void;
  /** Ask the owner to type the code their Mac showed; null means they declined. */
  confirmCode(): Promise<string | null>;
}

export type PairOutcome = { saved: true; credentials: Credentials } | { saved: false; reason: string };

/**
 * `LANConnectionManager.pair`: begin → (advertised id check) → show code → finish (owner approves
 * on the Mac, sealed hello) → owner confirms the code HERE → save. Nothing is saved on any other
 * path; a decline after the Mac approved also asks the Mac (sealed, best effort) to forget us.
 */
export async function pairDevice(
  t: Transport,
  deviceName: string,
  ui: PairingUI,
  save: (encoded: string) => Promise<void>,
  options: { expectedMacID?: string; now?: () => number } = {},
): Promise<PairOutcome> {
  const now = options.now ?? (() => Date.now() / 1000);
  let start: PairingStart;
  try {
    start = await beginPairing(t, deviceName);
  } catch (e) {
    return { saved: false, reason: e instanceof Error ? e.message : String(e) };
  }
  if (options.expectedMacID && options.expectedMacID !== start.macID) return { saved: false, reason: "the Mac at this address is not the one selected" };
  ui.showCode(start.code);
  let creds: Credentials;
  try {
    creds = await finishPairing(t, start, now);
  } catch (e) {
    return { saved: false, reason: e instanceof Error ? e.message : String(e) };
  }
  const typed = await ui.confirmCode();
  if (typed === null || !codeConfirmed(start.code, typed)) {
    await new GatewayClient(t, creds, now).unpair();
    return { saved: false, reason: "not confirmed on this device, so nothing was saved" };
  }
  await save(encodeCredentials(creds));
  return { saved: true, credentials: creds };
}
