import type { DiagramLink, DiagramNode } from "./content";

const NW = 196;
const NH = 66;

interface Props {
  title: string;
  nodes: DiagramNode[];
  links: DiagramLink[];
  selected?: string;
  onSelect?(id: string): void;
  /** Nodes outside this set are drawn dimmed as "not reachable". Undefined: all reachable. */
  reachable?: ReadonlySet<string>;
  /** Links drawn as carrying traffic, keyed "from>to". Undefined: none highlighted. */
  active?: ReadonlySet<string>;
  height?: number;
  /** Shown instead of the subtitle on nodes outside `reachable`; omit to keep the subtitle. */
  dimLabel?: string;
}

export const linkKey = (l: { from: string; to: string }) => `${l.from}>${l.to}`;

/** An interactive node-and-link diagram: nodes are buttons; active links animate unless reduced motion is on. */
export function Diagram({ title, nodes, links, selected, onSelect, reachable, active, height = 440, dimLabel }: Props) {
  const at = new Map(nodes.map((n) => [n.id, n]));
  return (
    <svg className="x-diagram" viewBox={`0 0 820 ${height}`} role="group" aria-label={title}>
      <defs>
        <marker id="x-arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 0 L 10 5 L 0 10 z" fill="var(--border-strong)" />
        </marker>
        <marker id="x-arrow-on" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 0 L 10 5 L 0 10 z" fill="var(--accent)" />
        </marker>
      </defs>
      {links.map((l) => {
        const a = at.get(l.from);
        const b = at.get(l.to);
        if (!a || !b) return null;
        const on = active?.has(linkKey(l)) ?? false;
        const dim = reachable !== undefined && !(reachable.has(l.from) && reachable.has(l.to));
        const [x1, y1, x2, y2] = clipToBoxes(a, b);
        const id = `x-path-${l.from}-${l.to}`;
        return (
          <g key={linkKey(l)} className={`x-link${on ? " on" : ""}${dim ? " dim" : ""}`}>
            <path id={id} d={`M ${x1} ${y1} L ${x2} ${y2}`} markerEnd={on ? "url(#x-arrow-on)" : "url(#x-arrow)"} />
            <text x={(x1 + x2) / 2} y={(y1 + y2) / 2 - 8} textAnchor="middle">
              {l.label}
            </text>
            {on && (
              <circle className="x-packet" r="4">
                <animateMotion dur="1.8s" repeatCount="indefinite">
                  <mpath href={`#${id}`} />
                </animateMotion>
              </circle>
            )}
          </g>
        );
      })}
      {nodes.map((n) => {
        const dim = reachable !== undefined && !reachable.has(n.id);
        return (
          <g
            key={n.id}
            className={`x-node z-${n.zone}${selected === n.id ? " sel" : ""}${dim ? " dim" : ""}`}
            transform={`translate(${n.x - NW / 2}, ${n.y - NH / 2})`}
            role="button"
            tabIndex={onSelect ? 0 : -1}
            aria-pressed={selected === n.id}
            aria-label={`${n.label}: ${n.sub}${dim && dimLabel ? `. ${dimLabel}.` : ""}`}
            onClick={() => onSelect?.(n.id)}
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === " ") {
                e.preventDefault();
                onSelect?.(n.id);
              }
            }}
          >
            <rect width={NW} height={NH} rx="10" />
            <text x="14" y="27" className="t">
              {n.label}
            </text>
            <text x="14" y="47" className="s">
              {dim && dimLabel ? dimLabel : n.sub}
            </text>
          </g>
        );
      })}
    </svg>
  );
}

/** Line endpoints on the edges of the two node boxes, so arrows do not hide under nodes. */
function clipToBoxes(a: DiagramNode, b: DiagramNode): [number, number, number, number] {
  const edge = (from: DiagramNode, to: DiagramNode): [number, number] => {
    const dx = to.x - from.x;
    const dy = to.y - from.y;
    const sx = dx === 0 ? Infinity : NW / 2 / Math.abs(dx);
    const sy = dy === 0 ? Infinity : NH / 2 / Math.abs(dy);
    const s = Math.min(sx, sy) + 0.04;
    return [from.x + dx * s, from.y + dy * s];
  };
  const [x1, y1] = edge(a, b);
  const [x2, y2] = edge(b, a);
  return [x1, y1, x2, y2];
}
