// The one boundary between the interface and the outside world.
//
// In the desktop app every call goes to a Rust command (src-tauri/src/commands.rs), which
// validates the endpoint, takes credentials from the operating system's credential store and
// streams replies back. Opened in an ordinary browser (`pnpm dev`), the interface runs on the
// demo backend below instead: deterministic, offline, and labelled as demo data everywhere it
// appears. Nothing in the demo backend touches the network.

import { SSEDecoder } from "../contracts/session";
import { ARC_SCHEMA } from "../contracts/arc";

export type DocumentName = "conversation" | "graphs" | "sessions" | "settings";

export type ChatTarget =
  | { kind: "ollama"; base: string }
  | { kind: "gateway"; base: string; gateway_id: string };

export interface ModelInfo {
  id: string;
  display_name?: string;
  owned_by?: string;
}

export interface StreamHandlers {
  onDelta(text: string): void;
  onDone(): void;
  onError(message: string): void;
}

export interface AppInfo {
  version: string;
  os: string;
  arch: string;
}

export interface Backend {
  readonly mode: "native" | "demo";
  appInfo(): Promise<AppInfo>;
  read(name: DocumentName): Promise<string | null>;
  write(name: DocumentName, json: string): Promise<void>;
  gatewayPair(base: string, deviceName: string): Promise<{ gateway_id: string; origin: string }>;
  gatewayForget(gatewayId: string): Promise<void>;
  gatewayHasToken(gatewayId: string): Promise<boolean>;
  gatewayModels(base: string, gatewayId: string): Promise<ModelInfo[]>;
  ollamaModels(base: string): Promise<ModelInfo[]>;
  /** Starts a streaming chat; resolves to a stream id usable with `chatCancel`. */
  chatStart(target: ChatTarget, body: object, handlers: StreamHandlers): Promise<string>;
  chatCancel(streamId: string): Promise<void>;
  arcSetToken(token: string): Promise<void>;
  arcForget(): Promise<void>;
  arcHasToken(): Promise<boolean>;
  arcGet(base: string, path: string): Promise<Record<string, unknown>>;
}

function errorMessage(e: unknown): string {
  if (typeof e === "string") return e;
  if (e instanceof Error) return e.message;
  return "Something went wrong.";
}

