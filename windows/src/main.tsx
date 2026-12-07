import React from "react";
import ReactDOM from "react-dom/client";
import "@xterm/xterm/css/xterm.css";
import "@fontsource/jetbrains-mono/400.css";
import "@fontsource/jetbrains-mono/700.css";
import "lxgw-wenkai-webfont/lxgwwenkaimono-regular.css";
import "./styles/app.css";
import { App } from "./App";
import { ipc } from "./lib/ipc";
import { useStore } from "./store";
import { useFolders } from "./lib/folderStore";
import { useBacklog } from "./lib/backlogStore";
import { applyChrome, themeById } from "./lib/themes";
import { startUpdateChecks } from "./updater";

async function boot() {
  const env = await ipc.environment();
  useBacklog.getState().configure(env.glintDir, env.home);
  await useFolders.getState().load(env.glintDir, env.home);
  await useStore.getState().init(env);
  applyChrome(themeById(useStore.getState().settings.themeId));
  // xterm measures the cell size from the font when it opens; wait for the
  // Latin font so the first terminal isn't measured with a fallback.
  const size = useStore.getState().settings.fontSize;
  await Promise.race([
    Promise.all([document.fonts.load(`${size}px "JetBrains Mono"`), document.fonts.load(`${size}px "LXGW WenKai Mono"`, "中")]),
    new Promise((r) => setTimeout(r, 1500)),
  ]).catch(() => {});
  ReactDOM.createRoot(document.getElementById("root")!).render(
    <React.StrictMode>
      <App />
    </React.StrictMode>,
  );
  void useStore.getState().refreshHooks(useStore.getState().settings.autoInstallHooks);
  startUpdateChecks();
}

// No browser context menu or reload shortcuts in the app.
window.addEventListener("contextmenu", (e) => {
  const t = e.target as HTMLElement;
  if (!(t.tagName === "INPUT" || t.tagName === "TEXTAREA")) e.preventDefault();
});
window.addEventListener("keydown", (e) => {
  if (e.key === "F5" || (e.ctrlKey && e.code === "KeyR" && !(e.target as HTMLElement)?.closest?.(".xterm"))) e.preventDefault();
});

void boot();
