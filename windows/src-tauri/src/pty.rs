//! Terminal sessions on ConPTY (portable-pty).
//!
//! Output path is the hot path when many terminals run at once: a reader
//! thread per session appends into a shared buffer and a flusher thread
//! ships it to the webview at most every `FLUSH_EVERY` as one binary
//! message (no JSON, no per-read IPC). Agents that redraw a full screen in
//! dozens of small writes become one message per frame.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::sync::Arc;
use std::time::Duration;

use parking_lot::{Condvar, Mutex};
use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};
use serde::{Deserialize, Serialize};
use tauri::ipc::{Channel, InvokeResponseBody};
use tauri::{AppHandle, Emitter};

const FLUSH_EVERY: Duration = Duration::from_millis(8);
const READ_CHUNK: usize = 64 * 1024;

struct Session {
    /// The shell's process id, root of the tree `procs::scan` walks.
    pid: Option<u32>,
    master: Box<dyn MasterPty + Send>,
    writer: Box<dyn Write + Send>,
    killer: Box<dyn ChildKiller + Send + Sync>,
}

type Sessions = Arc<Mutex<HashMap<String, Arc<Mutex<Session>>>>>;

#[derive(Default)]
pub struct PtyManager {
    sessions: Sessions,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpawnRequest {
    pub id: String,
    pub cwd: Option<String>,
    pub cols: u16,
    pub rows: u16,
    /// "auto" | "pwsh" | "powershell" | "cmd" | "gitbash" | an explicit path.
    pub shell: Option<String>,
    /// Extra environment for the shell.
    pub env: Option<HashMap<String, String>>,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ExitEvent {
    id: String,
    code: Option<u32>,
}

/// Shared between the reader and flusher threads of one session.
struct Pending {
    buf: Mutex<(Vec<u8>, bool)>, // (bytes, eof)
    ready: Condvar,
}

impl PtyManager {
    pub fn spawn(
        &self,
        app: AppHandle,
        req: SpawnRequest,
        pipe_name: &str,
        output: Channel<InvokeResponseBody>,
    ) -> Result<(), String> {
        if self.sessions.lock().contains_key(&req.id) {
            return Err(format!("terminal {} already exists", req.id));
        }
        let pty = native_pty_system();
        let pair = pty
            .openpty(PtySize {
                rows: req.rows.max(2),
                cols: req.cols.max(2),
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| format!("openpty: {e}"))?;

        let mut cmd = shell_command(req.shell.as_deref().unwrap_or("auto"));
        if let Some(cwd) = req.cwd.as_deref().filter(|c| std::path::Path::new(c).is_dir()) {
            cmd.cwd(cwd);
        } else {
            cmd.cwd(crate::paths::home());
        }
        cmd.env("GLINT_PANE_ID", &req.id);
        cmd.env("GLINT_AGENT_PIPE", pipe_name);
        cmd.env("TERM_PROGRAM", "Glint");
        cmd.env("COLORTERM", "truecolor");
        if !cfg!(windows) {
            cmd.env("TERM", "xterm-256color");
        }
        if let Some(env) = &req.env {
            for (k, v) in env {
                cmd.env(k, v);
            }
        }

        let mut child = pair
            .slave
            .spawn_command(cmd)
            .map_err(|e| format!("spawn shell: {e}"))?;
        // The slave handle must be dropped or reads never see EOF on exit.
        drop(pair.slave);

        let mut reader = pair
            .master
            .try_clone_reader()
            .map_err(|e| format!("reader: {e}"))?;
        let writer = pair.master.take_writer().map_err(|e| format!("writer: {e}"))?;

        let session = Arc::new(Mutex::new(Session {
            pid: child.process_id(),
            master: pair.master,
            writer,
            killer: child.clone_killer(),
        }));
        self.sessions.lock().insert(req.id.clone(), session.clone());

        let pending = Arc::new(Pending {
            buf: Mutex::new((Vec::with_capacity(READ_CHUNK), false)),
            ready: Condvar::new(),
        });

        // Reader: block on the pty, append, wake the flusher.
        {
            let pending = pending.clone();
            std::thread::Builder::new()
                .name(format!("pty-read-{}", req.id))
                .spawn(move || {
                    let mut chunk = vec![0u8; READ_CHUNK];
                    loop {
                        match reader.read(&mut chunk) {
                            Ok(0) | Err(_) => break,
                            Ok(n) => {
                                let mut guard = pending.buf.lock();
                                guard.0.extend_from_slice(&chunk[..n]);
                                pending.ready.notify_one();
                            }
                        }
                    }
                    let mut guard = pending.buf.lock();
                    guard.1 = true;
                    pending.ready.notify_one();
                })
                .map_err(|e| e.to_string())?;
        }

        // Flusher: wait for data, let a frame's worth accumulate, ship it.
        let flusher = {
            std::thread::Builder::new()
                .name(format!("pty-flush-{}", req.id))
                .spawn(move || {
                    loop {
                        {
                            let mut guard = pending.buf.lock();
                            while guard.0.is_empty() && !guard.1 {
                                pending.ready.wait(&mut guard);
                            }
                            if guard.0.is_empty() && guard.1 {
                                break;
                            }
                        }
                        std::thread::sleep(FLUSH_EVERY);
                        let (bytes, eof) = {
                            let mut guard = pending.buf.lock();
                            (std::mem::take(&mut guard.0), guard.1)
                        };
                        if !bytes.is_empty() && output.send(InvokeResponseBody::Raw(bytes)).is_err() {
                            // Webview went away (reload); the session stays
                            // until the UI kills or re-attaches it.
                        }
                        if eof {
                            break;
                        }
                    }
                })
                .map_err(|e| e.to_string())?
        };

        // Waiter: on ConPTY the output pipe only reaches EOF once the pseudo
        // console is closed, so when the shell exits drop the session (which
        // closes it), let the flusher drain, then tell the UI.
        {
            let id = req.id.clone();
            let sessions = self.sessions.clone();
            std::thread::Builder::new()
                .name(format!("pty-wait-{}", req.id))
                .spawn(move || {
                    let code = child.wait().ok().map(|s| s.exit_code());
                    let removed = sessions.lock().remove(&id);
                    drop(removed);
                    drop(session);
                    let _ = flusher.join();
                    let _ = app.emit("pty-exit", ExitEvent { id, code });
                })
                .map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    pub fn write(&self, id: &str, data: &[u8]) -> Result<(), String> {
        let session = self.get(id)?;
        let mut s = session.lock();
        s.writer.write_all(data).map_err(|e| e.to_string())?;
        s.writer.flush().map_err(|e| e.to_string())
    }

    pub fn resize(&self, id: &str, cols: u16, rows: u16) -> Result<(), String> {
        let session = self.get(id)?;
        let s = session.lock();
        s.master
            .resize(PtySize {
                rows: rows.max(2),
                cols: cols.max(2),
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| e.to_string())
    }

    pub fn kill(&self, id: &str) {
        let session = self.sessions.lock().remove(id);
        if let Some(session) = session {
            let _ = session.lock().killer.kill();
        }
    }

    pub fn kill_all(&self) {
        let all: Vec<_> = self.sessions.lock().drain().collect();
        for (_, s) in all {
            let _ = s.lock().killer.kill();
        }
    }

    /// (pane id, shell pid) for every live terminal.
    pub fn shell_pids(&self) -> Vec<(String, u32)> {
        self.sessions
            .lock()
            .iter()
            .filter_map(|(id, s)| s.lock().pid.map(|pid| (id.clone(), pid)))
            .collect()
    }

    fn get(&self, id: &str) -> Result<Arc<Mutex<Session>>, String> {
        self.sessions
            .lock()
            .get(id)
            .cloned()
            .ok_or_else(|| format!("no terminal {id}"))
    }
}

/// The shell for a new terminal. "auto" prefers PowerShell 7, then Windows
/// PowerShell, which every Windows install has.
fn shell_command(choice: &str) -> CommandBuilder {
    #[cfg(windows)]
    {
        let program = match choice {
            "pwsh" => find_pwsh().unwrap_or_else(|| "pwsh.exe".into()),
            "powershell" => "powershell.exe".into(),
            "cmd" => "cmd.exe".into(),
            "gitbash" => find_git_bash().unwrap_or_else(|| "bash.exe".into()),
            "auto" | "" => find_pwsh().unwrap_or_else(|| "powershell.exe".into()),
            path => path.into(),
        };
        let mut cmd = CommandBuilder::new(&program);
        let lower = program.to_ascii_lowercase();
        // Shell integration: report the current directory at every prompt
        // (OSC 9;9 like Windows Terminal, OSC 7 for bash) so new tabs and
        // splits open where you are, and restore puts you back there.
        if lower.ends_with("pwsh.exe") || lower.ends_with("powershell.exe") {
            cmd.args(["-NoLogo", "-NoExit", "-EncodedCommand", &encode_ps(PWSH_INTEGRATION)]);
        } else if lower.ends_with("cmd.exe") {
            cmd.env("PROMPT", "$E]9;9;\"$P\"$E\\$P$G");
        } else if lower.ends_with("bash.exe") {
            cmd.args(["--login", "-i"]);
            cmd.env("PROMPT_COMMAND", r#"printf '\033]7;file://%s%s\007' "$HOSTNAME" "$PWD""#);
        }
        cmd
    }
    #[cfg(not(windows))]
    {
        let _ = choice;
        let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
        let mut cmd = CommandBuilder::new(shell);
        cmd.arg("-l");
        cmd
    }
}

/// Wraps the user's own prompt (profile, oh-my-posh…) instead of replacing it.
#[cfg(windows)]
const PWSH_INTEGRATION: &str = r#"
$global:__GlintPrompt = $function:prompt
function global:prompt {
  $loc = $executionContext.SessionState.Path.CurrentLocation
  if ($loc.Provider.Name -eq 'FileSystem') {
    [Console]::Write("$([char]27)]9;9;`"$($loc.ProviderPath)`"$([char]27)\")
  }
  & $global:__GlintPrompt
}
"#;

/// `-EncodedCommand` takes base64 of UTF-16LE: no quoting problems at all.
pub fn encode_ps(script: &str) -> String {
    let bytes: Vec<u8> = script.encode_utf16().flat_map(|u| u.to_le_bytes()).collect();
    base64(&bytes)
}

pub fn base64(bytes: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((bytes.len() + 2) / 3 * 4);
    for c in bytes.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if c.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if c.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

#[cfg(windows)]
fn find_on_path(exe: &str) -> Option<String> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|d| d.join(exe))
        .find(|p| p.is_file())
        .map(|p| p.to_string_lossy().into_owned())
}

#[cfg(windows)]
fn find_pwsh() -> Option<String> {
    find_on_path("pwsh.exe").or_else(|| {
        let p = std::path::Path::new(r"C:\Program Files\PowerShell\7\pwsh.exe");
        p.is_file().then(|| p.to_string_lossy().into_owned())
    })
}

#[cfg(windows)]
fn find_git_bash() -> Option<String> {
    for p in [r"C:\Program Files\Git\bin\bash.exe", r"C:\Program Files (x86)\Git\bin\bash.exe"] {
        if std::path::Path::new(p).is_file() {
            return Some(p.into());
        }
    }
    let local = dirs::data_local_dir()?.join(r"Programs\Git\bin\bash.exe");
    local.is_file().then(|| local.to_string_lossy().into_owned())
}

/// Which shells exist on this machine, for the settings picker.
pub fn available_shells() -> Vec<(&'static str, bool)> {
    #[cfg(windows)]
    {
        vec![
            ("pwsh", find_pwsh().is_some()),
            ("powershell", true),
            ("cmd", true),
            ("gitbash", find_git_bash().is_some()),
        ]
    }
    #[cfg(not(windows))]
    {
        vec![("pwsh", false), ("powershell", false), ("cmd", false), ("gitbash", false)]
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn base64_matches_reference() {
        assert_eq!(super::base64(b"Man"), "TWFu");
        assert_eq!(super::base64(b"Ma"), "TWE=");
        assert_eq!(super::base64(b"M"), "TQ==");
        // "a" as UTF-16LE, what PowerShell's -EncodedCommand expects
        assert_eq!(super::encode_ps("a"), "YQA=");
    }
}
