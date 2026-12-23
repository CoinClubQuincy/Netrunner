import { useEffect, useRef, useState } from "react";
import { newTurnId, nowIso, useApp, type Gateway } from "../lib/state";
import {
  WORK_MODES,
  appendTurn,
  requiresApproval,
  roleLabel,
  sessionTurnRequest,
  type AgentSession,
  type GatewayChatRequest,
  type RunRole,
  type WorkMode,
} from "../contracts/session";
import { GraphCanvas } from "../components/GraphCanvas";
import { Dialog, relativeTime } from "../components/ui";
import { StellaChat } from "./StellaChat";
import type { ModelInfo } from "../lib/backend";

interface PaneState {
  key: string;
  sessionId?: string;
  view: "terminal" | "map";
}

interface Props {
  onOpenPlan(graphId: string): void;
}

const MAX_PANES = 4;

/**
 * Two to four independent agent sessions side by side, next to the shared Stella conversation.
 * Each pane shows its session's actual transcript or its plan; switching does not reset either.
 */
export function MultiTerminal({ onOpenPlan }: Props) {
  const { sessions, graphs, setSessions, settings } = useApp();
  const [side, setSide] = useState<"directory" | "stella">("directory");
  const [panes, setPanes] = useState<PaneState[]>(() => {
    const first = sessions.slice(0, 2).map((s) => ({ key: newTurnId(), sessionId: s.id, view: "terminal" as const }));
    return first.length > 0 ? first : [{ key: newTurnId(), view: "terminal" }];
  });
  const [creating, setCreating] = useState<string | null>(null); // pane key that asked for a new session

  function focus(sessionId: string) {
    setPanes((ps) => {
      if (ps.some((p) => p.sessionId === sessionId)) return ps;
      const empty = ps.findIndex((p) => !p.sessionId);
      if (empty >= 0) return ps.map((p, i) => (i === empty ? { ...p, sessionId } : p));
      if (ps.length < MAX_PANES) return [...ps, { key: newTurnId(), sessionId, view: "terminal" }];
      return ps.map((p, i) => (i === ps.length - 1 ? { ...p, sessionId } : p));
    });
  }

  return (
    <div className="mt">
      <aside className="side" aria-label="Shared conversation and directory">
        <div className="row" style={{ padding: 10, borderBottom: "1px solid var(--border)" }}>
          <div className="seg" role="group" aria-label="Side panel">
            <button aria-pressed={side === "directory"} onClick={() => setSide("directory")}>
              Directory
            </button>
            <button aria-pressed={side === "stella"} onClick={() => setSide("stella")}>
              Stella
            </button>
          </div>
          <span className="grow" />
          <button className="btn sm" disabled={panes.length >= MAX_PANES} onClick={() => setPanes((ps) => [...ps, { key: newTurnId(), view: "terminal" }])}>
            Add pane
          </button>
        </div>
        {side === "stella" ? (
          <StellaChat compact onOpenPlan={onOpenPlan} />
        ) : (
          <div className="scroll" style={{ flex: 1 }}>
            <div className="sec">
              Sessions
              <button className="btn sm" onClick={() => setCreating("side")}>
                New
              </button>
            </div>
            <div className="list">
              {sessions.length === 0 && <span className="faint" style={{ padding: "4px 9px", fontSize: 12.5 }}>No sessions yet.</span>}
              {sessions.map((s) => (
                <button key={s.id} aria-pressed={panes.some((p) => p.sessionId === s.id)} onClick={() => focus(s.id)}>
                  <span className="t">{s.title}</span>
                  <span className="m">
                    {[roleLabel(s), s.gatewayName, relativeTime(s.turns[s.turns.length - 1]?.at ?? s.createdAt)].filter(Boolean).join(" · ")}
                  </span>
                </button>
              ))}
            </div>
            <div className="sec">Projects</div>
            <div className="list">
              {graphs.map((g) => {
                const count = sessions.filter((s) => s.projectId === g.id).length;
                return (
                  <button key={g.id} onClick={() => onOpenPlan(g.id)}>
                    <span className="t">{g.title}</span>
                    <span className="m">
                      {g.nodes.length} cards · {count} session{count === 1 ? "" : "s"}
                    </span>
                  </button>
                );
              })}
            </div>
          </div>
        )}
      </aside>

      <div className="panes">
        {panes.map((p) => (
          <Pane
            key={p.key}
            pane={p}
            canClose={panes.length > 1}
            onChange={(next) => setPanes((ps) => ps.map((x) => (x.key === p.key ? next : x)))}
            onClose={() => setPanes((ps) => ps.filter((x) => x.key !== p.key))}
            onNewSession={() => setCreating(p.key)}
            onOpenPlan={onOpenPlan}
          />
        ))}
      </div>

      {creating && (
        <NewSessionDialog
          gateways={settings.gateways}
          onClose={() => setCreating(null)}
          onCreate={(s) => {
            setSessions((ss) => [s, ...ss]);
            if (creating === "side") focus(s.id);
            else setPanes((ps) => ps.map((x) => (x.key === creating ? { ...x, sessionId: s.id } : x)));
            setCreating(null);
          }}
        />
      )}
    </div>
  );
}

