//! `Glint.exe --glint-hook <Event> [claude|codex]` — the hook reporter.
//!
//! Claude Code and Codex run this for every hook event with the event JSON on
//! stdin. It never fails the agent: every path exits 0. It applies the same
//! remaps as the Mac reporter script (`AgentHookInstaller.scriptBody`):
//! - Claude's internal forks (agent_id without agent_type) report tool
//!   events after Stop that nothing ever follows — dropped.
//! - Question tools (AskUserQuestion / ExitPlanMode / request_user_input)
//!   block on the user — PreToolUse becomes NeedsReply.

use std::io::{Read, Write};

use serde_json::{json, Value};

pub const FLAG: &str = "--glint-hook";
/// Marker that identifies Glint's entries in the agents' hook configs.
pub const MARKER: &str = "--glint-hook";

pub fn run(args: &[String]) -> i32 {
    let hook = args.first().cloned().unwrap_or_else(|| "Unknown".into());
    let agent = args.get(1).cloned().unwrap_or_else(|| "claude".into());

    let mut input = Vec::new();
    let _ = std::io::stdin().take(8 * 1024 * 1024).read_to_end(&mut input);

    let pane = std::env::var("GLINT_PANE_ID").unwrap_or_default();
    if pane.is_empty() {
        return 0; // not running inside a Glint terminal
    }
    let pipe = std::env::var("GLINT_AGENT_PIPE").unwrap_or_else(|_| crate::agent::default_pipe_name());

    let payload: Value = serde_json::from_slice(&input).unwrap_or(Value::Null);
    let Some(line) = report_line(&pane, &hook, &agent, &payload) else {
        return 0;
    };
    let _ = send(&pipe, line.as_bytes());
    0
}

/// The JSON line sent to Glint, or None when the event is dropped.
pub fn report_line(pane: &str, hook: &str, agent: &str, payload: &Value) -> Option<String> {
    let s = |k: &str| payload.get(k).and_then(Value::as_str).unwrap_or("");
    let mut hook = hook.to_string();

    if agent == "claude" && (hook == "PreToolUse" || hook == "PostToolUse") && !s("agent_id").is_empty() && s("agent_type").is_empty() {
        return None;
    }
    if hook == "PreToolUse" && matches!(s("tool_name"), "AskUserQuestion" | "ExitPlanMode" | "request_user_input") {
        hook = "NeedsReply".into();
    }

    let mut obj = json!({ "pane": pane, "hook": hook, "agent": agent });
    if !s("session_id").is_empty() {
        obj["session"] = Value::String(s("session_id").into());
    }
    if !s("cwd").is_empty() {
        obj["cwd"] = Value::String(s("cwd").into());
    }
    let mut line = obj.to_string();
    line.push('\n');
    Some(line)
}

#[cfg(windows)]
fn send(pipe: &str, bytes: &[u8]) -> std::io::Result<()> {
    // All pipe instances can be busy for a moment when many hooks fire at
    // once (ERROR_PIPE_BUSY = 231); retry briefly instead of dropping.
    let mut last = None;
    for _ in 0..20 {
        match std::fs::OpenOptions::new().write(true).open(pipe) {
            Ok(mut f) => return f.write_all(bytes),
            Err(e) if e.raw_os_error() == Some(231) => {
                last = Some(e);
                std::thread::sleep(std::time::Duration::from_millis(25));
            }
            Err(e) => return Err(e),
        }
    }
    Err(last.unwrap_or_else(|| std::io::Error::other("pipe busy")))
}

#[cfg(not(windows))]
fn send(pipe: &str, bytes: &[u8]) -> std::io::Result<()> {
    let mut s = std::os::unix::net::UnixStream::connect(pipe)?;
    s.write_all(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(line: &str) -> Value {
        serde_json::from_str(line.trim_end()).unwrap()
    }

    #[test]
    fn plain_event_forwards_session_and_cwd() {
        let line = report_line("p1", "Stop", "claude", &json!({"session_id": "s", "cwd": "C:/x"})).unwrap();
        assert_eq!(parse(&line), json!({"pane": "p1", "hook": "Stop", "agent": "claude", "session": "s", "cwd": "C:/x"}));
    }

    #[test]
    fn question_tools_become_needs_reply() {
        for (agent, tool) in [("claude", "AskUserQuestion"), ("claude", "ExitPlanMode"), ("codex", "request_user_input")] {
            let line = report_line("p", "PreToolUse", agent, &json!({"tool_name": tool})).unwrap();
            assert_eq!(parse(&line)["hook"], "NeedsReply");
        }
        let line = report_line("p", "PreToolUse", "claude", &json!({"tool_name": "Bash"})).unwrap();
        assert_eq!(parse(&line)["hook"], "PreToolUse");
    }

    #[test]
    fn claude_internal_fork_tool_events_are_dropped() {
        assert!(report_line("p", "PreToolUse", "claude", &json!({"agent_id": "a"})).is_none());
        assert!(report_line("p", "PreToolUse", "claude", &json!({"agent_id": "a", "agent_type": "Explore"})).is_some());
        assert!(report_line("p", "Stop", "claude", &json!({"agent_id": "a"})).is_some());
    }
}
