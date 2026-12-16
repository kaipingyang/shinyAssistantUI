// 0.5.8.9055: shared file tiles, list order and the file context menu (pure parts).
import { describe, expect, it } from "vitest";
import { entryTile, fileTile, TILE_KIND_COLORS } from "./file-preview";
import { compareEntries, formatListDate, formatTreeTime, fullTime, sortListEntries, type ListSort } from "./file-list";
import { fileMenuItems, isMenuKey, projectRelative, referenceText, type FileMenuTarget } from "./file-menu";

describe("file tiles", () => {
  it("labels by extension, with the new labels", () => {
    const label = (p: string) => fileTile(p).label;
    expect(label("app.R")).toBe("R");
    expect(label("report.Rmd")).toBe("RMD");
    expect(label("deck.qmd")).toBe("QMD");
    expect(label("model.rds")).toBe("RDS");
    expect(label("x.RData")).toBe("RDS");
    expect(label("paper.PDF")).toBe("PDF");
    expect(label("a.zip")).toBe("ZIP");
    expect(label("a.tar.gz")).toBe("ZIP");
    expect(label("run.log")).toBe("LOG");
    expect(label("pkg/DESCRIPTION")).toBe("PKG");
    expect(label("NAMESPACE")).toBe("PKG");
    expect(label("LICENSE")).toBe("FILE");
    expect(label("data.json")).toBe("{}");
  });
  it("keeps the action tone when one is given, and colours by type otherwise", () => {
    expect(fileTile("a.R", "edit")).toMatchObject({ label: "R", tone: "edit", kind: "r" });
    expect(fileTile("a.Rmd").kind).toBe("rmd");
    expect(fileTile("a.py").kind).toBe("py");
    expect(fileTile("a.tsx").kind).toBe("js");
    expect(fileTile("README").kind).toBe("file");
  });
  it("returns the same object for the same input (memoised)", () => {
    expect(fileTile("a/b.R", "edit")).toBe(fileTile("c.R", "edit"));
    expect(entryTile("x.csv")).toBe(entryTile("y.CSV"));
    expect(entryTile("R", { dir: true })).toBe(entryTile("data", { dir: true }));
  });
  it("draws folders, open folders and sensitive files as glyphs", () => {
    expect(entryTile("R", { dir: true })).toMatchObject({ kind: "dir", label: null, icon: "folder" });
    expect(entryTile("R", { dir: true, open: true })).toMatchObject({ kind: "dir", icon: "folder-open" });
    expect(entryTile(".Renviron", { sensitive: true })).toMatchObject({ kind: "key", label: null, icon: "lock" });
    expect(entryTile("NEWS.md")).toMatchObject({ kind: "md", label: "MD", icon: null });
  });
  it("every type colour has at least 4.5:1 contrast", () => {
    const lum = (hex: string) => {
      const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
        .map((x) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4));
      return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
    };
    for (const [kind, { bg, fg }] of Object.entries(TILE_KIND_COLORS)) {
      const [a, b] = [lum(bg), lum(fg)].sort((x, y) => y - x);
      expect((a + 0.05) / (b + 0.05), kind).toBeGreaterThanOrEqual(4.5);
    }
  });
});

describe("list order", () => {
  const entries = [
    { name: "b.R", dir: false, size: 10, mtime: 3 },
    { name: "Zdir", dir: true, mtime: 1 },
    { name: "a.txt", dir: false, size: 30, mtime: 1 },
    { name: "adir", dir: true, mtime: 5 },
    { name: "C.md", dir: false, size: 20, mtime: 2 },
  ];
  const names = (sort: ListSort) => sortListEntries(entries, sort).map((e) => e.name);
  it("puts folders first, then files, by name case-insensitively", () => {
    expect(names({ key: "name", desc: false })).toEqual(["adir", "Zdir", "a.txt", "b.R", "C.md"]);
  });
  it("reverses within groups; folders stay on top", () => {
    expect(names({ key: "name", desc: true })).toEqual(["Zdir", "adir", "C.md", "b.R", "a.txt"]);
    expect(names({ key: "size", desc: false })).toEqual(["adir", "Zdir", "b.R", "C.md", "a.txt"]);
    expect(names({ key: "size", desc: true })).toEqual(["Zdir", "adir", "a.txt", "C.md", "b.R"]);
    expect(names({ key: "mtime", desc: false })).toEqual(["Zdir", "adir", "a.txt", "C.md", "b.R"]);
    expect(names({ key: "mtime", desc: true })).toEqual(["adir", "Zdir", "b.R", "C.md", "a.txt"]);
  });
  it("compares a folder before a file of the same name", () => {
    expect(compareEntries({ name: "a", dir: true }, { name: "A", dir: false })).toBeLessThan(0);
  });
  it("formats the tree time short, with the full time for the title", () => {
    const now = new Date(2026, 11, 16, 9, 0).getTime();
    expect(formatTreeTime(new Date(2026, 11, 16, 7, 5).getTime(), now)).toBe("12-16 07:05");
    expect(formatTreeTime(new Date(2025, 2, 4, 7, 5).getTime(), now)).toBe("2025-03-04");
    expect(formatListDate(new Date(2025, 2, 4, 7, 5).getTime())).toBe("2025-03-04 07:05");
    expect(fullTime(new Date(2026, 11, 16, 7, 5).getTime())).toMatch(/2026/);
  });
});

