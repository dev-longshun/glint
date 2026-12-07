// App state: workspaces → tabs (one terminal each), settings, agent status.
import { create } from "zustand";
import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
import { acknowledge, applyHook, type AgentKind, type AgentState } from "./lib/agentStatus";
import { baseName, ipc, type Environment, type HookStatus } from "./lib/ipc";
import { DEFAULT_THEME_ID } from "./lib/themes";
import { noteFolderUse } from "./lib/folderStore";

export interface Tab {
  /** Also the terminal / pane id passed to hooks as GLINT_PANE_ID. */
  id: string;
  /** Set by the program in the terminal (OSC 0/2), e.g. Claude Code. */
  title?: string;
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
  setTabTitle(tabId: string, title: string): void;
  markExited(tabId: string, exited: boolean): void;
  handleAgentEvent(e: AgentEvent): void;
  acknowledgeVisible(): void;
  setWindowFocused(f: boolean): void;
  setSettings(patch: Partial<Settings>): void;
  flash(text: string): void;
  setRenaming(id: string | null): void;
  setInputBar(tabId: string | null): void;
  setSettingsOpen(open: boolean): void;
  setComposeOpen(open: boolean): void;
}

export const uid = () =>
  (crypto.randomUUID?.() ?? `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`).toUpperCase();

let saveTimer: number | undefined;
function scheduleSave() {
  window.clearTimeout(saveTimer);
  saveTimer = window.setTimeout(() => {
    const s = useStore.getState();
    const workspaces = s.workspaces.map((w) => ({ ...w, tabs: w.tabs.map(({ id, title }) => ({ id, title })) }));
    void ipc.stateSave("workspaces.json", JSON.stringify({ version: 1, selectedId: s.selectedId, workspaces }, null, 2));
    void ipc.stateSave("settings.json", JSON.stringify(s.settings, null, 2));
  }, 400);
}

/** The pane the user is looking at right now. */
export function visiblePaneId(s: Pick<State, "workspaces" | "selectedId">): string | null {
  const w = s.workspaces.find((x) => x.id === s.selectedId);
  return w ? w.activeTabId : null;
}

function findTab(workspaces: Workspace[], tabId: string): Workspace | undefined {
  return workspaces.find((w) => w.tabs.some((t) => t.id === tabId));
}

export const useStore = create<State>((set, get) => ({
  ready: false,
  env: null,
  workspaces: [],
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
        workspaces = (parsed.workspaces ?? []).filter((w: Workspace) => w.id && w.tabs?.length);
        for (const w of workspaces) {
          if (!w.tabs.some((t) => t.id === w.activeTabId)) w.activeTabId = w.tabs[0].id;
        }
        selectedId = workspaces.some((w) => w.id === parsed.selectedId) ? parsed.selectedId : workspaces[0]?.id ?? null;
      }
    } catch {
      /* start empty */
    }
    set({ env, settings, workspaces, selectedId, ready: true });
    if (workspaces.length === 0) get().newWorkspace(env.home, { name: "主目录" });
  },

  newWorkspace(cwd, opts = {}) {
    const tab: Tab = { id: uid(), startup: opts.startup };
    const ws: Workspace = { id: uid(), name: opts.name?.trim() || baseName(cwd), cwd, tabs: [tab], activeTabId: tab.id };
    set((s) => ({
      workspaces: [...s.workspaces, ws],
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
    for (const t of ws.tabs) void ipc.ptyKill(t.id);
    const rest = s.workspaces.filter((w) => w.id !== id);
    const agents = { ...s.agents };
    for (const t of ws.tabs) delete agents[t.id];
    const selectedId = s.selectedId === id ? (rest[Math.min(idx, rest.length - 1)]?.id ?? null) : s.selectedId;
    set({ workspaces: rest, selectedId, agents });
    scheduleSave();
    get().acknowledgeVisible();
  },

  newTab(startup) {
    const s = get();
    const ws = s.workspaces.find((w) => w.id === s.selectedId);
    if (!ws) return;
    const tab: Tab = { id: uid(), startup };
    set({
      workspaces: s.workspaces.map((w) => (w.id === ws.id ? { ...w, tabs: [...w.tabs, tab], activeTabId: tab.id } : w)),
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
    const ws = findTab(s.workspaces, tabId);
    if (!ws) return;
    if (ws.tabs.length === 1) {
      get().closeWorkspace(ws.id);
      return;
    }
    void ipc.ptyKill(tabId);
    const i = ws.tabs.findIndex((t) => t.id === tabId);
    const tabs = ws.tabs.filter((t) => t.id !== tabId);
    const activeTabId = ws.activeTabId === tabId ? tabs[Math.min(i, tabs.length - 1)].id : ws.activeTabId;
    const agents = { ...s.agents };
    delete agents[tabId];
    set({ workspaces: s.workspaces.map((w) => (w.id === ws.id ? { ...w, tabs, activeTabId } : w)), agents });
    scheduleSave();
    get().acknowledgeVisible();
  },

  setTabTitle(tabId, title) {
    set((s) => ({
      workspaces: s.workspaces.map((w) =>
        w.tabs.some((t) => t.id === tabId)
          ? { ...w, tabs: w.tabs.map((t) => (t.id === tabId ? { ...t, title } : t)) }
          : w,
      ),
    }));
  },

  markExited(tabId, exited) {
    set((s) => ({ exited: { ...s.exited, [tabId]: exited } }));
    if (exited) {
      // The agent is gone with its process.
      set((s) => {
        const agents = { ...s.agents };
        delete agents[tabId];
        return { agents };
      });
    }
  },

  handleAgentEvent(e) {
    const s = get();
    if (!findTab(s.workspaces, e.pane)) return;
    const kind: AgentKind = e.agent === "codex" ? "codex" : "claude";
    const visible = s.windowFocused && visiblePaneId(s) === e.pane;
    const next = applyHook(s.agents[e.pane], e.hook, kind, Date.now(), visible);
    if (!next) return;
    set({ agents: { ...s.agents, [e.pane]: next } });
    const attention = ["justCompleted", "needsReply", "needsPermission", "failed"].includes(next.status);
    if (attention && !visible) void requestAttention();
  },

  acknowledgeVisible() {
    const s = get();
    if (!s.windowFocused) return;
    const pane = visiblePaneId(s);
    if (!pane || !s.agents[pane]) return;
    const next = acknowledge(s.agents[pane]);
    if (next) set({ agents: { ...s.agents, [pane]: next } });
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
}));

async function requestAttention() {
  try {
    await getCurrentWindow().requestUserAttention(UserAttentionType.Informational);
  } catch {
    /* not critical */
  }
}
