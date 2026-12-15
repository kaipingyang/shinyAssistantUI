// 0.5.8.9030: Files tab views by file type, middle-truncated paths, sandbox attribute.
import { describe, expect, it } from "vitest";
import {
  createFilePreviewClient, formatBytes, htmlSandbox, middleEllipsis, previewViews, resolvePreviewView, tableRowsLabel,
  type FilePreviewResult,
} from "./file-preview";

const ok = (over: Partial<Extract<FilePreviewResult, { ok: true }>>): FilePreviewResult =>
  ({ ok: true, path: "x", resolvedPath: "/p/x", kind: "text", content: "", ...over });

describe("previewViews", () => {
  it("offers Rendered first for HTML, Markdown and CSV, Changes only with a change", () => {
    for (const render of ["html", "markdown", "csv"] as const) {
      expect(previewViews(ok({ render }), false)).toEqual(["rendered", "source"]);
      expect(previewViews(ok({ render }), true)).toEqual(["rendered", "source", "changes"]);
    }
  });
  it("opens other text as Source and images as Rendered only", () => {
    expect(previewViews(ok({}), false)).toEqual(["source"]);
    expect(previewViews(ok({ kind: "image", content: undefined, dataUri: "data:image/png;base64,AA==" }), false)).toEqual(["rendered"]);
  });
  it("never renders a file over the render limit", () => {
    expect(previewViews(ok({ render: "html", large: true }), true)).toEqual(["source", "changes"]);
    expect(previewViews(ok({ large: true }), false)).toEqual(["source"]);
  });
  it("has only Changes (or nothing) while loading, on errors and for binary files", () => {
    expect(previewViews("loading", true)).toEqual(["changes"]);
    expect(previewViews(undefined, false)).toEqual([]);
    expect(previewViews({ ok: false, path: "x", error: "not_found" }, false)).toEqual([]);
    expect(previewViews(ok({ kind: "binary", content: undefined }), false)).toEqual([]);
  });
});

describe("resolvePreviewView", () => {
  it("keeps a requested view that exists, else falls back to the type's default", () => {
    expect(resolvePreviewView("changes", ["rendered", "source", "changes"])).toBe("changes");
    expect(resolvePreviewView("changes", ["rendered", "source"])).toBe("rendered");
    expect(resolvePreviewView(null, ["source"])).toBe("source");
    expect(resolvePreviewView("rendered", [])).toBeNull();
  });
});

describe("htmlSandbox", () => {
  it("allows scripts only when asked, and never same-origin", () => {
    expect(htmlSandbox(false)).toBe("");
    expect(htmlSandbox(true)).toBe("allow-scripts");
    expect(htmlSandbox(true)).not.toContain("allow-same-origin");
  });
});

describe("middleEllipsis", () => {
  const measure = (text: string) => text.length * 10;
  const path = "/data/project/shared/team/app/docs/report/final.html";
  it("returns the whole path when it fits", () => {
    expect(middleEllipsis(path, path.length * 10, measure)).toBe(path);
  });
  it("keeps the share root and the file name, adding back the last folders that fit", () => {
    // 0.5.8.9033: a two-folder root with no folder left gives way to a one-folder root.
    const narrow = middleEllipsis(path, "/data/project/…/final.html".length * 10, measure);
    expect(narrow).toBe("/data/…/report/final.html");
    const wider = middleEllipsis(path, "/data/project/…/docs/report/final.html".length * 10, measure);
    expect(wider).toBe("/data/project/…/docs/report/final.html");
  });
  it("drops to a one-folder root rather than keep no folder before the file name (0.5.8.9033)", () => {
    const long = "/home/user.name/.claude/projects/-data-project-user-name-shinyAssistantUI/memory/local-r-no-ide-ipc.md";
    expect(middleEllipsis(long, "/home/…/memory/local-r-no-ide-ipc.md".length * 10, measure)).toBe("/home/…/memory/local-r-no-ide-ipc.md");
    expect(middleEllipsis(long, "/home/user.name/…/memory/local-r-no-ide-ipc.md".length * 10, measure))
      .toBe("/home/user.name/…/memory/local-r-no-ide-ipc.md");
    expect(middleEllipsis(long, "/home/…/local-r-no-ide-ipc.md".length * 10, measure)).toBe("/home/…/local-r-no-ide-ipc.md");
  });
  it("falls back to …/file when even the root does not fit", () => {
    expect(middleEllipsis(path, 120, measure)).toBe("…/final.html");
  });
  it("handles relative and short paths", () => {
    expect(middleEllipsis("R/app.R", 20, measure)).toBe("…/app.R");
    expect(middleEllipsis("app.R", 10, measure)).toBe("app.R");
  });
});

describe("formatBytes and tableRowsLabel", () => {
  it("formats sizes", () => {
    expect(formatBytes(512)).toBe("512 B");
    expect(formatBytes(212 * 1024)).toBe("212 KB");
    expect(formatBytes(6.4 * 1024 * 1024)).toBe("6.4 MB");
  });
  it("says how many rows are shown", () => {
    expect(tableRowsLabel(2000, 48213)).toBe("Showing first 2,000 of 48,213 rows");
    expect(tableRowsLabel(2000, undefined)).toBe("Showing first 2,000 rows");
    expect(tableRowsLabel(12, 12)).toBe("12 rows");
    expect(tableRowsLabel(1, 1)).toBe("1 row");
  });
});

describe("file-preview client: render fields", () => {
  it("accepts render, large and a CSV table (a one-column header may arrive unboxed)", async () => {
    const sent: Array<{ requestId: string }> = [];
    const client = createFilePreviewClient((r) => sent.push(r));
    const pending = client.request({ threadId: "t" }, "x.csv");
    client.accept({
      requestId: sent[0].requestId, ok: true, resolvedPath: "/p/x.csv", kind: "text", content: "a\n1\n",
      render: "csv", large: false, table: { columns: "a", rows: [["1"], ["2"]], shown: 2, totalRows: 2 },
    });
    const result = await pending;
    expect(result).toMatchObject({ ok: true, render: "csv", table: { columns: ["a"], rows: [["1"], ["2"]], shown: 2, totalRows: 2 } });
  });
  it("drops unknown render kinds and malformed tables", async () => {
    const sent: Array<{ requestId: string }> = [];
    const client = createFilePreviewClient((r) => sent.push(r));
    const pending = client.request({ threadId: "t" }, "x.csv");
    client.accept({ requestId: sent[0].requestId, ok: true, resolvedPath: "/p/x", kind: "text", render: "script", table: { rows: 3 }, large: true });
    const result = await pending;
    expect(result).toMatchObject({ ok: true, large: true });
    expect((result as { render?: string }).render).toBeUndefined();
    expect((result as { table?: unknown }).table).toBeUndefined();
  });
});
