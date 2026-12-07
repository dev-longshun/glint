// Agent session restore — port of the Mac `PaneAgentKind.restoreCommand`,
// `permissionFlags(fromArguments:)` and `WorkspaceStore.restoreLaunchFlags`
// (Glint/Agent/PaneAgentState.swift). Panes started with permission flags
// (`claude --dangerously-skip-permissions`, `codex --sandbox …`) come back
// in the same mode after a restart.
import type { AgentKind } from "./agentStatus";

interface FlagSpec {
  name: string;
  aliases?: string[];
  takesValue?: boolean;
  isPermission?: boolean;
}

const SPECS: Record<AgentKind, FlagSpec[]> = {
  claude: [{ name: "--dangerously-skip-permissions" }, { name: "--permission-mode", takesValue: true }],
  codex: [
    { name: "--dangerously-bypass-approvals-and-sandbox" },
    { name: "--approve-for-me" },
    { name: "--ask-for-approval", aliases: ["-a"], takesValue: true },
    { name: "--sandbox", aliases: ["-s"], takesValue: true },
    // Codex 0.157+ shares one background process across terminals, which runs
    // hooks with the first terminal's environment; --no-daemon keeps each
    // TUI's hooks addressed to its own pane.
    { name: "--no-daemon", isPermission: false },
  ],
};

export const SKIP_PERMISSION_FLAGS: Record<AgentKind, string[]> = {
  claude: ["--dangerously-skip-permissions"],
  codex: ["--dangerously-bypass-approvals-and-sandbox"],
};

const ID_RE = /^[A-Za-z0-9_-]{1,128}$/;

export function isValidSessionId(s: string | undefined | null): s is string {
  return !!s && ID_RE.test(s);
}

function isValidFlagValue(v: string): boolean {
  return !v.startsWith("-") && v.length <= 64 && ID_RE.test(v);
}

/** Whitelisted flags out of an agent's argv (without argv[0]), canonical form. */
export function permissionFlags(kind: AgentKind, args: string[]): string[] {
  const specs = SPECS[kind];
  const out: string[] = [];
  const seen = new Set<string>();
  let i = 0;
  while (i < args.length) {
    const arg = args[i];
    i++;
    if (arg === "--") break;
    if (!arg.startsWith("-")) continue;
    let flag = arg;
    let inline: string | undefined;
    if (arg.startsWith("--") && arg.includes("=")) {
      const eq = arg.indexOf("=");
      flag = arg.slice(0, eq);
      inline = arg.slice(eq + 1);
    }
    const spec = specs.find((s) => s.name === flag || s.aliases?.includes(flag));
    if (!spec || seen.has(spec.name)) continue;
    if (spec.takesValue) {
      let value = inline;
      if (value === undefined && i < args.length && !args[i].startsWith("-")) {
        value = args[i];
        i++;
      }
      if (value === undefined || !isValidFlagValue(value)) continue;
      out.push(spec.name, value);
    } else {
      if (inline !== undefined) continue;
      out.push(spec.name);
    }
    seen.add(spec.name);
  }
  return out;
}

function nonPermissionFlags(kind: AgentKind, args: string[]): string[] {
  const canonical = permissionFlags(kind, args);
  const out: string[] = [];
  let i = 0;
  while (i < canonical.length) {
    const spec = SPECS[kind].find((s) => s.name === canonical[i]);
    if (!spec) {
      i++;
      continue;
    }
    const end = Math.min(i + (spec.takesValue ? 2 : 1), canonical.length);
    if (spec.isPermission === false) out.push(...canonical.slice(i, end));
    i = end;
  }
  return out;
}

/** "Always skip permission prompts on restore": forced flags + the non-permission ones captured. */
export function restoreFlags(kind: AgentKind, captured: string[], alwaysSkip: boolean): string[] {
  if (alwaysSkip) return [...SKIP_PERMISSION_FLAGS[kind], ...nonPermissionFlags(kind, captured)];
  return captured;
}

/** The command typed into the shell to bring the agent back (no trailing newline). */
export function restoreCommand(kind: AgentKind, sessionId: string | undefined, flags: string[]): string {
  const id = isValidSessionId(sessionId) ? sessionId : undefined;
  const f = permissionFlags(kind, flags);
  const pre = f.length ? f.join(" ") + " " : "";
  if (kind === "claude") return id ? `claude ${pre}--resume ${id}` : `claude ${pre}--continue`;
  return `codex resume ${pre}${id ?? "--last"}`;
}
