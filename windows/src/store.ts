// App state: workspaces → tabs → split panes (one terminal each), settings,
// agent status.
import { create } from "zustand";
import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
import { acknowledge, applyHook, type AgentKind, type AgentState } from "./lib/agentStatus";
import { baseName, ipc, type AgentScan, type Environment, type HookStatus } from "./lib/ipc";
import { DEFAULT_THEME_ID } from "./lib/themes";
import { noteFolderUse } from "./lib/folderStore";
import { isValidSessionId, permissionFlags, restoreCommand, restoreFlags } from "./lib/launchFlags";
import {
  hasLeaf,
  isPaneNode,
  leaf,
  leaves,
  neighbor,
  removeLeaf,
  setRatioAt,
  splitLeaf,
  type FocusDir,
  type NodePath,
  type PaneNode,
  type SplitDir,
} from "./lib/paneTree";

export interface Tab {
  id: string;
  /** Split layout; leaf ids are pane ids (GLINT_PANE_ID for hooks). */
  root: PaneNode;
  /** The pane that has (or last had) keyboard focus in this tab. */
  activePaneId: string;
}

/** What it takes to bring a pane's agent back after a restart. */
export interface AgentResume {
  kind: AgentKind;
  /** From the agent's hooks; without it Claude uses --continue, Codex --last. */
  session?: string;
  /** Whitelisted launch flags (permission mode etc.), canonical form. */
  flags: string[];
}

export interface PaneInfo {
  /** Last directory the shell reported (OSC 9;9 / OSC 7). */
  cwd?: string;
  /** Set by the program in the terminal (OSC 0/2), e.g. Claude Code. */
  title?: string;
  /** Present while an agent runs in this pane. */
  resume?: AgentResume;
  /** Typed into the shell once it starts, e.g. `claude`. Not persisted. */
  startup?: string;
}

export interface Workspace {
  id: string;
  name: string;
  cwd: string;
  tabs: Tab[];
  activeTabId: string;
}

export type ShellChoice = "auto" | "pwsh" | "powershell" | "cmd" | "gitbash";
export type ImagePasteMode = "path" | "key";
export type RightPanelTab = "backlog" | "folders";

export interface Settings {
  themeId: string;
  fontSize: number;
  shell: ShellChoice;
  imagePaste: ImagePasteMode;
  autoInstallHooks: boolean;
  rightPanelOpen: boolean;
  rightPanelTab: RightPanelTab;
  sidebarWidth: number;
  /** Bring Claude Code / Codex sessions back when Glint starts. */
  restoreAgents: boolean;
  /** On restore, use the skip-permissions flag whatever the agent was started with. */
  restoreSkipClaude: boolean;
  restoreSkipCodex: boolean;
}

export const defaultSettings: Settings = {
  themeId: DEFAULT_THEME_ID,
  fontSize: 14,
  shell: "auto",
  imagePaste: "path",
  autoInstallHooks: true,
  rightPanelOpen: false,
  rightPanelTab: "backlog",
  sidebarWidth: 248,
  restoreAgents: true,
  restoreSkipClaude: false,
  restoreSkipCodex: false,
};

export interface AgentEvent {
  pane: string;
  hook: string;
  agent: string;
  session?: string;
  cwd?: string;
}

interface State {
  ready: boolean;
  env: Environment | null;
  workspaces: Workspace[];
  panes: Record<string, PaneInfo>;
  selectedId: string | null;
  settings: Settings;
  agents: Record<string, AgentState>;
  exited: Record<string, boolean>;
  windowFocused: boolean;
  toast: { text: string; key: number } | null;
  renamingId: string | null;
  inputBarFor: string | null;
  settingsOpen: boolean;
  composeOpen: boolean;
  /** Repository root shown in the review overlay. */
  reviewRoot: string | null;
  hookStatus: HookStatus[];

