// Git status for the sidebar / tab bar and the review window's file list and
// diffs. Shells out to `git` (Git for Windows on PATH); parsing is pure and
// unit-tested. Mac counterpart: Glint/Git/GitService.swift + GitDiff.swift.

use std::collections::HashMap;
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

use parking_lot::Mutex;
use serde::Serialize;

/// Hash of git's empty tree: the base to diff against in a repo with no commits.
const EMPTY_TREE: &str = "4b825dc642cb6eb9a060e54bf8d69288fbee4904";
/// Biggest diff / file the review window loads (bytes).
const MAX_DIFF_BYTES: usize = 4 * 1024 * 1024;
/// Untracked files bigger than this aren't read to count their lines.
const MAX_COUNT_BYTES: u64 = 2 * 1024 * 1024;

const POLL_TIMEOUT: Duration = Duration::from_secs(20);
const READ_TIMEOUT: Duration = Duration::from_secs(60);

#[derive(Serialize, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct GitStatus {
    /// Repository root (top level of the work tree).
    pub root: String,
    /// None when HEAD is detached.
    pub branch: Option<String>,
    /// Short commit hash, for a detached HEAD.
    pub head: Option<String>,
    pub upstream: Option<String>,
    pub ahead: u32,
    pub behind: u32,
    /// Tracked files with staged or unstaged changes.
    pub changed: u32,
    pub untracked: u32,
    /// Unmerged paths (merge / rebase conflicts).
    pub conflicts: u32,
}

#[derive(Serialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct FileChange {
    /// Relative to the repository root, `/`-separated.
    pub path: String,
    /// added | modified | deleted | untracked | typechange | unmerged
    pub kind: &'static str,
    pub additions: u32,
    pub deletions: u32,
    pub binary: bool,
}

#[derive(Serialize, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct FileDiff {
    /// Unified diff with the whole file as context (hunk headers + ` `/`+`/`-` lines).
    pub text: String,
    pub binary: bool,
    /// Too big to show; `text` is empty.
    pub too_large: bool,
}

// MARK: running git

struct Output {
    ok: bool,
    stdout: Vec<u8>,
}

fn git(cwd: &Path, args: &[&str], timeout: Duration) -> Result<Output, String> {
    let mut cmd = Command::new("git");
    cmd.current_dir(cwd)
        .args(["-c", "core.quotepath=false", "-c", "color.ui=false"])
        .args(args)
        // Never prompt for credentials, never page, never take index.lock just to read.
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_PAGER", "cat")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let mut child = cmd.spawn().map_err(|e| format!("git: {e}"))?;
    let mut stdout = child.stdout.take().expect("piped stdout");
    // Read on a thread so a big output can't fill the pipe and stall git.
    let reader = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = stdout.read_to_end(&mut buf);
        buf
    });
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if start.elapsed() > timeout => {
                let _ = child.kill();
                let _ = child.wait();
                let _ = reader.join();
                return Err("git timed out".into());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(10)),
            Err(e) => return Err(e.to_string()),
        }
    };
    let stdout = reader.join().unwrap_or_default();
    Ok(Output { ok: status.success(), stdout })
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

/// `C:/a/b` (what Git for Windows prints) → `C:\a\b`.
fn native_path(p: &str) -> String {
    if cfg!(windows) {
        p.replace('/', "\\")
    } else {
        p.to_string()
    }
}

fn roots() -> &'static Mutex<HashMap<String, String>> {
    static ROOTS: OnceLock<Mutex<HashMap<String, String>>> = OnceLock::new();
    ROOTS.get_or_init(Default::default)
}

fn repo_root(cwd: &Path) -> Option<String> {
    let key = cwd.to_string_lossy().into_owned();
    if let Some(r) = roots().lock().get(&key) {
        return Some(r.clone());
    }
    let out = git(cwd, &["rev-parse", "--show-toplevel"], POLL_TIMEOUT).ok()?;
    if !out.ok {
        return None;
    }
    let root = native_path(text(&out.stdout).trim());
    if root.is_empty() {
        return None;
    }
    roots().lock().insert(key, root.clone());
    Some(root)
}

// MARK: status

