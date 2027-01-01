import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { FrameSealer, ROTATION_GRACE_S, ReplayGuard, decodeCredentials, encodeCredentials, generatePrivateKey, isExpired, utf8, type Credentials } from "./channel";
import {
  GatewayClient,
  GatewayError,
  assertChannelRequest,
  beginPairing,
  check,
  codeConfirmed,
  credentialsOrRefuse,
  finishPairing,
  outerFailure,
  pairCheckOf,
  pairDevice,
  rotateAndSave,
  shouldRemovePairing,
  verify,
  type CredentialSlot,
  type PairingUI,
  type Transport,
} from "./gatewayClient";
import { FakeGateway, unsealedResponder } from "./testing/fakeGateway";

const DAY = 86400;

/** The owner approves on the Mac only when the Mac's prompt shows `expected` (default: always). */
function owner(g: FakeGateway, allow = true) {
  g.approve = async () => allow;
}

function ui(answer: "match" | "decline" | string, gateway?: FakeGateway): PairingUI & { shown: string[]; asked: number } {
  const u = {
    shown: [] as string[],
    asked: 0,
    showCode(code: string) {
      u.shown.push(code);
    },
    async confirmCode() {
      u.asked += 1;
      if (answer === "decline") return null;
      if (answer === "match") return gateway!.shownCodes.at(-1) ?? "";
      return answer;
    },
  };
  return u;
}

function memorySlot(initial: string | null = null): CredentialSlot & { value: string | null; saves: number; removes: number } {
  const s = {
    value: initial,
    saves: 0,
    removes: 0,
    async load() {
      return s.value;
    },
    async save(v: string) {
      s.saves += 1;
      s.value = v;
    },
    async remove() {
      s.removes += 1;
      s.value = null;
    },
  };
  return s;
}

async function pairWith(g: FakeGateway): Promise<Credentials> {
  owner(g);
  const slot = memorySlot();
  const out = await pairDevice(g, "Desk", ui("match", g), slot.save);
  if (!out.saved) throw new Error(out.reason);
  return (await decodeCredentials(slot.value!))!;
}

