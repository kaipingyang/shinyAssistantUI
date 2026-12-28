// @vitest-environment jsdom
// 0.5.9.9021: inline file candidates of any format, the Binary view, SAS dataset tables.
import { afterEach, describe, expect, it } from "vitest";
import { act, cleanup, render } from "@testing-library/react";
import { parseInlineFileRef, parsePathFileRef, isDatasetPath } from "./file-ref-candidate";
import { parseFileRef } from "./helpers";
import { datasetSummary, parseDatasetInfo, parseDatasetView, windowRange } from "./dataset-preview";
import { createFilePreviewClient, previewViews, type FilePreviewResult } from "./file-preview";
import { FilesTab, type FilePreviewState } from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import type { LoadDataset } from "./components/assistant-ui/file-preview-store";

afterEach(() => cleanup());

describe("inline file candidates", () => {
  it("accepts paths of any extension or none", () => {
    expect(parseInlineFileRef("out/t_ae.lst")).toEqual({ path: "out/t_ae.lst" });
    expect(parseInlineFileRef("/a/b/run.log")).toEqual({ path: "/a/b/run.log" });
    expect(parseInlineFileRef("~/x/README")).toEqual({ path: "~/x/README" });
    expect(parseInlineFileRef("out/t_ae.lst:12")).toEqual({ path: "out/t_ae.lst", line: 12 });
    expect(parseInlineFileRef("data/adsl.sas7bdat")).toEqual({ path: "data/adsl.sas7bdat" });
    expect(parseInlineFileRef("./run.sas.log")).toEqual({ path: "./run.sas.log" });
  });
  it("keeps the whitelist for bare names", () => {
    expect(parseInlineFileRef("df.head")).toBeNull();
    expect(parseInlineFileRef("shiny.ui")).toBeNull();
    expect(parseInlineFileRef("1.5")).toBeNull();
    expect(parseInlineFileRef("t_ae.lst")).toBeNull();
    expect(parseInlineFileRef("app.R")).toEqual({ path: "app.R" });
  });
  it("refuses URLs, globs, variables, .., // and folder paths", () => {
    for (const raw of ["https://example.com/a/b", "http://x.org/run.log", "R/*.lst", "out/?.log", "$HOME/x/y",
      "a/../b.log", "a//b.log", "R/", "~/runs/", "~user/x", "/", "~/", "a/{b,c}", "x/y z", "C:\\x\\y.log",
      "out/a;rm", "`out/a`"]) {
      expect(parsePathFileRef(raw), raw).toBeNull();
    }
  });
  it("leaves parseFileRef (turn file mentions, Bash tokens) unchanged", () => {
    expect(parseFileRef("out/t_ae.lst")).toBeNull();
    expect(parseFileRef("R/app.R")).toEqual({ path: "R/app.R" });
  });
  it("knows SAS dataset paths", () => {
    expect(isDatasetPath("/d/ADSL.XPT")).toBe(true);
    expect(isDatasetPath("d/adae.sas7bdat")).toBe(true);
    expect(isDatasetPath("d/adae.csv")).toBe(false);
  });
});

const ID = "0123456789abcdef0123456789abcdef";
const viewReply = (over: Record<string, unknown> = {}) => ({
  ok: true, kind: "dataset-view", rows: 2, totalColumns: 2, maxRows: 200,
  columns: [{ name: "USUBJID", type: "character", label: "Unique Subject Identifier" }, { name: "TRTSDT", type: "date", format: "DATE9." }],
  values: [["S-1", "S-2"], ["2024-01-02", null]], ...over,
});

describe("dataset replies", () => {
  it("parses info and views, tolerating one-row scalars", () => {
    expect(parseDatasetInfo({ id: ID, format: "xpt" })).toEqual({ id: ID, format: "xpt" });
    expect(parseDatasetInfo({ id: "x", format: "xpt" })).toBeNull();
    expect(parseDatasetInfo({ id: ID, format: "csv" })).toBeNull();
    const view = parseDatasetView(viewReply());
    expect(view.ok && view.columns[0]!.label).toBe("Unique Subject Identifier");
    expect(view.ok && view.values[1]).toEqual(["2024-01-02", null]);
    const one = parseDatasetView(viewReply({ rows: 1, columns: [{ name: "X", type: "numeric" }], values: ["1"], totalColumns: 1 }));
    expect(one.ok && one.values).toEqual([["1"]]);
    expect(parseDatasetView(viewReply({ values: [["a"]] })).ok).toBe(false);
    expect(parseDatasetView({ ok: false, error: "timeout" })).toEqual({ ok: false, error: "timeout" });
  });
  it("summarises rows and columns", () => {
    const view = parseDatasetView(viewReply());
    if (!view.ok) throw new Error("bad");
    expect(datasetSummary(view)).toBe("2 rows · 2 columns");
    expect(datasetSummary({ ...view, rows: 200 })).toBe("First 200 rows · 2 columns");
    expect(datasetSummary({ ...view, totalColumns: 900 })).toBe("2 rows · first 2 of 900 columns");
  });
  it("windows fixed-size items", () => {
    expect(windowRange(0, 260, 26, 200, 4)).toEqual([0, 19]);
    expect(windowRange(26 * 100, 260, 26, 200, 4)).toEqual([96, 115]);
    expect(windowRange(26 * 199, 260, 26, 200, 4)[1]).toBe(200);
    expect(windowRange(0, 100, 26, 0)).toEqual([0, 0]);
  });
  it("the client sends op dataset and the preview offers a rendered view", async () => {
    const sent: Record<string, unknown>[] = [];
    const client = createFilePreviewClient((request) => sent.push(request as never));
    const reply = client.requestDataset({ threadId: "t" }, "/p/a.xpt", ID);
    expect(sent[0]).toMatchObject({ op: "dataset", datasetId: ID, path: "/p/a.xpt" });
    client.accept({ requestId: sent[0]!.requestId, ...viewReply() });
    expect((await reply).ok).toBe(true);
    const result: FilePreviewResult = { ok: true, path: "a.xpt", resolvedPath: "/p/a.xpt", kind: "dataset", dataset: { id: ID, format: "xpt" } };
    expect(previewViews(result, false)).toEqual(["rendered"]);
  });
});

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
  onOpenFile: () => {}, onRevealFile: () => {},
};
const state = (result: FilePreviewResult): FilePreviewState => ({ current: { path: result.path, view: null, result }, recent: [] });
const mount = (result: FilePreviewResult, loadDataset?: LoadDataset) => render(
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  <ShinyConfigContext.Provider value={baseConfig as any}>
    <FilesTab state={state(result)} setView={() => {}} openRecent={() => {}} loadDataset={loadDataset} />
  </ShinyConfigContext.Provider>,
);

