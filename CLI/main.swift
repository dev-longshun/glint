import Foundation
import Darwin
import MachO

private let help = """
Glint CLI — local terminal control / 本地终端控制

Usage / 用法:
  glint [--debug | --socket PATH] panes list
  glint [--debug | --socket PATH] pane read PANE [--scrollback] [--max-lines N] [--json]
  glint [--debug | --socket PATH] pane send PANE --text TEXT [--enter]
  glint [--debug | --socket PATH] pane key PANE KEY [KEY ...]
  glint [--debug | --socket PATH] pane focus PANE
  glint [--debug | --socket PATH] workspace new --cwd DIR [--name NAME]
  glint [--debug | --socket PATH] workspace pin|reopen|assistant WORKSPACE
  glint [--debug | --socket PATH] map [--cwd DIR | --project NAME] [--area NAME] [--feature NAME]
  glint [--debug | --socket PATH] todo show N
  glint [--debug | --socket PATH] todo add --title TITLE [--name SHORT] [--cwd DIR] [--node AREA/FEATURE]
        [--new-feature NOTE [--needs A、B]] [--after N | --before N] [--said TEXT] [--note TEXT] [--inbox] [--pair] --file FILE
  glint [--debug | --socket PATH] todo prompt N --file FILE
  glint [--debug | --socket PATH] todo report N --file FILE
  glint [--debug | --socket PATH] todo criteria N --file FILE
  glint [--debug | --socket PATH] todo done N
  glint todo help
  glint pair run N (--file FILE | --text TEXT) [--new]
  glint provider dry-run (claude|codex) [PROVIDER_ID] --command COMMAND -- [ARGS...]
  glint commit [--mode commit|push] [--repo DIR] [--model M] [--provider ID] [--backup-provider ID] [--dry-run]
  glint install [--directory DIR]
  glint uninstall [--directory DIR]
  glint --help

Enable Settings > Terminal > External control in Glint first.
请先在 Glint 设置 > 终端 > 外部控制中开启控制开关。
The CLI never enables control or launches Glint. / CLI 不会开启控制或启动 Glint。
Custom sockets require a private directory (0700) and socket/token files (0600), owned by your user.
自定义 socket 的目录须为 0700，socket 与 token 文件须为 0600，且均归当前用户所有。
Encoded requests are limited to 1 MiB. / 编码后的请求最多 1 MiB。
Default: ~/.glint/run/control.sock; --debug selects control-debug.sock.
默认连接正式版；--debug 连接开发版。--socket selects an explicit socket / 指定 socket。
PANE is the full handle returned by `panes list` / PANE 使用列表返回的完整标识。
List/send/key/focus return JSON; read returns text unless --json is supplied.
列表和操作返回 JSON；读取默认返回纯文本，--json 返回完整 JSON。
Read defaults to viewport, max 1000 lines (allowed: 1–10000).
读取默认只含可见内容，默认最多 1000 行（范围 1–10000）。
Keys / 按键: enter, return, esc, escape, tab, space, up, down, left, right, A-Z, a-z, 0-9.
Reads and input keep local focus; only explicit focus switches workspace.
读取和输入不切换本地工作区，只有显式 focus 才切换。
workspace new always opens a new workspace at DIR and switches to it.
workspace new 总是在 DIR 新建一个工作区并切换过去。
WORKSPACE is the workspace UUID from `panes list`, not a name or pane handle.
pin protects it; reopen restores and selects it; assistant makes it the pinned local Assistant and enables it on launch.
WORKSPACE 用 `panes list` 的 workspace 字段（UUID）。pin 固定；reopen 恢复并切换；assistant 设为本机秘书、固定并启用启动时打开。
Check pinned, archived, parked, assistant and telegramAssistant before acting. / 操作前先核对固定、归档、搁置和秘书身份。
map prints a project's map (~/.glint/projects) as text: features, what is built, open to-dos.
map 把项目地图打印成文字：有哪些功能、做到什么程度、还有哪些待办。
todo add/prompt/report/criteria write to-do files in ~/.glint/backlog; --file - reads stdin. See `glint todo help`.
todo add/prompt/report/criteria 改写待办文件；--file - 从标准输入读。干活的 Agent 先看 glint todo help。
todo done is only for the reviewer of a pair start (mode: pair, in progress). / todo done 只给双终端开工的负责人用。
pair run hands a pair start's task to Codex (codex exec, no approvals) and waits; later runs resume the same session.
pair run 把双终端开工的任务交给 Codex（codex exec，不等批准）并等它做完；再次运行接着同一个会话。
commit has a lightweight Claude (default haiku) commit the repo's changes per the commit guide, optionally pushing; prints JSON.
commit 让轻量 Claude（默认 haiku）按提交规范提交仓库改动，--mode push 时顺带推送；输出 JSON。
Install creates ~/.local/bin/glint; add ~/.local/bin to PATH if needed.
安装创建 ~/.local/bin/glint 链接；必要时将 ~/.local/bin 加入 PATH。
Reinstall is refused; uninstall removes only this CLI's link.
已安装时拒绝重复安装；uninstall 只移除此 CLI 的命令链接。
Exit / 退出码: 0 success / 成功; 1 unavailable or rejected / 不可用或拒绝; 2 usage / 参数错误。
"""