describe("pairing: commit, code, owner approval, sealed hello, local confirmation", () => {
  it("pairs with a real Mac when the owner approves there and confirms the code here", async () => {
    const g = await FakeGateway.create("mac-studio");
    owner(g);
    const slot = memorySlot();
    const u = ui("match", g);
    const out = await pairDevice(g, "Desk", u, slot.save);
    expect(out.saved).toBe(true);
    expect(slot.saves).toBe(1);
    // Both screens showed the same code (the Mac computed it independently).
    expect(u.shown).toEqual(g.shownCodes);
    const creds = (await decodeCredentials(slot.value!))!;
    expect(creds.macID).toBe("mac-studio");
    expect(g.devices.map((d) => d.id)).toEqual([creds.deviceID]);
    expect(await check(g, creds)).toBe("verified");
  });

  it("H1: a rogue responder that approves itself is not saved unless the owner confirms its code", async () => {
    // The rogue copies the real Mac's id (Bonjour TXT is public) and approves its own prompt.
    const rogue = await FakeGateway.create("mac-studio");
    owner(rogue);
    const slot = memorySlot();
    // The owner's real Mac showed no prompt, so they decline.
    const declined = ui("decline");
    const out = await pairDevice(rogue, "Desk", declined, slot.save, { expectedMacID: "mac-studio" });
    expect(out.saved).toBe(false);
    expect(declined.asked).toBe(1);
    expect(slot.saves).toBe(0);
    expect(slot.value).toBeNull();
    // The decline also asked the responder (sealed, best effort) to forget the device.
    expect(rogue.devices).toEqual([]);

    // The owner types the code their real Mac showed in a parallel prompt: it cannot match.
    const real = await FakeGateway.create("mac-studio");
    const realStart = await beginPairing(real, "Desk");
    const out2 = await pairDevice(rogue, "Desk", ui(realStart.code), slot.save);
    expect(out2.saved).toBe(false);
    expect(slot.saves).toBe(0);
  });

  it("H1: the sealed hello passes for the rogue, which is why it is not enough", async () => {
    const rogue = await FakeGateway.create("mac-studio");
    owner(rogue);
    const start = await beginPairing(rogue, "Desk");
    const creds = await finishPairing(rogue, start);
    expect(await check(rogue, creds)).toBe("verified");
  });

  it("asks for the code only after the Mac approved, and never when the owner denied there", async () => {
    const g = await FakeGateway.create();
    owner(g, false);
    const slot = memorySlot();
    const u = ui("match", g);
    const out = await pairDevice(g, "Desk", u, slot.save);
    expect(out).toEqual({ saved: false, reason: expect.stringContaining("declined") });
    expect(u.shown.length).toBe(1);
    expect(u.asked).toBe(0);
    expect(slot.saves).toBe(0);
  });

  it("refuses a different Mac than the one selected", async () => {
    const g = await FakeGateway.create("mac-other");
    owner(g);
    const u = ui("match", g);
    const out = await pairDevice(g, "Desk", u, memorySlot().save, { expectedMacID: "mac-studio" });
    expect(out.saved).toBe(false);
    expect(u.shown).toEqual([]);
  });

  it("the Mac refuses a reveal that breaks the commitment, before asking its owner", async () => {
    const g = await FakeGateway.create();
    let asked = 0;
    g.approve = async () => ((asked += 1), true);
    const start = await beginPairing(g, "Desk");
    const swapped = { ...start, deviceKey: await generatePrivateKey() };
    await expect(finishPairing(g, swapped)).rejects.toMatchObject({ kind: "pairing", status: 403 });
    expect(asked).toBe(0);
  });

  it("typed code rule: six digits, exact, spaces ignored", () => {
    expect(codeConfirmed("929299", "929299")).toBe(true);
    expect(codeConfirmed("929299", "929 299")).toBe(true);
    expect(codeConfirmed("929299", "929298")).toBe(false);
    expect(codeConfirmed("929299", "")).toBe(false);
    expect(codeConfirmed("929299", "9292990")).toBe(false);
  });
});

describe("H2: only a sealed refusal or an expired key removes a pairing", () => {
  for (const status of [401, 403, 426]) {
    it(`an unsealed ${status} at the Mac's address keeps the pairing`, async () => {
      const g = await FakeGateway.create();
      const creds = await pairWith(g);
      const stranger = unsealedResponder(status);
      expect(await check(stranger, creds)).toBe("refusedUnverified");
      const slot = memorySlot(encodeCredentials(creds));
      expect(await verify(stranger, slot)).toBe("refusedUnverified");
      expect(slot.removes).toBe(0);
      expect(slot.value).not.toBeNull();
      expect(stranger.calls).toBe(2);
    });
  }

  it("unsealed 5xx and network failures keep it too", async () => {
    const creds = await pairWith(await FakeGateway.create());
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(unsealedResponder(500), slot)).toBe("unreachable");
    const down: Transport = { post: async () => Promise.reject(new Error("ECONNREFUSED")) };
    expect(await verify(down, slot)).toBe("unreachable");
    expect(slot.removes).toBe(0);
  });

  it("a sealed inner 401 from the paired Mac removes it", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    g.sealedOverride = { status: 401, json: { error: "Unknown device" } };
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(g, slot)).toBe("rejected");
    expect(slot.removes).toBe(1);
  });

  it("a sealed 403/426/404 is the Mac's word but not a 401: kept", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    for (const status of [403, 426, 404]) {
      g.sealedOverride = { status, json: { error: "x" } };
      const slot = memorySlot(encodeCredentials(creds));
      expect(await verify(g, slot)).toBe("unreachable");
      expect(slot.removes).toBe(0);
    }
  });

  it("an expired credential is removed without contacting anything", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const later = () => creds.expiresAt + 1;
    const counted = unsealedResponder(200);
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(counted, slot, later)).toBe("rejected");
    expect(counted.calls).toBe(0);
    expect(slot.removes).toBe(1);
  });

  it("a forged sealed answer (wrong key) is untrusted, not a refusal", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const impostor = await FakeGateway.create(g.macID);
    impostor.devices = g.devices.map((d) => ({ ...d }));
    // The impostor cannot open the request at all, so it can only answer unsealed.
    expect(await check(impostor, creds)).toBe("refusedUnverified");
    // And a response sealed under another key never opens.
    const forged: Transport = {
      async post() {
        const s = new FrameSealer(new Uint8Array(32).fill(9));
        const head = await s.seal(utf8(JSON.stringify({ status: 401, contentType: "application/json" })));
        const end = await s.seal(new Uint8Array(0), true);
        return { status: 200, body: (async function* () { yield new Uint8Array([...head, ...end]); })() };
      },
    };
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(forged, slot)).toBe("unreachable");
    expect(slot.removes).toBe(0);
  });

  it("decision table", () => {
    expect(pairCheckOf(null)).toBe("verified");
    expect(pairCheckOf(new GatewayError("rejected", "", 401))).toBe("rejected");
    expect(pairCheckOf(new GatewayError("rejected", "", 403))).toBe("unreachable");
    expect(pairCheckOf(outerFailure(401, utf8("{}")))).toBe("refusedUnverified");
    expect(pairCheckOf(outerFailure(426, utf8("{}")))).toBe("refusedUnverified");
    expect(pairCheckOf(new GatewayError("untrusted", ""))).toBe("unreachable");
    expect(shouldRemovePairing("rejected")).toBe(true);
    for (const r of ["verified", "refusedUnverified", "unreachable"] as const) expect(shouldRemovePairing(r)).toBe(false);
  });

  it("a revoked device gets an unsealed 401 from the real Mac and keeps its pairing (known gateway gap)", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    g.devices = [];
    expect(await check(g, creds)).toBe("refusedUnverified");
  });
});

