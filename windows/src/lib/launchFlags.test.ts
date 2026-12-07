import { describe, expect, it } from "vitest";
import { permissionFlags, restoreCommand, restoreFlags } from "./launchFlags";

describe("permissionFlags", () => {
  it("keeps only whitelisted flags, canonical and in order", () => {
    expect(permissionFlags("claude", ["--model", "opus", "--dangerously-skip-permissions", "hi"])).toEqual([
      "--dangerously-skip-permissions",
    ]);
    expect(permissionFlags("codex", ["-a", "never", "--sandbox=danger-full-access", "--no-daemon"])).toEqual([
      "--ask-for-approval",
      "never",
      "--sandbox",
      "danger-full-access",
      "--no-daemon",
    ]);
  });

  it("drops flags with bad values and stops at --", () => {
    expect(permissionFlags("claude", ["--permission-mode", "a b"])).toEqual([]);
    expect(permissionFlags("claude", ["--", "--dangerously-skip-permissions"])).toEqual([]);
  });

  it("is idempotent", () => {
    const once = permissionFlags("codex", ["-s", "workspace-write", "-a", "never"]);
    expect(permissionFlags("codex", once)).toEqual(once);
  });
});

describe("restore", () => {
  it("resumes the exact session with its flags", () => {
    expect(restoreCommand("claude", "abc-123", ["--dangerously-skip-permissions"])).toBe(
      "claude --dangerously-skip-permissions --resume abc-123",
    );
    expect(restoreCommand("codex", undefined, ["--no-daemon"])).toBe("codex resume --no-daemon --last");
  });

  it("never types an invalid session id", () => {
    expect(restoreCommand("claude", "x; rm -rf /", [])).toBe("claude --continue");
  });

  it("always-skip swaps permission flags but keeps --no-daemon", () => {
    expect(restoreFlags("codex", ["--sandbox", "read-only", "--no-daemon"], true)).toEqual([
      "--dangerously-bypass-approvals-and-sandbox",
      "--no-daemon",
    ]);
    expect(restoreFlags("claude", ["--permission-mode", "plan"], false)).toEqual(["--permission-mode", "plan"]);
  });
});
