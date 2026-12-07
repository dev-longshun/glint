import { describe, expect, it } from "vitest";
import { hasLeaf, isPaneNode, leaf, leaves, neighbor, removeLeaf, setRatioAt, splitLeaf, type PaneNode } from "./paneTree";

// a | (b / c)
function sample(): PaneNode {
  let t = leaf("a");
  t = splitLeaf(t, "a", "b", "row");
  t = splitLeaf(t, "b", "c", "col");
  return t;
}

describe("paneTree", () => {
  it("splits and lists leaves in reading order", () => {
    const t = sample();
    expect(leaves(t)).toEqual(["a", "b", "c"]);
    expect(hasLeaf(t, "c")).toBe(true);
    expect(hasLeaf(t, "z")).toBe(false);
  });

  it("removing a leaf promotes its sibling", () => {
    const t = sample();
    expect(removeLeaf(t, "b")).toEqual({ type: "split", dir: "row", ratio: 0.5, a: leaf("a"), b: leaf("c") });
    expect(removeLeaf(t, "a")).toEqual({ type: "split", dir: "col", ratio: 0.5, a: leaf("b"), b: leaf("c") });
    expect(removeLeaf(leaf("a"), "a")).toBeNull();
    expect(removeLeaf(t, "zzz")).toBe(t);
  });

  it("sets ratios by path and clamps them", () => {
    const t = setRatioAt(sample(), "b", 0.02);
    expect(t.type === "split" && t.b.type === "split" && t.b.ratio).toBe(0.1);
    const u = setRatioAt(t, "", 0.7);
    expect(u.type === "split" && u.ratio).toBe(0.7);
  });

  it("finds neighbours geometrically", () => {
    const t = sample();
    expect(neighbor(t, "a", "right")).toBe("b"); // b and c tie on gap/overlap: first wins
    expect(neighbor(t, "c", "left")).toBe("a");
    expect(neighbor(t, "b", "down")).toBe("c");
    expect(neighbor(t, "c", "up")).toBe("b");
    expect(neighbor(t, "a", "left")).toBeNull();
    expect(neighbor(t, "b", "up")).toBeNull();
  });

  it("prefers the pane with more overlap", () => {
    // (a / b) | c, with a taller than b
    let t: PaneNode = splitLeaf(leaf("a"), "a", "c", "row");
    t = splitLeaf(t, "a", "b", "col");
    t = setRatioAt(t, "a", 0.8);
    expect(neighbor(t, "c", "left")).toBe("a");
  });

  it("validates stored trees", () => {
    expect(isPaneNode(sample())).toBe(true);
    expect(isPaneNode({ type: "leaf" })).toBe(false);
    expect(isPaneNode({ type: "split", dir: "row", ratio: 0.5, a: { type: "leaf", id: "x" } })).toBe(false);
  });
});
