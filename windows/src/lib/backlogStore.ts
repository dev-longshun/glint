// The backlog panel's data: polls ~/.glint/backlog once a second while the
// panel is open (the Assistant edits files in place), same as the Mac
// `BacklogStore`.
import { create } from "zustand";
import {
  dayString,
  fileName,
  itemFrom,
  newDocument,
  parseLimits,
  setField,
  type BacklogItem,
  type BacklogStatus,
  type Limits,
} from "./backlog";
import { ipc, joinPath } from "./ipc";

interface BacklogState {
  dir: string;
  home: string;
  items: BacklogItem[];
  limits: Limits;
  signature: string;
  configure(glintDir: string, home: string): void;
  reloadIfChanged(force?: boolean): Promise<void>;
  rewrite(item: BacklogItem, transform: (text: string) => string): Promise<boolean>;
  setStatus(item: BacklogItem, status: BacklogStatus): Promise<boolean>;
  markDone(item: BacklogItem): Promise<boolean>;
  add(title: string, project: string, text: string): Promise<BacklogItem | null>;
  highestNumber(): Promise<number>;
}

export const useBacklog = create<BacklogState>((set, get) => ({
  dir: "",
  home: "",
  items: [],
  limits: { total: 2 },
  signature: "",

  configure(glintDir, home) {
    set({ dir: joinPath(glintDir, "backlog"), home });
  },

  async reloadIfChanged(force = false) {
    const { dir, home } = get();
    if (!dir) return;
    const stamps = await ipc.fsListMd(dir).catch(() => []);
    const limitsText = await ipc.fsReadText(joinPath(dir, "limits.json")).catch(() => null);
    const signature = stamps.map((s) => `${s.name}|${s.mtimeMs}|${s.size}`).join("\n") + "\n" + (limitsText ?? "");
    if (!force && signature === get().signature) return;
    const items: BacklogItem[] = [];
    for (const s of stamps) {
      const path = joinPath(dir, s.name);
      const text = await ipc.fsReadText(path).catch(() => null);
      if (text === null) {
        items.push({ ...itemFrom(s.name, path, "", home), problem: "不是 UTF-8 文本文件" });
        continue;
      }
      items.push(itemFrom(s.name, path, text, home));
    }
    const live = items
      .filter((i) => i.status !== "完成")
      .sort((a, b) => (a.number ?? 1e9) - (b.number ?? 1e9) || a.id.localeCompare(b.id));
    set({ items: live, signature, limits: parseLimits(limitsText) });
  },

  async rewrite(item, transform) {
    try {
      const text = await ipc.fsReadText(item.path);
      if (text === null) throw new Error("gone");
      const updated = transform(text);
      if (updated !== text) await ipc.fsWriteText(item.path, updated);
      await get().reloadIfChanged(true);
      return true;
    } catch {
      await get().reloadIfChanged(true);
      return false;
    }
  },

  async setStatus(item, status) {
    if (status === "完成") return get().markDone(item);
    return get().rewrite(item, (text) => {
      let t = setField(text, "status", status);
      if (status !== "进行中" && item.status === "进行中") {
        t = setField(t, "started", "");
        t = setField(t, "workspace", "");
      }
      return t;
    });
  },

  async markDone(item) {
    const ok = await get().rewrite(item, (t) => setField(t, "status", "完成"));
    if (!ok) return false;
    try {
      await ipc.fsMoveInto(item.path, joinPath(get().dir, "done"));
    } catch {
      return false;
    } finally {
      await get().reloadIfChanged(true);
    }
    return true;
  },

  async highestNumber() {
    const { dir } = get();
    const names = [
      ...(await ipc.fsListMd(dir).catch(() => [])),
      ...(await ipc.fsListMd(joinPath(dir, "done")).catch(() => [])),
    ].map((s) => s.name);
    return names.reduce((max, n) => {
      const m = /^\d+/.exec(n);
      return m ? Math.max(max, Number(m[0])) : max;
    }, 0);
  },

  async add(title, project, text) {
    const t = title.trim();
    if (!t) return null;
    let number = (await get().highestNumber()) + 1;
    for (let attempt = 0; attempt < 20; attempt++) {
      const name = fileName(number, project, t);
      const path = joinPath(get().dir, name);
      try {
        await ipc.fsWriteText(path, newDocument(number, t, project, text, dayString()), true);
        await get().reloadIfChanged(true);
        return get().items.find((i) => i.id === name) ?? null;
      } catch (e) {
        if (String(e).includes("exists")) {
          number++;
          continue;
        }
        return null;
      }
    }
    return null;
  },
}));

export function doingCount(items: BacklogItem[]): number {
  return items.filter((i) => i.status === "进行中" && !i.problem).length;
}
