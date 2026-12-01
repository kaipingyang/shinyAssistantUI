// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, renderHook } from "@testing-library/react";
import {
  parseViewerZoomAddon,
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
      <ViewerZoomButton view={{ zoomed: false, pending: false, toggle }} />,
    );
    const button = getByRole("button", { name: "Fullscreen" });
    expect(button.getAttribute("title")).toBe("Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9)");
    expect(button.getAttribute("data-slot")).toBe("aui_viewer_zoom");
    expect(button.getAttribute("data-zoomed")).toBe("false");
    fireEvent.click(button);
    expect(toggle).toHaveBeenCalledTimes(1);
    rerender(<ViewerZoomButton view={{ zoomed: true, pending: true, toggle }} />);
    const exit = getByRole("button", { name: "Exit fullscreen" });
    expect(exit.getAttribute("data-zoomed")).toBe("true");
    expect((exit as HTMLButtonElement).disabled).toBe(true);
    rerender(<ViewerZoomButton view={{ zoomed: false, pending: false, toggle, error: "RPC down" }} />);
    expect(getByRole("button", { name: "Fullscreen" }).getAttribute("title"))
      .toBe("Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9). Last attempt failed: RPC down");
  });
});
