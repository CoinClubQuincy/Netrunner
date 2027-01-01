// Test-only stand-in for the Mac: the request handling of LLM/Backends/Remote/MacGateway.swift
// (route, startPairing, finishPairing, handleSealed, rotate, revoke, SealedResponder), written
// against the TypeScript channel. It lets the tests run the desktop client end to end with no
// network and no gateway process. Line references are to MacGateway.swift at 614413e.

import {
  ChannelError,
  CREDENTIAL_LIFETIME_S,
  FrameSealer,
  ReplayGuard,
  ROTATE_WITHIN_S,
  ROTATION_GRACE_S,
  commitment,
  comparisonCode,
  decodePublicKey,
  encodePublicKey,
  fromBase64,
  generatePrivateKey,
  open,
  randomBytes,
  toBase64,
  utf8,
  type PrivateKey,
} from "../channel";
import type { HttpReply, Transport } from "../gatewayClient";

export interface Device {
  id: string;
  name: string;
  publicKey: string;
  expiresAt: number;
  previousPublicKey?: string;
  previousValidUntil?: number;
  currentKeyUsed?: boolean;
}

export interface Recorded {
  path: string;
  headers: Record<string, string>;
  body: Uint8Array;
}

async function* once(bytes: Uint8Array): AsyncIterable<Uint8Array> {
  yield bytes;
}

const plain = (status: number, error: string): HttpReply => ({ status, body: once(utf8(JSON.stringify({ error }))) });
const plainJSON = (json: unknown): HttpReply => ({ status: 200, body: once(utf8(JSON.stringify(json))) });

export class FakeGateway implements Transport {
  identity!: PrivateKey;
  devices: Device[] = [];
  replay = new ReplayGuard();
  pending?: { id: string; name: string; commitment: string; macNonce: Uint8Array; created: number };
  /** The owner's answer on the Mac; receives the code the Mac computed. Default: Deny. */
  approve: (req: { name: string; code: string }) => Promise<boolean> = async () => false;
  /** Every request this "Mac" received, for the legacy-path and nonce tests. */
  log: Recorded[] = [];
  /** Codes shown in the Mac's approval prompt. */
  shownCodes: string[] = [];
  /** Test hook: answer the next sealed request with this sealed inner status. */
  sealedOverride?: { status: number; json: Record<string, unknown> };
  now = () => Date.now() / 1000;

  constructor(readonly macID: string) {}

  static async create(macID = "mac-test"): Promise<FakeGateway> {
    const g = new FakeGateway(macID);
    g.identity = await generatePrivateKey();
    return g;
  }

