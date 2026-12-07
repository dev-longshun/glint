// To-do files under ~/.glint/backlog — port of the Mac `BacklogDocument`
// (Glint/Workspace/Backlog.swift). Same file format, so the Assistant's rules
// and the Mac app read what Windows writes and vice versa. Pure text
// transforms; the panel does the I/O.

export const STATUSES = ["待审核", "进行中", "待办", "搁置", "完成"] as const;
export type BacklogStatus = (typeof STATUSES)[number];

export const PROMPT_HEADING = "## 交接提示词";
export const ORIGINAL_HEADING = "## 原话";
export const MANUAL_NOTE = "在 Glint 待办面板里手动添加，提示词就是我自己写的，不用改写。";

export interface BacklogItem {
  /** File name, e.g. `007-glint-修拖动.md`. */
  id: string;
  path: string;
  number: number | null;
  title: string;
  project: string | null;
  status: BacklogStatus;
  created: string | null;
  started: string | null;
  workspace: string | null;
  original: string;
  prompt: string;
  problem: string | null;
}

interface Parsed {
  fields: Record<string, string>;
  images: string[];
  original: string;
  prompt: string;
}

const COMMENTED_KEYS = new Set(["id", "weight", "status", "created", "started", "workspace", "images"]);

export function lines(text: string): string[] {
  return text.replace(/\r\n/g, "\n").split("\n");
}

function isBlank(s: string) {
  return s.trim().length === 0;
}

function frontmatterEnd(ls: string[]): number {
  if (ls[0]?.trim() !== "---") throw new Error("missing");
  for (let i = 1; i < ls.length; i++) if (ls[i].trim() === "---") return i;
  throw new Error("unterminated");
}

export function stripComment(value: string): string {
  const m = /(^|\s)#(\s.*|$)/.exec(value);
  return (m ? value.slice(0, m.index) : value).trim();
}

export function unquote(value: string): string {
  if (value.length < 2) return value;
  const first = value[0];
  const last = value[value.length - 1];
  if (!((first === '"' && last === '"') || (first === "'" && last === "'"))) return value;
  const inner = value.slice(1, -1);
  if (first === "'") return inner.replace(/''/g, "'");
  let out = "";
  let escaping = false;
  for (const ch of inner) {
    if (escaping) {
      out += ch === '"' || ch === "\\" ? ch : "\\" + ch;
      escaping = false;
    } else if (ch === "\\") {
      escaping = true;
    } else {
      out += ch;
    }
  }
  if (escaping) out += "\\";
  return out;
}

export function parse(text: string): Parsed {
  const ls = lines(text);
  const end = frontmatterEnd(ls);
  const out: Parsed = { fields: {}, images: [], original: "", prompt: "" };
  let currentKey: string | null = null;
  for (const line of ls.slice(1, end)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    if (/^\s/.test(line) || trimmed.startsWith("- ")) {
      if (currentKey === "images" && trimmed.startsWith("-")) {
        const v = unquote(stripComment(trimmed.slice(1)));
        if (v) out.images.push(v);
      }
      continue;
    }
    const colon = line.indexOf(":");
    if (colon < 0) continue;
    const key = line.slice(0, colon).trim();
    let value = line.slice(colon + 1);
    value = COMMENTED_KEYS.has(key) ? stripComment(value) : value.trim();
    out.fields[key] = unquote(value);
    currentKey = key;
  }
  let section: string | null = null;
  const original: string[] = [];
  const prompt: string[] = [];
  for (const line of ls.slice(end + 1)) {
    const trimmed = line.trim();
    if (section === PROMPT_HEADING) {
      prompt.push(line);
      continue;
    }
    if (trimmed.startsWith("## ")) {
      section = trimmed === PROMPT_HEADING ? PROMPT_HEADING : trimmed;
      continue;
    }
    if (section === ORIGINAL_HEADING) original.push(line);
  }
  out.original = original.join("\n").trim();
  out.prompt = prompt.join("\n").trim();
  return out;
}

/** Replace one frontmatter key's whole line, or add it before the closing `---`. */
export function setField(text: string, key: string, value: string): string {
  const ls = lines(text);
  const end = frontmatterEnd(ls);
  const newLine = value ? `${key}: ${value}` : `${key}:`;
  for (let i = 1; i < end; i++) {
    if (!/^\s/.test(ls[i]) && ls[i].startsWith(`${key}:`)) {
      ls[i] = newLine;
      return ls.join("\n");
    }
  }
  ls.splice(end, 0, newLine);
  return ls.join("\n");
}

