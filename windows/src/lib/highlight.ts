// Syntax highlighting for the review window: highlight.js over the whole
// file (so block comments / multi-line strings colour correctly), then split
// the HTML back into lines, closing and reopening spans at each line break.
import hljs from "highlight.js/lib/core";
import bash from "highlight.js/lib/languages/bash";
import c from "highlight.js/lib/languages/c";
import cpp from "highlight.js/lib/languages/cpp";
import csharp from "highlight.js/lib/languages/csharp";
import css from "highlight.js/lib/languages/css";
import dockerfile from "highlight.js/lib/languages/dockerfile";
import go from "highlight.js/lib/languages/go";
import ini from "highlight.js/lib/languages/ini";
import java from "highlight.js/lib/languages/java";
import javascript from "highlight.js/lib/languages/javascript";
import json from "highlight.js/lib/languages/json";
import kotlin from "highlight.js/lib/languages/kotlin";
import lua from "highlight.js/lib/languages/lua";
import makefile from "highlight.js/lib/languages/makefile";
import markdown from "highlight.js/lib/languages/markdown";
import objectivec from "highlight.js/lib/languages/objectivec";
import php from "highlight.js/lib/languages/php";
import powershell from "highlight.js/lib/languages/powershell";
import python from "highlight.js/lib/languages/python";
import ruby from "highlight.js/lib/languages/ruby";
import rust from "highlight.js/lib/languages/rust";
import scss from "highlight.js/lib/languages/scss";
import sql from "highlight.js/lib/languages/sql";
import swift from "highlight.js/lib/languages/swift";
import typescript from "highlight.js/lib/languages/typescript";
import xml from "highlight.js/lib/languages/xml";
import yaml from "highlight.js/lib/languages/yaml";
import dos from "highlight.js/lib/languages/dos";

const LANGS = {
  bash, c, cpp, csharp, css, dockerfile, dos, go, ini, java, javascript, json, kotlin, lua, makefile,
  markdown, objectivec, php, powershell, python, ruby, rust, scss, sql, swift, typescript, xml, yaml,
};
for (const [name, def] of Object.entries(LANGS)) hljs.registerLanguage(name, def);

const BY_EXT: Record<string, keyof typeof LANGS> = {
  sh: "bash", bash: "bash", zsh: "bash",
  c: "c", h: "c",
  cc: "cpp", cpp: "cpp", cxx: "cpp", hpp: "cpp", hh: "cpp",
  cs: "csharp",
  css: "css", scss: "scss", less: "scss",
  go: "go",
  ini: "ini", toml: "ini", cfg: "ini", conf: "ini", properties: "ini", editorconfig: "ini", gitconfig: "ini",
  java: "java", kt: "kotlin", kts: "kotlin",
  js: "javascript", jsx: "javascript", mjs: "javascript", cjs: "javascript",
  ts: "typescript", tsx: "typescript", mts: "typescript", cts: "typescript",
  json: "json", jsonc: "json", json5: "json",
  lua: "lua",
  md: "markdown", markdown: "markdown", mdx: "markdown",
  m: "objectivec", mm: "objectivec",
  php: "php",
  ps1: "powershell", psm1: "powershell", psd1: "powershell",
  bat: "dos", cmd: "dos",
  py: "python", pyw: "python",
  rb: "ruby",
  rs: "rust",
  sql: "sql",
  swift: "swift",
  html: "xml", htm: "xml", xml: "xml", svg: "xml", vue: "xml", xaml: "xml", csproj: "xml", plist: "xml",
  yml: "yaml", yaml: "yaml",
};

const BY_NAME: Record<string, keyof typeof LANGS> = {
  dockerfile: "dockerfile",
  makefile: "makefile",
  gnumakefile: "makefile",
  ".bashrc": "bash",
  ".zshrc": "bash",
  ".gitignore": "bash",
};

/** highlight.js language for a file path, or null for plain text. */
export function languageFor(path: string): string | null {
  const name = path.split("/").pop()!.toLowerCase();
  if (BY_NAME[name]) return BY_NAME[name];
  const dot = name.lastIndexOf(".");
  if (dot < 0) return null;
  return BY_EXT[name.slice(dot + 1)] ?? null;
}

/** Past this, highlighting would stall the window; show plain text. */
const MAX_CHARS = 1_500_000;

export function escapeHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/** One HTML string per line of `lines`, highlighted as `language`. */
export function highlightLines(lines: string[], language: string | null): string[] {
  const source = lines.join("\n");
  if (!language || source.length > MAX_CHARS) return lines.map(escapeHtml);
  let html: string;
  try {
    html = hljs.highlight(source, { language, ignoreIllegals: true }).value;
  } catch {
    return lines.map(escapeHtml);
  }
  const out = splitHtmlLines(html);
  // Defensive: keep one entry per input line whatever the highlighter did.
  return out.length === lines.length ? out : lines.map(escapeHtml);
}

/** Split highlighted HTML at newlines so every line is self-contained markup. */
export function splitHtmlLines(html: string): string[] {
  const lines: string[] = [];
  const open: string[] = [];
  let cur = "";
  const token = /(<span[^>]*>)|(<\/span>)|(\n)|([^<\n]+|<)/g;
  let m: RegExpExecArray | null;
  while ((m = token.exec(html))) {
    if (m[1]) {
      open.push(m[1]);
      cur += m[1];
    } else if (m[2]) {
      open.pop();
      cur += m[2];
    } else if (m[3]) {
      lines.push(cur + "</span>".repeat(open.length));
      cur = open.join("");
    } else {
      cur += m[4];
    }
  }
  lines.push(cur);
  return lines;
}
