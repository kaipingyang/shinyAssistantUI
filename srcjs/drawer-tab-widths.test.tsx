// @vitest-environment jsdom
// 0.5.8.9051: every inspector tab opens at its own default width (Files keeps the 9035
// computed width); a drag lasts for this tab and this opening only, and nothing is stored.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { useRef, type FC } from "react";
import {
  DRAWER_CHAT_MIN_WIDTH, DRAWER_MIN_WIDTH, INSPECTOR_WIDTH, InspectorDrawer, PROJECT_WIDTH,
  drawerDefaultWidth, filesPreviewWidth, useInspectorState, type InspectorApi, type InspectorTab,
} from "./inspector";

describe("drawerDefaultWidth", () => {
  it("status tabs use INSPECTOR_WIDTH, Project PROJECT_WIDTH, Files the 9035 width", () => {
    expect(INSPECTOR_WIDTH).toBe(360);
    expect(PROJECT_WIDTH).toBe(320);
    expect(DRAWER_CHAT_MIN_WIDTH).toBe(480);
    for (const tab of ["activity", "context", "mcp", "performance"] as InspectorTab[]) {
      expect(drawerDefaultWidth(tab, 1270, 240)).toBe(360);
    }
    expect(drawerDefaultWidth("project", 1270, 240)).toBe(320);
    expect(drawerDefaultWidth("files", 1270, 240)).toBe(filesPreviewWidth(1270, 240));
    expect(drawerDefaultWidth("files", 1270, 240)).toBe(550);
    // Artifacts keeps its CSS clamp (no px default).
    expect(drawerDefaultWidth("artifacts", 1270, 240)).toBeNull();
  });

  it("keeps the chat column >= 480 px and the drawer <= 60% of the row, never below the drag minimum", () => {
    // 1100 - 240 - 480 = 380 >= 360: fits.
    expect(drawerDefaultWidth("activity", 1100, 240)).toBe(360);
    // 1060 - 240 - 480 = 340: the status tab gives way to the chat.
    expect(drawerDefaultWidth("activity", 1060, 240)).toBe(340);
    expect(1060 - 240 - 340).toBe(DRAWER_CHAT_MIN_WIDTH);
    // 840 - 224 - 480 = 136: below the drag minimum, which applies.
    expect(drawerDefaultWidth("activity", 840, 224)).toBe(DRAWER_MIN_WIDTH);
    expect(drawerDefaultWidth("project", 840, 224)).toBe(DRAWER_MIN_WIDTH);
    expect(drawerDefaultWidth("activity", 0, 0)).toBeNull();
    expect(drawerDefaultWidth("activity", Number.NaN, 0)).toBeNull();
  });
});

// ── the drawer ──────────────────────────────────────────────────────────────
type Observed = { callback: ResizeObserverCallback; targets: Set<Element> };
const observers: Observed[] = [];
class FakeResizeObserver {
  private entry: Observed;
  constructor(callback: ResizeObserverCallback) {
    this.entry = { callback, targets: new Set() };
    observers.push(this.entry);
  }
  observe(target: Element) { this.entry.targets.add(target); }
  unobserve(target: Element) { this.entry.targets.delete(target); }
  disconnect() { this.entry.targets.clear(); }
}
const widths = new WeakMap<Element, number>();
const setWidth = (element: Element, width: number) => { widths.set(element, width); };

beforeEach(() => {
  localStorage.clear();
  observers.length = 0;
  vi.stubGlobal("ResizeObserver", FakeResizeObserver);
  vi.spyOn(window, "requestAnimationFrame").mockImplementation((cb: FrameRequestCallback) => { cb(0); return 1; });
  vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(function (this: HTMLElement) {
    const width = widths.get(this) ?? 0;
    return { width, height: 600, top: 0, left: 0, right: width, bottom: 600, x: 0, y: 0, toJSON: () => ({}) } as DOMRect;
  });
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); vi.unstubAllGlobals(); });