/// Branch and change counts for the repository containing `cwd`; None outside a repository.
pub fn status(cwd: &str) -> Result<Option<GitStatus>, String> {
    let dir = Path::new(cwd);
    if cwd.is_empty() || !dir.is_dir() {
        return Ok(None);
    }
    let Some(root) = repo_root(dir) else { return Ok(None) };
    let out = git(dir, &["status", "--porcelain=v2", "--branch"], POLL_TIMEOUT)?;
    if !out.ok {
        // Repository gone (deleted, moved): look it up again next time.
        roots().lock().remove(cwd);
        return Ok(None);
    }
    let mut s = parse_status(&text(&out.stdout));
    s.root = root;
    Ok(Some(s))
}

pub fn parse_status(porcelain: &str) -> GitStatus {
    let mut s = GitStatus::default();
    for line in porcelain.lines() {
        if let Some(h) = line.strip_prefix("# branch.head ") {
            s.branch = (h != "(detached)").then(|| h.to_string());
        } else if let Some(oid) = line.strip_prefix("# branch.oid ") {
            s.head = (oid != "(initial)").then(|| oid.chars().take(7).collect());
        } else if let Some(u) = line.strip_prefix("# branch.upstream ") {
            s.upstream = Some(u.to_string());
        } else if let Some(ab) = line.strip_prefix("# branch.ab ") {
            for part in ab.split(' ') {
                if let Some(n) = part.strip_prefix('+') {
                    s.ahead = n.parse().unwrap_or(0);
                } else if let Some(n) = part.strip_prefix('-') {
                    s.behind = n.parse().unwrap_or(0);
                }
            }
        } else if line.starts_with("1 ") || line.starts_with("2 ") {
            s.changed += 1;
        } else if line.starts_with("u ") {
            s.conflicts += 1;
        } else if line.starts_with("? ") {
            s.untracked += 1;
        }
    }
    s
}

// MARK: changed files

/// What the working tree is compared against: HEAD, or the empty tree before the first commit.
fn base_rev(root: &Path) -> &'static str {
    match git(root, &["rev-parse", "--verify", "-q", "HEAD"], POLL_TIMEOUT) {
        Ok(o) if o.ok => "HEAD",
        _ => EMPTY_TREE,
    }
}

/// Files that differ from HEAD (staged or not) plus untracked files, sorted by path.
pub fn changes(root: &str) -> Result<Vec<FileChange>, String> {
    let dir = Path::new(root);
    if !dir.is_dir() {
        return Err("目录不存在".into());
    }
    let base = base_rev(dir);
    let names = git(dir, &["diff", base, "--no-renames", "--name-status", "-z"], READ_TIMEOUT)?;
    let nums = git(dir, &["diff", base, "--no-renames", "--numstat", "-z"], READ_TIMEOUT)?;
    let untracked = git(dir, &["ls-files", "--others", "--exclude-standard", "-z"], READ_TIMEOUT)?;
    let mut map = merge_name_numstat(&text(&names.stdout), &text(&nums.stdout));
    if untracked.ok {
        for path in text(&untracked.stdout).split('\0').filter(|p| !p.is_empty()) {
            let (additions, binary) = count_lines(&dir.join(path));
            map.insert(
                path.to_string(),
                FileChange { path: path.to_string(), kind: "untracked", additions, deletions: 0, binary },
            );
        }
    }
    let mut list: Vec<FileChange> = map.into_values().collect();
    list.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(list)
}

/// Join `--name-status -z` (kind) with `--numstat -z` (line counts), keyed by path.
pub fn merge_name_numstat(name_status: &str, numstat: &str) -> HashMap<String, FileChange> {
    let mut map = HashMap::new();
    let mut fields = name_status.split('\0');
    while let (Some(code), Some(path)) = (fields.next(), fields.next()) {
        if code.is_empty() || path.is_empty() {
            break;
        }
        let kind = match code.chars().next() {
            Some('A') => "added",
            Some('D') => "deleted",
            Some('T') => "typechange",
            Some('U') => "unmerged",
            _ => "modified",
        };
        map.insert(
            path.to_string(),
            FileChange { path: path.to_string(), kind, additions: 0, deletions: 0, binary: false },
        );
    }
    for rec in numstat.split('\0') {
        let mut parts = rec.splitn(3, '\t');
        let (Some(a), Some(d), Some(path)) = (parts.next(), parts.next(), parts.next()) else { continue };
        if let Some(f) = map.get_mut(path) {
            if a == "-" && d == "-" {
                f.binary = true;
            } else {
                f.additions = a.parse().unwrap_or(0);
                f.deletions = d.parse().unwrap_or(0);
            }
        }
    }
    map
}

