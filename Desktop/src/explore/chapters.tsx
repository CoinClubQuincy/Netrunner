import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { GraphCanvas, Legend } from "../components/GraphCanvas";
import { arcEndpointProblem } from "../contracts/arc";
import type { WorkMode } from "../contracts/session";
import {
  AFTER_APPROVAL,
  ARCHITECTURE,
  CAPABILITIES,
  DEVICES,
  ENVIRONMENTS,
  EVIDENCE,
  FORBIDDEN_EXAMPLES,
  MODEL_SOURCES,
  PRINCIPLES,
  PRIVACY_LINKS,
  PRIVACY_NODES,
  STELLA_SCRIPT,
  TERMINAL_SCRIPTS,
  THREE_WAYS,
  VOCABULARY,
  VOICE_UTTERANCE,
  WORKFLOWS,
  layers,
  type DiagramNode,
  type EnvironmentId,
  type Evidence,
  type ModelSource,
  type ScriptLine,
  type Visual,
} from "./content";
import { T, Text, noteFor, useExplore } from "./context";
import { Diagram, linkKey } from "./Diagram";
import { checkTurn, frameAt, planRunFrames, samplePlan, simulatedSession, transcriptAt } from "./simulation";

/* ---- small pieces ------------------------------------------------------------------------- */

export function EvidenceChips({ evidence }: { evidence: Evidence[] }) {
  return (
    <span className="x-evidence">
      {evidence.map((e) => (
        <span key={e} className={`x-ev ev-${e}`} title={EVIDENCE[e].meaning}>
          {EVIDENCE[e].label}
        </span>
      ))}
    </span>
  );
}

function SimTag({ children = "Simulated" }: { children?: string }) {
  return <span className="x-sim">{children}</span>;
}

function useTicker(running: boolean, ms: number, onTick: () => void) {
  const cb = useRef(onTick);
  cb.current = onTick;
  useEffect(() => {
    if (!running) return;
    const t = window.setInterval(() => cb.current(), ms);
    return () => window.clearInterval(t);
  }, [running, ms]);
}

function explainNode(n: DiagramNode) {
  return noteFor(n.label, n.text);
}

/* ---- Tour --------------------------------------------------------------------------------- */

export function TourChapter() {
  const { goTo, explain } = useExplore();
  return (
    <div className="x-stack">
      <div className="x-hero">
        <div className="x-hero-line">One interface. Your intelligence.</div>
        <p>
          You talk to <T id="stella">Stella</T>. Your devices do the work. Your rules decide what is allowed, and every action ends with a{" "}
          <T id="receipt" />.
        </p>
        <button className="btn primary" onClick={() => goTo("stella")}>
          Meet Stella →
        </button>
      </div>

      <section aria-labelledby="x-ways">
        <h3 id="x-ways">Three ways to understand NetRunner</h3>
        <div className="x-grid three">
          {THREE_WAYS.map((w, i) => (
            <div key={w.title} className={`x-tile${i === 1 ? " here" : ""}`}>
              <div className="x-tile-h">{w.title}</div>
              <div>{w.text}</div>
            </div>
          ))}
        </div>
      </section>

      <section aria-labelledby="x-principles">
        <h3 id="x-principles">What makes it different</h3>
        <div className="x-grid">
          {PRINCIPLES.map((p) => (
            <div key={p.title} className="x-tile">
              <div className="x-tile-h">{p.title}</div>
              <Text text={p.text} />
            </div>
          ))}
        </div>
      </section>

      <section aria-labelledby="x-status">
        <h3 id="x-status">What is real today</h3>
        <p className="muted">
          Explore Mode acts things out. This is what the project has actually verified, from the README's status table. Select a row for
          details.
        </p>
        <ul className="x-caps">
          {CAPABILITIES.map((c) => (
            <li key={c.id}>
              <button type="button" onClick={() => explain(noteFor(c.name, { simple: c.note }, { evidence: c.evidence }))}>
                <span>{c.name}</span>
                <EvidenceChips evidence={c.evidence} />
              </button>
            </li>
          ))}
        </ul>
      </section>
    </div>
  );
}

/* ---- Stella ------------------------------------------------------------------------------- */

interface ChatLine {
  who: "you" | "stella";
  text: string;
  source?: ModelSource;
  widget?: "plan" | "status";
}

