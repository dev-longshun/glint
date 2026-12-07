import { beforeEach, describe, expect, it, vi } from "vitest";

const files: Record<string, string> = {};

vi.mock("@tauri-apps/api/window", () => ({
  getCurrentWindow: () => ({ requestUserAttention: async () => {} }),
  UserAttentionType: { Informational: 2 },
}));
vi.mock("./lib/folderStore", () => ({ noteFolderUse: () => {} }));
vi.mock("./lib/ipc", async (orig) => {
  const real = await orig<typeof import("./lib/ipc")>();
  return {
    ...real,
    ipc: {
      stateLoad: async (name: string) => files[name] ?? null,
      stateSave: async (name: string, content: string) => {
        files[name] = content;
      },
      ptyKill: async () => {},
    },
  };
});
(globalThis as any).window ??= globalThis;

const { useStore, saveNow, visiblePaneId } = await import("./store");
const env = { platform: "windows", home: "C:\\Users\\a", glintDir: "", windowsBuild: 22631, shells: [], version: "0" } as const;

function reset() {
  for (const k of Object.keys(files)) delete files[k];
  useStore.setState({ workspaces: [], panes: {}, agents: {}, exited: {}, selectedId: null, ready: false });
}

describe("store: panes, splits, restore", () => {
  beforeEach(reset);

  it("migrates v1 tabs to single-pane tabs keeping ids and titles", async () => {
    files["workspaces.json"] = JSON.stringify({
      version: 1,
      selectedId: "W",
      workspaces: [{ id: "W", name: "w", cwd: "C:\\p", activeTabId: "T2", tabs: [{ id: "T1", title: "x" }, { id: "T2" }] }],
    });
    await useStore.getState().init(env as any);
    const s = useStore.getState();
    expect(s.workspaces[0].tabs[0]).toEqual({ id: "T1", root: { type: "leaf", id: "T1" }, activePaneId: "T1" });
    expect(s.panes.T1.title).toBe("x");
    expect(visiblePaneId(s)).toBe("T2");
  });

  it("splits, inherits the focused pane's directory, closes back to one pane", async () => {
    await useStore.getState().init(env as any);
    const st = useStore.getState;
    const first = visiblePaneId(st())!;
    st().setPaneCwd(first, "C:\\work");
    st().splitPane("row");
    const second = visiblePaneId(st())!;
    expect(second).not.toBe(first);
    expect(st().panes[second].cwd).toBe("C:\\work");
    expect(st().moveFocus("left")).toBe(true);
    expect(visiblePaneId(st())).toBe(first);
    st().closePane(first);
    expect(visiblePaneId(st())).toBe(second);
    expect(st().workspaces[0].tabs[0].root).toEqual({ type: "leaf", id: second });
    expect(st().moveFocus("left")).toBe(false);
    st().newTab();
    expect(st().panes[visiblePaneId(st())!].cwd).toBe("C:\\work");
  });

  it("records the agent from hooks and scans, clears it when the agent quits", async () => {
    await useStore.getState().init(env as any);
    const st = useStore.getState;
    const pane = visiblePaneId(st())!;
    st().handleAgentEvent({ pane, hook: "SessionStart", agent: "claude", session: "abc-123" });
    expect(st().panes[pane].resume).toEqual({ kind: "claude", session: "abc-123", flags: [] });

    st().applyAgentScan({ panes: [pane], agents: [{ pane, kind: "claude", args: ["--dangerously-skip-permissions", "-p", "x"] }] }, new Set());
    expect(st().panes[pane].resume).toEqual({ kind: "claude", session: "abc-123", flags: ["--dangerously-skip-permissions"] });

    // Just started: an agent missing may still be launching.
    st().applyAgentScan({ panes: [pane], agents: [] }, new Set([pane]));
    expect(st().panes[pane].resume).toBeDefined();
    // Not scanned (shell not started): unchanged.
    st().applyAgentScan({ panes: [], agents: [] }, new Set());
    expect(st().panes[pane].resume).toBeDefined();

    await saveNow();
    st().applyAgentScan({ panes: [pane], agents: [] }, new Set());
    expect(st().panes[pane].resume).toBeUndefined();
  });

  it("restores agents with their flags on the next start", async () => {
    await useStore.getState().init(env as any);
    const st = useStore.getState;
    const pane = visiblePaneId(st())!;
    st().handleAgentEvent({ pane, hook: "SessionStart", agent: "codex", session: "s1" });
    st().applyAgentScan({ panes: [pane], agents: [{ pane, kind: "codex", args: ["--sandbox", "read-only", "--no-daemon"] }] }, new Set());
    await saveNow();

    useStore.setState({ workspaces: [], panes: {}, ready: false });
    await st().init(env as any);
    expect(st().panes[pane].startup).toBe("codex resume --sandbox read-only --no-daemon s1");

    files["settings.json"] = JSON.stringify({ restoreSkipCodex: true });
    await st().init(env as any);
    expect(st().panes[pane].startup).toBe("codex resume --dangerously-bypass-approvals-and-sandbox --no-daemon s1");

    files["settings.json"] = JSON.stringify({ restoreAgents: false });
    await st().init(env as any);
    expect(st().panes[pane].startup).toBeUndefined();
    expect(JSON.parse(files["workspaces.json"]).panes[pane].startup).toBeUndefined();
  });
});
