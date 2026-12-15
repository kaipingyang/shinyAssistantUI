// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, renderHook } from "@testing-library/react";
import {
  findViewerLayout,
  isZoomedLayout,
  parseViewerZoomAddon,
  readViewerLayout,
  watchViewerLayout,
  useViewerZoom,
  VIEWER_ZOOM_TIMEOUT_MS,
  viewerZoomText,
} from "./viewer-zoom-addon";
import { ViewerZoomButton } from "./components/assistant-ui/viewer-zoom-button";

const mockShiny = () => {
  const handlers = new Map<string, (d: unknown) => void>();
  const inputs: Array<{ id: string; value: any; opts?: any }> = [];
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (t: string, h: (d: unknown) => void) => handlers.set(t, h),
    setInputValue: (id: string, value: unknown, opts?: unknown) => inputs.push({ id, value, opts }),
  };
  return { handlers, inputs };
};

const setSize = (w: number, h: number) => {
  Object.defineProperty(window, "innerWidth", { configurable: true, value: w });
  Object.defineProperty(window, "innerHeight", { configurable: true, value: h });
  window.dispatchEvent(new Event("resize"));
};

const config = { addons: { viewerZoom: { version: 1 } } };

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  delete (globalThis as any).Shiny;
});

describe("viewer zoom addon", () => {
  it("is declared only by a version 1 addon", () => {
    expect(parseViewerZoomAddon(undefined)).toBe(false);
    expect(parseViewerZoomAddon({})).toBe(false);
    expect(parseViewerZoomAddon({ addons: { viewerZoom: { version: 2 } } })).toBe(false);
    expect(parseViewerZoomAddon(config)).toBe(true);
  });

  it("labels the button by the state and names the RStudio shortcut", () => {
    expect(viewerZoomText(false)).toEqual({
      label: "Fullscreen",
      tooltip: "Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9)",
    });
    expect(viewerZoomText(true)).toEqual({
      label: "Exit fullscreen",
      tooltip: "Exit fullscreen: show all RStudio panes (Ctrl+Shift+0)",
    });
  });

  it("returns undefined and creates no bridge without the addon", () => {
    const { handlers } = mockShiny();
    const { result } = renderHook(() => useViewerZoom("chat", {}));
    expect(result.current).toBeUndefined();
    expect(handlers.size).toBe(0);
    const { container } = render(<ViewerZoomButton view={undefined} />);
    expect(container.innerHTML).toBe("");
  });

  it("toggles zoom and restore through acknowledged requests", () => {
    const { handlers, inputs } = mockShiny();
    const { result } = renderHook(() => useViewerZoom("chat", config));
    expect(result.current?.zoomed).toBe(false);
    act(() => result.current!.toggle());
    expect(inputs).toHaveLength(1);
    expect(inputs[0].id).toBe("chat_viewer_zoom");
    expect(inputs[0].value.action).toBe("zoom");
    expect(inputs[0].opts).toEqual({ priority: "event" });
    expect(result.current?.pending).toBe(true);
    // A second click while pending is ignored.
    act(() => result.current!.toggle());
    expect(inputs).toHaveLength(1);
    // A stale reply does not settle the request.
    act(() => handlers.get("chat:viewer-zoom-result")!({ requestId: "other", action: "zoom", ok: true }));
    expect(result.current?.pending).toBe(true);
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: true,
    }));
    expect(result.current).toMatchObject({ zoomed: true, pending: false });
    act(() => result.current!.toggle());
    expect(inputs[1].value.action).toBe("restore");
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[1].value.requestId, action: "restore", ok: true,
    }));
    expect(result.current).toMatchObject({ zoomed: false, pending: false });
  });

  it("keeps the state and reports a failed command", () => {
    const { handlers, inputs } = mockShiny();
    const { result } = renderHook(() => useViewerZoom("chat", config));
    act(() => result.current!.toggle());
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: false, error: "RPC down",
    }));
    expect(result.current).toMatchObject({ zoomed: false, pending: false, error: "RPC down" });
  });

  it("gives up waiting after the timeout without changing the state", () => {
    vi.useFakeTimers();
    const { handlers, inputs } = mockShiny();
    const { result } = renderHook(() => useViewerZoom("chat", config));
    act(() => result.current!.toggle());
    act(() => { vi.advanceTimersByTime(VIEWER_ZOOM_TIMEOUT_MS + 1); });
    expect(result.current).toMatchObject({ zoomed: false, pending: false });
    expect(result.current?.error).toMatch(/No reply/);
    // R was only busy: its late success still reflects what RStudio did.
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: true,
    }));
    expect(result.current).toMatchObject({ zoomed: true, pending: false });
    expect(result.current?.error).toBeUndefined();
  });

  it("notices a manual restore from the pane shrinking back", () => {
    const { handlers, inputs } = mockShiny();
    setSize(600, 500);
    const { result } = renderHook(() => useViewerZoom("chat", config));
    act(() => result.current!.toggle());
    // RStudio may relayout in steps before the reply arrives.
    act(() => setSize(620, 510));
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: true,
    }));
    act(() => setSize(640, 520));
    expect(result.current?.zoomed).toBe(true); // not yet confirmed as zoomed: no flip
    act(() => setSize(1400, 820));
    expect(result.current?.zoomed).toBe(true);
    act(() => setSize(610, 500)); // user pressed Ctrl+Shift+0 or clicked another pane
    expect(result.current?.zoomed).toBe(false);
  });
});