export function StellaChapter() {
  const { goTo, depth } = useExplore();
  const [source, setSource] = useState<ModelSource>("local");
  const [lines, setLines] = useState<ChatLine[]>([]);
  const [listening, setListening] = useState(0);
  const log = useRef<HTMLDivElement>(null);

  const ask = (id: string) => {
    const ex = STELLA_SCRIPT.find((e) => e.id === id)!;
    setLines((l) => [...l, { who: "you", text: ex.prompt }, { who: "stella", text: ex.reply[source], source, widget: ex.widget }]);
  };

  useTicker(listening > 0, 160, () => {
    const total = VOICE_UTTERANCE.split(" ").length;
    if (listening >= total) {
      setListening(0);
      ask("plan");
    } else setListening((n) => n + 1);
  });

  useEffect(() => {
    log.current?.scrollTo({ top: log.current.scrollHeight });
  }, [lines, listening]);

  return (
    <div className="x-split">
      <div className="x-stack">
        <div className="x-row">
          <span className="muted">Answer with</span>
          <div className="seg" role="group" aria-label="Where Stella's model runs">
            {(Object.keys(MODEL_SOURCES) as ModelSource[]).map((s) => (
              <button key={s} aria-pressed={source === s} className={source === s ? "on" : ""} onClick={() => setSource(s)}>
                {MODEL_SOURCES[s].label}
              </button>
            ))}
          </div>
        </div>
        <div className="x-route" aria-live="polite">
          {layers(MODEL_SOURCES[source].where, depth).map((p, i) => (
            <p key={i}>{p}</p>
          ))}
          <EvidenceChips evidence={["simulated", ...MODEL_SOURCES[source].evidence]} />
        </div>

        <div className="x-chat" ref={log} aria-live="polite" aria-label="Simulated conversation with Stella">
          {lines.length === 0 && listening === 0 && <div className="muted">Choose a question below, or hold the microphone to speak one.</div>}
          {lines.map((l, i) => (
            <div key={i} className={`x-msg ${l.who}`}>
              <div className="x-msg-h">
                {l.who === "you" ? "You" : "Stella"}
                {l.source && <span className="faint"> · {MODEL_SOURCES[l.source].label.toLowerCase()} · simulated</span>}
              </div>
              <div>{l.text}</div>
              {l.widget === "plan" && (
                <div className="x-widget">
                  <GraphCanvas graph={samplePlan()} compact />
                  <button className="btn sm" onClick={() => goTo("cyberdeck")}>
                    Watch it run in Cyberdeck Explorer →
                  </button>
                </div>
              )}
              {l.widget === "status" && (
                <div className="x-widget">
                  <SimTag>Simulated ARC observation</SimTag>
                  <dl className="kv">
                    <dt>Health</dt>
                    <dd>OK</dd>
                    <dt>Services</dt>
                    <dd>4 running</dd>
                    <dt>Storage</dt>
                    <dd>61% used</dd>
                    <dt>Failed jobs</dt>
                    <dd>0 since yesterday</dd>
                  </dl>
                </div>
              )}
            </div>
          ))}
          {listening > 0 && (
            <div className="x-msg you listening">
              <div className="x-msg-h">You · simulated transcription</div>
              <div>{transcriptAt(VOICE_UTTERANCE, listening)}▍</div>
            </div>
          )}
        </div>

        <div className="x-row wrap">
          <button
            className={`x-mic${listening ? " on" : ""}`}
            aria-label="Simulate speaking a request"
            disabled={listening > 0}
            onClick={() => setListening(1)}
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="9" y="3" width="6" height="11" rx="3" />
              <path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21" />
            </svg>
          </button>
          {STELLA_SCRIPT.map((e) => (
            <button key={e.id} className="btn sm" onClick={() => ask(e.id)} disabled={listening > 0}>
              {e.prompt.length > 42 ? e.prompt.slice(0, 40) + "…" : e.prompt}
            </button>
          ))}
          {lines.length > 0 && (
            <button className="btn sm ghost" onClick={() => setLines([])}>
              Clear
            </button>
          )}
        </div>
        <p className="faint x-small">
          The microphone here is acted out: no microphone is used and nothing is recorded. On the phone, Stella is voice-first and understands
          speech on the device.
        </p>
      </div>
      <aside className="x-aside">
        <h3>What Stella will and won't do</h3>
        <ul className="x-list">
          <li>She remembers projects across conversations, on your device.</li>
          <li>
            She drafts <T id="graph">plans</T>, but nothing runs until you approve.
          </li>
          <li>
            She has no authority of her own: the <T id="authority">Authority</T> decides.
          </li>
          <li>She tells you where your words went, every time.</li>
        </ul>
      </aside>
    </div>
  );
}