describe("Files tab views", () => {
  it("a binary file shows the Binary view with open and reveal actions", () => {
    const view = mount({ ok: true, path: "/p/x.dat", resolvedPath: "/p/x.dat", kind: "binary" });
    const box = view.container.querySelector("[data-slot=aui_binary_file_view]")!;
    expect(box.textContent).toContain("Binary file");
    expect(box.querySelector("[data-slot=aui_file_open_rstudio]")).not.toBeNull();
    expect(box.querySelector("[data-slot=aui_binary_file_reveal]")).not.toBeNull();
  });
  it("text decoded from a legacy encoding says which one (0.5.9.9022)", () => {
    const view = mount({ ok: true, path: "/p/run.log", resolvedPath: "/p/run.log", kind: "text", content: "x\n", lines: 1, encoding: "GB18030" });
    expect(view.container.querySelector("[data-slot=aui_files_encoding]")!.textContent).toBe("Shown as GB18030");
    cleanup();
    const plain = mount({ ok: true, path: "/p/a.log", resolvedPath: "/p/a.log", kind: "text", content: "x\n", lines: 1 });
    expect(plain.container.querySelector("[data-slot=aui_files_encoding]")).toBeNull();
  });
  it("the client keeps a well-formed encoding only", async () => {
    const sent: Record<string, unknown>[] = [];
    const client = createFilePreviewClient((request) => sent.push(request as never));
    const a = client.request({ threadId: "t" }, "a.log");
    client.accept({ requestId: sent[0]!.requestId, ok: true, resolvedPath: "/p/a.log", kind: "text", content: "", encoding: "windows-1252" });
    expect((await a).ok && (await a as { encoding?: string }).encoding).toBe("windows-1252");
    const b = client.request({ threadId: "t" }, "b.log");
    client.accept({ requestId: sent[1]!.requestId, ok: true, resolvedPath: "/p/b.log", kind: "text", content: "", encoding: "<b>x</b>" });
    expect((await b as { encoding?: string }).encoding).toBeUndefined();
  });
  it("a binary reply with R's note shows the note", () => {
    const view = mount({ ok: true, path: "/p/a.xpt", resolvedPath: "/p/a.xpt", kind: "binary", note: "Table preview unavailable: haven is not installed." });
    expect(view.container.querySelector("[data-slot=aui_binary_file_note]")!.textContent).toContain("haven is not installed");
  });
  it("a dataset shows a windowed table with names, labels and formats", async () => {
    const rows = 200;
    const reply = parseDatasetView(viewReply({
      rows, values: [Array.from({ length: rows }, (_, i) => `S-${i + 1}`), Array.from({ length: rows }, () => "2024-01-02")],
    }));
    const load: LoadDataset = async () => reply;
    const view = mount({ ok: true, path: "/p/a.xpt", resolvedPath: "/p/a.xpt", kind: "dataset", dataset: { id: ID, format: "xpt" } }, load);
    await act(async () => { await Promise.resolve(); await Promise.resolve(); });
    const headers = view.container.querySelectorAll("[data-slot=aui_dataset_header]");
    expect(headers).toHaveLength(2);
    expect(headers[0]!.textContent).toContain("Unique Subject Identifier");
    expect(headers[1]!.textContent).toContain("DATE9.");
    expect(view.container.querySelector("[data-slot=aui_dataset_summary]")!.textContent).toBe("First 200 rows · 2 columns");
    const cells = view.container.querySelectorAll("[data-slot=aui_dataset_cell]");
    expect(cells.length).toBeGreaterThan(0);
    expect(cells.length).toBeLessThan(rows * 2);
  });
  it("a failed dataset read falls back to the Binary view", async () => {
    const load: LoadDataset = async () => ({ ok: false, error: "read_failed", detail: "bad header" });
    const view = mount({ ok: true, path: "/p/a.xpt", resolvedPath: "/p/a.xpt", kind: "dataset", dataset: { id: ID, format: "xpt" } }, load);
    await act(async () => { await Promise.resolve(); await Promise.resolve(); });
    expect(view.container.querySelector("[data-slot=aui_binary_file_note]")!.textContent).toContain("haven could not read");
  });
});
