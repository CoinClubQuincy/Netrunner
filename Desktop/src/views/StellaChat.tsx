import { useCallback, useEffect, useRef, useState } from "react";
import { newTurnId, nowIso, useApp, type ChatTurn, type Widget } from "../lib/state";
import { planRequest, stellaMessages, stellaRoute } from "../lib/stella";
import { spokenGraph, spokenSteps, InvalidGraph } from "../contracts/graph";
import { arcPath } from "../contracts/arc";
import { relativeTime } from "../components/ui";

interface Props {
  compact?: boolean;
  onOpenPlan?(graphId: string): void;
  onNavigate?(view: "connections"): void;
}

/** The shared Stella conversation. The same component is the main view and the Multi-Terminal side panel. */
export function StellaChat({ compact, onOpenPlan, onNavigate }: Props) {
  const app = useApp();
  const { conversation, settings, backend } = app;
  const [draft, setDraft] = useState("");
  const [streaming, setStreaming] = useState<{ streamId?: string; turnId: string } | null>(null);
  const logRef = useRef<HTMLDivElement>(null);
  const route = stellaRoute(settings);

  useEffect(() => {
    const el = logRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [conversation.turns.length, conversation.turns[conversation.turns.length - 1]?.text]);

  const append = useCallback((turn: ChatTurn) => app.setConversation((c) => ({ turns: [...c.turns, turn] })), [app]);
  const patch = useCallback(
    (id: string, f: (t: ChatTurn) => ChatTurn) => app.setConversation((c) => ({ turns: c.turns.map((t) => (t.id === id ? f(t) : t)) })),
    [app],
  );
  const note = (text: string, widget?: Widget) => append({ id: newTurnId(), role: "system", text, at: nowIso(), widget });

  async function send() {
    const text = draft.trim();
    if (!text || streaming || !backend) return;
    setDraft("");
    const owner: ChatTurn = { id: newTurnId(), role: "owner", text, at: nowIso() };
    append(owner);

    const plan = planRequest(text);
    if (plan) {
      draftPlan(plan.title, plan.steps, plan.doneWhen);
      return;
    }
    if ("problem" in route) {
      note(route.problem, { kind: "notice", tone: "warning", text: route.problem });
      return;
    }
    const reply: ChatTurn = { id: newTurnId(), role: "stella", text: "", at: nowIso(), source: route.label };
    append(reply);
    setStreaming({ turnId: reply.id });
    const messages = stellaMessages([...conversation.turns, owner]);
    try {
      const streamId = await backend.chatStart(
        route.target,
        { model: route.model, stream: true, messages },
        {
          onDelta: (d) => patch(reply.id, (t) => ({ ...t, text: t.text + d })),
          onDone: () => setStreaming(null),
          onError: (message) => {
            patch(reply.id, (t) => ({ ...t, text: t.text || message, failed: !t.text }));
            setStreaming(null);
          },
        },
      );
      setStreaming((s) => (s && s.turnId === reply.id ? { ...s, streamId } : s));
    } catch (e) {
      patch(reply.id, (t) => ({ ...t, text: e instanceof Error ? e.message : String(e), failed: true }));
      setStreaming(null);
    }
  }

  async function stop() {
    if (streaming?.streamId && backend) await backend.chatCancel(streaming.streamId);
    if (streaming) patch(streaming.turnId, (t) => ({ ...t, text: t.text + (t.text ? "\n\n" : "") + "[stopped]" }));
    setStreaming(null);
  }

  function draftPlan(title: string, stepsText: string, doneWhen: string) {
    const steps = spokenSteps(stepsText);
    if (!doneWhen) {
      note("Say when the plan is done, for example: plan: audit the API, then fix the failing tests, done when CI is green.");
      return;
    }
    try {
      const g = spokenGraph({ title, start: "", steps, evaluation: "", doneWhen });
      app.setGraphs((gs) => [...gs, g]);
      note(`Drafted a plan with ${steps.length} step${steps.length === 1 ? "" : "s"}. It is a local draft: nothing runs until you send work from Multi-Terminal.`, {
        kind: "plan",
        graphId: g.id,
        title: g.title,
      });
    } catch (e) {
      note(e instanceof InvalidGraph ? "That plan would be invalid (1–12 steps, and an end condition)." : String(e));
    }
  }

  async function arcStatus() {
    if (!backend) return;
    if (!settings.arc.enabled || !settings.arc.endpoint) {
      note("ARC is off. Turn it on in Connections to read its status here.");
      return;
    }
    try {
      const payload = await backend.arcGet(settings.arc.endpoint, arcPath({ kind: "status" }));
      note("ARC status", { kind: "arc", capability: "system.status", payload: payload.result ?? payload, at: nowIso() });
    } catch (e) {
      note(`ARC: ${e instanceof Error ? e.message : String(e)}`, { kind: "notice", tone: "warning", text: String(e) });
    }
  }

  const lastOwner = [...conversation.turns].reverse().find((t) => t.role === "owner");
  const turns = conversation.turns;

  return (
    <section className={`chat${compact ? " compact" : ""}`} aria-label="Stella conversation">
      <div className="log scroll" ref={logRef} aria-live="polite">
        <div className="col">
          {!compact && <Briefing />}
          {turns.length === 0 && (
            <div className="empty" style={{ margin: "24px auto" }}>
              <h2>Talk to Stella</h2>
              <p>
                Ask anything, or dictate a plan: <span className="mono">plan: audit the API, then fix the failing tests, done when CI is green</span>.
              </p>
            </div>
          )}
          {turns.map((t) => (
            <Message key={t.id} turn={t} live={streaming?.turnId === t.id} onOpenPlan={onOpenPlan} />
          ))}
        </div>
      </div>
      <div className="composer">
        <div className="col">
          <div className="box">
            <textarea
              aria-label="Message Stella"
              placeholder={"problem" in route ? route.problem : `Message Stella · ${route.label}`}
              value={draft}
              rows={1}
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
                  e.preventDefault();
                  void send();
                }
              }}
            />
            {streaming ? (
              <button className="btn" onClick={() => void stop()}>
                Stop
              </button>
            ) : (
              <button className="btn primary" disabled={!draft.trim()} onClick={() => void send()}>
                Send
              </button>
            )}
          </div>
          <div className="tools">
            <button className="btn sm" onClick={() => setDraft((d) => (d.startsWith("plan:") ? d : "plan: " + d))} title="Turn this message into a local plan draft">
              Draft plan
            </button>
            <button className="btn sm" onClick={() => void arcStatus()} title="Read ARC's status (read-only)">
              ARC status
            </button>
            {lastOwner && !compact && (
              <button className="btn sm ghost" onClick={() => setDraft(lastOwner.text)}>
                Repeat last
              </button>
            )}
            {"problem" in route && onNavigate && (
              <button className="btn sm ghost" onClick={() => onNavigate("connections")}>
                Set up a model
              </button>
            )}
            <span className="hint">Enter to send · Shift+Enter for a new line</span>
          </div>
        </div>
      </div>
    </section>
  );
}

