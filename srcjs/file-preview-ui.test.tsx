// @vitest-environment jsdom
// 0.5.8.9003 (LOCAL-016): Files tab, end-of-turn changed-files card, preview button.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import {
  FilesTab, FilePreviewContext, PreviewFileButton, TurnFilesCard, useFilePreviewStore,
  type FilePreviewApi, type FilePreviewState,
} from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import { fileChangesFromParts, type FilePreviewResult } from "./file-preview";
import { renderHook } from "@testing-library/react";

afterEach(() => cleanup());

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const withConfig = (ui: React.ReactNode, extra: Record<string, unknown> = {}, api?: Partial<FilePreviewApi>) => (
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  <ShinyConfigContext.Provider value={{ ...(baseConfig as any), ...extra }}>
    <FilePreviewContext.Provider value={api ? ({ enabled: true, open: () => {}, ...api } as FilePreviewApi) : null}>
      {ui}
    </FilePreviewContext.Provider>
  </ShinyConfigContext.Provider>
);

const change = fileChangesFromParts([
  { type: "tool-call", toolName: "Edit", args: { file_path: "app.R", old_string: "a <- 1", new_string: "a <- 2\nb <- 3" }, result: "ok" },
])[0];

describe("TurnFilesCard", () => {
  const many = Array.from({ length: 7 }, (_, i) => ({ ...change, path: `R/f${i}.R` }));
  it("lists changed files, opens a name in RStudio and previews the diff", () => {
    const onOpenFile = vi.fn();
    const open = vi.fn();
    const view = render(withConfig(<TurnFilesCard changes={[change, { ...change, path: "tests/new.R", created: true, added: 5, removed: 0 }]} />,
      { onOpenFile }, { open }));
    const rows = view.container.querySelectorAll("[data-slot=aui_turn_file]");
    expect(rows).toHaveLength(2);
    expect(rows[0].textContent).toContain("+2");
    expect(rows[0].textContent).toContain("−1");
    expect(rows[1].textContent).toContain("new");
    fireEvent.click(view.getByRole("button", { name: "Open app.R in RStudio" }));
    expect(onOpenFile.mock.calls[0][0]).toBe("app.R");
    fireEvent.click(view.getAllByRole("button", { name: /^Preview changes in app.R/ })[0]);
    expect(open).toHaveBeenCalledWith("app.R", expect.objectContaining({ view: "diff" }));
  });
  it("folds files beyond five", () => {
    const view = render(withConfig(<TurnFilesCard changes={many} />, {}, {}));
    expect(view.container.querySelectorAll("[data-slot=aui_turn_file]")).toHaveLength(5);
    fireEvent.click(view.getByRole("button", { name: "2 more files" }));
    expect(view.container.querySelectorAll("[data-slot=aui_turn_file]")).toHaveLength(7);
  });
  it("renders nothing without changes or without the preview feature", () => {
    expect(render(withConfig(<TurnFilesCard changes={[]} />, {}, {})).container.textContent).toBe("");
    expect(render(withConfig(<TurnFilesCard changes={[change]} />)).container.textContent).toBe("");
  });
});

describe("PreviewFileButton", () => {
  const confirmed = (resolved: string | null) => ({
    fileReferences: {
      threadId: "t1", candidate: (p: string) => p,
      client: { subscribe: () => () => {}, getSnapshot: () => resolved },
    },
    onOpenFile: () => {},
  });
  it("shows the eye only for a confirmed file", () => {
    const open = vi.fn();
    const view = render(withConfig(<PreviewFileButton path="app.R" />, confirmed("/p/app.R"), { open, project: "/p" }));
    fireEvent.click(view.getByRole("button", { name: "Preview app.R" }));
    expect(open).toHaveBeenCalledWith("app.R", expect.objectContaining({ view: "full" }));
    cleanup();
    const none = render(withConfig(<PreviewFileButton path="secret.R" />, confirmed(null), { open, project: "/p" }));
    expect(none.queryByRole("button")).toBeNull();
  });
  it("shows the eye for a confirmed file outside the project (Workspace, 0.5.8.9007)", () => {
    const outside = render(withConfig(<PreviewFileButton path="/home/u/notes.txt" />, confirmed("/home/u/notes.txt"), { open: vi.fn(), project: "/home/u/projects/demo_app" }));
    expect(outside.getByRole("button", { name: "Preview /home/u/notes.txt" })).toBeTruthy();
    cleanup();
    const prefix = render(withConfig(<PreviewFileButton path="/p2/x.R" />, confirmed("/p2/x.R"), { open: vi.fn(), project: "/p" }));
    expect(prefix.getByRole("button")).toBeTruthy();
    cleanup();
    const noProject = render(withConfig(<PreviewFileButton path="x.R" />, confirmed("/p/x.R"), { open: vi.fn() }));
    expect(noProject.queryByRole("button")).toBeNull();
  });
});

