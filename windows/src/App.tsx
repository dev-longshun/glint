import { useEffect } from "react";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { useStore, visiblePaneId, workspacePanes, type AgentEvent } from "./store";
import { prepareForExit, startAgentWatch } from "./agentWatch";
import { nudgeGitForPane, startGitWatch } from "./gitWatch";
import { allSessions, peekSession, pruneSessions } from "./terminal/session";
import { applyChrome, themeById } from "./lib/themes";
import { handleAppShortcut } from "./shortcuts";
import { Sidebar } from "./components/Sidebar";
import { Main } from "./components/Main";
import { ComposeTodo, RightPanel } from "./components/RightPanel";
import { SettingsDialog } from "./components/Settings";
import { ContextMenu } from "./components/ContextMenu";
import { ReviewOverlay } from "./components/Review";

function useGlobalWiring() {
  useEffect(() => {
    const unlisten: Promise<() => void>[] = [];
    unlisten.push(
      listen<AgentEvent>("agent-event", (e) => {
        useStore.getState().handleAgentEvent(e.payload);
        // The agent may have just edited files.
        nudgeGitForPane(e.payload.pane);
      }),
    );
    unlisten.push(
      listen<{ id: string; code: number | null }>("pty-exit", (e) => {
        peekSession(e.payload.id)?.markExited();
        if (useStore.getState().panes[e.payload.id]) useStore.getState().markExited(e.payload.id, true);
      }),
    );
    unlisten.push(getCurrentWindow().onFocusChanged(({ payload }) => useStore.getState().setWindowFocused(payload)));
    // Save which agents run where before closing; the window closes once this resolves.
    unlisten.push(getCurrentWindow().onCloseRequested(() => prepareForExit()));
    const stopWatch = startAgentWatch();
    const stopGit = startGitWatch();
    // Files dropped anywhere on the window → their paths into the terminal.
    unlisten.push(
      getCurrentWebview().onDragDropEvent((e) => {
        if (e.payload.type !== "drop") return;
        const pane = visiblePaneId(useStore.getState());
        if (pane) peekSession(pane)?.pastePaths(e.payload.paths);
      }),
    );
    // Shortcuts while focus is outside a terminal (sidebar, panels).
    const onKey = (ev: KeyboardEvent) => {
      const target = ev.target as HTMLElement | null;
      if (target?.closest(".xterm")) return; // the terminal's own handler runs
      const editing = target && (target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.isContentEditable);
      if (editing && !(ev.ctrlKey && ev.shiftKey)) return;
      if (handleAppShortcut(ev)) ev.preventDefault();
    };
    window.addEventListener("keydown", onKey);
    // Subset web fonts (CJK) load on demand; redraw glyphs once they arrive.
    const onFonts = () => allSessions().forEach((s) => s.clearAtlas());
    document.fonts.addEventListener("loadingdone", onFonts);
    return () => {
      unlisten.forEach((p) => void p.then((f) => f()));
      stopWatch();
      stopGit();
      window.removeEventListener("keydown", onKey);
      document.fonts.removeEventListener("loadingdone", onFonts);
    };
  }, []);

  // Theme / font size → chrome + every terminal.
  const themeId = useStore((s) => s.settings.themeId);
  const fontSize = useStore((s) => s.settings.fontSize);
  useEffect(() => {
    applyChrome(themeById(themeId));
    allSessions().forEach((s) => s.applyTheme(themeId));
  }, [themeId]);
  useEffect(() => {
    allSessions().forEach((s) => s.applyFontSize(fontSize));
  }, [fontSize]);

  // Closed tabs / panes → dispose their terminals.
  const workspaces = useStore((s) => s.workspaces);
  useEffect(() => {
    pruneSessions(new Set(workspaces.flatMap(workspacePanes)));
  }, [workspaces]);
}

export function App() {
  useGlobalWiring();
  const ready = useStore((s) => s.ready);
  const panelOpen = useStore((s) => s.settings.rightPanelOpen);
  const settingsOpen = useStore((s) => s.settingsOpen);
  const composeOpen = useStore((s) => s.composeOpen);
  const toast = useStore((s) => s.toast);
  const reviewRoot = useStore((s) => s.reviewRoot);
  if (!ready) return <div className="app loading" />;
  return (
    <div className="app">
      <Sidebar />
      <Main />
      {panelOpen && <RightPanel />}
      {reviewRoot && <ReviewOverlay key={reviewRoot} root={reviewRoot} />}
      {settingsOpen && <SettingsDialog />}
      {composeOpen && <ComposeTodo />}
      {toast && <div className="toast">{toast.text}</div>}
      <ContextMenu />
    </div>
  );
}
