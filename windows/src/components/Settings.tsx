import { useEffect, useMemo, useState } from "react";
import { allThemes, type Theme } from "../lib/themes";
import { ipc } from "../lib/ipc";
import { useStore, type ImagePasteMode, type ShellChoice } from "../store";
import { shortcutList } from "../shortcuts";
import { useUpdater } from "../updater";
import { hookStateLabel } from "./Sidebar";

const SHELL_NAMES: Record<ShellChoice, string> = {
  auto: "自动（优先 PowerShell 7）",
  pwsh: "PowerShell 7",
  powershell: "Windows PowerShell",
  cmd: "命令提示符 cmd",
  gitbash: "Git Bash",
};

function Swatch({ t }: { t: Theme }) {
  return (
    <span className="swatch" style={{ background: t.bg }}>
      {[1, 2, 3, 4, 5, 6].map((i) => (
        <i key={i} style={{ background: t.palette[i] }} />
      ))}
    </span>
  );
}

function ThemePicker() {
  const themeId = useStore((s) => s.settings.themeId);
  const setSettings = useStore((s) => s.setSettings);
  const [q, setQ] = useState("");
  const [kind, setKind] = useState<"all" | "dark" | "light">("all");
  const list = useMemo(() => {
    const query = q.trim().toLowerCase();
    return allThemes().filter(
      (t) => (kind === "all" || (kind === "dark") === t.dark) && (!query || t.name.toLowerCase().includes(query)),
    );
  }, [q, kind]);
  return (
    <div className="theme-picker">
      <div className="row">
        <input placeholder={`搜索 ${allThemes().length} 套配色`} value={q} onChange={(e) => setQ(e.target.value)} />
        <select value={kind} onChange={(e) => setKind(e.target.value as typeof kind)}>
          <option value="all">全部</option>
          <option value="dark">深色</option>
          <option value="light">浅色</option>
        </select>
      </div>
      <div className="theme-list">
        {list.map((t) => (
          <button key={t.id} className={"theme-item" + (t.id === themeId ? " active" : "")} onClick={() => setSettings({ themeId: t.id })}>
            <Swatch t={t} />
            <span>{t.name}</span>
          </button>
        ))}
      </div>
    </div>
  );
}

function Hooks() {
  const hooks = useStore((s) => s.hookStatus);
  const refresh = useStore((s) => s.refreshHooks);
  const autoInstall = useStore((s) => s.settings.autoInstallHooks);
  const setSettings = useStore((s) => s.setSettings);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => void refresh(), [refresh]);
  const act = async (fn: () => Promise<unknown>) => {
    setError(null);
    try {
      await fn();
    } catch (e) {
      setError(String(e));
    }
    await refresh();
  };
  return (
    <div className="hooks">
      {hooks.map((h) => (
        <div key={h.agent} className="hook-row">
          <span className={"dot " + (h.state === "installed" ? "dot-done" : h.state === "absent" ? "dot-idle" : "dot-ask")} />
          <span className="hook-name">{h.agent === "claude" ? "Claude Code" : "Codex"}</span>
          <span className="hook-state">{hookStateLabel[h.state]}</span>
          <span className="spacer" />
          {h.state !== "installed" && h.state !== "absent" && (
            <button onClick={() => void act(() => ipc.hooksInstall(h.agent))}>安装</button>
          )}
          {h.state === "installed" && <button onClick={() => void act(() => ipc.hooksUninstall(h.agent))}>卸载</button>}
          <button className="link" title={h.configPath} onClick={() => void ipc.revealPath(h.configPath)}>
            配置文件
          </button>
        </div>
      ))}
      <label className="check">
        <input type="checkbox" checked={autoInstall} onChange={(e) => setSettings({ autoInstallHooks: e.target.checked })} />
        启动时自动安装 / 更新 hook（侧边栏状态点依赖它）
      </label>
      {error && <div className="error">{error}</div>}
    </div>
  );
}

