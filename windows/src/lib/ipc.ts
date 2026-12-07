// Typed wrappers around the Rust commands in src-tauri/src/lib.rs.
import { Channel, invoke } from "@tauri-apps/api/core";

export interface Environment {
  platform: "windows" | "other";
  home: string;
  glintDir: string;
  windowsBuild: number | null;
  shells: [string, boolean][];
  version: string;
}

export type ClipboardPaste =
  | { kind: "files"; paths: string[] }
  | { kind: "text"; text: string }
  | { kind: "image"; path: string }
  | { kind: "empty" };

export interface HookStatus {
  agent: "claude" | "codex";
  state: "absent" | "notInstalled" | "installed" | "stale" | "invalid";
  configPath: string;
}

export interface AgentScan {
  /** Panes whose shell was looked at; others weren't scanned. */
  panes: string[];
  agents: { pane: string; kind: "claude" | "codex"; args: string[] }[];
}

export interface FileStamp {
  name: string;
  mtimeMs: number;
  size: number;
}

export const ipc = {
  environment: () => invoke<Environment>("environment"),

  ptySpawn: (
    req: { id: string; cwd?: string; cols: number; rows: number; shell?: string; env?: Record<string, string> },
    onData: (bytes: Uint8Array) => void,
  ) => {
    const output = new Channel<ArrayBuffer | number[]>();
    output.onmessage = (msg) => onData(msg instanceof ArrayBuffer ? new Uint8Array(msg) : Uint8Array.from(msg));
    return invoke<void>("pty_spawn", { req, output });
  },
  ptyWrite: (id: string, data: string) => invoke<void>("pty_write", { id, data }),
  ptyResize: (id: string, cols: number, rows: number) => invoke<void>("pty_resize", { id, cols, rows }),
  ptyKill: (id: string) => invoke<void>("pty_kill", { id }),
  agentScan: () => invoke<AgentScan>("agent_scan"),

  clipboardReadForPaste: () => invoke<ClipboardPaste>("clipboard_read_for_paste"),
  clipboardWriteText: (text: string) => invoke<void>("clipboard_write_text", { text }),

  hooksStatus: () => invoke<HookStatus[]>("hooks_status"),
  hooksInstall: (agent: string) => invoke<HookStatus>("hooks_install", { agent }),
  hooksUninstall: (agent: string) => invoke<HookStatus>("hooks_uninstall", { agent }),

  fsListMd: (dir: string) => invoke<FileStamp[]>("fs_list_md", { dir }),
  fsReadText: (path: string) => invoke<string | null>("fs_read_text", { path }),
  fsWriteText: (path: string, content: string, createNew = false) =>
    invoke<void>("fs_write_text", { path, content, createNew }),
  fsMoveInto: (from: string, toDir: string) => invoke<string>("fs_move_into", { from, toDir }),
  fsDirsExist: (paths: string[]) => invoke<boolean[]>("fs_dirs_exist", { paths }),

  stateLoad: (name: string) => invoke<string | null>("state_load", { name }),
  stateSave: (name: string, content: string) => invoke<void>("state_save", { name, content }),

  revealPath: (path: string) => invoke<void>("reveal_path", { path }),
  openExternal: (target: string) => invoke<void>("open_external", { target }),
};

/** Join path parts with the platform separator of `base`. */
export function joinPath(base: string, ...parts: string[]): string {
  const sep = base.includes("\\") ? "\\" : "/";
  return [base.replace(/[\\/]+$/, ""), ...parts].join(sep);
}

export function baseName(path: string): string {
  const parts = path.replace(/[\\/]+$/, "").split(/[\\/]/);
  return parts[parts.length - 1] || path;
}