/// Lines in an untracked file, and whether it looks binary.
fn count_lines(path: &Path) -> (u32, bool) {
    match std::fs::metadata(path) {
        Ok(m) if m.is_file() && m.len() <= MAX_COUNT_BYTES => {}
        _ => return (0, false),
    }
    match std::fs::read(path) {
        Ok(bytes) if looks_binary(&bytes) => (0, true),
        Ok(bytes) => (line_count(&bytes), false),
        Err(_) => (0, false),
    }
}

fn looks_binary(bytes: &[u8]) -> bool {
    bytes.iter().take(8000).any(|&b| b == 0)
}

fn line_count(bytes: &[u8]) -> u32 {
    let n = bytes.iter().filter(|&&b| b == b'\n').count();
    (n + usize::from(!bytes.is_empty() && !bytes.ends_with(b"\n"))) as u32
}

// MARK: one file's diff

/// `rel` must stay inside the repository: relative, no `..`.
fn safe_relative(rel: &str) -> Option<PathBuf> {
    let p = Path::new(rel);
    if rel.is_empty() || p.is_absolute() {
        return None;
    }
    p.components().all(|c| matches!(c, Component::Normal(_))).then(|| p.to_path_buf())
}

pub fn file_diff(root: &str, path: &str, untracked: bool) -> Result<FileDiff, String> {
    let dir = Path::new(root);
    let rel = safe_relative(path).ok_or("路径无效")?;
    if untracked {
        let full = dir.join(&rel);
        let meta = std::fs::metadata(&full).map_err(|e| e.to_string())?;
        if meta.len() as usize > MAX_DIFF_BYTES {
            return Ok(FileDiff { too_large: true, ..Default::default() });
        }
        let bytes = std::fs::read(&full).map_err(|e| e.to_string())?;
        if looks_binary(&bytes) {
            return Ok(FileDiff { binary: true, ..Default::default() });
        }
        return Ok(FileDiff { text: addition_diff(&text(&bytes)), ..Default::default() });
    }
    let base = base_rev(dir);
    // Huge -U: the whole file comes back as context, so the review window can
    // show either "changes only" or the full file from one load.
    let out = git(
        dir,
        &["diff", "--no-ext-diff", "--no-renames", "--unified=1000000", base, "--", path],
        READ_TIMEOUT,
    )?;
    if out.stdout.len() > MAX_DIFF_BYTES {
        return Ok(FileDiff { too_large: true, ..Default::default() });
    }
    let t = text(&out.stdout);
    let binary = t.lines().any(|l| l.starts_with("Binary files ") && l.ends_with(" differ"));
    Ok(FileDiff { text: if binary { String::new() } else { t }, binary, too_large: false })
}