describe("ViewerZoomButton", () => {
  it("shows the label, tooltip, state and disables while pending", () => {
    const toggle = vi.fn();
    const { getByRole, rerender } = render(
      <ViewerZoomButton view={{ zoomed: false, pending: false, source: "local", toggle }} />,
    );
    const button = getByRole("button", { name: "Fullscreen" });
    expect(button.getAttribute("title")).toBe("Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9)");
    expect(button.getAttribute("data-slot")).toBe("aui_viewer_zoom");
    expect(button.getAttribute("data-zoomed")).toBe("false");
    expect(button.getAttribute("data-zoom-source")).toBe("local");
    fireEvent.click(button);
    expect(toggle).toHaveBeenCalledTimes(1);
    rerender(<ViewerZoomButton view={{ zoomed: true, pending: true, source: "layout", toggle }} />);
    const exit = getByRole("button", { name: "Exit fullscreen" });
    expect(exit.getAttribute("data-zoomed")).toBe("true");
    expect(exit.getAttribute("data-zoom-source")).toBe("layout");
    expect((exit as HTMLButtonElement).disabled).toBe(true);
    rerender(<ViewerZoomButton view={{ zoomed: false, pending: false, source: "local", toggle, error: "RPC down" }} />);
    expect(getByRole("button", { name: "Fullscreen" }).getAttribute("title"))
      .toBe("Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9). Last attempt failed: RPC down");
  });
});

// Sizes measured in a real RStudio 2026.10.1 (work area 1484 x 876), see viewer-zoom-addon.ts.
const WORKBENCH = { width: 1484, height: 876 };

describe("isZoomedLayout (real RStudio sizes)", () => {
  it("is zoomed when the pane covers the work area", () => {
    expect(isZoomedLayout({ width: 1481, height: 876 }, WORKBENCH)).toBe(true); // pane, layoutZoomViewer
    expect(isZoomedLayout({ width: 1469, height: 876 }, WORKBENCH)).toBe(true); // Sidebar maximized
  });
  it("is not zoomed for normal, vertically maximized or widened panes", () => {
    expect(isZoomedLayout({ width: 675, height: 570 }, WORKBENCH)).toBe(false);  // pane normal
    expect(isZoomedLayout({ width: 400, height: 876 }, WORKBENCH)).toBe(false);  // Sidebar normal
    expect(isZoomedLayout({ width: 675, height: 842 }, WORKBENCH)).toBe(false);  // pane's own Maximize
    expect(isZoomedLayout({ width: 1458, height: 570 }, WORKBENCH)).toBe(false); // column splitter far left
    expect(isZoomedLayout({ width: 1458, height: 842 }, WORKBENCH)).toBe(false); // both of the above
  });
  it("is never zoomed against an empty work area", () => {
    expect(isZoomedLayout({ width: 10, height: 10 }, { width: 0, height: 0 })).toBe(false);
  });
});

// A same-origin "IDE": work area > pane > iframe, sizes driven by the test.
type Box = { width: number; height: number };
const mockRect = (el: Element, box: Box) => {
  (el as any).getBoundingClientRect = () => ({ ...box, top: 0, left: 0, right: box.width, bottom: box.height, x: 0, y: 0 });
};
class FakeResizeObserver {
  static all: FakeResizeObserver[] = [];
  targets: Element[] = [];
  disconnected = false;
  constructor(public cb: () => void) { FakeResizeObserver.all.push(this); }
  observe(el: Element) { this.targets.push(el); }
  disconnect() { this.disconnected = true; }
  static fire() { for (const o of FakeResizeObserver.all) if (!o.disconnected) o.cb(); }
}
const makeIde = (pane: Box, workbench: Box = WORKBENCH) => {
  const wb = document.createElement("div");
  wb.className = "gwt-SplitLayoutPanel gwt-SplitLayoutPanel-Workbench";
  const wf = document.createElement("div");
  wf.className = "windowframe";
  const frame = document.createElement("iframe");
  frame.title = "Viewer Pane";
  wf.appendChild(frame); wb.appendChild(wf); document.body.appendChild(wb);
  mockRect(wb, workbench); mockRect(wf, pane);
  const win = { frameElement: frame } as unknown as Window;
  return {
    win, frame,
    resize(next: Box) { mockRect(wf, next); FakeResizeObserver.fire(); },
    remove() { wb.remove(); },
  };
};
const withIde = (ide: ReturnType<typeof makeIde>) => {
  Object.defineProperty(window, "frameElement", { configurable: true, get: () => ide.frame });
};

