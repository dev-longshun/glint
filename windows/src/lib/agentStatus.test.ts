import { describe, expect, it } from "vitest";
import { acknowledge, applyHook, type AgentState } from "./agentStatus";

const run = (hooks: string[], visible = false, start?: AgentState) => {
  let s = start;
  let t = 1000;
  for (const h of hooks) {
    t += 5000;
    s = applyHook(s, h, "claude", t, visible) ?? s;
  }
  return s!;
};

describe("applyHook", () => {
  it("runs a normal turn to an unread finish", () => {
    expect(run(["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]).status).toBe("justCompleted");
  });

  it("a finish the user watched goes straight to idle", () => {
    expect(run(["UserPromptSubmit", "Stop"], true).status).toBe("idle");
  });

  it("question tools wait for a reply even when visible", () => {
    expect(run(["UserPromptSubmit", "NeedsReply"], true).status).toBe("needsReply");
  });

  it("a late PostToolUse does not hide a fresh permission prompt", () => {
    const asking = applyHook(undefined, "PermissionRequest", "claude", 10_000, false)!;
    expect(applyHook(asking, "PostToolUse", "claude", 10_500, false)).toBeNull();
    expect(applyHook(asking, "PostToolUse", "claude", 13_000, false)!.status).toBe("thinking");
  });

  it("ignores Notification", () => {
    expect(applyHook(undefined, "Notification", "claude", 1, false)).toBeNull();
  });

  it("keeps the turn clock across tool steps", () => {
    const a = applyHook(undefined, "UserPromptSubmit", "claude", 100, false)!;
    const b = applyHook(a, "PreToolUse", "claude", 200, false)!;
    expect(b.turnStartedAt).toBe(100);
  });
});

describe("acknowledge", () => {
  it("clears unread badges but not permission prompts", () => {
    const done = run(["UserPromptSubmit", "Stop"]);
    expect(acknowledge(done)!.status).toBe("idle");
    const asking = run(["PermissionRequest"]);
    expect(acknowledge(asking)).toBeNull();
  });
});
