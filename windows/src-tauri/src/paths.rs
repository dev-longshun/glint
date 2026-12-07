//! Where Glint keeps things on disk.
//!
//! `~/.glint` is shared with the Mac build's file formats (backlog, folders),
//! so the same layout is used here: `%USERPROFILE%\.glint`.

use std::path::PathBuf;

pub fn home() -> PathBuf {
    dirs::home_dir().unwrap_or_else(|| PathBuf::from("."))
}

/// `%USERPROFILE%\.glint` — backlog, folders.json, shared with the Assistant.
pub fn glint_dir() -> PathBuf {
    home().join(".glint")
}

/// `%APPDATA%\Glint` — app-private state (workspaces, settings).
pub fn app_data_dir() -> PathBuf {
    let base = dirs::config_dir().unwrap_or_else(|| home().join(".config"));
    base.join(if cfg!(debug_assertions) { "Glint-dev" } else { "Glint" })
}

/// `%LOCALAPPDATA%\Glint\paste` — pasted screenshots.
pub fn paste_dir() -> PathBuf {
    let base = dirs::cache_dir().unwrap_or_else(std::env::temp_dir);
    base.join("Glint").join("paste")
}

/// Path with forward slashes. Works unquoted in cmd, PowerShell and Git Bash
/// alike, which matters for hook commands whose shell we don't control.
pub fn forward_slashes(p: &std::path::Path) -> String {
    p.to_string_lossy().replace('\\', "/")
}

/// Only paths inside `~/.glint` may be touched through the generic file
/// commands the UI uses for the backlog and folder shelf.
pub fn inside_glint_dir(p: &std::path::Path) -> bool {
    let root = glint_dir();
    let mut normalized = PathBuf::new();
    for comp in p.components() {
        match comp {
            std::path::Component::ParentDir => return false,
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized.starts_with(&root)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_parent_escape() {
        let p = glint_dir().join("backlog").join("..").join("..").join("x");
        assert!(!inside_glint_dir(&p));
        assert!(inside_glint_dir(&glint_dir().join("backlog").join("001-a.md")));
        assert!(!inside_glint_dir(&home().join("other.txt")));
    }

    #[test]
    fn forward_slash_paths() {
        assert_eq!(forward_slashes(std::path::Path::new(r"C:\Users\a b\x.exe")), "C:/Users/a b/x.exe");
    }
}
