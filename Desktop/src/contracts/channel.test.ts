import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import {
  ChannelError,
  FrameOpener,
  FrameSealer,
  ReplayGuard,
  ROTATE_WITHIN_S,
  commitment,
  comparisonCode,
  concat,
  decodeCredentials,
  decodePublicKey,
  encodeCredentials,
  encodePublicKey,
  fromBase64,
  generatePrivateKey,
  hkdfExpand,
  hkdfExtract,
  hex,
  isExpired,
  makeEnvelope,
  needsRotation,
  open,
  privateKeyFromScalar,
  seal,
  toBase64,
  utf8,
} from "./channel";

const fill = (byte: number, n: number) => new Uint8Array(n).fill(byte);
const b64 = (s: string) => fromBase64(s)!;

// The fixed vectors of Docs/GATEWAY_CHANNEL.md, recorded by the Swift reference
// (Tests/NetRunnerStandalone/GatewayChannelTests.swift). Read from the Swift test source itself
// below, so a change on either side fails here.
const SWIFT_TEST = readFileSync(join(__dirname, "../../../Tests/NetRunnerStandalone/GatewayChannelTests.swift"), "utf-8");
const SPEC = readFileSync(join(__dirname, "../../../Docs/GATEWAY_CHANNEL.md"), "utf-8");
const swiftString = (label: string): string => {
  const at = SWIFT_TEST.indexOf(`"${label}"`);
  if (at < 0) throw new Error(`vector ${label} not in the Swift test`);
  const before = SWIFT_TEST.slice(0, at);
  const m = [...before.matchAll(/"([A-Za-z0-9+/=]{6,})"/g)].pop();
  return m![1]!;
};
const RECORDED_WIRE = SWIFT_TEST.match(/Data\(base64Encoded: "([A-Za-z0-9+/=]+)"\)!/)![1]!;

describe("nr-gateway/1 vectors (Swift reference)", () => {
  it("reads the vectors from the Swift test and the spec, and they agree", () => {
    expect(swiftString("vector: Mac public key")).toBe("BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=");
    expect(SPEC).toContain(RECORDED_WIRE);
    expect(SPEC).toContain("929299");
  });

  it("derives both public keys from the raw scalars", async () => {
    const mac = await privateKeyFromScalar(fill(0x11, 32));
    const device = await privateKeyFromScalar(fill(0x22, 32));
    expect(encodePublicKey(mac.publicRaw)).toBe(swiftString("vector: Mac public key"));
    expect(encodePublicKey(device.publicRaw)).toBe("BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=");
    expect(SPEC).toContain(encodePublicKey(device.publicRaw));
    expect(mac.scalar).toEqual(fill(0x11, 32));
  });

  it("computes the commitment and the 6-digit code", async () => {
    const mac = await privateKeyFromScalar(fill(0x11, 32));
    const device = await privateKeyFromScalar(fill(0x22, 32));
    const c = await commitment(device.publicRaw, fill(0x33, 16));
    expect(c).toBe("b12704ced1a024978bc90ba3c76119a7d914621e883a661f4d51a3a87ea70c5a");
    expect(SWIFT_TEST).toContain(c);
    const code = await comparisonCode("mac-vector", mac.publicRaw, device.publicRaw, fill(0x33, 16), fill(0x44, 16));
    expect(code).toBe("929299");
    expect(SWIFT_TEST).toContain(`"${code}"`);
  });

  it("opens the request the Swift code recorded, to the same envelope and response key", async () => {
    const mac = await privateKeyFromScalar(fill(0x11, 32));
    const device = await privateKeyFromScalar(fill(0x22, 32));
    const opened = await open(b64(RECORDED_WIRE), mac, device.publicRaw, "mac-vector", "device-vector");
    expect(opened.envelope).toEqual({ method: "GET", path: "/v1/hello", time: 1_800_000_000, nonce: "AAAAAAAAAAAAAAAAAAAAAA==" });
    expect(toBase64(opened.responseKey)).toBe("qnTnYhjOhusMyaBrB6y+JCnqLDtJO6Sa7UaSQU5Pfo4=");
    expect(SWIFT_TEST).toContain(toBase64(opened.responseKey));
  });

  it("refuses the recorded request under any other binding", async () => {
    const mac = await privateKeyFromScalar(fill(0x11, 32));
    const device = await privateKeyFromScalar(fill(0x22, 32));
    const wire = b64(RECORDED_WIRE);
    await expect(open(wire, mac, device.publicRaw, "mac-vector", "device-other")).rejects.toThrow(ChannelError);
    await expect(open(wire, mac, device.publicRaw, "mac-other", "device-vector")).rejects.toThrow(ChannelError);
    await expect(open(wire, device, mac.publicRaw, "mac-vector", "device-vector")).rejects.toThrow(ChannelError);
  });

  it("seals frames byte-identically to the Swift FrameSealer", async () => {
    const s = new FrameSealer(fill(0x55, 32));
    const f0 = await s.seal(utf8("head"));
    const f1 = await s.seal(new Uint8Array(0), true);
    expect(toBase64(f0)).toBe("AAAAFQABGNlXB4l1fzHkCtHkziQ1rwmhEQ==");
    expect(toBase64(f1)).toBe("AAAAEQEfOuicPlTXiB5j5faeDBQ8");
    expect(SWIFT_TEST).toContain(toBase64(f0));
    expect(SWIFT_TEST).toContain(toBase64(f1));
    const o = new FrameOpener(fill(0x55, 32));
    expect(await o.feed(concat(f0, f1))).toEqual([utf8("head"), new Uint8Array(0)]);
    o.finish();
  });
});

