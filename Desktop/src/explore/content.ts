/**
 * Explore Mode content: everything the guided demonstration says, as plain data.
 *
 * Explore Mode is a self-contained, simulated product demonstration. Nothing in src/explore
 * may import the backend, the app state or Tauri (explore.test.ts enforces this), so entering
 * it cannot reach a network, a paired Mac, ARC, the credential store or saved data.
 *
 * Text is layered for progressive disclosure: `simple` is always shown, `detailed` and
 * `technical` are added as the reader asks for more.
 */

export type Depth = "simple" | "detailed" | "technical";
export const DEPTHS: ReadonlyArray<{ id: Depth; label: string; hint: string }> = [
  { id: "simple", label: "Simple", hint: "No background needed" },
  { id: "detailed", label: "Detailed", hint: "How it works" },
  { id: "technical", label: "Technical", hint: "Protocols, files and rules" },
];

export interface Layered {
  simple: string;
  detailed?: string;
  technical?: string;
}

export function layers(text: Layered, depth: Depth): string[] {
  const out = [text.simple];
  if (depth !== "simple" && text.detailed) out.push(text.detailed);
  if (depth === "technical" && text.technical) out.push(text.technical);
  return out;
}

/* ---- Evidence: what is simulated here versus verified in the real product ---------------- */

/**
 * The same evidence vocabulary as the README status table and the acceptance ledger. Explore
 * Mode never claims more than those records do.
 */
export type Evidence = "simulated" | "source" | "unit" | "ci" | "device" | "live" | "planned";
export const EVIDENCE: Record<Evidence, { label: string; meaning: string }> = {
  simulated: { label: "Simulated here", meaning: "Shown with made-up data inside Explore Mode. Nothing real happens." },
  source: { label: "In the code", meaning: "Written and reviewed, but not yet seen working against a real service." },
  unit: { label: "Unit tested", meaning: "Automated tests check this behaviour in the source code." },
  ci: { label: "Built in CI", meaning: "Continuous integration builds and tests it on every change." },
  device: { label: "On a device", meaning: "Observed on a physical iPhone." },
  live: { label: "Live", meaning: "Observed against a real external service." },
  planned: { label: "Planned", meaning: "On the roadmap. Not built yet." },
};

export interface Capability {
  id: string;
  name: string;
  evidence: Evidence[];
  note: string;
}

/** Mirrors the README "Status" table. Update both together. */
export const CAPABILITIES: Capability[] = [
  { id: "local-model", name: "On-device model on the phone", evidence: ["device"], note: "Model files present on the phone; an observed airplane-mode answer is still open." },
  { id: "authority", name: "Rules, approvals and the local Authority", evidence: ["unit"], note: "Correction → approval → enforcement, with exact approval binding." },
  { id: "plans", name: "Executable plan loop", evidence: ["unit", "live"], note: "44 automated checks, and live runs on the Mac." },
  { id: "mac-sessions", name: "Claude Code sessions on a paired Mac", evidence: ["live"], note: "Live on the Mac; phone pairing after a token migration is still open." },
  { id: "arc", name: "ARC observations", evidence: ["unit"], note: "Read-only client in source and tests; a live ARC endpoint is still held for owner authorization." },
  { id: "desktop", name: "NetRunner Desktop on Windows, macOS and Linux", evidence: ["unit", "ci"], note: "Unsigned installers built in CI. Signing and owner acceptance on hardware are still open." },
  { id: "companions", name: "Watch, glasses and other companions", evidence: ["planned"], note: "Roadmap milestone M9." },
];

/* ---- Shared vocabulary -------------------------------------------------------------------- */

export interface Term {
  id: string;
  term: string;
  /** In ARC's Explore Mode too, with the same meaning (Docs/explore/VOCABULARY.md). */
  shared: boolean;
  text: Layered;
}

