// NetRunner gateway channel, version 1 ("nr-gateway/1"): the TypeScript reference port of
// LLM/Backends/Remote/GatewayChannel.swift. Docs/GATEWAY_CHANNEL.md is the specification.
//
// In the desktop app the Rust core (src-tauri/src/channel.rs) seals and opens every request:
// it is the only part that touches the network or a credential, and the web view never holds a
// device private key. This file is the executable reference for that Rust code. It is pure
// (WebCrypto only, no I/O) and its tests check it against the Swift test vectors, so the phone,
// the gateway and the desktop are held to one byte-for-byte definition.
//
// HPKE (RFC 9180) auth mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM, written out
// with WebCrypto primitives (ECDH P-256, HMAC-SHA256, AES-GCM), because WebCrypto has no HPKE.

export const CHANNEL_VERSION = "nr-gateway/1";
export const MAX_CLOCK_SKEW_S = 120;
/** A device credential is valid this long after pairing or its last rotation. */
export const CREDENTIAL_LIFETIME_S = 30 * 24 * 3600;
/** Clients rotate their key once less than this much lifetime is left. */
export const ROTATE_WITHIN_S = 7 * 24 * 3600;
/** After a rotation the previous key keeps working this long. */
export const ROTATION_GRACE_S = 24 * 3600;
export const MAX_FRAME = 1 << 20;
export const SEALED_CONTENT_TYPE = "application/vnd.netrunner.sealed";
export const FRAMED_CONTENT_TYPE = "application/vnd.netrunner.frames";
export const CREDENTIAL_PREFIX = "nrk1:";

export type ChannelFailure = "malformed" | "authentication" | "replayed" | "staleClock" | "tooLarge" | "truncated";

export class ChannelError extends Error {
  constructor(readonly failure: ChannelFailure) {
    super(`nr-gateway/1: ${failure}`);
    this.name = "ChannelError";
  }
}

const subtle: SubtleCrypto = globalThis.crypto.subtle;
const enc = new TextEncoder();
const dec = new TextDecoder("utf-8", { fatal: true });

export const utf8 = (s: string): Uint8Array => enc.encode(s);

// ---------------------------------------------------------------------------------------
// Bytes

export function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

export function uint32(value: number): Uint8Array {
  return new Uint8Array([(value >>> 24) & 0xff, (value >>> 16) & 0xff, (value >>> 8) & 0xff, value & 0xff]);
}

export function readUint32(b: Uint8Array, at: number): number {
  return ((b[at]! << 24) | (b[at + 1]! << 16) | (b[at + 2]! << 8) | b[at + 3]!) >>> 0;
}

/** 8-byte big-endian counter. Sequences stay far below 2^53. */
function uint64(value: number): Uint8Array {
  const out = new Uint8Array(8);
  let v = value;
  for (let i = 7; i >= 0; i--) {
    out[i] = v % 256;
    v = Math.floor(v / 256);
  }
  return out;
}

export const lengthPrefixed = (data: Uint8Array): Uint8Array => concat(uint32(data.length), data);

export function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function toBase64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

/** Strict base64 (Foundation's `Data(base64Encoded:)` rejects the same inputs). */
export function fromBase64(text: string): Uint8Array | null {
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(text) || text.length % 4 !== 0) return null;
  try {
    const s = atob(text);
    return Uint8Array.from(s, (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}

export function randomBytes(count: number): Uint8Array {
  return globalThis.crypto.getRandomValues(new Uint8Array(count));
}

/** Constant-time comparison for codes and tags. */
export function equalBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i]! ^ b[i]!;
  return diff === 0;
}

async function sha256(data: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await subtle.digest("SHA-256", data));
}

// ---------------------------------------------------------------------------------------
// P-256 keys. Public keys travel as x9.63 uncompressed points (65 bytes), base64; private keys
// as the raw 32-byte scalar (CryptoKit's `rawRepresentation`).

export interface PrivateKey {
  readonly key: CryptoKey;
  /** x9.63 public point, 65 bytes. */
  readonly publicRaw: Uint8Array;
  /** Raw scalar, 32 bytes. */
  readonly scalar: Uint8Array;
}

