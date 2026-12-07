import { describe, expect, it } from "vitest";
import { parseOsc7, parseOsc9 } from "./shellCwd";

describe("shell cwd", () => {
  it("reads OSC 9;9 with or without quotes", () => {
    expect(parseOsc9('9;"C:\\Users\\a b"')).toBe("C:\\Users\\a b");
    expect(parseOsc9("9;C:\\x")).toBe("C:\\x");
    expect(parseOsc9("4;1;50")).toBeNull();
    expect(parseOsc9("9;")).toBeNull();
  });

  it("maps Git Bash OSC 7 paths to Windows paths", () => {
    expect(parseOsc7("file://PC/c/Users/a%20b/proj", true)).toBe("C:\\Users\\a b\\proj");
    expect(parseOsc7("file://PC/d", true)).toBe("D:\\");
    expect(parseOsc7("file://PC/C:/work", true)).toBe("C:\\work");
    expect(parseOsc7("file://PC/tmp", true)).toBeNull();
    expect(parseOsc7("file:///Users/a/x", false)).toBe("/Users/a/x");
    expect(parseOsc7("nonsense", false)).toBeNull();
  });
});