export const VOCABULARY: Term[] = [
  {
    id: "graph",
    term: "Graph",
    shared: true,
    text: {
      simple: "A plan drawn as cards connected by arrows: where you start, the steps, and what “done” means.",
      detailed: "Arrows can loop back, so a step can be retried after a failed check. Loops are bounded; nothing repeats forever.",
      technical: "NetRunner's planning graph is JSON with exactly one start and one end card, at most 32 cards and 128 links, validated identically by the phone (Swift) and the desktop (TypeScript).",
    },
  },
  {
    id: "end-condition",
    term: "End condition",
    shared: true,
    text: {
      simple: "The sentence that says when the work is finished. It is protected, so it cannot quietly change.",
      detailed: "Changing it always needs your explicit confirmation, because moving the goalposts is how automation goes wrong.",
    },
  },
  {
    id: "evaluation",
    term: "Independent evaluation",
    shared: true,
    text: {
      simple: "A separate check that the work really meets the goal, made by someone other than whoever did the work.",
      detailed: "If the check fails, the plan goes back to the last step with the reason, instead of declaring success.",
    },
  },
  {
    id: "approval",
    term: "Approval",
    shared: true,
    text: {
      simple: "Your yes to one specific action. Change anything about the action and the yes no longer counts.",
      technical: "Approvals are bound to the exact payload, recipient, account and policy version. On the desktop, the exact request body is shown before you approve a build turn.",
    },
  },
  {
    id: "receipt",
    term: "Receipt",
    shared: true,
    text: {
      simple: "Proof of what actually happened: done, failed, or unknown.",
      detailed: "“Unknown” is honest: if NetRunner cannot tell whether something was sent, it says so and will not blindly try again.",
    },
  },
  {
    id: "evidence",
    term: "Evidence level",
    shared: true,
    text: {
      simple: "How sure we are that a feature works: from “the code exists” up to “seen working for real”.",
      technical: "SOURCE · UNIT · SIMULATOR · FIXTURE · DEVICE · LIVE. A simulation or fixture is never counted as live.",
    },
  },
  {
    id: "simulated",
    term: "Simulated",
    shared: true,
    text: {
      simple: "Acted out with made-up data so you can see how something works. Nothing real happens.",
    },
  },
  {
    id: "authority",
    term: "Authority",
    shared: true,
    text: {
      simple: "The part that decides whether an action is allowed. It follows your rules, not the AI's opinion.",
      detailed: "In NetRunner the Authority lives on your phone. ARC has its own governance on the server and re-checks every request itself.",
    },
  },
  {
    id: "stella",
    term: "Stella",
    shared: false,
    text: {
      simple: "NetRunner's assistant. You talk to her; she remembers your projects, plans with you and reports what happened.",
      detailed: "Stella interprets what you mean. She never decides on her own whether something consequential is allowed.",
    },
  },
  {
    id: "local-model",
    term: "Local model",
    shared: false,
    text: {
      simple: "An AI model that runs on your own device, so your words do not leave it.",
      technical: "The phone runs Gemma 4 E2B through LiteRT. The desktop can use Ollama on the same computer.",
    },
  },
  {
    id: "gateway",
    term: "NetRunner Gateway",
    shared: false,
    text: {
      simple: "A small app on your Mac that lets your phone and desktop use the Mac's models and coding sessions, after you pair them.",
      technical: "nr-gateway/1 on the local network or a tailnet: pairing compares a 6-digit code on both screens, then every request is HPKE-sealed (P-256, AES-256-GCM) to the Mac. The device key stays in the system credential store; there is no bearer token.",
    },
  },
  {
    id: "session",
    term: "Session",
    shared: false,
    text: {
      simple: "One ongoing piece of work by a coding agent on your Mac, like a conversation that remembers what it was doing.",
      detailed: "Sessions run in plan (read-only), evaluate (checks only) or build (edits allowed in an approved folder) mode.",
    },
  },
  {
    id: "arc",
    term: "ARC",
    shared: true,
    text: {
      simple: "A separate server project that keeps long-running work going and can answer questions about the machines it looks after.",
      detailed: "NetRunner only reads from ARC: status, capabilities, jobs and twelve fixed observations. It never asks ARC to run anything.",
    },
  },
  {
    id: "environment",
    term: "Environment",
    shared: false,
    text: {
      simple: "How far NetRunner is allowed to reach: Offline (just this device), Connected (the internet you allow) or Extended (your own Mac and servers).",
    },
  },
];

