// Split layout of one tab: a binary tree whose leaves are terminals (panes).
// Pure functions only, so the store and the tests share them.

/** `row`: a | b side by side; `col`: a above b. */
export type SplitDir = "row" | "col";

export type PaneNode =
  | { type: "leaf"; id: string }
  | { type: "split"; dir: SplitDir; ratio: number; a: PaneNode; b: PaneNode };

/** Address of a node: "" is the root, then "a" / "b" per level. */
export type NodePath = string;

export type FocusDir = "left" | "right" | "up" | "down";

export const MIN_RATIO = 0.1;
export const MAX_RATIO = 0.9;

export function leaf(id: string): PaneNode {
  return { type: "leaf", id };
}

/** Pane ids in reading order (left→right, top→bottom). */
export function leaves(node: PaneNode): string[] {
  return node.type === "leaf" ? [node.id] : [...leaves(node.a), ...leaves(node.b)];
}

export function hasLeaf(node: PaneNode, id: string): boolean {
  return node.type === "leaf" ? node.id === id : hasLeaf(node.a, id) || hasLeaf(node.b, id);
}

/** Replace leaf `target` with a split holding it (first) and `newId` (second). */
export function splitLeaf(node: PaneNode, target: string, newId: string, dir: SplitDir): PaneNode {
  if (node.type === "leaf") {
    return node.id === target ? { type: "split", dir, ratio: 0.5, a: node, b: leaf(newId) } : node;
  }
  const a = splitLeaf(node.a, target, newId, dir);
  const b = a === node.a ? splitLeaf(node.b, target, newId, dir) : node.b;
  return a === node.a && b === node.b ? node : { ...node, a, b };
}

/**
 * Remove leaf `target`; its sibling takes the parent's place. Returns null
 * when the tree was that single leaf.
 */
export function removeLeaf(node: PaneNode, target: string): PaneNode | null {
  if (node.type === "leaf") return node.id === target ? null : node;
  if (node.a.type === "leaf" && node.a.id === target) return node.b;
  if (node.b.type === "leaf" && node.b.id === target) return node.a;
  const a = removeLeaf(node.a, target);
  if (a !== node.a) return a ? { ...node, a } : node.b;
  const b = removeLeaf(node.b, target);
  if (b !== node.b) return b ? { ...node, b } : node.a;
  return node;
}

export function setRatioAt(node: PaneNode, path: NodePath, ratio: number): PaneNode {
  if (node.type === "leaf") return node;
  if (path === "") {
    const r = Math.min(MAX_RATIO, Math.max(MIN_RATIO, ratio));
    return r === node.ratio ? node : { ...node, ratio: r };
  }
  const [head, rest] = [path[0], path.slice(1)];
  if (head === "a") {
    const a = setRatioAt(node.a, rest, ratio);
    return a === node.a ? node : { ...node, a };
  }
  const b = setRatioAt(node.b, rest, ratio);
  return b === node.b ? node : { ...node, b };
}

interface Rect {
  x: number;
  y: number;
  w: number;
  h: number;
}

/** Leaf rectangles in a unit square (dividers ignored). */
export function layout(node: PaneNode, r: Rect = { x: 0, y: 0, w: 1, h: 1 }): Map<string, Rect> {
  const out = new Map<string, Rect>();
  const walk = (n: PaneNode, rect: Rect) => {
    if (n.type === "leaf") {
      out.set(n.id, rect);
      return;
    }
    if (n.dir === "row") {
      const wa = rect.w * n.ratio;
      walk(n.a, { ...rect, w: wa });
      walk(n.b, { ...rect, x: rect.x + wa, w: rect.w - wa });
    } else {
      const ha = rect.h * n.ratio;
      walk(n.a, { ...rect, h: ha });
      walk(n.b, { ...rect, y: rect.y + ha, h: rect.h - ha });
    }
  };
  walk(node, r);
  return out;
}

const EPS = 1e-6;

/** The pane next to `from` in direction `dir`, or null at the edge. */
export function neighbor(node: PaneNode, from: string, dir: FocusDir): string | null {
  const rects = layout(node);
  const src = rects.get(from);
  if (!src) return null;
  const horizontal = dir === "left" || dir === "right";
  let best: { id: string; gap: number; overlap: number } | null = null;
  for (const [id, r] of rects) {
    if (id === from) continue;
    let gap: number;
    switch (dir) {
      case "left":
        gap = src.x - (r.x + r.w);
        break;
      case "right":
        gap = r.x - (src.x + src.w);
        break;
      case "up":
        gap = src.y - (r.y + r.h);
        break;
      case "down":
        gap = r.y - (src.y + src.h);
        break;
    }
    if (gap < -EPS) continue;
    const overlap = horizontal
      ? Math.min(src.y + src.h, r.y + r.h) - Math.max(src.y, r.y)
      : Math.min(src.x + src.w, r.x + r.w) - Math.max(src.x, r.x);
    if (overlap <= EPS) continue;
    if (!best || gap < best.gap - EPS || (Math.abs(gap - best.gap) <= EPS && overlap > best.overlap)) {
      best = { id, gap, overlap };
    }
  }
  return best?.id ?? null;
}

/** Loose check for trees read from disk. */
export function isPaneNode(v: unknown): v is PaneNode {
  if (!v || typeof v !== "object") return false;
  const n = v as Record<string, unknown>;
  if (n.type === "leaf") return typeof n.id === "string" && n.id.length > 0;
  return (
    n.type === "split" &&
    (n.dir === "row" || n.dir === "col") &&
    typeof n.ratio === "number" &&
    isPaneNode(n.a) &&
    isPaneNode(n.b)
  );
}