const textResult: FilePreviewResult = {
  ok: true, path: "app.R", resolvedPath: "/p/app.R", kind: "text", content: "a <- 2\nb <- 3\nc\n", lines: 3,
};
const state = (over: Partial<FilePreviewState>): FilePreviewState => ({
  current: { path: "app.R", view: "full", change, result: textResult }, recent: ["app.R"], ...over,
});

describe("FilesTab", () => {
  it("shows numbered lines, highlights changed lines and switches to the diff", () => {
    const setView = vi.fn();
    const view = render(withConfig(<FilesTab state={state({})} setView={setView} openRecent={() => {}} />, { onOpenFile: () => {} }));
    const lines = view.container.querySelectorAll("[data-slot=aui_file_line]");
    expect(lines).toHaveLength(3);
    expect(lines[0].getAttribute("data-changed")).toBe("true");
    expect(lines[2].getAttribute("data-changed")).toBeNull();
    fireEvent.click(view.getByRole("button", { name: "Changes" }));
    expect(setView).toHaveBeenCalledWith("diff");
    cleanup();
    const diff = render(withConfig(<FilesTab state={state({ current: { path: "app.R", view: "diff", change, result: textResult } })}
      setView={() => {}} openRecent={() => {}} />));
    expect(diff.container.querySelectorAll("[data-diff=add]")).toHaveLength(2);
    expect(diff.container.querySelectorAll("[data-diff=del]")).toHaveLength(1);
  });
  it("renders HTML only in a sandbox without scripts, image as img, binary as a note", () => {
    const html: FilePreviewResult = { ...textResult, path: "r.html", content: "<script>alert(1)</script><h1>x</h1>" };
    const view = render(withConfig(<FilesTab state={state({ current: { path: "r.html", view: "render", result: html } })}
      setView={() => {}} openRecent={() => {}} />));
    const frame = view.container.querySelector("iframe")!;
    expect(frame.getAttribute("sandbox")).toBe("");
    expect(frame.getAttribute("srcdoc")).toContain("<h1>x</h1>");
    cleanup();
    const img = render(withConfig(<FilesTab state={state({ current: { path: "p.png", view: "full",
      result: { ok: true, path: "p.png", resolvedPath: "/p/p.png", kind: "image", dataUri: "data:image/png;base64,AA==" } } })}
      setView={() => {}} openRecent={() => {}} />));
    expect(img.container.querySelector("img")?.getAttribute("src")).toBe("data:image/png;base64,AA==");
    cleanup();
    const bin = render(withConfig(<FilesTab state={state({ current: { path: "d.bin", view: "full",
      result: { ok: true, path: "d.bin", resolvedPath: "/p/d.bin", kind: "binary" } } })}
      setView={() => {}} openRecent={() => {}} />, { onOpenFile: () => {} }));
    expect(bin.container.textContent).toContain("cannot be previewed");
    expect(bin.getAllByRole("button", { name: /Open .* in RStudio/ }).length).toBeGreaterThan(0);
  });
  it("lists recent files and reports read errors", () => {
    const openRecent = vi.fn();
    const view = render(withConfig(<FilesTab state={state({
      current: { path: "x.R", view: "full", result: { ok: false, path: "x.R", error: "outside_project" } },
      recent: ["x.R", "R/app.R"],
    })} setView={() => {}} openRecent={openRecent} />));
    expect(view.getByRole("alert").textContent).toContain("outside the project");
    fireEvent.click(view.getByRole("button", { name: "app.R" }));
    expect(openRecent).toHaveBeenCalledWith("R/app.R");
  });
});

describe("useFilePreviewStore", () => {
  it("loads the file, keeps at most four recent files and drops stale replies", async () => {
    const replies: Array<(r: FilePreviewResult) => void> = [];
    const client = { request: vi.fn(() => new Promise<FilePreviewResult>((resolve) => replies.push(resolve))) };
    const { result } = renderHook(() => useFilePreviewStore(client, { threadId: "t1" }));
    act(() => { result.current.open("a.R"); });
    act(() => { result.current.open("b.R"); });
    await act(async () => { replies[0]({ ...textResult, path: "a.R" }); });
    expect(result.current.state.current?.path).toBe("b.R");
    expect(result.current.state.current?.result).toBe("loading");
    await act(async () => { replies[1]({ ...textResult, path: "b.R" }); });
    expect(result.current.state.current?.result).toMatchObject({ ok: true });
    for (const p of ["c.R", "d.R", "e.R"]) act(() => { result.current.open(p); });
    expect(result.current.state.recent).toEqual(["e.R", "d.R", "c.R", "b.R"]);
  });
});