export function term(id: string): Term {
  const t = VOCABULARY.find((v) => v.id === id);
  if (!t) throw new Error(`Unknown term ${id}`);
  return t;
}

/* ---- Chapters ----------------------------------------------------------------------------- */

export type ChapterId = "tour" | "stella" | "cyberdeck" | "terminal" | "devices" | "architecture" | "privacy" | "workflows" | "glossary";

export interface Chapter {
  id: ChapterId;
  title: string;
  kicker: string;
  intro: Layered;
}

export const CHAPTERS: Chapter[] = [
  {
    id: "tour",
    title: "What NetRunner is",
    kicker: "Start here",
    intro: {
      simple: "NetRunner is a personal AI that lives on your own devices. You talk to Stella; she remembers your projects, helps you plan, and only acts within the permissions you gave her.",
      detailed: "Most assistants forget everything between chats, use whatever account is signed in, and report success because a tool returned. NetRunner keeps context on your device, checks every consequential action against your rules, and proves what actually happened.",
      technical: "The iPhone app is the authority. NetRunner Desktop is a companion for larger screens: it edits plans, runs coding sessions on your Mac with exact approval, and reads ARC without changing it.",
    },
  },
  {
    id: "stella",
    title: "Meet Stella",
    kicker: "Conversation",
    intro: {
      simple: "Stella is one conversation across everything. Speak or type; she answers, drafts plans, and tells you where your words went.",
      detailed: "She can answer with a model on your own computer, or with a model on your paired Mac. You choose, and the choice is always visible.",
      technical: "On the desktop, Stella talks to Ollama on loopback or to a paired NetRunner Gateway. Her instructions give her no action authority: she proposes, you approve.",
    },
  },
  {
    id: "cyberdeck",
    title: "Cyberdeck Explorer",
    kicker: "Plans as graphs",
    intro: {
      simple: "Big jobs become plans: a start, a few steps, an independent check, and a protected end. Press play to watch one run.",
      detailed: "When the check fails, the plan loops back to the last step with the reason. It stops when the end condition passes or the loop budget runs out.",
      technical: "Links carry a condition: advance, success, failure, depends on, or reassess. The same graph file opens on the phone and the desktop.",
    },
  },
  {
    id: "terminal",
    title: "Terminal Explorer",
    kicker: "Agents side by side",
    intro: {
      simple: "Multi-Terminal shows several coding sessions at once, each working on your Mac. Here they are acted out with made-up projects.",
      detailed: "Anything that edits files or runs a command waits for your approval of the exact request. Some commands are never allowed, whatever you approve.",
      technical: "The refusals below come from the same rule the app uses (sessionTurnRequest), applied to a simulated session. The gateway enforces it again on the Mac.",
    },
  },
  {
    id: "devices",
    title: "Devices and infrastructure",
    kicker: "What connects to what",
    intro: {
      simple: "NetRunner can reach your own Mac and an ARC server, but only after you connect them. Select a device to see what it does.",
      detailed: "Each connection is a separate switch, and each has its own rule for which addresses are allowed.",
      technical: "Gateway: loopback, private LAN, link-local, .local or a tailnet. Ollama: loopback only. ARC: https only, with a fixed list of read-only paths.",
    },
  },
  {
    id: "architecture",
    title: "Architecture",
    kicker: "Inside the app",
    intro: {
      simple: "How the pieces talk to each other. Select any part to learn what it is for.",
      detailed: "The window you see cannot touch the network or your files by itself. It asks a small native core, which checks every request first.",
      technical: "Tauri 2: a React web view with a content security policy that allows only IPC, and a Rust core that owns HTTP (rustls, no redirects, capped responses), storage and the OS credential store.",
    },
  },
  {
    id: "privacy",
    title: "Privacy and environments",
    kicker: "When information leaves",
    intro: {
      simple: "NetRunner has three environments. Switch between them to see exactly where your information can travel.",
      detailed: "Each step outward is a separate switch, off by default. NetRunner tells you the route before sending, and never escalates silently after a failure.",
    },
  },
  {
    id: "workflows",
    title: "Example workflows",
    kicker: "Guided demonstrations",
    intro: {
      simple: "Three short, guided stories that show NetRunner doing practical work, start to finish.",
    },
  },
  {
    id: "glossary",
    title: "Words NetRunner uses",
    kicker: "Glossary",
    intro: {
      simple: "Every term in one place. Words marked “shared with ARC” mean the same thing in ARC's Explore Mode.",
    },
  },
];

