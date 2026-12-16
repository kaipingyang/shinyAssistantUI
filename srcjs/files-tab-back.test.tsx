// @vitest-environment jsdom
// 0.5.8.9057: the Files tab goes Back to the previous folder / file (cached, no request),
// and its path line is a breadcrumb whose folders list in the Files tab.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, renderHook } from "@testing-library/react";
import {
  FilesTab, FilePreviewContext, useFilePreviewStore, type FilePreviewApi, type FilePreviewState, type FilesTabNav,
} from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import type { DirListResult, FilePreviewResult } from "./file-preview";

afterEach(() => cleanup());

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
};
const withConfig = (ui: React.ReactNode) => (
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  <ShinyConfigContext.Provider value={baseConfig as any}>
    <FilePreviewContext.Provider value={{ enabled: true, project: "/project", open: () => {} } as FilePreviewApi}>
      <div data-slot="aui_inspector">{ui}</div>
    </FilePreviewContext.Provider>
  </ShinyConfigContext.Provider>
);

const HOME = "/home/u";
const listingOf = (path: string, names: string[]): DirListResult => ({
  ok: true, path, resolvedPath: path.replace(/^~/, HOME).replace(/\/+$/, ""), total: names.length, truncated: false,
  entries: names.map((name) => ({ name, dir: !name.includes("."), size: 1 })),
});
const fileOf = (path: string): FilePreviewResult => ({ ok: true, path, resolvedPath: path.replace(/^~/, HOME), kind: "text", content: "x" });

function setup() {
  const requestList = vi.fn(async (_scope: unknown, path: string) => listingOf(path, ["sub", "a.txt"]));
  const request = vi.fn(async (_scope: unknown, path: string) => fileOf(path));
  const hook = renderHook(() => useFilePreviewStore({ request, requestList }, { threadId: "t" }));
  return { hook, request, requestList };
}

describe("useFilePreviewStore Back history", () => {
  it("goes back to the folder from a file in it without asking R again", async () => {
    const { hook, requestList, request } = setup();
    await act(async () => { hook.result.current.openDir("~/pwb_runs/old/"); });
    expect(hook.result.current.state.history?.length ?? 0).toBe(0);
    await act(async () => { hook.result.current.open("~/pwb_runs/old/a.txt"); });
    expect(hook.result.current.state.history?.length).toBe(1);
    expect(request).toHaveBeenCalledTimes(1);
    await act(async () => { hook.result.current.nav.back(); });
    const current = hook.result.current.state.current!;
    expect(current.path).toBe("~/pwb_runs/old/");
    expect(current.dir).toEqual(listingOf("~/pwb_runs/old/", ["sub", "a.txt"]));
    expect(requestList).toHaveBeenCalledTimes(1);
    expect(hook.result.current.state.history?.length).toBe(0);
    // Back with nothing behind does nothing.
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current?.path).toBe("~/pwb_runs/old/");
  });
  it("is repeatable: folder, sub folder, file, then back twice", async () => {
    const { hook } = setup();
    await act(async () => { hook.result.current.openDir("/data/x/"); });
    await act(async () => { hook.result.current.openDir("/data/x/sub/"); });
    await act(async () => { hook.result.current.open("/data/x/sub/a.txt"); });
    expect(hook.result.current.state.history?.length).toBe(2);
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current?.path).toBe("/data/x/sub/");
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current?.path).toBe("/data/x/");
    expect(hook.result.current.state.history?.length).toBe(0);
  });
  it("restores the listing's scroll position and sort, and keeps the file's view", async () => {
    const { hook } = setup();
    await act(async () => { hook.result.current.openDir("/data/x/"); });
    act(() => { hook.result.current.nav.noteScroll(240); hook.result.current.nav.noteSort({ key: "size", desc: true }); });
    await act(async () => { hook.result.current.open("/data/x/a.txt", { view: "source" }); });
    await act(async () => { hook.result.current.openDir("/data/x/sub/"); });
    // A new folder keeps the last sort (as before) but starts at the top.
    expect(hook.result.current.state.current?.sort).toEqual({ key: "size", desc: true });
    expect(hook.result.current.state.current?.scrollTop ?? 0).toBe(0);
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current?.view).toBe("source");
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current).toMatchObject({ path: "/data/x/", scrollTop: 240, sort: { key: "size", desc: true } });
  });
  it("opening the shown path again adds no entry; reset clears the history", async () => {
    const { hook } = setup();
    await act(async () => { hook.result.current.openDir("/data/x/"); });
    await act(async () => { hook.result.current.openDir("/data/x"); });
    expect(hook.result.current.state.history?.length ?? 0).toBe(0);
    await act(async () => { hook.result.current.open("/data/x/a.txt"); });
    act(() => { hook.result.current.reset(); });
    expect(hook.result.current.state.history?.length ?? 0).toBe(0);
    act(() => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current).toBeNull();
  });
  it("asks again on Back when the entry never finished loading", async () => {
    let resolveFirst: (value: DirListResult) => void = () => {};
    const requestList = vi.fn((_scope: unknown, path: string) => (requestList.mock.calls.length === 1
      ? new Promise<DirListResult>((resolve) => { resolveFirst = resolve; })
      : Promise.resolve(listingOf(path, ["b.txt"]))));
    const request = vi.fn(async (_scope: unknown, path: string) => fileOf(path));
    const { result } = renderHook(() => useFilePreviewStore({ request, requestList }, { threadId: "t" }));
    act(() => { result.current.openDir("/slow/"); });
    await act(async () => { result.current.open("/slow/a.txt"); });
    resolveFirst(listingOf("/slow/", ["late.txt"]));
    await act(async () => { result.current.nav.back(); });
    expect(requestList).toHaveBeenCalledTimes(2);
    expect(result.current.state.current?.dir).toEqual(listingOf("/slow/", ["b.txt"]));
  });
  it("Refresh lists the shown folder again", async () => {
    const { hook, requestList } = setup();
    await act(async () => { hook.result.current.openDir("/data/x/"); });
    await act(async () => { hook.result.current.nav.refresh(); });
    expect(requestList).toHaveBeenCalledTimes(2);
    expect(hook.result.current.state.history?.length ?? 0).toBe(0);
  });
  it("learns the home folder from a ~/ listing", async () => {
    const { hook } = setup();
    await act(async () => { hook.result.current.openDir("~/pwb_runs/"); });
    expect(hook.result.current.state.home).toBe(HOME);
  });
});