const ECDH = { name: "ECDH", namedCurve: "P-256" } as const;

// PKCS#8 wrapper for a bare P-256 scalar (ECPrivateKey without the optional public key).
const PKCS8_P256_PREFIX = new Uint8Array([
  0x30, 0x41, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48,
  0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x27, 0x30, 0x25, 0x02, 0x01, 0x01, 0x04, 0x20,
]);

function b64urlToBytes(s: string): Uint8Array {
  const b = fromBase64(s.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(s.length / 4) * 4, "="));
  if (!b) throw new ChannelError("malformed");
  return b;
}

async function completePrivate(key: CryptoKey): Promise<PrivateKey> {
  const jwk = await subtle.exportKey("jwk", key);
  if (!jwk.d || !jwk.x || !jwk.y) throw new ChannelError("malformed");
  const scalar = b64urlToBytes(jwk.d);
  const publicRaw = concat(new Uint8Array([4]), b64urlToBytes(jwk.x), b64urlToBytes(jwk.y));
  if (scalar.length !== 32 || publicRaw.length !== 65) throw new ChannelError("malformed");
  return { key, publicRaw, scalar };
}

export async function generatePrivateKey(): Promise<PrivateKey> {
  const pair = (await subtle.generateKey(ECDH, true, ["deriveBits"])) as CryptoKeyPair;
  return completePrivate(pair.privateKey);
}

/** A private key from its raw 32-byte scalar. */
export async function privateKeyFromScalar(scalar: Uint8Array): Promise<PrivateKey> {
  if (scalar.length !== 32) throw new ChannelError("malformed");
  try {
    const key = await subtle.importKey("pkcs8", concat(PKCS8_P256_PREFIX, scalar), ECDH, true, ["deriveBits"]);
    return await completePrivate(key);
  } catch (e) {
    if (e instanceof ChannelError) throw e;
    throw new ChannelError("malformed");
  }
}

/** Validates an x9.63 point (on the curve) and imports it. */
export async function importPublic(raw: Uint8Array): Promise<CryptoKey> {
  if (raw.length !== 65 || raw[0] !== 4) throw new ChannelError("malformed");
  try {
    return await subtle.importKey("raw", raw, ECDH, true, []);
  } catch {
    throw new ChannelError("malformed");
  }
}

/** `GatewayChannel.publicKey(_:)`: base64 x9.63, 65 bytes, a point on P-256. */
export async function decodePublicKey(text: string): Promise<Uint8Array> {
  const raw = fromBase64(text);
  if (!raw || raw.length !== 65) throw new ChannelError("malformed");
  await importPublic(raw);
  return raw;
}

export const encodePublicKey = (raw: Uint8Array): string => toBase64(raw);

async function dh(priv: CryptoKey, publicRaw: Uint8Array): Promise<Uint8Array> {
  const pub = await importPublic(publicRaw);
  return new Uint8Array(await subtle.deriveBits({ name: "ECDH", public: pub }, priv, 256));
}

// ---------------------------------------------------------------------------------------
// Pairing

/** What the device sends before it learns anything about the Mac. */
export async function commitment(devicePublicKey: Uint8Array, deviceNonce: Uint8Array): Promise<string> {
  return hex(await sha256(concat(utf8("nr-pair-commit/1"), lengthPrefixed(devicePublicKey), lengthPrefixed(deviceNonce))));
}

/** The 6-digit code both screens show. */
export async function comparisonCode(
  macID: string,
  macPublicKey: Uint8Array,
  devicePublicKey: Uint8Array,
  deviceNonce: Uint8Array,
  macNonce: Uint8Array,
): Promise<string> {
  const d = await sha256(
    concat(
      utf8("nr-pair-code/1"),
      lengthPrefixed(utf8(macID)),
      lengthPrefixed(macPublicKey),
      lengthPrefixed(devicePublicKey),
      lengthPrefixed(deviceNonce),
      lengthPrefixed(macNonce),
    ),
  );
  return String(readUint32(d, 0) % 1_000_000).padStart(6, "0");
}

// ---------------------------------------------------------------------------------------
// HKDF-SHA256 and HPKE (RFC 9180)

