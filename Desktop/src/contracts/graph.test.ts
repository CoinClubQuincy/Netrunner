import { describe, expect, it } from "vitest";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import {
  EditRefusal,
  InvalidGraph,
  addingEdge,
  addingStep,
  cardTitle,
  decodeGraph,
  encodeGraph,
  initialGraph,
  instructionOf,
  isValid,
  layoutColumns,
  removeNode,
  revisingNode,
  spokenGraph,
  spokenSteps,
  validate,
  type GoalGraph,
} from "./graph";

// The same fixtures are checked by the phone's Swift source in
// Tests/NetRunnerStandalone/NetRunnerGraphContractFixtureTests.swift.
const FIXTURES = join(__dirname, "../../../Docs/contracts/fixtures");
const fixtureNames = readdirSync(FIXTURES).filter((n) => n.endsWith(".json")).sort();

function accepts(raw: string): boolean {
  try {
    decodeGraph(JSON.parse(raw));
    return true;
  } catch {
    return false;
  }
}

describe("shared plan fixtures (phone and desktop agree)", () => {
  it("has both valid and invalid fixtures", () => {
    expect(fixtureNames.some((n) => n.startsWith("valid-"))).toBe(true);
    expect(fixtureNames.some((n) => n.startsWith("invalid-"))).toBe(true);
  });
  for (const name of fixtureNames) {
    it(name, () => {
      const raw = readFileSync(join(FIXTURES, name), "utf-8");
      expect(accepts(raw)).toBe(name.startsWith("valid-"));
      if (name.startsWith("valid-")) {
        const g = decodeGraph(JSON.parse(raw));
        expect(decodeGraph(JSON.parse(encodeGraph(g)))).toEqual(g);
      }
    });
  }
});

