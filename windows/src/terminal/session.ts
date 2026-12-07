// One terminal = one xterm instance + one ConPTY session, created the first
// time its pane is shown and kept alive (with its scrollback) while hidden.
//
// Performance with many terminals:
// - hidden terminals sit in a display:none holder, where xterm pauses
//   rendering but keeps parsing output into its buffer
// - only the visible terminal holds a WebGL context (Chromium allows ~16 per
//   page); it's released when the tab is hidden and re-created when shown
// - the PTY is spawned lazily, so restoring 20 tabs doesn't start 20 shells
import { Terminal } from "@xterm/xterm";
import { FitAddon } from "@xterm/addon-fit";
import { Unicode11Addon } from "@xterm/addon-unicode11";
import { WebLinksAddon } from "@xterm/addon-web-links";
import { WebglAddon } from "@xterm/addon-webgl";
import { ipc } from "../lib/ipc";
import { parseOsc7, parseOsc9 } from "../lib/shellCwd";
import { themeById, xtermTheme } from "../lib/themes";
import { useStore } from "../store";
import { installInput } from "./input";
import { handleAppShortcut } from "../shortcuts";

export const FONT_FAMILY =
  '"JetBrains Mono", "LXGW WenKai Mono", "Cascadia Mono", Consolas, "Microsoft YaHei UI", monospace';

let holder: HTMLDivElement | null = null;
function offscreen(): HTMLDivElement {
  if (!holder) {
    holder = document.createElement("div");
    holder.style.display = "none";
    document.body.appendChild(holder);
  }
  return holder;
}

