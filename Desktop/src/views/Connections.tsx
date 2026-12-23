import { useEffect, useState } from "react";
import { nowIso, useApp, type Gateway } from "../lib/state";
import type { ModelInfo } from "../lib/backend";
import { ARC_OBSERVATIONS, arcEndpointProblem, arcPath, arcTokenProblem } from "../contracts/arc";
import { relativeTime } from "../components/ui";
import { ATTRIBUTION } from "../lib/attribution";

const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

export function Connections() {
  return (
    <div className="page scroll">
      <div className="grid">
        <StellaSource />
        <Gateways />
        <Arc />
        <About />
      </div>
    </div>
  );
}

function StellaSource() {
  const { settings, setSettings, backend } = useApp();
  const [models, setModels] = useState<ModelInfo[] | null>(null);
  const [status, setStatus] = useState<string | undefined>();
  const source = settings.stella.source;
  const gw = settings.gateways.find((g) => g.id === settings.stella.gatewayId);

  async function refresh() {
    if (!backend) return;
    setStatus("Loading models…");
    setModels(null);
    try {
      const list = source === "ollama" ? await backend.ollamaModels(settings.ollamaBase) : gw ? await backend.gatewayModels(gw.origin, gw.id) : [];
      setModels(list);
      setStatus(list.length === 0 ? "No models found." : undefined);
    } catch (e) {
      setStatus(errText(e));
    }
  }

  useEffect(() => {
    void refresh();
  }, [source, gw?.id, settings.ollamaBase, backend]); // eslint-disable-line react-hooks/exhaustive-deps

  return (
    <section className="card">
      <div className="card-h">Stella's model</div>
      <div className="card-b stack">
        <p className="muted" style={{ margin: 0 }}>
          Stella answers through a model you choose. With Ollama the conversation never leaves this computer.
        </p>
        <div className="seg" role="group" aria-label="Model source" style={{ alignSelf: "flex-start" }}>
          <button aria-pressed={source === "ollama"} onClick={() => setSettings((s) => ({ ...s, stella: { source: "ollama" } }))}>
            Ollama on this computer
          </button>
          <button
            aria-pressed={source === "gateway"}
            onClick={() => setSettings((s) => ({ ...s, stella: { source: "gateway", gatewayId: s.gateways[0]?.id } }))}
          >
            Paired Mac
          </button>
        </div>
        {source === "ollama" ? (
          <div className="field">
            <label htmlFor="ollama">Ollama address (this computer only)</label>
            <input
              id="ollama"
              className="input mono"
              value={settings.ollamaBase}
              onChange={(e) => setSettings((s) => ({ ...s, ollamaBase: e.target.value }))}
            />
          </div>
        ) : (
          <div className="field">
            <label>Mac</label>
            <select
              className="select"
              aria-label="Mac for Stella"
              value={settings.stella.gatewayId ?? ""}
              onChange={(e) => setSettings((s) => ({ ...s, stella: { source: "gateway", gatewayId: e.target.value } }))}
            >
              <option value="">Choose a paired Mac…</option>
              {settings.gateways.map((g) => (
                <option key={g.id} value={g.id}>
                  {g.name}
                </option>
              ))}
            </select>
          </div>
        )}
        <div className="field">
          <label>Model</label>
          <div className="row">
            <select
              className="select grow"
              aria-label="Stella's model"
              value={settings.stella.model ?? ""}
              onChange={(e) => setSettings((s) => ({ ...s, stella: { ...s.stella, model: e.target.value || undefined } }))}
            >
              <option value="">Choose a model…</option>
              {settings.stella.model && !models?.some((m) => m.id === settings.stella.model) && <option value={settings.stella.model}>{settings.stella.model}</option>}
              {models?.map((m) => (
                <option key={m.id} value={m.id}>
                  {m.display_name ?? m.id}
                </option>
              ))}
            </select>
            <button className="btn sm" onClick={() => void refresh()}>
              Refresh
            </button>
          </div>
          {status && <span className="faint" style={{ fontSize: 12 }}>{status}</span>}
        </div>
      </div>
    </section>
  );
}

