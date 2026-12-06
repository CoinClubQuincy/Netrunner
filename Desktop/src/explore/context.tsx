import { createContext, useContext, type ReactNode } from "react";
import { layers, term, type ChapterId, type Depth, type Evidence, type Layered } from "./content";

/** What the side panel explains: a term, a diagram part or a card the reader selected. */
export interface Note {
  title: string;
  text: Layered;
  evidence?: Evidence[];
  shared?: boolean;
}

export interface ExploreApi {
  depth: Depth;
  note?: Note;
  explain(note: Note | undefined): void;
  goTo(chapter: ChapterId): void;
}

export const ExploreContext = createContext<ExploreApi | null>(null);

export function useExplore(): ExploreApi {
  const api = useContext(ExploreContext);
  if (!api) throw new Error("useExplore outside Explore Mode");
  return api;
}

export function noteFor(title: string, text: Layered, extra: Partial<Note> = {}): Note {
  return { title, text, ...extra };
}

/** Layered paragraphs for the current depth. */
export function Text({ text, className }: { text: Layered; className?: string }) {
  const { depth } = useExplore();
  return (
    <>
      {layers(text, depth).map((p, i) => (
        <p key={i} className={`${className ?? ""}${i > 0 ? " x-deeper" : ""}`}>
          {p}
        </p>
      ))}
    </>
  );
}

/** An inline glossary word: selecting it explains the term in the side panel. */
export function T({ id, children }: { id: string; children?: ReactNode }) {
  const { explain } = useExplore();
  const t = term(id);
  return (
    <button type="button" className="x-term" onClick={() => explain(noteFor(t.term, t.text, { shared: t.shared }))}>
      {children ?? t.term.toLowerCase()}
    </button>
  );
}
