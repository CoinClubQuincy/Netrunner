import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import "./explore.css";
import { CHAPTERS, DEPTHS, layers, type ChapterId, type Depth } from "./content";
import { ExploreContext, type ExploreApi, type Note } from "./context";
import {
  ArchitectureChapter,
  CyberdeckChapter,
  DevicesChapter,
  EvidenceChips,
  GlossaryChapter,
  PrivacyChapter,
  StellaChapter,
  TerminalChapter,
  TourChapter,
  WorkflowsChapter,
} from "./chapters";
import { localVoice, speak, stopSpeaking } from "./voice";

const BODIES: Record<ChapterId, () => JSX.Element> = {
  tour: TourChapter,
  stella: StellaChapter,
  cyberdeck: CyberdeckChapter,
  terminal: TerminalChapter,
  devices: DevicesChapter,
  architecture: ArchitectureChapter,
  privacy: PrivacyChapter,
  workflows: WorkflowsChapter,
  glossary: GlossaryChapter,
};

/**
 * Explore Mode: NetRunner explaining itself, separate from operating mode.
 *
 * Everything here is simulated. It receives no backend and no app state, so entering it
 * cannot contact a model, a Mac or ARC, read credentials or change saved data.
 */
export function Explore({ onExit }: { onExit(): void }) {
  const [chapter, setChapter] = useState<ChapterId>("tour");
  const [depth, setDepth] = useState<Depth>("simple");
  const [note, setNote] = useState<Note>();
  const [speaking, setSpeaking] = useState(false);
  const [voiceMissing, setVoiceMissing] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);
  const first = useRef(true);

  const index = CHAPTERS.findIndex((c) => c.id === chapter);
  const current = CHAPTERS[index]!;
  const Body = BODIES[chapter];

  const goTo = useCallback((id: ChapterId) => {
    stopSpeaking();
    setSpeaking(false);
    setNote(undefined);
    setChapter(id);
  }, []);

  useEffect(() => {
    if (first.current) {
      first.current = false;
      return;
    }
    heading.current?.focus();
    document.querySelector(".x-stage")?.scrollTo({ top: 0 });
  }, [chapter]);

  useEffect(() => () => stopSpeaking(), []);

  const api = useMemo<ExploreApi>(() => ({ depth, note, explain: setNote, goTo }), [depth, note, goTo]);

  const readAloud = () => {
    if (speaking) {
      stopSpeaking();
      setSpeaking(false);
      return;
    }
    const text = [current.title, ...layers(current.intro, depth)].join(". ");
    const ok = speak(text, () => setSpeaking(false));
    setVoiceMissing(!ok);
    setSpeaking(ok);
  };

  return (
    <ExploreContext.Provider value={api}>
      <div className="x-root">
        <header className="x-top">
          <div className="x-brand">
            EXPLORE<span>_</span>
          </div>
          <span className="x-sim strong" title="Explore Mode uses made-up data. It does not contact your models, Macs or ARC, and does not change saved data.">
            Simulated · nothing here is real or sent anywhere
          </span>
          <div className="x-top-r">
            <div className="seg" role="group" aria-label="Level of detail">
              {DEPTHS.map((d) => (
                <button key={d.id} aria-pressed={depth === d.id} className={depth === d.id ? "on" : ""} title={d.hint} onClick={() => setDepth(d.id)}>
                  {d.label}
                </button>
              ))}
            </div>
            <button className="btn sm" onClick={readAloud} aria-pressed={speaking} title={localVoice() ? "Uses a voice on this computer" : "No on-device voice found"}>
              {speaking ? "Stop reading" : "Read aloud"}
            </button>
            <button className="btn sm primary" onClick={onExit}>
              Exit Explore
            </button>
          </div>
        </header>

        <div className="x-body">
          <nav className="x-nav" aria-label="Explore chapters">
            <ol>
              {CHAPTERS.map((c, i) => (
                <li key={c.id}>
                  <button aria-current={c.id === chapter ? "page" : undefined} onClick={() => goTo(c.id)}>
                    <span className="n">{String(i + 1).padStart(2, "0")}</span>
                    <span>
                      <span className="k">{c.kicker}</span>
                      {c.title}
                    </span>
                  </button>
                </li>
              ))}
            </ol>
          </nav>

          <main className="x-stage">
            <div className="x-chapter">
              <div className="x-kicker">{current.kicker}</div>
              <h2 ref={heading} tabIndex={-1}>
                {current.title}
              </h2>
              <div className="x-intro">
                {layers(current.intro, depth).map((p, i) => (
                  <p key={i} className={i > 0 ? "x-deeper" : undefined}>
                    {p}
                  </p>
                ))}
              </div>
              {voiceMissing && (
                <p className="faint x-small" role="status">
                  No on-device voice is installed, so nothing was read. Explore Mode does not use online voices.
                </p>
              )}
              <Body />
              <div className="x-pager">
                {index > 0 ? (
                  <button className="btn" onClick={() => goTo(CHAPTERS[index - 1]!.id)}>
                    ← {CHAPTERS[index - 1]!.title}
                  </button>
                ) : (
                  <span />
                )}
                {index + 1 < CHAPTERS.length ? (
                  <button className="btn primary" onClick={() => goTo(CHAPTERS[index + 1]!.id)}>
                    {CHAPTERS[index + 1]!.title} →
                  </button>
                ) : (
                  <button className="btn primary" onClick={onExit}>
                    Finish and start using NetRunner
                  </button>
                )}
              </div>
            </div>
          </main>

          <aside className={`x-context${note ? "" : " empty"}`} aria-label="Explanation" aria-live="polite">
            {note ? (
              <>
                <div className="x-kicker">Explained</div>
                <h3>{note.title}</h3>
                {note.shared && <span className="x-shared">shared with ARC</span>}
                {layers(note.text, depth).map((p, i) => (
                  <p key={i} className={i > 0 ? "x-deeper" : undefined}>
                    {p}
                  </p>
                ))}
                {note.evidence && <EvidenceChips evidence={note.evidence} />}
                {depth !== "technical" && (note.text.detailed || note.text.technical) && (
                  <button className="btn sm ghost" onClick={() => setDepth(depth === "simple" ? "detailed" : "technical")}>
                    Tell me more
                  </button>
                )}
                <button className="btn sm ghost" onClick={() => setNote(undefined)}>
                  Close
                </button>
              </>
            ) : (
              <>
                <div className="x-kicker">How to explore</div>
                <p className="muted">
                  Select <span className="x-term static">underlined words</span>, cards and diagram parts to have them explained here.
                </p>
                <p className="muted">Use Simple, Detailed and Technical to choose how deep the explanations go.</p>
                <p className="muted">Every demonstration is simulated with made-up data, and labelled so. Nothing you do here is sent anywhere.</p>
              </>
            )}
          </aside>
        </div>
      </div>
    </ExploreContext.Provider>
  );
}
