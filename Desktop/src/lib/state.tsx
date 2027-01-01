// Application state: one shared conversation, planning graphs, agent sessions and settings.
// Each is a separate local document. Graphs and sessions are validated when they load; a
// corrupted document is set aside (not repaired, not overwritten) and the owner is told.

import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { backend, type Backend, type DocumentName } from "./backend";
import { decodeGraph, encodeGraph, initialGraph, type GoalGraph } from "../contracts/graph";
import type { AgentSession } from "../contracts/session";

export interface Gateway {
  id: string;
  name: string;
  origin: string;
  pairedAt: string;
  /** The Mac's own id from nr-gateway/1 pairing. Absent on pairings saved by pre-v1 builds. */
  macId?: string;
}

export interface Settings {
  deviceName: string;
  ollamaBase: string;
  stella: { source: "ollama" | "gateway"; gatewayId?: string; model?: string };
  gateways: Gateway[];
  arc: { enabled: boolean; endpoint: string };
}

export type Widget =
  | { kind: "plan"; graphId: string; title: string }
  | { kind: "arc"; capability: string; payload: unknown; at: string }
  | { kind: "notice"; tone: "info" | "warning"; text: string };

export interface ChatTurn {
  id: string;
  role: "owner" | "stella" | "system";
  text: string;
  at: string;
  widget?: Widget;
  /** Which model answered, for the record. */
  source?: string;
  failed?: boolean;
}

export interface Conversation {
  turns: ChatTurn[];
}

export const DEFAULT_SETTINGS: Settings = {
  deviceName: "NetRunner Desktop",
  ollamaBase: "http://127.0.0.1:11434",
  stella: { source: "ollama" },
  gateways: [],
  arc: { enabled: false, endpoint: "" },
};

const MAX_CHAT_TURNS = 500;

interface Loaded {
  settings: Settings;
  conversation: Conversation;
  graphs: GoalGraph[];
  sessions: AgentSession[];
  problems: string[];
  failed: DocumentName[];
}

function parse<T>(raw: string | null, fallback: T, check: (v: unknown) => T, doc: DocumentName, label: string, out: Loaded): T {
  if (raw === null) return fallback;
  try {
    return check(JSON.parse(raw));
  } catch {
    out.failed.push(doc);
    out.problems.push(`Your saved ${label} could not be read, so NetRunner started without them. The file was left untouched and will not be overwritten this run.`);
    return fallback;
  }
}

function checkSettings(v: unknown): Settings {
  if (typeof v !== "object" || v === null) throw new Error();
  const s = v as Partial<Settings>;
  return {
    ...DEFAULT_SETTINGS,
    ...s,
    stella: { ...DEFAULT_SETTINGS.stella, ...(s.stella ?? {}) },
    arc: { ...DEFAULT_SETTINGS.arc, ...(s.arc ?? {}) },
    gateways: Array.isArray(s.gateways) ? s.gateways.filter((g) => typeof g?.id === "string" && typeof g?.origin === "string") : [],
  };
}

function checkConversation(v: unknown): Conversation {
  const turns = (v as Conversation)?.turns;
  if (!Array.isArray(turns)) throw new Error();
  return { turns: turns.filter((t) => typeof t?.id === "string" && typeof t?.text === "string").slice(-MAX_CHAT_TURNS) };
}

function checkGraphs(v: unknown): GoalGraph[] {
  if (!Array.isArray(v)) throw new Error();
  return v.map(decodeGraph);
}

function checkSessions(v: unknown): AgentSession[] {
  if (!Array.isArray(v)) throw new Error();
  return v.filter((s) => typeof s?.id === "string" && Array.isArray(s?.turns)) as AgentSession[];
}

async function load(b: Backend): Promise<Loaded> {
  const out: Loaded = { settings: DEFAULT_SETTINGS, conversation: { turns: [] }, graphs: [], sessions: [], problems: [], failed: [] };
  const [s, c, g, ss] = await Promise.all([b.read("settings"), b.read("conversation"), b.read("graphs"), b.read("sessions")]);
  out.settings = parse(s, DEFAULT_SETTINGS, checkSettings, "settings", "settings", out);
  out.conversation = parse(c, { turns: [] }, checkConversation, "conversation", "conversation", out);
  out.graphs = parse(g, [] as GoalGraph[], checkGraphs, "graphs", "plans", out);
  out.sessions = parse(ss, [] as AgentSession[], checkSessions, "sessions", "sessions", out);
  return out;
}