describe("graph behaviour mirrors NetRunnerGoalGraph.swift", () => {
  it("initial template: four cards, five links, end reassesses start", () => {
    const g = initialGraph();
    validate(g);
    expect(g.nodes.map((n) => n.kind)).toEqual(["start", "middle", "middle", "end"]);
    expect(g.edges).toHaveLength(5);
    const start = g.nodes[0]!;
    const end = g.nodes[3]!;
    expect(g.edges.some((e) => e.from === end.id && e.to === start.id && e.condition === "reassess")).toBe(true);
  });

  it("ids are upper-case UUIDs like Swift's uuidString", () => {
    expect(initialGraph().id).toMatch(/^[0-9A-F]{8}-[0-9A-F]{4}-4[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$/);
  });

  it("encodes the same keys as Swift's synthesized Codable and omits nil parents", () => {
    const g = initialGraph();
    const json = JSON.parse(encodeGraph(g));
    expect(Object.keys(json)).toEqual(["id", "title", "nodes", "edges"]);
    expect(Object.keys(json.nodes[0])).toEqual(["id", "kind", "title", "plan", "acceptance", "role", "state"]);
    expect(Object.keys(json.edges[0])).toEqual(["id", "from", "to", "condition"]);
  });

  it("allows nested middles and conditional cycles; rejects parent recursion", () => {
    const g = initialGraph();
    const middle = g.nodes[1]!;
    const child = { ...middle, id: crypto.randomUUID().toUpperCase(), title: "Nested", parent: middle.id };
    const nested: GoalGraph = { ...g, nodes: [...g.nodes, child] };
    const linked = addingEdge(addingEdge(nested, middle.id, child.id, "advance"), child.id, middle.id, "failure");
    expect(isValid(linked)).toBe(true);
    const broken = { ...linked, nodes: linked.nodes.map((n) => (n.id === middle.id ? { ...n, parent: child.id } : n)) };
    expect(() => validate(broken)).toThrow(InvalidGraph);
  });

  it("refuses duplicate directed conditional links", () => {
    const g = initialGraph();
    const e = g.edges[0]!;
    expect(() => addingEdge(g, e.from, e.to, e.condition)).toThrow(InvalidGraph);
    expect(isValid(addingEdge(g, e.from, e.to, "dependency"))).toBe(true);
  });

  it("removes only childless middle cards", () => {
    const g = initialGraph();
    expect(() => removeNode(g, g.nodes[0]!.id)).toThrow();
    expect(() => removeNode(g, g.nodes[3]!.id)).toThrow();
    const r = removeNode(g, g.nodes[1]!.id);
    expect(r.nodes).toHaveLength(3);
    expect(r.edges.every((e) => e.from !== g.nodes[1]!.id && e.to !== g.nodes[1]!.id)).toBe(true);
  });

  it("splits spoken steps like the phone", () => {
    expect(spokenSteps("First check the logs, then restart the service; finally confirm it is healthy.")).toEqual([
      "check the logs",
      "restart the service",
      "confirm it is healthy",
    ]);
    // Parity, quirk included: Swift replaces " then " before " and then ", so "and" stays on the step.
    expect(spokenSteps("one\ntwo AND THEN three")).toEqual(["one", "two AND", "three"]);
    expect(spokenSteps("  ;  ; ")).toEqual([]);
    expect(spokenSteps("x".repeat(200))[0]).toHaveLength(120);
  });

  it("builds a dictated plan with evaluation, failure return and reassessment", () => {
    const g = spokenGraph({ title: "  Release  ", start: "red CI", steps: ["fix tests", "re-run CI"], evaluation: "", doneWhen: "CI green" });
    expect(g.title).toBe("Release");
    expect(g.nodes.map((n) => n.title)).toEqual(["Starting conditions", "fix tests", "re-run CI", "Independent evaluation", "End conditions"]);
    const evalNode = g.nodes[3]!;
    expect(evalNode.acceptance).toBe("CI green");
    expect(g.edges.find((e) => e.condition === "failure")?.to).toBe(g.nodes[2]!.id);
    expect(() => spokenGraph({ title: "t", start: "", steps: [], evaluation: "", doneWhen: "x" })).toThrow(InvalidGraph);
    expect(() => spokenGraph({ title: "t", start: "", steps: ["a"], evaluation: "", doneWhen: "  " })).toThrow(InvalidGraph);
    expect(spokenGraph({ title: "t", start: "", steps: Array.from({ length: 20 }, (_, i) => `s${i}`), evaluation: "", doneWhen: "d" }).nodes).toHaveLength(15);
  });

  it("revises cards by kind and protects the end condition", () => {
    const g = initialGraph();
    const [start, step, evaluation, end] = g.nodes as [GoalGraph["nodes"][0], GoalGraph["nodes"][0], GoalGraph["nodes"][0], GoalGraph["nodes"][0]];
    expect(revisingNode(g, start.id, "now: red").nodes[0]!.plan).toBe("now: red");
    const s = revisingNode(g, step.id, "Fix the tests\nwith care").nodes[1]!;
    expect(s.plan).toBe("Fix the tests\nwith care");
    expect(s.title).toBe("Fix the tests");
    const e = revisingNode(g, evaluation.id, "three green runs").nodes[2]!;
    expect(e.acceptance).toBe("three green runs");
    expect(e.role).toBe("evaluator");
    expect(() => revisingNode(g, end.id, "done")).toThrow(new EditRefusal("protectedEnd").message);
    expect(revisingNode(g, end.id, "done", true).nodes[3]!.acceptance).toBe("done");
    expect(() => revisingNode(g, step.id, "   ")).toThrow(new EditRefusal("empty").message);
    expect(() => revisingNode(g, step.id, "x".repeat(8001))).toThrow(new EditRefusal("tooLong").message);
    expect(() => revisingNode(g, "missing", "x")).toThrow(new EditRefusal("unknownCard").message);
  });

  it("adds a step before the evaluation and retargets the failure link", () => {
    const g = initialGraph();
    const next = addingStep(g, "Write the migration");
    const evalNode = next.nodes.find((n) => n.role === "evaluator")!;
    const added = next.nodes[next.nodes.indexOf(evalNode) - 1]!;
    expect(added.title).toBe("Write the migration");
    expect(next.edges.some((e) => e.from === added.id && e.to === evalNode.id && e.condition === "advance")).toBe(true);
    expect(next.edges.find((e) => e.from === evalNode.id && e.condition === "failure")?.to).toBe(added.id);
    validate(next);
  });

  it("refuses a 33rd card", () => {
    let g = initialGraph();
    while (g.nodes.length < 32) g = addingStep(g, `step ${g.nodes.length}`);
    expect(() => addingStep(g, "one more")).toThrow(new EditRefusal("full").message);
  });

  it("instruction text and card titles", () => {
    const g = initialGraph();
    expect(instructionOf(g.nodes[1]!)).toBe("Execution plan");
    expect(cardTitle("   ")).toBe("Step");
    expect(cardTitle("a".repeat(130))).toHaveLength(120);
  });

  it("lays out start first and end last, even with cycles", () => {
    const g = addingStep(initialGraph(), "Second step");
    const cols = layoutColumns(g);
    expect(cols[0]).toEqual([g.nodes[0]!.id]);
    expect(cols[cols.length - 1]).toEqual([g.nodes.find((n) => n.kind === "end")!.id]);
    expect(cols.flat().sort()).toEqual(g.nodes.map((n) => n.id).sort());
  });
});
