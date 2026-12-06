/** @vitest-environment jsdom */
import { cleanup, renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { parseViewerRestoreAddon, useViewerRestore, watchIdeUnload } from "./viewer-restore";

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