async function hmac(key: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
  // An empty HKDF salt means HashLen zero bytes (RFC 5869); HMAC pads keys with zeros anyway.
  const k = await subtle.importKey("raw", key.length === 0 ? new Uint8Array(32) : key, { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  return new Uint8Array(await subtle.sign("HMAC", k, data));
}

export const hkdfExtract = (salt: Uint8Array, ikm: Uint8Array): Promise<Uint8Array> => hmac(salt, ikm);

export async function hkdfExpand(prk: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array> {
  if (length > 255 * 32) throw new ChannelError("tooLarge");
  const out: Uint8Array[] = [];
  let t: Uint8Array = new Uint8Array(0);
  for (let i = 1; out.length * 32 < length; i++) {
    t = await hmac(prk, concat(t, info, new Uint8Array([i])));
    out.push(t);
  }
  return concat(...out).slice(0, length);
}

const HPKE_V1 = utf8("HPKE-v1");
const KEM_ID = new Uint8Array([0x00, 0x10]); // DHKEM(P-256, HKDF-SHA256)
const KDF_ID = new Uint8Array([0x00, 0x01]); // HKDF-SHA256
const AEAD_ID = new Uint8Array([0x00, 0x02]); // AES-256-GCM
const SUITE_KEM = concat(utf8("KEM"), KEM_ID);
const SUITE_HPKE = concat(utf8("HPKE"), KEM_ID, KDF_ID, AEAD_ID);
const MODE_AUTH = 0x02;

const labeledExtract = (suite: Uint8Array, salt: Uint8Array, label: string, ikm: Uint8Array) =>
  hkdfExtract(salt, concat(HPKE_V1, suite, utf8(label), ikm));

const labeledExpand = (suite: Uint8Array, prk: Uint8Array, label: string, info: Uint8Array, length: number) =>
  hkdfExpand(prk, concat(new Uint8Array([(length >> 8) & 0xff, length & 0xff]), HPKE_V1, suite, utf8(label), info), length);

async function kemSharedSecret(dhBytes: Uint8Array, kemContext: Uint8Array): Promise<Uint8Array> {
  const prk = await labeledExtract(SUITE_KEM, new Uint8Array(0), "eae_prk", dhBytes);
  return labeledExpand(SUITE_KEM, prk, "shared_secret", kemContext, 32);
}

interface HpkeContext {
  key: CryptoKey;
  baseNonce: Uint8Array;
  exporterSecret: Uint8Array;
}

async function keySchedule(sharedSecret: Uint8Array, info: Uint8Array): Promise<HpkeContext> {
  const empty = new Uint8Array(0);
  const pskIdHash = await labeledExtract(SUITE_HPKE, empty, "psk_id_hash", empty);
  const infoHash = await labeledExtract(SUITE_HPKE, empty, "info_hash", info);
  const context = concat(new Uint8Array([MODE_AUTH]), pskIdHash, infoHash);
  const secret = await labeledExtract(SUITE_HPKE, sharedSecret, "secret", empty);
  const keyBytes = await labeledExpand(SUITE_HPKE, secret, "key", context, 32);
  const baseNonce = await labeledExpand(SUITE_HPKE, secret, "base_nonce", context, 12);
  const exporterSecret = await labeledExpand(SUITE_HPKE, secret, "exp", context, 32);
  const key = await subtle.importKey("raw", keyBytes, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
  return { key, baseNonce, exporterSecret };
}

const hpkeExport = (ctx: HpkeContext, exporterContext: Uint8Array, length: number) =>
  labeledExpand(SUITE_HPKE, ctx.exporterSecret, "sec", exporterContext, length);

export function info(macID: string, deviceID: string): Uint8Array {
  return utf8(`${CHANNEL_VERSION}|${macID}|${deviceID}`);
}

const RESPONSE_CONTEXT = utf8("nr-response/1");

// ---------------------------------------------------------------------------------------
// Requests

/** The sealed plaintext. `body` is base64 (Swift `Data` in JSON); absent when there is none. */
export interface Envelope {
  method: string;
  path: string;
  time: number;
  nonce: string;
  body?: string;
}

export function makeEnvelope(method: string, path: string, body: Uint8Array | null, nowSeconds = Math.floor(Date.now() / 1000)): Envelope {
  const e: Envelope = { method, path, time: Math.floor(nowSeconds), nonce: toBase64(randomBytes(16)) };
  if (body) e.body = toBase64(body);
  return e;
}

export interface Sealed {
  wire: Uint8Array;
  responseKey: Uint8Array;
}

export interface SealOptions {
  /** Test hook: a fixed ephemeral key, to reproduce a recorded request. Never set in the app. */
  ephemeral?: PrivateKey;
}

/** Client side: seal one request for the paired Mac (`GatewayChannel.seal`). */
export async function seal(
  envelope: Envelope,
  macPublicKey: Uint8Array,
  deviceKey: PrivateKey,
  macID: string,
  deviceID: string,
  options: SealOptions = {},
): Promise<Sealed> {
  const eph = options.ephemeral ?? (await generatePrivateKey());
  // AuthEncap: dh = DH(skE, pkR) || DH(skS, pkR); kem_context = enc || pkR || pkS.
  const dhBytes = concat(await dh(eph.key, macPublicKey), await dh(deviceKey.key, macPublicKey));
  const shared = await kemSharedSecret(dhBytes, concat(eph.publicRaw, macPublicKey, deviceKey.publicRaw));
  const ctx = await keySchedule(shared, info(macID, deviceID));
  const plaintext = utf8(JSON.stringify(envelope));
  const ciphertext = new Uint8Array(
    await subtle.encrypt({ name: "AES-GCM", iv: ctx.baseNonce, additionalData: utf8(deviceID), tagLength: 128 }, ctx.key, plaintext),
  );
  const responseKey = await hpkeExport(ctx, RESPONSE_CONTEXT, 32);
  const e = eph.publicRaw;
  return { wire: concat(new Uint8Array([(e.length >> 8) & 0xff, e.length & 0xff]), e, ciphertext), responseKey };
}

export interface Opened {
  envelope: Envelope;
  responseKey: Uint8Array;
  /** SHA-256(enc): identifies this exact request for the replay guard. */
  fingerprint: Uint8Array;
}

function parseEnvelope(plaintext: Uint8Array): Envelope {
  let v: unknown;
  try {
    v = JSON.parse(dec.decode(plaintext));
  } catch {
    throw new ChannelError("malformed");
  }
  const o = v as Record<string, unknown>;
  if (
    !o ||
    typeof o !== "object" ||
    typeof o.method !== "string" ||
    typeof o.path !== "string" ||
    typeof o.nonce !== "string" ||
    typeof o.time !== "number" ||
    !Number.isInteger(o.time) ||
    (o.body !== undefined && o.body !== null && (typeof o.body !== "string" || fromBase64(o.body) === null))
  ) {
    throw new ChannelError("malformed");
  }
  const e: Envelope = { method: o.method, path: o.path, time: o.time, nonce: o.nonce };
  if (typeof o.body === "string") e.body = o.body;
  return e;
}

/** Gateway side (`GatewayChannel.open`): used by the tests to stand in for the Mac. */
export async function open(wire: Uint8Array, macKey: PrivateKey, devicePublicKey: Uint8Array, macID: string, deviceID: string): Promise<Opened> {
  if (wire.length <= 2) throw new ChannelError("malformed");
  const encLength = (wire[0]! << 8) | wire[1]!;
  if (encLength <= 0 || wire.length <= 2 + encLength + 16) throw new ChannelError("malformed");
  const encapsulated = wire.slice(2, 2 + encLength);
  const ciphertext = wire.slice(2 + encLength);
  let plaintext: Uint8Array;
  let responseKey: Uint8Array;
  try {
    // AuthDecap: dh = DH(skR, pkE) || DH(skR, pkS); kem_context = enc || pkR || pkS.
    const dhBytes = concat(await dh(macKey.key, encapsulated), await dh(macKey.key, devicePublicKey));
    const shared = await kemSharedSecret(dhBytes, concat(encapsulated, macKey.publicRaw, devicePublicKey));
    const ctx = await keySchedule(shared, info(macID, deviceID));
    plaintext = new Uint8Array(
      await subtle.decrypt({ name: "AES-GCM", iv: ctx.baseNonce, additionalData: utf8(deviceID), tagLength: 128 }, ctx.key, ciphertext),
    );
    responseKey = await hpkeExport(ctx, RESPONSE_CONTEXT, 32);
  } catch {
    throw new ChannelError("authentication");
  }
  return { envelope: parseEnvelope(plaintext), responseKey, fingerprint: await sha256(encapsulated) };
}

// ---------------------------------------------------------------------------------------
// Response frames: 4-byte length || final flag || AES-256-GCM ciphertext || 16-byte tag.

export interface ResponseHead {
  status: number;
  contentType: string;
}

function frameNonce(sequence: number): Uint8Array {
  return concat(new Uint8Array(4), uint64(sequence));
}

function frameAAD(sequence: number, final: boolean): Uint8Array {
  return concat(utf8("nr-frame/1"), uint64(sequence), new Uint8Array([final ? 1 : 0]));
}

async function aesKey(raw: Uint8Array, usage: KeyUsage): Promise<CryptoKey> {
  if (raw.length !== 32) throw new ChannelError("malformed");
  return subtle.importKey("raw", raw, { name: "AES-GCM" }, false, [usage]);
}

/** Gateway side of the frames (the tests' stand-in Mac uses it). */
export class FrameSealer {
  private sequence = 0;
  private finished = false;
  constructor(private readonly key: Uint8Array) {}

  async seal(chunk: Uint8Array, final = false): Promise<Uint8Array> {
    if (this.finished || chunk.length > MAX_FRAME) throw new ChannelError("tooLarge");
    const k = await aesKey(this.key, "encrypt");
    const sealed = new Uint8Array(
      await subtle.encrypt({ name: "AES-GCM", iv: frameNonce(this.sequence), additionalData: frameAAD(this.sequence, final), tagLength: 128 }, k, chunk),
    );
    this.sequence += 1;
    this.finished = final;
    const body = concat(new Uint8Array([final ? 1 : 0]), sealed);
    return concat(uint32(body.length), body);
  }
}

/** Client side: reassembles and authenticates frames, in order, until the final one. */
export class FrameOpener {
  private sequence = 0;
  private finishedFlag = false;
  private buffer: Uint8Array = new Uint8Array(0);
  constructor(private readonly key: Uint8Array) {}

  get finished(): boolean {
    return this.finishedFlag;
  }

  /** Bytes still needed before the next frame can be opened (at least 1). */
  get wanted(): number {
    if (this.buffer.length < 4) return 4 - this.buffer.length;
    return Math.max(1, 4 + readUint32(this.buffer, 0) - this.buffer.length);
  }

  /** Feed received bytes; returns the plaintext of every frame completed by them. */
  async feed(data: Uint8Array): Promise<Uint8Array[]> {
    if (this.finishedFlag && data.length > 0) throw new ChannelError("malformed");
    this.buffer = concat(this.buffer, data);
    const out: Uint8Array[] = [];
    while (this.buffer.length >= 4) {
      const length = readUint32(this.buffer, 0);
      if (length < 17 || length > MAX_FRAME + 17) throw new ChannelError("malformed");
      if (this.buffer.length < 4 + length) break;
      const frame = this.buffer.slice(4, 4 + length);
      this.buffer = this.buffer.slice(4 + length);
      const final = frame[0] === 1;
      try {
        const k = await aesKey(this.key, "decrypt");
        out.push(
          new Uint8Array(
            await subtle.decrypt(
              { name: "AES-GCM", iv: frameNonce(this.sequence), additionalData: frameAAD(this.sequence, final), tagLength: 128 },
              k,
              frame.slice(1),
            ),
          ),
        );
      } catch {
        throw new ChannelError("authentication");
      }
      this.sequence += 1;
      if (final) {
        this.finishedFlag = true;
        if (this.buffer.length > 0) throw new ChannelError("malformed");
        break;
      }
    }
    return out;
  }

  /** Call when the connection ends: a response that never sent its final frame was cut short. */
  finish(): void {
    if (!this.finishedFlag) throw new ChannelError("truncated");
  }
}

// ---------------------------------------------------------------------------------------
// Replay protection (gateway side, `GatewayChannel.ReplayGuard`). The tests' stand-in Mac uses
// it; the persisted record (review M2) is modelled by `snapshot`/`restore`.

export class ReplayGuard {
  private seen = new Map<string, number>();
  constructor(private readonly limit = 100_000) {}

  admit(opened: Opened, nowSeconds = Date.now() / 1000): void {
    if (Math.abs(nowSeconds - opened.envelope.time) > MAX_CLOCK_SKEW_S) throw new ChannelError("staleClock");
    const horizon = nowSeconds - 2 * MAX_CLOCK_SKEW_S;
    if (this.seen.size > this.limit / 2) for (const [k, t] of this.seen) if (t <= horizon) this.seen.delete(k);
    const key = toBase64(concat(opened.fingerprint, utf8(opened.envelope.nonce)));
    if (this.seen.has(key) || this.seen.size >= this.limit) throw new ChannelError("replayed");
    this.seen.set(key, nowSeconds);
  }

  /** What the gateway writes to disk after each admitted request. */
  snapshot(nowSeconds = Date.now() / 1000): Record<string, number> {
    const horizon = nowSeconds - 2 * MAX_CLOCK_SKEW_S;
    const rows: Record<string, number> = {};
    for (const [k, t] of this.seen) if (t > horizon) rows[k] = t;
    return rows;
  }

  static restore(rows: Record<string, number>, nowSeconds = Date.now() / 1000): ReplayGuard {
    const g = new ReplayGuard();
    const horizon = nowSeconds - 2 * MAX_CLOCK_SKEW_S;
    for (const [k, t] of Object.entries(rows)) if (t > horizon) g.seen.set(k, t);
    return g;
  }
}

// ---------------------------------------------------------------------------------------
// Credentials (`GatewayCredentials`): what a device holds for one paired Mac.

export interface Credentials {
  macID: string;
  deviceID: string;
  macPublicKey: Uint8Array;
  deviceKey: PrivateKey;
  /** Unix seconds. */
  expiresAt: number;
}

export const needsRotation = (c: Pick<Credentials, "expiresAt">, nowSeconds = Date.now() / 1000): boolean =>
  c.expiresAt - nowSeconds < ROTATE_WITHIN_S;

export const isExpired = (c: Pick<Credentials, "expiresAt">, nowSeconds = Date.now() / 1000): boolean => c.expiresAt - nowSeconds <= 0;

/**
 * `GatewayCredentials.encoded()`: "nrk1:" + base64 of sorted-key JSON, written the way
 * Foundation's JSONSerialization writes it (no spaces, "/" escaped as "\/").
 */
export function encodeCredentials(c: Credentials): string {
  const fields = {
    device_id: c.deviceID,
    device_private_key: toBase64(c.deviceKey.scalar),
    expires_at: Math.floor(c.expiresAt),
    mac_id: c.macID,
    mac_public_key: encodePublicKey(c.macPublicKey),
  };
  const json = JSON.stringify(fields).replace(/\//g, "\\/");
  return CREDENTIAL_PREFIX + toBase64(utf8(json));
}

/** null for anything that is not a channel-v1 credential, such as a pre-v1 bearer token. */
export async function decodeCredentials(encoded: string): Promise<Credentials | null> {
  if (!encoded.startsWith(CREDENTIAL_PREFIX)) return null;
  const raw = fromBase64(encoded.slice(CREDENTIAL_PREFIX.length));
  if (!raw) return null;
  try {
    const j = JSON.parse(dec.decode(raw)) as Record<string, unknown>;
    if (
      typeof j.mac_id !== "string" ||
      typeof j.device_id !== "string" ||
      typeof j.mac_public_key !== "string" ||
      typeof j.device_private_key !== "string" ||
      typeof j.expires_at !== "number"
    ) {
      return null;
    }
    const macPublicKey = await decodePublicKey(j.mac_public_key);
    const scalar = fromBase64(j.device_private_key);
    if (!scalar) return null;
    const deviceKey = await privateKeyFromScalar(scalar);
    return { macID: j.mac_id, deviceID: j.device_id, macPublicKey, deviceKey, expiresAt: j.expires_at };
  } catch {
    return null;
  }
}
