---
name: bug-patrol
description: 按问题或功能区巡查代码，记录发现并跨会话跟踪排查进度。
user-invocable: true
---

# Bug 巡查

记录位于 `00_debug-notes/bug-patrol/`，按 [功能区地图](references/area-map.md) 和 [会话模板](references/session-templates.md) 维护。

1. 读 `TRACKER.md`，只问进度时汇报现状，不改文件。开始巡查时按需初始化，记录 `git rev-parse --short HEAD` 作为基线。
2. 按问题排查：从触发点追踪执行路径，关注异常分支、异步时序、状态一致性、边界和最近改动。
3. 按功能区巡查：比较上次基线与 HEAD，标记有改动的已查区域。优先用户指定范围，否则从高风险未查项和需复查项开始。
4. 将证据、严重程度、已确认与待验证项写入 `sessions/YYYY-MM-DD_问题或区域.md`。更新 TRACKER 的区域状态、问题清单，追加会话索引，汇报主要发现。

只要求排查时不修复。已要求修复时按 `protocol-dev` 的 `debug-guide.md` 继续，验证后更新问题状态。