function Gateways() {
  const { settings, setSettings, backend } = useApp();
  const [address, setAddress] = useState("");
  const [name, setName] = useState("");
  const [state, setState] = useState<{ busy: boolean; message?: string }>({ busy: false });

  async function pair() {
    if (!backend) return;
    setState({ busy: true, message: "Waiting for you to approve on the Mac…" });
    try {
      const addr = /^https?:\/\//i.test(address.trim()) ? address.trim() : `http://${address.trim()}`;
      const { gateway_id, origin } = await backend.gatewayPair(addr, settings.deviceName);
      const gw: Gateway = { id: gateway_id, name: name.trim() || new URL(origin).hostname, origin, pairedAt: nowIso() };
      setSettings((s) => ({
        ...s,
        gateways: [...s.gateways, gw],
        stella: s.stella.source === "gateway" && !s.stella.gatewayId ? { ...s.stella, gatewayId: gw.id } : s.stella,
      }));
      setAddress("");
      setName("");
      setState({ busy: false, message: `Paired with ${gw.name}.` });
    } catch (e) {
      setState({ busy: false, message: errText(e) });
    }
  }

  async function forget(g: Gateway) {
    if (!backend) return;
    if (!window.confirm(`Forget ${g.name}? Its pairing token is removed from this computer. Sessions on it stay in your history.`)) return;
    try {
      await backend.gatewayForget(g.id);
      setSettings((s) => ({
        ...s,
        gateways: s.gateways.filter((x) => x.id !== g.id),
        stella: s.stella.gatewayId === g.id ? { source: "ollama" } : s.stella,
      }));
    } catch (e) {
      setState({ busy: false, message: errText(e) });
    }
  }

  return (
    <section className="card">
      <div className="card-h">Paired Macs (NetRunner Gateway)</div>
      <div className="card-b stack">
        <p className="muted" style={{ margin: 0 }}>
          NetRunner Gateway runs on a Mac and serves models and Claude Code sessions to your phone and this computer. Pairing asks the Mac's owner to
          approve; the token it issues is kept in this computer's credential store.
        </p>
        {settings.gateways.map((g) => (
          <div key={g.id} className="row" style={{ borderTop: "1px solid var(--border)", paddingTop: 10 }}>
            <div className="grow">
              <div>
                <strong>{g.name}</strong> <span className="mono faint">{g.origin}</span>
              </div>
              <div className="faint" style={{ fontSize: 12 }}>Paired {relativeTime(g.pairedAt)}</div>
            </div>
            <button className="btn sm danger" onClick={() => void forget(g)}>
              Forget
            </button>
          </div>
        ))}
        <div className="row">
          <div className="field grow">
            <label htmlFor="gw-addr">Mac address</label>
            <input id="gw-addr" className="input mono" placeholder="192.168.1.20:18080" value={address} onChange={(e) => setAddress(e.target.value)} />
          </div>
          <div className="field" style={{ width: 150 }}>
            <label htmlFor="gw-name">Name</label>
            <input id="gw-name" className="input" placeholder="Studio" value={name} onChange={(e) => setName(e.target.value)} />
          </div>
        </div>
        <div className="row">
          <button className="btn primary" disabled={!address.trim() || state.busy} onClick={() => void pair()}>
            {state.busy ? "Pairing…" : "Pair"}
          </button>
          {state.message && <span className="muted" style={{ fontSize: 13 }}>{state.message}</span>}
        </div>
        <span className="faint" style={{ fontSize: 12 }}>
          The gateway listens on port 18080 by default. Only addresses on this computer, your local network or a tailnet are accepted.
        </span>
        <div className="field">
          <label htmlFor="devname">This computer's name, as the Mac will see it</label>
          <input id="devname" className="input" value={settings.deviceName} maxLength={64} onChange={(e) => setSettings((s) => ({ ...s, deviceName: e.target.value }))} />
        </div>
      </div>
    </section>
  );
}