  init(env: Environment): Promise<void>;
  refreshHooks(autoInstall?: boolean): Promise<void>;
  newWorkspace(cwd: string, opts?: { name?: string; startup?: string; select?: boolean }): string;
  selectWorkspace(id: string): void;
  selectByIndex(i: number): void;
  renameWorkspace(id: string, name: string): void;
  closeWorkspace(id: string): void;
  newTab(startup?: string): void;
  selectTab(tabId: string): void;
  cycleTab(delta: number): void;
  closeTab(tabId: string): void;
  splitPane(dir: SplitDir): void;
  closePane(paneId: string): void;
  focusPane(paneId: string): void;
  /** False when there's nothing to move between (single pane), so the key goes to the terminal. */
  moveFocus(dir: FocusDir): boolean;
  setSplitRatio(tabId: string, path: NodePath, ratio: number): void;
  setPaneTitle(paneId: string, title: string): void;
  setPaneCwd(paneId: string, cwd: string): void;
  markExited(paneId: string, exited: boolean): void;
  handleAgentEvent(e: AgentEvent): void;
  /** Panes in `fresh` just started: an agent missing there may still be launching. */
  applyAgentScan(scan: AgentScan, fresh: Set<string>): void;
  acknowledgeVisible(): void;
  setWindowFocused(f: boolean): void;
  setSettings(patch: Partial<Settings>): void;
  flash(text: string): void;
  setRenaming(id: string | null): void;
  setInputBar(tabId: string | null): void;
  setSettingsOpen(open: boolean): void;
  setComposeOpen(open: boolean): void;
  setReview(root: string | null): void;
}

export const uid = () =>
  (crypto.randomUUID?.() ?? `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`).toUpperCase();

let saveTimer: number | undefined;
function scheduleSave() {
  window.clearTimeout(saveTimer);
  saveTimer = window.setTimeout(() => void saveNow(), 400);
}

/** Write state to disk right away (before the window closes). */
export async function saveNow() {
  window.clearTimeout(saveTimer);
  const s = useStore.getState();
  const panes: Record<string, Omit<PaneInfo, "startup">> = {};
  for (const w of s.workspaces) {
    for (const t of w.tabs) {
      for (const id of leaves(t.root)) {
        const { cwd, title, resume } = s.panes[id] ?? {};
        panes[id] = { cwd, title, resume };
      }
    }
  }
  await Promise.all([
    ipc.stateSave(
      "workspaces.json",
      JSON.stringify({ version: 2, selectedId: s.selectedId, workspaces: s.workspaces, panes }, null, 2),
    ),
    ipc.stateSave("settings.json", JSON.stringify(s.settings, null, 2)),
  ]).catch(() => {});
}

export function tabPanes(tab: Tab): string[] {
  return leaves(tab.root);
}

export function workspacePanes(ws: Workspace): string[] {
  return ws.tabs.flatMap((t) => leaves(t.root));
}

export function activeTab(ws: Workspace): Tab {
  return ws.tabs.find((t) => t.id === ws.activeTabId) ?? ws.tabs[0];
}

/** The pane with keyboard focus in the selected workspace. */
export function visiblePaneId(s: Pick<State, "workspaces" | "selectedId">): string | null {
  const w = s.workspaces.find((x) => x.id === s.selectedId);
  return w ? activeTab(w).activePaneId : null;
}

/** Every pane on screen (all splits of the selected tab). */
export function visiblePaneIds(s: Pick<State, "workspaces" | "selectedId">): string[] {
  const w = s.workspaces.find((x) => x.id === s.selectedId);
  return w ? leaves(activeTab(w).root) : [];
}

function locatePane(workspaces: Workspace[], paneId: string): { ws: Workspace; tab: Tab } | null {
  for (const ws of workspaces) {
    for (const tab of ws.tabs) {
      if (hasLeaf(tab.root, paneId)) return { ws, tab };
    }
  }
  return null;
}

function withTab(workspaces: Workspace[], tabId: string, fn: (t: Tab) => Tab): Workspace[] {
  return workspaces.map((w) =>
    w.tabs.some((t) => t.id === tabId) ? { ...w, tabs: w.tabs.map((t) => (t.id === tabId ? fn(t) : t)) } : w,
  );
}