private let todoGuide = """
Glint 项目地图 · 干活的 Agent 怎么配合

用户在 Glint 的「地图」窗口里看每个项目：有哪些功能、每个功能分几个阶段、做到哪了。
一个阶段就是一条待办。地图每 2 秒读一次文件，你改了，用户马上看得到。
你的提示词末尾如果有「【地图】这条待办是 #N」，就照下面做。

开工时
  glint map --feature "功能名"    这个功能的现状、代码在哪、依赖谁，以及前面各阶段的小结
  glint map                      整个项目的功能清单和还没做的待办
  glint todo show N              某条待办的全文

做的过程中，发现要多做一个阶段，或者手上这个阶段太大要拆开
  glint todo add --title "标题" --node "板块/功能" --after N --file 提示词.md
    --after N                   接在 #N 后面做（通常是你手上这条，或这个功能的最后一个阶段）
    --before N                  插到 #N 前面（#N 自动改成接着新的这条）
    --new-feature "一句话说明"   --node 里的功能还不存在时，连功能一起新建
    --needs "功能A、功能B"       新功能依赖哪些已有功能（和 --new-feature 一起用）
    --name "短名"               文件名和工作区名用它，四到八个字，不带标点
    --said "用户原话"            有的话带上
  新加的都是「待审核」，用户在 Glint 里通过后才能开工。
  只加确实要单独交接的事，不要把你自己的小步骤拆成待办。
  不要自己去改 ~/.glint/backlog/ 里的文件头：node 写错一个字，待办就会掉进「未归类」。

本阶段做完，交接前按顺序做三件事
  1. 写阶段小结。用户靠它验收，下一阶段的 Agent 靠它了解现状：
       glint todo report N --file 小结.md
     写四样：做成了什么（用户能看到的变化）、代码在哪（关键文件）、
     没做完或有意留到后面的、怎么验证的。十行以内，写事实，不写过程。
  2. 把下一阶段的提示词按实际情况重写。原来那份是开工前猜着写的，
     现在你知道真实的代码结构、踩过的坑、改过的方案：
       glint map --feature "功能名"                  找到下一阶段的编号
       glint todo prompt 下一阶段编号 --file 新提示词.md
     写：这一阶段要做什么、为什么、前面已经做成了什么（文件路径）、要注意的坑。
     用用户的口吻，不规定怎么实现。
  3. 告诉用户：#N 的小结已写好（面板显示「Agent 说做完」），请在 Glint 里验收后点「完成」；下一阶段 #M 的提示词已更新。

双终端开工（只给负责人看）
  用户点「双终端开工」时，右边是 Claude（负责人），左边窗格实时显示 Codex 的输出。负责人的提示词由 Glint 写好。
  负责人不写代码，额外用三条命令：
    glint todo criteria N --file 标准.md   写待办的「验收标准」一节：编译命令、要跑的测试、哪些行为要对
    glint pair run N --file 任务.md         把任务交给 Codex（codex exec，不等批准），做完打印它的最终答复；
                                           再次运行接着同一个 Codex 会话，用来返工。用 Bash 后台跑，跑完会通知
    glint todo done N                      验收通过、提交之后标完成，文件头记一行 closed_by: claude
  todo done 只对 mode: pair、进行中、已经写过阶段小结（todo report）的那一条有效，其余一律拒绝。
  标完成后工作区还开着，任务就没结束：用户在负责人终端里追加的要求照样 glint pair run N 交给同一个
  Codex 会话，验收后 glint todo report N 补小结（追加在原小结后面，状态不变）。不新建待办。
  它只给双终端的负责人用：Codex、普通开工的 Agent 都不能用它。
  验收通过就提交（只提交这条任务改的文件，不推送）；来回三轮还不合格，或碰到要用户拿主意的事：
  不提交、不标完成，只 report 写清卡在哪，交给用户。

规矩
  - 你不能把待办标成完成，也不改别的待办的状态：验收是用户的事（双终端的负责人除外，见上一节）。
  - 项目里另有任务档案（docs/tasks/*.md）的，详细过程照常记在档案里。
    阶段的状态和交接提示词以待办为准，提示词里写上档案路径即可，不要两边各写一套。
  - --file - 表示从标准输入读。临时文件写在系统临时目录，不要留在项目里。
  - 命令报 External control / 外部控制时，告诉用户去 Glint 设置 → 终端 → 外部控制里打开，
    不要绕过去直接改文件。
"""

