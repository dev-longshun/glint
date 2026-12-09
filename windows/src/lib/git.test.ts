import { describe, expect, it } from "vitest";
import { changeStarts, collapse, parseDiff, sides } from "./diff";
import { highlightLines, languageFor, splitHtmlLines } from "./highlight";
import { branchLabel, changeCount, gitTooltip } from "./gitInfo";
import type { GitStatus } from "./ipc";

const DIFF = [
  "diff --git a/a.ts b/a.ts",
  "index 1..2 100644",
  "--- a/a.ts",
  "+++ b/a.ts",
  "@@ -1,5 +1,5 @@",
  " one",
  "-two",
  "+2",
  "+--- not a header",
  " three",
  "-four",
  " five",
  "\\ No newline at end of file",
  "",
].join("\n");

describe("parseDiff", () => {
  it("numbers both sides and keeps body lines that look like headers", () => {
    const lines = parseDiff(DIFF);
    expect(lines.map((l) => `${l.kind}:${l.oldNo ?? ""}:${l.newNo ?? ""}:${l.text}`)).toEqual([
      "ctx:1:1:one",
      "del:2::two",
      "add::2:2",
      "add::3:--- not a header",
      "ctx:3:4:three",
      "del:4::four",
      "ctx:5:5:five",
    ]);
  });

  it("handles new files, CRLF and single-line hunks", () => {
    expect(parseDiff("@@ -0,0 +1,2 @@\n+a\r\n+b\n")).toEqual([
      { kind: "add", newNo: 1, text: "a" },
      { kind: "add", newNo: 2, text: "b" },
    ]);
    expect(parseDiff("@@ -1 +0,0 @@\n-gone\n")).toEqual([{ kind: "del", oldNo: 1, text: "gone" }]);
  });

  it("reassembles old and new files", () => {
    const s = sides(parseDiff(DIFF));
    expect(s.old).toEqual(["one", "two", "three", "four", "five"]);
    expect(s.new).toEqual(["one", "2", "--- not a header", "three", "five"]);
  });
});

describe("collapse", () => {
  const lines = parseDiff(
    "@@ -1,10 +1,10 @@\n a\n b\n c\n d\n-e\n+E\n f\n g\n h\n i\n j\n",
  );
  it("folds unchanged runs outside the context", () => {
    const rows = collapse(lines, 1);
    expect(rows).toEqual([
      { type: "gap", start: 0, end: 3 },
      { type: "line", index: 3 },
      { type: "line", index: 4 },
      { type: "line", index: 5 },
      { type: "line", index: 6 },
      { type: "gap", start: 7, end: 11 },
    ]);
  });
  it("expands a gap on request and never folds a single line", () => {
    expect(collapse(lines, 1, new Set([0])).filter((r) => r.type === "gap")).toEqual([{ type: "gap", start: 7, end: 11 }]);
    expect(collapse(lines, 2).filter((r) => r.type === "gap")).toEqual([
      { type: "gap", start: 0, end: 2 },
      { type: "gap", start: 8, end: 11 },
    ]);
    expect(collapse(lines, 3).filter((r) => r.type === "gap")).toEqual([{ type: "gap", start: 9, end: 11 }]);
  });
  it("finds the start of each block of changes", () => {
    expect(changeStarts(parseDiff(DIFF))).toEqual([1, 5]);
  });
});

describe("highlight", () => {
  it("picks languages by extension and file name", () => {
    expect(languageFor("src/App.tsx")).toBe("typescript");
    expect(languageFor("windows/src-tauri/src/git.rs")).toBe("rust");
    expect(languageFor("Dockerfile")).toBe("dockerfile");
    expect(languageFor("run.PS1")).toBe("powershell");
    expect(languageFor("LICENSE")).toBeNull();
  });
  it("reopens spans across line breaks", () => {
    expect(splitHtmlLines('<span class="c">/* a\nb */</span> x\ny')).toEqual([
      '<span class="c">/* a</span>',
      '<span class="c">b */</span> x',
      "y",
    ]);
  });
  it("keeps one self-contained line per input line", () => {
    const out = highlightLines(["/* start", "still comment */", "const x = '<b>';"], "typescript");
    expect(out).toHaveLength(3);
    expect(out[1]).toContain("hljs-comment");
    expect(out[2]).toContain("&lt;b&gt;");
    for (const l of out) expect(l.split("<span").length).toBe(l.split("</span>").length);
    expect(highlightLines(["a < b"], null)).toEqual(["a &lt; b"]);
  });
});

describe("gitInfo", () => {
  const s: GitStatus = {
    root: "C:\\code\\glint",
    branch: "main",
    head: "abc1234",
    upstream: "origin/main",
    ahead: 2,
    behind: 0,
    changed: 3,
    untracked: 1,
    conflicts: 0,
  };
  it("counts and labels", () => {
    expect(changeCount(s)).toBe(4);
    expect(branchLabel(s)).toBe("main");
    expect(branchLabel({ ...s, branch: null })).toBe("@abc1234");
    expect(gitTooltip(s)).toContain("领先 2");
    expect(gitTooltip({ ...s, changed: 0, untracked: 0, upstream: null })).toContain("没有改动");
  });
});
