// Themes: the same catalog the Mac build ships (Glint/Resources/themes.json,
// 502 themes) plus the hand-tuned Glint Dark default. Chrome colors are
// derived from the terminal colors the same way as the Mac `GlintTheme`.
import type { ITheme } from "@xterm/xterm";
import catalog from "../assets/themes.json";

interface RawTheme {
  id: string;
  name: string;
  dark: boolean;
  bg: string;
  fg: string;
  cur: string;
  sb: string;
  sf: string;
  pal: string[];
}

export interface Theme {
  id: string;
  name: string;
  dark: boolean;
  bg: string;
  fg: string;
  cursor: string;
  selectionBg: string;
  selectionFg: string;
  palette: string[];
  accent: string;
  chrome?: Partial<Chrome>;
}

export interface Chrome {
  bgWindow: string;
  bgPane: string;
  bgSidebar: string;
  text1: string;
  text2: string;
  text3: string;
  accent: string;
  divider: string;
  border: string;
  hover: string;
}

const ghosttyDefaultPalette = [
  "#1D1F21", "#CC6666", "#B5BD68", "#F0C674", "#81A2BE", "#B294BB", "#8ABEB7", "#C5C8C6",
  "#666666", "#D54E53", "#B9CA4A", "#E7C547", "#7AA6DA", "#C397D8", "#70C0B1", "#EAEAEA",
];

export const DEFAULT_THEME_ID = "glint-dark";

const featured: Theme[] = [
  {
    id: "glint-dark",
    name: "Glint Dark",
    dark: true,
    bg: "#0B0A14",
    fg: "#ECEDF2",
    cursor: "#8C8CFF",
    selectionBg: "#8C8CFF",
    selectionFg: "#ECEDF2",
    palette: ghosttyDefaultPalette,
    accent: "#8C8CFF",
    chrome: {
      bgWindow: "#0A0B10",
      bgPane: "#0B0A14",
      bgSidebar: "#100E1A",
      text1: "#ECEDF2",
      text2: "#B7B9C8",
      text3: "#7E8290",
      divider: "rgba(255,255,255,0.06)",
      border: "rgba(255,255,255,0.08)",
    },
  },
  {
    id: "catppuccin-mocha",
    name: "Catppuccin Mocha",
    dark: true,
    bg: "#1E1E2E",
    fg: "#CDD6F4",
    cursor: "#F5E0DC",
    selectionBg: "#585B70",
    selectionFg: "#CDD6F4",
    palette: [
      "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
      "#585B70", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#A6ADC8",
    ],
    accent: "#89B4FA",
  },
];

const hex = (s: string) => (s.startsWith("#") ? s : `#${s}`);

function fromRaw(r: RawTheme): Theme {
  const palette = r.pal.map(hex);
  return {
    id: r.id,
    name: r.name,
    dark: r.dark,
    bg: hex(r.bg),
    fg: hex(r.fg),
    cursor: hex(r.cur),
    selectionBg: hex(r.sb),
    selectionFg: hex(r.sf),
    palette,
    accent: palette[4] ?? hex(r.fg),
  };
}

let all: Theme[] | null = null;

export function allThemes(): Theme[] {
  if (!all) {
    const seen = new Set(featured.map((t) => t.id));
    all = [...featured, ...(catalog as RawTheme[]).filter((t) => !seen.has(t.id)).map(fromRaw)];
  }
  return all;
}

export function themeById(id: string | undefined): Theme {
  return allThemes().find((t) => t.id === id) ?? featured[0];
}

// ── color math ──────────────────────────────────────────────

function rgb(c: string): [number, number, number] {
  const h = c.replace("#", "");
  const n = parseInt(h.length === 3 ? h.split("").map((x) => x + x).join("") : h.slice(0, 6), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

function toHex([r, g, b]: number[]): string {
  return "#" + [r, g, b].map((v) => Math.round(Math.max(0, Math.min(255, v))).toString(16).padStart(2, "0")).join("");
}

export function mix(a: string, b: string, t: number): string {
  const x = rgb(a);
  const y = rgb(b);
  return toHex(x.map((v, i) => v + (y[i] - v) * t));
}

export function withAlpha(c: string, alpha: number): string {
  const [r, g, b] = rgb(c);
  return `rgba(${r},${g},${b},${alpha})`;
}

export function chromeOf(t: Theme): Chrome {
  const lightChrome = "#FBFBFB";
  const derived: Chrome = {
    bgWindow: t.dark ? mix(t.bg, "#000000", 0.3) : lightChrome,
    bgPane: t.bg,
    bgSidebar: t.dark ? mix(t.bg, "#000000", 0.15) : "#F4F4F5",
    text1: t.fg,
    text2: mix(t.fg, t.bg, 0.25),
    text3: mix(t.fg, t.bg, 0.5),
    accent: t.accent,
    divider: t.dark ? "rgba(255,255,255,0.06)" : "rgba(0,0,0,0.08)",
    border: t.dark ? "rgba(255,255,255,0.09)" : "rgba(0,0,0,0.12)",
    hover: t.dark ? "rgba(255,255,255,0.06)" : "rgba(0,0,0,0.05)",
  };
  if (!t.dark) {
    derived.text1 = "#1F2328";
    derived.text2 = "#4B5260";
    derived.text3 = "#8A909C";
  }
  return { ...derived, ...t.chrome };
}

export function applyChrome(t: Theme): void {
  const c = chromeOf(t);
  const root = document.documentElement.style;
  root.setProperty("--bg-window", c.bgWindow);
  root.setProperty("--bg-pane", c.bgPane);
  root.setProperty("--bg-sidebar", c.bgSidebar);
  root.setProperty("--text-1", c.text1);
  root.setProperty("--text-2", c.text2);
  root.setProperty("--text-3", c.text3);
  root.setProperty("--accent", c.accent);
  root.setProperty("--accent-soft", withAlpha(c.accent, 0.16));
  root.setProperty("--divider", c.divider);
  root.setProperty("--border", c.border);
  root.setProperty("--hover", c.hover);
  root.setProperty("--ansi-red", t.palette[1] ?? "#e06c75");
  root.setProperty("--ansi-green", t.palette[2] ?? "#98c379");
  root.setProperty("--ansi-yellow", t.palette[3] ?? "#e5c07b");
  root.setProperty("--ansi-blue", t.palette[4] ?? "#61afef");
  root.setProperty("--ansi-magenta", t.palette[5] ?? "#c678dd");
  root.setProperty("--ansi-cyan", t.palette[6] ?? "#56b6c2");
  root.setProperty("color-scheme", t.dark ? "dark" : "light");
  document.documentElement.dataset.theme = t.dark ? "dark" : "light";
}

export function xtermTheme(t: Theme): ITheme {
  const p = t.palette;
  return {
    background: t.bg,
    foreground: t.fg,
    cursor: t.cursor,
    cursorAccent: t.bg,
    selectionBackground: withAlpha(t.selectionBg, 0.35),
    selectionInactiveBackground: withAlpha(t.selectionBg, 0.2),
    black: p[0],
    red: p[1],
    green: p[2],
    yellow: p[3],
    blue: p[4],
    magenta: p[5],
    cyan: p[6],
    white: p[7],
    brightBlack: p[8],
    brightRed: p[9],
    brightGreen: p[10],
    brightYellow: p[11],
    brightBlue: p[12],
    brightMagenta: p[13],
    brightCyan: p[14],
    brightWhite: p[15],
  };
}
