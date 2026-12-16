// @vitest-environment jsdom
// 0.5.8.9050: the eye on a folder reference outside the project lists the folder in
// the Files tab (one level, read-only); a file in the list opens the file preview.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, renderHook } from "@testing-library/react";
import { FilesTab, FilePreviewContext, useFilePreviewStore, type FilePreviewApi, type FilePreviewState } from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import { createFilePreviewClient, parseDirList, type DirListResult } from "./file-preview";

afterEach(() => cleanup());

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
};
const withConfig = (ui: React.ReactNode, extra: Record<string, unknown> = {}) => (
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  <ShinyConfigContext.Provider value={{ ...(baseConfig as any), ...extra }}>
    <FilePreviewContext.Provider value={{ enabled: true, project: "/project", open: () => {} } as FilePreviewApi}>{ui}</FilePreviewContext.Provider>
  </ShinyConfigContext.Provider>
);

const listing: DirListResult = {
  ok: true, path: "/data/outside/", resolvedPath: "/data/outside", total: 4, truncated: false,
  entries: [
    { name: "a.txt", dir: false, size: 2048, mtime: Date.UTC(2026, 11, 14, 9, 30) },
    { name: "B.csv", dir: false, size: 10 },
    { name: "credentials", dir: false, size: 5, sensitive: true },
    { name: "sub", dir: true },
  ],
};
const dirState = (dir: DirListResult | "loading"): FilePreviewState => ({
  current: { path: "/data/outside/", view: null, dir }, recent: ["/data/outside/"],
});

describe("parseDirList", () => {
  it("keeps valid entries only and caps them at 500", () => {
    const entries = [
      { name: "ok.R", dir: false, size: 3, mtime: 1 },
      { name: "../x", dir: false }, { name: "a/b", dir: false }, { name: "", dir: false }, { name: 5, dir: false },
      { name: "d", dir: true, size: -1 },
      ...Array.from({ length: 600 }, (_, i) => ({ name: `f${i}`, dir: false })),
    ];
    const out = parseDirList("/x/", { ok: true, kind: "dir", resolvedPath: "/x", entries, total: 606, truncated: true });
    expect(out.ok).toBe(true);
    if (!out.ok) return;
    expect(out.entries).toHaveLength(500);
    expect(out.entries[0]).toEqual({ name: "ok.R", dir: false, size: 3, mtime: 1 });
    expect(out.entries[1]).toEqual({ name: "d", dir: true });
    expect(out.total).toBe(606);
    expect(out.truncated).toBe(true);
  });
  it("reports errors and rejects replies that are not folders", () => {
    expect(parseDirList("/x/", { ok: false, error: "sensitive" })).toEqual({ ok: false, path: "/x/", error: "sensitive" });
    expect(parseDirList("/x/", { ok: true, kind: "text", resolvedPath: "/x" })).toMatchObject({ ok: false, error: "list_failed" });
  });
});

describe("createFilePreviewClient.requestList", () => {
  it("sends op list on the file-preview channel and parses the reply", async () => {
    const sent: Array<Record<string, unknown>> = [];
    const client = createFilePreviewClient((request) => sent.push(request));
    const result = client.requestList({ threadId: "t", project: "/project" }, "/data/outside");
    expect(sent[0]).toMatchObject({ version: 1, threadId: "t", project: "/project", path: "/data/outside", op: "list" });
    client.accept({ requestId: sent[0].requestId, ok: true, kind: "dir", resolvedPath: "/data/outside",
      entries: [{ name: "a", dir: false, size: 1 }], total: 1, truncated: false });
    await expect(result).resolves.toMatchObject({ ok: true, resolvedPath: "/data/outside", entries: [{ name: "a", dir: false, size: 1 }] });
  });
});

describe("useFilePreviewStore.openDir", () => {
  it("shows the folder, then a file from it, and keeps both in Recent", async () => {
    const list = vi.fn(async () => listing);
    const request = vi.fn(async (_scope: unknown, path: string) => ({ ok: true as const, path, resolvedPath: path, kind: "text" as const, content: "x" }));
    const { result } = renderHook(() => useFilePreviewStore({ request, requestList: list }, { threadId: "t" }));
    await act(async () => { result.current.openDir("/data/outside/"); });
    expect(list).toHaveBeenCalledWith({ threadId: "t" }, "/data/outside/");
    expect(result.current.state.current?.dir).toEqual(listing);
    await act(async () => { result.current.open("/data/outside/a.txt"); });
    expect(result.current.state.current?.dir).toBeUndefined();
    expect(result.current.state.recent).toEqual(["/data/outside/a.txt", "/data/outside/"]);
  });
});