function without<T>(rec: Record<string, T>, ids: string[]): Record<string, T> {
  const out = { ...rec };
  for (const id of ids) delete out[id];
  return out;
}

/** Where the focused shell of a workspace is; new tabs / splits open here, Git status is read here. */
export function currentCwd(s: Pick<State, "panes">, ws: Workspace): string {
  return s.panes[activeTab(ws).activePaneId]?.cwd ?? ws.cwd;
}

function sameFlags(a: string[], b: string[]) {
  return a.length === b.length && a.every((x, i) => x === b[i]);
}

/** Workspaces + panes from disk; v1 tabs (one terminal each) become single-pane tabs. */
function loadWorkspaces(parsed: any): { workspaces: Workspace[]; panes: Record<string, PaneInfo> } {
  const panes: Record<string, PaneInfo> = {};
  const workspaces: Workspace[] = [];
  const stored: Record<string, any> = parsed?.panes && typeof parsed.panes === "object" ? parsed.panes : {};
  for (const w of Array.isArray(parsed?.workspaces) ? parsed.workspaces : []) {
    if (!w?.id || !Array.isArray(w.tabs)) continue;
    const tabs: Tab[] = [];
    for (const t of w.tabs) {
      if (!t?.id) continue;
      const root: PaneNode = isPaneNode(t.root) ? t.root : leaf(t.id);
      const ids = leaves(root);
      for (const id of ids) {
        const p = stored[id] ?? {};
        const info: PaneInfo = {};
        if (typeof p.cwd === "string" && p.cwd) info.cwd = p.cwd;
        const title = typeof p.title === "string" ? p.title : t.root ? undefined : t.title;
        if (typeof title === "string" && title) info.title = title;
        const r = p.resume;
        if (r && (r.kind === "claude" || r.kind === "codex")) {
          const flags = Array.isArray(r.flags) ? r.flags.filter((f: unknown) => typeof f === "string") : [];
          info.resume = {
            kind: r.kind,
            session: isValidSessionId(r.session) ? r.session : undefined,
            flags: permissionFlags(r.kind, flags),
          };
        }
        panes[id] = info;
      }
      tabs.push({ id: t.id, root, activePaneId: ids.includes(t.activePaneId) ? t.activePaneId : ids[0] });
    }
    if (tabs.length === 0) continue;
    workspaces.push({
      id: w.id,
      name: w.name || baseName(w.cwd ?? ""),
      cwd: w.cwd,
      tabs,
      activeTabId: tabs.some((t) => t.id === w.activeTabId) ? w.activeTabId : tabs[0].id,
    });
  }
  return { workspaces, panes };
}