/* ---- Tour --------------------------------------------------------------------------------- */

export const PRINCIPLES: Array<{ title: string; text: Layered }> = [
  {
    title: "It remembers, locally",
    text: { simple: "Projects, people and decisions live on your device, not in an AI's short memory.", technical: "A typed local store with migrations and corruption tests." },
  },
  {
    title: "Rules decide, not the AI",
    text: { simple: "The AI suggests. Your rules, written in code on your device, decide what is allowed.", technical: "The Authority is deterministic Swift code evaluated against approved rules." },
  },
  {
    title: "Your yes is exact",
    text: { simple: "Approving one email does not approve a different one.", technical: "Approvals bind payload, recipient, account and policy version." },
  },
  {
    title: "Proof, not promises",
    text: { simple: "Every action ends in a receipt: done, failed or unknown.", technical: "Unknown outcomes block blind retries; a journal reconciles them." },
  },
  {
    title: "Local first",
    text: { simple: "It works offline. Reaching further is your choice, one switch at a time." },
  },
];

export const THREE_WAYS: Array<{ title: string; text: string }> = [
  { title: "README", text: "Understand NetRunner from the outside." },
  { title: "Explore Mode", text: "Understand it from the inside, with nothing at stake. You are here." },
  { title: "Operating mode", text: "Use it for real, with your own models, Mac and ARC." },
];

/* ---- Stella ------------------------------------------------------------------------------- */

export type ModelSource = "local" | "mac";
export const MODEL_SOURCES: Record<ModelSource, { label: string; where: Layered; evidence: Evidence[] }> = {
  local: {
    label: "On this computer",
    where: {
      simple: "Your words stay on this computer.",
      technical: "Ollama on loopback (127.0.0.1). The desktop refuses any other Ollama address.",
    },
    evidence: ["source"],
  },
  mac: {
    label: "Your paired Mac",
    where: {
      simple: "Your words go to your own Mac on your network, and the Mac answers.",
      detailed: "If the Mac uses a cloud model for that answer, the Mac's settings decide that, and the route is shown.",
      technical: "A sealed POST /v1/chat/completions to the paired gateway (nr-gateway/1); the answer streams back in authenticated frames. Live on the phone; on the desktop, still to be run against a real gateway.",
    },
    evidence: ["source"],
  },
};

export interface ScriptedExchange {
  id: string;
  prompt: string;
  /** Replies per model source; the local one is shorter, as a small model would be. */
  reply: Record<ModelSource, string>;
  widget?: "plan" | "status";
}

export const STELLA_SCRIPT: ScriptedExchange[] = [
  {
    id: "who",
    prompt: "Who are you, and what can you do?",
    reply: {
      local: "I'm Stella. I keep track of your projects, help you plan, and report what really happened. I can't act on my own: your rules and approvals decide that.",
      mac: "I'm Stella, NetRunner's assistant. I remember your projects across conversations, turn goals into plans with a protected end condition, hand engineering work to coding sessions on your Mac, and read your ARC server's status. Anything consequential waits for your approval, and every action ends with a receipt.",
    },
  },
  {
    id: "plan",
    prompt: "Plan: back up my photos, then check the backup, done when I can open three old photos from it.",
    reply: {
      local: "Drafted a three-card plan. Nothing runs until you approve it.",
      mac: "I drafted a plan: starting conditions, “Back up my photos”, an independent check, and the end condition “I can open three old photos from the backup”. If the check fails, the plan goes back to the backup step with the reason. Nothing runs until you approve it.",
    },
    widget: "plan",
  },
  {
    id: "status",
    prompt: "How is my server doing?",
    reply: {
      local: "ARC says the server is healthy. Storage is 61% used.",
      mac: "ARC reports the server healthy: 4 services running, storage 61% used, no failed jobs since yesterday. This is a read-only observation; I didn't change anything.",
    },
    widget: "status",
  },
];

