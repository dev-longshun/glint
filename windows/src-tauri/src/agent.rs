//! Receives hook reports from `Glint.exe --glint-hook` and forwards them to
//! the UI as `agent-event`. One JSON line per connection.
//!
//! Windows: named pipe `\\.\pipe\glint-agent-<user>` (release) or
//! `...-dev-<user>` (debug), so a dev build never steals the release build's
//! events. Other platforms (development only): a Unix socket.

use std::io::Read;

use serde_json::Value;
use tauri::{AppHandle, Emitter};

pub fn default_pipe_name() -> String {
    let user = std::env::var("USERNAME")
        .or_else(|_| std::env::var("USER"))
        .unwrap_or_else(|_| "user".into());
    let user: String = user
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
        .collect();
    let flavor = if cfg!(debug_assertions) { "glint-agent-dev" } else { "glint-agent" };
    #[cfg(windows)]
    {
        format!(r"\\.\pipe\{flavor}-{user}")
    }
    #[cfg(not(windows))]
    {
        crate::paths::glint_dir()
            .join("run")
            .join(format!("{flavor}-{user}.sock"))
            .to_string_lossy()
            .into_owned()
    }
}

fn deliver(app: &AppHandle, bytes: &[u8]) {
    for line in bytes.split(|b| *b == b'\n') {
        if line.iter().all(u8::is_ascii_whitespace) {
            continue;
        }
        if let Ok(v) = serde_json::from_slice::<Value>(line) {
            if v.get("pane").and_then(Value::as_str).is_some() && v.get("hook").and_then(Value::as_str).is_some() {
                let _ = app.emit("agent-event", v);
            }
        }
    }
}

#[cfg(windows)]
pub fn start_server(app: AppHandle, name: String) {
    use std::os::windows::io::FromRawHandle;
    use windows_sys::Win32::Foundation::{GetLastError, ERROR_PIPE_CONNECTED, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::Storage::FileSystem::PIPE_ACCESS_INBOUND;
    use windows_sys::Win32::System::Pipes::{
        ConnectNamedPipe, CreateNamedPipeW, PIPE_READMODE_BYTE, PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE,
        PIPE_UNLIMITED_INSTANCES, PIPE_WAIT,
    };

    let wide: Vec<u16> = name.encode_utf16().chain(std::iter::once(0)).collect();
    std::thread::Builder::new()
        .name("agent-pipe".into())
        .spawn(move || loop {
            let handle = unsafe {
                CreateNamedPipeW(
                    wide.as_ptr(),
                    PIPE_ACCESS_INBOUND,
                    PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                    PIPE_UNLIMITED_INSTANCES,
                    0,
                    64 * 1024,
                    0,
                    std::ptr::null(),
                )
            };
            if handle == INVALID_HANDLE_VALUE {
                std::thread::sleep(std::time::Duration::from_secs(1));
                continue;
            }
            let ok = unsafe { ConnectNamedPipe(handle, std::ptr::null_mut()) } != 0
                || unsafe { GetLastError() } == ERROR_PIPE_CONNECTED;
            let mut file = unsafe { std::fs::File::from_raw_handle(handle as _) };
            if !ok {
                continue; // dropping `file` closes the handle
            }
            let app = app.clone();
            // Read on a separate thread so a slow client never delays the
            // next connection.
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                let _ = (&mut file).take(1024 * 1024).read_to_end(&mut buf);
                deliver(&app, &buf);
            });
        })
        .expect("spawn agent pipe thread");
}

#[cfg(not(windows))]
pub fn start_server(app: AppHandle, name: String) {
    let path = std::path::PathBuf::from(&name);
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::remove_file(&path);
    let Ok(listener) = std::os::unix::net::UnixListener::bind(&path) else { return };
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let app = app.clone();
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                let _ = (&mut stream).take(1024 * 1024).read_to_end(&mut buf);
                deliver(&app, &buf);
            });
        }
    });
}
