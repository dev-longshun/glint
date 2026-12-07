//! Which agent (Claude Code / Codex) runs inside each terminal, and with
//! which arguments — so a restart can bring it back with the same permission
//! flags, and so a pane whose agent has quit isn't "restored".
//!
//! Walks the process tree under each terminal's shell. The shallowest
//! agent-looking process wins: a Claude session that runs `codex exec` as a
//! tool is still a Claude pane.

use std::collections::{HashMap, VecDeque};

use serde::Serialize;

#[derive(Debug, Clone)]
pub struct Proc {
    pub pid: u32,
    pub ppid: u32,
    /// Full argv, argv[0] included.
    pub argv: Vec<String>,
    /// Executable file name (may be empty when unknown).
    pub exe: String,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentProc {
    pub pane: String,
    pub kind: &'static str,
    /// Arguments after the program (and after the script, for node).
    pub args: Vec<String>,
}

fn stem(s: &str) -> String {
    let base = s.rsplit(['/', '\\']).next().unwrap_or(s).to_ascii_lowercase();
    for ext in [".exe", ".cmd", ".js", ".mjs", ".cjs", ".ps1"] {
        if let Some(b) = base.strip_suffix(ext) {
            return b.to_string();
        }
    }
    base
}

fn kind_of_path(s: &str) -> Option<&'static str> {
    let lower = s.to_ascii_lowercase().replace('\\', "/");
    let st = stem(s);
    if st == "claude" || lower.contains("@anthropic-ai/claude-code") {
        Some("claude")
    } else if st == "codex" || lower.contains("@openai/codex") {
        Some("codex")
    } else {
        None
    }
}

/// Agent kind and its user arguments, if this process is an agent.
pub fn classify(p: &Proc) -> Option<(&'static str, Vec<String>)> {
    let program = if p.exe.is_empty() { p.argv.first().cloned().unwrap_or_default() } else { p.exe.clone() };
    if let Some(kind) = kind_of_path(&program) {
        return Some((kind, p.argv.iter().skip(1).cloned().collect()));
    }
    // Interpreters running the agent's script: node / bun / deno.
    if matches!(stem(&program).as_str(), "node" | "bun" | "deno") {
        let script = p.argv.iter().skip(1).position(|a| !a.starts_with('-'))? + 1;
        let kind = kind_of_path(&p.argv[script])?;
        return Some((kind, p.argv.iter().skip(script + 1).cloned().collect()));
    }
    None
}

/// For each (pane, shell pid), the shallowest agent process under the shell.
pub fn find_agents(procs: &[Proc], shells: &[(String, u32)]) -> Vec<AgentProc> {
    let mut children: HashMap<u32, Vec<&Proc>> = HashMap::new();
    for p in procs {
        if p.pid != p.ppid {
            children.entry(p.ppid).or_default().push(p);
        }
    }
    let mut out = Vec::new();
    for (pane, shell) in shells {
        let mut queue: VecDeque<(u32, usize)> = VecDeque::from([(*shell, 0)]);
        let mut seen = std::collections::HashSet::new();
        while let Some((pid, depth)) = queue.pop_front() {
            if !seen.insert(pid) || depth > 12 {
                continue;
            }
            let mut found = None;
            for c in children.get(&pid).map(Vec::as_slice).unwrap_or(&[]) {
                if let Some((kind, args)) = classify(c) {
                    found = Some(AgentProc { pane: pane.clone(), kind, args });
                    break;
                }
                queue.push_back((c.pid, depth + 1));
            }
            if let Some(f) = found {
                out.push(f);
                break;
            }
        }
    }
    out
}

#[cfg(windows)]
mod platform {
    use super::Proc;
    use windows_sys::Wdk::System::Threading::{NtQueryInformationProcess, ProcessCommandLineInformation};
    use windows_sys::Win32::Foundation::{CloseHandle, LocalFree, INVALID_HANDLE_VALUE, UNICODE_STRING};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::Threading::{OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};
    use windows_sys::Win32::UI::Shell::CommandLineToArgvW;

    fn wide_to_string(w: &[u16]) -> String {
        let end = w.iter().position(|&c| c == 0).unwrap_or(w.len());
        String::from_utf16_lossy(&w[..end])
    }

    fn command_line(pid: u32) -> Option<String> {
        unsafe {
            let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if h.is_null() {
                return None;
            }
            let mut buf = vec![0u8; 8192];
            let mut len = 0u32;
            let mut status = NtQueryInformationProcess(h, ProcessCommandLineInformation, buf.as_mut_ptr().cast(), buf.len() as u32, &mut len);
            if status < 0 && len as usize > buf.len() && len < 1 << 20 {
                buf = vec![0u8; len as usize];
                status = NtQueryInformationProcess(h, ProcessCommandLineInformation, buf.as_mut_ptr().cast(), buf.len() as u32, &mut len);
            }
            CloseHandle(h);
            if status < 0 {
                return None;
            }
            let us = &*(buf.as_ptr() as *const UNICODE_STRING);
            if us.Buffer.is_null() {
                return None;
            }
            let slice = std::slice::from_raw_parts(us.Buffer, (us.Length / 2) as usize);
            Some(String::from_utf16_lossy(slice))
        }
    }

