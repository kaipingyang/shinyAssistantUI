/** @vitest-environment jsdom */
import { act, cleanup, render, renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { InspectorDrawer, InspectorToggleButton, inspectorModeFor, useInspectorState } from "./inspector";
import { BackgroundActivityBar } from "./components/assistant-ui/background-activity";
import { createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity } from "./task-monitor";

afterEach(() => cleanup());

describe("inspector (Plan 196)", () => {
  it("pushes the chat aside when wide, overlays when narrow, covers all when tiny", () => {
    expect(inspectorModeFor(1200)).toBe("push");
    expect(inspectorModeFor(840)).toBe("push");
    expect(inspectorModeFor(839)).toBe("overlay");
    expect(inspectorModeFor(520)).toBe("overlay");
    expect(inspectorModeFor(519)).toBe("full");
  });

  it("opens on a tab, falls back to an available tab and closes", () => {
    const { result, rerender } = renderHook(({ tabs }) => useInspectorState(tabs), {
      initialProps: { tabs: ["activity", "performance"] as ("activity" | "performance")[] },
    });
    expect(result.current.open).toBe(false);
    act(() => result.current.openTab("performance"));
    expect(result.current).toMatchObject({ open: true, tab: "performance" });
    rerender({ tabs: ["activity"] });
    expect(result.current.tab).toBe("activity");
    act(() => result.current.close());
    expect(result.current.open).toBe(false);
  });

  it("renders tabs, switches and closes with × or Escape", () => {
    const close = vi.fn();
    const openTab = vi.fn();
    const api = { open: true, tab: "activity" as const, available: ["activity", "performance"] as ("activity" | "performance")[], openTab, close };
    const view = render(<InspectorDrawer api={api} mode="push" render={(tab) => <p data-testid="body">{tab}</p>} />);
    const aside = view.container.querySelector('[data-slot="aui_inspector"]')!;
    expect(aside.getAttribute("data-mode")).toBe("push");
    expect(view.getByTestId("body").textContent).toBe("activity");
    const tabs = [...view.container.querySelectorAll('[data-slot="aui_inspector_tab"]')];
    expect(tabs.map((tab) => tab.textContent)).toEqual(["Activity", "Performance"]);
    act(() => (tabs[1] as HTMLButtonElement).click());
    expect(openTab).toHaveBeenCalledWith("performance");
    act(() => (view.container.querySelector('[data-slot="aui_inspector_close"]') as HTMLButtonElement).click());
    act(() => { document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" })); });
    expect(close).toHaveBeenCalledTimes(2);
  });

  it("renders nothing when closed", () => {
    const api = { open: false, tab: "activity" as const, available: ["activity"] as "activity"[], openTab: () => {}, close: () => {} };
    expect(render(<InspectorDrawer api={api} mode="overlay" render={() => null} />).container.innerHTML).toBe("");
  });

  it("the activity popover offers Open in panel", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, { threadId: "t", taskId: "a", kind: "started", taskType: "local_agent", description: "A" }, 0);
    const onOpenPanel = vi.fn();
    const view = render(<BackgroundActivityBar activity={selectBackgroundActivity(s, "t", 1000)} now={1000} defaultOpen onOpenPanel={onOpenPanel} />);
    act(() => (view.container.querySelector('[data-slot="aui_background_open_panel"]') as HTMLButtonElement).click());
    expect(onOpenPanel).toHaveBeenCalledTimes(1);
    expect(view.container.querySelector('[data-slot="aui_background_panel"]')).toBeNull();
  });
});

describe("inspector toggle (Plan 202)", () => {
  it("toggle reopens the last tab and closes again", () => {
    const { result } = renderHook(() => useInspectorState(["activity", "mcp"]));
    act(() => result.current.toggle());
    expect(result.current).toMatchObject({ open: true, tab: "activity" });   // first time: Activity
    act(() => result.current.openTab("mcp"));
    act(() => result.current.toggle());
    expect(result.current.open).toBe(false);
    act(() => result.current.toggle());
    expect(result.current).toMatchObject({ open: true, tab: "mcp" });         // last tab
  });

  it("the drawer's close button stays at the right end of its header", () => {
    const api = { open: true, tab: "activity" as const, available: ["activity", "mcp"] as ("activity" | "mcp")[],
      openTab: () => {}, close: () => {}, toggle: () => {} };
    const view = render(<InspectorDrawer api={api} mode="push" render={() => null} />);
    const buttons = [...view.container.querySelector('[role="tablist"]')!.querySelectorAll("button")];
    expect(buttons[buttons.length - 1].getAttribute("data-slot")).toBe("aui_inspector_close");
  });

  it("the toggle button shows only while the drawer is closed and opens it", () => {
    const toggle = vi.fn();
    const closed = { open: false, tab: "activity" as const, available: ["activity"] as "activity"[], openTab: () => {}, close: () => {}, toggle };
    const view = render(<InspectorToggleButton api={closed} />);
    const button = view.container.querySelector('[data-slot="aui_inspector_toggle"]') as HTMLButtonElement;
    expect(button.getAttribute("aria-label")).toBe("Open side panel");
    act(() => button.click());
    expect(toggle).toHaveBeenCalledTimes(1);
    cleanup();
    expect(render(<InspectorToggleButton api={{ ...closed, open: true }} />).container.innerHTML).toBe("");
  });
});