/* ---- Cyberdeck ---------------------------------------------------------------------------- */

export function CyberdeckChapter() {
  const { explain } = useExplore();
  const plan = useMemo(samplePlan, []);
  const frames = useMemo(() => planRunFrames(plan), [plan]);
  const [i, setI] = useState(0);
  const [playing, setPlaying] = useState(false);
  const frame = frames[i]!;

  useTicker(playing, 1500, () => {
    setI((n) => {
      if (n + 1 >= frames.length) {
        setPlaying(false);
        return n;
      }
      return n + 1;
    });
  });

  return (
    <div className="x-stack">
      <div className="x-row wrap">
        <button className="btn primary" onClick={() => (i >= frames.length - 1 ? (setI(0), setPlaying(true)) : setPlaying(!playing))}>
          {playing ? "Pause" : i >= frames.length - 1 ? "Replay" : i === 0 ? "Play the run" : "Resume"}
        </button>
        <button className="btn" onClick={() => (setPlaying(false), setI(Math.max(0, i - 1)))} disabled={i === 0} aria-label="Previous step">
          ←
        </button>
        <button className="btn" onClick={() => (setPlaying(false), setI(Math.min(frames.length - 1, i + 1)))} disabled={i >= frames.length - 1} aria-label="Next step">
          →
        </button>
        <span className="faint">
          Step {i + 1} of {frames.length}
        </span>
        <SimTag>Simulated run</SimTag>
      </div>
      <div className={`x-narration${frame.moment === "failed-check" ? " warn" : frame.moment === "done" ? " ok" : ""}`} aria-live="polite">
        {frame.narration}
      </div>
      <div className="x-canvas">
        <GraphCanvas
          graph={frame.graph}
          selected={frame.focus}
          onSelect={(id) => {
            const n = frame.graph.nodes.find((x) => x.id === id);
            if (n)
              explain(
                noteFor(n.title, {
                  simple: n.kind === "end" ? `The protected end condition: “${n.acceptance}”` : n.plan || n.acceptance,
                  detailed: n.acceptance && n.kind !== "end" ? `Accepted when: ${n.acceptance}` : undefined,
                  technical: `kind ${n.kind} · role ${n.role} · state ${n.state}`,
                }),
              );
          }}
        />
      </div>
      <Legend />
      <p className="muted">
        Every plan has one start, one protected <T id="end-condition" />, and an <T id="evaluation">independent evaluation</T> before it. Select a
        card to read it.
      </p>
    </div>
  );
}

/* ---- Terminal ----------------------------------------------------------------------------- */

function Pane({ title, mode, workdir, lines, footer }: { title: string; mode: string; workdir: string; lines: ScriptLine[]; footer?: ReactNode }) {
  return (
    <section className="x-pane" aria-label={`Simulated session ${title}`}>
      <header>
        <span className="mono">{title}</span>
        <span className={`chip${mode === "build" ? " hot" : ""}`}>{mode}</span>
        <SimTag />
      </header>
      <div className="x-term-body mono">
        <div className="faint">{workdir}</div>
        {lines.map((l, i) => (
          <div key={i} className={`x-tl ${l.who}`}>
            <span className="who">{l.who === "owner" ? "you" : l.who === "agent" ? "agent" : "·"}</span>
            <span>{l.text}</span>
          </div>
        ))}
      </div>
      {footer}
    </section>
  );
}