export const useStore = create<State>((set, get) => ({
  ready: false,
  env: null,
  workspaces: [],
  panes: {},
  selectedId: null,
  settings: defaultSettings,
  agents: {},
  exited: {},
  windowFocused: true,
  toast: null,
  renamingId: null,
  inputBarFor: null,
  settingsOpen: false,
  composeOpen: false,
  reviewRoot: null,
  hookStatus: [],

  async refreshHooks(autoInstall = false) {
    let status = await ipc.hooksStatus().catch(() => [] as HookStatus[]);
    if (autoInstall) {
      // Install for agents that are on this machine; update stale entries
      // (e.g. Glint moved). Leaves invalid config files alone.
      for (const h of status) {
        if (h.state === "notInstalled" || h.state === "stale") {
          await ipc.hooksInstall(h.agent).catch(() => {});
        }
      }
      status = await ipc.hooksStatus().catch(() => status);
    }
    set({ hookStatus: status });
  },

  async init(env) {
    let settings = defaultSettings;
    let workspaces: Workspace[] = [];
    let panes: Record<string, PaneInfo> = {};
    let selectedId: string | null = null;
    try {
      const raw = await ipc.stateLoad("settings.json");
      if (raw) settings = { ...defaultSettings, ...JSON.parse(raw) };
    } catch {
      /* keep defaults */
    }
    try {
      const raw = await ipc.stateLoad("workspaces.json");
      if (raw) {
        const parsed = JSON.parse(raw);
        ({ workspaces, panes } = loadWorkspaces(parsed));
        selectedId = workspaces.some((w) => w.id === parsed.selectedId) ? parsed.selectedId : workspaces[0]?.id ?? null;
      }
    } catch {
      /* start empty */
    }
    if (settings.restoreAgents) {
      // Typed into each pane's shell when the pane is first shown.
      for (const info of Object.values(panes)) {
        const r = info.resume;
        if (!r) continue;
        const skip = r.kind === "claude" ? settings.restoreSkipClaude : settings.restoreSkipCodex;
        info.startup = restoreCommand(r.kind, r.session, restoreFlags(r.kind, r.flags, skip));
      }
    }
    set({ env, settings, workspaces, panes, selectedId, ready: true });
    if (workspaces.length === 0) get().newWorkspace(env.home, { name: "主目录" });
  },

  newWorkspace(cwd, opts = {}) {
    const paneId = uid();
    const tab: Tab = { id: uid(), root: leaf(paneId), activePaneId: paneId };
    const ws: Workspace = { id: uid(), name: opts.name?.trim() || baseName(cwd), cwd, tabs: [tab], activeTabId: tab.id };
    set((s) => ({
      workspaces: [...s.workspaces, ws],
      panes: { ...s.panes, [paneId]: { cwd, startup: opts.startup } },
      selectedId: opts.select === false ? s.selectedId : ws.id,
    }));
    noteFolderUse(cwd);
    scheduleSave();
    get().acknowledgeVisible();
    return ws.id;
  },

  selectWorkspace(id) {
    const s = get();
    if (s.selectedId === id) return;
    const from = s.workspaces.find((w) => w.id === s.selectedId);
    const to = s.workspaces.find((w) => w.id === id);
    if (!to) return;
    if (from) noteFolderUse(from.cwd);
    noteFolderUse(to.cwd);
    set({ selectedId: id });
    scheduleSave();
    get().acknowledgeVisible();
  },

  selectByIndex(i) {
    const w = get().workspaces[i];
    if (w) get().selectWorkspace(w.id);
  },

  renameWorkspace(id, name) {
    const trimmed = name.trim();
    if (!trimmed) return;
    set((s) => ({ workspaces: s.workspaces.map((w) => (w.id === id ? { ...w, name: trimmed } : w)) }));
    scheduleSave();
  },

  closeWorkspace(id) {
    const s = get();
    const idx = s.workspaces.findIndex((w) => w.id === id);
    if (idx < 0) return;
    const ws = s.workspaces[idx];
    noteFolderUse(ws.cwd);
    const ids = workspacePanes(ws);
    for (const p of ids) void ipc.ptyKill(p);
    const rest = s.workspaces.filter((w) => w.id !== id);
    const selectedId = s.selectedId === id ? (rest[Math.min(idx, rest.length - 1)]?.id ?? null) : s.selectedId;
    set({
      workspaces: rest,
      selectedId,
      agents: without(s.agents, ids),
      panes: without(s.panes, ids),
      exited: without(s.exited, ids),
    });
    scheduleSave();
    get().acknowledgeVisible();
  },

  newTab(startup) {
    const s = get();
    const ws = s.workspaces.find((w) => w.id === s.selectedId);
    if (!ws) return;
    const paneId = uid();
    const tab: Tab = { id: uid(), root: leaf(paneId), activePaneId: paneId };
    set({
      workspaces: s.workspaces.map((w) => (w.id === ws.id ? { ...w, tabs: [...w.tabs, tab], activeTabId: tab.id } : w)),
      panes: { ...s.panes, [paneId]: { cwd: currentCwd(s, ws), startup } },
    });
    scheduleSave();
  },

  selectTab(tabId) {
    set((s) => ({
      workspaces: s.workspaces.map((w) => (w.tabs.some((t) => t.id === tabId) ? { ...w, activeTabId: tabId } : w)),
    }));
    scheduleSave();
    get().acknowledgeVisible();
  },

  cycleTab(delta) {
    const s = get();
    const ws = s.workspaces.find((w) => w.id === s.selectedId);
    if (!ws || ws.tabs.length < 2) return;
    const i = ws.tabs.findIndex((t) => t.id === ws.activeTabId);
    const next = ws.tabs[(i + delta + ws.tabs.length) % ws.tabs.length];
    get().selectTab(next.id);
  },

  closeTab(tabId) {
    const s = get();
    const ws = s.workspaces.find((w) => w.tabs.some((t) => t.id === tabId));
    if (!ws) return;
    if (ws.tabs.length === 1) {
      get().closeWorkspace(ws.id);
      return;
    }
    const tab = ws.tabs.find((t) => t.id === tabId)!;
    const ids = leaves(tab.root);
    for (const p of ids) void ipc.ptyKill(p);
    const i = ws.tabs.findIndex((t) => t.id === tabId);
    const tabs = ws.tabs.filter((t) => t.id !== tabId);
    const activeTabId = ws.activeTabId === tabId ? tabs[Math.min(i, tabs.length - 1)].id : ws.activeTabId;
    set({
      workspaces: s.workspaces.map((w) => (w.id === ws.id ? { ...w, tabs, activeTabId } : w)),
      agents: without(s.agents, ids),
      panes: without(s.panes, ids),
      exited: without(s.exited, ids),
    });
    scheduleSave();
    get().acknowledgeVisible();
  },

  splitPane(dir) {
    const s = get();
    const ws = s.workspaces.find((w) => w.id === s.selectedId);
    if (!ws) return;
    const tab = activeTab(ws);
    const paneId = uid();
    set({
      workspaces: withTab(s.workspaces, tab.id, (t) => ({
        ...t,
        root: splitLeaf(t.root, t.activePaneId, paneId, dir),
        activePaneId: paneId,
      })),
      panes: { ...s.panes, [paneId]: { cwd: currentCwd(s, ws) } },
    });
    scheduleSave();
  },

  closePane(paneId) {
    const s = get();
    const loc = locatePane(s.workspaces, paneId);
    if (!loc) return;
    const { tab } = loc;
    const root = removeLeaf(tab.root, paneId);
    if (!root) {
      get().closeTab(tab.id);
      return;
    }
    void ipc.ptyKill(paneId);
    const before = leaves(tab.root);
    const after = leaves(root);
    const activePaneId =
      tab.activePaneId === paneId ? after[Math.max(0, before.indexOf(paneId) - 1)] : tab.activePaneId;
    set({
      workspaces: withTab(s.workspaces, tab.id, (t) => ({ ...t, root, activePaneId })),
      agents: without(s.agents, [paneId]),
      panes: without(s.panes, [paneId]),
      exited: without(s.exited, [paneId]),
    });
    scheduleSave();
    get().acknowledgeVisible();
  },

  focusPane(paneId) {
    const s = get();
    const loc = locatePane(s.workspaces, paneId);
    if (!loc || loc.tab.activePaneId === paneId) return;
    set({ workspaces: withTab(s.workspaces, loc.tab.id, (t) => ({ ...t, activePaneId: paneId })) });
    scheduleSave();
  },

  moveFocus(dir) {
    const s = get();
    const ws = s.workspaces.find((w) => w.id === s.selectedId);
    if (!ws) return false;
    const tab = activeTab(ws);
    if (tab.root.type === "leaf") return false;
    const next = neighbor(tab.root, tab.activePaneId, dir);
    if (next) get().focusPane(next);
    return true;
  },

  setSplitRatio(tabId, path, ratio) {
    set((s) => ({ workspaces: withTab(s.workspaces, tabId, (t) => ({ ...t, root: setRatioAt(t.root, path, ratio) })) }));
    scheduleSave();
  },

  setPaneTitle(paneId, title) {
    set((s) => (s.panes[paneId] ? { panes: { ...s.panes, [paneId]: { ...s.panes[paneId], title } } } : {}));
  },

  setPaneCwd(paneId, cwd) {
    const info = get().panes[paneId];
    if (!info || info.cwd === cwd) return;
    set((s) => ({ panes: { ...s.panes, [paneId]: { ...s.panes[paneId], cwd } } }));
    scheduleSave();
  },

  markExited(paneId, exited) {
    set((s) => ({ exited: { ...s.exited, [paneId]: exited } }));
    if (exited) {
      // The agent is gone with its process.
      set((s) => {
        const info = s.panes[paneId];
        return {
          agents: without(s.agents, [paneId]),
          panes: info?.resume ? { ...s.panes, [paneId]: { ...info, resume: undefined } } : s.panes,
        };
      });
      scheduleSave();
    }
  },

  handleAgentEvent(e) {
    const s = get();
    if (!locatePane(s.workspaces, e.pane)) return;
    const kind: AgentKind = e.agent === "codex" ? "codex" : "claude";

    // Remember the session so a restart can resume it.
    const info = s.panes[e.pane] ?? {};
    const prev = info.resume?.kind === kind ? info.resume : undefined;
    const session = isValidSessionId(e.session) ? e.session : prev?.session;
    if (!prev || prev.session !== session) {
      set({ panes: { ...s.panes, [e.pane]: { ...info, resume: { kind, session, flags: prev?.flags ?? [] } } } });
      scheduleSave();
    }

    const visible = s.windowFocused && visiblePaneIds(s).includes(e.pane);
    const next = applyHook(s.agents[e.pane], e.hook, kind, Date.now(), visible);
    if (!next) return;
    set({ agents: { ...get().agents, [e.pane]: next } });
    const attention = ["justCompleted", "needsReply", "needsPermission", "failed"].includes(next.status);
    if (attention && !visible) void requestAttention();
  },

  applyAgentScan(scan, fresh) {
    const s = get();
    const found = new Map(scan.agents.map((a) => [a.pane, a]));
    let panes = s.panes;
    const update = (id: string, info: PaneInfo) => {
      if (panes === s.panes) panes = { ...s.panes };
      panes[id] = info;
    };
    for (const id of scan.panes) {
      const info = s.panes[id];
      if (!info) continue;
      const agent = found.get(id);
      if (!agent) {
        // Agent quit (/exit, Ctrl+C…): nothing to restore any more.
        if (info.resume && !fresh.has(id)) update(id, { ...info, resume: undefined });
        continue;
      }
      const flags = permissionFlags(agent.kind, agent.args);
      const r = info.resume;
      if (!r || r.kind !== agent.kind) update(id, { ...info, resume: { kind: agent.kind, flags } });
      else if (!sameFlags(r.flags, flags)) update(id, { ...info, resume: { ...r, flags } });
    }
    if (panes !== s.panes) {
      set({ panes });
      scheduleSave();
    }
  },

  acknowledgeVisible() {
    const s = get();
    if (!s.windowFocused) return;
    let agents = s.agents;
    for (const pane of visiblePaneIds(s)) {
      const cur = agents[pane];
      const next = cur && acknowledge(cur);
      if (next) agents = { ...agents, [pane]: next };
    }
    if (agents !== s.agents) set({ agents });
  },

  setWindowFocused(f) {
    set({ windowFocused: f });
    if (f) get().acknowledgeVisible();
  },

  setSettings(patch) {
    set((s) => ({ settings: { ...s.settings, ...patch } }));
    scheduleSave();
  },

  flash(text) {
    const key = Date.now();
    set({ toast: { text, key } });
    window.setTimeout(() => {
      if (get().toast?.key === key) set({ toast: null });
    }, 3500);
  },

  setRenaming: (id) => set({ renamingId: id }),
  setInputBar: (tabId) => set({ inputBarFor: tabId }),
  setSettingsOpen: (open) => set({ settingsOpen: open }),
  setComposeOpen: (open) => set({ composeOpen: open }),
  setReview: (root) => set({ reviewRoot: root }),
}));

async function requestAttention() {
  try {
    await getCurrentWindow().requestUserAttention(UserAttentionType.Informational);
  } catch {
    /* not critical */
  }
}
