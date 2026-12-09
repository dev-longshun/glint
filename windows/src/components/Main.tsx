import { useEffect, useLayoutEffect, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import { activeTab, tabPanes, useStore, visiblePaneId, workspacePanes, type Tab, type Workspace } from "../store";
import { getSession, peekSession } from "../terminal/session";
import type { NodePath, PaneNode } from "../lib/paneTree";
import { openMenu } from "./ContextMenu";
import { StatusDot, topStatus } from "./StatusDot";
import { toggleReview, useWorkspaceGit } from "../gitWatch";
import { branchLabel, changeCount, gitTooltip } from "../lib/gitInfo";

const AGENTS: { label: string; startup?: string }[] = [
  { label: "终端" },
  { label: "Claude Code", startup: "claude" },
  { label: "Codex", startup: "codex" },
];

function TabBar({ ws }: { ws: Workspace }) {
  const agents = useStore((s) => s.agents);
  const exited = useStore((s) => s.exited);
  const panes = useStore((s) => s.panes);
  const panelOpen = useStore((s) => s.settings.rightPanelOpen);
  const panelTab = useStore((s) => s.settings.rightPanelTab);
  const s = useStore.getState;
  const togglePanel = (tab: "backlog" | "folders") =>
    s().setSettings({ rightPanelOpen: !(panelOpen && panelTab === tab), rightPanelTab: tab });
  const git = useWorkspaceGit(ws.id);
  const reviewOpen = useStore((s) => s.reviewRoot !== null);
  const label = (tab: Tab, index: number) => panes[tab.activePaneId]?.title?.trim() || `终端 ${index + 1}`;

  return (
    <div className="tabbar">
      <div className="tabs">
        {ws.tabs.map((tab, i) => {
          const ids = tabPanes(tab);
          const status = topStatus(ids.map((id) => agents[id]));
          const allExited = ids.every((id) => exited[id]);
          const title = label(tab, i);
          return (
            <div
              key={tab.id}
              className={"tab" + (tab.id === ws.activeTabId ? " active" : "") + (allExited ? " exited" : "")}
              onMouseDown={(e) => {
                if (e.button === 1) {
                  e.preventDefault();
                  s().closeTab(tab.id);
                }
              }}
              onClick={() => s().selectTab(tab.id)}
              onContextMenu={(e) => {
                s().selectTab(tab.id);
                openMenu(e, [
                  { label: "左右分屏  Ctrl+Shift+D", onClick: () => s().splitPane("row") },
                  { label: "上下分屏  Ctrl+Shift+E", onClick: () => s().splitPane("col") },
                  { label: "重新启动当前分屏", onClick: () => void peekSession(tab.activePaneId)?.respawn() },
                  { label: "关闭标签", danger: true, onClick: () => s().closeTab(tab.id) },
                ]);
              }}
              title={title}
            >
              {status && <StatusDot status={status} />}
              <span className="tab-title">{title}</span>
              {ids.length > 1 && <span className="tab-count">{ids.length}</span>}
              <button
                className="tab-close"
                onClick={(e) => {
                  e.stopPropagation();
                  s().closeTab(tab.id);
                }}
                title="关闭标签"
              >
                ×
              </button>
            </div>
          );
        })}
        <button
          className="tab-add"
          title="新建终端  Ctrl+Shift+T（右键选择 Agent）"
          onClick={() => s().newTab()}
          onContextMenu={(e) => openMenu(e, AGENTS.map((a) => ({ label: a.label, onClick: () => s().newTab(a.startup) })))}
        >
          ＋
        </button>
        <button
          className="tab-add agent"
          title="新建并启动 Agent"
          onClick={(e) => openMenu(e, AGENTS.map((a) => ({ label: a.label, onClick: () => s().newTab(a.startup) })))}
        >
          ▾
        </button>
      </div>
      <div className="tabbar-tools">
        {git && (
          <button
            className={"tool-btn git-chip" + (reviewOpen ? " active" : "")}
            onClick={() => void toggleReview()}
            title={`${gitTooltip(git)}\n\n点击审阅改动  Ctrl+Shift+G`}
          >
            <span className="git-branch">⎇ {branchLabel(git)}</span>
            {changeCount(git) > 0 && <span className="git-dirty">±{changeCount(git)}</span>}
            {git.ahead > 0 && <span className="git-sync">↑{git.ahead}</span>}
            {git.behind > 0 && <span className="git-sync">↓{git.behind}</span>}
          </button>
        )}
        <button className="tool-btn" onClick={() => s().splitPane("row")} title="左右分屏  Ctrl+Shift+D（上下分屏 Ctrl+Shift+E）">
          分屏
        </button>
        <button className={"tool-btn" + (panelOpen && panelTab === "backlog" ? " active" : "")} onClick={() => togglePanel("backlog")} title="待办  Ctrl+Shift+B">
          待办
        </button>
        <button className={"tool-btn" + (panelOpen && panelTab === "folders" ? " active" : "")} onClick={() => togglePanel("folders")} title="文件夹  Ctrl+Shift+O">
          文件夹
        </button>
      </div>
    </div>
  );
}

/** One terminal of the split tree; moves its xterm element in and out. */
function PaneLeaf({ id, wsCwd, focused }: { id: string; wsCwd: string; focused: boolean }) {
  const slot = useRef<HTMLDivElement>(null);
  const exited = useStore((s) => s.exited[id]);

  useLayoutEffect(() => {
    const el = slot.current;
    if (!el) return;
    const st = useStore.getState();
    const info = st.panes[id];
    const session = getSession(id, info?.cwd ?? wsCwd, info?.startup);
    void session.attach(el, visiblePaneId(st) === id);
    return () => session.detach();
  }, [id, wsCwd]);

  return (
    <div className={"pane" + (focused ? " focused" : "")}>
      <div className="term-slot" ref={slot} />
      {exited && (
        <div className="term-exited">
          <span>进程已退出</span>
          <button onClick={() => void peekSession(id)?.respawn()}>重新启动</button>
          <button onClick={() => useStore.getState().closePane(id)}>关闭</button>
        </div>
      )}
    </div>
  );
}

/** Drag handle between the two sides of a split. */
function Divider({ tabId, path, dir }: { tabId: string; path: NodePath; dir: "row" | "col" }) {
  const onPointerDown = (e: ReactPointerEvent<HTMLDivElement>) => {
    if (e.button !== 0) return;
    e.preventDefault();
    const handle = e.currentTarget;
    const box = handle.parentElement!.getBoundingClientRect();
    handle.setPointerCapture(e.pointerId);
    document.body.classList.add(dir === "row" ? "resizing-row" : "resizing-col");
    const move = (ev: PointerEvent) => {
      const ratio = dir === "row" ? (ev.clientX - box.left) / box.width : (ev.clientY - box.top) / box.height;
      useStore.getState().setSplitRatio(tabId, path, ratio);
    };
    const up = () => {
      handle.removeEventListener("pointermove", move);
      handle.removeEventListener("pointerup", up);
      handle.removeEventListener("pointercancel", up);
      document.body.classList.remove("resizing-row", "resizing-col");
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", up);
    handle.addEventListener("pointercancel", up);
  };
  return <div className={`divider divider-${dir}`} onPointerDown={onPointerDown} />;
}

function PaneTree(props: { node: PaneNode; path: NodePath; tab: Tab; wsCwd: string; multi: boolean }) {
  const { node, path, tab, wsCwd, multi } = props;
  if (node.type === "leaf") {
    return <PaneLeaf id={node.id} wsCwd={wsCwd} focused={multi && node.id === tab.activePaneId} />;
  }
  return (
    <div className={`split split-${node.dir}`}>
      <div className="split-side" style={{ flex: `0 0 calc(${node.ratio * 100}% - 2px)` }}>
        <PaneTree {...props} node={node.a} path={path + "a"} />
      </div>
      <Divider tabId={tab.id} path={path} dir={node.dir} />
      <div className="split-side" style={{ flex: "1 1 0" }}>
        <PaneTree {...props} node={node.b} path={path + "b"} />
      </div>
    </div>
  );
}

/** The selected tab's split layout. */
function TerminalArea({ ws }: { ws: Workspace }) {
  const tab = activeTab(ws);
  // Keyboard focus follows the focused pane (split, Alt+arrows, tab switch).
  useEffect(() => {
    peekSession(tab.activePaneId)?.focus();
  }, [tab.activePaneId]);
  return (
    <div className="term-area">
      <PaneTree node={tab.root} path="" tab={tab} wsCwd={ws.cwd} multi={tab.root.type === "split"} />
    </div>
  );
}

/** Fallback input: a plain text box, for any IME / voice tool the terminal can't take. */
function InputBar({ tabId }: { tabId: string }) {
  const [text, setText] = useState("");
  const ref = useRef<HTMLTextAreaElement>(null);
  useEffect(() => ref.current?.focus(), []);
  const close = () => {
    useStore.getState().setInputBar(null);
    peekSession(tabId)?.focus();
  };
  const send = (submit: boolean) => {
    const session = peekSession(tabId);
    if (!session) return;
    if (text) session.term.paste(text);
    if (submit) window.setTimeout(() => session.write("\r"), 30);
    setText("");
    close();
  };
  return (
    <div className="input-bar">
      <textarea
        ref={ref}
        value={text}
        placeholder="在这里输入或语音输入，Enter 发送，Shift+Enter 换行，Ctrl+Enter 只填入不发送，Esc 关闭"
        onChange={(e) => setText(e.target.value)}
        onKeyDown={(e) => {
          if (e.nativeEvent.isComposing || e.keyCode === 229) return;
          if (e.key === "Escape") {
            e.preventDefault();
            close();
          } else if (e.key === "Enter" && !e.shiftKey) {
            e.preventDefault();
            send(!e.ctrlKey);
          }
        }}
        rows={Math.min(6, Math.max(1, text.split("\n").length))}
      />
      <div className="input-bar-actions">
        <button onClick={() => send(false)}>填入</button>
        <button className="primary" onClick={() => send(true)}>
          发送
        </button>
      </div>
    </div>
  );
}

export function Main() {
  const ws = useStore((s) => s.workspaces.find((w) => w.id === s.selectedId));
  const inputBarFor = useStore((s) => s.inputBarFor);
  if (!ws) {
    return (
      <main className="main empty">
        <p>没有打开的工作区</p>
      </main>
    );
  }
  return (
    <main className="main">
      <TabBar ws={ws} />
      <TerminalArea ws={ws} />
      {inputBarFor && workspacePanes(ws).includes(inputBarFor) && <InputBar tabId={inputBarFor} />}
    </main>
  );
}
