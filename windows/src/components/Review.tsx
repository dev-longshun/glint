// Review overlay: what changed in a repository since HEAD (staged, unstaged,
// untracked), one file at a time, syntax highlighted. Mac counterpart:
// Glint/Review/ReviewWindow.swift.
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { baseName, ipc, joinPath, type FileChange } from "../lib/ipc";
import { changeStarts, collapse, parseDiff, sides, type DiffLine, type Row } from "../lib/diff";
import { highlightLines, languageFor } from "../lib/highlight";
import { branchLabel } from "../lib/gitInfo";
import { useGit } from "../gitWatch";
import { useStore, visiblePaneId } from "../store";
import { peekSession } from "../terminal/session";
import { openMenu } from "./ContextMenu";

const CONTEXT = 3;
const MAX_ROWS = 20_000;
const RELOAD_MS = 4_000;

const KIND_BADGE: Record<FileChange["kind"], string> = {
  added: "A",
  modified: "M",
  deleted: "D",
  untracked: "U",
  typechange: "T",
  unmerged: "!",
};
const KIND_LABEL: Record<FileChange["kind"], string> = {
  added: "新增（已暂存）",
  modified: "修改",
  deleted: "删除",
  untracked: "新文件（未跟踪）",
  typechange: "类型变化",
  unmerged: "冲突",
};

interface LoadedDiff {
  path: string;
  lines: DiffLine[];
  oldHtml: string[];
  newHtml: string[];
  binary: boolean;
  tooLarge: boolean;
}

function splitPath(p: string): { dir: string; name: string } {
  const i = p.lastIndexOf("/");
  return i < 0 ? { dir: "", name: p } : { dir: p.slice(0, i + 1), name: p.slice(i + 1) };
}

function sameChange(a: FileChange | undefined, b: FileChange | undefined) {
  return !!a && !!b && a.kind === b.kind && a.additions === b.additions && a.deletions === b.deletions;
}

