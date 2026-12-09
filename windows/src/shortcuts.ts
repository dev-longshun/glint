// App shortcuts. On Windows, Ctrl alone belongs to the terminal (Ctrl+C,
// Ctrl+R, Ctrl+V…), so app actions use Ctrl+Shift, function keys, or
// Ctrl+digit / Ctrl+Tab which terminal programs don't use.
// Matched on `code` (physical key) so they work with a Chinese IME on.
import { useStore, visiblePaneId } from "./store";
import { openNewWorkspace } from "./actions";
import { toggleReview } from "./gitWatch";

export const shortcutList: [string, string][] = [
  ["Ctrl+Shift+N", "新建工作区"],
  ["Ctrl+Shift+T", "新建终端标签"],
  ["Ctrl+Shift+D / Ctrl+Shift+E", "左右 / 上下分屏"],
  ["Ctrl+Shift+W", "关闭当前分屏（只剩一个时关标签）"],
  ["Alt+方向键", "在分屏之间切换"],
  ["Ctrl+Tab / Ctrl+Shift+Tab", "切换标签"],
  ["Ctrl+1 … Ctrl+9", "切换工作区"],
  ["F2", "重命名工作区"],
  ["Ctrl+Shift+B", "待办面板"],
  ["Ctrl+Shift+O", "文件夹面板"],
  ["Ctrl+Shift+G", "审阅改动（Git diff）"],
  ["Ctrl+Shift+I", "输入条（输入法出问题时用）"],
  ["Ctrl+V / 右键", "粘贴（截图、文件、文字）"],
  ["Ctrl+C（有选中时）/ Ctrl+Shift+C / 右键", "复制"],
  ["Ctrl+= / Ctrl+- / Ctrl+0", "字号"],
  ["Ctrl+,", "设置"],
];

export function handleAppShortcut(ev: KeyboardEvent): boolean {
  if (ev.type !== "keydown") return false;
  const s = useStore.getState();
  const ctrl = ev.ctrlKey || ev.metaKey;
  const shift = ev.shiftKey;
  const alt = ev.altKey;
  const code = ev.code;

  if (ctrl && shift && !alt) {
    switch (code) {
      case "KeyN":
        void openNewWorkspace();
        return true;
      case "KeyT":
        s.newTab();
        return true;
      case "KeyW": {
        const pane = visiblePaneId(s);
        if (pane) s.closePane(pane);
        return true;
      }
      case "KeyD":
        s.splitPane("row");
        return true;
      case "KeyE":
        s.splitPane("col");
        return true;
      case "KeyB":
        togglePanel("backlog");
        return true;
      case "KeyO":
        togglePanel("folders");
        return true;
      case "KeyG":
        void toggleReview();
        return true;
      case "KeyI": {
        const pane = visiblePaneId(s);
        if (pane) s.setInputBar(s.inputBarFor ? null : pane);
        return true;
      }
      case "Tab":
        s.cycleTab(-1);
        return true;
    }
  }
  if (ctrl && !shift && !alt) {
    if (code === "Tab") {
      s.cycleTab(1);
      return true;
    }
    const digit = /^Digit([1-9])$/.exec(code);
    if (digit) {
      s.selectByIndex(Number(digit[1]) - 1);
      return true;
    }
    if (code === "Equal" || code === "NumpadAdd") {
      s.setSettings({ fontSize: Math.min(32, s.settings.fontSize + 1) });
      return true;
    }
    if (code === "Minus" || code === "NumpadSubtract") {
      s.setSettings({ fontSize: Math.max(9, s.settings.fontSize - 1) });
      return true;
    }
    if (code === "Digit0" || code === "Numpad0") {
      s.setSettings({ fontSize: 14 });
      return true;
    }
    if (code === "Comma") {
      s.setSettingsOpen(true);
      return true;
    }
  }
  if (alt && !ctrl && !shift) {
    const dir = ({ ArrowLeft: "left", ArrowRight: "right", ArrowUp: "up", ArrowDown: "down" } as const)[
      code as "ArrowLeft" | "ArrowRight" | "ArrowUp" | "ArrowDown"
    ];
    // With a single pane Alt+arrows stay with the terminal program.
    if (dir) return s.moveFocus(dir);
  }
  if (!ctrl && !shift && !alt && code === "F2") {
    if (s.selectedId) s.setRenaming(s.selectedId);
    return true;
  }
  return false;
}

function togglePanel(tab: "backlog" | "folders") {
  const s = useStore.getState();
  const open = !(s.settings.rightPanelOpen && s.settings.rightPanelTab === tab);
  s.setSettings({ rightPanelOpen: open, rightPanelTab: tab });
}
