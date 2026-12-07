/** @vitest-environment jsdom */
import { cleanup, renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { parseViewerRestoreAddon, useViewerRestore, watchIdeUnload, watchPageState } from "./viewer-restore";

const config = { addons: { viewerRestore: { version: 1 } } };

afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

describe("viewer restore (Plan 201)", () => {
  it("is offered only when the Job declares it", () => {
    expect(parseViewerRestoreAddon(config)).toBe(true);
    expect(parseViewerRestoreAddon({ addons: { viewerRestore: { version: 2 } } })).toBe(false);
    expect(parseViewerRestoreAddon({})).toBe(false);
    expect(parseViewerRestoreAddon(undefined)).toBe(false);
  });

  it("reports an IDE unload synchronously when the parent page goes away", () => {
    const parent = new EventTarget();
    const send = vi.fn();
    const stop = watchIdeUnload({ self: {} as Window, parent: parent as unknown as Window, report: send });
    parent.dispatchEvent(new Event("pagehide"));
    expect(send).toHaveBeenCalledTimes(1);
    expect(send).toHaveBeenCalledWith("ide_unload");
    parent.dispatchEvent(new Event("pagehide"));
    expect(send).toHaveBeenCalledTimes(1);   // once per page
    stop();
  });

  it("does nothing when the page is not framed", () => {
    const self = new EventTarget() as unknown as Window;
    const send = vi.fn();
    watchIdeUnload({ self, parent: self, report: send })();
    expect(send).not.toHaveBeenCalled();
  });

  it("does nothing when the parent is cross-origin", () => {
    const parent = { addEventListener: () => { throw new DOMException("Blocked", "SecurityError"); } };
    const send = vi.fn();
    expect(() => watchIdeUnload({ self: {} as Window, parent: parent as unknown as Window, report: send })()).not.toThrow();
    expect(send).not.toHaveBeenCalled();
  });

  it("stops listening on cleanup", () => {
    const parent = new EventTarget();
    const send = vi.fn();
    const stop = watchIdeUnload({ self: {} as Window, parent: parent as unknown as Window, report: send });
    stop();
    parent.dispatchEvent(new Event("pagehide"));
    expect(send).not.toHaveBeenCalled();
  });

  it("sends the reason as a priority-event Shiny input", () => {
    const setInputValue = vi.fn();
    vi.stubGlobal("Shiny", { setInputValue });
    const parent = new EventTarget();
    vi.spyOn(window, "parent", "get").mockReturnValue(parent as unknown as Window);
    const { unmount } = renderHook(() => useViewerRestore("chat_input", config));
    parent.dispatchEvent(new Event("pagehide"));
    expect(setInputValue).toHaveBeenCalledWith(
      "chat_input_page_unload", { reason: "ide_unload" }, { priority: "event" },
    );
    unmount();
  });

  it("does not listen without the addon", () => {
    const setInputValue = vi.fn();
    vi.stubGlobal("Shiny", { setInputValue });
    const parent = new EventTarget();
    vi.spyOn(window, "parent", "get").mockReturnValue(parent as unknown as Window);
    renderHook(() => useViewerRestore("chat_input", {}));
    parent.dispatchEvent(new Event("pagehide"));
    expect(setInputValue).not.toHaveBeenCalled();
  });
});

describe("page state (Plan 204)", () => {
  const fakeDoc = (state: string) => {
    const doc = new EventTarget() as EventTarget & { visibilityState: string };
    doc.visibilityState = state;
    return doc;
  };

  it("reports visibility and time since the last activity", () => {
    let t = 1000;
    const report = vi.fn();
    const doc = fakeDoc("visible");
    const target = new EventTarget();
    const stop = watchPageState({ doc: doc as unknown as Document, target: target as unknown as Window,
                                  report, now: () => t, throttleMs: 60_000 });
    expect(report).toHaveBeenLastCalledWith({ visibility: "visible", lastActivityAgoMs: 0 });
    t = 5000;
    doc.visibilityState = "hidden";
    doc.dispatchEvent(new Event("visibilitychange"));
    expect(report).toHaveBeenLastCalledWith({ visibility: "hidden", lastActivityAgoMs: 4000 });
    stop();
    doc.dispatchEvent(new Event("visibilitychange"));
    expect(report).toHaveBeenCalledTimes(2);
  });

  it("throttles activity reports", () => {
    let t = 0;
    const report = vi.fn();
    const target = new EventTarget();
    watchPageState({ doc: fakeDoc("visible") as unknown as Document, target: target as unknown as Window,
                     report, now: () => t, throttleMs: 60_000 });
    t = 10_000; target.dispatchEvent(new Event("keydown"));
    expect(report).toHaveBeenCalledTimes(1);           // within the throttle window
    t = 70_000; target.dispatchEvent(new Event("pointerdown"));
    expect(report).toHaveBeenCalledTimes(2);
    expect(report).toHaveBeenLastCalledWith({ visibility: "visible", lastActivityAgoMs: 0 });
  });

  it("sends the page state as a priority-event input only with the addon", () => {
    const setInputValue = vi.fn();
    vi.stubGlobal("Shiny", { setInputValue });
    vi.spyOn(window, "parent", "get").mockReturnValue(new EventTarget() as unknown as Window);
    const { unmount } = renderHook(() => useViewerRestore("chat_input", config));
    expect(setInputValue).toHaveBeenCalledWith(
      "chat_input_page_state", expect.objectContaining({ lastActivityAgoMs: expect.any(Number) }), { priority: "event" },
    );
    unmount();
  });
});