export function isNative(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

// ---------------------------------------------------------------------------------------

async function nativeBackend(): Promise<Backend> {
  const { invoke, Channel } = await import("@tauri-apps/api/core");
  const call = async <T>(cmd: string, args?: Record<string, unknown>): Promise<T> => {
    try {
      return await invoke<T>(cmd, args);
    } catch (e) {
      throw new Error(errorMessage(e));
    }
  };
  type NativeEvent = { type: "chunk"; text: string } | { type: "done" } | { type: "error"; message: string };
  return {
    mode: "native",
    appInfo: () => call("app_info"),
    read: (name) => call("store_read", { name }),
    write: (name, json) => call("store_write", { name, json }),
    gatewayPair: (base, deviceName) => call("gateway_pair", { base, deviceName }),
    gatewayForget: (gatewayId) => call("gateway_forget", { gatewayId }),
    gatewayHasToken: (gatewayId) => call("gateway_has_token", { gatewayId }),
    gatewayModels: (base, gatewayId) => call("gateway_models", { base, gatewayId }),
    ollamaModels: (base) => call("ollama_models", { base }),
    async chatStart(target, body, handlers) {
      const decoder = new SSEDecoder();
      const channel = new Channel<NativeEvent>();
      let finished = false;
      channel.onmessage = (event) => {
        if (finished) return;
        if (event.type === "chunk") {
          for (const d of decoder.push(event.text)) handlers.onDelta(d);
        } else if (event.type === "done") {
          for (const d of decoder.finish()) handlers.onDelta(d);
          finished = true;
          handlers.onDone();
        } else {
          finished = true;
          handlers.onError(event.message);
        }
      };
      return call<string>("chat_start", { target, body, onEvent: channel });
    },
    chatCancel: (streamId) => call("chat_cancel", { streamId }),
    arcSetToken: (token) => call("arc_set_token", { token }),
    arcForget: () => call("arc_forget"),
    arcHasToken: () => call("arc_has_token"),
    arcGet: (base, path) => call("arc_get", { base, path }),
  };
}

// ---------------------------------------------------------------------------------------
// Demo backend: the browser preview. Deterministic, offline, labelled.

export const DEMO_GATEWAY_ORIGIN = "http://demo-mac.local:18080";

const DEMO_MODELS: ModelInfo[] = [
  { id: "claude/claude-code", display_name: "Claude Code (demo)", owned_by: "claude" },
  { id: "ollama/llama3.2", display_name: "Llama 3.2 (demo)", owned_by: "ollama" },
];

function demoReply(body: object): string {
  const b = body as { messages?: Array<{ role: string; content: string }>; netrunner_mode?: string; netrunner_session?: string };
  const last = [...(b.messages ?? [])].reverse().find((m) => m.role === "user")?.content ?? "";
  const topic = last.trim().split(/\s+/).slice(0, 12).join(" ");
  if (b.netrunner_session) {
    const mode = b.netrunner_mode ?? "plan";
    return [
      `[demo session · ${mode} mode]`,
      "",
      `Read the request: "${topic}".`,
      mode === "plan"
        ? "Plan mode is read-only. Proposed steps:\n  1. Inspect the workspace and current tests.\n  2. Draft the change behind a review.\n  3. Hand to the evaluator with acceptance evidence."
        : mode === "evaluate"
          ? "Evaluation: ran the permitted verification commands. 0 failures in the demo workspace. Evidence recorded."
          : "Build: edited 2 files inside the registered workspace and ran the permitted tests. Nothing pushed or deployed.",
      "",
      "This is demo output. Pair a real NetRunner Gateway in Connections to run real sessions.",
    ].join("\n");
  }
  return [
    `You asked: "${topic}".`,
    "",
    "In the desktop app I answer through Ollama on this computer or through your paired Mac. In this browser preview my replies are canned, so nothing here is real status.",
  ].join("\n");
}

function demoArc(path: string): Record<string, unknown> {
  if (path === "/v1/capabilities") {
    return { schema: ARC_SCHEMA, ok: true, capabilities: [{ id: "system.status", effect: "observe" }] };
  }
  if (path === "/v1/jobs") return { schema: ARC_SCHEMA, ok: true, jobs: [] };
  return {
    schema: ARC_SCHEMA,
    ok: true,
    capability: path === "/v1/status" ? "system.status" : path.replace("/v1/observe/", ""),
    result: { schema: "arc.result/v1", ok: true, demo: true, summary: "Demo ARC host: 3 services healthy, 0 alerts." },
  };
}

export function demoBackend(storage: Pick<Storage, "getItem" | "setItem"> | null = typeof localStorage === "undefined" ? null : localStorage): Backend {
  const memory = new Map<string, string>();
  const get = (k: string) => (storage ? storage.getItem(k) : (memory.get(k) ?? null));
  const set = (k: string, v: string) => (storage ? storage.setItem(k, v) : void memory.set(k, v));
  const timers = new Map<string, ReturnType<typeof setInterval>>();
  let arcToken = false;
  const paired = new Set<string>();
  return {
    mode: "demo",
    appInfo: async () => ({ version: "0.1.0-demo", os: "browser", arch: "web" }),
    read: async (name) => get("netrunner.demo." + name),
    write: async (name, json) => {
      JSON.parse(json);
      set("netrunner.demo." + name, json);
    },
    gatewayPair: async () => {
      const id = crypto.randomUUID().toUpperCase();
      paired.add(id);
      return { gateway_id: id, origin: DEMO_GATEWAY_ORIGIN };
    },
    gatewayForget: async (id) => void paired.delete(id),
    gatewayHasToken: async (id) => paired.has(id) || id.startsWith("DEMO"),
    gatewayModels: async () => DEMO_MODELS,
    ollamaModels: async () => [{ id: "llama3.2", display_name: "llama3.2 (demo)" }],
    async chatStart(_target, body, handlers) {
      const id = crypto.randomUUID();
      const words = demoReply(body).split(/(?<=\s)/);
      let i = 0;
      const timer = setInterval(() => {
        if (i >= words.length) {
          clearInterval(timer);
          timers.delete(id);
          handlers.onDone();
          return;
        }
        handlers.onDelta(words.slice(i, i + 3).join(""));
        i += 3;
      }, 30);
      timers.set(id, timer);
      return id;
    },
    chatCancel: async (id) => {
      const t = timers.get(id);
      if (t) clearInterval(t);
      timers.delete(id);
    },
    arcSetToken: async () => void (arcToken = true),
    arcForget: async () => void (arcToken = false),
    arcHasToken: async () => arcToken,
    arcGet: async (_base, path) => demoArc(path),
  };
}

let cached: Promise<Backend> | undefined;
export function backend(): Promise<Backend> {
  cached ??= isNative() ? nativeBackend() : Promise.resolve(demoBackend());
  return cached;
}