const behind = (n: number) => Array.from({ length: n }, () => ({ path: "/prev/", view: null }));
const nav = (): FilesTabNav => ({ back: vi.fn(), refresh: vi.fn(), noteScroll: vi.fn(), noteSort: vi.fn(), noteClosed: vi.fn() });
const dirState = (path: string, extra: Partial<FilePreviewState> = {}): FilePreviewState => ({
  current: { path, view: null, dir: listingOf(path, ["sub", "a.txt"]) }, recent: [path], ...extra,
});

describe("FilesTab Back button", () => {
  it("is disabled with nothing behind and goes back when there is", () => {
    const handlers = nav();
    const view = render(withConfig(<FilesTab state={dirState("/data/x/")} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    const back = view.getByRole("button", { name: "Back" }) as HTMLButtonElement;
    expect(back.disabled).toBe(true);
    cleanup();
    const again = render(withConfig(<FilesTab state={dirState("/data/x/", { history: behind(2) })} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    fireEvent.click(again.getByRole("button", { name: "Back" }));
    expect(handlers.back).toHaveBeenCalledTimes(1);
  });
  it("Alt+Left inside the drawer goes back, but not from a text field", () => {
    const handlers = nav();
    const view = render(withConfig(<><input aria-label="filter" /><FilesTab state={dirState("/data/x/", { history: behind(1) })} setView={() => {}} openRecent={() => {}} nav={handlers} /></>));
    fireEvent.keyDown(view.getByRole("button", { name: "Back" }), { key: "ArrowLeft", altKey: true });
    expect(handlers.back).toHaveBeenCalledTimes(1);
    fireEvent.keyDown(view.getByRole("textbox", { name: "filter" }), { key: "ArrowLeft", altKey: true });
    expect(handlers.back).toHaveBeenCalledTimes(1);
    fireEvent.keyDown(document.body, { key: "ArrowLeft", altKey: true });
    expect(handlers.back).toHaveBeenCalledTimes(1);
  });
  it("a file preview has the Back button too", () => {
    const handlers = nav();
    const state: FilePreviewState = { current: { path: "/data/x/a.txt", view: null, result: fileOf("/data/x/a.txt") }, recent: [], history: behind(1) };
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    fireEvent.click(view.getByRole("button", { name: "Back" }));
    expect(handlers.back).toHaveBeenCalledTimes(1);
  });
  it("restores the scroll position of a listing and reports scrolling", () => {
    const handlers = nav();
    const state = dirState("/data/x/");
    state.current!.scrollTop = 180;
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    const scroller = view.container.querySelector("[data-slot=aui_files_scroll]") as HTMLElement;
    expect(scroller.scrollTop).toBe(180);
    scroller.scrollTop = 40;
    fireEvent.scroll(scroller);
    expect(handlers.noteScroll).toHaveBeenLastCalledWith(40);
  });
  it("starts the listing with the entry's sort and reports changes", () => {
    const handlers = nav();
    const state = dirState("/data/x/");
    state.current!.sort = { key: "size", desc: false };
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    const header = (key: string) => view.container.querySelector(`[data-slot=aui_dir_list_sort][data-key=${key}]`)!;
    expect(header("size").getAttribute("aria-sort")).toBe("ascending");
    fireEvent.click(header("name"));
    expect(handlers.noteSort).toHaveBeenLastCalledWith({ key: "name", desc: false });
  });
  it("Refresh asks for the folder again", () => {
    const handlers = nav();
    const view = render(withConfig(<FilesTab state={dirState("/data/x/")} setView={() => {}} openRecent={() => {}} nav={handlers} />));
    fireEvent.click(view.getByRole("button", { name: "Refresh folder" }));
    expect(handlers.refresh).toHaveBeenCalledTimes(1);
  });
});

describe("FilesTab breadcrumb", () => {
  const crumbs = (root: HTMLElement) => [...root.querySelectorAll("[data-slot=aui_files_crumb]")];
  it("folder under home: ~ and parents are buttons that list in the Files tab; the current one is not", () => {
    const openDir = vi.fn();
    const state = dirState("~/pwb_runs/home_swap/old_1/", { home: HOME });
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} openDir={openDir} nav={nav()} />));
    const path = view.container.querySelector("[data-slot=aui_files_path]")!;
    expect(path.getAttribute("title")).toBe(`${HOME}/pwb_runs/home_swap/old_1`);
    expect(path.textContent).toBe("~/pwb_runs/home_swap/old_1/");
    const items = crumbs(view.container);
    expect(items.map((item) => item.textContent)).toEqual(["~", "pwb_runs", "home_swap", "old_1"]);
    expect(items.slice(0, 3).every((item) => item.tagName === "BUTTON")).toBe(true);
    expect(items[3].tagName).not.toBe("BUTTON");
    expect(items[3].getAttribute("aria-current")).toBe("location");
    fireEvent.click(items[1]);
    expect(openDir).toHaveBeenCalledExactlyOnceWith(`${HOME}/pwb_runs/`);
    fireEvent.click(items[0]);
    expect(openDir).toHaveBeenLastCalledWith(`${HOME}/`);
  });
  it("file preview: parent folders are clickable, then the file name", () => {
    const openDir = vi.fn();
    const state: FilePreviewState = { current: { path: "/data/x/a.txt", view: null, result: fileOf("/data/x/a.txt") }, recent: [] };
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} openDir={openDir} nav={nav()} />));
    const items = crumbs(view.container);
    expect(items.map((item) => item.textContent)).toEqual(["/", "data", "x", "a.txt"]);
    fireEvent.click(items[2]);
    expect(openDir).toHaveBeenCalledExactlyOnceWith("/data/x/");
    expect(view.container.querySelector("[data-slot=aui_files_path]")?.textContent).toBe("/data/x/a.txt");
  });
  it("without folder listing the crumbs are plain text", () => {
    const state: FilePreviewState = { current: { path: "/data/x/a.txt", view: null, result: fileOf("/data/x/a.txt") }, recent: [] };
    const view = render(withConfig(<FilesTab state={state} setView={() => {}} openRecent={() => {}} />));
    expect(crumbs(view.container).some((item) => item.tagName === "BUTTON")).toBe(false);
    expect(view.getByRole("button", { name: "Copy path" })).toBeTruthy();
  });
});

describe("Files tab sort across tab switches", () => {
  it("a folder opened after the Files tab closed starts with the default sort", async () => {
    const { hook } = setup();
    await act(async () => { hook.result.current.openDir("/data/x/"); });
    const view = render(withConfig(<FilesTab state={hook.result.current.state} setView={() => {}} openRecent={() => {}} nav={hook.result.current.nav} />));
    fireEvent.click(view.container.querySelector("[data-slot=aui_dir_list_sort][data-key=size]")!);
    view.unmount();
    await act(async () => { hook.result.current.openDir("/data/y/"); });
    expect(hook.result.current.state.current?.sort).toEqual({ key: "name", desc: false });
    await act(async () => { hook.result.current.nav.back(); });
    expect(hook.result.current.state.current?.sort).toEqual({ key: "size", desc: false });
  });
});