/// A new file as a diff: one hunk, every line added.
pub fn addition_diff(content: &str) -> String {
    if content.is_empty() {
        return String::new();
    }
    let lines: Vec<&str> = content.split_inclusive('\n').collect();
    let mut out = format!("@@ -0,0 +1,{} @@\n", lines.len());
    for l in lines {
        out.push('+');
        out.push_str(l.strip_suffix('\n').unwrap_or(l));
        out.push('\n');
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_branch_counts_and_entries() {
        let s = parse_status(
            "# branch.oid 0123456789abcdef\n# branch.head main\n# branch.upstream origin/main\n# branch.ab +2 -1\n\
             1 .M N... 100644 100644 100644 a b src/a.ts\n\
             2 R. N... 100644 100644 100644 a b R100 new.ts\told.ts\n\
             u UU N... 1 2 3 4 a b c conflict.ts\n\
             ? notes.md\n? tmp/\n",
        );
        assert_eq!(s.branch.as_deref(), Some("main"));
        assert_eq!(s.head.as_deref(), Some("0123456"));
        assert_eq!(s.upstream.as_deref(), Some("origin/main"));
        assert_eq!((s.ahead, s.behind), (2, 1));
        assert_eq!((s.changed, s.conflicts, s.untracked), (2, 1, 2));
    }

    #[test]
    fn detached_and_initial_heads() {
        let s = parse_status("# branch.oid abcdef1234\n# branch.head (detached)\n");
        assert_eq!(s.branch, None);
        assert_eq!(s.head.as_deref(), Some("abcdef1"));
        let s = parse_status("# branch.oid (initial)\n# branch.head main\n");
        assert_eq!(s.head, None);
        assert_eq!(s.branch.as_deref(), Some("main"));
    }

    #[test]
    fn merges_kinds_with_line_counts() {
        let map = merge_name_numstat(
            "M\0src/a.ts\0A\0中文 名.md\0D\0old.rs\0M\0logo.png\0",
            concat!("3\t1\tsrc/a.ts\0", "10\t0\t中文 名.md\0", "0\t7\told.rs\0", "-\t-\tlogo.png\0"),
        );
        assert_eq!(map["src/a.ts"].kind, "modified");
        assert_eq!((map["src/a.ts"].additions, map["src/a.ts"].deletions), (3, 1));
        assert_eq!(map["中文 名.md"].kind, "added");
        assert_eq!(map["中文 名.md"].additions, 10);
        assert_eq!(map["old.rs"].kind, "deleted");
        assert_eq!(map["old.rs"].deletions, 7);
        assert!(map["logo.png"].binary);
    }

    #[test]
    fn counts_lines_with_or_without_trailing_newline() {
        assert_eq!(line_count(b""), 0);
        assert_eq!(line_count(b"a\nb\n"), 2);
        assert_eq!(line_count(b"a\nb"), 2);
        assert!(looks_binary(b"PNG\0\x01"));
    }

    #[test]
    fn new_file_diff_marks_every_line_added() {
        assert_eq!(addition_diff("a\r\nb"), "@@ -0,0 +1,2 @@\n+a\r\n+b\n");
        assert_eq!(addition_diff(""), "");
    }

    #[test]
    fn rejects_paths_leaving_the_repository() {
        assert!(safe_relative("src/a.ts").is_some());
        assert!(safe_relative("../x").is_none());
        assert!(safe_relative("a/../../x").is_none());
        assert!(safe_relative("/etc/passwd").is_none());
        assert!(safe_relative("").is_none());
    }

    /// Runs against a real temporary repository (skipped when git isn't installed).
    #[test]
    fn status_and_changes_in_a_real_repository() {
        let dir = std::env::temp_dir().join(format!("glint-git-test-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let run = |args: &[&str]| git(&dir, args, POLL_TIMEOUT).map(|o| o.ok).unwrap_or(false);
        if !run(&["init", "-q", "-b", "main"]) {
            return;
        }
        run(&["config", "user.email", "t@example.com"]);
        run(&["config", "user.name", "t"]);
        std::fs::write(dir.join("a.txt"), "one\ntwo\n").unwrap();
        // Before the first commit: everything is untracked, diffed against the empty tree.
        let s = status(dir.to_str().unwrap()).unwrap().unwrap();
        assert_eq!(s.branch.as_deref(), Some("main"));
        assert_eq!(s.untracked, 1);
        run(&["add", "."]);
        run(&["commit", "-q", "-m", "init"]);
        std::fs::write(dir.join("a.txt"), "one\n2\nthree\n").unwrap();
        std::fs::write(dir.join("b.txt"), "new\n").unwrap();
        let s = status(dir.to_str().unwrap()).unwrap().unwrap();
        assert_eq!((s.changed, s.untracked), (1, 1));
        let root = s.root.clone();
        let files = changes(&root).unwrap();
        assert_eq!(files.len(), 2);
        assert_eq!((files[0].path.as_str(), files[0].additions, files[0].deletions), ("a.txt", 2, 1));
        assert_eq!((files[1].kind, files[1].additions), ("untracked", 1));
        let d = file_diff(&root, "a.txt", false).unwrap();
        assert!(d.text.contains("+three") && d.text.contains("-two") && d.text.contains(" one"));
        let d = file_diff(&root, "b.txt", true).unwrap();
        assert_eq!(d.text, "@@ -0,0 +1,1 @@\n+new\n");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
