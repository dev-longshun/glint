// In-app updates (tauri-plugin-updater). Checks at launch, every 30 minutes,
// and when the window comes back after 10+ minutes away. Installing
// downloads the signed installer, runs it in passive mode and restarts.
import { check, type Update } from "@tauri-apps/plugin-updater";
import { relaunch } from "@tauri-apps/plugin-process";
import { prepareForExit } from "./agentWatch";
import { create } from "zustand";

interface UpdaterState {
  available: boolean;
  version: string | null;
  notes: string | null;
  checking: boolean;
  installing: boolean;
  progress: number | null;
  lastCheck: number;
  error: string | null;
  update: Update | null;
  check(manual?: boolean): Promise<void>;
  install(): Promise<void>;
}

export const useUpdater = create<UpdaterState>((set, get) => ({
  available: false,
  version: null,
  notes: null,
  checking: false,
  installing: false,
  progress: null,
  lastCheck: 0,
  error: null,
  update: null,

  async check(manual = false) {
    if (get().checking || get().installing) return;
    set({ checking: true, error: null });
    try {
      const update = await check();
      if (update) {
        set({ available: true, version: update.version, notes: update.body ?? null, update });
      } else if (manual) {
        set({ available: false, version: null, update: null });
      }
    } catch (e) {
      // Keep what we knew; a failed background check isn't news.
      if (manual) set({ error: String(e) });
    } finally {
      set({ checking: false, lastCheck: Date.now() });
    }
  },

  async install() {
    if (get().installing) return;
    // Re-check right before installing so a stale result never installs an
    // older build than the newest one.
    let update = get().update;
    try {
      update = (await check()) ?? update;
    } catch {
      /* use what we had */
    }
    if (!update) return;
    set({ installing: true, progress: 0, error: null });
    let total = 0;
    let done = 0;
    try {
      // On Windows the installer takes over and this process exits mid-call.
      await prepareForExit();
      await update.downloadAndInstall((ev) => {
        if (ev.event === "Started") total = ev.data.contentLength ?? 0;
        if (ev.event === "Progress") {
          done += ev.data.chunkLength;
          set({ progress: total ? done / total : null });
        }
      });
      await relaunch();
    } catch (e) {
      set({ installing: false, progress: null, error: String(e) });
    }
  },
}));

export function startUpdateChecks() {
  const u = useUpdater.getState();
  window.setTimeout(() => void u.check(), 5000);
  window.setInterval(() => void useUpdater.getState().check(), 30 * 60 * 1000);
  window.addEventListener("focus", () => {
    if (Date.now() - useUpdater.getState().lastCheck > 10 * 60 * 1000) void useUpdater.getState().check();
  });
}
