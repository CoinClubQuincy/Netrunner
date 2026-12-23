import { useEffect, useMemo, useState } from "react";
import { useApp } from "../lib/state";
import {
  CONDITIONS,
  ROLES,
  STATES,
  addingEdge,
  addingStep,
  decodeGraph,
  encodeGraph,
  initialGraph,
  instructionOf,
  isValid,
  removeNode,
  removingEdge,
  revisingNode,
  validate,
  type GoalGraph,
  type GraphCondition,
  type GraphNode,
} from "../contracts/graph";
import { CONDITION_STYLE, GraphCanvas, Legend } from "../components/GraphCanvas";
import { Dialog } from "../components/ui";

interface Props {
  graphId?: string;
  onSelectGraph(id: string): void;
}

/**
 * Plan Studio on the desktop. Edits happen on a draft; nothing is saved until the owner saves,
 * and a draft that would be invalid cannot be saved. Editing a plan never runs anything.
 */
export function CyberdeckMap({ graphId, onSelectGraph }: Props) {
  const { graphs, setGraphs } = useApp();
  const saved = graphs.find((g) => g.id === graphId) ?? graphs[0];
  const [draft, setDraft] = useState<GoalGraph | undefined>(saved);
  const [selected, setSelected] = useState<string | undefined>();
  const [error, setError] = useState<string | undefined>();
  const [confirmEnd, setConfirmEnd] = useState<{ text: string } | null>(null);
  const [importing, setImporting] = useState(false);
  const [fit, setFit] = useState(true);

  useEffect(() => {
    setDraft(saved);
    setSelected(undefined);
    setError(undefined);
  }, [saved?.id]); // eslint-disable-line react-hooks/exhaustive-deps

  const dirty = useMemo(() => !!draft && !!saved && encodeGraph(draft) !== encodeGraph(saved), [draft, saved]);

  if (!draft || !saved) {
    return (
      <div className="empty">
        <h2>No plans yet</h2>
        <p>Create a plan to map its start, steps, independent evaluation and protected end.</p>
        <button className="btn primary" onClick={() => createPlan()}>
          New plan
        </button>
      </div>
    );
  }

  function createPlan() {
    const g = initialGraph("New plan");
    setGraphs((gs) => [...gs, g]);
    onSelectGraph(g.id);
  }

  /** For edits that cannot fail (title, role, state); validity shows in the toolbar. */
  function apply(f: (g: GoalGraph) => GoalGraph) {
    setDraft((g) => (g ? f(g) : g));
  }

  // State updates run later, so validate synchronously against the current draft first.
  function tryApply(f: (g: GoalGraph) => GoalGraph) {
    try {
      const next = f(draft!);
      setDraft(next);
      setError(undefined);
      return next;
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      return undefined;
    }
  }

  function save() {
    try {
      validate(draft!);
      setGraphs((gs) => gs.map((g) => (g.id === draft!.id ? draft! : g)));
      setError(undefined);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }

  const node = draft.nodes.find((n) => n.id === selected);
  const valid = isValid(draft);

  return (
    <div className="map">
      <aside className="side" aria-label="Plans">
        <div className="row" style={{ padding: "12px 12px 6px" }}>
          <span className="label grow">PLANS</span>
          <button className="btn sm" onClick={createPlan}>
            New
          </button>
          <button className="btn sm ghost" onClick={() => setImporting(true)}>
            Import
          </button>
        </div>
        <div className="list scroll">
          {graphs.map((g) => (
            <button key={g.id} aria-pressed={g.id === saved.id} onClick={() => onSelectGraph(g.id)}>
              <span className="t">{g.title}</span>
              <span className="m">
                {g.nodes.length} cards · {g.nodes.filter((n) => n.state === "accepted").length} accepted
              </span>
            </button>
          ))}
        </div>
      </aside>

      <section className="canvas scroll" aria-label="Plan map">
        <div className="row" style={{ position: "sticky", top: 0, left: 0, padding: "10px 14px", gap: 10, background: "linear-gradient(var(--bg), transparent)" }}>
          <input
            className="input"
            style={{ maxWidth: 360, fontWeight: 600 }}
            aria-label="Plan title"
            value={draft.title}
            onChange={(e) => apply((g) => ({ ...g, title: e.target.value }))}
          />
          <span className={`chip ${valid ? "ok" : "hot"}`}>
            <span className="dot" />
            {valid ? "Valid" : "Invalid"}
          </span>
          {dirty && <span className="chip warn">Unsaved draft</span>}
          <span className="grow" />
          <div className="seg" role="group" aria-label="Zoom">
            <button aria-pressed={fit} onClick={() => setFit(true)}>
              Fit
            </button>
            <button aria-pressed={!fit} onClick={() => setFit(false)}>
              100%
            </button>
          </div>
          <button className="btn sm ghost" disabled={!dirty} onClick={() => setDraft(saved)}>
            Discard
          </button>
          <button className="btn sm primary" disabled={!dirty || !valid} onClick={save}>
            Save plan
          </button>
        </div>
        {error && (
          <div className="banner warn" role="alert">
            {error}
          </div>
        )}
        <div style={{ padding: "0 8px" }}>
          <GraphCanvas graph={draft} selected={selected} onSelect={setSelected} fit={fit} />
        </div>
        <Legend />
      </section>

      <aside className="insp scroll" aria-label="Card inspector">
        {node ? (
          <NodeInspector
            key={node.id}
            graph={draft}
            node={node}
            onRevise={(text) => {
              if (node.kind === "end") {
                setConfirmEnd({ text });
                return;
              }
              tryApply((g) => revisingNode(g, node.id, text));
            }}
            onField={(field, value) => apply((g) => ({ ...g, nodes: g.nodes.map((n) => (n.id === node.id ? { ...n, [field]: value } : n)) }))}
            onParent={(parent) =>
              tryApply((g) => {
                const next = {
                  ...g,
                  nodes: g.nodes.map((n) => {
                    if (n.id !== node.id) return n;
                    const { parent: _old, ...rest } = n;
                    return parent ? { ...rest, parent } : rest;
                  }),
                };
                validate(next);
                return next;
              })
            }
            onRemove={() => {
              if (tryApply((g) => removeNode(g, node.id))) setSelected(undefined);
            }}
            onLink={(to, condition) => tryApply((g) => addingEdge(g, node.id, to, condition))}
            onUnlink={(edgeId) => tryApply((g) => removingEdge(g, edgeId))}
          />
        ) : (
          <div className="body">
            <h3 style={{ margin: 0, fontSize: 14 }}>Plan</h3>
            <p className="muted" style={{ margin: 0 }}>
              Select a card to edit it. The start captures what is true now; steps can be split, nested and linked; the evaluation checks the work
              independently; the end condition is protected.
            </p>
            <AddStep onAdd={(text) => tryApply((g) => addingStep(g, text))} />
            <div className="kv mono" style={{ fontSize: 12 }}>
              <dt>Cards</dt>
              <dd>{draft.nodes.length} / 32</dd>
              <dt>Links</dt>
              <dd>{draft.edges.length} / 128</dd>
              <dt>Plan id</dt>
              <dd>{draft.id}</dd>
            </div>
            <button
              className="btn sm ghost"
              onClick={() => void navigator.clipboard?.writeText(JSON.stringify(JSON.parse(encodeGraph(draft)), null, 2))}
            >
              Copy plan JSON
            </button>
            <button
              className="btn sm danger"
              disabled={graphs.length <= 1}
              onClick={() => {
                if (!window.confirm(`Delete the plan "${saved.title}"? This cannot be undone.`)) return;
                setGraphs((gs) => gs.filter((g) => g.id !== saved.id));
                const next = graphs.find((g) => g.id !== saved.id);
                if (next) onSelectGraph(next.id);
              }}
            >
              Delete plan
            </button>
          </div>
        )}
      </aside>

      {confirmEnd && (
        <Dialog
          title="Change the protected end condition?"
          onClose={() => setConfirmEnd(null)}
          footer={
            <>
              <button className="btn" onClick={() => setConfirmEnd(null)}>
                Keep the current end
              </button>
              <button
                className="btn primary"
                onClick={() => {
                  tryApply((g) => revisingNode(g, node!.id, confirmEnd.text, true));
                  setConfirmEnd(null);
                }}
              >
                Change it
              </button>
            </>
          }
        >
          <p style={{ margin: 0 }}>The end condition is what the evaluation checks the work against. Agents can never change it; only you can.</p>
          <div className="label">New end condition</div>
          <div className="exact">{confirmEnd.text}</div>
        </Dialog>
      )}

      {importing && (
        <ImportDialog
          onClose={() => setImporting(false)}
          onImport={(g) => {
            if (graphs.some((x) => x.id === g.id)) throw new Error("A plan with this id is already here.");
            setGraphs((gs) => [...gs, g]);
            onSelectGraph(g.id);
            setImporting(false);
          }}
        />
      )}
    </div>
  );
}

function NodeInspector(props: {
  graph: GoalGraph;
  node: GraphNode;
  onRevise(text: string): void;
  onField(field: "role" | "state", value: string): void;
  onParent(parent: string | undefined): void;
  onRemove(): void;
  onLink(to: string, condition: GraphCondition): void;
  onUnlink(edgeId: string): void;
}) {
  const { graph, node } = props;
  const [text, setText] = useState(instructionOf(node));
  const [linkTo, setLinkTo] = useState("");
  const [linkCond, setLinkCond] = useState<GraphCondition>("advance");
  const label = node.kind === "start" ? "What is true now" : node.kind === "end" ? "Done when" : node.role === "evaluator" ? "How it is checked" : "Instruction";
  const outgoing = graph.edges.filter((e) => e.from === node.id);
  const incoming = graph.edges.filter((e) => e.to === node.id);
  const title = (id: string) => graph.nodes.find((n) => n.id === id)?.title ?? "?";
  const parents = graph.nodes.filter((n) => n.kind === "middle" && n.id !== node.id);

  return (
    <div className="body">
      <div className="row">
        <span className="chip">{node.kind === "middle" ? (node.role === "evaluator" ? "Evaluation" : "Step") : node.kind === "start" ? "Start" : "End"}</span>
        <strong className="grow" style={{ overflow: "hidden", textOverflow: "ellipsis" }}>
          {node.title}
        </strong>
      </div>
      {node.kind === "end" && (
        <div className="lock" role="note">
          Protected. Changing it needs your confirmation.
        </div>
      )}
      <div className="field">
        <label htmlFor="ins">{label}</label>
        <textarea id="ins" className="textarea" rows={6} value={text} onChange={(e) => setText(e.target.value)} />
        <div className="row">
          <span className="faint" style={{ fontSize: 12 }}>
            {Array.from(text).length} / 8000
          </span>
          <span className="grow" />
          <button className="btn sm" disabled={text.trim() === instructionOf(node).trim()} onClick={() => props.onRevise(text)}>
            Apply
          </button>
        </div>
      </div>
      <div className="row">
        <div className="field grow">
          <label>Role</label>
          <select className="select" aria-label="Role" value={node.role} disabled={node.kind !== "middle"} onChange={(e) => props.onField("role", e.target.value)}>
            {ROLES.map((r) => (
              <option key={r}>{r}</option>
            ))}
          </select>
        </div>
        <div className="field grow">
          <label>State</label>
          <select className="select" aria-label="State" value={node.state} onChange={(e) => props.onField("state", e.target.value)}>
            {STATES.map((s) => (
              <option key={s}>{s}</option>
            ))}
          </select>
        </div>
      </div>
      {node.kind === "middle" && (
        <div className="field">
          <label>Nested under</label>
          <select className="select" aria-label="Nested under" value={node.parent ?? ""} onChange={(e) => props.onParent(e.target.value || undefined)}>
            <option value="">Top level</option>
            {parents.map((p) => (
              <option key={p.id} value={p.id}>
                {p.title}
              </option>
            ))}
          </select>
        </div>
      )}
      <div className="field">
        <label>Links out</label>
        {outgoing.length === 0 && <span className="faint">None</span>}
        {outgoing.map((e) => (
          <div className="row" key={e.id} style={{ fontSize: 13 }}>
            <span style={{ color: CONDITION_STYLE[e.condition].color, minWidth: 82 }}>{CONDITION_STYLE[e.condition].label}</span>
            <span className="grow">→ {title(e.to)}</span>
            <button className="btn sm ghost" aria-label={`Remove link to ${title(e.to)}`} onClick={() => props.onUnlink(e.id)}>
              Remove
            </button>
          </div>
        ))}
        <div className="row">
          <select className="select" aria-label="Link condition" value={linkCond} onChange={(e) => setLinkCond(e.target.value as GraphCondition)} style={{ width: 120 }}>
            {CONDITIONS.map((c) => (
              <option key={c} value={c}>
                {CONDITION_STYLE[c].label}
              </option>
            ))}
          </select>
          <select className="select grow" aria-label="Link target" value={linkTo} onChange={(e) => setLinkTo(e.target.value)}>
            <option value="">Link to…</option>
            {graph.nodes.map((n) => (
              <option key={n.id} value={n.id}>
                {n.title}
              </option>
            ))}
          </select>
          <button className="btn sm" disabled={!linkTo} onClick={() => props.onLink(linkTo, linkCond)}>
            Add
          </button>
        </div>
      </div>
      <div className="field">
        <label>Links in</label>
        {incoming.length === 0 && <span className="faint">None</span>}
        {incoming.map((e) => (
          <div key={e.id} style={{ fontSize: 13 }}>
            <span style={{ color: CONDITION_STYLE[e.condition].color }}>{CONDITION_STYLE[e.condition].label}</span> from {title(e.from)}
          </div>
        ))}
      </div>
      {node.kind === "middle" && (
        <button className="btn sm danger" onClick={props.onRemove}>
          Remove card
        </button>
      )}
    </div>
  );
}

function AddStep({ onAdd }: { onAdd(text: string): unknown }) {
  const [text, setText] = useState("");
  return (
    <div className="field">
      <label htmlFor="addstep">Add a step before the evaluation</label>
      <textarea id="addstep" className="textarea" rows={3} value={text} onChange={(e) => setText(e.target.value)} />
      <button
        className="btn sm"
        disabled={!text.trim()}
        onClick={() => {
          if (onAdd(text)) setText("");
        }}
      >
        Add step
      </button>
    </div>
  );
}

function ImportDialog({ onClose, onImport }: { onClose(): void; onImport(g: GoalGraph): void }) {
  const [text, setText] = useState("");
  const [error, setError] = useState<string | undefined>();
  return (
    <Dialog
      title="Import a plan"
      onClose={onClose}
      footer={
        <>
          <button className="btn" onClick={onClose}>
            Cancel
          </button>
          <button
            className="btn primary"
            disabled={!text.trim()}
            onClick={() => {
              try {
                onImport(decodeGraph(JSON.parse(text)));
              } catch (e) {
                setError(e instanceof Error ? e.message : String(e));
              }
            }}
          >
            Import
          </button>
        </>
      }
    >
      <p className="muted" style={{ margin: 0 }}>
        Paste plan JSON exported from NetRunner on the phone or the desktop. It is checked against the shared plan contract; an invalid plan is refused,
        not repaired.
      </p>
      <textarea className="textarea mono" rows={10} value={text} onChange={(e) => setText(e.target.value)} aria-label="Plan JSON" />
      {error && (
        <div className="lock" role="alert">
          {error}
        </div>
      )}
    </Dialog>
  );
}