export function replacePrompt(text: string, prompt: string): string {
  const ls = lines(text);
  const end = frontmatterEnd(ls);
  const body = prompt.trim();
  for (let i = end + 1; i < ls.length; i++) {
    if (ls[i].trim() === PROMPT_HEADING) return [...ls.slice(0, i + 1), "", body, ""].join("\n");
  }
  const head = [...ls];
  while (head.length && isBlank(head[head.length - 1])) head.pop();
  return [...head, "", PROMPT_HEADING, "", body, ""].join("\n");
}

function leadingNumber(name: string): number | null {
  const m = /^\d+/.exec(name);
  return m ? Number(m[0]) : null;
}

function expandTilde(p: string, home: string): string {
  if (p === "~") return home;
  if (p.startsWith("~/") || p.startsWith("~\\")) return home + p.slice(1).replace(/\//g, home.includes("\\") ? "\\" : "/");
  return p;
}

export function itemFrom(id: string, path: string, text: string, home: string): BacklogItem {
  const fileNumber = leadingNumber(id);
  const fallbackTitle = id.replace(/\.md$/i, "");
  const base: BacklogItem = {
    id,
    path,
    number: fileNumber,
    title: fallbackTitle,
    project: null,
    status: "待办",
    created: null,
    started: null,
    workspace: null,
    original: "",
    prompt: "",
    problem: null,
  };
  let p: Parsed;
  try {
    p = parse(text);
  } catch (e) {
    return {
      ...base,
      problem: (e as Error).message === "missing" ? "缺少开头的 --- 信息块" : "开头的信息块少了结尾的 ---",
    };
  }
  const f = (k: string) => (p.fields[k] ? p.fields[k] : null);
  const status = f("status");
  return {
    ...base,
    number: f("id") !== null && /^\d+$/.test(f("id")!) ? Number(f("id")) : fileNumber,
    title: f("title") ?? fallbackTitle,
    project: f("project") ? expandTilde(f("project")!, home) : null,
    status: status && (STATUSES as readonly string[]).includes(status) ? (status as BacklogStatus) : "待办",
    created: f("created"),
    started: f("started"),
    workspace: f("workspace"),
    original: p.original,
    prompt: p.prompt,
  };
}

/** `007-glint-修拖动` → `glint-修拖动`: the name of the workspace it opens. */
export function workspaceName(item: BacklogItem): string {
  const stem = item.id.replace(/\.md$/i, "");
  const trimmed = stem.replace(/^\d+/, "").replace(/^[-_]+/, "");
  return trimmed || item.title.slice(0, 30);
}

export function slug(text: string, limit: number): string {
  let out = "";
  for (const ch of text) {
    if (/[/\\:*?"<>|#`'\u0000-\u001f\u007f\n\r]/.test(ch)) continue;
    if (/\s/.test(ch) || ch === "_") {
      if (out && !out.endsWith("-")) out += "-";
    } else {
      out += ch;
    }
  }
  const trim = (s: string) => s.replace(/^[-.]+|[-.]+$/g, "");
  return trim(Array.from(trim(out)).slice(0, limit).join(""));
}

export function fileName(number: number, project: string, title: string): string {
  const projectPart = slug(project.split(/[\\/]/).filter(Boolean).pop() ?? "", 16);
  const titlePart = slug(title, 20);
  const parts = [projectPart, titlePart || "待办"].filter(Boolean);
  return String(number).padStart(3, "0") + "-" + parts.join("-") + ".md";
}

export function yamlScalar(value: string): string {
  const risky =
    value.includes(": ") || value.includes(" #") || value.endsWith(":") || (value.length > 0 && "\"'[]{}&*!|>%@`,#-?".includes(value[0]));
  if (!risky) return value;
  return '"' + value.replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"';
}

export function newDocument(number: number, title: string, project: string, text: string, created: string): string {
  const oneLine = title.split(/\r?\n/).join(" ").trim();
  const body = text.trim();
  const prompt = body || oneLine;
  return [
    "---",
    `id: ${number}`,
    `title: ${yamlScalar(oneLine)}`,
    `project: ${yamlScalar(project)}`,
    `status: 待办`,
    `created: ${created}`,
    "started:",
    "workspace:",
    "images:",
    "---",
    "",
    ORIGINAL_HEADING,
    "",
    prompt,
    "",
    "## 备注",
    "",
    MANUAL_NOTE,
    "",
    PROMPT_HEADING,
    "",
    prompt,
    "",
  ].join("\n");
}

export function dayString(d = new Date()): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export interface Limits {
  total: number; // 0 = no limit
}

export function parseLimits(text: string | null): Limits {
  try {
    const o = JSON.parse(text ?? "");
    if (typeof o?.total === "number") {
      const t = Math.trunc(o.total);
      return { total: t <= 0 ? 0 : Math.min(t, 6) };
    }
  } catch {
    /* default */
  }
  return { total: 2 };
}