private struct CLIError: Error {
    let message: String
    let code: Int32
    init(_ message: String, code: Int32 = 1) { self.message = message; self.code = code }
}

private struct Invocation {
    var socketPath: String
    var request: [String: Any]
    var plainText = false
}

private func parseSocketOptions(_ args: inout ArraySlice<String>) throws -> String {
    var socketPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".glint/run/control.sock").path
    var selectedSocket = false
    while let first = args.first, first.hasPrefix("--"), first != "--help" {
        args.removeFirst()
        guard !selectedSocket else { throw CLIError("Choose only one socket / 只能指定一个 socket", code: 2) }
        selectedSocket = true
        switch first {
        case "--debug":
            socketPath = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".glint/run/control-debug.sock").path
        case "--socket":
            guard let value = args.first, !value.isEmpty else {
                throw CLIError("--socket requires a path / 需要路径", code: 2)
            }
            socketPath = (value as NSString).expandingTildeInPath
            args.removeFirst()
        default: throw CLIError("Unknown option / 未知选项: \(first)", code: 2)
        }
    }
    return socketPath
}

private func absolutePath(_ value: String) -> String {
    let expanded = (value as NSString).expandingTildeInPath
    return expanded.hasPrefix("/") ? expanded
        : URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).path
}

/// `--name value` pairs → request keys. `--file` is read here (`-` = stdin)
/// and sent as `text`; `numeric` options must be to-do numbers.
private func mapOptions(_ args: inout ArraySlice<String>, keys: [String: String],
                        numeric: Set<String> = [], into request: inout [String: Any]) throws {
    var seen = Set<String>()
    while let option = args.first {
        args.removeFirst()
        guard seen.insert(option).inserted else { throw CLIError("Repeated option / 重复选项: \(option)", code: 2) }
        guard let value = args.first, !value.isEmpty else {
            throw CLIError("\(option) requires a value / 需要参数值", code: 2)
        }
        args.removeFirst()
        if option == "--file", keys["--file"] != nil {
            let data: Data
            if value == "-" {
                data = FileHandle.standardInput.readDataToEndOfFile()
            } else {
                guard let read = FileManager.default.contents(atPath: absolutePath(value)) else {
                    throw CLIError("Cannot read file / 读不到文件: \(value)", code: 2)
                }
                data = read
            }
            request["text"] = String(decoding: data, as: UTF8.self)
            continue
        }
        guard let key = keys[option] else { throw CLIError("Unknown option / 未知选项: \(option)", code: 2) }
        if numeric.contains(option) {
            guard let number = Int(value.hasPrefix("#") ? String(value.dropFirst()) : value), number > 0 else {
                throw CLIError("\(option) requires a to-do number / 需要待办编号", code: 2)
            }
            request[key] = number
        } else {
            request[key] = key == "cwd" ? absolutePath(value) : value
        }
    }
}

private func todoNumber(_ args: inout ArraySlice<String>) throws -> Int {
    guard let first = args.first, let number = Int(first.hasPrefix("#") ? String(first.dropFirst()) : first),
          number > 0 else {
        throw CLIError("Expected a to-do number / 请给出待办编号", code: 2)
    }
    args.removeFirst()
    return number
}

