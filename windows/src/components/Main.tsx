import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { useStore, type Tab, type Workspace } from "../store";
import { getSession, peekSession } from "../terminal/session";
import { openMenu } from "./ContextMenu";
import { StatusDot } from "./StatusDot";

const AGENTS: { label: string; startup?: string }[] = [
  { label: "终端" },
  { label: "Claude Code", startup: "claude" },
  { label: "Codex", startup: "codex" },
];

function tabLabel(tab: Tab, index: number): string {
  const t = tab.title?.trim();
  return t ? t : `终端 ${index + 1}`;
}

function TabBar({ ws }: { ws: Workspace }) {
  const agents = useStore((s) => s.agents);
  const exited = useStore((s) => s.exited);
  const panelOpen = useStore((s) => s.settings.rightPanelOpen);
  const panelTab = useStore((s) => s.settings.rightPanelTab);
  const s = useStore.getState;
  const togglePanel = (tab: "backlog" | "folders") =>
    s().setSettings({ rightPanelOpen: !(panelOpen && panelTab === tab), rightPanelTab: tab });

  return (
    <div className="tabbar">
      <div className="tabs">
        {ws.tabs.map((tab, i) => {
          const agent = agents[tab.id];
          return (
            <div
              key={tab.id}
              className={"tab" + (tab.id === ws.activeTabId ? " active" : "") + (exited[tab.id] ? " exited" : "")}
              onMouseDown={(e) => {
                if (e.button === 1) {
                  e.preventDefault();
                  s().closeTab(tab.id);
                }
              }}
              onClick={() => s().selectTab(tab.id)}
              onContextMenu={(e) =>
                openMenu(e, [
                  { label: "重新启动", onClick: () => void peekSession(tab.id)?.respawn() },
                  { label: "关闭标签  Ctrl+Shift+W", danger: true, onClick: () => s().closeTab(tab.id) },
                ])
              }
              title={tab.title || undefined}
            >
              {agent && <StatusDot status={agent.status} />}
              <span className="tab-title">{tabLabel(tab, i)}</span>
              <button
                className="tab-close"
                onClick={(e) => {
                  e.stopPropagation();
                  s().closeTab(tab.id);
                }}
                title="关闭"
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

/** Hosts the active tab's terminal; moves xterm elements in and out. */
function TerminalSlot({ ws }: { ws: Workspace }) {
  const slot = useRef<HTMLDivElement>(null);
  const tab = ws.tabs.find((t) => t.id === ws.activeTabId)!;
  const exited = useStore((s) => s.exited[tab.id]);

  useLayoutEffect(() => {
    const el = slot.current;
    if (!el) return;
    const session = getSession(tab.id, ws.cwd, tab.startup);
    void session.attach(el);
    return () => session.detach();
  }, [tab.id, ws.cwd, tab.startup]);

  return (
    <div className="term-area">
      <div className="term-slot" ref={slot} />
      {exited && (
        <div className="term-exited">
          <span>进程已退出</span>
          <button onClick={() => void peekSession(tab.id)?.respawn()}>重新启动</button>
          <button onClick={() => useStore.getState().closeTab(tab.id)}>关闭标签</button>
        </div>
      )}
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
      <TerminalSlot ws={ws} />
      {inputBarFor && ws.tabs.some((t) => t.id === inputBarFor) && <InputBar tabId={inputBarFor} />}
    </main>
  );
}
