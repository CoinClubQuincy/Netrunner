import { useMemo } from "react";
import { layoutColumns, type GoalGraph, type GraphCondition, type GraphNode } from "../contracts/graph";

export const CONDITION_STYLE: Record<GraphCondition, { color: string; dash?: string; label: string }> = {
  advance: { color: "#8a8d97", label: "advance" },
  success: { color: "#80BBA4", label: "success" },
  failure: { color: "#F34B65", label: "failure" },
  dependency: { color: "#8FA8D8", dash: "5 4", label: "depends on" },
  reassess: { color: "#D8AC75", dash: "6 5", label: "reassess" },
};

const W = 210;
const H = 78;
const COL_GAP = 96;
const ROW_GAP = 30;
const PAD = 40;

interface Props {
  graph: GoalGraph;
  selected?: string;
  onSelect?(id: string): void;
  compact?: boolean;
  /** Shrink to the container's width (never enlarge). Off shows the map at natural size. */
  fit?: boolean;
}

function kindLabel(n: GraphNode): string {
  if (n.kind === "start") return "Start";
  if (n.kind === "end") return "End · protected";
  return n.role === "evaluator" ? "Evaluation" : "Step";
}

function clip(s: string, n: number): string {
  const a = Array.from(s);
  return a.length > n ? a.slice(0, n - 1).join("") + "…" : s;
}

