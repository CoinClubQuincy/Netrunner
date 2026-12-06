// NetRunner planning graph contract (desktop port).
//
// This file mirrors Tools/NetRunnerGoalGraph.swift on the phone. Both read and write the
// same JSON (Docs/contracts/netrunner-goal-graph.schema.json), and both are tested against
// the same fixtures in Docs/contracts/fixtures/. If you change a rule here, change it in
// the Swift source too and add a fixture that pins the new behaviour.
//
// A planning graph is intentionally distinct from executable work. Directed cycles are
// permitted; editing a graph grants no execution authority.

export const ROLES = ["stella", "planner", "executor", "evaluator", "owner"] as const;
export const KINDS = ["start", "middle", "end"] as const;
export const CONDITIONS = ["advance", "success", "failure", "dependency", "reassess"] as const;
export const STATES = ["draft", "ready", "active", "blocked", "accepted", "rejected"] as const;

export type GraphRole = (typeof ROLES)[number];
export type GraphKind = (typeof KINDS)[number];
export type GraphCondition = (typeof CONDITIONS)[number];
export type GraphState = (typeof STATES)[number];

export interface GraphNode {
  id: string;
  kind: GraphKind;
  title: string;
  plan: string;
  acceptance: string;
  role: GraphRole;
  state: GraphState;
  /** Only middle nodes may have a parent, and only a middle node may be a parent. */
  parent?: string;
}

export interface GraphEdge {
  id: string;
  from: string;
  to: string;
  condition: GraphCondition;
}

export interface GoalGraph {
  id: string;
  title: string;
  nodes: GraphNode[];
  edges: GraphEdge[];
}

export const LIMITS = {
  minNodes: 2,
  maxNodes: 32,
  maxEdges: 128,
  maxTitle: 120,
  maxText: 8000,
  maxSpokenSteps: 12,
} as const;

export class InvalidGraph extends Error {
  constructor(public readonly reason: string) {
    super("Invalid graph: check anchors, limits, links and parent relationships.");
    this.name = "InvalidGraph";
  }
}

export type EditRefusalCode =
  | "unknownCard"
  | "empty"
  | "tooLong"
  | "protectedEnd"
  | "unsupportedShape"
  | "full"
  | "invalid";

const REFUSAL_TEXT: Record<EditRefusalCode, string> = {
  unknownCard: "That card is no longer in this plan.",
  empty: "Say the new instruction first.",
  tooLong: "That instruction is too long (8,000 characters at most).",
  protectedEnd: "The end condition is protected. Confirm the change first.",
  unsupportedShape: "This plan has no single step before its evaluation. Add the step in Plan Studio.",
  full: "This plan already has 32 cards.",
  invalid: "That edit would make the plan invalid, so it was not saved.",
};

export class EditRefusal extends Error {
  constructor(public readonly code: EditRefusalCode) {
    super(REFUSAL_TEXT[code]);
    this.name = "EditRefusal";
  }
}

