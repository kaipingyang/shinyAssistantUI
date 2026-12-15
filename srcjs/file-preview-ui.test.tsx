// @vitest-environment jsdom
// 0.5.8.9003 (LOCAL-016): Files tab, end-of-turn changed-files card, preview button.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import {
  FilesTab, FilePreviewContext, InlineFileRef, PreviewFileButton, TurnFilesCard, TurnRefsContext, useFilePreviewStore,
  type FilePreviewApi, type FilePreviewState,
} from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import { fileChangesFromParts, parseDownloadUrl, type FileChange, type FilePreviewResult } from "./file-preview";
import { buildTurnRows, createTurnFilesStore, mentionedNotChanged, type TurnSummary } from "./turn-files";
import { renderHook } from "@testing-library/react";
import { registerViewportFollowing } from "./viewport-bottom";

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

const summaryOf = (changes: FileChange[], extra: Partial<TurnSummary> = {}): TurnSummary => ({
  endId: "a1", changes, agents: [], toolCallIds: new Set(), bashCount: 0, bashKey: null, mentions: [], candidates: [], ...extra,
});

describe("TurnFilesCard", () => {
  const many = Array.from({ length: 7 }, (_, i) => ({ ...change, path: `R/f${i}.R`, added: i + 1 }));
  it("lists 2–3 changed files one per row, opens a name in RStudio and previews the diff", () => {
    const onOpenFile = vi.fn();
    const open = vi.fn();
    const view = render(withConfig(<TurnFilesCard summary={summaryOf([change, { ...change, path: "tests/new.R", created: true, added: 5, removed: 0 }])} />,
      { onOpenFile }, { open }));
    const rows = view.container.querySelectorAll("[data-slot=aui_turn_file]");
    expect(rows).toHaveLength(2);
    expect(view.container.querySelector("[data-slot=aui_turn_files]")?.getAttribute("data-layout")).toBe("rows");
    expect(view.container.textContent).toContain("2 files changed");
    expect(rows[0].textContent).toContain("+2");
    expect(rows[0].textContent).toContain("−1");
    expect(rows[1].textContent).toContain("new");
    fireEvent.click(view.getByRole("button", { name: "Open app.R in RStudio" }));
    expect(onOpenFile.mock.calls[0][0]).toBe("app.R");
    fireEvent.click(view.getAllByRole("button", { name: /^Preview changes in app.R/ })[0]);
    expect(open).toHaveBeenCalledWith("app.R", expect.objectContaining({ view: "changes" }));
  });
  it("shows one file as a single line", () => {
    const view = render(withConfig(<TurnFilesCard summary={summaryOf([change])} />, {}, {}));
    expect(view.container.querySelector("[data-slot=aui_turn_file]")?.getAttribute("data-layout")).toBe("single");
    expect(view.container.textContent).toContain("Changed");
  });
  it("folds 4+ files to the top 3 by lines changed", () => {
    const view = render(withConfig(<TurnFilesCard summary={summaryOf(many)} />, {}, {}));
    const paths = () => [...view.container.querySelectorAll("[data-slot=aui_turn_file]")].map((row) => row.getAttribute("data-path"));
    expect(paths()).toEqual(["R/f6.R", "R/f5.R", "R/f4.R"]);
    fireEvent.click(view.getByRole("button", { name: "Show 4 more" }));
    expect(paths()).toHaveLength(7);
  });
  it("groups agent files under the agent while short and tags them when folded", () => {
    const agentChange = { ...change, path: "tests/t.R", agentId: "ag1" };
    const agents = [{ id: "ag1", label: "test-writer" }];
    const short = render(withConfig(<TurnFilesCard summary={summaryOf([change, agentChange], { agents })} />, {}, {}));
    const group = short.container.querySelector("[data-slot=aui_turn_files_group][data-kind=agent]");
    expect(group?.textContent).toBe("Agent test-writer");
    cleanup();
    const long = render(withConfig(<TurnFilesCard summary={summaryOf([...many.slice(0, 3), { ...agentChange, added: 99 }], { agents })} />, {}, {}));
    expect(long.container.querySelector("[data-slot=aui_turn_files_group]")).toBeNull();
    expect(long.container.querySelector("[data-slot=aui_turn_file_tag]")?.textContent).toBe("test-writer");
    expect(long.container.textContent).toContain("1 by agent");
  });
  it("says when command changes were not checked and offers Check now", () => {
    const sent: unknown[] = [];
    const store = createTurnFilesStore((request) => sent.push(request));
    store.start({ threadId: "t1", bashKey: "b1", startedAt: Date.now(), exclude: [], bashCount: 3 });
    store.accept({ requestId: (sent[0] as { requestId: string }).requestId, ok: false, status: "timeout" });
    const view = render(withConfig(<TurnFilesCard summary={summaryOf([change], { bashKey: "b1", bashCount: 3 })} />,
      { currentThreadId: "t1", turnFiles: { store, agentFiles: {} } }, { project: "/p" }));
    expect(view.container.textContent).toContain("Bash ran 3 commands. git status timed out twice, so other changes made by commands were not checked.");
    fireEvent.click(view.getByRole("button", { name: "Check now" }));
    expect(sent).toHaveLength(2);
    act(() => store.accept({ requestId: (sent[1] as { requestId: string }).requestId, ok: true, elapsedMs: 270,
      files: [{ path: "R/utils.R", added: 3, removed: 5 }] }));
    const command = view.container.querySelector("[data-slot=aui_turn_file][data-source=command]");
    expect(command?.getAttribute("data-path")).toBe("/p/R/utils.R");
    expect(view.container.textContent).toContain("(0.27 s)");
    expect(view.container.querySelector("[data-slot=aui_turn_files_group][data-kind=command]")?.textContent).toBe("Changed by commands");
    store.clear();
  });
  it("lists a binary file found by mtime while git runs again, and after git times out (0.5.8.9041)", () => {
    const sent: Array<{ requestId: string }> = [];
    const store = createTurnFilesStore((request) => sent.push(request));
    store.start({ threadId: "t1", bashKey: "b1", startedAt: Date.now(), exclude: [], bashCount: 1, candidates: ["docs/x.png"] });
    const summary = summaryOf([], { bashKey: "b1", bashCount: 1, mentions: ["docs/x.png", "R/other.R"] });
    const config = { currentThreadId: "t1", turnFiles: { store, agentFiles: {} }, onOpenFile: () => {} };
    const view = render(withConfig(<TurnFilesCard summary={summary} />, config, { project: "/p" }));
    // While the check runs, nothing claims a mention is unchanged.
    expect(view.container.querySelector("[data-slot=aui_turn_mentions]")).toBeNull();
    const file = { path: "docs/x.png", created: false, binary: true, via: "mtime" };
    act(() => store.accept({ requestId: sent[0].requestId, ok: false, partial: true, status: "retrying", files: [file] }));
    const row = () => view.container.querySelector("[data-slot=aui_turn_file][data-source=command]");
    expect(row()?.getAttribute("data-path")).toBe("/p/docs/x.png");
    expect(row()?.textContent).toContain("binary");
    expect(row()?.textContent).not.toMatch(/\+\d/);
    expect(view.container.textContent).toContain("git status is still running");
    act(() => store.accept({ requestId: sent[0].requestId, ok: false, status: "timeout", files: [file], elapsedMs: 22_000 }));
    expect(row()?.getAttribute("data-path")).toBe("/p/docs/x.png");
    expect(view.container.textContent).toContain("git status timed out twice (22.00 s)");
    expect(view.container.textContent).toContain("by modification time");
    expect(view.getByRole("button", { name: "Check now" })).toBeTruthy();
    // The mentions row is back; the changed png is not among "Mentioned, not changed".
    expect(view.container.querySelector("[data-slot=aui_turn_mentions]")).not.toBeNull();
    expect(mentionedNotChanged(summary, buildTurnRows(summary, {}, [file], "/p"), "/p")).toEqual(["R/other.R"]);
    store.clear();
  });
  // 0.5.8.9033: a file outside the project shows its absolute path; a long one is
  // shortened in the middle to the measured width and never pushes the counts or
  // Preview ↗ off the line.
  describe("long paths outside the project", () => {
    const outside = "/home/user.name/.claude/projects/-data-proj-workspace-users-user-name-shinyAssistantUI/memory/local-r-no-ide-ipc.md";
    const longChange = { ...change, path: outside, added: 1, removed: 1 };
    let width = 260;
    const observed: Element[] = [];
    beforeEach(() => {
      observed.length = 0;
      vi.stubGlobal("ResizeObserver", class {
        constructor(private callback: ResizeObserverCallback) {}
        observe(target: Element) {
          observed.push(target);
          this.callback([{ target, contentRect: { width } } as unknown as ResizeObserverEntry], this as unknown as ResizeObserver);
        }
        disconnect() {}
        unobserve() {}
      });
    });
    afterEach(() => vi.unstubAllGlobals());
    const nameOf = (row: Element | null | undefined) => row?.querySelector("[data-slot=aui_turn_file_name]")?.textContent ?? "";
    it("keeps the single line on one row with the counts and Preview at the end", () => {
      width = 220;
      const view = render(withConfig(<TurnFilesCard summary={summaryOf([longChange])} />, { onOpenFile: () => {} }, { project: "/data/proj" }));
      const row = view.container.querySelector("[data-slot=aui_turn_file][data-layout=single]");
      const line = row?.querySelector("[data-slot=aui_turn_file_line]");
      expect(line?.className).toContain("flex-nowrap");
      expect(line?.className).not.toContain("flex-wrap ");
      const name = line?.querySelector("[data-open-file]");
      expect(name?.getAttribute("title")).toBe(outside);
      expect(name?.className).toMatch(/\bflex-1\b/);
      expect(name?.className).toMatch(/\bmin-w-0\b/);
      expect(observed).toContain(name);
      const shown = nameOf(row);
      expect(shown).toBe("/home/…/local-r-no-ide-ipc.md");
      expect(shown.length * 7).toBeLessThanOrEqual(220);
      // Counts and Preview ↗ are children of the same line, after the name, and never shrink.
      const children = [...(line?.children ?? [])];
      const delta = line?.querySelector("[data-slot=aui_turn_file_delta]");
      const preview = line?.querySelector("[data-slot=aui_turn_file_preview]");
      expect(children.indexOf(delta as Element)).toBeGreaterThan(children.indexOf(name as Element));
      expect(children.indexOf(preview as Element)).toBe(children.length - 1);
      expect(delta?.className).toMatch(/\bshrink-0\b/);
      expect(preview?.className).toMatch(/\bshrink-0\b/);
      expect(delta?.textContent).toBe("+1−1");
    });
    it("shortens more when the column gets narrower and shows the whole path when it fits", () => {
      width = 1200;
      const wide = render(withConfig(<TurnFilesCard summary={summaryOf([longChange])} />, {}, { project: "/data/proj" }));
      expect(nameOf(wide.container.querySelector("[data-slot=aui_turn_file]"))).toBe(outside);
      cleanup();
      width = 252;
      const narrow = render(withConfig(<TurnFilesCard summary={summaryOf([longChange])} />, {}, { project: "/data/proj" }));
      expect(nameOf(narrow.container.querySelector("[data-slot=aui_turn_file]"))).toBe("/home/…/memory/local-r-no-ide-ipc.md");
    });
    it("shortens rows and the rows behind Show N more the same way; project files stay relative", () => {
      width = 252;
      const inside = { ...change, path: "/data/proj/R/app.R" };
      const rowsView = render(withConfig(<TurnFilesCard summary={summaryOf([inside, longChange])} />, {}, { project: "/data/proj" }));
      const longRow = rowsView.container.querySelector(`[data-slot=aui_turn_file][data-path="${outside}"]`);
      expect(nameOf(longRow)).toBe("/home/…/memory/local-r-no-ide-ipc.md");
      expect(longRow?.querySelector(".aui-turn-dir")).toBeNull();
      const insideRow = rowsView.container.querySelector('[data-slot=aui_turn_file][data-path="/data/proj/R/app.R"]');
      expect(nameOf(insideRow)).toBe("R/app.R");
      cleanup();
      const filler = Array.from({ length: 4 }, (_, i) => ({ ...change, path: `R/f${i}.R`, added: 50 + i }));
      const folded = render(withConfig(<TurnFilesCard summary={summaryOf([...filler, longChange])} />, {}, { project: "/data/proj" }));
      expect(folded.container.querySelector(`[data-path="${outside}"]`)).toBeNull();
      fireEvent.click(folded.getByRole("button", { name: "Show 2 more" }));
      const shownRow = folded.container.querySelector(`[data-slot=aui_turn_file][data-path="${outside}"]`);
      expect(nameOf(shownRow)).toBe("/home/…/memory/local-r-no-ide-ipc.md");
      expect(shownRow?.querySelector("[data-slot=aui_turn_file_preview]")?.className).toMatch(/\bshrink-0\b/);
    });
  });
  // 0.5.8.9038: "Show N more" flickered. A new row painted the end-truncated path, then
  // the middle-shortened one (the observer's first callback renders after the paint),
  // and the thread's bottom follow scrolled the card up one frame after it grew.
  describe("Show N more without a second frame", () => {
    const outside = "/home/user.name/.claude/projects/-data-proj-workspace-users-user-name-shinyAssistantUI/memory/local-r-no-ide-ipc.md";
    const filler = Array.from({ length: 4 }, (_, i) => ({ ...change, path: `R/f${i}.R`, added: 50 + i }));
    const longChange = { ...change, path: outside, added: 1, removed: 1 };
    let observers = 0;
    let observedCount = 0;
    beforeEach(() => {
      observers = 0;
      observedCount = 0;
      // An observer that never reports: only the measure before paint can shorten the path.
      vi.stubGlobal("ResizeObserver", class {
        constructor() { observers += 1; }
        observe() { observedCount += 1; }
        unobserve() {}
        disconnect() {}
      });
      vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(function (this: HTMLElement) {
        const width = this.hasAttribute("data-open-file") || this.title ? 252 : 0;
        return { width, height: 20, top: 0, left: 0, right: width, bottom: 20, x: 0, y: 0, toJSON: () => ({}) } as DOMRect;
      });
    });
    afterEach(() => { vi.unstubAllGlobals(); vi.restoreAllMocks(); });
    it("commits the shortened path with the first render of the new rows, one observer per card", () => {
      const view = render(withConfig(<TurnFilesCard summary={summaryOf([...filler, longChange])} />, {}, { project: "/data/proj" }));
      expect(observers).toBe(1);
      // The click is one task: no paint can happen before this check, and the observer
      // above never reports, so the text comes from the measure before paint.
      fireEvent.click(view.getByRole("button", { name: "Show 2 more" }));
      const name = view.container.querySelector(`[data-path="${outside}"] [data-slot=aui_turn_file_name]`);
      expect(name?.textContent).toBe("/home/…/memory/local-r-no-ide-ipc.md");
      expect(observers).toBe(1);
      expect(observedCount).toBe(5);
      expect(name?.className).toMatch(/\btruncate\b/);
    });
    it("Show N more stops the thread's bottom follow; Show fewer leaves it", () => {
      const following = { current: true };
      const viewport = document.createElement("div");
      viewport.setAttribute("data-slot", "aui_thread-viewport");
      document.body.appendChild(viewport);
      const unregister = registerViewportFollowing(viewport, following);
      const view = render(withConfig(<TurnFilesCard summary={summaryOf([...filler, longChange])} />, {}, { project: "/data/proj" }),
        { container: viewport });
      fireEvent.click(view.getByRole("button", { name: "Show 2 more" }));
      expect(following.current).toBe(false);
      following.current = true;
      fireEvent.click(view.getByRole("button", { name: "Show fewer" }));
      expect(following.current).toBe(true);
      unregister();
      viewport.remove();
    });
  });
  it("renders nothing without changes or without the preview feature", () => {
    expect(render(withConfig(<TurnFilesCard summary={summaryOf([])} />, {}, {})).container.textContent).toBe("");
    expect(render(withConfig(<TurnFilesCard summary={summaryOf([change])} />)).container.textContent).toBe("");
  });
});

