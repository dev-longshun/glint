import { describe, expect, it } from "vitest";
import { fileName, itemFrom, newDocument, parse, replacePrompt, setField, slug, unquote, workspaceName, yamlScalar } from "./backlog";

const sample = `---
id: 7
title: 修拖动 # 不是注释
project: ~/Desktop/glint
status: 待审核   # 秘书新记的都是待审核
created: 2026-12-01
started:
workspace:
images:
  - ~/a.png
---

## 原话

拖动的时候会跳

## 备注

随便

## 交接提示词

去修 BacklogPanel 的拖动
第二行
`;

describe("parse", () => {
  it("reads fields, comments, sections like the Mac build", () => {
    const p = parse(sample);
    expect(p.fields.title).toBe("修拖动 # 不是注释");
    expect(p.fields.status).toBe("待审核");
    expect(p.images).toEqual(["~/a.png"]);
    expect(p.original).toBe("拖动的时候会跳");
    expect(p.prompt).toBe("去修 BacklogPanel 的拖动\n第二行");
  });

  it("handles CRLF files written by Windows editors", () => {
    expect(parse(sample.replace(/\n/g, "\r\n")).fields.status).toBe("待审核");
  });

  it("unquotes YAML scalars", () => {
    expect(unquote('"a \\"b\\" c"')).toBe('a "b" c');
    expect(unquote("'it''s'")).toBe("it's");
  });
});

describe("item", () => {
  it("builds an item and expands ~", () => {
    const item = itemFrom("007-glint-修拖动.md", "C:\\Users\\a\\.glint\\backlog\\007-glint-修拖动.md", sample, "C:\\Users\\a");
    expect(item.number).toBe(7);
    expect(item.status).toBe("待审核");
    expect(item.project).toBe("C:\\Users\\a\\Desktop\\glint");
    expect(workspaceName(item)).toBe("glint-修拖动");
  });

  it("reports a file without front matter instead of failing", () => {
    const item = itemFrom("x.md", "x.md", "hello", "/h");
    expect(item.problem).toBeTruthy();
  });
});

describe("rewrite", () => {
  it("changes only the owned lines", () => {
    const out = setField(sample, "status", "进行中");
    expect(out).toContain("status: 进行中");
    expect(out).not.toContain("秘书新记的都是待审核");
    expect(out).toContain("title: 修拖动 # 不是注释");
    expect(setField(sample, "weight", "x")).toContain("weight: x\n---");
  });

  it("replaces the prompt section to the end of the file", () => {
    const out = replacePrompt(sample, "新的提示词");
    expect(parse(out).prompt).toBe("新的提示词");
    expect(parse(out).original).toBe("拖动的时候会跳");
  });
});

describe("new to-do", () => {
  it("names files like the Assistant does", () => {
    expect(fileName(8, "C:\\code\\glint", "修 拖动: 问题")).toBe("008-glint-修-拖动-问题.md");
    expect(slug("  a__b  ", 10)).toBe("a-b");
  });

  it("writes a document that parses back", () => {
    const doc = newDocument(8, "修拖动", "C:\\code\\glint", "细节", "2026-12-07");
    const item = itemFrom("008-glint-修拖动.md", "p", doc, "/h");
    expect(item.status).toBe("待办");
    expect(item.prompt).toBe("细节");
    expect(item.project).toBe("C:\\code\\glint");
  });

  it("quotes risky YAML", () => {
    expect(yamlScalar("a: b")).toBe('"a: b"');
    expect(yamlScalar("plain")).toBe("plain");
  });
});