export function TerminalChapter() {
  const [plan, build] = TERMINAL_SCRIPTS as [(typeof TERMINAL_SCRIPTS)[0], (typeof TERMINAL_SCRIPTS)[0]];
  const [review, setReview] = useState(false);
  const [outcome, setOutcome] = useState<"approved" | "declined" | undefined>();
  const [shown, setShown] = useState(0);
  const [mode, setMode] = useState<WorkMode>("build");
  const [op, setOp] = useState("git push");

  const session = useMemo(() => simulatedSession(build.title, build.workdir), [build]);
  const request = checkTurn(session, build.approval!.prompt, build.mode, build.approval!.operations);
  const trial = checkTurn(session, "Simulated instruction", mode, op.trim() ? [op.trim()] : []);

  useTicker(outcome === "approved" && shown < AFTER_APPROVAL.length, 700, () => setShown((n) => n + 1));

  const buildLines = [
    ...build.lines,
    ...(outcome === "declined" ? [{ who: "system" as const, text: "Declined. Nothing was sent." }] : []),
    ...(outcome === "approved" ? AFTER_APPROVAL.slice(0, shown) : []),
  ];

  return (
    <div className="x-stack">
      <div className="x-panes">
        <Pane title={plan.title} mode={plan.mode} workdir={plan.workdir} lines={plan.lines} />
        <Pane
          title={build.title}
          mode={build.mode}
          workdir={build.workdir}
          lines={buildLines}
          footer={
            !outcome && (
              <div className="x-pane-f">
                {!review ? (
                  <button className="btn primary sm" onClick={() => setReview(true)}>
                    Review the exact request
                  </button>
                ) : (
                  <div className="x-stack">
                    <div className="faint">This is the exact request the app would send to your Mac. In Explore Mode it is only displayed.</div>
                    <pre className="exact">{request.ok ? JSON.stringify(request.body, null, 2) : request.reason}</pre>
                    <div className="x-row">
                      <button className="btn primary sm" onClick={() => (setOutcome("approved"), setShown(0))}>
                        Approve (simulated)
                      </button>
                      <button className="btn sm" onClick={() => setOutcome("declined")}>
                        Decline
                      </button>
                    </div>
                  </div>
                )}
              </div>
            )
          }
        />
      </div>

      <section className="x-tile" aria-labelledby="x-try">
        <h3 id="x-try">Try the safety rules</h3>
        <p className="muted">
          Type a command a session could ask to run. The verdict comes from the app's real rule; the session is simulated and nothing is sent.
        </p>
        <div className="x-row wrap">
          <div className="seg" role="group" aria-label="Session mode">
            {(["plan", "evaluate", "build"] as WorkMode[]).map((m) => (
              <button key={m} aria-pressed={mode === m} className={mode === m ? "on" : ""} onClick={() => setMode(m)}>
                {m}
              </button>
            ))}
          </div>
          <input className="input mono x-grow" aria-label="Command to check" value={op} onChange={(e) => setOp(e.target.value)} />
        </div>
        <div className="x-row wrap">
          {[...FORBIDDEN_EXAMPLES, "npm test"].map((c) => (
            <button key={c} className="btn sm ghost mono" onClick={() => setOp(c)}>
              {c}
            </button>
          ))}
        </div>
        <div className={`x-verdict ${trial.ok ? (trial.needsApproval ? "warn" : "ok") : "bad"}`} aria-live="polite">
          {trial.ok
            ? trial.needsApproval
              ? "Allowed only after you approve this exact request."
              : "Allowed without approval: read-only and no commands."
            : `Refused: ${trial.reason}`}
        </div>
      </section>
      <p className="muted">
        Sessions run on your Mac through the <T id="gateway" />, which applies the same rules again. Each <T id="session" /> has a mode, and
        build turns need your <T id="approval" />.
      </p>
    </div>
  );
}

/* ---- Devices ------------------------------------------------------------------------------ */

export function DevicesChapter() {
  const { explain } = useExplore();
  const [sel, setSel] = useState<string>();
  const [addr, setAddr] = useState("http://my-server.local");
  const problem = arcEndpointProblem(addr);
  return (
    <div className="x-stack">
      <Diagram
        title="Devices NetRunner can reach"
        nodes={DEVICES.nodes}
        links={DEVICES.links}
        selected={sel}
        onSelect={(id) => {
          setSel(id);
          explain(explainNode(DEVICES.nodes.find((n) => n.id === id)!));
        }}
        active={sel ? new Set(DEVICES.links.filter((l) => l.from === sel || l.to === sel).map(linkKey)) : undefined}
      />
      <section className="x-tile" aria-labelledby="x-arc-try">
        <h3 id="x-arc-try">Would NetRunner connect to this ARC address?</h3>
        <p className="muted">The same check the app uses before it ever contacts a server. Nothing is contacted here.</p>
        <input className="input mono" aria-label="ARC address to check" value={addr} onChange={(e) => setAddr(e.target.value)} />
        <div className="x-row wrap">
          {["http://my-server.local", "https://arc.example.net", "https://arc.example.net/admin", "https://user:pw@arc.example.net"].map((a) => (
            <button key={a} className="btn sm ghost mono" onClick={() => setAddr(a)}>
              {a}
            </button>
          ))}
        </div>
        <div className={`x-verdict ${problem ? "bad" : "ok"}`} aria-live="polite">
          {problem ? `Refused: ${problem}` : "Accepted: https, no credentials and no path. NetRunner would still only read from it."}
        </div>
      </section>
      <p className="muted">
        Learn more about <T id="arc" /> and the <T id="gateway" />.
      </p>
    </div>
  );
}

