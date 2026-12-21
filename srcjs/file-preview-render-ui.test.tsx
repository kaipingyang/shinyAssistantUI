// @vitest-environment jsdom
// 0.5.8.9030: Files tab renders by type (HTML sandbox, Markdown, image, CSV, large files),
// the Rendered / Source / Changes switch, expand + Esc, and the path header.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, renderHook, waitFor } from "@testing-library/react";
import { FilesTab, useFilePreviewStore, type FilePreviewState } from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import { fileChangesFromParts, type FilePreviewResult, type FilePreviewView } from "./file-preview";

afterEach(() => cleanup());

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
  onOpenFile: () => {},
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const withConfig = (ui: React.ReactNode) => <ShinyConfigContext.Provider value={baseConfig as any}>{ui}</ShinyConfigContext.Provider>;

const change = fileChangesFromParts([
  { type: "tool-call", toolName: "Write", args: { file_path: "/p/r.html", content: "<h1>x</h1>" }, result: "ok" },
])[0];
const htmlResult = (path = "/p/r.html"): FilePreviewResult => ({
  ok: true, path, resolvedPath: path, kind: "text", render: "html", lines: 1,
  content: "<script>window.parent.hacked = 1</script><h1 id='inside'>Report</h1>",
});
const stateOf = (path: string, result: FilePreviewResult, view: FilePreviewView | null = null, withChange = false): FilePreviewState => ({
  current: { path, view, result, ...(withChange ? { change } : {}) }, recent: [path],
});
const tab = (state: FilePreviewState, extra: Partial<React.ComponentProps<typeof FilesTab>> = {}) => withConfig(
  <div data-slot="aui_inspector" data-mode="push">
    <FilesTab state={state} setView={() => {}} openRecent={() => {}} canExpand {...extra} />
  </div>,
);

describe("Files tab: HTML", () => {
  it("opens Rendered in an iframe with sandbox=\"\" and says Scripts off", () => {
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    const frame = view.container.querySelector("iframe")!;
    expect(frame.getAttribute("sandbox")).toBe("");
    expect(frame.getAttribute("srcdoc")).toContain("<h1 id='inside'>Report</h1>");
    expect(document.getElementById("inside")).toBeNull();
    expect(view.getByText("Scripts off")).toBeTruthy();
    expect(view.getByRole("button", { name: "Rendered" }).getAttribute("aria-pressed")).toBe("true");
    expect(view.queryByRole("button", { name: "Changes" })).toBeNull();
  });
  it("Allow scripts adds allow-scripts for this file only, never allow-same-origin", () => {
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    fireEvent.click(view.getByRole("button", { name: "Allow scripts" }));
    const frame = view.container.querySelector("iframe")!;
    expect(frame.getAttribute("sandbox")).toBe("allow-scripts");
    expect(view.getByText("Scripts on for this file")).toBeTruthy();
    view.rerender(tab(stateOf("/p/other.html", htmlResult("/p/other.html"))));
    expect(view.container.querySelector("iframe")!.getAttribute("sandbox")).toBe("");
    view.rerender(tab(stateOf("/p/r.html", htmlResult())));
    expect(view.container.querySelector("iframe")!.getAttribute("sandbox")).toBe("");
  });
  it("keeps the iframe while showing Source of the same file and releases it on another file", () => {
    const setView = vi.fn();
    const view = render(tab(stateOf("/p/r.html", htmlResult(), null, true), { setView }));
    expect(view.getByRole("button", { name: "Changes" })).toBeTruthy();
    fireEvent.click(view.getByRole("button", { name: "Source" }));
    expect(setView).toHaveBeenCalledWith("source");
    const frame = view.container.querySelector("iframe")!;
    view.rerender(tab(stateOf("/p/r.html", htmlResult(), "source", true), { setView }));
    expect(view.container.querySelector("iframe")).toBe(frame);
    expect(frame.closest("[hidden]")).not.toBeNull();
    expect(view.container.querySelectorAll("[data-slot=aui_file_line]").length).toBe(1);
    view.rerender(tab(stateOf("/p/app.R", { ok: true, path: "/p/app.R", resolvedPath: "/p/app.R", kind: "text", content: "x\n" }), { setView }));
    expect(view.container.querySelector("iframe")).toBeNull();
  });
});