/** Quote a path for pasting when it has characters a shell would split on. */
export function pastePath(p: string): string {
  return /[\s'"&()^;,]/.test(p) ? `"${p}"` : p;
}

export class TermSession {
  readonly term: Terminal;
  readonly el: HTMLDivElement;
  private fit = new FitAddon();
  private webgl: WebglAddon | null = null;
  private opened = false;
  private spawned = false;
  private resizeObs: ResizeObserver | null = null;
  private lastSize = { cols: 0, rows: 0 };
  private disposeInput: (() => void) | null = null;
  private fitFrame = 0;
  /** When the shell was (re)started; agents may still be launching right after. */
  spawnedAt = 0;

  constructor(
    readonly id: string,
    private cwd: string,
    private startup?: string,
  ) {
    const s = useStore.getState();
    const env = s.env;
    this.term = new Terminal({
      fontFamily: FONT_FAMILY,
      fontSize: s.settings.fontSize,
      lineHeight: 1.2,
      cursorStyle: "bar",
      cursorBlink: true,
      allowProposedApi: true,
      scrollback: 10000,
      theme: xtermTheme(themeById(s.settings.themeId)),
      windowsPty: env?.windowsBuild ? { backend: "conpty", buildNumber: env.windowsBuild } : undefined,
      rightClickSelectsWord: false,
      drawBoldTextInBrightColors: false,
    });
    this.el = document.createElement("div");
    this.el.className = "term-host";
    offscreen().appendChild(this.el);

    this.term.loadAddon(this.fit);
    this.term.loadAddon(new Unicode11Addon());
    this.term.unicode.activeVersion = "11";
    this.term.loadAddon(
      new WebLinksAddon((_e, uri) => {
        void ipc.openExternal(uri);
      }),
    );
    this.term.onTitleChange((title) => useStore.getState().setPaneTitle(this.id, title));
    this.term.onData((data) => this.write(data));
    this.term.onBinary((data) => this.write(data));
    // Shell integration (src-tauri/src/pty.rs): the directory at each prompt.
    const windows = env?.platform === "windows";
    this.term.parser.registerOscHandler(9, (data) => {
      const cwd = parseOsc9(data);
      if (!cwd) return false;
      useStore.getState().setPaneCwd(this.id, cwd);
      return true;
    });
    this.term.parser.registerOscHandler(7, (data) => {
      const cwd = parseOsc7(data, windows);
      if (cwd) useStore.getState().setPaneCwd(this.id, cwd);
      return true;
    });
    // Clicking into a split makes it the focused pane.
    this.el.addEventListener("focusin", () => useStore.getState().focusPane(this.id));
  }

  write(data: string) {
    if (!this.spawned) return;
    void ipc.ptyWrite(this.id, data).catch(() => {});
  }

  /** Show in `slot` (opens / spawns on first use). */
  async attach(slot: HTMLElement, focus = true) {
    slot.appendChild(this.el);
    if (!this.opened) {
      this.opened = true;
      this.term.open(this.el);
      this.disposeInput = installInput(this.term, this.el, {
        send: (d) => this.write(d),
        paste: () => void this.paste(),
        copySelection: () => this.copySelection(),
        shortcut: (ev) => handleAppShortcut(ev),
      });
      this.el.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        // Windows Terminal convention: right-click copies a selection,
        // otherwise pastes.
        if (!this.copySelection()) void this.paste();
      });
    }
    this.enableWebgl();
    this.resizeObs?.disconnect();
    this.resizeObs = new ResizeObserver(() => this.scheduleFit());
    this.resizeObs.observe(this.el);
    this.fitNow();
    if (!this.spawned) await this.spawn();
    this.term.refresh(0, this.term.rows - 1);
    if (focus) this.focus();
  }

  detach() {
    this.resizeObs?.disconnect();
    this.resizeObs = null;
    this.disableWebgl();
    offscreen().appendChild(this.el);
  }

  focus() {
    this.term.focus();
  }

  private enableWebgl() {
    if (this.webgl) return;
    try {
      const addon = new WebglAddon();
      addon.onContextLoss(() => this.disableWebgl());
      this.term.loadAddon(addon);
      this.webgl = addon;
    } catch {
      this.webgl = null; // falls back to the DOM renderer
    }
  }

  private disableWebgl() {
    try {
      this.webgl?.dispose();
    } catch {
      /* already gone */
    }
    this.webgl = null;
  }

  private scheduleFit() {
    cancelAnimationFrame(this.fitFrame);
    this.fitFrame = requestAnimationFrame(() => this.fitNow());
  }

  private fitNow() {
    if (!this.el.isConnected || this.el.clientWidth === 0) return;
    try {
      this.fit.fit();
    } catch {
      return;
    }
    const { cols, rows } = this.term;
    if (cols !== this.lastSize.cols || rows !== this.lastSize.rows) {
      this.lastSize = { cols, rows };
      if (this.spawned) void ipc.ptyResize(this.id, cols, rows).catch(() => {});
    }
  }

  private async spawn() {
    const s = useStore.getState();
    this.spawned = true;
    this.spawnedAt = Date.now();
    let firstOutput = true;
    try {
      await ipc.ptySpawn(
        { id: this.id, cwd: s.panes[this.id]?.cwd ?? this.cwd, cols: this.term.cols, rows: this.term.rows, shell: s.settings.shell },
        (bytes) => {
          this.term.write(bytes);
          if (firstOutput && this.startup) {
            firstOutput = false;
            const cmd = this.startup;
            this.startup = undefined;
            // Give the shell a moment to draw its prompt.
            window.setTimeout(() => this.write(cmd + "\r"), 250);
          }
        },
      );
    } catch (e) {
      this.spawned = false;
      this.term.writeln(`\r\n\x1b[31m无法启动终端：${String(e)}\x1b[0m`);
    }
  }

  /** Restart after the shell exited. */
  async respawn() {
    if (this.spawned) {
      await ipc.ptyKill(this.id).catch(() => {});
    }
    this.spawned = false;
    this.term.reset();
    useStore.getState().markExited(this.id, false);
    await this.spawn();
    this.fitNow();
    this.focus();
  }

  markExited() {
    this.spawned = false;
    this.term.writeln("\r\n\x1b[2m[进程已退出]\x1b[0m");
  }

  copySelection(): boolean {
    if (!this.term.hasSelection()) return false;
    const text = this.term.getSelection();
    this.term.clearSelection();
    void ipc.clipboardWriteText(text);
    return true;
  }

  async paste() {
    const clip = await ipc.clipboardReadForPaste();
    const s = useStore.getState();
    switch (clip.kind) {
      case "files":
        this.term.paste(clip.paths.map(pastePath).join(" ") + " ");
        break;
      case "text":
        this.term.paste(clip.text);
        break;
      case "image": {
        const agent = s.agents[this.id]?.kind;
        if (s.settings.imagePaste === "key" && agent) {
          // Let the CLI read the clipboard itself: Claude Code uses Alt+V
          // on Windows, Codex Ctrl+Alt+V.
          this.write(agent === "claude" ? "\x1bv" : "\x1b\x16");
        } else {
          this.term.paste(pastePath(clip.path) + " ");
        }
        break;
      }
      case "empty":
        break;
    }
    this.focus();
  }

  /** Paste dropped files' paths. */
  pastePaths(paths: string[]) {
    if (paths.length === 0) return;
    this.term.paste(paths.map(pastePath).join(" ") + " ");
    this.focus();
  }

  applyTheme(themeId: string) {
    this.term.options.theme = xtermTheme(themeById(themeId));
  }

  applyFontSize(size: number) {
    this.term.options.fontSize = size;
    this.scheduleFit();
  }

  clearAtlas() {
    if (this.opened) this.term.clearTextureAtlas();
  }

  dispose() {
    this.resizeObs?.disconnect();
    this.disposeInput?.();
    this.disableWebgl();
    void ipc.ptyKill(this.id).catch(() => {});
    this.term.dispose();
    this.el.remove();
  }
}

const sessions = new Map<string, TermSession>();

export function getSession(id: string, cwd: string, startup?: string): TermSession {
  let s = sessions.get(id);
  if (!s) {
    s = new TermSession(id, cwd, startup);
    sessions.set(id, s);
  }
  return s;
}

export function peekSession(id: string): TermSession | undefined {
  return sessions.get(id);
}

export function allSessions(): TermSession[] {
  return [...sessions.values()];
}

/** Panes whose shell started less than `ms` ago. */
export function freshPanes(ms: number): Set<string> {
  const cutoff = Date.now() - ms;
  return new Set([...sessions.values()].filter((s) => s.spawnedAt > cutoff).map((s) => s.id));
}

/** Drop sessions whose panes no longer exist. */
export function pruneSessions(liveIds: Set<string>) {
  for (const [id, s] of sessions) {
    if (!liveIds.has(id)) {
      s.dispose();
      sessions.delete(id);
    }
  }
}