export interface AppState {
  ready: boolean;
  backend: Backend | null;
  settings: Settings;
  conversation: Conversation;
  graphs: GoalGraph[];
  sessions: AgentSession[];
  problems: string[];
  setSettings(update: (s: Settings) => Settings): void;
  setConversation(update: (c: Conversation) => Conversation): void;
  setGraphs(update: (g: GoalGraph[]) => GoalGraph[]): void;
  setSessions(update: (s: AgentSession[]) => AgentSession[]): void;
  dismissProblem(i: number): void;
}

const Ctx = createContext<AppState | null>(null);

export function useApp(): AppState {
  const v = useContext(Ctx);
  if (!v) throw new Error("useApp outside AppProvider");
  return v;
}

export function AppProvider({ children }: { children: ReactNode }) {
  const [b, setB] = useState<Backend | null>(null);
  const [ready, setReady] = useState(false);
  const [settings, setSettingsState] = useState<Settings>(DEFAULT_SETTINGS);
  const [conversation, setConversationState] = useState<Conversation>({ turns: [] });
  const [graphs, setGraphsState] = useState<GoalGraph[]>([]);
  const [sessions, setSessionsState] = useState<AgentSession[]>([]);
  const [problems, setProblems] = useState<string[]>([]);
  // Documents that failed to load are never written back, so the original file survives.
  const locked = useRef(new Set<DocumentName>());

  useEffect(() => {
    let alive = true;
    void (async () => {
      const be = await backend();
      const loaded = await load(be);
      if (!alive) return;
      // A corrupted document must not be overwritten by the empty fallback on the next save.
      for (const doc of loaded.failed) locked.current.add(doc);
      setB(be);
      setSettingsState(loaded.settings);
      setConversationState(loaded.conversation);
      setGraphsState(loaded.graphs.length > 0 || locked.current.has("graphs") ? loaded.graphs : [initialGraph("First plan")]);
      setSessionsState(loaded.sessions);
      setProblems(loaded.problems);
      setReady(true);
    })();
    return () => {
      alive = false;
    };
  }, []);

  const timers = useRef(new Map<DocumentName, ReturnType<typeof setTimeout>>());
  const persist = useCallback(
    (name: DocumentName, json: () => string) => {
      if (!b || locked.current.has(name)) return;
      const t = timers.current.get(name);
      if (t) clearTimeout(t);
      timers.current.set(
        name,
        setTimeout(() => {
          b.write(name, json()).catch((e: unknown) =>
            setProblems((p) => [...p, `Could not save ${name}: ${e instanceof Error ? e.message : String(e)}`]),
          );
        }, 300),
      );
    },
    [b],
  );

  useEffect(() => {
    if (ready) persist("settings", () => JSON.stringify(settings));
  }, [ready, settings, persist]);
  useEffect(() => {
    if (ready) persist("conversation", () => JSON.stringify({ turns: conversation.turns.slice(-MAX_CHAT_TURNS) }));
  }, [ready, conversation, persist]);
  useEffect(() => {
    if (ready) persist("graphs", () => "[" + graphs.map(encodeGraph).join(",") + "]");
  }, [ready, graphs, persist]);
  useEffect(() => {
    if (ready) persist("sessions", () => JSON.stringify(sessions));
  }, [ready, sessions, persist]);

  const value = useMemo<AppState>(
    () => ({
      ready,
      backend: b,
      settings,
      conversation,
      graphs,
      sessions,
      problems,
      setSettings: (u) => setSettingsState(u),
      setConversation: (u) => setConversationState(u),
      setGraphs: (u) => setGraphsState(u),
      setSessions: (u) => setSessionsState(u),
      dismissProblem: (i) => setProblems((p) => p.filter((_, k) => k !== i)),
    }),
    [ready, b, settings, conversation, graphs, sessions, problems],
  );
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export function nowIso(): string {
  return new Date().toISOString();
}

export function newTurnId(): string {
  return crypto.randomUUID();
}
