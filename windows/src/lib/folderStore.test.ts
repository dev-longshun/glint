import { describe, expect, it } from "vitest";
import { abbreviate, isoNow, move, normalize, noteUsed, pin, recentShown, unpin, worthRemembering, type ShelfData } from "./folderStore";

const home = "C:\\Users\\boss";
const noise = ["C:\\Users\\boss\\.glint", "C:\\Users\\boss\\AppData\\Local\\Temp"];
const empty: ShelfData = { favorites: [], recent: [] };

describe("folder shelf", () => {
  it("normalizes Windows paths", () => {
    expect(normalize("C:/code/glint/")).toBe("C:\\code\\glint");
    expect(normalize("C:\\")).toBe("C:\\");
  });

  it("skips home, drive roots, Glint and temp folders", () => {
    expect(worthRemembering(home, home, noise)).toBe(false);
    expect(worthRemembering("C:\\", home, noise)).toBe(false);
    expect(worthRemembering("C:\\Users\\boss\\.glint\\backlog", home, noise)).toBe(false);
    expect(worthRemembering("C:\\Users\\boss\\AppData\\Local\\Temp\\x", home, noise)).toBe(false);
    expect(worthRemembering("C:\\code\\glint", home, noise)).toBe(true);
  });

  it("learns uses, most recent first, case-insensitively on Windows", () => {
    let d = noteUsed(empty, "C:\\code\\a", "2026-12-01T00:00:00Z", home, noise)!;
    d = noteUsed(d, "C:\\code\\b", "2026-12-02T00:00:00Z", home, noise)!;
    d = noteUsed(d, "c:\\CODE\\a", "2026-12-03T00:00:00Z", home, noise)!;
    expect(d.recent.map((r) => r.path)).toEqual(["C:\\code\\a", "C:\\code\\b"]);
    expect(d.recent[0].count).toBe(2);
    expect(noteUsed(d, home, "2026-12-04T00:00:00Z", home, noise)).toBeNull();
  });

  it("keeps favorites out of the recent list and orders them", () => {
    let d = noteUsed(empty, "C:\\code\\a", "2026-12-01T00:00:00Z", home, noise)!;
    d = pin(d, "C:\\code\\a");
    d = pin(d, "C:\\code\\b");
    expect(recentShown(d)).toEqual([]);
    expect(move(d, "C:\\code\\b", -1).favorites.map((f) => f.path)).toEqual(["C:\\code\\b", "C:\\code\\a"]);
    expect(unpin(d, "C:\\code\\a").favorites.length).toBe(1);
  });

  it("writes dates Swift's ISO 8601 decoder accepts", () => {
    expect(isoNow(new Date(Date.UTC(2026, 11, 7, 1, 2, 3, 456)))).toBe("2026-12-07T01:02:03Z");
  });

  it("abbreviates paths under home", () => {
    expect(abbreviate("C:\\Users\\boss\\code", home)).toBe("~\\code");
  });
});