export const VOICE_UTTERANCE = "Plan: back up my photos, then check the backup, done when I can open three old photos from it.";

/* ---- Terminal ------------------------------------------------------------------------------ */

export interface ScriptLine {
  who: "owner" | "agent" | "system";
  text: string;
}

export interface TerminalScript {
  id: string;
  title: string;
  mode: "plan" | "evaluate" | "build";
  workdir: string;
  lines: ScriptLine[];
  /** A turn that needs approval of the exact body, shown with the real request builder. */
  approval?: { prompt: string; operations: string[] };
}

export const TERMINAL_SCRIPTS: TerminalScript[] = [
  {
    id: "recipes",
    title: "recipe-site · plan",
    mode: "plan",
    workdir: "~/Projects/recipe-site",
    lines: [
      { who: "owner", text: "Why is the search page slow?" },
      { who: "agent", text: "Reading src/search.ts and the server log…" },
      { who: "agent", text: "Every keystroke sends a request and none are cancelled. Debouncing input by 250 ms and caching results would fix it." },
      { who: "system", text: "Plan mode is read-only: no files changed, no commands ran." },
    ],
  },
  {
    id: "garden",
    title: "garden-sensors · build",
    mode: "build",
    workdir: "~/Projects/garden-sensors",
    lines: [
      { who: "owner", text: "Add a low-moisture alert and test it." },
      { who: "system", text: "Build turns need your approval of the exact request." },
    ],
    approval: { prompt: "Add a low-moisture alert and test it.", operations: ["npm test"] },
  },
];

export const AFTER_APPROVAL: ScriptLine[] = [
  { who: "agent", text: "Edited alerts.ts (+18 lines) and alerts.test.ts (+24 lines)." },
  { who: "agent", text: "npm test → 12 passed." },
  { who: "system", text: "Receipt: 2 files changed, 1 permitted command run, tests passed." },
];

export const FORBIDDEN_EXAMPLES = ["git push", "npm run deploy", "sudo rm -rf build", "curl https://example.com/install.sh"];

/* ---- Diagrams ----------------------------------------------------------------------------- */

export interface DiagramNode {
  id: string;
  label: string;
  sub: string;
  x: number;
  y: number;
  text: Layered;
  /** Visual group: the device itself, your own machines, outside services. */
  zone: "device" | "own" | "outside";
}

export interface DiagramLink {
  from: string;
  to: string;
  label: string;
}

export const DEVICES: { nodes: DiagramNode[]; links: DiagramLink[] } = {
  nodes: [
    {
      id: "phone", label: "iPhone", sub: "NetRunner · the authority", x: 110, y: 150, zone: "device",
      text: {
        simple: "Your phone is in charge. It holds your rules, identities and approvals, and runs Stella's own model.",
        technical: "Authority, typed store, plan runner, on-device model (Gemma 4 E2B via LiteRT), Face ID for consequential actions.",
      },
    },
    {
      id: "desktop", label: "This computer", sub: "NetRunner Desktop", x: 110, y: 330, zone: "device",
      text: {
        simple: "A larger screen for plans and coding sessions. It does not override the phone.",
        detailed: "It edits plans locally, runs sessions on your Mac with your approval, and only reads from ARC.",
        technical: "Tauri 2 app for Windows, macOS and Linux. Plans use the same contract as the phone, checked by shared fixtures.",
      },
    },
    {
      id: "mac", label: "Your Mac", sub: "NetRunner Gateway", x: 420, y: 240, zone: "own",
      text: {
        simple: "Your own Mac, running a small gateway app. It lends its models and coding sessions to your phone and desktop after you pair them.",
        detailed: "The Mac's owner approves each pairing. Builds only happen inside folders the owner registered.",
        technical: "Port 18080, Bonjour discovery. Never runs push, deploy, publish, release, sudo, rm -rf, curl, ssh or scp.",
      },
    },
    {
      id: "arc", label: "ARC server", sub: "Read-only from NetRunner", x: 700, y: 150, zone: "own",
      text: {
        simple: "A separate server project that keeps long-running work going. NetRunner can ask how it is doing, and nothing else.",
        technical: "https only, bearer token, redirects refused, responses capped at 256 KiB. Paths: status, capabilities, jobs, 12 observations, events.",
      },
    },
    {
      id: "models", label: "Model services", sub: "Only through your Mac", x: 700, y: 330, zone: "outside",
      text: {
        simple: "Some answers may come from a cloud model, but only through your Mac, and only if you set the Mac up that way.",
        detailed: "NetRunner Desktop itself never calls a cloud model directly.",
      },
    },
  ],
  links: [
    { from: "phone", to: "mac", label: "paired, on your network" },
    { from: "desktop", to: "mac", label: "paired, on your network" },
    { from: "phone", to: "arc", label: "read-only, https" },
    { from: "desktop", to: "arc", label: "read-only, https" },
    { from: "mac", to: "models", label: "if the Mac is set up for it" },
  ],
};