/** Swift's UUID().uuidString is upper-case; emit the same so files compare cleanly. */
export function newId(): string {
  return crypto.randomUUID().toUpperCase();
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Swift counts Characters (grapheme clusters); code points are the closest portable measure. */
function length(s: string): number {
  return Array.from(s).length;
}

function prefix(s: string, n: number): string {
  return Array.from(s).slice(0, n).join("");
}

/** Swift's .whitespacesAndNewlines trimming. */
function trim(s: string): string {
  return s.replace(/^[\s\u0085]+|[\s\u0085]+$/gu, "");
}

function node(kind: GraphKind, title: string, init: Partial<Omit<GraphNode, "id" | "kind" | "title">> = {}): GraphNode {
  const n: GraphNode = {
    id: newId(),
    kind,
    title,
    plan: init.plan ?? "",
    acceptance: init.acceptance ?? "",
    role: init.role ?? "owner",
    state: init.state ?? "draft",
  };
  if (init.parent !== undefined) n.parent = init.parent;
  return n;
}

function edge(from: string, to: string, condition: GraphCondition): GraphEdge {
  return { id: newId(), from, to, condition };
}

/** The default four-card plan, identical in shape to `NetRunnerGoalGraph.initial`. */
export function initialGraph(title = "New goal graph"): GoalGraph {
  const start = node("start", "Starting conditions", { role: "planner" });
  const middle = node("middle", "Execution plan", { role: "executor" });
  const evaluate = node("middle", "Independent evaluation", { role: "evaluator" });
  const end = node("end", "End conditions", { role: "owner" });
  return {
    id: newId(),
    title,
    nodes: [start, middle, evaluate, end],
    edges: [
      edge(start.id, middle.id, "advance"),
      edge(middle.id, evaluate.id, "advance"),
      edge(evaluate.id, end.id, "success"),
      edge(evaluate.id, middle.id, "failure"),
      edge(end.id, start.id, "reassess"),
    ],
  };
}

/** Throws `InvalidGraph` when the graph breaks any rule `NetRunnerGoalGraph.validate()` enforces. */
export function validate(g: GoalGraph): void {
  const fail = (reason: string): never => {
    throw new InvalidGraph(reason);
  };
  const ids = new Set(g.nodes.map((n) => n.id));
  if (g.nodes.length < LIMITS.minNodes || g.nodes.length > LIMITS.maxNodes) fail("node count");
  if (g.edges.length > LIMITS.maxEdges) fail("edge count");
  if (trim(g.title) === "" || length(g.title) > LIMITS.maxTitle) fail("graph title");
  if (ids.size !== g.nodes.length) fail("duplicate node id");
  if (new Set(g.edges.map((e) => e.id)).size !== g.edges.length) fail("duplicate edge id");
  if (g.nodes.filter((n) => n.kind === "start").length !== 1) fail("exactly one start");
  if (g.nodes.filter((n) => n.kind === "end").length !== 1) fail("exactly one end");

  const byId = new Map(g.nodes.map((n) => [n.id, n] as const));
  for (const n of g.nodes) {
    if (trim(n.title) === "" || length(n.title) > LIMITS.maxTitle) fail("node title");
    if (length(n.plan) > LIMITS.maxText || length(n.acceptance) > LIMITS.maxText) fail("node text");
    if (n.parent !== undefined && n.kind !== "middle") fail("only middle nodes nest");
    const visited = new Set([n.id]);
    let parent = n.parent;
    while (parent !== undefined) {
      if (visited.has(parent)) fail("parent cycle");
      visited.add(parent);
      const owner = byId.get(parent);
      if (!owner || owner.kind !== "middle") fail("parent must be a middle node");
      parent = owner!.parent;
    }
  }
  const keys = new Set<string>();
  for (const e of g.edges) {
    if (!ids.has(e.from) || !ids.has(e.to)) fail("dangling edge");
    const key = e.from.toUpperCase() + e.to.toUpperCase() + e.condition;
    if (keys.has(key)) fail("duplicate edge");
    keys.add(key);
  }
}

export function isValid(g: GoalGraph): boolean {
  try {
    validate(g);
    return true;
  } catch {
    return false;
  }
}

/** Removes a middle card that has no children, and every link touching it. */
export function removeNode(g: GoalGraph, id: string): GoalGraph {
  const target = g.nodes.find((n) => n.id === id);
  if (!target || target.kind !== "middle" || g.nodes.some((n) => n.parent === id)) {
    throw new InvalidGraph("only childless middle cards can be removed");
  }
  return {
    ...g,
    nodes: g.nodes.filter((n) => n.id !== id),
    edges: g.edges.filter((e) => e.from !== id && e.to !== id),
  };
}

/** Splits a spoken list of steps ("first ..., then ...; finally ...") into card titles. */
export function spokenSteps(text: string): string[] {
  let t = text;
  for (const sep of ["\n", ";", " then ", " and then ", " after that ", " finally "]) {
    t = t.split(new RegExp(escapeRegExp(sep), "gi")).join("\u001E");
  }
  return t
    .split("\u001E")
    .map((s) => s.replace(/^[\s,.]+|[\s,.]+$/g, ""))
    .map((s) => ["first ", "then ", "next "].reduce((acc, p) => (acc.toLowerCase().startsWith(p) ? acc.slice(p.length) : acc), s))
    .filter((s) => s !== "")
    .map((s) => prefix(s, LIMITS.maxTitle));
}

function escapeRegExp(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/**
 * A dictated plan: starting conditions, ordered middle steps, an independent evaluation and
 * protected end conditions. A failed evaluation returns to the last step; a failed end check
 * reassesses from the start.
 */
export function spokenGraph(args: { title: string; start: string; steps: string[]; evaluation: string; doneWhen: string }): GoalGraph {
  const steps = args.steps.slice(0, LIMITS.maxSpokenSteps);
  if (steps.length === 0 || trim(args.doneWhen) === "") throw new InvalidGraph("a plan needs steps and an end condition");
  const startNode = node("start", "Starting conditions", {
    plan: args.start,
    acceptance: "Current state recorded from evidence.",
    role: "planner",
  });
  const middles = steps.map((s) => node("middle", s, { plan: s, role: "executor" }));
  const evalNode = node("middle", "Independent evaluation", {
    plan: "Verify the work independently with evidence.",
    acceptance: args.evaluation === "" ? args.doneWhen : args.evaluation,
    role: "evaluator",
  });
  const end = node("end", "End conditions", { acceptance: args.doneWhen, role: "owner" });
  const chain = [startNode, ...middles, evalNode];
  const edges: GraphEdge[] = [];
  for (let i = 0; i + 1 < chain.length; i++) edges.push(edge(chain[i]!.id, chain[i + 1]!.id, "advance"));
  edges.push(edge(evalNode.id, end.id, "success"));
  edges.push(edge(evalNode.id, middles[middles.length - 1]!.id, "failure"));
  edges.push(edge(end.id, startNode.id, "reassess"));
  const g: GoalGraph = {
    id: newId(),
    title: prefix(trim(args.title), LIMITS.maxTitle),
    nodes: [startNode, ...middles, evalNode, end],
    edges,
  };
  validate(g);
  return g;
}

/** The text a card's instruction replaces: start → plan, end → acceptance, evaluator → acceptance, step → plan or title. */
export function instructionOf(n: GraphNode): string {
  switch (n.kind) {
    case "start":
      return n.plan;
    case "end":
      return n.acceptance;
    case "middle":
      return n.role === "evaluator" ? n.acceptance : n.plan === "" ? n.title : n.plan;
  }
}

/** A card title from an instruction: its first line, at most 120 characters. */
export function cardTitle(instruction: string): string {
  const firstLine = instruction.split(/\r\n|\r|\n|\u2028|\u2029|\u0085/u)[0] ?? instruction;
  const t = prefix(trim(firstLine), LIMITS.maxTitle);
  return t === "" ? "Step" : t;
}

function cleanInstruction(text: string): string {
  const t = trim(text);
  if (t === "") throw new EditRefusal("empty");
  if (length(t) > LIMITS.maxText) throw new EditRefusal("tooLong");
  return t;
}

/**
 * Returns the plan with one card's instruction replaced. Kinds, roles, parents and links never
 * change; the protected end condition changes only with explicit confirmation.
 */
export function revisingNode(g: GoalGraph, id: string, instruction: string, confirmProtectedEnd = false): GoalGraph {
  const text = cleanInstruction(instruction);
  const i = g.nodes.findIndex((n) => n.id === id);
  if (i < 0) throw new EditRefusal("unknownCard");
  const before = g.nodes[i]!;
  const after: GraphNode = { ...before };
  switch (before.kind) {
    case "start":
      after.plan = text;
      break;
    case "end":
      if (!confirmProtectedEnd) throw new EditRefusal("protectedEnd");
      after.acceptance = text;
      break;
    case "middle":
      if (before.role === "evaluator") {
        after.acceptance = text;
      } else {
        after.plan = text;
        after.title = cardTitle(text);
      }
  }
  const next: GoalGraph = { ...g, nodes: g.nodes.map((n, k) => (k === i ? after : n)) };
  if (!isValid(next)) throw new EditRefusal("invalid");
  return next;
}

/**
 * Returns the plan with a new step just before its independent evaluation: the previous last
 * step advances to it, it advances to the evaluation, and a failed evaluation returns to it.
 */
export function addingStep(g: GoalGraph, instruction: string): GoalGraph {
  const text = cleanInstruction(instruction);
  if (g.nodes.length >= LIMITS.maxNodes) throw new EditRefusal("full");
  const evalNode = g.nodes.find((n) => n.kind === "middle" && n.role === "evaluator" && n.parent === undefined);
  if (!evalNode) throw new EditRefusal("unsupportedShape");
  const into = g.edges.filter((e) => e.to === evalNode.id && e.condition === "advance" && e.from !== evalNode.id);
  if (into.length !== 1) throw new EditRefusal("unsupportedShape");
  const link = into[0]!;
  const last = link.from;
  const step = node("middle", cardTitle(text), { plan: text, role: "executor" });
  const at = g.nodes.findIndex((n) => n.id === evalNode.id);
  const nodes = [...g.nodes];
  nodes.splice(at < 0 ? nodes.length : at, 0, step);
  const edges = g.edges
    .filter((e) => e.id !== link.id)
    .concat([edge(last, step.id, "advance"), edge(step.id, evalNode.id, "advance")])
    .map((e) => (e.from === evalNode.id && e.to === last && e.condition === "failure" ? { ...e, to: step.id } : e));
  const next: GoalGraph = { ...g, nodes, edges };
  if (!isValid(next)) throw new EditRefusal("invalid");
  return next;
}

/** Adds a directed conditional link. Refuses links that would make the graph invalid. */
export function addingEdge(g: GoalGraph, from: string, to: string, condition: GraphCondition): GoalGraph {
  const next: GoalGraph = { ...g, edges: [...g.edges, edge(from, to, condition)] };
  validate(next);
  return next;
}

export function removingEdge(g: GoalGraph, id: string): GoalGraph {
  return { ...g, edges: g.edges.filter((e) => e.id !== id) };
}

/**
 * Decodes untrusted JSON (a file, an import, a store) into a graph. Unknown enum values,
 * missing required keys, malformed ids or a graph that fails validation are refused: corrupted
 * storage fails closed rather than being repaired silently.
 */
export function decodeGraph(value: unknown): GoalGraph {
  const obj = (v: unknown, what: string): Record<string, unknown> => {
    if (typeof v !== "object" || v === null || Array.isArray(v)) throw new InvalidGraph(what + " is not an object");
    return v as Record<string, unknown>;
  };
  const str = (o: Record<string, unknown>, k: string): string => {
    const v = o[k];
    if (typeof v !== "string") throw new InvalidGraph(k + " must be a string");
    return v;
  };
  const id = (o: Record<string, unknown>, k: string): string => {
    const v = str(o, k);
    if (!UUID_RE.test(v)) throw new InvalidGraph(k + " must be a UUID");
    return v.toUpperCase();
  };
  const oneOf = <T extends string>(o: Record<string, unknown>, k: string, allowed: readonly T[]): T => {
    const v = str(o, k);
    if (!(allowed as readonly string[]).includes(v)) throw new InvalidGraph(k + " has an unknown value");
    return v as T;
  };
  const root = obj(value, "graph");
  if (!Array.isArray(root.nodes) || !Array.isArray(root.edges)) throw new InvalidGraph("nodes and edges must be arrays");
  const g: GoalGraph = {
    id: id(root, "id"),
    title: str(root, "title"),
    nodes: root.nodes.map((raw) => {
      const o = obj(raw, "node");
      const n: GraphNode = {
        id: id(o, "id"),
        kind: oneOf(o, "kind", KINDS),
        title: str(o, "title"),
        plan: str(o, "plan"),
        acceptance: str(o, "acceptance"),
        role: oneOf(o, "role", ROLES),
        state: oneOf(o, "state", STATES),
      };
      if (o.parent !== undefined && o.parent !== null) n.parent = id(o, "parent");
      return n;
    }),
    edges: root.edges.map((raw) => {
      const o = obj(raw, "edge");
      return { id: id(o, "id"), from: id(o, "from"), to: id(o, "to"), condition: oneOf(o, "condition", CONDITIONS) };
    }),
  };
  validate(g);
  return g;
}

/** Encodes a graph exactly as Swift's synthesized Codable does: `parent` is omitted when nil. */
export function encodeGraph(g: GoalGraph): string {
  return JSON.stringify({
    id: g.id,
    title: g.title,
    nodes: g.nodes.map((n) => {
      const out: Record<string, string> = {
        id: n.id,
        kind: n.kind,
        title: n.title,
        plan: n.plan,
        acceptance: n.acceptance,
        role: n.role,
        state: n.state,
      };
      if (n.parent !== undefined) out.parent = n.parent;
      return out;
    }),
    edges: g.edges.map((e) => ({ id: e.id, from: e.from, to: e.to, condition: e.condition })),
  });
}

/**
 * Columns for drawing: start first, end last, middle cards ordered by the longest chain of
 * advance/success/dependency links from the start (feedback links are ignored for layout).
 */
export function layoutColumns(g: GoalGraph): string[][] {
  const forward = g.edges.filter((e) => e.condition === "advance" || e.condition === "success" || e.condition === "dependency");
  const start = g.nodes.find((n) => n.kind === "start");
  const depth = new Map<string, number>();
  if (start) depth.set(start.id, 0);
  // Bounded relaxation: at most |nodes| passes, so cycles among forward links cannot loop forever.
  for (let pass = 0; pass < g.nodes.length; pass++) {
    let changed = false;
    for (const e of forward) {
      const d = depth.get(e.from);
      if (d === undefined || e.to === start?.id) continue;
      const next = Math.min(d + 1, g.nodes.length);
      if ((depth.get(e.to) ?? -1) < next) {
        depth.set(e.to, next);
        changed = true;
      }
    }
    if (!changed) break;
  }
  let maxMiddle = 0;
  for (const n of g.nodes) if (n.kind === "middle") maxMiddle = Math.max(maxMiddle, depth.get(n.id) ?? 1);
  const columns: string[][] = [];
  const put = (col: number, id: string) => {
    while (columns.length <= col) columns.push([]);
    columns[col]!.push(id);
  };
  for (const n of g.nodes) {
    if (n.kind === "start") put(0, n.id);
    else if (n.kind === "end") put(maxMiddle + 1, n.id);
    else put(Math.max(1, depth.get(n.id) ?? 1), n.id);
  }
  return columns.filter((c) => c.length > 0);
}