  async post(path: string, headers: Record<string, string>, body: Uint8Array): Promise<HttpReply> {
    const lower = Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v]));
    this.log.push({ path, headers: lower, body });
    // route(_:peer:conn:)
    if (path === "/pair/start") return this.startPairing(body);
    if (path === "/pair/finish") return this.finishPairing(body);
    if (path === "/v1/sealed") return this.handleSealed(lower, body);
    if (["/pair", "/v1/models", "/v1/model/prepare", "/v1/chat/completions"].includes(path)) return plain(426, "This gateway needs a newer NetRunner app");
    return plain(404, "Not Found");
  }

  private parse(body: Uint8Array): Record<string, unknown> | null {
    try {
      return JSON.parse(new TextDecoder().decode(body)) as Record<string, unknown>;
    } catch {
      return null;
    }
  }

  private startPairing(body: Uint8Array): HttpReply {
    const j = this.parse(body);
    const c = j?.commitment;
    if (typeof c !== "string" || !/^[0-9a-f]{64}$/.test(c)) return plain(400, "Bad pairing request");
    if (this.pending && this.now() - this.pending.created < 120) return plain(429, "Another pairing is in progress");
    this.pending = { id: toBase64(randomBytes(16)), name: String(j?.name ?? "device"), commitment: c, macNonce: randomBytes(16), created: this.now() };
    return plainJSON({
      version: "nr-gateway/1",
      pairing_id: this.pending.id,
      mac_id: this.macID,
      mac_public_key: encodePublicKey(this.identity.publicRaw),
      mac_nonce: toBase64(this.pending.macNonce),
    });
  }

  private async finishPairing(body: Uint8Array): Promise<HttpReply> {
    const j = this.parse(body);
    const nonce = typeof j?.device_nonce === "string" ? fromBase64(j.device_nonce) : null;
    let deviceKey: Uint8Array;
    try {
      deviceKey = await decodePublicKey(String(j?.device_public_key));
    } catch {
      return plain(400, "Bad pairing request");
    }
    if (typeof j?.pairing_id !== "string" || !nonce || nonce.length < 16) return plain(400, "Bad pairing request");
    const attempt = this.pending;
    if (!attempt || attempt.id !== j.pairing_id) return plain(403, "Pairing expired; start again");
    if ((await commitment(deviceKey, nonce)) !== attempt.commitment) {
      this.pending = undefined;
      return plain(403, "Pairing refused");
    }
    const code = await comparisonCode(this.macID, this.identity.publicRaw, deviceKey, nonce, attempt.macNonce);
    this.shownCodes.push(code);
    const approved = await this.approve({ name: attempt.name, code });
    this.pending = undefined;
    if (!approved) return plain(403, "Pairing denied");
    const now = this.now();
    const device: Device = { id: `device-${crypto.randomUUID()}`, name: attempt.name, publicKey: encodePublicKey(deviceKey), expiresAt: now + CREDENTIAL_LIFETIME_S };
    this.devices.push(device);
    return plainJSON({ device_id: device.id, expires_at: Math.floor(device.expiresAt) });
  }

  private async whole(responseKey: Uint8Array, status: number, json: Record<string, unknown>): Promise<HttpReply> {
    const s = new FrameSealer(responseKey);
    const head = await s.seal(utf8(JSON.stringify({ status, contentType: "application/json" })));
    const chunk = await s.seal(utf8(JSON.stringify(json)));
    const end = await s.seal(new Uint8Array(0), true);
    return { status: 200, body: once(new Uint8Array([...head, ...chunk, ...end])) };
  }

  /** A streamed (chat) answer: one frame per line, like SealedResponder.chunk. */
  private async streamed(responseKey: Uint8Array, lines: string[]): Promise<HttpReply> {
    const s = new FrameSealer(responseKey);
    const frames = [await s.seal(utf8(JSON.stringify({ status: 200, contentType: "text/event-stream" })))];
    for (const l of lines) frames.push(await s.seal(utf8(l)));
    frames.push(await s.seal(new Uint8Array(0), true));
    async function* chunks() {
      for (const f of frames) yield f;
    }
    return { status: 200, body: chunks() };
  }

  private async handleSealed(headers: Record<string, string>, body: Uint8Array): Promise<HttpReply> {
    const deviceID = headers["x-netrunner-device"];
    if (!deviceID || deviceID.length > 128) return plain(401, "Unknown device");
    const now = this.now();
    const device = this.devices.find((d) => d.id === deviceID);
    if (!device || device.expiresAt <= now) return plain(401, "Unknown or expired device; pair again");
    const keys: Array<[string, boolean]> = [[device.publicKey, true]];
    if (device.previousPublicKey && (device.previousValidUntil ?? 0) > now) keys.push([device.previousPublicKey, false]);
    let opened;
    let viaCurrentKey = false;
    for (const [k, isCurrent] of keys) {
      try {
        opened = await open(body, this.identity, fromBase64(k)!, this.macID, deviceID);
        viaCurrentKey = isCurrent;
        break;
      } catch {
        /* try the next key */
      }
    }
    if (!opened) return plain(401, "Request not sealed by a paired device");
    try {
      this.replay.admit(opened, now);
    } catch (e) {
      if (e instanceof ChannelError && e.failure === "staleClock") {
        return this.whole(opened.responseKey, 400, { error: "This device's clock differs from the Mac's by more than two minutes" });
      }
      return plain(401, "Request refused");
    }
    if (viaCurrentKey) device.currentKeyUsed = true;
    if (this.sealedOverride) {
      const o = this.sealedOverride;
      this.sealedOverride = undefined;
      return this.whole(opened.responseKey, o.status, o.json);
    }
    const e = opened.envelope;
    const inner = e.body ? fromBase64(e.body)! : new Uint8Array(0);
    const key = `${e.method} ${e.path}`;
    if (key === "GET /v1/hello") {
      return this.whole(opened.responseKey, 200, { version: "nr-gateway/1", mac_id: this.macID, device_id: deviceID, name: "Test Mac", expires_at: Math.floor(device.expiresAt) });
    }
    if (key === "GET /v1/models") return this.whole(opened.responseKey, 200, { object: "list", data: [{ id: "claude/claude-code", object: "model" }] });
    if (key === "POST /v1/chat/completions") {
      return this.streamed(opened.responseKey, ['data: {"choices":[{"delta":{"content":"hel"}}]}\n', "\n", 'data: {"choices":[{"delta":{"content":"lo"}}]}\n', "\n", "data: [DONE]\n", "\n"]);
    }
    if (key === "POST /v1/device/rotate") return this.rotate(device, inner, now, viaCurrentKey, opened.responseKey);
    if (key === "POST /v1/device/revoke") {
      this.devices = this.devices.filter((d) => d.id !== deviceID);
      return this.whole(opened.responseKey, 200, { revoked: true });
    }
    return this.whole(opened.responseKey, 404, { error: "Not Found" });
  }

  // MacGateway.rotate (review M1 rules), MacGateway.swift:601-643.
  private async rotate(device: Device, body: Uint8Array, now: number, viaCurrentKey: boolean, responseKey: Uint8Array): Promise<HttpReply> {
    const j = this.parse(body);
    let encoded: string;
    try {
      encoded = encodePublicKey(await decodePublicKey(String(j?.device_public_key)));
    } catch {
      return this.whole(responseKey, 400, { error: "Bad rotation request" });
    }
    if (device.publicKey === encoded) return this.whole(responseKey, 200, { expires_at: Math.floor(device.expiresAt) });
    if (encoded === device.previousPublicKey) return this.whole(responseKey, 409, { error: "A new key is required" });
    // markSeen ran before this, as in handleSealed; Swift evaluates currentKeyUsed after it too.
    if (!viaCurrentKey && device.currentKeyUsed) return this.whole(responseKey, 409, { error: "Rotate with the current key" });
    if (viaCurrentKey && device.expiresAt - now > ROTATE_WITHIN_S + 3600) return this.whole(responseKey, 409, { error: "Rotation is not due yet" });
    const graceRunning = device.previousPublicKey !== undefined && (device.previousValidUntil ?? 0) > now;
    if (!graceRunning) {
      device.previousPublicKey = device.publicKey;
      device.previousValidUntil = now + ROTATION_GRACE_S;
    }
    device.publicKey = encoded;
    device.currentKeyUsed = false;
    device.expiresAt = now + CREDENTIAL_LIFETIME_S;
    return this.whole(responseKey, 200, { expires_at: Math.floor(device.expiresAt) });
  }
}

/** A transport that answers every request with one unsealed status (a router, printer or attacker). */
export function unsealedResponder(status: number, error = "Unauthorized"): Transport & { calls: number } {
  const t = {
    calls: 0,
    async post(): Promise<HttpReply> {
      t.calls += 1;
      return plain(status, error);
    },
  };
  return t;
}