describe("HKDF-SHA256 (RFC 5869 test case 1)", () => {
  it("matches the RFC", async () => {
    const ikm = fill(0x0b, 22);
    const salt = Uint8Array.from({ length: 13 }, (_, i) => i);
    const info = Uint8Array.from({ length: 10 }, (_, i) => 0xf0 + i);
    const prk = await hkdfExtract(salt, ikm);
    expect(hex(prk)).toBe("077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5");
    expect(hex(await hkdfExpand(prk, info, 42))).toBe(
      "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
    );
  });
});

describe("sealing", () => {
  it("round-trips and binds the Mac key, the device key and both ids", async () => {
    const mac = await generatePrivateKey();
    const device = await generatePrivateKey();
    const other = await generatePrivateKey();
    const env = makeEnvelope("POST", "/v1/chat/completions", utf8('{"x":1}'));
    const sealed = await seal(env, mac.publicRaw, device, "M1", "D1");
    const opened = await open(sealed.wire, mac, device.publicRaw, "M1", "D1");
    expect(opened.envelope).toEqual(env);
    expect(opened.responseKey).toEqual(sealed.responseKey);
    await expect(open(sealed.wire, other, device.publicRaw, "M1", "D1")).rejects.toThrow("authentication");
    await expect(open(sealed.wire, mac, other.publicRaw, "M1", "D1")).rejects.toThrow("authentication");
    await expect(open(sealed.wire, mac, device.publicRaw, "M1", "D2")).rejects.toThrow("authentication");
    await expect(open(sealed.wire, mac, device.publicRaw, "M2", "D1")).rejects.toThrow("authentication");
    const tampered = sealed.wire.slice();
    tampered[tampered.length - 1]! ^= 1;
    await expect(open(tampered, mac, device.publicRaw, "M1", "D1")).rejects.toThrow("authentication");
  });

  it("puts method, path, body, time and nonce inside the seal, and nothing readable outside", async () => {
    const mac = await generatePrivateKey();
    const device = await generatePrivateKey();
    const secretPrompt = "build the launch codes";
    const env = makeEnvelope("POST", "/v1/chat/completions", utf8(JSON.stringify({ prompt: secretPrompt })), 1_800_000_000);
    const { wire } = await seal(env, mac.publicRaw, device, "M1", "D1");
    // Swift wire layout: 2-byte enc length (65) || enc || ciphertext (plaintext + 16-byte tag).
    expect([wire[0], wire[1]]).toEqual([0, 65]);
    expect(wire[2]).toBe(4);
    expect(wire.length).toBe(2 + 65 + utf8(JSON.stringify(env)).length + 16);
    const text = new TextDecoder("latin1").decode(wire);
    for (const s of [secretPrompt, "/v1/chat/completions", "POST", env.nonce, toBase64(utf8(JSON.stringify({ prompt: secretPrompt })))]) {
      expect(text).not.toContain(s);
    }
    expect(env.time).toBe(1_800_000_000);
    expect(fromBase64(env.nonce)!.length).toBe(16);
  });

  it("uses a fresh ephemeral key and nonce for every request", async () => {
    const mac = await generatePrivateKey();
    const device = await generatePrivateKey();
    const a = await seal(makeEnvelope("GET", "/v1/hello", null), mac.publicRaw, device, "M", "D");
    const b = await seal(makeEnvelope("GET", "/v1/hello", null), mac.publicRaw, device, "M", "D");
    expect(hex(a.wire.slice(2, 67))).not.toBe(hex(b.wire.slice(2, 67)));
    expect(hex(a.responseKey)).not.toBe(hex(b.responseKey));
  });

  it("omits body when there is none, as Swift's encoder does", () => {
    expect("body" in makeEnvelope("GET", "/v1/hello", null)).toBe(false);
    expect(makeEnvelope("POST", "/x", utf8("hi")).body).toBe("aGk=");
  });
});