describe("Files tab: other types", () => {
  it("renders Markdown without executing or inserting its HTML", async () => {
    const md: FilePreviewResult = { ok: true, path: "/p/README.md", resolvedPath: "/p/README.md", kind: "text", render: "markdown",
      content: "# Title\n\n<script>window.bad = 1</script>\n\n<img src=x onerror=\"window.bad=1\">\n\ntext\n" };
    const view = render(tab(stateOf("/p/README.md", md)));
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_files_markdown] h1")?.textContent).toBe("Title"));
    const body = view.container.querySelector("[data-slot=aui_files_markdown]")!;
    expect(body.querySelector("script")).toBeNull();
    expect(body.querySelector("img")).toBeNull();
    expect(view.container.querySelector("iframe")).toBeNull();
  });
  it("shows images, SVG included, only through img", () => {
    const uri = "data:image/svg+xml;base64,PHN2Zy8+";
    const view = render(tab(stateOf("/p/plot.svg", { ok: true, path: "/p/plot.svg", resolvedPath: "/p/plot.svg", kind: "image", dataUri: uri, bytes: 2048 })));
    expect(view.container.querySelector("img")?.getAttribute("src")).toBe(uri);
    expect(view.container.querySelector("[data-slot=aui_files_body] svg:not([aria-hidden])")).toBeNull();
    expect(view.container.textContent).toContain("2 KB");
  });
  it("shows CSV as a table with a fixed header and the row count", () => {
    const csv: FilePreviewResult = { ok: true, path: "/p/d.csv", resolvedPath: "/p/d.csv", kind: "text", render: "csv", content: "a,b\n1,2\n",
      table: { columns: ["a", "b"], rows: [["1", "2"], ["3", "4"]], shown: 2, totalRows: 48213, nextCursor: 12 } };
    const view = render(tab(stateOf("/p/d.csv", csv)));
    const grid = view.container.querySelector("[data-slot=aui_files_csv]")!;
    expect([...grid.querySelectorAll("thead th")].map((th) => th.textContent)).toEqual(["#", "a", "b"]);
    expect(grid.querySelector("thead")!.className).toContain("sticky");
    expect(grid.querySelectorAll("tbody tr[data-row]")).toHaveLength(2);
    expect(view.container.textContent).toContain("Showing first 2 of 48,213 rows");
  });
  it("does not render a file over the limit: shows the head as source and Open in RStudio", () => {
    const big: FilePreviewResult = { ...(htmlResult() as Extract<FilePreviewResult, { ok: true }>), large: true, truncated: true, bytes: 6.4 * 1024 * 1024, lines: 2, totalLines: 112480, content: "<p>1</p>\n<p>2</p>\n" };
    const view = render(tab(stateOf("/p/r.html", big)));
    expect(view.container.querySelector("iframe")).toBeNull();
    const note = view.container.querySelector("[data-slot=aui_files_large]")!;
    expect(note.textContent).toContain("File is 6.4 MB; showing source preview");
    expect(note.textContent).toContain("first 2 of 112,480 lines");
    expect(note.querySelector("[data-slot=aui_file_open_rstudio]")).not.toBeNull();
    expect(view.queryByRole("button", { name: "Rendered" })).toBeNull();
  });
  it("shows the turn's diff in Changes", () => {
    const view = render(tab(stateOf("/p/r.html", htmlResult(), "changes", true)));
    expect(view.container.querySelectorAll("[data-diff=add]")).toHaveLength(1);
    expect(view.container.textContent).toContain("Changed this turn");
  });
});

describe("Files tab: expand", () => {
  it("expands the same panel over the addin, Esc closes and focus returns to the expand button", () => {
    const outer = vi.fn();
    document.addEventListener("keydown", outer);
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    const panel = view.container.querySelector("[data-slot=aui_files_tab]")!;
    const frame = view.container.querySelector("iframe")!;
    fireEvent.click(view.getByRole("button", { name: "Expand preview" }));
    expect(panel.getAttribute("data-expanded")).toBe("true");
    expect(panel.className).toContain("absolute");
    expect(panel.className).toContain("inset-0");
    expect(view.container.querySelector("[data-slot=aui_inspector]")!.getAttribute("data-files-expanded")).toBe("true");
    expect(view.container.querySelector("iframe")).toBe(frame);
    expect(document.activeElement?.getAttribute("aria-label")).toBe("Close expanded preview");
    fireEvent.keyDown(document.activeElement!, { key: "Escape" });
    expect(panel.getAttribute("data-expanded")).toBeNull();
    expect(outer).not.toHaveBeenCalled();
    expect(view.container.querySelector("[data-slot=aui_inspector]")!.getAttribute("data-files-expanded")).toBeNull();
    expect(document.activeElement?.getAttribute("aria-label")).toBe("Expand preview");
    expect(view.container.querySelector("[data-slot=aui_files_tab]")).toBe(panel);
    document.removeEventListener("keydown", outer);
  });
  it("closes with the close button, and hides expand when the drawer already fills the addin", () => {
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    fireEvent.click(view.getByRole("button", { name: "Expand preview" }));
    fireEvent.click(view.getByRole("button", { name: "Close expanded preview" }));
    expect(view.container.querySelector("[data-slot=aui_files_tab]")!.getAttribute("data-expanded")).toBeNull();
    cleanup();
    const full = render(tab(stateOf("/p/r.html", htmlResult()), { canExpand: false }));
    expect(full.queryByRole("button", { name: "Expand preview" })).toBeNull();
  });
});

describe("Files tab: path header", () => {
  it("shows the full path on hover and copies it", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    const path = view.container.querySelector("[data-slot=aui_files_path]")!;
    expect(path.getAttribute("title")).toBe("/p/r.html");
    await act(async () => { fireEvent.click(view.getByRole("button", { name: "Copy path" })); });
    expect(writeText).toHaveBeenCalledWith("/p/r.html");
    expect(view.container.textContent).toContain("Path copied");
  });
  it("selects the path text when the clipboard is refused", async () => {
    Object.defineProperty(navigator, "clipboard", { value: { writeText: () => Promise.reject(new Error("denied")) }, configurable: true });
    const view = render(tab(stateOf("/p/r.html", htmlResult())));
    await act(async () => { fireEvent.click(view.getByRole("button", { name: "Copy path" })); });
    expect(view.container.textContent).toContain("Path selected; press Ctrl+C");
    expect(window.getSelection()?.toString()).toBe("/p/r.html");
  });
});

describe("useFilePreviewStore views", () => {
  it("opens on the type's default, keeps Changes only with a change, and a line opens Source", () => {
    const client = { request: vi.fn(() => new Promise<FilePreviewResult>(() => {})) };
    const { result } = renderHook(() => useFilePreviewStore(client, { threadId: "t1" }));
    act(() => { result.current.open("a.html"); });
    expect(result.current.state.current?.view).toBeNull();
    act(() => { result.current.open("a.html", { view: "changes" }); });
    expect(result.current.state.current?.view).toBeNull();
    act(() => { result.current.open("a.html", { view: "changes", change }); });
    expect(result.current.state.current?.view).toBe("changes");
    act(() => { result.current.open("b.R", { line: 3 }); });
    expect(result.current.state.current?.view).toBe("source");
  });
});
