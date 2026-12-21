/** @vitest-environment jsdom */
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { DATES_MIN_WIDTH, ProjectTab } from "./project-tab";
import { createProjectTreeStore } from "@/project-tree";

afterEach(() => cleanup());
const flush = () => act(() => new Promise((resolve) => setTimeout(resolve, 0)));
const scope = { threadId: "t1", project: "/p" };

function storeWith(count: number) {
  const entries = [
    { name: ".env", path: ".env", type: "file", sensitive: true },
    { name: "link", path: "link", type: "file", link: true, outside: true },
    ...Array.from({ length: count }, (_, i) => ({ name: `f${i}.R`, path: `f${i}.R`, type: "file" })),
  ];
  const request = vi.fn(async (_scope: unknown, op: { op: string }) => op.op === "list"
    ? { ok: true, root: "/real/p", path: "", entries, total: entries.length, offset: 0, nextCursor: null, hiddenCount: 0 }
    : { ok: true, root: "/real/p", query: "f1", entries: [{ name: "f1.R", path: "f1.R", dir: "" }], incomplete: true, truncated: false });
  return { store: createProjectTreeStore({ request }), request };
}

describe("ProjectTab", () => {
  it("shows an empty state without a project", () => {
    const { store } = storeWith(0);
    const view = render(<ProjectTab store={store} scope={{ threadId: "t1" }} onPreview={() => {}} />);
    expect(view.container.textContent).toContain("no project folder");
  });

  it("renders only the visible rows of a large folder", async () => {
    const { store } = storeWith(5000);
    const view = render(<ProjectTab store={store} scope={scope} onPreview={() => {}} />);
    await flush();
    const tree = view.container.querySelector("[data-slot=aui_project_tree]")!;
    expect(tree.getAttribute("data-rows")).toBe("5002");
    expect(view.container.querySelectorAll("[data-slot=aui_project_row]").length).toBeLessThan(60);
  });

  it("previews files by absolute path and never previews credentials or outside links", async () => {
    const { store } = storeWith(3);
    const onPreview = vi.fn();
    const view = render(<ProjectTab store={store} scope={scope} onPreview={onPreview} />);
    await flush();
    const row = (path: string) => view.container.querySelector(`[data-slot=aui_project_row][data-path="${path}"]`)!;
    fireEvent.click(row(".env"));
    fireEvent.click(row("link"));
    expect(onPreview).not.toHaveBeenCalled();
    expect(row(".env").getAttribute("data-sensitive")).toBe("true");
    fireEvent.click(row("f1.R"));
    expect(onPreview).toHaveBeenCalledWith("/real/p/f1.R");
  });

  it("the filter shows a flat result list with the incomplete note", async () => {
    vi.useFakeTimers();
    const { store } = storeWith(3);
    const view = render(<ProjectTab store={store} scope={scope} onPreview={() => {}} />);
    fireEvent.change(view.container.querySelector("[data-slot=aui_project_filter]")!, { target: { value: "f1" } });
    await act(async () => { vi.advanceTimersByTime(250); });
    vi.useRealTimers();
    await flush();
    expect(view.container.querySelectorAll("[data-slot=aui_project_search_row]")).toHaveLength(1);
    expect(view.container.querySelector("[data-slot=aui_project_search_note]")?.textContent).toContain("incomplete");
  });

  it("0.5.8.9056: row dates hide below 360 px (the default 320 px drawer shows names only)", async () => {
    expect(DATES_MIN_WIDTH).toBe(360);
    let width = 320;
    const observers: Array<() => void> = [];
    vi.stubGlobal("ResizeObserver", class { constructor(cb: () => void) { observers.push(cb); } observe() {} disconnect() {} });
    const spy = vi.spyOn(HTMLElement.prototype, "clientWidth", "get").mockImplementation(() => width);
    try {
      const { store } = storeWith(3);
      const view = render(<ProjectTab store={store} scope={scope} onPreview={() => {}} />);
      await flush();
      const tree = () => view.container.querySelector("[data-slot=aui_project_tree]")!;
      expect(tree().getAttribute("data-narrow")).toBe("true");
      width = 360;
      act(() => { observers.forEach((cb) => cb()); });
      expect(tree().getAttribute("data-narrow")).toBeNull();
      width = 359;
      act(() => { observers.forEach((cb) => cb()); });
      expect(tree().getAttribute("data-narrow")).toBe("true");
    } finally {
      spy.mockRestore();
      vi.unstubAllGlobals();
    }
  });
});