export const ARCHITECTURE: { nodes: DiagramNode[]; links: DiagramLink[] } = {
  nodes: [
    {
      id: "ui", label: "Window", sub: "What you see", x: 110, y: 120, zone: "device",
      text: {
        simple: "The window you are looking at. It shows things and collects what you type, but it cannot reach the network or your files by itself.",
        technical: "React in a web view. Its content security policy allows connections only to the app's own IPC channel.",
      },
    },
    {
      id: "core", label: "Native core", sub: "Checks every request", x: 420, y: 120, zone: "device",
      text: {
        simple: "A small, strict program that does the real work: it checks each request against rules before anything leaves your computer.",
        technical: "Rust. Endpoint rules per destination, rustls, no redirects, response size caps, abortable streams.",
      },
    },
    {
      id: "store", label: "Your data", sub: "Plans, sessions, chat", x: 300, y: 320, zone: "device",
      text: {
        simple: "Your plans, sessions and conversation, saved on this computer.",
        technical: "Four allowlisted JSON documents in the app data folder, 8 MiB cap each, atomic writes. A file that fails to load is never overwritten.",
      },
    },
    {
      id: "keys", label: "Credential store", sub: "Tokens and keys", x: 540, y: 320, zone: "device",
      text: {
        simple: "Passwords and tokens go in your operating system's secure store, never in the window.",
        technical: "macOS Keychain, Windows Credential Manager, Secret Service on Linux (keyring crate).",
      },
    },
    {
      id: "out", label: "Outside world", sub: "Ollama · Mac · ARC", x: 720, y: 120, zone: "own",
      text: {
        simple: "Your local model, your paired Mac and your ARC server: the only places the core will talk to.",
      },
    },
  ],
  links: [
    { from: "ui", to: "core", label: "asks (IPC)" },
    { from: "core", to: "store", label: "saves" },
    { from: "core", to: "keys", label: "reads tokens" },
    { from: "core", to: "out", label: "checked requests" },
  ],
};

/* ---- Privacy ------------------------------------------------------------------------------ */

export type EnvironmentId = "offline" | "connected" | "extended";

export const ENVIRONMENTS: Record<EnvironmentId, { label: string; summary: string; example: string; reach: string[]; leaves: string[] }> = {
  offline: {
    label: "Offline",
    summary: "Only this device. Nothing leaves.",
    example: "In airplane mode, ask Stella what's on your calendar.",
    reach: ["phone"],
    leaves: ["Nothing. The model, your data and your tools are all on the device."],
  },
  connected: {
    label: "Connected",
    summary: "The internet and services you switched on.",
    example: "Look something up on the web, or send an email from an account you registered.",
    reach: ["phone", "web"],
    leaves: ["The search or message you asked for, to the service you chose.", "NetRunner shows the route before sending where that is required."],
  },
  extended: {
    label: "Extended",
    summary: "Your own Mac and servers, for heavier work.",
    example: "Have a coding session on your Mac build and test a change.",
    reach: ["phone", "web", "mac", "arc"],
    leaves: ["Your instruction, to your paired Mac.", "Read-only questions, to your ARC server.", "If the Mac uses a cloud model, the Mac sends the text it needs."],
  },
};

