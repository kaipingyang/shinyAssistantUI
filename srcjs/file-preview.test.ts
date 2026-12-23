import { describe, expect, it, vi } from "vitest";
import {
  changedLineNumbers, createFilePreviewClient, fileChangesFromParts, fileTile, lineDiff, previewViews, toolFilePath,
  turnFileChanges, DOCUMENT_TIMEOUT_MS,
} from "./file-preview";

const edit = (file_path: string, old_string: string, new_string: string, result = "The file has been updated.") =>
  ({ type: "tool-call", toolName: "Edit", args: { file_path, old_string, new_string }, result });
const write = (file_path: string, content: string, result = "File created successfully at: x") =>
  ({ type: "tool-call", toolName: "Write", args: { file_path, content }, result });

describe("lineDiff", () => {
  it("lists removed lines before added ones in a changed block", () => {
    expect(lineDiff("a\nx\nb", "a\ny\nz\nb").map((l) => `${l.kind}:${l.text}`))
      .toEqual(["ctx:a", "del:x", "add:y", "add:z", "ctx:b"]);
  });
  it("marks removed and added lines around shared context", () => {
    expect(lineDiff("a\nb\nc\n", "a\nB\nc\nd\n")).toEqual([
      { kind: "ctx", text: "a" }, { kind: "del", text: "b" }, { kind: "add", text: "B" },
      { kind: "ctx", text: "c" }, { kind: "add", text: "d" },
    ]);
  });
  it("treats a new file as all added", () => {
    expect(lineDiff("", "x\ny")).toEqual([{ kind: "add", text: "x" }, { kind: "add", text: "y" }]);
  });
});

describe("fileChangesFromParts", () => {
  it("sums successful edits per file and marks created files", () => {
    const changes = fileChangesFromParts([
      edit("app.R", "server <- function(input, output) {}", "server <- function(input, output) {\n  x <- 1\n}"),
      write("tests/test-x.R", "test_that('x', {\n})\n"),
      edit("app.R", "a", "b", "<tool_use_error>String not found</tool_use_error>"),
      { type: "tool-call", toolName: "Edit", args: { file_path: "pending.R", old_string: "a", new_string: "b" } },
    ]);
    expect(changes.map((c) => c.path)).toEqual(["app.R", "tests/test-x.R"]);
    expect(changes[0]).toMatchObject({ added: 3, removed: 1, created: false });
    expect(changes[0].hunks).toHaveLength(1);
    expect(changes[1]).toMatchObject({ added: 2, removed: 0, created: true });
  });
  it("ignores Read and failed calls", () => {
    expect(fileChangesFromParts([
      { type: "tool-call", toolName: "Read", args: { file_path: "a.R" }, result: "1\tx" },
      { ...edit("b.R", "a", "b"), isError: true },
    ])).toEqual([]);
  });
});

describe("turnFileChanges", () => {
  const messages = [
    { id: "u1", role: "user", content: [] },
    { id: "a1", role: "assistant", content: [edit("app.R", "x", "y")] },
    { id: "a2", role: "assistant", content: [{ type: "text", text: "done" }] },
    { id: "u2", role: "user", content: [] },
    { id: "a3", role: "assistant", content: [write("new.R", "z")] },
  ];
  it("puts a turn's changes on its last assistant row only", () => {
    expect(turnFileChanges(messages, "a1", false)).toBeNull();
    expect(turnFileChanges(messages, "a2", false)?.map((c) => c.path)).toEqual(["app.R"]);
  });
  it("hides the last turn while it is still running", () => {
    expect(turnFileChanges(messages, "a3", true)).toBeNull();
    expect(turnFileChanges(messages, "a3", false)?.map((c) => c.path)).toEqual(["new.R"]);
    expect(turnFileChanges(messages, "a2", true)?.map((c) => c.path)).toEqual(["app.R"]);
  });
});

describe("small helpers", () => {
  it("reads the tool's file path and type tile", () => {
    expect(toolFilePath({ file_path: "a.R" })).toBe("a.R");
    expect(toolFilePath({ notebook_path: "n.ipynb" })).toBe("n.ipynb");
    expect(fileTile("data/adsl.csv").label).toBe("CSV");
    expect(fileTile("README").label).toBe("FILE");
  });
  it("finds the lines the turn wrote", () => {
    expect([...changedLineNumbers("a\n  x <- 1\nb\n", ["  x <- 1", ""])]).toEqual([2]);
  });
});