function Pane(props: {
  pane: PaneState;
  canClose: boolean;
  onChange(p: PaneState): void;
  onClose(): void;
  onNewSession(): void;
  onOpenPlan(id: string): void;
}) {
  const { pane } = props;
  const { sessions, graphs, setSessions, settings, backend } = useApp();
  const session = sessions.find((s) => s.id === pane.sessionId);
  const graph = graphs.find((g) => g.id === session?.projectId);
  const gateway = settings.gateways.find((g) => g.id === session?.gatewayId);
  const [prompt, setPrompt] = useState("");
  const [mode, setMode] = useState<WorkMode>("plan");
  const [ops, setOps] = useState("");
  const [pending, setPending] = useState<GatewayChatRequest | null>(null);
  const [error, setError] = useState<string | undefined>();
  const [stream, setStream] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const termRef = useRef<HTMLDivElement>(null);
  const last = session?.turns[session.turns.length - 1];

  useEffect(() => {
    const el = termRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [session?.turns.length, last?.text, pane.view]);

  const update = (f: (s: AgentSession) => AgentSession) => setSessions((ss) => ss.map((s) => (s.id === session?.id ? f(s) : s)));

  function prepare() {
    if (!session) return;
    try {
      const operations = ops
        .split(",")
        .map((o) => o.trim())
        .filter(Boolean);
      const body = sessionTurnRequest(session, prompt, mode, operations);
      setError(undefined);
      if (requiresApproval(mode, operations)) setPending(body);
      else void dispatch(body);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }

  async function dispatch(body: GatewayChatRequest) {
    if (!session || !backend) return;
    if (!gateway) {
      setError("This session's Mac is no longer paired. Pair it again in Connections.");
      return;
    }
    setPending(null);
    setPrompt("");
    setBusy(true);
    const text = body.messages[0]!.content;
    update((s) => appendTurn(appendTurn(s, { role: "owner", text, at: nowIso(), mode: body.netrunner_mode }), { role: "agent", text: "", at: nowIso() }));
    const patchLast = (f: (t: string) => string) =>
      update((s) => {
        const turns = [...s.turns];
        const i = turns.length - 1;
        if (i >= 0 && turns[i]!.role === "agent") turns[i] = { ...turns[i]!, text: f(turns[i]!.text) };
        return { ...s, turns };
      });
    try {
      const id = await backend.chatStart({ kind: "gateway", base: gateway.origin, gateway_id: gateway.id }, body, {
        onDelta: (d) => patchLast((t) => t + d),
        onDone: () => {
          setBusy(false);
          setStream(null);
        },
        onError: (m) => {
          patchLast((t) => (t ? t + "\n" : "") + "[error] " + m);
          setBusy(false);
          setStream(null);
        },
      });
      setStream(id);
    } catch (e) {
      patchLast(() => "[error] " + (e instanceof Error ? e.message : String(e)));
      setBusy(false);
    }
  }

  async function stop() {
    if (stream && backend) await backend.chatCancel(stream);
    update((s) => appendTurn(s, { role: "system", text: "Stopped by the owner.", at: nowIso() }));
    setStream(null);
    setBusy(false);
  }

  return (
    <section className="pane" aria-label={session ? `Session ${session.title}` : "Empty pane"}>
      <header className="pane-h">
        <select
          className="select"
          style={{ width: "auto", maxWidth: 200, height: 28 }}
          aria-label="Session in this pane"
          value={pane.sessionId ?? ""}
          onChange={(e) => props.onChange({ ...pane, sessionId: e.target.value || undefined })}
        >
          <option value="">Choose a session…</option>
          {sessions.map((s) => (
            <option key={s.id} value={s.id}>
              {s.title}
            </option>
          ))}
        </select>
        {session && roleLabel(session) && <span className="chip">{roleLabel(session)}</span>}
        <span className="grow" />
        <div className="seg" role="group" aria-label="Pane view">
          <button aria-pressed={pane.view === "terminal"} onClick={() => props.onChange({ ...pane, view: "terminal" })}>
            Terminal
          </button>
          <button aria-pressed={pane.view === "map"} onClick={() => props.onChange({ ...pane, view: "map" })}>
            Map
          </button>
        </div>
        {props.canClose && (
          <button className="btn sm ghost" aria-label="Close pane" onClick={props.onClose}>
            ✕
          </button>
        )}
      </header>

      {!session ? (
        <div className="empty">
          <h2>No session in this pane</h2>
          <p>Choose a session above, or start a new Claude Code session on your paired Mac.</p>
          <button className="btn primary" onClick={props.onNewSession}>
            New session
          </button>
        </div>
      ) : pane.view === "map" ? (
        <div className="canvas scroll" style={{ flex: 1 }}>
          {graph ? (
            <>
              <div className="row" style={{ padding: 10 }}>
                <strong className="grow">{graph.title}</strong>
                <button className="btn sm" onClick={() => props.onOpenPlan(graph.id)}>
                  Edit in Cyberdeck Map
                </button>
              </div>
              <GraphCanvas graph={graph} compact />
            </>
          ) : (
            <div className="empty">
              <h2>No plan linked</h2>
              <p>This session was started without a plan. Link sessions to plans when you create them.</p>
            </div>
          )}
        </div>
      ) : (
        <>
          <div className="term scroll" ref={termRef} role="log" aria-label="Transcript">
            <div className="line ts">
              {session.gatewayName} · {session.model} · {session.workdir ?? "gateway scratch directory"} · session {session.id.slice(0, 8).toLowerCase()}
            </div>
            {session.turns.length === 0 && <div className="line ts">No turns yet. Plan mode is read-only; build and commands need your approval.</div>}
            {session.turns.map((t, i) => (
              <div key={i} className={`line ${t.role === "owner" ? "owner" : t.role === "system" ? "sys" : ""}`}>
                {t.role === "owner" ? `\n› [${t.mode ?? "plan"}] ${t.text}` : t.role === "system" ? `— ${t.text}` : t.text || (busy && i === session.turns.length - 1 ? "…" : "")}
              </div>
            ))}
          </div>
          <div className="pane-f">
            {error && (
              <div className="lock" role="alert">
                {error}
              </div>
            )}
            <textarea
              className="textarea"
              aria-label="Instruction for this session"
              placeholder="Instruction for this session"
              value={prompt}
              onChange={(e) => setPrompt(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
                  e.preventDefault();
                  prepare();
                }
              }}
            />
            <div className="row">
              <div className="seg" role="group" aria-label="Work mode">
                {WORK_MODES.map((m) => (
                  <button key={m} aria-pressed={mode === m} onClick={() => setMode(m)}>
                    {m}
                  </button>
                ))}
              </div>
              {mode !== "plan" && (
                <input
                  className="input mono"
                  style={{ height: 28 }}
                  placeholder="commands, e.g. swift test"
                  aria-label="Commands requested for this turn"
                  value={ops}
                  onChange={(e) => setOps(e.target.value)}
                />
              )}
              <span className="grow" />
              {busy ? (
                <button className="btn sm" onClick={() => void stop()}>
                  Stop
                </button>
              ) : (
                <button className="btn sm primary" disabled={!prompt.trim()} onClick={prepare}>
                  {requiresApproval(mode, ops.trim() ? [ops] : []) ? "Review" : "Send"}
                </button>
              )}
            </div>
          </div>
        </>
      )}

      {pending && session && (
        <Dialog
          title="Approve this exact request"
          onClose={() => setPending(null)}
          footer={
            <>
              <button className="btn" onClick={() => setPending(null)}>
                Do not send
              </button>
              <button className="btn primary" onClick={() => void dispatch(pending)}>
                Approve and send
              </button>
            </>
          }
        >
          <p style={{ margin: 0 }}>
            {pending.netrunner_mode === "build"
              ? "Build mode can edit files inside a workspace you registered for Build on the Mac, and run only the commands its gateway permits. It never pushes, deploys or publishes."
              : "This turn asks the Mac to run commands. The gateway runs only those on its own permitted list."}
          </p>
          <div className="kv">
            <dt>Mac</dt>
            <dd>{session.gatewayName}</dd>
            <dt>Session</dt>
            <dd className="mono">{pending.netrunner_session}</dd>
            <dt>Workspace</dt>
            <dd className="mono">{pending.netrunner_workdir ?? "gateway scratch directory"}</dd>
            <dt>Mode</dt>
            <dd>{pending.netrunner_mode}</dd>
            <dt>Commands</dt>
            <dd className="mono">{pending.netrunner_operations?.join(", ") ?? "none"}</dd>
          </div>
          <div className="label">Exact request body</div>
          <div className="exact">{JSON.stringify(pending, null, 2)}</div>
          <p className="faint" style={{ margin: 0, fontSize: 12 }}>
            Approval covers this body only. Any change needs a new approval.
          </p>
        </Dialog>
      )}
    </section>
  );
}

function NewSessionDialog({ gateways, onClose, onCreate }: { gateways: Gateway[]; onClose(): void; onCreate(s: AgentSession): void }) {
  const { graphs, backend } = useApp();
  const [gatewayId, setGatewayId] = useState(gateways[0]?.id ?? "");
  const [models, setModels] = useState<ModelInfo[] | null>(null);
  const [model, setModel] = useState("");
  const [title, setTitle] = useState("");
  const [workdir, setWorkdir] = useState("");
  const [projectId, setProjectId] = useState("");
  const [role, setRole] = useState<RunRole | "">("");
  const [error, setError] = useState<string | undefined>();
  const gw = gateways.find((g) => g.id === gatewayId);

  useEffect(() => {
    if (!gw || !backend) return;
    setModels(null);
    backend
      .gatewayModels(gw.origin, gw.id)
      .then((m) => {
        setModels(m);
        const claude = m.find((x) => x.id.startsWith("claude/"));
        setModel((claude ?? m[0])?.id ?? "");
      })
      .catch((e: unknown) => setError(e instanceof Error ? e.message : String(e)));
  }, [gw, backend]);

  if (gateways.length === 0) {
    return (
      <Dialog title="New session" onClose={onClose} footer={<button className="btn" onClick={onClose}>Close</button>}>
        <p style={{ margin: 0 }}>Sessions run on a Mac running NetRunner Gateway. Pair one in Connections first.</p>
      </Dialog>
    );
  }

  return (
    <Dialog
      title="New session"
      onClose={onClose}
      footer={
        <>
          <button className="btn" onClick={onClose}>
            Cancel
          </button>
          <button
            className="btn primary"
            disabled={!gw || !model || !title.trim()}
            onClick={() =>
              onCreate({
                id: crypto.randomUUID().toUpperCase(),
                model,
                gatewayId: gw!.id,
                gatewayName: gw!.name,
                title: title.trim().slice(0, 60),
                workdir: workdir.trim() || undefined,
                turns: [],
                createdAt: nowIso(),
                projectId: projectId || undefined,
                role: role || undefined,
              })
            }
          >
            Create
          </button>
        </>
      }
    >
      <div className="field">
        <label>Mac</label>
        <select className="select" aria-label="Mac" value={gatewayId} onChange={(e) => setGatewayId(e.target.value)}>
          {gateways.map((g) => (
            <option key={g.id} value={g.id}>
              {g.name}
            </option>
          ))}
        </select>
      </div>
      <div className="field">
        <label>Model</label>
        <select className="select" aria-label="Model" value={model} onChange={(e) => setModel(e.target.value)} disabled={!models}>
          {!models && <option>Loading models…</option>}
          {models?.map((m) => (
            <option key={m.id} value={m.id}>
              {m.display_name ? `${m.display_name} (${m.id})` : m.id}
            </option>
          ))}
        </select>
        <span className="faint" style={{ fontSize: 12 }}>
          Persistent sessions need the Claude Code provider (claude/…). Other models answer each turn without memory.
        </span>
      </div>
      <div className="field">
        <label>Title</label>
        <input className="input" aria-label="Title" value={title} maxLength={60} onChange={(e) => setTitle(e.target.value)} />
      </div>
      <div className="field">
        <label>Workspace on the Mac (optional)</label>
        <input className="input mono" aria-label="Workspace on the Mac" placeholder="/Users/you/code/project" value={workdir} onChange={(e) => setWorkdir(e.target.value)} />
        <span className="faint" style={{ fontSize: 12 }}>
          Must be inside a folder you allowed in NetRunner Gateway; otherwise the session runs in a scratch directory.
        </span>
      </div>
      <div className="row">
        <div className="field grow">
          <label>Plan</label>
          <select className="select" aria-label="Plan" value={projectId} onChange={(e) => setProjectId(e.target.value)}>
            <option value="">None</option>
            {graphs.map((g) => (
              <option key={g.id} value={g.id}>
                {g.title}
              </option>
            ))}
          </select>
        </div>
        <div className="field grow">
          <label>Role</label>
          <select className="select" aria-label="Role" value={role} onChange={(e) => setRole(e.target.value as RunRole | "")}>
            <option value="">None</option>
            <option value="executor">Build (executor)</option>
            <option value="evaluator">Evaluation (evaluator)</option>
          </select>
        </div>
      </div>
      {error && (
        <div className="lock" role="alert">
          {error}
        </div>
      )}
    </Dialog>
  );
}