describe("replay protection", () => {
  it("the Mac refuses a captured request sent again, even after a restart", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const client = new GatewayClient(g, creds);
    await client.send("GET", "/v1/models");
    const captured = g.log.at(-1)!;
    const replayed = await g.post(captured.path, captured.headers, captured.body);
    expect(replayed.status).toBe(401);
    g.replay = ReplayGuard.restore(g.replay.snapshot());
    expect((await g.post(captured.path, captured.headers, captured.body)).status).toBe(401);
  });

  it("every request carries a fresh nonce and ephemeral key", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const client = new GatewayClient(g, creds);
    for (let i = 0; i < 5; i++) await client.send("GET", "/v1/hello");
    const sealed = g.log.filter((r) => r.path === "/v1/sealed").map((r) => Buffer.from(r.body.slice(2, 67)).toString("hex"));
    expect(new Set(sealed).size).toBe(sealed.length);
  });

  it("a clock more than two minutes off gets a sealed 400 and keeps the pairing", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const skewed = new GatewayClient(g, creds, () => Date.now() / 1000 - 600);
    const r = await skewed.send("GET", "/v1/hello");
    expect(r.status).toBe(400);
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(g, slot, () => Date.now() / 1000 - 600)).toBe("unreachable");
    expect(slot.removes).toBe(0);
  });

  it("a response recorded for one request does not open for another", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    let recorded: Uint8Array | undefined;
    const recorder: Transport = {
      async post(path, headers, body) {
        const reply = await g.post(path, headers, body);
        const parts: number[] = [];
        for await (const c of reply.body) parts.push(...c);
        recorded ??= new Uint8Array(parts);
        return { status: reply.status, body: (async function* () { yield recorded!; })() };
      },
    };
    const client = new GatewayClient(recorder, creds);
    await client.send("GET", "/v1/hello");
    await expect(client.send("GET", "/v1/hello")).rejects.toMatchObject({ kind: "untrusted" });
  });
});

