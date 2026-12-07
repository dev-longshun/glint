// Current directory reported by the shell at each prompt (shell integration
// set up in src-tauri/src/pty.rs):
// - PowerShell / cmd: OSC 9;9;"C:\path" (Windows Terminal's convention)
// - Git Bash (and most Unix shells): OSC 7;file://host/path

/** Payload of OSC 9 (after "9;"), e.g. `9;"C:\Users\a"`. Null for other OSC 9 uses. */
export function parseOsc9(data: string): string | null {
  if (!data.startsWith("9;")) return null;
  let p = data.slice(2).trim();
  if (p.length >= 2 && p.startsWith('"') && p.endsWith('"')) p = p.slice(1, -1);
  return p || null;
}

/**
 * Payload of OSC 7, e.g. `file://HOST/c/Users/a` from Git Bash.
 * On Windows, MSYS paths (`/c/Users/a`) and `/C:/Users/a` become `C:\Users\a`;
 * other paths (`/tmp`) can't be mapped and are dropped.
 */
export function parseOsc7(data: string, windows: boolean): string | null {
  const m = /^file:\/\/[^/]*(\/.*)$/.exec(data.trim());
  if (!m) return null;
  let path: string;
  try {
    path = decodeURIComponent(m[1]);
  } catch {
    path = m[1];
  }
  if (!windows) return path;
  const msys = /^\/([A-Za-z])(?:\/(.*))?$/.exec(path);
  if (msys) return `${msys[1].toUpperCase()}:\\${(msys[2] ?? "").replace(/\//g, "\\")}`;
  const drive = /^\/([A-Za-z]):(\/.*)?$/.exec(path);
  if (drive) return `${drive[1].toUpperCase()}:${(drive[2] ?? "\\").replace(/\//g, "\\")}`;
  return null;
}
