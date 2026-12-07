// User actions that touch more than one store.
import { ask, open } from "@tauri-apps/plugin-dialog";
import { dayString, setField, workspaceName, type BacklogItem } from "./lib/backlog";
import { doingCount, useBacklog } from "./lib/backlogStore";
import { ipc } from "./lib/ipc";
import { useStore } from "./store";

export async function openNewWorkspace(startup?: string) {
  const s = useStore.getState();
  const current = s.workspaces.find((w) => w.id === s.selectedId);
  const picked = await open({
    directory: true,
    multiple: false,
    defaultPath: current?.cwd ?? s.env?.home,
    title: "选择工作区目录",
  }).catch(() => null);
  if (typeof picked === "string" && picked) s.newWorkspace(picked, { startup });
}

/** Open (or focus) a workspace for a folder. */
export function openFolder(path: string, alwaysNew = false) {
  const s = useStore.getState();
  if (!alwaysNew) {
    const existing = s.workspaces.find((w) => samePathLoose(w.cwd, path));
    if (existing) {
      s.selectWorkspace(existing.id);
      return;
    }
  }
  s.newWorkspace(path);
}

function samePathLoose(a: string, b: string) {
  const n = (p: string) => p.replace(/[\\/]+$/, "").toLowerCase();
  return n(a) === n(b);
}

/**
 * 开工: new workspace in the project folder named after the to-do, prompt
 * on the clipboard, file marked 进行中 — same as the Mac `BacklogStore.start`.
 */
export async function startBacklogItem(item: BacklogItem) {
  const s = useStore.getState();
  if (item.status === "待审核") {
    s.flash("这条待办还没审核，先把它改成「待办」再开工");
    return;
  }
  if (!item.project) {
    s.flash("这条待办没有写项目目录");
    return;
  }
  const [exists] = await ipc.fsDirsExist([item.project]);
  if (!exists) {
    s.flash(`找不到项目目录：${item.project}`);
    return;
  }
  const backlog = useBacklog.getState();
  const { total } = backlog.limits;
  if (total > 0 && doingCount(backlog.items) >= total) {
    const go = await ask(`同时进行中的待办已经有 ${total} 个，还要再开一个吗？`, {
      title: "名额已满",
      okLabel: "仍然开工",
      cancelLabel: "先不开",
    }).catch(() => false);
    if (!go) return;
  }
  const wsId = s.newWorkspace(item.project, { name: workspaceName(item) });
  await ipc.clipboardWriteText(item.prompt).catch(() => {});
  const ok = await backlog.rewrite(item, (text) => {
    let t = setField(text, "status", "进行中");
    t = setField(t, "started", dayString());
    return setField(t, "workspace", wsId);
  });
  s.flash(ok ? "提示词已复制，粘贴到新工作区里就能开始" : "工作区已打开，但待办文件没能更新");
}

export async function copyPrompt(item: BacklogItem) {
  await ipc.clipboardWriteText(item.prompt).catch(() => {});
  useStore.getState().flash("提示词已复制");
}