/** Draws a planning graph: start on the left, protected end on the right, feedback links as arcs. */
export function GraphCanvas({ graph, selected, onSelect, compact, fit = true }: Props) {
  const scale = compact ? 0.82 : 1;
  const { pos, width, height, depthOf } = useMemo(() => {
    const columns = layoutColumns(graph);
    const pos = new Map<string, { x: number; y: number }>();
    const depthOf = new Map<string, number>();
    const tallest = Math.max(1, ...columns.map((c) => c.length));
    const height = PAD * 2 + tallest * H + (tallest - 1) * ROW_GAP + 70;
    columns.forEach((col, ci) => {
      const colHeight = col.length * H + (col.length - 1) * ROW_GAP;
      const top = (height - 70 - colHeight) / 2;
      col.forEach((id, ri) => {
        pos.set(id, { x: PAD + ci * (W + COL_GAP), y: top + ri * (H + ROW_GAP) });
        depthOf.set(id, ci);
      });
    });
    const width = PAD * 2 + columns.length * W + (columns.length - 1) * COL_GAP;
    return { pos, width, height, depthOf };
  }, [graph]);

  const edges = graph.edges.map((e, i) => {
    const a = pos.get(e.from);
    const b = pos.get(e.to);
    if (!a || !b) return null;
    const style = CONDITION_STYLE[e.condition];
    const forward = (depthOf.get(e.to) ?? 0) > (depthOf.get(e.from) ?? 0);
    let d: string;
    let lx: number;
    let ly: number;
    if (forward) {
      const x1 = a.x + W;
      const y1 = a.y + H / 2;
      const x2 = b.x - 6;
      const y2 = b.y + H / 2;
      const mx = (x1 + x2) / 2;
      d = `M ${x1} ${y1} C ${mx} ${y1}, ${mx} ${y2}, ${x2} ${y2}`;
      lx = mx;
      ly = (y1 + y2) / 2 - 6;
    } else {
      // Feedback: an arc below both cards, deeper for longer jumps so labels do not collide.
      const x1 = a.x + W / 2;
      const y1 = a.y + H;
      const x2 = b.x + W / 2 + (e.from === e.to ? 30 : 0);
      const y2 = b.y + H + 6;
      const span = Math.abs((depthOf.get(e.from) ?? 0) - (depthOf.get(e.to) ?? 0));
      const drop = 34 + span * 16 + (i % 3) * 6;
      const yb = Math.max(y1, y2) + drop;
      d = `M ${x1} ${y1} C ${x1} ${yb}, ${x2} ${yb}, ${x2} ${y2}`;
      lx = (x1 + x2) / 2;
      ly = yb - drop * 0.25 + 4;
    }
    return (
      <g className="edge" key={e.id}>
        <path d={d} stroke={style.color} strokeDasharray={style.dash} markerEnd={`url(#arrow-${e.condition})`} />
        {!compact && (
          <text x={lx} y={ly} fill={style.color} textAnchor="middle">
            {style.label}
          </text>
        )}
      </g>
    );
  });

  return (
    <svg
      width={fit ? "100%" : width * scale}
      height={fit ? undefined : height * scale}
      style={fit ? { maxWidth: width * scale, minWidth: Math.min(width * scale, Math.max(560, width * scale * 0.65)), height: "auto" } : undefined}
      viewBox={`0 0 ${width} ${height}`}
      role="img"
      aria-label={`Plan map: ${graph.title}, ${graph.nodes.length} cards, ${graph.edges.length} links`}
    >
      <defs>
        {(Object.keys(CONDITION_STYLE) as GraphCondition[]).map((c) => (
          <marker key={c} id={`arrow-${c}`} viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
            <path d="M 0 0 L 10 5 L 0 10 z" fill={CONDITION_STYLE[c].color} />
          </marker>
        ))}
      </defs>
      {edges}
      {graph.nodes.map((n) => {
        const p = pos.get(n.id);
        if (!p) return null;
        const depth = n.parent ? 1 + ancestors(graph, n) : 0;
        return (
          <g
            key={n.id}
            className={`node ${n.kind}${selected === n.id ? " sel" : ""}`}
            transform={`translate(${p.x}, ${p.y})`}
            onClick={() => onSelect?.(n.id)}
            onKeyDown={(ev) => {
              if (ev.key === "Enter" || ev.key === " ") {
                ev.preventDefault();
                onSelect?.(n.id);
              }
            }}
            tabIndex={onSelect ? 0 : -1}
            role={onSelect ? "button" : undefined}
            aria-pressed={onSelect ? selected === n.id : undefined}
            aria-label={`${kindLabel(n)}: ${n.title}. Role ${n.role}, state ${n.state}.`}
            style={{ cursor: onSelect ? "pointer" : "default" }}
          >
            <rect width={W} height={H} rx={10} />
            {depth > 0 && <rect x={6} y={6} width={3} height={H - 12} rx={1.5} fill="#8FA8D8" stroke="none" />}
            <text className="kind" x={14} y={20}>
              {kindLabel(n)}
              {depth > 0 ? ` · nested ${depth}` : ""}
            </text>
            <text className="title" x={14} y={42}>
              {clip(n.title, 26)}
            </text>
            <text className="meta" x={14} y={62}>
              {n.role} · {n.state}
            </text>
            <circle cx={W - 16} cy={18} r={4} fill={stateColor(n.state)} />
          </g>
        );
      })}
    </svg>
  );
}

function ancestors(g: GoalGraph, n: GraphNode): number {
  let count = 0;
  let p = n.parent;
  const seen = new Set<string>();
  while (p && !seen.has(p) && count < 32) {
    seen.add(p);
    count++;
    p = g.nodes.find((x) => x.id === p)?.parent;
  }
  return count - 1;
}

export function stateColor(state: GraphNode["state"]): string {
  switch (state) {
    case "accepted":
      return "#80BBA4";
    case "active":
      return "#8FA8D8";
    case "blocked":
    case "rejected":
      return "#F34B65";
    case "ready":
      return "#D8AC75";
    default:
      return "#4a4d55";
  }
}

export function Legend() {
  return (
    <div className="legend" aria-hidden="true">
      {(Object.keys(CONDITION_STYLE) as GraphCondition[]).map((c) => (
        <span key={c}>
          <i style={{ background: CONDITION_STYLE[c].color }} />
          {CONDITION_STYLE[c].label}
        </span>
      ))}
    </div>
  );
}
