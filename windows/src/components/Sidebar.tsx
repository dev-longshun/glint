import { useEffect, useRef, useState } from "react";
import { statusLabel, isBusy } from "../lib/agentStatus";
import { abbreviate, pin, samePath, unpin, useFolders } from "../lib/folderStore";
import { ipc } from "../lib/ipc";
import { workspacePanes, useStore, type Workspace } from "../store";
import { openNewWorkspace } from "../actions";
import { openMenu } from "./ContextMenu";
import { elapsed, StatusDot, topStatus } from "./StatusDot";
import { useUpdater } from "../updater";
import { useWorkspaceGit } from "../gitWatch";
import { branchLabel, changeCount, gitTooltip } from "../lib/gitInfo";

function useNow(active: boolean) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => {
    if (!active) return;
    const t = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(t);
  }, [active]);
  return now;
}

function WorkspaceCard({ ws, index }: { ws: Workspace; index: number }) {
  const selected = useStore((s) => s.selectedId === ws.id);
  const agents = useStore((s) => s.agents);
  const renaming = useStore((s) => s.renamingId === ws.id);
  const home = useStore((s) => s.env?.home ?? "");
  const favorites = useFolders((s) => s.data.favorites);
  const states = workspacePanes(ws).map((id) => agents[id]);
  const status = topStatus(states);
  const busySince = states
    .filter((s) => s && isBusy(s.status))
    .reduce<number | null>((min, s) => (min === null || s!.turnStartedAt < min ? s!.turnStartedAt : min), null);
  const now = useNow(busySince !== null);
  const isFav = favorites.some((f) => samePath(f.path, ws.cwd));
  const inputRef = useRef<HTMLInputElement>(null);
  const git = useWorkspaceGit(ws.id);
  const dirty = git ? changeCount(git) : 0;

  useEffect(() => {
    if (renaming) {
      inputRef.current?.focus();
      inputRef.current?.select();
    }
  }, [renaming]);

  const s = useStore.getState;
  const finishRename = (value: string | null) => {
    if (value !== null) s().renameWorkspace(ws.id, value);
    s().setRenaming(null);
  };

  return (
    <div
      className={"ws-card" + (selected ? " selected" : "") + (status ? ` tone-${status}` : "")}
      onClick={() => s().selectWorkspace(ws.id)}
      onDoubleClick={() => s().setRenaming(ws.id)}
      onContextMenu={(e) =>
        openMenu(e, [
          { label: "重命名  F2", onClick: () => s().setRenaming(ws.id) },
          {
            label: isFav ? "移出常用文件夹" : "加入常用文件夹",
            onClick: () => useFolders.getState().update((d) => (isFav ? unpin(d, ws.cwd) : pin(d, ws.cwd))),
          },
          { label: "在资源管理器中打开", onClick: () => void ipc.revealPath(ws.cwd) },
          { label: "复制路径", onClick: () => void ipc.clipboardWriteText(ws.cwd) },
          { separator: true, label: "" },
          { label: "关闭工作区", danger: true, onClick: () => s().closeWorkspace(ws.id) },
        ])
      }
    >
      <div className="ws-row">
        {renaming ? (
          <input
            ref={inputRef}
            className="ws-rename"
            defaultValue={ws.name}
            onClick={(e) => e.stopPropagation()}
            onKeyDown={(e) => {
              e.stopPropagation();
              if (e.key === "Enter") finishRename(e.currentTarget.value);
              if (e.key === "Escape") finishRename(null);
            }}
            onBlur={(e) => finishRename(e.currentTarget.value)}
          />
        ) : (
          <span className="ws-name">{ws.name}</span>
        )}
        {index < 9 && <span className="ws-num">{index + 1}</span>}
      </div>
      <div className="ws-sub">
        {status ? (
          <span className={`ws-status tone-${status}`}>
            <StatusDot status={status} />
            {statusLabel[status]}
            {busySince !== null && isBusy(status) && <span className="ws-time">{elapsed(busySince, now)}</span>}
          </span>
        ) : (
          <span className="ws-path" title={ws.cwd}>
            {/* LRM on both ends: the rtl box (to cut long paths from the left)
                would otherwise flip edge symbols, ~/proj → proj/~ */}
            {`‎${abbreviate(ws.cwd, home)}‎`}
          </span>
        )}
        {git && (
          <span className="ws-git" title={gitTooltip(git)}>
            <span className="ws-branch">⎇ {branchLabel(git)}</span>
            {dirty > 0 && <span className="ws-dirty">±{dirty}</span>}
          </span>
        )}
        {ws.tabs.length > 1 && <span className="ws-tabs">{ws.tabs.length} 个终端</span>}
      </div>
    </div>
  );
}

function HookFlag() {
  const hooks = useStore((s) => s.hookStatus);
  const open = () => useStore.getState().setSettingsOpen(true);
  const relevant = hooks.filter((h) => h.state !== "absent");
  if (relevant.length === 0) return null;
  const ok = relevant.every((h) => h.state === "installed");
  return (
    <button
      className={"foot-chip" + (ok ? " ok" : " warn")}
      onClick={open}
      title={relevant.map((h) => `${h.agent === "claude" ? "Claude Code" : "Codex"}：${hookStateLabel[h.state]}`).join("\n")}
    >
      <span className={"dot " + (ok ? "dot-done" : "dot-ask")} />
      hook {ok ? "已安装" : "未安装"}
    </button>
  );
}

export const hookStateLabel: Record<string, string> = {
  absent: "本机未安装该 Agent",
  notInstalled: "未安装",
  installed: "已安装",
  stale: "需要更新",
  invalid: "配置文件不是有效 JSON",
};

function UpdateChip() {
  const { available, version, installing, install } = useUpdater();
  if (!available) return null;
  return (
    <button className="foot-chip update" onClick={() => void install()} disabled={installing}>
      {installing ? "正在更新…" : `更新到 ${version}`}
    </button>
  );
}

export function Sidebar() {
  const workspaces = useStore((s) => s.workspaces);
  const width = useStore((s) => s.settings.sidebarWidth);
  return (
    <aside className="sidebar" style={{ width }}>
      <div className="sidebar-head">
        <span className="brand">Glint</span>
      </div>
      <div className="ws-list">
        {workspaces.map((w, i) => (
          <WorkspaceCard key={w.id} ws={w} index={i} />
        ))}
      </div>
      <div className="sidebar-foot">
        <button className="new-ws" onClick={() => void openNewWorkspace()} title="Ctrl+Shift+N">
          ＋ 新建工作区
        </button>
        <div className="foot-row">
          <HookFlag />
          <UpdateChip />
          <span className="spacer" />
          <button className="icon-btn" title="设置  Ctrl+," onClick={() => useStore.getState().setSettingsOpen(true)}>
            ⚙
          </button>
        </div>
      </div>
    </aside>
  );
}