function Message({ turn, live, onOpenPlan }: { turn: ChatTurn; live: boolean; onOpenPlan?(id: string): void }) {
  const who = turn.role === "owner" ? "You" : turn.role === "stella" ? "Stella" : "NetRunner";
  return (
    <article className={`msg ${turn.role}${turn.failed ? " failed" : ""}`}>
      <div className="who">
        <strong>{who}</strong>
        {turn.source && <span className="faint">{turn.source}</span>}
        <span className="faint">{relativeTime(turn.at)}</span>
      </div>
      {turn.text && (
        <div className="body">
          {turn.text}
          {live && <span className="caret" aria-hidden="true" />}
        </div>
      )}
      {!turn.text && live && (
        <div className="body faint">
          Thinking<span className="caret" aria-hidden="true" />
        </div>
      )}
      {turn.widget && <WidgetView widget={turn.widget} onOpenPlan={onOpenPlan} />}
    </article>
  );
}

function WidgetView({ widget, onOpenPlan }: { widget: Widget; onOpenPlan?(id: string): void }) {
  switch (widget.kind) {
    case "plan":
      return (
        <div className="widget row">
          <span className="chip">Plan draft</span>
          <strong className="grow">{widget.title}</strong>
          {onOpenPlan && (
            <button className="btn sm" onClick={() => onOpenPlan(widget.graphId)}>
              Open in Cyberdeck Map
            </button>
          )}
        </div>
      );
    case "arc":
      return (
        <div className="widget">
          <div className="row">
            <span className="chip ok">ARC · read-only</span>
            <span className="mono">{widget.capability}</span>
            <span className="faint">{relativeTime(widget.at)}</span>
          </div>
          <pre className="mono">{JSON.stringify(widget.payload, null, 2)}</pre>
        </div>
      );
    case "notice":
      // The system turn's own text already says it; the widget only marks its tone.
      return null;
  }
}

function Briefing() {
  const { settings, graphs, sessions, backend } = useApp();
  const route = stellaRoute(settings);
  const lastSessionTurn = sessions
    .flatMap((s) => s.turns)
    .map((t) => t.at)
    .sort()
    .pop();
  const blocked = graphs.flatMap((g) => g.nodes).filter((n) => n.state === "blocked").length;
  return (
    <div className="card briefing" aria-label="Briefing">
      <div>
        <div className="k">Stella</div>
        <div className="v">{"problem" in route ? "Not set up" : "Ready"}</div>
        <div className="s">{"problem" in route ? "Choose a model in Connections" : route.label}</div>
      </div>
      <div>
        <div className="k">Plans</div>
        <div className="v">{graphs.length}</div>
        <div className="s">{blocked > 0 ? `${blocked} blocked card${blocked === 1 ? "" : "s"}` : "No blocked cards"}</div>
      </div>
      <div>
        <div className="k">Sessions</div>
        <div className="v">{sessions.length}</div>
        <div className="s">Last activity {relativeTime(lastSessionTurn)}</div>
      </div>
      <div>
        <div className="k">Connections</div>
        <div className="v">
          {settings.gateways.length} Mac{settings.gateways.length === 1 ? "" : "s"} · ARC {settings.arc.enabled ? "on" : "off"}
        </div>
        <div className="s">{backend?.mode === "demo" ? "Browser preview: demo data" : "Local only until you connect"}</div>
      </div>
    </div>
  );
}