export function ReviewOverlay({ root }: { root: string }) {
  const [files, setFiles] = useState<FileChange[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [diff, setDiff] = useState<LoadedDiff | null>(null);
  const [loadingDiff, setLoadingDiff] = useState(false);
  const [fullFile, setFullFile] = useState(false);
  const [expanded, setExpanded] = useState<Set<number>>(new Set());
  const boxRef = useRef<HTMLDivElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const filesRef = useRef<FileChange[] | null>(null);
  const selectedRef = useRef<string | null>(null);
  const status = useGit((g) => Object.values(g.byCwd).find((s) => s?.root === root) ?? null);

  const close = useCallback(() => {
    const s = useStore.getState();
    s.setReview(null);
    const pane = visiblePaneId(s);
    if (pane) peekSession(pane)?.focus();
  }, []);

  const loadDiff = useCallback(
    async (file: FileChange) => {
      setLoadingDiff(true);
      try {
        const d = await ipc.gitFileDiff(root, file.path, file.kind === "untracked");
        const lines = parseDiff(d.text);
        const lang = languageFor(file.path);
        const sd = sides(lines);
        const loaded: LoadedDiff = {
          path: file.path,
          lines,
          oldHtml: highlightLines(sd.old, lang),
          newHtml: highlightLines(sd.new, lang),
          binary: d.binary,
          tooLarge: d.tooLarge,
        };
        // Another file may have been picked meanwhile.
        if (selectedRef.current === file.path) setDiff(loaded);
      } catch (e) {
        if (selectedRef.current === file.path) {
          setDiff({ path: file.path, lines: [], oldHtml: [], newHtml: [], binary: false, tooLarge: false });
        }
        setError(String(e));
      } finally {
        setLoadingDiff(false);
      }
    },
    [root],
  );

  const reloadFiles = useCallback(async () => {
    try {
      const list = await ipc.gitChanges(root);
      setError(null);
      const prev = filesRef.current;
      filesRef.current = list;
      setFiles(list);
      const cur = selectedRef.current;
      const keep = cur ? list.find((f) => f.path === cur) : undefined;
      const next = keep ?? list[0];
      selectedRef.current = next?.path ?? null;
      setSelected(next?.path ?? null);
      if (!next) setDiff(null);
      // Reload the diff when the file is new to the view or changed since.
      else if (!keep || !sameChange(prev?.find((f) => f.path === next.path), next)) void loadDiff(next);
    } catch (e) {
      setError(String(e));
      setFiles((f) => f ?? []);
    }
  }, [root, loadDiff]);

  useEffect(() => {
    boxRef.current?.focus();
    void reloadFiles();
    const t = window.setInterval(() => {
      if (useStore.getState().windowFocused) void reloadFiles();
    }, RELOAD_MS);
    return () => window.clearInterval(t);
  }, [reloadFiles]);

  const select = (file: FileChange) => {
    if (file.path === selected) return;
    selectedRef.current = file.path;
    setSelected(file.path);
    setExpanded(new Set());
    bodyRef.current?.scrollTo({ top: 0 });
    void loadDiff(file);
  };

  const rows: Row[] = useMemo(() => {
    if (!diff) return [];
    return fullFile ? diff.lines.map((_, index) => ({ type: "line" as const, index })) : collapse(diff.lines, CONTEXT, expanded);
  }, [diff, fullFile, expanded]);
  const starts = useMemo(() => (diff ? changeStarts(diff.lines) : []), [diff]);

  const jumpChange = (delta: number) => {
    const body = bodyRef.current;
    if (!body || starts.length === 0) return;
    const els = starts
      .map((i) => body.querySelector<HTMLElement>(`[data-line="${i}"]`))
      .filter((e): e is HTMLElement => !!e);
    const top = body.scrollTop + 40;
    const target =
      delta > 0 ? els.find((e) => e.offsetTop > top + 1) : [...els].reverse().find((e) => e.offsetTop < top - 1);
    if (target) body.scrollTo({ top: target.offsetTop - 40, behavior: "smooth" });
  };

  const fullPath = (p: string) => joinPath(root, ...p.split("/"));
  const fileMenu = (e: React.MouseEvent, f: FileChange) =>
    openMenu(e, [
      ...(f.kind === "deleted" ? [] : [{ label: "用默认程序打开", onClick: () => void ipc.openExternal(fullPath(f.path)) }]),
      { label: "在资源管理器中显示", onClick: () => void ipc.revealPath(f.kind === "deleted" ? root : fullPath(f.path)) },
      { label: "复制路径", onClick: () => void ipc.clipboardWriteText(fullPath(f.path)) },
      { label: "复制相对路径", onClick: () => void ipc.clipboardWriteText(f.path) },
    ]);

  const onKeyDown = (e: React.KeyboardEvent) => {
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    const list = files ?? [];
    const i = list.findIndex((f) => f.path === selected);
    switch (e.key) {
      case "Escape":
        close();
        break;
      case "ArrowDown":
      case "j":
        if (list[i + 1]) select(list[i + 1]);
        break;
      case "ArrowUp":
      case "k":
        if (i > 0) select(list[i - 1]);
        break;
      case "n":
        jumpChange(1);
        break;
      case "p":
        jumpChange(-1);
        break;
      case "f":
        setFullFile((v) => !v);
        break;
      case "r":
      case "F5":
        void reloadFiles();
        break;
      default:
        return;
    }
    e.preventDefault();
  };

  const totals = (files ?? []).reduce((t, f) => ({ add: t.add + f.additions, del: t.del + f.deletions }), { add: 0, del: 0 });
  const current = files?.find((f) => f.path === selected);

  return (
    <div className="review" ref={boxRef} tabIndex={-1} onKeyDown={onKeyDown}>
      <div className="rv-head">
        <span className="rv-repo" title={root}>
          {baseName(root)}
        </span>
        {status && <span className="rv-branch">⎇ {branchLabel(status)}</span>}
        {files && (
          <span className="rv-total">
            {files.length} 个文件 <span className="rv-add">+{totals.add}</span> <span className="rv-del">−{totals.del}</span>
          </span>
        )}
        <span className="spacer" />
        <button className="tool-btn" onClick={() => jumpChange(-1)} title="上一处改动  P">
          ↑
        </button>
        <button className="tool-btn" onClick={() => jumpChange(1)} title="下一处改动  N">
          ↓
        </button>
        <button className={"tool-btn" + (fullFile ? " active" : "")} onClick={() => setFullFile((v) => !v)} title="F">
          {fullFile ? "全文" : "只看改动"}
        </button>
        <button className="tool-btn" onClick={() => void reloadFiles()} title="刷新  R">
          刷新
        </button>
        <button className="tool-btn" onClick={close} title="关闭  Esc / Ctrl+Shift+G">
          ✕
        </button>
      </div>
      <div className="rv-main">
        <div className="rv-files">
          {files === null && <div className="panel-empty">读取中…</div>}
          {files?.length === 0 && <div className="panel-empty">{error ?? "没有改动"}</div>}
          {files?.map((f) => {
            const { dir, name } = splitPath(f.path);
            return (
              <div
                key={f.path}
                className={"rv-file" + (f.path === selected ? " selected" : "")}
                onClick={() => select(f)}
                onContextMenu={(e) => fileMenu(e, f)}
                title={`${f.path}\n${KIND_LABEL[f.kind]}`}
              >
                <span className={`rv-kind k-${f.kind}`}>{KIND_BADGE[f.kind]}</span>
                <span className="rv-fname">
                  {name}
                  {dir && <span className="rv-fdir">{dir}</span>}
                </span>
                {f.binary ? (
                  <span className="rv-count muted">二进制</span>
                ) : (
                  <span className="rv-count">
                    {f.additions > 0 && <span className="rv-add">+{f.additions}</span>}
                    {f.deletions > 0 && <span className="rv-del">−{f.deletions}</span>}
                  </span>
                )}
              </div>
            );
          })}
        </div>
        <div className="rv-diff" ref={bodyRef}>
          {current && (
            <div className="rv-diff-head">
              <span className={`rv-kind k-${current.kind}`}>{KIND_BADGE[current.kind]}</span>
              <span className="rv-diff-path">{current.path}</span>
              {loadingDiff && <span className="muted">读取中…</span>}
            </div>
          )}
          {error && files && files.length > 0 && <div className="rv-error">{error}</div>}
          {diff && diff.path === selected && <DiffBody diff={diff} rows={rows} onExpand={(start) => setExpanded((s) => new Set(s).add(start))} />}
        </div>
      </div>
    </div>
  );
}

function DiffBody({ diff, rows, onExpand }: { diff: LoadedDiff; rows: Row[]; onExpand: (start: number) => void }) {
  if (diff.binary) return <div className="panel-empty">二进制文件，不显示内容</div>;
  if (diff.tooLarge) return <div className="panel-empty">文件太大，不显示内容</div>;
  if (diff.lines.length === 0) return <div className="panel-empty">没有内容改动（可能只改了权限或换行符）</div>;
  const shown = rows.slice(0, MAX_ROWS);
  return (
    <div className="rv-code">
      {shown.map((r) => {
        if (r.type === "gap") {
          return (
            <div key={`g${r.start}`} className="rv-gap" onClick={() => onExpand(r.start)}>
              ⋯ 展开 {r.end - r.start} 行未改动
            </div>
          );
        }
        const l = diff.lines[r.index];
        const html = l.kind === "del" ? diff.oldHtml[l.oldNo! - 1] : diff.newHtml[l.newNo! - 1];
        return (
          <div key={r.index} data-line={r.index} className={`rv-line ${l.kind}`}>
            <span className="rv-no">{l.oldNo ?? ""}</span>
            <span className="rv-no">{l.newNo ?? ""}</span>
            <span className="rv-sign">{l.kind === "add" ? "+" : l.kind === "del" ? "−" : ""}</span>
            <span className="rv-text" dangerouslySetInnerHTML={{ __html: html ?? "" }} />
          </div>
        );
      })}
      {rows.length > MAX_ROWS && <div className="panel-empty">还有 {rows.length - MAX_ROWS} 行没有显示</div>}
    </div>
  );
}
