// Release builds on Windows have no console window.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    // `Glint.exe --glint-hook <Event> <agent>` is the hook reporter Claude Code
    // and Codex run. Handle it before any window or webview is created so it
    // stays a few-millisecond process.
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) == Some(glint_lib::hook_report::FLAG) {
        std::process::exit(glint_lib::hook_report::run(&args[2..]));
    }
    glint_lib::run();
}