describe("frames", () => {
  async function stream(key: Uint8Array) {
    const s = new FrameSealer(key);
    return concat(await s.seal(utf8("head")), await s.seal(utf8("chunk")), await s.seal(new Uint8Array(0), true));
  }

  it("reassemble byte by byte", async () => {
    const key = fill(7, 32);
    const all = await stream(key);
    const o = new FrameOpener(key);
    const frames: Uint8Array[] = [];
    for (const b of all) frames.push(...(await o.feed(new Uint8Array([b]))));
    expect(frames).toEqual([utf8("head"), utf8("chunk"), new Uint8Array(0)]);
    o.finish();
  });

  it("detect truncation, reordering, another key and data after the final frame", async () => {
    const key = fill(7, 32);
    const all = await stream(key);
    const cut = new FrameOpener(key);
    await cut.feed(all.slice(0, all.length - 10));
    expect(() => cut.finish()).toThrow("truncated");

    const s = new FrameSealer(key);
    const f0 = await s.seal(utf8("a"));
    const f1 = await s.seal(utf8("b"));
    await expect(new FrameOpener(key).feed(concat(f1, f0))).rejects.toThrow("authentication");
    await expect(new FrameOpener(fill(8, 32)).feed(all)).rejects.toThrow("authentication");
    await expect(new FrameOpener(key).feed(concat(all, f0))).rejects.toThrow("malformed");

    // Flipping the final flag breaks the AAD: a stream cannot be ended early by an attacker.
    const flipped = f0.slice();
    flipped[4] = 1;
    await expect(new FrameOpener(key).feed(flipped)).rejects.toThrow("authentication");
  });

  it("refuses oversized frame lengths before buffering", async () => {
    const bogus = concat(new Uint8Array([0x7f, 0xff, 0xff, 0xff]), new Uint8Array(20));
    await expect(new FrameOpener(fill(1, 32)).feed(bogus)).rejects.toThrow("malformed");
  });
});

describe("replay guard (gateway side)", () => {
  it("refuses a repeat, a stale clock, and a repeat after a restart from the saved record", async () => {
    const mac = await generatePrivateKey();
    const device = await generatePrivateKey();
    const now = 1_800_000_000;
    const sealed = await seal(makeEnvelope("GET", "/v1/models", null, now), mac.publicRaw, device, "M", "D");
    const opened = await open(sealed.wire, mac, device.publicRaw, "M", "D");
    const guard = new ReplayGuard();
    guard.admit(opened, now);
    expect(() => guard.admit(opened, now + 1)).toThrow("replayed");
    const restarted = ReplayGuard.restore(guard.snapshot(now + 5), now + 5);
    expect(() => restarted.admit(opened, now + 6)).toThrow("replayed");
    const old = await open((await seal(makeEnvelope("GET", "/v1/models", null, now - 600), mac.publicRaw, device, "M", "D")).wire, mac, device.publicRaw, "M", "D");
    expect(() => guard.admit(old, now)).toThrow("staleClock");
  });
});

describe("credentials (GatewayCredentials.encoded)", () => {
  it("encodes the vector credential as Foundation's sorted-key JSONSerialization would", async () => {
    const mac = await privateKeyFromScalar(fill(0x11, 32));
    const device = await privateKeyFromScalar(fill(0x22, 32));
    const c = { macID: "mac-vector", deviceID: "device-vector", macPublicKey: mac.publicRaw, deviceKey: device, expiresAt: 1_800_000_000 };
    const encoded = encodeCredentials(c);
    // Derived from GatewayCredentials.encoded() (sortedKeys, no whitespace), not a recorded run.
    const expectedJSON =
      '{"device_id":"device-vector","device_private_key":"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=","expires_at":1800000000,' +
      '"mac_id":"mac-vector","mac_public_key":"BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q="}';
    expect(encoded).toBe("nrk1:" + toBase64(utf8(expectedJSON)));
    const back = await decodeCredentials(encoded);
    expect(back?.deviceKey.scalar).toEqual(fill(0x22, 32));
    expect(back?.deviceKey.publicRaw).toEqual(device.publicRaw);
    expect(back?.macID).toBe("mac-vector");
  });

  it("escapes '/' like Foundation and still decodes", async () => {
    const mac = await generatePrivateKey();
    const device = await generatePrivateKey();
    const c = { macID: "a/b", deviceID: "d", macPublicKey: mac.publicRaw, deviceKey: device, expiresAt: 5 };
    const json = new TextDecoder().decode(fromBase64(encodeCredentials(c).slice(5))!);
    expect(json).toContain('"mac_id":"a\\/b"');
    expect((await decodeCredentials(encodeCredentials(c)))?.macID).toBe("a/b");
  });

  it("is not a pre-v1 bearer token, and garbage is refused", async () => {
    expect(await decodeCredentials("a-pre-v1-bearer-token")).toBeNull();
    expect(await decodeCredentials("nrk1:not base64!")).toBeNull();
    expect(await decodeCredentials("nrk1:" + toBase64(utf8('{"mac_id":"x"}')))).toBeNull();
    await expect(decodePublicKey(toBase64(concat(new Uint8Array([4]), fill(1, 64))))).rejects.toThrow("malformed");
  });

  it("rotation is due in the last 7 days; expiry is exact", () => {
    const now = 1_000_000;
    expect(needsRotation({ expiresAt: now + 30 * 86400 }, now)).toBe(false);
    expect(needsRotation({ expiresAt: now + ROTATE_WITHIN_S - 1 }, now)).toBe(true);
    expect(needsRotation({ expiresAt: now + 3 * 86400 }, now)).toBe(true);
    expect(isExpired({ expiresAt: now }, now)).toBe(true);
    expect(isExpired({ expiresAt: now + 1 }, now)).toBe(false);
  });
});
