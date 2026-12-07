import { useEffect, useMemo, useState } from "react";
import { open } from "@tauri-apps/plugin-dialog";
import { STATUSES, type BacklogItem, type BacklogStatus } from "../lib/backlog";
import { doingCount, useBacklog } from "../lib/backlogStore";
import { abbreviate, label, move, pin, recentShown, rename, samePath, unpin, forgetRecent, useFolders } from "../lib/folderStore";
import { baseName, ipc } from "../lib/ipc";
import { useStore } from "../store";
import { copyPrompt, openFolder, startBacklogItem } from "../actions";
import { openMenu } from "./ContextMenu";

const GROUP_ORDER: BacklogStatus[] = ["待审核", "进行中", "待办", "搁置"];

function BacklogRow({ item }: { item: BacklogItem }) {
  const [expanded, setExpanded] = useState(false);
  const setStatus = useBacklog((s) => s.setStatus);
  const menu = (e: React.MouseEvent) =>
    openMenu(e, [
      { label: "开工", disabled: item.status === "待审核" || item.status === "进行中", onClick: () => void startBacklogItem(item) },
      { label: "复制提示词", onClick: () => void copyPrompt(item) },
      { separator: true, label: "" },
      ...STATUSES.filter((st) => st !== item.status).map((st) => ({
        label: st === "完成" ? "标为完成（移到 done）" : `改为「${st}」`,
        onClick: () => void setStatus(item, st),
      })),
      { separator: true, label: "" },
      { label: "在资源管理器中显示", onClick: () => void ipc.revealPath(item.path) },
    ]);
  return (
    <div className={"bl-row" + (expanded ? " open" : "")} onContextMenu={menu}>
      <div className="bl-line" onClick={() => setExpanded(!expanded)}>
        <span className="bl-num">{item.number !== null ? String(item.number).padStart(3, "0") : "---"}</span>
        <span className="bl-title">{item.title}</span>
        {item.project && <span className="bl-proj">{baseName(item.project)}</span>}
      </div>
      {item.problem && <div className="bl-problem">! {item.problem}</div>}
      {expanded && (
        <div className="bl-detail">
          {item.prompt && <pre className="bl-prompt">{item.prompt}</pre>}
          <div className="bl-actions">
            {item.status !== "待审核" && item.status !== "进行中" && (
              <button onClick={() => void startBacklogItem(item)}>[开工]</button>
            )}
            {item.status === "待审核" && <button onClick={() => void setStatus(item, "待办")}>[审核通过]</button>}
            <button onClick={() => void copyPrompt(item)}>[复制提示词]</button>
            {item.status === "进行中" && <button onClick={() => void setStatus(item, "完成")}>[完成]</button>}
            <button onClick={menu}>[更多…]</button>
          </div>
        </div>
      )}
    </div>
  );
}

function BacklogPage() {
  const items = useBacklog((s) => s.items);
  const limits = useBacklog((s) => s.limits);
  const reload = useBacklog((s) => s.reloadIfChanged);
  const dir = useBacklog((s) => s.dir);

  useEffect(() => {
    void reload(true);
    const t = window.setInterval(() => void reload(), 1000);
    return () => window.clearInterval(t);
  }, [reload]);

  const groups = useMemo(() => GROUP_ORDER.map((st) => [st, items.filter((i) => i.status === st)] as const), [items]);
  const doing = doingCount(items);

  return (
    <div className="panel-body">
      <div className="bl-capacity">
        进行中 {doing}
        {limits.total > 0 ? ` / ${limits.total}` : "（不限）"}
        <span className="spacer" />
        <button className="link" onClick={() => void ipc.revealPath(dir)}>
          打开目录
        </button>
      </div>
      {items.length === 0 && <div className="panel-empty">还没有待办。点上面的「+ 新建」写一条。</div>}
      {groups.map(([st, list]) =>
        list.length === 0 ? null : (
          <section key={st} className="bl-group">
            <div className="bl-group-head">
              <span className={`bl-tag st-${STATUSES.indexOf(st)}`}>{st}</span>
              <span className="bl-count">{list.length}</span>
            </div>
            {list.map((item) => (
              <BacklogRow key={item.id} item={item} />
            ))}
          </section>
        ),
      )}
    </div>
  );
}