private func parse(_ arguments: [String], socketPath: String) throws -> Invocation {
    var args = arguments[...]
    if args.first == "map" {
        args.removeFirst()
        var request: [String: Any] = ["cmd": "map-show", "cwd": FileManager.default.currentDirectoryPath]
        try mapOptions(&args, keys: ["--cwd": "cwd", "--project": "project", "--area": "area",
                                     "--feature": "feature"], into: &request)
        return Invocation(socketPath: socketPath, request: request, plainText: true)
    }
    if args.first == "todo" {
        args.removeFirst()
        guard let action = args.first else {
            throw CLIError("Expected todo show|add|prompt|report|criteria|done|help / 请输入 todo 子命令", code: 2)
        }
        args.removeFirst()
        var request: [String: Any] = [:]
        switch action {
        case "show", "done":
            request = ["cmd": "todo-\(action)", "number": try todoNumber(&args)]
            guard args.isEmpty else { throw CLIError("todo \(action) accepts only a number / 只接受编号", code: 2) }
        case "add":
            request = ["cmd": "todo-add", "cwd": FileManager.default.currentDirectoryPath]
            // The one flag without a value: also put it in the panel's inbox.
            if let i = args.firstIndex(of: "--inbox") {
                args.remove(at: i)
                request["inbox"] = true
            }
            // Also valueless: a deterministic to-do (mode: pair).
            if let i = args.firstIndex(of: "--pair") {
                args.remove(at: i)
                request["pair"] = true
            }
            try mapOptions(&args, keys: ["--title": "title", "--cwd": "cwd", "--node": "node",
                                         "--new-feature": "newFeature", "--needs": "needs",
                                         "--name": "name", "--after": "after",
                                         "--before": "before", "--said": "said", "--note": "note",
                                         "--file": "text"],
                           numeric: ["--after", "--before"], into: &request)
            guard request["title"] != nil else { throw CLIError("--title is required / 必须指定 --title", code: 2) }
        case "prompt", "report", "criteria":
            request = ["cmd": "todo-\(action)", "number": try todoNumber(&args)]
            try mapOptions(&args, keys: ["--file": "text"], into: &request)
        default:
            throw CLIError("Unknown todo command / 未知 todo 命令: \(action)", code: 2)
        }
        if action != "show", action != "done", request["text"] == nil {
            throw CLIError("--file is required (use --file - for stdin) / 必须指定 --file（--file - 从标准输入读）", code: 2)
        }
        return Invocation(socketPath: socketPath, request: request, plainText: true)
    }
    if Array(args) == ["panes", "list"] {
        return Invocation(socketPath: socketPath, request: ["cmd": "list"])
    }
    if args.first == "workspace", let action = args.dropFirst().first,
       ["pin", "reopen", "assistant"].contains(action) {
        guard args.count == 3, let value = args.last, let id = UUID(uuidString: value) else {
            throw CLIError("Expected workspace UUID from panes list / 请使用 panes list 返回的 workspace 标识", code: 2)
        }
        return Invocation(socketPath: socketPath, request: ["cmd": "workspace-\(action)", "workspace": id.uuidString])
    }
    if args.count >= 2, args.prefix(2).elementsEqual(["workspace", "new"]) {
        args.removeFirst(2)
        var request: [String: Any] = ["cmd": "workspace-new"]
        var seen = Set<String>()
        while let option = args.first {
            args.removeFirst()
            guard seen.insert(option).inserted else { throw CLIError("Repeated option / 重复选项: \(option)", code: 2) }
            guard let value = args.first, !value.isEmpty else {
                throw CLIError("\(option) requires a value / 需要参数值", code: 2)
            }
            args.removeFirst()
            switch option {
            case "--cwd":
                let expanded = (value as NSString).expandingTildeInPath
                request["cwd"] = expanded.hasPrefix("/") ? expanded
                    : URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).path
            case "--name": request["name"] = value
            default: throw CLIError("Unknown workspace option / 未知工作区选项: \(option)", code: 2)
            }
        }
        guard request["cwd"] != nil else { throw CLIError("--cwd is required / 必须指定 --cwd", code: 2) }
        return Invocation(socketPath: socketPath, request: request)
    }
    guard args.count >= 3, args.removeFirst() == "pane" else {
        throw CLIError("Expected a command; use glint --help / 请输入命令，使用 glint --help 查看用法", code: 2)
    }
    let command = args.removeFirst()
    let pane = args.removeFirst()
    let parts = pane.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil,
          UInt32(parts[1]) != nil else {
        throw CLIError("Invalid pane handle; use panes list / 窗格标识不合法，请先运行 panes list", code: 2)
    }
    var request: [String: Any] = ["pane": pane]
    var plainText = false
    switch command {
    case "read":
        request["cmd"] = "read-text"
        plainText = true
        var seen = Set<String>()
        while let option = args.first {
            args.removeFirst()
            guard seen.insert(option).inserted else { throw CLIError("Repeated option / 重复选项: \(option)", code: 2) }
            switch option {
            case "--scrollback": request["scrollback"] = true
            case "--json": plainText = false
            case "--max-lines":
                guard let value = args.first, let lines = Int(value), (1...10_000).contains(lines) else {
                    throw CLIError("--max-lines must be 1–10000 / 行数必须为 1–10000", code: 2)
                }
                args.removeFirst()
                request["maxLines"] = lines
            default: throw CLIError("Unknown read option / 未知读取选项: \(option)", code: 2)
            }
        }
    case "send":
        request["cmd"] = "send-text"
        var seen = Set<String>()
        while let option = args.first {
            args.removeFirst()
            guard seen.insert(option).inserted else { throw CLIError("Repeated option / 重复选项: \(option)", code: 2) }
            switch option {
            case "--text":
                guard let text = args.first else { throw CLIError("--text requires text / 需要文字", code: 2) }
                args.removeFirst()
                request["text"] = text
            case "--enter": request["enter"] = true
            default: throw CLIError("Unknown send option / 未知输入选项: \(option)", code: 2)
            }
        }
        guard request["text"] != nil else { throw CLIError("--text is required / 必须指定 --text", code: 2) }
    case "key":
        request["cmd"] = "send-key"
        let specials: Set<String> = ["enter", "return", "esc", "escape", "tab", "space", "up", "down", "left", "right"]
        guard !args.isEmpty, args.allSatisfy({ key in
            specials.contains(key) || (key.utf8.count == 1 && key.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
            })
        }) else { throw CLIError("Unknown or missing key; use --help / 按键为空或不支持，请查看 --help", code: 2) }
        request["keys"] = Array(args)
    case "focus":
        guard args.isEmpty else { throw CLIError("focus accepts only PANE / focus 只接受窗格标识", code: 2) }
        request["cmd"] = "focus"
    default: throw CLIError("Unknown pane command / 未知窗格命令: \(command)", code: 2)
    }
    return Invocation(socketPath: socketPath, request: request, plainText: plainText)
}