describe("rotation (review M1)", () => {
  async function late(g: FakeGateway, days = 3) {
    const creds = await pairWith(g);
    const now = Date.now() / 1000;
    g.devices[0]!.expiresAt = now + days * DAY;
    return { ...creds, expiresAt: now + days * DAY };
  }

  it("is refused locally before it is due, without a request", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const before = g.log.length;
    await expect(new GatewayClient(g, creds).rotate()).rejects.toMatchObject({ kind: "pairing" });
    expect(g.log.length).toBe(before);
  });

  it("is refused for an expired key", async () => {
    const g = await FakeGateway.create();
    const creds = await late(g);
    await expect(new GatewayClient(g, creds, () => creds.expiresAt + 5).rotate()).rejects.toMatchObject({ kind: "rejected" });
  });

  it("in the last week: new key, new 30-day expiry, saved at once; the old key works only in the grace", async () => {
    const g = await FakeGateway.create();
    const creds = await late(g);
    const slot = memorySlot(encodeCredentials(creds));
    expect(await verify(g, slot)).toBe("verified");
    expect(slot.saves).toBe(1);
    const rotated = (await decodeCredentials(slot.value!))!;
    expect(rotated.deviceKey.publicRaw).not.toEqual(creds.deviceKey.publicRaw);
    expect(rotated.expiresAt - Date.now() / 1000).toBeGreaterThan(29 * DAY);
    expect(await check(g, rotated)).toBe("verified");
    // Old key: still accepted in the grace window, refused (unsealed 401) after it.
    expect(await check(g, { ...creds, expiresAt: rotated.expiresAt })).toBe("verified");
    g.now = () => Date.now() / 1000 + ROTATION_GRACE_S + 60;
    expect(await check(g, { ...creds, expiresAt: rotated.expiresAt }, g.now)).toBe("refusedUnverified");
  });

  it("a lost rotation reply: the old key may rotate again only while the new key is unused", async () => {
    const g = await FakeGateway.create();
    const creds = await late(g);
    await new GatewayClient(g, creds).rotate(); // reply "lost": not saved
    const slot = memorySlot(encodeCredentials(creds));
    expect(await rotateAndSave(g, slot, creds, () => Date.now() / 1000)).toBe(true);
    const second = (await decodeCredentials(slot.value!))!;
    expect(await check(g, second)).toBe("verified"); // the new key is now in use
    const third = memorySlot(encodeCredentials(creds));
    expect(await rotateAndSave(g, third, creds, () => Date.now() / 1000)).toBe(false); // 409, kept
    expect(third.value).toBe(encodeCredentials(creds));
  });

  it("the gateway refuses an early rotation (409) and the client keeps its key", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const forced = { ...creds, expiresAt: Date.now() / 1000 + 2 * DAY }; // client thinks it is due
    const slot = memorySlot(encodeCredentials(forced));
    expect(await rotateAndSave(g, slot, forced, () => Date.now() / 1000)).toBe(false);
    expect(slot.saves).toBe(0);
    expect(isExpired(creds)).toBe(false);
  });
});

