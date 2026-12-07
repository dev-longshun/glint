//! Merge Glint's hook entries into `~/.claude/settings.json` and
//! `~/.codex/hooks.json` — same rules as the Mac `AgentHookInstaller`:
//! - only entries whose command contains the marker are ours; everything
//!   else is left exactly as it was
//! - idempotent: running it again changes nothing
//! - a file that isn't a JSON object is backed up and left alone
//! - the first time we write, the original is kept as `*.glint-prev`

use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{json, Map, Value};

use crate::hook_report::MARKER;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Agent {
    Claude,
    Codex,
}

impl Agent {
    pub fn parse(s: &str) -> Option<Agent> {
        match s {
            "claude" => Some(Agent::Claude),
            "codex" => Some(Agent::Codex),
            _ => None,
        }
    }

    fn name(self) -> &'static str {
        match self {
            Agent::Claude => "claude",
            Agent::Codex => "codex",
        }
    }

    fn events(self) -> &'static [&'static str] {
        match self {
            Agent::Claude => &[
                "SessionStart",
                "UserPromptSubmit",
                "PreToolUse",
                "PostToolUse",
                "Notification",
                "PermissionRequest",
                "PreCompact",
                "Stop",
                "StopFailure",
            ],
            // Codex has no Notification event.
            Agent::Codex => &[
                "SessionStart",
                "UserPromptSubmit",
                "PreToolUse",
                "PostToolUse",
                "PermissionRequest",
                "PreCompact",
                "Stop",
                "StopFailure",
            ],
        }
    }

    fn home(self) -> PathBuf {
        match self {
            Agent::Claude => crate::paths::home().join(".claude"),
            Agent::Codex => std::env::var_os("CODEX_HOME")
                .map(PathBuf::from)
                .unwrap_or_else(|| crate::paths::home().join(".codex")),
        }
    }

    fn config_file(self) -> PathBuf {
        match self {
            Agent::Claude => self.home().join("settings.json"),
            Agent::Codex => self.home().join("hooks.json"),
        }
    }

    /// The agent looks installed: its home directory exists.
    fn present(self) -> bool {
        self.home().is_dir()
    }
}

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HookStatus {
    pub agent: &'static str,
    /// "absent" | "notInstalled" | "installed" | "stale" | "invalid"
    pub state: &'static str,
    pub config_path: String,
}

/// The command prefix: this executable, in a form every shell runs.
pub fn reporter_command() -> String {
    let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("Glint.exe"));
    command_path(&exe)
}

fn command_path(exe: &Path) -> String {
    #[cfg(windows)]
    let exe = short_path_if_spaced(exe);
    let p = crate::paths::forward_slashes(&exe);
    if p.contains(' ') {
        format!("\"{p}\"")
    } else {
        p
    }
}

/// `C:\Users\Li Lei\...` → `C:\Users\LILEI~1\...`: no spaces means no
/// quoting, which PowerShell would otherwise read as a string, not a command.
#[cfg(windows)]
fn short_path_if_spaced(p: &Path) -> PathBuf {
    use std::os::windows::ffi::{OsStrExt, OsStringExt};
    use windows_sys::Win32::Storage::FileSystem::GetShortPathNameW;
    if !p.to_string_lossy().contains(' ') {
        return p.to_path_buf();
    }
    let wide: Vec<u16> = p.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
    let mut buf = vec![0u16; 1024];
    let n = unsafe { GetShortPathNameW(wide.as_ptr(), buf.as_mut_ptr(), buf.len() as u32) } as usize;
    if n == 0 || n >= buf.len() {
        return p.to_path_buf();
    }
    PathBuf::from(std::ffi::OsString::from_wide(&buf[..n]))
}

fn is_ours(entry: &Value) -> bool {
    entry
        .get("hooks")
        .and_then(Value::as_array)
        .map(|inner| {
            inner.iter().any(|h| {
                h.get("command")
                    .and_then(Value::as_str)
                    .map(|c| c.contains(MARKER))
                    .unwrap_or(false)
            })
        })
        .unwrap_or(false)
}

/// Pure merge: returns the new root, or None when nothing changes.
pub fn merged(root: &Map<String, Value>, agent: Agent, command: &str) -> Option<Map<String, Value>> {
    let mut root = root.clone();
    let mut hooks = root.get("hooks").and_then(Value::as_object).cloned().unwrap_or_default();
    let mut changed = false;
    for event in agent.events() {
        let bucket = hooks.get(*event).and_then(Value::as_array).cloned().unwrap_or_default();
        let mut next: Vec<Value> = bucket.iter().filter(|e| !is_ours(e)).cloned().collect();
        next.push(json!({
            "matcher": "*",
            "hooks": [{ "type": "command", "command": format!("{command} {MARKER} {event} {}", agent.name()) }]
        }));
        if Value::Array(next.clone()) != hooks.get(*event).cloned().unwrap_or(Value::Null) {
            hooks.insert((*event).to_string(), Value::Array(next));
            changed = true;
        }
    }
    if !changed {
        return None;
    }
    root.insert("hooks".into(), Value::Object(hooks));
    Some(root)
}

