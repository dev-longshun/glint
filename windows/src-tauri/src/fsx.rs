//! Small file helpers for the UI.
//!
//! The backlog and folder shelf logic lives in TypeScript (ported from the
//! Mac build); these commands only move bytes, and only inside `~/.glint`.
//! App state (workspaces, settings) goes to `%APPDATA%\Glint`.

use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::paths;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileStamp {
    pub name: String,
    pub mtime_ms: u128,
    pub size: u64,
}

fn guard(p: &str) -> Result<PathBuf, String> {
    let path = PathBuf::from(p);
    if paths::inside_glint_dir(&path) {
        Ok(path)
    } else {
        Err(format!("refused: {p} is outside ~/.glint"))
    }
}

/// `*.md` files directly in `dir`, sorted by name (missing dir → empty).
pub fn list_md(dir: &str) -> Result<Vec<FileStamp>, String> {
    let dir = guard(dir)?;
    let Ok(entries) = std::fs::read_dir(&dir) else { return Ok(vec![]) };
    let mut out: Vec<FileStamp> = entries
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') || !name.to_lowercase().ends_with(".md") {
                return None;
            }
            let meta = e.metadata().ok()?;
            if !meta.is_file() {
                return None;
            }
            let mtime_ms = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis())
                .unwrap_or(0);
            Some(FileStamp { name, mtime_ms, size: meta.len() })
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

pub fn read_text(path: &str) -> Result<Option<String>, String> {
    let path = guard(path)?;
    match std::fs::read(&path) {
        Ok(bytes) => {
            let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes).to_vec();
            String::from_utf8(bytes).map(Some).map_err(|_| "not UTF-8".into())
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

/// Atomic write. With `create_new`, fails with "exists" instead of
/// overwriting (the backlog numbering relies on that).
pub fn write_text(path: &str, content: &str, create_new: bool) -> Result<(), String> {
    let path = guard(path)?;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    if create_new {
        use std::io::Write;
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
            .map_err(|e| if e.kind() == std::io::ErrorKind::AlreadyExists { "exists".to_string() } else { e.to_string() })?;
        return f.write_all(content.as_bytes()).map_err(|e| e.to_string());
    }
    atomic_write(&path, content.as_bytes())
}

fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let tmp = path.with_extension(format!(
        "{}.tmp",
        path.extension().and_then(|e| e.to_str()).unwrap_or("x")
    ));
    std::fs::write(&tmp, bytes).map_err(|e| e.to_string())?;
    std::fs::rename(&tmp, path).map_err(|e| e.to_string())
}

/// Move `from` into `to_dir`, never overwriting: `name-2.md`, `name-3.md`…
pub fn move_into(from: &str, to_dir: &str) -> Result<String, String> {
    let from = guard(from)?;
    let to_dir = guard(to_dir)?;
    std::fs::create_dir_all(&to_dir).map_err(|e| e.to_string())?;
    let name = from.file_name().ok_or("no file name")?.to_string_lossy().into_owned();
    let stem = from.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let ext = from.extension().map(|s| s.to_string_lossy().into_owned());
    let mut target = to_dir.join(&name);
    let mut n = 2;
    while target.exists() {
        let file = match &ext {
            Some(ext) => format!("{stem}-{n}.{ext}"),
            None => format!("{stem}-{n}"),
        };
        target = to_dir.join(file);
        n += 1;
    }
    std::fs::rename(&from, &target).map_err(|e| e.to_string())?;
    Ok(target.to_string_lossy().into_owned())
}

/// Any path: does it exist as a directory? (Folder shelf "missing" marks,
/// backlog project checks.)
pub fn dirs_exist(paths: Vec<String>) -> Vec<bool> {
    paths.iter().map(|p| Path::new(p).is_dir()).collect()
}

pub fn load_state(name: &str) -> Result<Option<String>, String> {
    if !is_state_name(name) {
        return Err("bad state name".into());
    }
    match std::fs::read_to_string(paths::app_data_dir().join(name)) {
        Ok(s) => Ok(Some(s)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

pub fn save_state(name: &str, content: &str) -> Result<(), String> {
    if !is_state_name(name) {
        return Err("bad state name".into());
    }
    let dir = paths::app_data_dir();
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    atomic_write(&dir.join(name), content.as_bytes())
}

fn is_state_name(name: &str) -> bool {
    !name.is_empty() && name.ends_with(".json") && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.')
        && !name.contains("..")
}

/// Show a file or folder in Explorer.
pub fn reveal(path: &str) -> Result<(), String> {
    let p = Path::new(path);
    #[cfg(windows)]
    {
        let mut cmd = std::process::Command::new("explorer.exe");
        if p.is_file() {
            cmd.arg(format!("/select,{}", p.display()));
        } else {
            cmd.arg(p);
        }
        cmd.spawn().map(|_| ()).map_err(|e| e.to_string())
    }
    #[cfg(not(windows))]
    {
        std::process::Command::new("open")
            .arg("-R")
            .arg(p)
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
}

/// Open a URL or file with its default handler (link clicks in terminals).
pub fn open_external(target: &str) -> Result<(), String> {
    let ok = target.starts_with("http://") || target.starts_with("https://") || Path::new(target).exists();
    if !ok {
        return Err("refused".into());
    }
    #[cfg(windows)]
    {
        std::process::Command::new("explorer.exe")
            .arg(target)
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
    #[cfg(not(windows))]
    {
        std::process::Command::new("open").arg(target).spawn().map(|_| ()).map_err(|e| e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn state_names_are_plain_json_files() {
        assert!(is_state_name("workspaces.json"));
        assert!(!is_state_name("../x.json"));
        assert!(!is_state_name("a/b.json"));
        assert!(!is_state_name("x.txt"));
    }
}