describe("legacy bearer path fails closed", () => {
  it("never builds a pre-v1 request", () => {
    for (const path of ["/pair", "/v1/models", "/v1/chat/completions", "/v1/model/prepare", "/health"]) {
      expect(() => assertChannelRequest(path, { "Content-Type": "application/json" })).toThrow(GatewayError);
    }
    expect(() => assertChannelRequest("/pair/start", { Authorization: "Bearer abc" })).toThrow(/bearer/);
    expect(() => assertChannelRequest("/v1/sealed", { authorization: "Bearer abc", "Content-Type": "application/vnd.netrunner.sealed", "X-NetRunner-Device": "d" })).toThrow();
    expect(() => assertChannelRequest("/v1/sealed", { "Content-Type": "application/json", "X-NetRunner-Device": "d" })).toThrow();
    expect(() => assertChannelRequest("/v1/sealed", { "Content-Type": "application/vnd.netrunner.sealed" })).toThrow();
    expect(() => assertChannelRequest("/v1/sealed", { "Content-Type": "application/vnd.netrunner.sealed", "X-NetRunner-Device": "d" })).not.toThrow();
  });

  it("a saved pre-v1 token is refused and never sent", async () => {
    const t = unsealedResponder(200);
    await expect(credentialsOrRefuse("0123456789abcdef0123456789abcdef")).rejects.toMatchObject({ kind: "legacy" });
    await expect(credentialsOrRefuse(null)).rejects.toMatchObject({ kind: "legacy" });
    await expect(verify(t, memorySlot("0123456789abcdef0123456789abcdef"))).rejects.toMatchObject({ kind: "legacy" });
    expect(t.calls).toBe(0);
  });

  it("prompts and agent requests travel only sealed, with only the device id in clear", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    const client = new GatewayClient(g, creds);
    const prompt = "refactor the payments module";
    const body = utf8(JSON.stringify({ model: "claude/claude-code", stream: true, netrunner_mode: "build", messages: [{ role: "user", content: prompt }] }));
    const lines: string[] = [];
    for await (const f of client.stream("POST", "/v1/chat/completions", body)) lines.push(new TextDecoder().decode(f));
    expect(lines.join("")).toContain("data: [DONE]");
    for (const r of g.log) {
      expect(["/pair/start", "/pair/finish", "/v1/sealed"]).toContain(r.path);
      expect(r.headers.authorization).toBeUndefined();
      expect(Buffer.from(r.body).toString("latin1")).not.toContain(prompt);
      if (r.path === "/v1/sealed") expect(Object.keys(r.headers).sort()).toEqual(["content-type", "x-netrunner-device"]);
    }
  });

  it("a stream's sealed non-200 status ends with rejected", async () => {
    const g = await FakeGateway.create();
    const creds = await pairWith(g);
    g.sealedOverride = { status: 404, json: { error: "Model x not found" } };
    const client = new GatewayClient(g, creds);
    const run = async () => {
      for await (const _ of client.stream("POST", "/v1/chat/completions", utf8("{}"))) void _;
    };
    await expect(run()).rejects.toMatchObject({ kind: "rejected", status: 404, detail: "Model x not found" });
  });

  it("the Rust core has no bearer path to the gateway (source check)", () => {
    const dir = join(__dirname, "../../src-tauri/src");
    const commands = readFileSync(join(dir, "commands.rs"), "utf-8");
    const gateway = readFileSync(join(dir, "gateway.rs"), "utf-8");
    // The only bearer header left is ARC's read-only token.
    const bearer = [...commands.matchAll(/bearer_auth\(/g)].length;
    expect(bearer).toBe(1);
    expect(commands.slice(commands.indexOf("pub async fn arc_get"))).toContain("bearer_auth(");
    expect(gateway).not.toMatch(/bearer_auth\(|header\(\s*"Authorization"|AUTHORIZATION/);
    expect(commands).not.toMatch(/header\(\s*"Authorization"|AUTHORIZATION/);
    // Every URL the commands build is Ollama's or ARC's; gateway URLs exist only in gateway.rs.
    const fnOf = (at: number) => [...commands.slice(0, at).matchAll(/fn ([a-z_]+)\(/g)].pop()?.[1];
    for (const m of commands.matchAll(/format!\("\{origin\}([^"]*)"/g)) {
      const fn = fnOf(m.index!);
      expect(["ollama_models", "chat_start", "arc_get"]).toContain(fn);
      if (fn === "chat_start") {
        expect(m.index! > commands.indexOf("ChatTarget::Ollama { base }", commands.indexOf("pub async fn chat_start"))).toBe(true);
        expect(m.index! < commands.indexOf("ChatTarget::Gateway { base, gateway_id }", commands.indexOf("pub async fn chat_start"))).toBe(true);
      }
    }
    expect(gateway).toMatch(/format!\("\{origin\}\{path\}"\)/);
    expect(commands).not.toMatch(/gateway_token\(/);
    // Every gateway request goes through the one guarded path list.
    expect(gateway).toContain('const CHANNEL_PATHS: [&str; 3] = ["/pair/start", "/pair/finish", "/v1/sealed"];');
  });
});