describe("createFilePreviewClient", () => {
  it("matches replies by requestId and reports errors", async () => {
    const sent: unknown[] = [];
    const client = createFilePreviewClient((request) => sent.push(request));
    const first = client.request({ threadId: "t1", project: "/p" }, "app.R");
    const second = client.request({ threadId: "t1" }, "x.R");
    const [r1, r2] = sent as Array<{ requestId: string }>;
    client.accept({ requestId: "unknown", ok: true });
    client.accept({ requestId: r2.requestId, ok: false, error: "outside_project" });
    client.accept({ requestId: r1.requestId, ok: true, resolvedPath: "/p/app.R", kind: "text", content: "x\n", lines: 1 });
    await expect(first).resolves.toMatchObject({ ok: true, resolvedPath: "/p/app.R", content: "x\n" });
    await expect(second).resolves.toMatchObject({ ok: false, error: "outside_project" });
    expect(sent[0]).toMatchObject({ version: 1, threadId: "t1", project: "/p", path: "app.R" });
  });
  it("times out instead of waiting forever", async () => {
    vi.useFakeTimers();
    const client = createFilePreviewClient(() => {}, 100);
    const result = client.request({ threadId: "t" }, "a.R");
    vi.advanceTimersByTime(150);
    await expect(result).resolves.toMatchObject({ ok: false, error: "timeout" });
    vi.useRealTimers();
  });
  it("drops image data that is not an image data URI", async () => {
    const sent: Array<{ requestId: string }> = [];
    const client = createFilePreviewClient((r) => sent.push(r));
    const result = client.request({ threadId: "t" }, "x.png");
    client.accept({ requestId: sent[0].requestId, ok: true, resolvedPath: "/p/x.png", kind: "image", dataUri: "javascript:alert(1)" });
    await expect(result).resolves.toMatchObject({ ok: true, dataUri: undefined });
  });
});

describe("document preview (0.5.9.9014)", () => {
  const KEY = "b".repeat(32);
  it("reads document info and offers its views (Source only with content)", async () => {
    const sent: Array<{ requestId: string }> = [];
    const client = createFilePreviewClient((r) => sent.push(r));
    const rtf = client.request({ threadId: "t" }, "t.rtf");
    client.accept({ requestId: sent[0].requestId, ok: true, resolvedPath: "/p/t.rtf", kind: "document", content: "{\\rtf1}",
      document: { id: KEY, format: "rtf", views: ["pdf", "pages", "html", "source"] } });
    const result = await rtf;
    expect(result).toMatchObject({ ok: true, kind: "document", document: { id: KEY, format: "rtf" } });
    expect(previewViews(result, false)).toEqual(["pdf", "pages", "html", "source"]);
    expect(previewViews({ ...result, content: undefined } as typeof result, true)).toEqual(["pdf", "pages", "html", "changes"]);
    const note = client.request({ threadId: "t" }, "u.rtf");
    client.accept({ requestId: sent[1].requestId, ok: true, resolvedPath: "/p/u.rtf", kind: "text", content: "x", note: "LibreOffice is not installed" });
    await expect(note).resolves.toMatchObject({ kind: "text", note: "LibreOffice is not installed" });
  });
  it("asks for a converted view with op document and waits longer than a read", async () => {
    vi.useFakeTimers();
    const sent: Array<Record<string, unknown>> = [];
    const client = createFilePreviewClient((r) => sent.push(r as Record<string, unknown>), 100);
    const view = client.requestDocument({ threadId: "t", project: "/p" }, "t.rtf", KEY, "pages", 2);
    expect(sent[0]).toMatchObject({ op: "document", documentId: KEY, view: "pages", page: 2, path: "t.rtf", project: "/p" });
    vi.advanceTimersByTime(150);
    client.accept({ requestId: sent[0].requestId, ok: false, error: "timeout" });
    await expect(view).resolves.toEqual({ ok: false, error: "timeout" });
    const late = client.requestDocument({ threadId: "t" }, "t.rtf", KEY, "pdf");
    vi.advanceTimersByTime(DOCUMENT_TIMEOUT_MS + 1);
    await expect(late).resolves.toEqual({ ok: false, error: "timeout" });
    vi.useRealTimers();
  });
});