private func validateControlSocket(_ path: String) throws {
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath().path
    var parent = stat(), endpoint = stat()
    guard lstat(path, &endpoint) == 0 else {
        throw CLIError("Glint is unavailable or external control is off. Enable External control in Glint Settings. / Glint 未运行或外部控制已关闭，请在设置中开启。")
    }
    guard stat(directory, &parent) == 0, parent.st_uid == getuid(),
          parent.st_mode & S_IFMT == S_IFDIR, parent.st_mode & 0o077 == 0,
          endpoint.st_uid == getuid(), endpoint.st_mode & S_IFMT == S_IFSOCK,
          endpoint.st_mode & 0o077 == 0 else {
        throw CLIError("Unsafe control socket: use a private directory (0700) and socket (0600) owned by your user. / 控制 socket 不安全：目录须为 0700，socket 须为 0600，且均归当前用户所有。")
    }
}

private func readControlToken(socketPath: String) throws -> String {
    let path = URL(fileURLWithPath: socketPath).deletingPathExtension().appendingPathExtension("token").path
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw CLIError("Control token is unavailable or unsafe. Re-enable External control in Glint. / 控制令牌不可用或不安全，请重新开启外部控制。") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(),
          info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
          info.st_size > 0, info.st_size <= 4096 else {
        throw CLIError("Unsafe control token: use a regular file (0600) owned by your user. / 控制令牌不安全：须为归当前用户所有的 0600 普通文件。")
    }
    let token = String(decoding: file.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else { throw CLIError("Control token is empty / 控制令牌为空") }
    return token
}

private func transact(_ invocation: Invocation) throws -> [String: Any] {
    try validateControlSocket(invocation.socketPath)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw CLIError("Cannot create socket / 无法创建 socket") }
    defer { close(fd) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard invocation.socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
        throw CLIError("Socket path too long / socket 路径过长", code: 2)
    }
    invocation.socketPath.withCString { source in
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            _ = strlcpy(target.baseAddress!.assumingMemoryBound(to: CChar.self), source, target.count)
        }
    }
    var request = invocation.request
    if ["send-text", "send-key", "read-text", "workspace-new", "workspace-pin", "workspace-reopen",
        "workspace-assistant", "map-show", "todo-show", "todo-add",
        "todo-prompt", "todo-report", "todo-criteria", "todo-done"].contains(request["cmd"] as? String ?? "") {
        request["token"] = try readControlToken(socketPath: invocation.socketPath)
    }
    var payload = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
    guard payload.count <= 1 << 20 else {
        throw CLIError("request-too-large: encoded requests must not exceed 1 MiB / 编码后的请求不得超过 1 MiB", code: 2)
    }
    payload.append(0x0A)
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        throw CLIError("Glint is unavailable or external control is off. Open Glint and enable External control in Settings. / Glint 未运行或外部控制已关闭，请在设置中开启。")
    }
    try payload.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw CLIError("Control connection closed or timed out / 控制连接已关闭或超时") }
            offset += n
        }
    }
    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw CLIError("Control connection closed or timed out / 控制连接已关闭或超时") }
        let chunkStart = response.count
        response.append(buffer, count: n)
        // Earlier chunks contain no delimiter; scan only the bytes just received.
        if let newline = response[chunkStart...].firstIndex(of: 0x0A) {
            guard let object = try? JSONSerialization.jsonObject(with: response.prefix(upTo: newline)) as? [String: Any],
                  object["ok"] is Bool else { throw CLIError("Invalid Glint response / Glint 响应不合法") }
            return object
        }
        guard response.count <= 64 * 1024 * 1024 else { throw CLIError("Response too large / 响应过大") }
    }
}

