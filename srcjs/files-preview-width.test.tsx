// @vitest-environment jsdom
// 0.5.8.9035: the Files tab opens at a width computed from the addin root; a drag lasts
// until the drawer closes or the next preview; a double click goes back.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { useRef, type FC } from "react";
import {
  FILES_CHAT_MIN_WIDTH, FILES_MAX_WIDTH, FILES_MIN_WIDTH, InspectorDrawer, filesPreviewWidth, useInspectorState,
  type InspectorApi, type InspectorMode,
} from "./inspector";

const chat = (root: number, sidebar: number, drawer: number) => root - sidebar - drawer;

describe("filesPreviewWidth", () => {
  it("follows clamp(root x 50%, 520, min(root x 60%, 960, root - sidebar - 480))", () => {
    expect(FILES_MIN_WIDTH).toBe(520);
    expect(FILES_MAX_WIDTH).toBe(960);
    expect(FILES_CHAT_MIN_WIDTH).toBe(480);
    // 840: 520 does not fit (chat would keep 320) -> keep the usual width.
    expect(filesPreviewWidth(840)).toBeNull();
    // 1000: 50% is 500, raised to 520; the chat keeps exactly 480.
    expect(filesPreviewWidth(1000)).toBe(520);
    expect(chat(1000, 0, 520)).toBe(480);
    // 1280 with a 200 px sidebar: 640 wanted, the chat limit caps it at 600.
    expect(filesPreviewWidth(1280, 200)).toBe(600);
    expect(chat(1280, 200, 600)).toBe(480);
    // 1920: 50% = 960 = the absolute cap.
    expect(filesPreviewWidth(1920)).toBe(960);
    expect(chat(1920, 0, 960)).toBe(960);
    // 2560: 50% = 1280, capped at 960.
    expect(filesPreviewWidth(2560)).toBe(960);
    expect(chat(2560, 0, 960)).toBe(1600);
  });

  it("a wide sidebar can rule the widening out; bad input gives null", () => {
    expect(filesPreviewWidth(1280)).toBe(640);
    expect(filesPreviewWidth(1280, 300)).toBe(null); // 1280 - 300 - 480 = 500 < 520
    expect(filesPreviewWidth(0)).toBeNull();
    expect(filesPreviewWidth(Number.NaN)).toBeNull();
    expect(filesPreviewWidth(1280, Number.NaN)).toBe(640);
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
const resizeAll = () => act(() => {
  for (const observer of observers) {
    if (observer.targets.size) observer.callback([], observer as unknown as ResizeObserver);
  }
});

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

let apiOut: InspectorApi | null = null;
const Harness: FC<{ rootWidth: number; mode?: InspectorMode; sidebar?: number }> = ({ rootWidth, mode = "push", sidebar }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const api = useInspectorState(["activity", "project", "files"]);
  apiOut = api;
  return (
    <div ref={(element) => { rootRef.current = element; if (element) setWidth(element, rootWidth); }} data-testid="root">
      {sidebar !== undefined && (
        <div data-slot="aui_thread_sidebar" ref={(element) => { if (element) setWidth(element, sidebar); }} />
      )}
      <InspectorDrawer api={api} mode={mode} rootRef={rootRef} render={(tab) => <p>{tab}</p>} />
    </div>
  );
};
const drawer = (view: ReturnType<typeof render>) => view.container.querySelector("[data-slot=aui_inspector]") as HTMLElement;
const call = (fn: () => void) => act(() => { fn(); });
// jsdom drops CSS clamp() from style.width, so "the usual wide width" is checked by
// the absence of a computed px width.
const usualWide = (aside: HTMLElement) => {
  expect(aside.dataset.width).toBe("wide");
  expect(aside.dataset.filesWidth).toBeUndefined();
  expect(aside.style.width).not.toMatch(/^\d+px$/);
};

/** Drag the drawer's left edge `dx` px to the left (wider). */
function drag(view: ReturnType<typeof render>, dx: number) {
  const aside = drawer(view);
  setWidth(aside, Number.parseFloat(aside.style.width) || 0);
  const handle = view.getByRole("separator", { name: "Resize panel" });
  fireEvent.pointerDown(handle, { button: 0, clientX: 800, pointerId: 1 });
  fireEvent.pointerMove(handle, { clientX: 800 - dx, pointerId: 1 });
  fireEvent.pointerUp(handle, { clientX: 800 - dx, pointerId: 1 });
}

describe("Files tab width (0.5.8.9035)", () => {
  it("a preview opens the Files tab at the computed width", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openFilesPreview!());
    const aside = drawer(view);
    expect(aside.dataset.tab).toBe("files");
    expect(aside.style.width).toBe("960px");
    expect(aside.dataset.filesWidth).toBe("computed");
  });

  it("uses the measured sidebar width", () => {
    const view = render(<Harness rootWidth={1280} sidebar={200} />);
    call(() => apiOut!.openFilesPreview!());
    expect(drawer(view).style.width).toBe("600px");
  });

  it("a drag lasts only until the next preview, and is never stored", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openFilesPreview!());
    drag(view, 100);
    expect(drawer(view).dataset.filesWidth).toBe("dragged");
    expect(drawer(view).style.width).toContain("1060px");
    expect(Object.keys(localStorage).filter((key) => key.startsWith("aui-panel-width"))).toEqual([]);
    call(() => apiOut!.openFilesPreview!());
    expect(drawer(view).style.width).toBe("960px");
    expect(drawer(view).dataset.filesWidth).toBe("computed");
  });

  it("closing the drawer drops the drag; reopening on the Files tab uses the computed width", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openFilesPreview!());
    drag(view, 100);
    call(() => apiOut!.close());
    expect(drawer(view)).toBeNull();
    call(() => apiOut!.openTab("files"));
    expect(drawer(view).style.width).toBe("960px");
  });

  it("a double click on the edge goes back to the computed width", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openFilesPreview!());
    drag(view, 100);
    fireEvent.doubleClick(view.getByRole("separator", { name: "Resize panel" }));
    expect(drawer(view).style.width).toBe("960px");
    expect(drawer(view).dataset.filesWidth).toBe("computed");
  });

  it("follows a root size change through the ResizeObserver", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openFilesPreview!());
    setWidth(view.getByTestId("root"), 1000);
    resizeAll();
    expect(drawer(view).style.width).toBe("520px");
    setWidth(view.getByTestId("root"), 900);
    resizeAll();
    // 520 no longer fits: the usual wide width comes back.
    expect(drawer(view).dataset.filesWidth).toBeUndefined();
    expect(drawer(view).dataset.width).toBe("wide");
  });

  it("keeps the usual width when 520 px does not fit, and in overlay / full mode", () => {
    const narrow = render(<Harness rootWidth={840} />);
    call(() => apiOut!.openFilesPreview!());
    usualWide(drawer(narrow));
    cleanup();
    const overlay = render(<Harness rootWidth={700} mode="overlay" />);
    call(() => apiOut!.openFilesPreview!());
    usualWide(drawer(overlay));
    cleanup();
    const full = render(<Harness rootWidth={400} mode="full" />);
    call(() => apiOut!.openFilesPreview!());
    expect(drawer(full).style.width).toBe("");
  });

  it("other tabs keep their width and remember their drags", () => {
    const view = render(<Harness rootWidth={1920} />);
    call(() => apiOut!.openTab("activity"));
    expect(drawer(view).style.width).toBe("360px");
    call(() => apiOut!.openTab("project"));
    expect(drawer(view).dataset.width).toBe("wide");
    expect(drawer(view).dataset.filesWidth).toBeUndefined();
    setWidth(drawer(view), 500);
    const handle = view.getByRole("separator", { name: "Resize panel" });
    fireEvent.pointerDown(handle, { button: 0, clientX: 800, pointerId: 1 });
    fireEvent.pointerMove(handle, { clientX: 700, pointerId: 1 });
    fireEvent.pointerUp(handle, { clientX: 700, pointerId: 1 });
    expect(localStorage.getItem("aui-panel-width:v1:inspector-wide")).toBe("600");
    // The Files tab ignores that stored drag.
    call(() => apiOut!.openFilesPreview!());
    expect(drawer(view).style.width).toBe("960px");
  });
});
