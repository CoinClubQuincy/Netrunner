import { useEffect, useState } from "react";
import { useApp } from "./lib/state";
import { StellaChat } from "./views/StellaChat";
import { MultiTerminal } from "./views/MultiTerminal";
import { CyberdeckMap } from "./views/CyberdeckMap";
import { Connections } from "./views/Connections";
import { Icons } from "./components/ui";
import { ATTRIBUTION } from "./lib/attribution";
import { Explore } from "./explore/Explore";

type View = "stella" | "terminal" | "map" | "connections";

const VIEWS: Array<{ id: View; label: string; sub: string; icon: JSX.Element; key?: string }> = [
  { id: "stella", label: "Stella Chat", sub: "One conversation across everything", icon: Icons.chat, key: "1" },
  { id: "terminal", label: "Multi-Terminal", sub: "Agent sessions side by side", icon: Icons.terminal, key: "2" },
  { id: "map", label: "Cyberdeck Map", sub: "Plans, links and protected end conditions", icon: Icons.map, key: "3" },
  { id: "connections", label: "Connections", sub: "Models, paired Macs and ARC", icon: Icons.plug, key: "," },
];

export function App() {
  const { ready, backend, problems, dismissProblem, graphs } = useApp();
  const [view, setView] = useState<View>("stella");
  const [graphId, setGraphId] = useState<string | undefined>();
  // Explore Mode is a separate, simulated demonstration; it never touches the backend.
  const [exploring, setExploring] = useState(false);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey) || e.altKey || e.shiftKey) return;
      const v = VIEWS.find((x) => x.key === e.key);
      if (v) {
        e.preventDefault();
        setView(v.id);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const openPlan = (id: string) => {
    setGraphId(id);
    setView("map");
  };
  const current = VIEWS.find((v) => v.id === view)!;

  if (!ready) {
    return (
      <div style={{ height: "100%", display: "flex", flexDirection: "column" }}>
        <div className="empty" style={{ flex: 1, display: "grid", placeItems: "center" }}>
          <span className="muted">Loading NetRunner…</span>
        </div>
        <Credit />
      </div>
    );
  }

  if (exploring) {
    return (
      <div style={{ height: "100%", display: "flex", flexDirection: "column" }}>
        <div style={{ flex: 1, minHeight: 0 }}>
          <Explore onExit={() => setExploring(false)} />
        </div>
        <Credit />
      </div>
    );
  }

  return (
    <div className="shell">
      <nav className="rail" aria-label="Views">
        <div className="brand" aria-hidden="true">
          NR
        </div>
        {VIEWS.slice(0, 3).map((v) => (
          <button key={v.id} aria-current={view === v.id ? "page" : undefined} title={`${v.label} (Ctrl/Cmd+${v.key})`} aria-label={v.label} onClick={() => setView(v.id)}>
            {v.icon}
          </button>
        ))}
        <span className="spacer" />
        <button title="Explore NetRunner (simulated tour)" aria-label="Explore NetRunner" onClick={() => setExploring(true)}>
          {Icons.compass}
        </button>
        <button aria-current={view === "connections" ? "page" : undefined} title="Connections" aria-label="Connections" onClick={() => setView("connections")}>
          {Icons.plug}
        </button>
      </nav>
      <main className="main">
        <header className="topbar">
          <h1>{current.label}</h1>
          <span className="sub">{current.sub}</span>
          <div className="right">
            {backend?.mode === "demo" && <span className="chip hot">Browser preview · demo data</span>}
            <span className="chip">
              <span className="dot" style={{ color: "var(--success)" }} />
              Local
            </span>
          </div>
        </header>
        {backend?.mode === "demo" && view === "stella" && (
          <div className="banner demo">
            This is the browser preview. Replies, Macs and ARC are simulated so the interface can be explored offline. Install the desktop app to use real
            models and sessions.{" "}
            <button className="btn sm" onClick={() => setExploring(true)}>
              Take the guided tour
            </button>
          </div>
        )}
        {problems.map((p, i) => (
          <div className="banner warn" role="alert" key={i}>
            {p}
            <button className="btn sm" onClick={() => dismissProblem(i)}>
              Dismiss
            </button>
          </div>
        ))}
        <div className="view">
          {view === "stella" && <StellaChat onOpenPlan={openPlan} onNavigate={setView} />}
          {view === "terminal" && <MultiTerminal onOpenPlan={openPlan} />}
          {view === "map" && <CyberdeckMap graphId={graphId ?? graphs[0]?.id} onSelectGraph={setGraphId} />}
          {view === "connections" && <Connections />}
        </div>
        <Credit />
      </main>
    </div>
  );
}

/** CPAL-1.0 Exhibit B attribution, visible from launch (see lib/attribution.ts). */
function Credit() {
  return (
    <footer className="credit" aria-label="Attribution">
      <strong>{ATTRIBUTION.phrase}</strong>
      <span>{ATTRIBUTION.copyright}</span>
      <span className="sel">{ATTRIBUTION.url}</span>
      <span>{ATTRIBUTION.license}</span>
    </footer>
  );
}
