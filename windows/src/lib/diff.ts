// Unified diff → rows for the review window. Git is asked for the whole file
// as context (-U1000000), so one load serves both "changes only" (context
// collapsed around each change) and "whole file".

export type DiffKind = "ctx" | "add" | "del";

export interface DiffLine {
  kind: DiffKind;
  /** 1-based line number in the old file (ctx / del). */
  oldNo?: number;
  /** 1-based line number in the new file (ctx / add). */
  newNo?: number;
  text: string;
}

const HUNK = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/;

/** Body lines of every hunk; file headers and "\ No newline" markers are dropped. */
export function parseDiff(text: string): DiffLine[] {
  const out: DiffLine[] = [];
  let oldNo = 0;
  let newNo = 0;
  let oldLeft = 0;
  let newLeft = 0;
  for (const raw of text.split("\n")) {
    const line = raw.endsWith("\r") ? raw.slice(0, -1) : raw;
    if (oldLeft <= 0 && newLeft <= 0) {
      // Between hunks: only a hunk header starts the next one.
      const m = HUNK.exec(line);
      if (!m) continue;
      oldNo = Number(m[1]);
      oldLeft = m[2] === undefined ? 1 : Number(m[2]);
      newNo = Number(m[3]);
      newLeft = m[4] === undefined ? 1 : Number(m[4]);
      // "-0,0" / "+0,0": that side is empty; numbering starts at 1.
      if (oldLeft === 0) oldNo += 1;
      if (newLeft === 0) newNo += 1;
      continue;
    }
    const c = line[0];
    const body = line.slice(1);
    if (c === " ") {
      out.push({ kind: "ctx", oldNo: oldNo++, newNo: newNo++, text: body });
      oldLeft--;
      newLeft--;
    } else if (c === "-") {
      out.push({ kind: "del", oldNo: oldNo++, text: body });
      oldLeft--;
    } else if (c === "+") {
      out.push({ kind: "add", newNo: newNo++, text: body });
      newLeft--;
    } else if (c === "\\") {
      // "\ No newline at end of file"
    } else if (line === "") {
      // An empty context line whose leading space was stripped by an editor/transport.
      out.push({ kind: "ctx", oldNo: oldNo++, newNo: newNo++, text: "" });
      oldLeft--;
      newLeft--;
    }
  }
  return out;
}

/** The old and new file reassembled from the diff, for syntax highlighting. */
export function sides(lines: DiffLine[]): { old: string[]; new: string[] } {
  const o: string[] = [];
  const n: string[] = [];
  for (const l of lines) {
    if (l.oldNo !== undefined) o[l.oldNo - 1] = l.text;
    if (l.newNo !== undefined) n[l.newNo - 1] = l.text;
  }
  return { old: Array.from(o, (x) => x ?? ""), new: Array.from(n, (x) => x ?? "") };
}

export type Row = { type: "line"; index: number } | { type: "gap"; start: number; end: number };

/**
 * Rows to show: changed lines with `context` lines around them; runs of
 * unchanged lines in between fold into a gap (start..end exclusive) unless
 * its start is in `expanded`. Folding a single line isn't worth a gap row.
 */
export function collapse(lines: DiffLine[], context: number, expanded: ReadonlySet<number> = new Set()): Row[] {
  const keep = new Array<boolean>(lines.length).fill(false);
  lines.forEach((l, i) => {
    if (l.kind === "ctx") return;
    for (let j = Math.max(0, i - context); j <= Math.min(lines.length - 1, i + context); j++) keep[j] = true;
  });
  const rows: Row[] = [];
  let i = 0;
  while (i < lines.length) {
    if (keep[i]) {
      rows.push({ type: "line", index: i++ });
      continue;
    }
    let end = i;
    while (end < lines.length && !keep[end]) end++;
    if (end - i < 2 || expanded.has(i)) {
      for (let j = i; j < end; j++) rows.push({ type: "line", index: j });
    } else {
      rows.push({ type: "gap", start: i, end });
    }
    i = end;
  }
  return rows;
}

/** Indices of the first line of each block of changes, for next / previous change. */
export function changeStarts(lines: DiffLine[]): number[] {
  const out: number[] = [];
  lines.forEach((l, i) => {
    if (l.kind !== "ctx" && (i === 0 || lines[i - 1].kind === "ctx")) out.push(i);
  });
  return out;
}
