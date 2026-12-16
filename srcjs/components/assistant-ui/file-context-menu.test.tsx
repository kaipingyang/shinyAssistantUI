// @vitest-environment jsdom
// 0.5.8.9055: the shared right-click menu on a Files tab row.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import { useRef } from "react";
import { FilesTab, FilePreviewContext, type FilePreviewApi, type FilePreviewState } from "./file-preview-ui";
import { FileMenuProvider, type FileMenuActions } from "./file-context-menu";
import { ShinyConfigContext } from "@/shiny-config-context";

afterEach(() => cleanup());

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
};
const state: FilePreviewState = {
  current: {
    path: "/project/R/", view: null,
    dir: { ok: true, path: "/project/R/", resolvedPath: "/project/R", total: 2, truncated: false,
      entries: [{ name: "app.R", dir: false, size: 3 }, { name: "sub", dir: true }] },
  },
  recent: [],
};

function Harness({ actions }: { actions: FileMenuActions }) {
  const root = useRef<HTMLDivElement>(null);
  return (
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    <ShinyConfigContext.Provider value={baseConfig as any}>
      <FilePreviewContext.Provider value={{ enabled: true, project: "/project", open: () => {} } as FilePreviewApi}>
        <FileMenuProvider actions={actions} container={root}>
          <div ref={root} className="aui-root">
            <FilesTab state={state} setView={() => {}} openRecent={() => {}} openFile={() => {}} openDir={() => {}} />
          </div>
        </FileMenuProvider>
      </FilePreviewContext.Provider>
    </ShinyConfigContext.Provider>
  );
}

const menu = () => document.querySelector("[data-slot=aui_file_menu]");
const ids = () => [...document.querySelectorAll("[data-slot=aui_file_menu_item]")].map((i) => i.getAttribute("data-action"));

describe("FileMenuProvider", () => {
  it("opens on right click with the file items and runs an action", async () => {
    const insert = vi.fn();
    const preview = vi.fn();
    const view = render(<Harness actions={{ preview, insert, canPreviewDir: () => true }} />);
    const row = view.container.querySelector("[data-slot=aui_dir_list_row][data-name='app.R'] button")!;
    fireEvent.contextMenu(row, { clientX: 20, clientY: 30 });
    await waitFor(() => expect(menu()).not.toBeNull());
    expect(menu()!.closest(".aui-root")).not.toBeNull();
    expect(ids()).toEqual(["preview", "copy-path", "copy-relative", "insert"]);
    fireEvent.click(document.querySelector("[data-action=insert]")!);
    expect(insert).toHaveBeenCalledExactlyOnceWith("@R/app.R");
    await waitFor(() => expect(menu()).toBeNull());
  });
  it("opens from Shift+F10, shows the folder items and closes on Esc", async () => {
    const view = render(<Harness actions={{ preview: vi.fn(), canPreviewDir: () => true }} />);
    const row = view.container.querySelector("[data-slot=aui_dir_list_row][data-name='sub'] button") as HTMLElement;
    row.focus();
    fireEvent.keyDown(row, { key: "F10", shiftKey: true });
    await waitFor(() => expect(menu()).not.toBeNull());
    expect(ids()).toEqual(["preview", "copy-path", "copy-relative", "download-zip"]);
    expect(document.querySelector("[data-action=download-zip]")!.hasAttribute("data-disabled")).toBe(true);
    const event = new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true });
    act(() => { menu()!.dispatchEvent(event); });
    expect(event.defaultPrevented).toBe(true);
    await waitFor(() => expect(menu()).toBeNull());
  });
});