/// Pure removal: returns the new root, or None when nothing of ours is there.
pub fn without_ours(root: &Map<String, Value>) -> Option<Map<String, Value>> {
    let mut root = root.clone();
    let mut hooks = root.get("hooks").and_then(Value::as_object).cloned()?;
    let mut touched = false;
    for (event, bucket) in hooks.clone() {
        let Some(arr) = bucket.as_array() else { continue };
        let kept: Vec<Value> = arr.iter().filter(|e| !is_ours(e)).cloned().collect();
        if kept.len() != arr.len() {
            touched = true;
            if kept.is_empty() {
                hooks.remove(&event);
            } else {
                hooks.insert(event, Value::Array(kept));
            }
        }
    }
    if !touched {
        return None;
    }
    if hooks.is_empty() {
        root.remove("hooks");
    } else {
        root.insert("hooks".into(), Value::Object(hooks));
    }
    Some(root)
}

enum Loaded {
    Missing,
    Ok(Map<String, Value>),
    Invalid,
}

fn load(path: &Path) -> Loaded {
    match std::fs::read(path) {
        Err(_) => Loaded::Missing,
        Ok(bytes) if bytes.iter().all(u8::is_ascii_whitespace) => Loaded::Ok(Map::new()),
        Ok(bytes) => {
            // Tolerate a UTF-8 BOM, which Notepad likes to add.
            let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes);
            match serde_json::from_slice::<Value>(bytes) {
                Ok(Value::Object(m)) => Loaded::Ok(m),
                _ => Loaded::Invalid,
            }
        }
    }
}

fn write_json(path: &Path, root: &Map<String, Value>) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    let prev = path.with_extension(format!(
        "{}.glint-prev",
        path.extension().and_then(|e| e.to_str()).unwrap_or("json")
    ));
    if path.exists() && !prev.exists() {
        let _ = std::fs::copy(path, &prev);
    }
    let mut text = serde_json::to_string_pretty(&Value::Object(root.clone())).map_err(|e| e.to_string())?;
    text.push('\n');
    let tmp = path.with_extension("glint-tmp");
    std::fs::write(&tmp, text).map_err(|e| e.to_string())?;
    std::fs::rename(&tmp, path).map_err(|e| e.to_string())
}

pub fn status(agent: Agent) -> HookStatus {
    let path = agent.config_file();
    let state = match load(&path) {
        _ if !agent.present() => "absent",
        Loaded::Missing => "notInstalled",
        Loaded::Invalid => "invalid",
        Loaded::Ok(root) => {
            let has_ours = root
                .get("hooks")
                .and_then(Value::as_object)
                .map(|h| h.values().filter_map(Value::as_array).flatten().any(is_ours))
                .unwrap_or(false);
            if !has_ours {
                "notInstalled"
            } else if merged(&root, agent, &reporter_command()).is_some() {
                "stale" // ours, but an older path or event list
            } else {
                "installed"
            }
        }
    };
    HookStatus {
        agent: agent.name(),
        state,
        config_path: path.to_string_lossy().into_owned(),
    }
}

pub fn install(agent: Agent) -> Result<HookStatus, String> {
    let path = agent.config_file();
    let root = match load(&path) {
        Loaded::Missing => Map::new(),
        Loaded::Ok(m) => m,
        Loaded::Invalid => {
            let backup = path.with_extension("json.glint-backup");
            let _ = std::fs::copy(&path, backup);
            return Err(format!("{} 不是有效的 JSON，已备份，未修改", path.display()));
        }
    };
    if let Some(next) = merged(&root, agent, &reporter_command()) {
        write_json(&path, &next)?;
    }
    Ok(status(agent))
}

pub fn uninstall(agent: Agent) -> Result<HookStatus, String> {
    let path = agent.config_file();
    if let Loaded::Ok(root) = load(&path) {
        if let Some(next) = without_ours(&root) {
            write_json(&path, &next)?;
        }
    }
    Ok(status(agent))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn obj(v: Value) -> Map<String, Value> {
        v.as_object().unwrap().clone()
    }

    #[test]
    fn merge_keeps_foreign_hooks_and_is_idempotent() {
        let root = obj(json!({
            "model": "opus",
            "hooks": { "Stop": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "say done" } ] } ] }
        }));
        let once = merged(&root, Agent::Claude, "C:/G/Glint.exe").unwrap();
        assert_eq!(once["model"], "opus");
        let stop = once["hooks"]["Stop"].as_array().unwrap();
        assert_eq!(stop.len(), 2);
        assert_eq!(stop[0]["hooks"][0]["command"], "say done");
        assert_eq!(stop[1]["hooks"][0]["command"], "C:/G/Glint.exe --glint-hook Stop claude");
        assert!(merged(&once, Agent::Claude, "C:/G/Glint.exe").is_none());
    }

    #[test]
    fn moved_exe_replaces_our_old_entry() {
        let once = merged(&Map::new(), Agent::Codex, "C:/old/Glint.exe").unwrap();
        let twice = merged(&once, Agent::Codex, "C:/new/Glint.exe").unwrap();
        let stop = twice["hooks"]["Stop"].as_array().unwrap();
        assert_eq!(stop.len(), 1);
        assert_eq!(stop[0]["hooks"][0]["command"], "C:/new/Glint.exe --glint-hook Stop codex");
        assert!(twice["hooks"].get("Notification").is_none());
    }

    #[test]
    fn uninstall_removes_only_ours() {
        let root = obj(json!({
            "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ] }
        }));
        let installed = merged(&root, Agent::Claude, "G.exe").unwrap();
        let removed = without_ours(&installed).unwrap();
        assert_eq!(Value::Object(removed), Value::Object(root.clone()));
        assert!(without_ours(&root).is_none());
    }
}