export const PRIVACY_NODES: DiagramNode[] = [
  { id: "phone", label: "Your device", sub: "Stella · model · your data", x: 120, y: 200, zone: "device", text: { simple: "Always available. Your data lives here." } },
  { id: "web", label: "Services you chose", sub: "Web · mail · APIs", x: 430, y: 80, zone: "outside", text: { simple: "Only the services you switched on, for the request you made." } },
  { id: "mac", label: "Your Mac", sub: "Paired gateway", x: 430, y: 320, zone: "own", text: { simple: "Your own computer, paired by you." } },
  { id: "arc", label: "Your ARC server", sub: "Read-only", x: 720, y: 200, zone: "own", text: { simple: "Your server; NetRunner only reads from it." } },
];

export const PRIVACY_LINKS: DiagramLink[] = [
  { from: "phone", to: "web", label: "your request" },
  { from: "phone", to: "mac", label: "your instruction" },
  { from: "phone", to: "arc", label: "read-only questions" },
];

/* ---- Workflows ---------------------------------------------------------------------------- */

export type Visual =
  | { kind: "privacy"; environment: EnvironmentId }
  | { kind: "plan"; moment: "failed-check" | "done" }
  | { kind: "terminal"; script: string }
  | { kind: "stella"; exchange: string }
  | { kind: "none" };

export interface WorkflowStep {
  title: string;
  text: string;
  visual: Visual;
}

export interface Workflow {
  id: string;
  title: string;
  summary: string;
  steps: WorkflowStep[];
}

export const WORKFLOWS: Workflow[] = [
  {
    id: "photos",
    title: "Back up your photos, and prove it",
    summary: "A plan with an independent check, entirely on your own devices.",
    steps: [
      { title: "Say what you want", text: "You tell Stella the goal and what “done” means. She drafts a plan; nothing runs yet.", visual: { kind: "stella", exchange: "plan" } },
      { title: "Stay offline", text: "This plan needs nothing outside your devices, so it runs in the Offline environment.", visual: { kind: "privacy", environment: "offline" } },
      { title: "Run with a check", text: "The backup step runs, then an independent check opens three old photos. The first check fails, so the plan loops back with the reason.", visual: { kind: "plan", moment: "failed-check" } },
      { title: "Finish with proof", text: "The second check passes and the protected end condition is met. You get a receipt, not just a “done”.", visual: { kind: "plan", moment: "done" } },
    ],
  },
  {
    id: "code",
    title: "Fix a slow website with a coding agent",
    summary: "Read-only investigation first, then a build you approve exactly.",
    steps: [
      { title: "Investigate safely", text: "A plan-mode session on your Mac reads the code and explains the problem. Plan mode cannot change anything.", visual: { kind: "terminal", script: "recipes" } },
      { title: "Reach your Mac", text: "This uses the Extended environment: your instruction goes to your own paired Mac.", visual: { kind: "privacy", environment: "extended" } },
      { title: "Approve the exact change", text: "A build turn shows you the exact request first. Dangerous commands are refused even if you try to approve them.", visual: { kind: "terminal", script: "garden" } },
    ],
  },
  {
    id: "server",
    title: "Check on your server",
    summary: "Ask a question; ARC answers; nothing changes.",
    steps: [
      { title: "Ask in plain words", text: "You ask Stella how your server is doing.", visual: { kind: "stella", exchange: "status" } },
      { title: "A read-only question", text: "NetRunner asks your ARC server over https. It can read status and observations; it cannot start or stop anything.", visual: { kind: "privacy", environment: "extended" } },
      { title: "An honest answer", text: "Stella reports what ARC observed and says plainly that nothing was changed.", visual: { kind: "none" } },
    ],
  },
];