describe("InlineFileRef", () => {
  const rows = buildTurnRows(summaryOf([{ ...change, path: "/p/R/summary.R" }]), {}, [], "/p");
  const refView = (resolved: string, refs: boolean) => render(
    <div className="aui-root">
      {withConfig(
        <TurnRefsContext.Provider value={refs ? { rows, project: "/p" } : null}>
          <InlineFileRef path="R/summary.R" resolved={resolved}
            render={(changed) => <code data-testid="ref" data-changed={changed ? "yes" : "no"}>R/summary.R</code>} />
        </TurnRefsContext.Provider>,
        { onOpenFile: () => {} }, { open: openSpy, project: "/p" },
      )}
    </div>);
  const openSpy = vi.fn();
  it("marks a reference to a changed file and previews it with its diff", () => {
    const view = refView("/p/R/summary.R", true);
    expect(view.getByTestId("ref").getAttribute("data-changed")).toBe("yes");
    fireEvent.click(view.getByRole("button", { name: "Preview /p/R/summary.R" }));
    expect(openSpy).toHaveBeenCalledWith("/p/R/summary.R", expect.objectContaining({ view: "changes" }));
  });
  it("shows a hover card on keyboard focus", () => {
    vi.useFakeTimers();
    const view = refView("/p/data/spec.csv", true);
    fireEvent.focus(view.getByTestId("ref"));
    act(() => { vi.advanceTimersByTime(10); });
    const card = document.querySelector("[data-slot=aui_file_ref_card]");
    expect(card?.textContent).toContain("not changed this turn");
    expect(card?.textContent).toContain("Open in RStudio");
    vi.useRealTimers();
  });
  it("clicking an image name opens the Files preview, not RStudio (0.5.8.9040)", () => {
    vi.useFakeTimers();
    const openFile = vi.fn();
    const preview = vi.fn();
    const view = render(
      <div className="aui-root">
        {withConfig(
          <InlineFileRef path="docs/shot.png" resolved="/p/docs/shot.png"
            render={(_changed, previewImage) => (
              <code data-testid="img-ref" onClick={previewImage ?? (() => openFile("/p/docs/shot.png"))}>docs/shot.png</code>
            )} />,
          { onOpenFile: openFile }, { open: preview, project: "/p" },
        )}
      </div>);
    fireEvent.click(view.getByTestId("img-ref"));
    expect(preview).toHaveBeenCalledWith("/p/docs/shot.png", expect.anything());
    expect(openFile).not.toHaveBeenCalled();
    expect(view.getByRole("button", { name: "Preview /p/docs/shot.png" })).toBeTruthy();
    fireEvent.focus(view.getByTestId("img-ref"));
    act(() => { vi.advanceTimersByTime(10); });
    expect(document.querySelector("[data-slot=aui_file_ref_card_open]")).toBeNull();
    vi.useRealTimers();
  });
  it("the hover card of an image offers Show in Files pane (0.5.8.9041)", () => {
    vi.useFakeTimers();
    const reveal = vi.fn();
    const view = render(
      <div className="aui-root">
        {withConfig(
          <InlineFileRef path="docs/shot.svg" resolved="/p/docs/shot.svg" render={() => <code data-testid="svg-ref">docs/shot.svg</code>} />,
          { onOpenFile: () => {}, onRevealFile: reveal }, { open: () => {}, project: "/p" },
        )}
      </div>);
    fireEvent.focus(view.getByTestId("svg-ref"));
    act(() => { vi.advanceTimersByTime(10); });
    expect(document.querySelector("[data-slot=aui_file_ref_card_open]")).toBeNull();
    fireEvent.click(document.querySelector("[data-slot=aui_file_ref_card_reveal]")!);
    expect(reveal).toHaveBeenCalledWith("/p/docs/shot.svg");
    vi.useRealTimers();
  });
  it("a text file keeps its click and gets no preview override", () => {
    const seen: unknown[] = [];
    refView("/p/R/summary.R", false);
    render(withConfig(<InlineFileRef path="R/a.R" resolved="/p/R/a.R"
      render={(_c, previewImage) => { seen.push(previewImage); return <code>R/a.R</code>; }} />,
      { onOpenFile: () => {} }, { open: () => {}, project: "/p" }));
    expect(seen.every((x) => x === undefined)).toBe(true);
  });
  it("never offers a preview of a credentials file", () => {
    const view = refView("/p/.Renviron", true);
    expect(view.queryByRole("button", { name: /^Preview/ })).toBeNull();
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
    expect(open).toHaveBeenCalledWith("app.R", expect.not.objectContaining({ view: expect.anything() }));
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
  current: { path: "app.R", view: null, change, result: textResult }, recent: ["app.R"], ...over,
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
    expect(setView).toHaveBeenCalledWith("changes");
    cleanup();
    const diff = render(withConfig(<FilesTab state={state({ current: { path: "app.R", view: "changes", change, result: textResult } })}
      setView={() => {}} openRecent={() => {}} />));
    expect(diff.container.querySelectorAll("[data-diff=add]")).toHaveLength(2);
    expect(diff.container.querySelectorAll("[data-diff=del]")).toHaveLength(1);
  });
  it("renders HTML only in a sandbox without scripts, image as img, binary as a note", () => {
    const html: FilePreviewResult = { ...textResult, path: "r.html", render: "html", content: "<script>alert(1)</script><h1>x</h1>" };
    const view = render(withConfig(<FilesTab state={state({ current: { path: "r.html", view: "rendered", result: html } })}
      setView={() => {}} openRecent={() => {}} />));
    const frame = view.container.querySelector("iframe")!;
    expect(frame.getAttribute("sandbox")).toBe("");
    expect(frame.getAttribute("srcdoc")).toContain("<h1>x</h1>");
    cleanup();
    const img = render(withConfig(<FilesTab state={state({ current: { path: "p.png", view: null,
      result: { ok: true, path: "p.png", resolvedPath: "/p/p.png", kind: "image", dataUri: "data:image/png;base64,AA==" } } })}
      setView={() => {}} openRecent={() => {}} />));
    expect(img.container.querySelector("img")?.getAttribute("src")).toBe("data:image/png;base64,AA==");
    cleanup();
    const bin = render(withConfig(<FilesTab state={state({ current: { path: "d.bin", view: null,
      result: { ok: true, path: "d.bin", resolvedPath: "/p/d.bin", kind: "binary" } } })}
      setView={() => {}} openRecent={() => {}} />, { onOpenFile: () => {} }));
    expect(bin.container.textContent).toContain("cannot be previewed");
    expect(bin.getAllByRole("button", { name: /Open .* in RStudio/ }).length).toBeGreaterThan(0);
  });
  it("lists recent files and reports read errors", () => {
    const openRecent = vi.fn();
    const view = render(withConfig(<FilesTab state={state({
      current: { path: "x.R", view: null, result: { ok: false, path: "x.R", error: "outside_project" } },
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

// 0.5.8.9035: the Files header has a Download link when R sent one.
describe("FilesTab download (0.5.8.9035)", () => {
  const url = `session/abc/dataobj/chat_input-file-download?w=&nonce=n1&token=${"a".repeat(32)}`;
  it("accepts only Shiny data-object links that end in a token", () => {
    expect(parseDownloadUrl(url)).toBe(url);
    expect(parseDownloadUrl("https://evil.example/x?token=" + "a".repeat(32))).toBeUndefined();
    expect(parseDownloadUrl("javascript:alert(1)")).toBeUndefined();
    expect(parseDownloadUrl("session/abc/dataobj/x?w=&token=short")).toBeUndefined();
    expect(parseDownloadUrl("/session/abc/dataobj/x?w=&token=" + "a".repeat(32))).toBeUndefined();
    expect(parseDownloadUrl(42)).toBeUndefined();
  });

  it("an image's header offers Show in Files pane instead of Open in RStudio (0.5.8.9041)", () => {
    const reveal = vi.fn();
    const open = vi.fn();
    const imageState = (path: string) => state({ current: { path, view: null,
      result: { ok: true, path, resolvedPath: `/p/${path}`, kind: "image", dataUri: "data:image/png;base64,AA==" } } });
    for (const path of ["docs/x.png", "fig/a.svg"]) {
      const view = render(withConfig(<FilesTab state={imageState(path)} setView={() => {}} openRecent={() => {}} />,
        { onOpenFile: open, onRevealFile: reveal }));
      expect(view.container.querySelector("[data-slot=aui_file_open_rstudio]")).toBeNull();
      fireEvent.click(view.getByRole("button", { name: `Show ${path} in the Files pane` }));
      expect(reveal).toHaveBeenLastCalledWith(path);
      cleanup();
    }
    expect(open).not.toHaveBeenCalled();
    // Without the reveal callback an image offers neither.
    const plain = render(withConfig(<FilesTab state={imageState("docs/x.png")} setView={() => {}} openRecent={() => {}} />, { onOpenFile: open }));
    expect(plain.container.querySelector("[data-slot=aui_file_open_rstudio]")).toBeNull();
    expect(plain.container.querySelector("[data-slot=aui_file_reveal]")).toBeNull();
    cleanup();
    const text = render(withConfig(<FilesTab state={state({})} setView={() => {}} openRecent={() => {}} />, { onOpenFile: open, onRevealFile: reveal }));
    expect(text.container.querySelector("[data-slot=aui_file_open_rstudio]")).not.toBeNull();
    expect(text.container.querySelector("[data-slot=aui_file_reveal]")).toBeNull();
  });

  it("shows a Download file link next to Open in RStudio, only with a link", () => {
    const withLink = render(withConfig(<FilesTab state={state({ current: { path: "data.csv", view: null,
      result: { ok: true, path: "data.csv", resolvedPath: "/p/data.csv", kind: "binary", downloadUrl: url } } })}
      setView={() => {}} openRecent={() => {}} />, { onOpenFile: () => {} }));
    const link = withLink.getByRole("link", { name: "Download file" });
    expect(link.getAttribute("href")).toBe(url);
    expect(link.getAttribute("download")).toBe("data.csv");
    expect(link.parentElement?.querySelector("[data-slot=aui_file_open_rstudio]")).not.toBeNull();
    cleanup();
    const without = render(withConfig(<FilesTab state={state({ current: { path: "data.csv", view: null,
      result: { ok: true, path: "data.csv", resolvedPath: "/p/data.csv", kind: "binary" } } })}
      setView={() => {}} openRecent={() => {}} />, { onOpenFile: () => {} }));
    expect(without.queryByRole("link", { name: "Download file" })).toBeNull();
  });
});
