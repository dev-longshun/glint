// Favorite + recent folders in ~/.glint/folders.json — port of the Mac
// `FolderShelfData` (Glint/Workspace/FolderShelf.swift). Same JSON shape;
// dates are ISO 8601 without fractional seconds (what Swift's .iso8601
// decoder accepts).
import { create } from "zustand";
import { baseName, ipc, joinPath } from "./ipc";

export interface FavoriteFolder {
  path: string;
  name?: string | null;
}

export interface RecentFolder {
  path: string;
  lastUsed: string;
  count: number;
}

export interface ShelfData {
  favorites: FavoriteFolder[];
  recent: RecentFolder[];
}

export const RECENT_KEPT = 40;
export const RECENT_SHOWN = 12;

export function isoNow(d = new Date()): string {
  return d.toISOString().replace(/\.\d{3}Z$/, "Z");
}

export function normalize(p: string): string {
  let out = p.trim();
  const windows = /^[A-Za-z]:[\\/]/.test(out) || out.startsWith("\\\\");
  if (windows) out = out.replace(/\//g, "\\");
  while (out.length > 1 && /[\\/]$/.test(out) && !/^[A-Za-z]:\\$/.test(out)) out = out.slice(0, -1);
  return out;
}

function samePath(a: string, b: string): boolean {
  const windows = /^[A-Za-z]:/.test(a);
  return windows ? a.toLowerCase() === b.toLowerCase() : a === b;
}

function under(p: string, root: string): boolean {
  if (!root) return false;
  const sep = root.includes("\\") ? "\\" : "/";
  return samePath(p, root) || p.toLowerCase().startsWith(root.toLowerCase().replace(/[\\/]+$/, "") + sep);
}

/** Home, a drive root, Glint's own state and temp folders say nothing about where work happens. */
export function worthRemembering(p: string, home: string, noise: string[]): boolean {
  if (!p || /^[A-Za-z]:\\?$/.test(p) || p === "/" || samePath(p, home)) return false;
  return !noise.some((n) => under(p, n));
}

export function label(f: { path: string; name?: string | null }): string {
  return f.name?.trim() ? f.name : baseName(f.path);
}

export function abbreviate(p: string, home: string): string {
  if (samePath(p, home)) return "~";
  if (under(p, home)) return "~" + p.slice(home.length);
  return p;
}

// ── pure transforms (tested) ────────────────────────────────

export function pin(d: ShelfData, path: string): ShelfData {
  const p = normalize(path);
  if (d.favorites.some((f) => samePath(f.path, p))) return d;
  return { ...d, favorites: [...d.favorites, { path: p, name: null }] };
}

export function unpin(d: ShelfData, path: string): ShelfData {
  return { ...d, favorites: d.favorites.filter((f) => !samePath(f.path, path)) };
}

export function move(d: ShelfData, path: string, delta: number): ShelfData {
  const i = d.favorites.findIndex((f) => samePath(f.path, path));
  const j = i + delta;
  if (i < 0 || j < 0 || j >= d.favorites.length) return d;
  const favorites = [...d.favorites];
  [favorites[i], favorites[j]] = [favorites[j], favorites[i]];
  return { ...d, favorites };
}

export function rename(d: ShelfData, path: string, name: string): ShelfData {
  return {
    ...d,
    favorites: d.favorites.map((f) => (samePath(f.path, path) ? { ...f, name: name.trim() || null } : f)),
  };
}

export function noteUsed(d: ShelfData, path: string, now: string, home: string, noise: string[]): ShelfData | null {
  const p = normalize(path);
  if (!worthRemembering(p, home, noise)) return null;
  const recent = [...d.recent];
  const i = recent.findIndex((r) => samePath(r.path, p));
  if (i >= 0) recent[i] = { ...recent[i], lastUsed: now, count: recent[i].count + 1 };
  else recent.push({ path: p, lastUsed: now, count: 1 });
  recent.sort((a, b) => (a.lastUsed < b.lastUsed ? 1 : a.lastUsed > b.lastUsed ? -1 : 0));
  return { ...d, recent: recent.slice(0, RECENT_KEPT) };
}

export function forgetRecent(d: ShelfData, path: string): ShelfData {
  return { ...d, recent: d.recent.filter((r) => !samePath(r.path, path)) };
}

export function recentShown(d: ShelfData): RecentFolder[] {
  return d.recent
    .filter((r) => !d.favorites.some((f) => samePath(f.path, r.path)))
    .sort((a, b) => (a.lastUsed < b.lastUsed ? 1 : -1))
    .slice(0, RECENT_SHOWN);
}

export { samePath };

// ── store + disk ────────────────────────────────────────────

interface FolderState {
  data: ShelfData;
  missing: Set<string>;
  file: string | null;
  home: string;
  noise: string[];
  lastText: string | null;
  load(glintDir: string, home: string, temp?: string): Promise<void>;
  reloadIfChanged(): Promise<void>;
  update(change: (d: ShelfData) => ShelfData | null): void;
  refreshMissing(): Promise<void>;
}

let saveTimer: number | undefined;

export const useFolders = create<FolderState>((set, get) => ({
  data: { favorites: [], recent: [] },
  missing: new Set(),
  file: null,
  home: "",
  noise: [],
  lastText: null,

  async load(glintDir, home, temp) {
    const file = joinPath(glintDir, "folders.json");
    const noise = [glintDir, joinPath(home, "AppData", "Local", "Temp"), temp ?? ""].filter(Boolean);
    set({ file, home, noise });
    await get().reloadIfChanged();
  },

  async reloadIfChanged() {
    const { file } = get();
    if (!file) return;
    const text = await ipc.fsReadText(file).catch(() => null);
    if (text === get().lastText) return;
    let data: ShelfData = { favorites: [], recent: [] };
    try {
      const o = JSON.parse(text ?? "{}");
      data = {
        favorites: Array.isArray(o.favorites) ? o.favorites.filter((f: FavoriteFolder) => f?.path) : [],
        recent: Array.isArray(o.recent) ? o.recent.filter((r: RecentFolder) => r?.path) : [],
      };
    } catch {
      /* unreadable → empty, never overwrite until the user changes something */
    }
    set({ data, lastText: text });
    void get().refreshMissing();
  },

  update(change) {
    const next = change(get().data);
    if (!next || next === get().data) return;
    set({ data: next });
    window.clearTimeout(saveTimer);
    saveTimer = window.setTimeout(() => {
      const { file, data } = get();
      if (!file) return;
      const text = JSON.stringify(data, null, 2) + "\n";
      set({ lastText: text });
      void ipc.fsWriteText(file, text);
      void get().refreshMissing();
    }, 300);
  },

  async refreshMissing() {
    const { data } = get();
    const paths = [...data.favorites.map((f) => f.path), ...data.recent.map((r) => r.path)];
    const exists = await ipc.fsDirsExist(paths).catch(() => paths.map(() => true));
    set({ missing: new Set(paths.filter((_, i) => !exists[i])) });
  },
}));

export function noteFolderUse(path: string) {
  const s = useFolders.getState();
  if (!s.file) return;
  s.update((d) => noteUsed(d, path, isoNow(), s.home, s.noise));
}