function About() {
  const env = useStore((s) => s.env);
  const { checking, available, version, installing, progress, error, check, install } = useUpdater();
  return (
    <div className="about">
      <div>当前版本 {env?.version}</div>
      <div className="row">
        <button disabled={checking} onClick={() => void check(true)}>
          {checking ? "检查中…" : "检查更新"}
        </button>
        {available && (
          <button className="primary" disabled={installing} onClick={() => void install()}>
            {installing ? `正在更新${progress !== null ? ` ${Math.round(progress * 100)}%` : "…"}` : `安装 ${version} 并重启`}
          </button>
        )}
        {!available && !checking && <span className="muted">已是最新</span>}
      </div>
      {error && <div className="error">{error}</div>}
    </div>
  );
}

export function SettingsDialog() {
  const settings = useStore((s) => s.settings);
  const env = useStore((s) => s.env);
  const setSettings = useStore((s) => s.setSettings);
  const close = () => useStore.getState().setSettingsOpen(false);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") close();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);
  const shellAvailable = (k: string) => k === "auto" || (env?.shells.find(([n]) => n === k)?.[1] ?? false);

  return (
    <div className="modal-mask" onMouseDown={close}>
      <div className="modal settings" onMouseDown={(e) => e.stopPropagation()} tabIndex={-1}>
        <div className="settings-head">
          <h3>设置</h3>
          <button className="icon-btn" onClick={close}>
            ×
          </button>
        </div>
        <div className="settings-body">
          <section>
            <h4>配色</h4>
            <ThemePicker />
          </section>
          <section>
            <h4>终端</h4>
            <div className="field">
              <span>字号</span>
              <input
                type="number"
                min={9}
                max={32}
                value={settings.fontSize}
                onChange={(e) => setSettings({ fontSize: Math.max(9, Math.min(32, Number(e.target.value) || 14)) })}
              />
            </div>
            <div className="field">
              <span>Shell（新开的终端生效）</span>
              <select value={settings.shell} onChange={(e) => setSettings({ shell: e.target.value as ShellChoice })}>
                {(Object.keys(SHELL_NAMES) as ShellChoice[]).map((k) => (
                  <option key={k} value={k} disabled={!shellAvailable(k)}>
                    {SHELL_NAMES[k]}
                    {shellAvailable(k) ? "" : "（未安装）"}
                  </option>
                ))}
              </select>
            </div>
            <div className="field">
              <span>粘贴截图</span>
              <select value={settings.imagePaste} onChange={(e) => setSettings({ imagePaste: e.target.value as ImagePasteMode })}>
                <option value="path">存成图片再粘贴路径（推荐）</option>
                <option value="key">让 Claude Code / Codex 自己读剪贴板</option>
              </select>
            </div>
          </section>
          <section>
            <h4>重启后恢复 Agent</h4>
            <label className="check">
              <input type="checkbox" checked={settings.restoreAgents} onChange={(e) => setSettings({ restoreAgents: e.target.checked })} />
              重新打开 Glint 时，自动回到之前在跑的 Claude Code / Codex 会话（带原来的权限参数）
            </label>
            <label className="check">
              <input
                type="checkbox"
                disabled={!settings.restoreAgents}
                checked={settings.restoreSkipClaude}
                onChange={(e) => setSettings({ restoreSkipClaude: e.target.checked })}
              />
              Claude Code 恢复时总是跳过权限确认（--dangerously-skip-permissions）
            </label>
            <label className="check">
              <input
                type="checkbox"
                disabled={!settings.restoreAgents}
                checked={settings.restoreSkipCodex}
                onChange={(e) => setSettings({ restoreSkipCodex: e.target.checked })}
              />
              Codex 恢复时总是跳过权限确认（--dangerously-bypass-approvals-and-sandbox）
            </label>
          </section>
          <section>
            <h4>Agent hook</h4>
            <Hooks />
          </section>
          <section>
            <h4>快捷键</h4>
            <div className="shortcuts">
              {shortcutList.map(([k, v]) => (
                <div key={k} className="shortcut">
                  <kbd>{k}</kbd>
                  <span>{v}</span>
                </div>
              ))}
            </div>
          </section>
          <section>
            <h4>关于与更新</h4>
            <About />
          </section>
        </div>
      </div>
    </div>
  );
}
