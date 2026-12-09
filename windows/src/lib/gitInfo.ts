// Labels for a repository's status (sidebar card, tab bar chip).
import type { GitStatus } from "./ipc";

/** Files that differ from HEAD: tracked changes, untracked files, conflicts. */
export function changeCount(s: GitStatus): number {
  return s.changed + s.untracked + s.conflicts;
}

/** Branch name, or the commit for a detached HEAD. */
export function branchLabel(s: GitStatus): string {
  return s.branch ?? (s.head ? `@${s.head}` : "HEAD");
}

/** Multi-line tooltip: root, branch vs upstream, what changed. */
export function gitTooltip(s: GitStatus): string {
  const lines = [s.root, `分支：${branchLabel(s)}${s.branch ? "" : "（分离 HEAD）"}`];
  if (s.upstream) {
    const sync =
      s.ahead || s.behind
        ? [s.ahead ? `领先 ${s.ahead}` : "", s.behind ? `落后 ${s.behind}` : ""].filter(Boolean).join("，")
        : "已同步";
    lines.push(`上游：${s.upstream}（${sync}）`);
  }
  const parts = [
    s.changed ? `${s.changed} 个文件有改动` : "",
    s.untracked ? `${s.untracked} 个新文件` : "",
    s.conflicts ? `${s.conflicts} 个冲突` : "",
  ].filter(Boolean);
  lines.push(parts.length ? parts.join("，") : "没有改动");
  return lines.join("\n");
}