/* ---- Architecture ------------------------------------------------------------------------- */

const REQUEST_STEPS: Array<{ text: string; nodes: string[]; links: string[] }> = [
  { text: "You press Send in the window.", nodes: ["ui"], links: [] },
  { text: "The window cannot reach the network, so it asks the native core.", nodes: ["ui", "core"], links: ["ui>core"] },
  { text: "The core checks the address is allowed and seals the request with this computer's key from the credential store, so only your Mac can read it.", nodes: ["core", "keys"], links: ["core>keys"] },
  { text: "The core sends the sealed request to your Mac, checks every frame of the answer, and streams it back to the window.", nodes: ["core", "out"], links: ["core>out", "ui>core"] },
  { text: "The conversation is saved on this computer.", nodes: ["core", "store"], links: ["core>store"] },
];

export function ArchitectureChapter() {
  const { explain } = useExplore();
  const [sel, setSel] = useState<string>();
  const [step, setStep] = useState(-1);
  const s = step >= 0 ? REQUEST_STEPS[step] : undefined;
  return (
    <div className="x-stack">
      <Diagram
        title="How NetRunner Desktop is built"
        nodes={ARCHITECTURE.nodes}
        links={ARCHITECTURE.links}
        selected={sel}
        reachable={s ? new Set(s.nodes) : undefined}
        active={s ? new Set(s.links) : undefined}
        onSelect={(id) => {
          setSel(id);
          explain(explainNode(ARCHITECTURE.nodes.find((n) => n.id === id)!));
        }}
      />
      <div className="x-row wrap">
        <button className="btn primary" onClick={() => setStep(step + 1 >= REQUEST_STEPS.length ? -1 : step + 1)}>
          {step < 0 ? "Follow a message" : step + 1 >= REQUEST_STEPS.length ? "Start over" : "Next"}
        </button>
        {step >= 0 && (
          <span className="faint">
            {step + 1} / {REQUEST_STEPS.length}
          </span>
        )}
      </div>
      <div className="x-narration" aria-live="polite">
        {s ? s.text : "Select a part to learn what it does, or follow one message through the app."}
      </div>
    </div>
  );
}

/* ---- Privacy ------------------------------------------------------------------------------ */

export function PrivacyDiagram({ env, onSelect, selected }: { env: EnvironmentId; onSelect?(id: string): void; selected?: string }) {
  const reach = new Set(ENVIRONMENTS[env].reach);
  const active = new Set(PRIVACY_LINKS.filter((l) => reach.has(l.from) && reach.has(l.to)).map(linkKey));
  return <Diagram title={`Where information can go: ${ENVIRONMENTS[env].label}`} nodes={PRIVACY_NODES} links={PRIVACY_LINKS} reachable={reach} dimLabel="not reachable" active={active} onSelect={onSelect} selected={selected} height={400} />;
}

export function PrivacyChapter() {
  const { explain } = useExplore();
  const [env, setEnv] = useState<EnvironmentId>("offline");
  const [sel, setSel] = useState<string>();
  const e = ENVIRONMENTS[env];
  return (
    <div className="x-stack">
      <div className="seg x-env" role="group" aria-label="Environment">
        {(Object.keys(ENVIRONMENTS) as EnvironmentId[]).map((k) => (
          <button key={k} aria-pressed={env === k} className={env === k ? "on" : ""} onClick={() => setEnv(k)}>
            {ENVIRONMENTS[k].label}
          </button>
        ))}
      </div>
      <div className="x-split privacy">
        <PrivacyDiagram
          env={env}
          selected={sel}
          onSelect={(id) => {
            setSel(id);
            explain(explainNode(PRIVACY_NODES.find((n) => n.id === id)!));
          }}
        />
        <aside className="x-aside" aria-live="polite">
          <div>
            <h3>{e.label}</h3>
            <p>{e.summary}</p>
          </div>
          <div>
            <div className="x-tile-h">What leaves your device</div>
            <ul className="x-list">
              {e.leaves.map((l) => (
                <li key={l}>{l}</li>
              ))}
            </ul>
          </div>
          <div>
            <div className="x-tile-h">Example</div>
            <p className="muted">{e.example}</p>
          </div>
        </aside>
      </div>
      <p className="muted">
        Each step outward is a separate switch, off by default. NetRunner never escalates silently after a failure. Read more about each{" "}
        <T id="environment" />.
      </p>
    </div>
  );
}

