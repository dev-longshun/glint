pub mod agent;
pub mod clipboard;
pub mod fsx;
pub mod git;
pub mod hook_report;
pub mod hooks_install;
pub mod paths;
pub mod procs;
pub mod pty;

use serde::Serialize;
use tauri::ipc::{Channel, InvokeResponseBody};
use tauri::{Manager, State};

use crate::pty::{PtyManager, SpawnRequest};

struct AppState {
    pty: PtyManager,
    pipe_name: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Environment {
    platform: &'static str,
    home: String,
    glint_dir: String,
    windows_build: Option<u32>,
    shells: Vec<(&'static str, bool)>,
    version: String,
}

#[tauri::command]
fn environment(app: tauri::AppHandle) -> Environment {
    Environment {
        platform: if cfg!(windows) { "windows" } else { "other" },
        home: paths::home().to_string_lossy().into_owned(),
        glint_dir: paths::glint_dir().to_string_lossy().into_owned(),
        windows_build: windows_build(),
        shells: pty::available_shells(),
        version: app.package_info().version.to_string(),
    }
}

#[tauri::command]
fn pty_spawn(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    req: SpawnRequest,
    output: Channel<InvokeResponseBody>,
) -> Result<(), String> {
    state.pty.spawn(app, req, &state.pipe_name, output)
}

#[tauri::command]
fn pty_write(state: State<'_, AppState>, id: String, data: String) -> Result<(), String> {
    state.pty.write(&id, data.as_bytes())
}

#[tauri::command]
fn pty_resize(state: State<'_, AppState>, id: String, cols: u16, rows: u16) -> Result<(), String> {
    state.pty.resize(&id, cols, rows)
}

#[tauri::command]
fn pty_kill(state: State<'_, AppState>, id: String) {
    state.pty.kill(&id);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AgentScan {
    /// Terminals that were looked at (live shells). A pane not listed here
    /// wasn't scanned, so "no agent found" says nothing about it.
    panes: Vec<String>,
    agents: Vec<procs::AgentProc>,
}

/// Agents running in the terminals right now, with their arguments.
#[tauri::command]
async fn agent_scan(state: State<'_, AppState>) -> Result<AgentScan, String> {
    let shells = state.pty.shell_pids();
    tauri::async_runtime::spawn_blocking(move || AgentScan {
        panes: shells.iter().map(|(id, _)| id.clone()).collect(),
        agents: procs::scan(&shells),
    })
    .await
    .map_err(|e| e.to_string())
}

#[tauri::command]
async fn git_status(cwd: String) -> Result<Option<git::GitStatus>, String> {
    tauri::async_runtime::spawn_blocking(move || git::status(&cwd))
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn git_changes(root: String) -> Result<Vec<git::FileChange>, String> {
    tauri::async_runtime::spawn_blocking(move || git::changes(&root))
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn git_file_diff(root: String, path: String, untracked: bool) -> Result<git::FileDiff, String> {
    tauri::async_runtime::spawn_blocking(move || git::file_diff(&root, &path, untracked))
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
fn clipboard_read_for_paste() -> clipboard::ClipboardPaste {
    clipboard::read_for_paste()
}

#[tauri::command]
fn clipboard_write_text(text: String) -> Result<(), String> {
    clipboard::write_text(&text)
}

#[tauri::command]
fn hooks_status() -> Vec<hooks_install::HookStatus> {
    vec![
        hooks_install::status(hooks_install::Agent::Claude),
        hooks_install::status(hooks_install::Agent::Codex),
    ]
}

#[tauri::command]
fn hooks_install(agent: String) -> Result<hooks_install::HookStatus, String> {
    let agent = hooks_install::Agent::parse(&agent).ok_or("unknown agent")?;
    hooks_install::install(agent)
}

#[tauri::command]
fn hooks_uninstall(agent: String) -> Result<hooks_install::HookStatus, String> {
    let agent = hooks_install::Agent::parse(&agent).ok_or("unknown agent")?;
    hooks_install::uninstall(agent)
}

#[tauri::command]
fn fs_list_md(dir: String) -> Result<Vec<fsx::FileStamp>, String> {
    fsx::list_md(&dir)
}

#[tauri::command]
fn fs_read_text(path: String) -> Result<Option<String>, String> {
    fsx::read_text(&path)
}

#[tauri::command]
fn fs_write_text(path: String, content: String, create_new: bool) -> Result<(), String> {
    fsx::write_text(&path, &content, create_new)
}

#[tauri::command]
fn fs_move_into(from: String, to_dir: String) -> Result<String, String> {
    fsx::move_into(&from, &to_dir)
}

#[tauri::command]
fn fs_dirs_exist(paths: Vec<String>) -> Vec<bool> {
    fsx::dirs_exist(paths)
}

#[tauri::command]
fn state_load(name: String) -> Result<Option<String>, String> {
    fsx::load_state(&name)
}

#[tauri::command]
fn state_save(name: String, content: String) -> Result<(), String> {
    fsx::save_state(&name, &content)
}

#[tauri::command]
fn reveal_path(path: String) -> Result<(), String> {
    fsx::reveal(&path)
}

#[tauri::command]
fn open_external(target: String) -> Result<(), String> {
    fsx::open_external(&target)
}

#[cfg(windows)]
fn windows_build() -> Option<u32> {
    use windows_sys::Win32::System::SystemInformation::{GetVersionExW, OSVERSIONINFOW};
    let mut info: OSVERSIONINFOW = unsafe { std::mem::zeroed() };
    info.dwOSVersionInfoSize = std::mem::size_of::<OSVERSIONINFOW>() as u32;
    (unsafe { GetVersionExW(&mut info) } != 0).then_some(info.dwBuildNumber)
}

#[cfg(not(windows))]
fn windows_build() -> Option<u32> {
    None
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let pipe_name = agent::default_pipe_name();
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_process::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(AppState {
            pty: PtyManager::default(),
            pipe_name: pipe_name.clone(),
        })
        .setup(move |app| {
            agent::start_server(app.handle().clone(), pipe_name.clone());
            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::Destroyed = event {
                window.state::<AppState>().pty.kill_all();
            }
        })
        .invoke_handler(tauri::generate_handler![
            environment,
            pty_spawn,
            pty_write,
            pty_resize,
            pty_kill,
            agent_scan,
            git_status,
            git_changes,
            git_file_diff,
            clipboard_read_for_paste,
            clipboard_write_text,
            hooks_status,
            hooks_install,
            hooks_uninstall,
            fs_list_md,
            fs_read_text,
            fs_write_text,
            fs_move_into,
            fs_dirs_exist,
            state_load,
            state_save,
            reveal_path,
            open_external,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Glint");
}