function Arc() {
  const { settings, setSettings, backend } = useApp();
  const [endpoint, setEndpoint] = useState(settings.arc.endpoint);
  const [token, setToken] = useState("");
  const [hasToken, setHasToken] = useState<boolean | null>(null);
  const [message, setMessage] = useState<string | undefined>();
  const [observation, setObservation] = useState<{ id: string; payload: unknown; at: string } | null>(null);
  const endpointProblem = endpoint ? arcEndpointProblem(endpoint) : undefined;

  useEffect(() => {
    backend?.arcHasToken().then(setHasToken, () => setHasToken(false));
  }, [backend]);

  async function saveToken() {
    if (!backend) return;
    const problem = arcTokenProblem(token);
    if (problem) return setMessage(problem);
    try {
      await backend.arcSetToken(token);
      setToken("");
      setHasToken(true);
      setMessage("Token saved in this computer's credential store.");
    } catch (e) {
      setMessage(errText(e));
    }
  }

  async function observe(id: string) {
    if (!backend) return;
    setMessage(undefined);
    try {
      const path = id === "capabilities" ? arcPath({ kind: "capabilities" }) : arcPath({ kind: "observe", id });
      const payload = await backend.arcGet(settings.arc.endpoint, path);
      setObservation({ id, payload, at: nowIso() });
    } catch (e) {
      setMessage(errText(e));
    }
  }

  return (
    <section className="card">
      <div className="card-h">
        ARC <span className="chip">read-only</span>
      </div>
      <div className="card-b stack">
        <p className="muted" style={{ margin: 0 }}>
          ARC is the persistent infrastructure NetRunner can observe. The desktop reads ARC's status and its twelve observations over https. It cannot
          submit work or change ARC; ARC execution stays on the owner's authorization hold.
        </p>
        <label className="row" style={{ gap: 8 }}>
          <input
            type="checkbox"
            aria-label="Use ARC"
            checked={settings.arc.enabled}
            onChange={(e) => setSettings((s) => ({ ...s, arc: { ...s.arc, enabled: e.target.checked } }))}
          />
          Use ARC
        </label>
        <div className="field">
          <label htmlFor="arc-ep">ARC gateway address</label>
          <div className="row">
            <input id="arc-ep" className="input mono grow" placeholder="https://arc.example.net" value={endpoint} onChange={(e) => setEndpoint(e.target.value)} />
            <button
              className="btn sm"
              disabled={!!endpointProblem || endpoint === settings.arc.endpoint}
              onClick={() => setSettings((s) => ({ ...s, arc: { ...s.arc, endpoint: endpoint.trim() } }))}
            >
              Save
            </button>
          </div>
          {endpointProblem && <span className="faint" style={{ fontSize: 12, color: "var(--warning)" }}>{endpointProblem}</span>}
        </div>
        <div className="field">
          <label htmlFor="arc-token">Bearer token {hasToken ? <span className="chip ok">stored</span> : <span className="chip">not stored</span>}</label>
          <div className="row">
            <input
              id="arc-token"
              className="input mono grow"
              type="password"
              autoComplete="off"
              spellCheck={false}
              placeholder="Paste the token"
              value={token}
              onChange={(e) => setToken(e.target.value)}
            />
            <button className="btn sm" disabled={!token} onClick={() => void saveToken()}>
              Store
            </button>
            {hasToken && (
              <button
                className="btn sm danger"
                onClick={() =>
                  void backend
                    ?.arcForget()
                    .then(() => setHasToken(false))
                    .catch((e: unknown) => setMessage(errText(e)))
                }
              >
                Forget
              </button>
            )}
          </div>
        </div>
        {settings.arc.enabled && settings.arc.endpoint && hasToken && (
          <div className="field">
            <label>Observe</label>
            <div className="row" style={{ flexWrap: "wrap" }}>
              <button className="btn sm" onClick={() => void observe("capabilities")}>
                Capabilities
              </button>
              {ARC_OBSERVATIONS.map(([id, label]) => (
                <button key={id} className="btn sm" title={label} onClick={() => void observe(id)}>
                  {id}
                </button>
              ))}
            </div>
          </div>
        )}
        {message && <span className="muted" style={{ fontSize: 13 }}>{message}</span>}
        {observation && (
          <div className="widget">
            <div className="row">
              <span className="mono">{observation.id}</span>
              <span className="faint">{relativeTime(observation.at)}</span>
            </div>
            <pre className="mono">{JSON.stringify(observation.payload, null, 2)}</pre>
          </div>
        )}
      </div>
    </section>
  );
}

function About() {
  const { backend } = useApp();
  const [info, setInfo] = useState<{ version: string; os: string; arch: string } | null>(null);
  useEffect(() => {
    backend?.appInfo().then(setInfo, () => setInfo(null));
  }, [backend]);
  return (
    <section className="card">
      <div className="card-h">About NetRunner Desktop</div>
      <div className="card-b stack">
        <dl className="kv">
          <dt>Version</dt>
          <dd>{info?.version ?? "…"}</dd>
          <dt>Platform</dt>
          <dd>{info ? `${info.os} · ${info.arch}` : "…"}</dd>
          <dt>Mode</dt>
          <dd>{backend?.mode === "demo" ? "Browser preview with demo data" : "Desktop app"}</dd>
          <dt>Data</dt>
          <dd>Plans, sessions and the conversation are stored on this computer. Credentials are in the system credential store.</dd>
          <dt>Developer</dt>
          <dd>{ATTRIBUTION.phrase}</dd>
          <dt>License</dt>
          <dd>
            {ATTRIBUTION.license}, {ATTRIBUTION.copyright}. Source: <span style={{ userSelect: "text" }}>{ATTRIBUTION.url}</span>. Apps that include this
            code must show this credit when they launch; see LICENSING.md.
          </dd>
        </dl>
        <p className="faint" style={{ margin: 0, fontSize: 12 }}>
          The phone is the authority for NetRunner: its local Authority approves consequential actions. This desktop edits plans locally, runs
          sessions on your own Mac with your approval, and only reads from ARC.
        </p>
      </div>
    </section>
  );
}