/* ---- Workflows ---------------------------------------------------------------------------- */

function Still({ visual }: { visual: Visual }) {
  const plan = useMemo(samplePlan, []);
  const frames = useMemo(() => planRunFrames(plan), [plan]);
  switch (visual.kind) {
    case "privacy":
      return <PrivacyDiagram env={visual.environment} />;
    case "plan": {
      const f = frames[frameAt(frames, visual.moment)]!;
      return (
        <div className="x-stack">
          <div className={`x-narration ${visual.moment === "done" ? "ok" : "warn"}`}>{f.narration}</div>
          <div className="x-canvas">
            <GraphCanvas graph={f.graph} selected={f.focus} compact />
          </div>
        </div>
      );
    }
    case "terminal": {
      const s = TERMINAL_SCRIPTS.find((t) => t.id === visual.script)!;
      return <Pane title={s.title} mode={s.mode} workdir={s.workdir} lines={s.lines} />;
    }
    case "stella": {
      const ex = STELLA_SCRIPT.find((e) => e.id === visual.exchange)!;
      return (
        <div className="x-chat still">
          <div className="x-msg you">
            <div className="x-msg-h">You</div>
            <div>{ex.prompt}</div>
          </div>
          <div className="x-msg stella">
            <div className="x-msg-h">Stella · simulated</div>
            <div>{ex.reply.mac}</div>
          </div>
        </div>
      );
    }
    case "none":
      return null;
  }
}

export function WorkflowsChapter() {
  const [wf, setWf] = useState(WORKFLOWS[0]!.id);
  const [step, setStep] = useState(0);
  const w = WORKFLOWS.find((x) => x.id === wf)!;
  const s = w.steps[step]!;
  return (
    <div className="x-stack">
      <div className="x-grid three" role="tablist" aria-label="Workflows">
        {WORKFLOWS.map((x) => (
          <button
            key={x.id}
            role="tab"
            aria-selected={x.id === wf}
            className={`x-tile x-pick${x.id === wf ? " here" : ""}`}
            onClick={() => (setWf(x.id), setStep(0))}
          >
            <div className="x-tile-h">{x.title}</div>
            <div className="muted">{x.summary}</div>
          </button>
        ))}
      </div>
      <section className="x-walk" role="tabpanel" aria-label={w.title}>
        <ol className="x-steps">
          {w.steps.map((st, i) => (
            <li key={st.title}>
              <button aria-current={i === step ? "step" : undefined} onClick={() => setStep(i)}>
                <span className="n">{i + 1}</span>
                {st.title}
              </button>
            </li>
          ))}
        </ol>
        <div className="x-stack">
          <div className="x-row">
            <h3 className="x-grow">{s.title}</h3>
            <SimTag />
          </div>
          <p aria-live="polite">{s.text}</p>
          <Still visual={s.visual} />
          <div className="x-row">
            <button className="btn" disabled={step === 0} onClick={() => setStep(step - 1)}>
              Back
            </button>
            <button className="btn primary" disabled={step + 1 >= w.steps.length} onClick={() => setStep(step + 1)}>
              Next
            </button>
          </div>
        </div>
      </section>
    </div>
  );
}

/* ---- Glossary ----------------------------------------------------------------------------- */

export function GlossaryChapter() {
  return (
    <dl className="x-glossary">
      {VOCABULARY.map((t) => (
        <div key={t.id}>
          <dt>
            {t.term}
            {t.shared && <span className="x-shared">shared with ARC</span>}
          </dt>
          <dd>
            <Text text={t.text} />
          </dd>
        </div>
      ))}
    </dl>
  );
}