// MARK: pair run

/// `glint pair run N`: the reviewer of a pair start (双终端开工) hands
/// Codex its task. Runs `codex exec` in the to-do's project with approvals
/// and the sandbox off (nobody is there to approve), writes everything
/// to the log the left pane shows, waits, then prints Codex's last
/// message. Later runs resume the same Codex session. Works on files the
/// app wrote at pair start under ~/.glint/backlog/runs/ (`PairRun` in
/// Glint/Workspace/PairStart.swift): keep the names in step.
private enum PairRunCommand {
    static func run(_ arguments: ArraySlice<String>) throws -> Int32 {
        var args = arguments
        let number = try todoNumber(&args)
        var text: String?
        var fresh = false
        while let option = args.first {
            args.removeFirst()
            switch option {
            case "--new": fresh = true
            case "--file", "--text":
                guard text == nil else { throw CLIError("Give the task once / 只能给一次任务", code: 2) }
                guard let value = args.first else { throw CLIError("\(option) requires a value / 需要参数值", code: 2) }
                args.removeFirst()
                if option == "--text" {
                    text = value
                } else if value == "-" {
                    text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                } else {
                    guard let data = FileManager.default.contents(atPath: absolutePath(value)) else {
                        throw CLIError("Cannot read file / 读不到文件: \(value)", code: 2)
                    }
                    text = String(decoding: data, as: UTF8.self)
                }
            default: throw CLIError("Unknown option / 未知选项: \(option)", code: 2)
            }
        }
        guard let task = text?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else {
            throw CLIError("Give the task with --file FILE (- for stdin) or --text TEXT / 用 --file 或 --text 给出任务", code: 2)
        }

        let fm = FileManager.default
        let runs = fm.homeDirectoryForCurrentUser.appendingPathComponent(".glint/backlog/runs", isDirectory: true)
        let spec = runs.appendingPathComponent("\(number).json")
        guard let data = fm.contents(atPath: spec.path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let project = object["project"] as? String else {
            throw CLIError("#\(number) wasn't started with Pair Start (or Glint is too old). / #\(number) 不是双终端开工的待办（或 Glint 版本太旧）。")
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError("Project folder not found / 项目目录不存在: \(project)")
        }
        // Picked when the pair was started (hover menu on 双终端开工).
        let model = (object["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let provider: TaskProviderBinding?
        if let value = object["provider"] {
            guard let data = try? JSONSerialization.data(withJSONObject: value),
                  let binding = try? JSONDecoder().decode(TaskProviderBinding.self, from: data),
                  binding.app == .codex else { throw TaskProviderError.invalidBinding }
            provider = binding
        } else { provider = nil }

        // One run at a time per to-do.
        let lockPath = runs.appendingPathComponent("\(number).lock").path
        let lock = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw CLIError("Codex is still working on #\(number); wait for that run to finish. / #\(number) 的上一轮还没跑完，等它结束。")
        }
        defer { flock(lock, LOCK_UN); close(lock) }

        let sessionFile = runs.appendingPathComponent("\(number).session")
        let roundFile = runs.appendingPathComponent("\(number).round")
        let lastFile = runs.appendingPathComponent("\(number).last.md")
        let logFile = runs.appendingPathComponent("\(number).log")
        if fresh { try? fm.removeItem(at: sessionFile) }
        let session = fm.contents(atPath: sessionFile.path)
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let round = (session == nil ? 0 : (fm.contents(atPath: roundFile.path)
            .flatMap { Int(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0)) + 1
        try? Data(String(round).utf8).write(to: roundFile, options: .atomic)
        try? fm.removeItem(at: lastFile)

        if !fm.fileExists(atPath: logFile.path) { fm.createFile(atPath: logFile.path, contents: nil) }
        guard let log = FileHandle(forWritingAtPath: logFile.path) else {
            throw CLIError("Cannot write the log / 写不了日志: \(logFile.path)")
        }
        defer { try? log.close() }
        log.seekToEndOfFile()
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let modelNote = model.map { " · \($0)" } ?? ""
        log.write(Data("\n━━━━ 第 \(round) 轮 · \(stamp)\(modelNote) ━━━━\n\(task)\n━━━━━━━━━━━━━━━━━━━━\n".utf8))

        var codexArgs = ["codex", "exec"]
        if session != nil { codexArgs.append("resume") }
        codexArgs += ["--json", "--dangerously-bypass-approvals-and-sandbox", "--skip-git-repo-check",
                      "-o", lastFile.path]
        if let model { codexArgs += ["--model", model] }
        if let session { codexArgs.append(session) } else { codexArgs += ["-C", project] }
        codexArgs.append("-")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.currentDirectoryURL = URL(fileURLWithPath: project, isDirectory: true)
        // Codex's hooks would report as the pane the reviewer runs in.
        let env = TaskProviderLaunch.pairEnvironment(ProcessInfo.processInfo.environment)
        let plan = try TaskProviderLaunch.prepare(binding: provider, executable: "codex",
                                                   arguments: Array(codexArgs.dropFirst()), inherited: env,
                                                   helper: ProviderCommand.executablePath)
        process.arguments = [plan.executable] + plan.arguments
        process.environment = plan.environment
        let input = Pipe()
        process.standardInput = input
        let output = Pipe()
        let statusFile = runs.appendingPathComponent("\(number).status.json")
        process.standardOutput = output
        process.standardError = log
        do { try process.run() } catch {
            PairRunStatus(phase: .failed, round: round, error: PairRunStatus.summary(error.localizedDescription),
                          endedAt: Date(), endReason: "launch").write(to: statusFile)
            throw CLIError("Cannot start codex; is it on PATH? / 启动不了 codex，PATH 里有吗？ \(error.localizedDescription)")
        }
        // Drain stdout concurrently with stdin and waitUntilExit. Only the reader
        // touches the event stream; join it before publishing the final snapshot.
        let recorder = PairRunRecorder(round: round, pid: process.processIdentifier, log: log,
                                       statusFile: statusFile, sessionFile: session == nil ? sessionFile : nil)
        let reader = DispatchQueue(label: "glint.pair.stdout")
        reader.async { recorder.drain(output.fileHandleForReading) }
        try? input.fileHandleForWriting.write(contentsOf: Data(task.utf8))
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        let status = process.terminationStatus
        reader.sync { recorder.finish(code: status, signalled: process.terminationReason == .uncaughtSignal) }
        log.write(Data("\n━━━━ 第 \(round) 轮结束 · 退出码 \(status) ━━━━\n".utf8))

        let last = fm.contents(atPath: lastFile.path).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var out = "Codex 第 \(round) 轮结束（退出码 \(status)）。\n"
        if last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "没有拿到最终答复。日志最后几十行：\n" + tail(of: logFile, lines: 40)
        } else {
            out += "Codex 的最终答复：\n" + last
        }
        out += "\n完整过程：tail -n 200 \(logFile.path)\n"
        FileHandle.standardOutput.write(Data(out.utf8))
        return status == 0 ? 0 : 1
    }

    static func tail(of file: URL, lines: Int) -> String {
        guard let data = FileManager.default.contents(atPath: file.path) else { return "" }
        let all = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return all.suffix(lines).joined(separator: "\n")
    }
}

private func run() throws {
    var remaining = CommandLine.arguments.dropFirst()
    let socketPath = try parseSocketOptions(&remaining)
    let args = Array(remaining)
    let helpPrefixes = [[], ["panes"], ["pane"], ["pane", "read"], ["pane", "send"],
                        ["pane", "key"], ["pane", "focus"], ["workspace"], ["workspace", "new"],
                        ["install"], ["uninstall"], ["map"], ["todo"], ["pair"], ["pair", "run"]]
    if args.isEmpty || args == ["help"]
        || (args.last == "--help" && helpPrefixes.contains(Array(args.dropLast()))) {
        print(help)
        return
    }
    if args == ["todo", "help"] {
        print(todoGuide)
        return
    }
    if args.first == "provider" {
        do { try ProviderCommand.run(Array(args.dropFirst())) }
        catch let error as TaskProviderError { throw CLIError(error.cliDescription) }
        catch { throw CLIError("Provider launch failed. Check the provider configuration. / 中转站启动失败，请检查中转站配置。") }
        return
    }
    if args.first == "commit" {
        do {
            let code = try CommitCommand.run(Array(args.dropFirst()))
            if code != 0 { exit(code) }
        }
        catch let error as CommitCommandError { throw CLIError(error.message, code: error.code) }
        catch let error as TaskProviderError { throw CLIError(error.cliDescription) }
        return
    }
    if args.first == "pair" {
        guard args.count >= 2, args[1] == "run" else { throw CLIError("Expected pair run / 请输入 pair run", code: 2) }
        let code = try PairRunCommand.run(args.dropFirst(2))
        if code != 0 { exit(code) }
        return
    }
    if args.first == "install" || args.first == "uninstall" {
        let directory: URL
        if args.count == 1 {
            directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        } else if args.count == 3, args[1] == "--directory" {
            directory = URL(fileURLWithPath: (args[2] as NSString).expandingTildeInPath, isDirectory: true)
        } else { throw CLIError("Usage / 用法: glint install|uninstall [--directory DIR]", code: 2) }
        // Bundle.main refers to the enclosing GUI app when this helper lives
        // in Contents/Helpers. dyld identifies the actual CLI, including PATH links.
        var pathSize: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &pathSize)
        var pathBuffer = [CChar](repeating: 0, count: Int(pathSize))
        guard _NSGetExecutablePath(&pathBuffer, &pathSize) == 0 else {
            throw CLIError("Cannot locate CLI executable / 无法定位 CLI 可执行文件")
        }
        let executable = URL(fileURLWithPath: String(cString: pathBuffer)).resolvingSymlinksInPath()
        if args.first == "uninstall" {
            try CLIInstallation.uninstall(executable: executable, directory: directory)
            print("CLI link removed / CLI 命令链接已移除: \(directory.appendingPathComponent("glint").path)")
        } else {
            let installed = try CLIInstallation.install(executable: executable, directory: directory)
            print("Installed / 已安装: \(installed.path)\nAdd its directory to PATH if needed / 必要时将该目录加入 PATH")
        }
        return
    }
    let invocation = try parse(args, socketPath: socketPath)
    let response = try transact(invocation)
    guard response["ok"] as? Bool == true else {
        // Never echo requests or token values in errors.
        let error = response["error"] as? String ?? "unknown-error"
        if error == "pane-requires-local-open" {
            throw CLIError("Open this terminal in Glint first (or explicitly use pane focus PANE), then retry. Pending history, startup and agent restoration require a local view. / 请先在 Glint 中打开此终端（或明确使用 pane focus PANE），再重试；待恢复历史、待启动和 agent 恢复命令须先在本地视图中处理。")
        }
        if error == "map-rejected", let message = response["message"] as? String {
            throw CLIError(message)
        }
        if error == "unknown-cmd" {
            throw CLIError("This Glint is too old for the command; update Glint. / 这个版本的 Glint 还不支持这条命令，请更新 Glint。")
        }
        if error == "assistant-exists" {
            throw CLIError("A different local Assistant already exists / 已有其他本机秘书，请先核对 panes list")
        }
        if error == "assistant-is-bot" {
            throw CLIError("A bot cannot be the local Assistant / 机器人不能设为本机秘书")
        }
        if error == "workspace-parked" {
            throw CLIError("Unpark the linked to-do first / 请先在待办中取消搁置")
        }
        if error == "invalid-path" {
            throw CLIError("Directory does not exist / 目录不存在: \(invocation.request["cwd"] as? String ?? "")")
        }
        throw CLIError("Glint rejected the command / Glint 拒绝命令: \(error)")
    }
    if invocation.plainText {
        guard let text = response["text"] as? String else { throw CLIError("Missing terminal text / 响应缺少终端文字") }
        FileHandle.standardOutput.write(Data(text.utf8))
        if !text.isEmpty && !text.hasSuffix("\n") { FileHandle.standardOutput.write(Data([0x0A])) }
    } else {
        var output = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys, .withoutEscapingSlashes])
        output.append(0x0A)
        FileHandle.standardOutput.write(output)
    }
}

do { try run() }
catch let error as CLIError {
    FileHandle.standardError.write(Data((error.message + "\n").utf8))
    exit(error.code)
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