function FoldersPage() {
  const data = useFolders((s) => s.data);
  const missing = useFolders((s) => s.missing);
  const update = useFolders((s) => s.update);
  const reload = useFolders((s) => s.reloadIfChanged);
  const workspaces = useStore((s) => s.workspaces);
  const home = useStore((s) => s.env?.home ?? "");
  const [filter, setFilter] = useState("");
  const [renaming, setRenaming] = useState<string | null>(null);

  useEffect(() => {
    const t = window.setInterval(() => void reload(), 2000);
    return () => window.clearInterval(t);
  }, [reload]);

  const q = filter.trim().toLowerCase();
  const match = (p: string, name?: string | null) => !q || p.toLowerCase().includes(q) || (name ?? "").toLowerCase().includes(q);
  const favorites = data.favorites.filter((f) => match(f.path, f.name));
  const recent = recentShown(data).filter((r) => match(r.path));
  const hasWs = (p: string) => workspaces.some((w) => samePath(w.cwd, p));

  const addFavorite = async () => {
    const picked = await open({ directory: true, multiple: false, title: "加入常用文件夹" }).catch(() => null);
    if (typeof picked === "string") update((d) => pin(d, picked));
  };

  const row = (path: string, name: string | null | undefined, fav: boolean) => (
    <div
      key={(fav ? "f:" : "r:") + path}
      className={"fd-row" + (missing.has(path) ? " missing" : "")}
      onContextMenu={(e) =>
        openMenu(e, [
          fav
            ? { label: "移出常用", onClick: () => update((d) => unpin(d, path)) }
            : { label: "加入常用", onClick: () => update((d) => pin(d, path)) },
          ...(fav
            ? [
                { label: "改名", onClick: () => setRenaming(path) },
                { label: "上移", onClick: () => update((d) => move(d, path, -1)) },
                { label: "下移", onClick: () => update((d) => move(d, path, 1)) },
              ]
            : [{ label: "从最近中移除", onClick: () => update((d) => forgetRecent(d, path)) }]),
          { separator: true, label: "" },
          { label: "在资源管理器中打开", onClick: () => void ipc.revealPath(path) },
          { label: "复制路径", onClick: () => void ipc.clipboardWriteText(path) },
        ])
      }
    >
      <div className="fd-main" onDoubleClick={() => openFolder(path)}>
        {renaming === path ? (
          <input
            autoFocus
            className="fd-rename"
            defaultValue={name ?? ""}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                const v = e.currentTarget.value;
                update((d) => rename(d, path, v));
                setRenaming(null);
              }
              if (e.key === "Escape") setRenaming(null);
            }}
            onBlur={() => setRenaming(null)}
          />
        ) : (
          <span className="fd-name">{label({ path, name })}</span>
        )}
        <span className="fd-path" title={path}>
          {abbreviate(path, home)}
        </span>
      </div>
      <div className="fd-actions">
        {hasWs(path) && <button onClick={() => openFolder(path)}>[跳到]</button>}
        <button disabled={missing.has(path)} onClick={() => openFolder(path, true)}>
          [+ 新开]
        </button>
      </div>
    </div>
  );

  return (
    <div className="panel-body">
      <input className="fd-filter" placeholder="筛选文件夹" value={filter} onChange={(e) => setFilter(e.target.value)} />
      <section className="fd-group">
        <div className="fd-group-head">
          常用
          <span className="spacer" />
          <button className="link" onClick={() => void addFavorite()}>
            + 添加
          </button>
        </div>
        {favorites.length === 0 && <div className="panel-empty">右键侧边栏的工作区可以「加入常用文件夹」</div>}
        {favorites.map((f) => row(f.path, f.name, true))}
      </section>
      <section className="fd-group">
        <div className="fd-group-head">最近</div>
        {recent.length === 0 && <div className="panel-empty">打开、切换过的工作区目录会出现在这里</div>}
        {recent.map((r) => row(r.path, null, false))}
      </section>
    </div>
  );
}

export function ComposeTodo() {
  const workspaces = useStore((s) => s.workspaces);
  const selected = useStore((s) => s.workspaces.find((w) => w.id === s.selectedId));
  const [title, setTitle] = useState("");
  const [project, setProject] = useState(selected?.cwd ?? "");
  const [text, setText] = useState("");
  const [busy, setBusy] = useState(false);
  const close = () => useStore.getState().setComposeOpen(false);
  const projects = Array.from(new Set(workspaces.map((w) => w.cwd)));

  const save = async () => {
    if (!title.trim() || busy) return;
    setBusy(true);
    const item = await useBacklog.getState().add(title, project, text);
    setBusy(false);
    if (item) {
      useStore.getState().flash(`已添加待办 ${item.id}`);
      close();
    } else {
      useStore.getState().flash("没能写入待办文件");
    }
  };

  return (
    <div className="modal-mask" onMouseDown={close}>
      <div className="modal" onMouseDown={(e) => e.stopPropagation()} onKeyDown={(e) => e.key === "Escape" && close()}>
        <h3>新建待办</h3>
        <label>
          标题
          <input autoFocus value={title} onChange={(e) => setTitle(e.target.value)} placeholder="一句话说清要做什么" />
        </label>
        <label>
          项目目录
          <div className="row">
            <input value={project} onChange={(e) => setProject(e.target.value)} list="compose-projects" />
            <datalist id="compose-projects">
              {projects.map((p) => (
                <option key={p} value={p} />
              ))}
            </datalist>
            <button
              onClick={async () => {
                const picked = await open({ directory: true, multiple: false, defaultPath: project || undefined }).catch(() => null);
                if (typeof picked === "string") setProject(picked);
              }}
            >
              选择…
            </button>
          </div>
        </label>
        <label>
          提示词（开工时会复制到剪贴板；留空就用标题）
          <textarea rows={8} value={text} onChange={(e) => setText(e.target.value)} />
        </label>
        <div className="modal-actions">
          <button onClick={close}>取消</button>
          <button className="primary" disabled={!title.trim() || busy} onClick={() => void save()}>
            保存
          </button>
        </div>
      </div>
    </div>
  );
}

export function RightPanel() {
  const tab = useStore((s) => s.settings.rightPanelTab);
  const s = useStore.getState;
  return (
    <aside className="right-panel">
      <div className="panel-head">
        <button className={"panel-tab" + (tab === "backlog" ? " active" : "")} onClick={() => s().setSettings({ rightPanelTab: "backlog" })}>
          待办
        </button>
        <button className={"panel-tab" + (tab === "folders" ? " active" : "")} onClick={() => s().setSettings({ rightPanelTab: "folders" })}>
          文件夹
        </button>
        <span className="spacer" />
        {tab === "backlog" && (
          <button className="link" onClick={() => s().setComposeOpen(true)}>
            [+ 新建]
          </button>
        )}
        <button className="icon-btn" title="收起" onClick={() => s().setSettings({ rightPanelOpen: false })}>
          ×
        </button>
      </div>
      {tab === "backlog" ? <BacklogPage /> : <FoldersPage />}
    </aside>
  );
}