describe("file context menu", () => {
  const caps = { preview: true, previewDir: true, open: true, reveal: true, insert: true, download: true };
  const ids = (target: FileMenuTarget, c = caps) => fileMenuItems(target, c).map((i) => (i.kind === "sep" ? "|" : i.id));
  it("lists the file actions", () => {
    expect(ids({ kind: "file", path: "/p/NEWS.md", projectPath: "NEWS.md" })).toEqual(
      ["preview", "open", "reveal", "|", "copy-path", "copy-relative", "insert", "|", "download"]);
  });
  it("lists the folder actions, with the zip download disabled", () => {
    const items = fileMenuItems({ kind: "dir", path: "/p/R", projectPath: "R" }, caps);
    expect(items.map((i) => (i.kind === "sep" ? "|" : i.id))).toEqual(
      ["preview", "reveal", "|", "copy-path", "copy-relative", "insert", "|", "download-zip"]);
    const zip = items.find((i) => i.kind === "item" && i.id === "download-zip");
    expect(zip).toMatchObject({ disabled: true, note: "coming later" });
  });
  it("drops what the backend cannot do and disables what does not apply", () => {
    const none = { preview: false, previewDir: false, open: false, reveal: false, insert: false, download: false };
    expect(ids({ kind: "file", path: "/x/a.R" }, none)).toEqual(["copy-path", "copy-relative"]);
    const outside = fileMenuItems({ kind: "file", path: "/x/a.R" }, caps).find((i) => i.kind === "item" && i.id === "copy-relative");
    expect(outside).toMatchObject({ disabled: true });
    const secret = fileMenuItems({ kind: "file", path: "/p/.Renviron", projectPath: ".Renviron", sensitive: true }, caps);
    expect(secret.filter((i) => i.kind === "item" && i.disabled).map((i) => i.kind === "item" && i.id)).toEqual(["preview", "download"]);
    expect(ids({ kind: "file", path: "/p/plot.png", projectPath: "plot.png" })).not.toContain("open");
  });
  it("makes paths project-relative and @ references", () => {
    expect(projectRelative("/p/proj/R/a.R", "/p/proj")).toBe("R/a.R");
    expect(projectRelative("/p/proj/", "/p/proj")).toBe("");
    expect(projectRelative("/p/projX/a.R", "/p/proj")).toBeNull();
    expect(projectRelative("/p/a.R", undefined)).toBeNull();
    expect(referenceText({ kind: "file", path: "/p/R/a.R", projectPath: "R/a.R" })).toBe("@R/a.R");
    expect(referenceText({ kind: "dir", path: "/p/R", projectPath: "R" })).toBe("@R/");
    expect(referenceText({ kind: "file", path: "/o/my file.R" })).toBe('@"/o/my file.R"');
    expect(referenceText({ kind: "dir", path: "/p", projectPath: "" })).toBe("@./");
  });
  it("opens on Shift+F10 and the ContextMenu key only", () => {
    expect(isMenuKey({ key: "F10", shiftKey: true })).toBe(true);
    expect(isMenuKey({ key: "ContextMenu", shiftKey: false })).toBe(true);
    expect(isMenuKey({ key: "F10", shiftKey: false })).toBe(false);
    expect(isMenuKey({ key: "Enter", shiftKey: true })).toBe(false);
  });
});
