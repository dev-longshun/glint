import { describe, expect, it } from "vitest";
import { DEL, InputMirror, mirrorDiff } from "./inputMirror";

describe("mirrorDiff", () => {
  it("sends only new text", () => {
    expect(mirrorDiff("", "你好")).toBe("你好");
    expect(mirrorDiff("你好", "你好，世界")).toBe("，世界");
  });

  it("replaces a partial voice result with the final one", () => {
    // Voice typing first shows "今天天气", then corrects to "今天天气很好。"
    expect(mirrorDiff("今天天气", "今天天气很好。")).toBe("很好。");
    // …or rewrites the tail
    expect(mirrorDiff("今天添加", "今天天气")).toBe(DEL + DEL + "天气");
  });

  it("treats surrogate pairs as one character", () => {
    expect(mirrorDiff("a😀", "a")).toBe(DEL);
    expect(mirrorDiff("😀", "😃")).toBe(DEL + "😃");
  });

  it("is empty when nothing changed", () => {
    expect(mirrorDiff("abc", "abc")).toBe("");
  });
});

describe("InputMirror", () => {
  it("holds everything back while composing", () => {
    const m = new InputMirror();
    m.composing = true;
    expect(m.settle("ni")).toBe("");
    expect(m.settle("你")).toBe("");
    m.composing = false;
    expect(m.settle("你")).toBe("你");
  });

  it("is idempotent: settling twice sends once", () => {
    const m = new InputMirror();
    expect(m.settle("语音输入")).toBe("语音输入");
    expect(m.settle("语音输入")).toBe("");
  });

  it("starts fresh after reset", () => {
    const m = new InputMirror();
    m.settle("abc");
    m.reset();
    expect(m.settle("d")).toBe("d");
  });
});
