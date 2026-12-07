// Hook event → pane status. Port of the Mac `applyAgentStatusEvent`
// (Glint/Workspace/WorkspaceStore.swift).

export type AgentKind = "claude" | "codex";

export type AgentStatus =
  | "idle" // session live, no active turn
  | "thinking" // working
  | "tool" // a tool is running
  | "needsPermission" // waiting for the user to approve something
  | "compacting"
  | "justCompleted" // turn finished while the user wasn't looking — cleared on view
  | "failed" // turn died on an API/transport error — cleared on view
  | "needsReply"; // blocked on a question to the user — cleared on view

export interface AgentState {
  kind: AgentKind;
  status: AgentStatus;
  updatedAt: number;
  turnStartedAt: number;
}

export function isBusy(s: AgentStatus): boolean {
  return s === "thinking" || s === "tool" || s === "compacting";
}

/**
 * Next state for a hook event, or null when the event changes nothing.
 * `visible`: the user is looking at this pane right now (window focused,
 * its workspace and tab selected) — a finish they watched isn't "unread".
 */
export function applyHook(
  prev: AgentState | undefined,
  hook: string,
  kind: AgentKind,
  now: number,
  visible: boolean,
): AgentState | null {
  const state: AgentState = prev
    ? { ...prev, kind }
    : { kind, status: "idle", updatedAt: now, turnStartedAt: now };
  const old = state.status;
  switch (hook) {
    case "SessionStart":
      state.status = "idle";
      break;
    case "UserPromptSubmit":
      state.status = "thinking";
      break;
    case "PreToolUse":
      state.status = "tool";
      break;
    case "PostToolUse":
      // A late PostToolUse from the previous tool must not hide a fresh
      // approval prompt; the approved tool's PreToolUse clears it.
      if (old === "needsPermission" && now - state.updatedAt < 2000) return null;
      state.status = "thinking";
      break;
    case "PermissionRequest":
      state.status = "needsPermission";
      break;
    case "PreCompact":
      state.status = "compacting";
      break;
    case "Stop":
      state.status = visible ? "idle" : "justCompleted";
      break;
    case "StopFailure":
      state.status = "failed";
      break;
    case "NeedsReply":
      state.status = "needsReply";
      break;
    default:
      // Notification is noisy (idle reminders) — ignored like on Mac.
      return null;
  }
  const nowBusy = isBusy(state.status);
  if ((nowBusy && !isBusy(old)) || (nowBusy && old === "needsPermission")) {
    state.turnStartedAt = now;
  }
  state.updatedAt = now;
  return state;
}

/** Viewing a pane clears its unread-style badges. */
export function acknowledge(state: AgentState): AgentState | null {
  if (state.status === "justCompleted" || state.status === "failed" || state.status === "needsReply") {
    return { ...state, status: "idle" };
  }
  return null;
}

/** Most urgent first; used for the sidebar dot of a whole workspace. */
export function urgency(s: AgentStatus): number {
  switch (s) {
    case "needsPermission":
      return 0;
    case "needsReply":
      return 1;
    case "failed":
      return 2;
    case "justCompleted":
      return 3;
    case "thinking":
    case "tool":
    case "compacting":
      return 4;
    case "idle":
      return 9;
  }
}

export const statusLabel: Record<AgentStatus, string> = {
  idle: "空闲",
  thinking: "运行中",
  tool: "运行中",
  compacting: "整理上下文",
  needsPermission: "等你确认",
  needsReply: "等你回答",
  justCompleted: "已完成",
  failed: "出错了",
};

/** CSS class suffix for the status dot. */
export function statusTone(s: AgentStatus): "busy" | "ask" | "done" | "error" | "idle" {
  if (isBusy(s)) return "busy";
  if (s === "needsPermission" || s === "needsReply") return "ask";
  if (s === "justCompleted") return "done";
  if (s === "failed") return "error";
  return "idle";
}