describe("FilesTab folder view", () => {
  it("lists names, sizes and times; files preview, folders list, credentials do nothing", () => {
    const openFile = vi.fn();
    const openDir = vi.fn();
    const view = render(withConfig(<FilesTab state={dirState(listing)} setView={() => {}} openRecent={() => {}}
      openFile={openFile} openDir={openDir} />));
    const rows = [...view.container.querySelectorAll("[data-slot=aui_dir_list_row]")];
    // 0.5.8.9055: folders first, then files by name.
    expect(rows.map((row) => row.getAttribute("data-name"))).toEqual(["sub", "a.txt", "B.csv", "credentials"]);
    expect(rows[1].textContent).toContain("2 KB");
    expect(rows[1].querySelector("time")?.getAttribute("datetime")).toBe("2026-12-14T09:30:00.000Z");
    expect(view.container.querySelector("[data-slot=aui_files_tab]")?.textContent).toContain("/data/outside");
    fireEvent.click(rows[1].querySelector("button")!);
    expect(openFile).toHaveBeenCalledExactlyOnceWith("/data/outside/a.txt");
    fireEvent.click(rows[0].querySelector("button")!);
    expect(openDir).toHaveBeenCalledExactlyOnceWith("/data/outside/sub/");
    // aria-disabled (a disabled button gets no contextmenu event); a click does nothing.
    const secret = rows[3].querySelector("button") as HTMLButtonElement;
    expect(secret.getAttribute("aria-disabled")).toBe("true");
    fireEvent.click(secret);
    expect(openFile).toHaveBeenCalledTimes(1);
    expect(rows[1].querySelector("[data-slot=aui_file_tile]")?.getAttribute("data-kind")).toBe("txt");
    expect(rows[0].querySelector("[data-slot=aui_file_tile]")?.getAttribute("data-kind")).toBe("dir");
    expect(rows[3].querySelector("[data-slot=aui_file_tile]")?.getAttribute("data-kind")).toBe("key");
    expect(view.container.textContent).toContain("Read-only");
  });
  it("sorts by the clicked header; a second click reverses; folders stay on top", () => {
    const view = render(withConfig(<FilesTab state={dirState(listing)} setView={() => {}} openRecent={() => {}} />));
    const names = () => [...view.container.querySelectorAll("[data-slot=aui_dir_list_row]")].map((row) => row.getAttribute("data-name"));
    const header = (key: string) => view.container.querySelector(`[data-slot=aui_dir_list_sort][data-key=${key}]`)!;
    expect(header("name").getAttribute("aria-sort")).toBe("ascending");
    fireEvent.click(header("name"));
    expect(header("name").getAttribute("aria-sort")).toBe("descending");
    expect(names()[0]).toBe("sub");
    expect(names().slice(1)).toEqual(["credentials", "B.csv", "a.txt"]);
    fireEvent.click(header("size"));
    expect(header("size").getAttribute("aria-sort")).toBe("ascending");
    expect(header("name").getAttribute("aria-sort")).toBe("none");
    expect(names()[0]).toBe("sub");
  });
  it("says when the list is cut, empty, loading or refused", () => {
    const cut = render(withConfig(<FilesTab state={dirState({ ...listing, total: 812, truncated: true })} setView={() => {}} openRecent={() => {}} />));
    expect(cut.container.textContent).toContain("Showing the first 4 of 812 items");
    cleanup();
    const empty = render(withConfig(<FilesTab state={dirState({ ...listing, entries: [], total: 0 })} setView={() => {}} openRecent={() => {}} />));
    expect(empty.container.textContent).toContain("This folder is empty.");
    cleanup();
    const loading = render(withConfig(<FilesTab state={dirState("loading")} setView={() => {}} openRecent={() => {}} />));
    expect(loading.container.textContent).toContain("Reading");
    cleanup();
    const refused = render(withConfig(<FilesTab state={dirState({ ok: false, path: "/x/", error: "sensitive" })} setView={() => {}} openRecent={() => {}} />));
    expect(refused.getByRole("alert").textContent).toContain("credentials");
  });
});