const TABS: InspectorTab[] = ["activity", "context", "mcp", "performance", "project", "files"];
let apiOut: InspectorApi | null = null;
const Harness: FC<{ rootWidth?: number; sidebar?: number }> = ({ rootWidth = 1270, sidebar = 240 }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const api = useInspectorState(TABS);
  apiOut = api;
  return (
    <div ref={(element) => { rootRef.current = element; if (element) setWidth(element, rootWidth); }} data-testid="root">
      <div data-slot="aui_thread_sidebar" ref={(element) => { if (element) setWidth(element, sidebar); }} />
      <InspectorDrawer api={api} mode="push" rootRef={rootRef} render={(tab) => <p>{tab}</p>} />
    </div>
  );
};
const drawer = (view: ReturnType<typeof render>) => view.container.querySelector("[data-slot=aui_inspector]") as HTMLElement;
const call = (fn: () => void) => act(() => { fn(); });
const open = (tab: InspectorTab) => call(() => apiOut!.openTab(tab));
/** Drag the drawer's left edge `dx` px to the left (wider). */
function drag(view: ReturnType<typeof render>, dx: number) {
  const aside = drawer(view);
  setWidth(aside, Number.parseFloat(aside.style.width) || 0);
  const handle = view.getByRole("separator", { name: "Resize panel" });
  fireEvent.pointerDown(handle, { button: 0, clientX: 800, pointerId: 1 });
  fireEvent.pointerMove(handle, { clientX: 800 - dx, pointerId: 1 });
  fireEvent.pointerUp(handle, { clientX: 800 - dx, pointerId: 1 });
}
const panelKeys = () => Object.keys(localStorage).filter((key) => key.startsWith("aui-panel-width:v1:inspector"));

describe("per-tab default widths (0.5.8.9051)", () => {
  it("each tab opens at its own default (1270 px row, 240 px sidebar)", () => {
    const view = render(<Harness />);
    for (const tab of ["activity", "context", "mcp", "performance"] as InspectorTab[]) {
      open(tab);
      expect(drawer(view).style.width).toBe("360px");
      expect(drawer(view).dataset.defaultWidth).toBe("360");
    }
    open("project");
    expect(drawer(view).style.width).toBe("320px");
    expect(drawer(view).dataset.width).toBe("normal");
    open("files");
    expect(drawer(view).style.width).toBe("550px");
    expect(drawer(view).dataset.filesWidth).toBe("computed");
    // The chat column keeps >= 480 px with every default.
    expect(1270 - 240 - 550).toBeGreaterThanOrEqual(480);
  });

  it("a drag lasts for this tab only: switching tabs goes back to each default", () => {
    const view = render(<Harness />);
    open("activity");
    drag(view, 60);
    expect(drawer(view).style.width).toContain("420px");
    expect(drawer(view).dataset.resized).toBe("true");
    open("project");
    expect(drawer(view).style.width).toBe("320px");
    expect(drawer(view).dataset.resized).toBeUndefined();
    drag(view, 100);
    expect(drawer(view).style.width).toContain("420px");
    open("activity");
    expect(drawer(view).style.width).toBe("360px");
    open("project");
    expect(drawer(view).style.width).toBe("320px");
  });

  it("closing and reopening goes back to the default", () => {
    const view = render(<Harness />);
    open("performance");
    drag(view, 80);
    expect(drawer(view).style.width).toContain("440px");
    call(() => apiOut!.close());
    expect(drawer(view)).toBeNull();
    call(() => apiOut!.toggle!());
    expect(drawer(view).dataset.tab).toBe("performance");
    expect(drawer(view).style.width).toBe("360px");
  });

  it("a double click on the edge goes back to the default", () => {
    const view = render(<Harness />);
    open("project");
    drag(view, 90);
    fireEvent.doubleClick(view.getByRole("separator", { name: "Resize panel" }));
    expect(drawer(view).style.width).toBe("320px");
    expect(drawer(view).dataset.resized).toBeUndefined();
  });

  it("ignores and clears the old stored drawer widths; drags are not stored; the sidebar key stays", () => {
    localStorage.setItem("aui-panel-width:v1:inspector", "500");
    localStorage.setItem("aui-panel-width:v1:inspector-wide", "530");
    localStorage.setItem("aui-panel-width:v1:sidebar", "240");
    const view = render(<Harness />);
    open("context");
    expect(drawer(view).style.width).toBe("360px");
    open("project");
    expect(drawer(view).style.width).toBe("320px");
    expect(panelKeys()).toEqual([]);
    drag(view, 50);
    open("mcp");
    drag(view, 50);
    expect(panelKeys()).toEqual([]);
    expect(localStorage.getItem("aui-panel-width:v1:sidebar")).toBe("240");
  });

  it("a narrow row lets the default give way to the chat column", () => {
    const view = render(<Harness rootWidth={1060} />);
    open("activity");
    expect(drawer(view).style.width).toBe("340px");
  });

  it("without a measured row the plain defaults apply", () => {
    const api: InspectorApi = { open: true, tab: "project", available: ["project"], openTab: vi.fn(), close: vi.fn() };
    const view = render(<InspectorDrawer api={api} mode="push" render={() => null} />);
    expect(drawer(view).style.width).toBe(`${PROJECT_WIDTH}px`);
  });
});