describe("viewer layout watching", () => {
  afterEach(() => {
    FakeResizeObserver.all = [];
    delete (window as any).ResizeObserver;
    Object.defineProperty(window, "frameElement", { configurable: true, get: () => null });
    document.body.innerHTML = "";
  });

  it("reads zoomed, not zoomed, and nothing when the parent is unreadable", () => {
    const ide = makeIde({ width: 1481, height: 876 });
    const target = findViewerLayout(ide.win)!;
    expect(target.pane.className).toBe("windowframe");
    expect(readViewerLayout(target)).toBe(true);
    mockRect(target.pane, { width: 675, height: 570 });
    expect(readViewerLayout(target)).toBe(false);
    mockRect(target.pane, { width: 0, height: 0 }); // pane hidden: no verdict
    expect(readViewerLayout(target)).toBeNull();
    // Top-level page, cross-origin parent (frameElement throws), or no RStudio work area.
    expect(findViewerLayout({ frameElement: null } as unknown as Window)).toBeNull();
    const crossOrigin = {} as Window;
    Object.defineProperty(crossOrigin, "frameElement", { get: () => { throw new DOMException("blocked", "SecurityError"); } });
    expect(findViewerLayout(crossOrigin)).toBeNull();
    const lone = document.createElement("iframe"); document.body.appendChild(lone);
    expect(findViewerLayout({ frameElement: lone } as unknown as Window)).toBeNull();
  });

  it("reports only when a size change flips the verdict", () => {
    (window as any).ResizeObserver = FakeResizeObserver;
    const ide = makeIde({ width: 675, height: 570 });
    const seen: boolean[] = [];
    const stop = watchViewerLayout(ide.win, (z) => seen.push(z))!;
    expect(FakeResizeObserver.all[0].targets).toHaveLength(3);
    expect(seen).toEqual([false]);
    ide.resize({ width: 680, height: 575 });
    expect(seen).toEqual([false]);
    ide.resize({ width: 1481, height: 876 });
    ide.resize({ width: 0, height: 0 }); // hidden: ignored
    ide.resize({ width: 1481, height: 876 });
    ide.resize({ width: 675, height: 570 });
    expect(seen).toEqual([false, true, false]);
    stop();
    expect(FakeResizeObserver.all[0].disconnected).toBe(true);
  });

  it("disconnects the IDE-side observer when the page goes away", () => {
    (window as any).ResizeObserver = FakeResizeObserver;
    const ide = makeIde({ width: 675, height: 570 });
    const listeners = new Map<string, () => void>();
    const win = { frameElement: ide.frame, addEventListener: (t: string, f: () => void) => listeners.set(t, f),
                  removeEventListener: (t: string) => listeners.delete(t) } as unknown as Window;
    expect(watchViewerLayout(win, () => {})).not.toBeNull();
    listeners.get("pagehide")!();
    expect(FakeResizeObserver.all[0].disconnected).toBe(true);
    expect(listeners.has("pagehide")).toBe(false);
  });

  it("returns null without ResizeObserver or a readable parent", () => {
    const ide = makeIde({ width: 675, height: 570 });
    expect(watchViewerLayout(ide.win, () => {})).toBeNull();
    (window as any).ResizeObserver = FakeResizeObserver;
    expect(watchViewerLayout({ frameElement: null } as unknown as Window, () => {})).toBeNull();
  });

  it("follows the IDE layout, whatever changed it", () => {
    (window as any).ResizeObserver = FakeResizeObserver;
    const { handlers, inputs } = mockShiny();
    const ide = makeIde({ width: 400, height: 876 }); // Sidebar, normal
    withIde(ide);
    const { result } = renderHook(() => useViewerZoom("chat", config));
    expect(result.current).toMatchObject({ zoomed: false, source: "layout" });
    // Sidebar's own Maximize button / Ctrl+Shift+9 / layoutZoomSidebar.
    act(() => ide.resize({ width: 1469, height: 876 }));
    expect(result.current?.zoomed).toBe(true);
    act(() => ide.resize({ width: 400, height: 876 }));
    expect(result.current?.zoomed).toBe(false);
    // Our button: the state follows the layout, not the reply.
    act(() => result.current!.toggle());
    expect(inputs[0].value.action).toBe("zoom");
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: true,
    }));
    expect(result.current).toMatchObject({ zoomed: false, pending: false });
    act(() => ide.resize({ width: 1469, height: 876 }));
    expect(result.current?.zoomed).toBe(true);
    act(() => result.current!.toggle());
    expect(inputs[1].value.action).toBe("restore");
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[1].value.requestId, action: "restore", ok: true,
    }));
    expect(result.current?.zoomed).toBe(true);
    act(() => ide.resize({ width: 400, height: 876 }));
    expect(result.current?.zoomed).toBe(false);
  });

  it("falls back to local state when the parent cannot be read", () => {
    (window as any).ResizeObserver = FakeResizeObserver;
    const { handlers, inputs } = mockShiny();
    const { result } = renderHook(() => useViewerZoom("chat", config));
    expect(result.current?.source).toBe("local");
    act(() => result.current!.toggle());
    act(() => handlers.get("chat:viewer-zoom-result")!({
      version: 1, requestId: inputs[0].value.requestId, action: "zoom", ok: true,
    }));
    expect(result.current?.zoomed).toBe(true);
  });
});