    fn split_args(cmd: &str) -> Vec<String> {
        let wide: Vec<u16> = cmd.encode_utf16().chain(std::iter::once(0)).collect();
        let mut n = 0i32;
        unsafe {
            let argv = CommandLineToArgvW(wide.as_ptr(), &mut n);
            if argv.is_null() {
                return vec![];
            }
            let out = (0..n as usize)
                .map(|i| {
                    let p = *argv.add(i);
                    let mut len = 0;
                    while *p.add(len) != 0 {
                        len += 1;
                    }
                    String::from_utf16_lossy(std::slice::from_raw_parts(p, len))
                })
                .collect();
            LocalFree(argv as _);
            out
        }
    }

    pub fn list() -> Vec<Proc> {
        let mut out = Vec::new();
        unsafe {
            let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snap == INVALID_HANDLE_VALUE {
                return out;
            }
            let mut e: PROCESSENTRY32W = std::mem::zeroed();
            e.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
            let mut ok = Process32FirstW(snap, &mut e) != 0;
            let mut raw = Vec::new();
            while ok {
                raw.push((e.th32ProcessID, e.th32ParentProcessID, wide_to_string(&e.szExeFile)));
                ok = Process32NextW(snap, &mut e) != 0;
            }
            CloseHandle(snap);
            for (pid, ppid, exe) in raw {
                out.push(Proc { pid, ppid, argv: vec![], exe });
            }
        }
        out
    }

    /// Fill in argv only for the processes we look at (reading every
    /// process's command line would be slow and mostly denied).
    pub fn with_argv(mut p: Proc) -> Proc {
        if p.argv.is_empty() {
            if let Some(cmd) = command_line(p.pid) {
                p.argv = split_args(&cmd);
            }
        }
        p
    }
}

#[cfg(not(windows))]
mod platform {
    use super::Proc;

    // Development on macOS / Linux: `ps` is good enough.
    pub fn list() -> Vec<Proc> {
        let Ok(out) = std::process::Command::new("ps").args(["-axo", "pid=,ppid=,args="]).output() else {
            return vec![];
        };
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .filter_map(|l| {
                let mut it = l.split_whitespace();
                let pid = it.next()?.parse().ok()?;
                let ppid = it.next()?.parse().ok()?;
                let argv: Vec<String> = it.map(String::from).collect();
                Some(Proc { pid, ppid, exe: argv.first().cloned().unwrap_or_default(), argv })
            })
            .collect()
    }

    pub fn with_argv(p: Proc) -> Proc {
        p
    }
}

/// Windows lists processes without argv; read it lazily for the subtree
/// under the terminals only.
pub fn scan(shells: &[(String, u32)]) -> Vec<AgentProc> {
    if shells.is_empty() {
        return vec![];
    }
    let all = platform::list();
    let mut children: HashMap<u32, Vec<usize>> = HashMap::new();
    for (i, p) in all.iter().enumerate() {
        if p.pid != p.ppid {
            children.entry(p.ppid).or_default().push(i);
        }
    }
    // Collect the subtrees, then read argv for those processes only.
    let mut wanted = std::collections::HashSet::new();
    let mut stack: Vec<(u32, usize)> = shells.iter().map(|(_, pid)| (*pid, 0)).collect();
    while let Some((pid, depth)) = stack.pop() {
        if depth > 12 {
            continue;
        }
        for &i in children.get(&pid).map(Vec::as_slice).unwrap_or(&[]) {
            if wanted.insert(i) {
                stack.push((all[i].pid, depth + 1));
            }
        }
    }
    let procs: Vec<Proc> = all
        .into_iter()
        .enumerate()
        .map(|(i, p)| if wanted.contains(&i) { platform::with_argv(p) } else { p })
        .collect();
    find_agents(&procs, shells)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(pid: u32, ppid: u32, argv: &[&str]) -> Proc {
        Proc { pid, ppid, argv: argv.iter().map(|s| s.to_string()).collect(), exe: String::new() }
    }

    #[test]
    fn finds_native_and_node_agents() {
        let procs = vec![
            p(10, 1, &["pwsh.exe"]),
            p(11, 10, &[r"C:\Users\a\.local\bin\claude.exe", "--dangerously-skip-permissions"]),
            p(20, 1, &["pwsh.exe"]),
            p(21, 20, &["node.exe", "--no-warnings", r"C:\npm\node_modules\@openai\codex\bin\codex.js", "--sandbox", "read-only"]),
            p(22, 21, &[r"C:\npm\node_modules\@openai\codex\vendor\codex.exe", "--sandbox", "read-only"]),
            p(30, 1, &["pwsh.exe"]),
            p(31, 30, &["git.exe", "status"]),
        ];
        let shells = vec![("a".to_string(), 10), ("b".to_string(), 20), ("c".to_string(), 30)];
        let found = find_agents(&procs, &shells);
        assert_eq!(
            found,
            vec![
                AgentProc { pane: "a".into(), kind: "claude", args: vec!["--dangerously-skip-permissions".into()] },
                AgentProc { pane: "b".into(), kind: "codex", args: vec!["--sandbox".into(), "read-only".into()] },
            ]
        );
    }

    #[test]
    fn shallowest_agent_wins() {
        let procs = vec![
            p(10, 1, &["bash"]),
            p(11, 10, &["claude"]),
            p(12, 11, &["bash", "-c", "codex exec hi"]),
            p(13, 12, &["codex", "exec", "hi"]),
        ];
        let found = find_agents(&procs, &[("a".into(), 10)]);
        assert_eq!(found[0].kind, "claude");
    }
}
