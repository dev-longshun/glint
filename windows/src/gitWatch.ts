// Git status per directory, for the sidebar cards and the tab bar. Each
// workspace is read at its focused pane's directory (`panes[id].cwd`):
// the selected one every few seconds, the rest less often, everything less
// still while Glint is in the background. Hook events (an agent editing
// files) and directory changes refresh right away.
import { create } from "zustand";
import { ipc, type GitStatus } from "./lib/ipc";
import { currentCwd, useStore, visiblePaneId } from "./store";
import { peekSession } from "./terminal/session";

interface GitState {
  /** null = looked, not a repository; missing = not looked yet. */
  byCwd: Record<string, GitStatus | null>;
}

export const useGit = create<GitState>(() => ({ byCwd: {} }));

const SELECTED_MS = 3_000;
const OTHERS_MS = 15_000;
const BACKGROUND_MS = 60_000;

const inflight = new Set<string>();
const lastAt = new Map<string, number>();

function same(a: GitStatus | null | undefined, b: GitStatus | null) {
  return JSON.stringify(a) === JSON.stringify(b);
}

export async function refreshGit(cwd: string) {
  if (!cwd || inflight.has(cwd)) return;
  inflight.add(cwd);
  lastAt.set(cwd, Date.now());
  try {
    const status = await ipc.gitStatus(cwd).catch(() => null);
    const cur = useGit.getState().byCwd;
    if (!(cwd in cur) || !same(cur[cwd], status)) useGit.setState({ byCwd: { ...cur, [cwd]: status } });
  } finally {
    inflight.delete(cwd);
  }
}

/** Directories to watch: selected workspace first. */
function wanted(): { cwd: string; selected: boolean }[] {
  const s = useStore.getState();
  const out = new Map<string, boolean>();
  for (const ws of s.workspaces) {
    const cwd = currentCwd(s, ws);
    out.set(cwd, (out.get(cwd) ?? false) || ws.id === s.selectedId);
  }
  return [...out].map(([cwd, selected]) => ({ cwd, selected }));
}

function tick() {
  const focused = useStore.getState().windowFocused;
  const now = Date.now();
  const list = wanted();
  for (const { cwd, selected } of list) {
    const every = !focused ? BACKGROUND_MS : selected ? SELECTED_MS : OTHERS_MS;
    if (now - (lastAt.get(cwd) ?? 0) >= every) void refreshGit(cwd);
  }
  // Forget directories no workspace points at any more.
  const keep = new Set(list.map((w) => w.cwd));
  const cur = useGit.getState().byCwd;
  if (Object.keys(cur).some((k) => !keep.has(k))) {
    useGit.setState({ byCwd: Object.fromEntries(Object.entries(cur).filter(([k]) => keep.has(k))) });
    for (const k of [...lastAt.keys()]) if (!keep.has(k)) lastAt.delete(k);
  }
}

const nudges = new Map<string, number>();

/** Something may have changed files in this pane's directory (agent hook): refresh soon. */
export function nudgeGitForPane(paneId: string) {
  const cwd = useStore.getState().panes[paneId]?.cwd;
  if (!cwd) return;
  window.clearTimeout(nudges.get(cwd));
  nudges.set(
    cwd,
    window.setTimeout(() => {
      nudges.delete(cwd);
      void refreshGit(cwd);
    }, 800),
  );
}

export function startGitWatch(): () => void {
  const timer = window.setInterval(tick, 1000);
  // New directory (cd, new workspace, switching panes) → read it now.
  const unsub = useStore.subscribe((s, prev) => {
    if (s.workspaces === prev.workspaces && s.panes === prev.panes && s.windowFocused === prev.windowFocused) return;
    const known = useGit.getState().byCwd;
    for (const { cwd } of wanted()) if (!(cwd in known)) void refreshGit(cwd);
    // Coming back to Glint: catch up on the selected workspace at once.
    if (s.windowFocused && !prev.windowFocused) {
      for (const w of wanted()) if (w.selected) void refreshGit(w.cwd);
    }
  });
  tick();
  return () => {
    window.clearInterval(timer);
    unsub();
  };
}

/** Status for a workspace's focused directory. */
export function useWorkspaceGit(wsId: string): GitStatus | null {
  const cwd = useStore((s) => {
    const ws = s.workspaces.find((w) => w.id === wsId);
    return ws ? currentCwd(s, ws) : "";
  });
  return useGit((g) => g.byCwd[cwd] ?? null);
}

/** Open (or close) the review overlay for the selected workspace's repository. */
export async function toggleReview() {
  const s = useStore.getState();
  if (s.reviewRoot) {
    s.setReview(null);
    const pane = visiblePaneId(s);
    if (pane) peekSession(pane)?.focus();
    return;
  }
  const ws = s.workspaces.find((w) => w.id === s.selectedId);
  if (!ws) return;
  const cwd = currentCwd(s, ws);
  const status = useGit.getState().byCwd[cwd] ?? (await ipc.gitStatus(cwd).catch(() => null));
  if (status) useStore.getState().setReview(status.root);
  else useStore.getState().flash("当前目录不是 Git 仓库");
}
