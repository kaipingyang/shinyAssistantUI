// @vitest-environment jsdom
// LOCAL-010 (0.5.7.9055): the addin page paints a plain boot screen before the bundle
// runs (R renders it; the bundle is deferred on the addin page). The bundle moves it
// through its phases and removes it once React has mounted (after the restored
// conversation's history when the page came back through the Viewer restore).
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, renderHook } from "@testing-library/react";
import {
  BOOT_TEXT, bootPhase, dismissBootScreen, initBootScreen, setBootPhase, useBootScreen,
} from "./boot-screen";

function addBoot(phase = "starting") {
  document.body.innerHTML = `<div id="aui-boot" data-slot="aui_boot" data-phase="${phase}">
    <div class="aui-boot-spinner"></div><div class="aui-boot-skeleton" hidden></div>
    <div data-slot="aui_boot_text">x</div><div data-slot="aui_boot_hint" hidden></div></div>`;
}
const text = () => document.querySelector('[data-slot="aui_boot_text"]')?.textContent;
const hint = () => document.querySelector<HTMLElement>('[data-slot="aui_boot_hint"]');

beforeEach(() => addBoot());
afterEach(() => { document.body.innerHTML = ""; vi.useRealTimers(); });

describe("LOCAL-010 boot screen phases", () => {
  it("sets the text for each phase and shows the hint only when stuck", () => {
    setBootPhase("restoring");
    expect(bootPhase()).toBe("restoring");
    expect(text()).toBe(BOOT_TEXT.restoring);
    expect(hint()!.hidden).toBe(true);
    setBootPhase("history");
    expect(text()).toBe(BOOT_TEXT.history);
    expect(document.querySelector<HTMLElement>(".aui-boot-skeleton")!.hidden).toBe(false);
    setBootPhase("disconnected");
    expect(text()).toBe(BOOT_TEXT.disconnected);
    expect(hint()!.hidden).toBe(false);
  });

  it("moves Starting to Loading conversations on shiny:connected, keeps Restoring", () => {
    const handlers: Record<string, () => void> = {};
    initBootScreen(document, (name, fn) => { handlers[name] = fn; return () => {}; });
    handlers["shiny:connected"]();
    expect(bootPhase()).toBe("connecting");
    expect(text()).toBe("Loading conversations…");
    addBoot("restoring");
    handlers["shiny:connected"]();
    expect(bootPhase()).toBe("restoring");
  });

  it("turns into an actionable hint when Shiny disconnects before the app mounts", () => {
    const handlers: Record<string, () => void> = {};
    initBootScreen(document, (name, fn) => { handlers[name] = fn; return () => {}; });
    handlers["shiny:disconnected"]();
    expect(bootPhase()).toBe("disconnected");
    expect(hint()!.textContent).toContain("Addins menu");
  });

  it("removal is idempotent and clears the inline stall timer", () => {
    const clear = vi.spyOn(window, "clearTimeout");
    (window as unknown as { __auiBootTimer?: number }).__auiBootTimer = 123;
    dismissBootScreen();
    expect(document.getElementById("aui-boot")).toBeNull();
    expect(clear).toHaveBeenCalledWith(123);
    expect(() => dismissBootScreen()).not.toThrow();
  });

  it("does nothing on pages without a boot screen", () => {
    document.body.innerHTML = "";
    expect(() => { setBootPhase("history"); dismissBootScreen(); }).not.toThrow();
    expect(bootPhase()).toBeNull();
  });
});

describe("LOCAL-010 useBootScreen", () => {
  it("removes the screen as soon as the app mounts when nothing is restored", () => {
    renderHook(() => useBootScreen(null, { currentThreadId: "t0", readingHistory: false, messageCount: 0 }));
    expect(document.getElementById("aui-boot")).toBeNull();
  });

  it("when restoring, shows the history skeleton until the conversation is open and loaded", () => {
    vi.useFakeTimers();
    const { rerender } = renderHook(
      (p: { currentThreadId: string; readingHistory: boolean; messageCount: number }) => useBootScreen("t-old", p),
      { initialProps: { currentThreadId: "blank", readingHistory: false, messageCount: 0 } },
    );
    expect(bootPhase()).toBe("history");
    rerender({ currentThreadId: "t-old", readingHistory: true, messageCount: 0 });
    expect(document.getElementById("aui-boot")).not.toBeNull();
    rerender({ currentThreadId: "t-old", readingHistory: false, messageCount: 12 });
    expect(document.getElementById("aui-boot")).toBeNull();
  });

  it("never keeps the screen longer than the cap when the conversation cannot be restored", () => {
    vi.useFakeTimers();
    renderHook(() => useBootScreen("t-gone", { currentThreadId: "blank", readingHistory: false, messageCount: 0 }));
    expect(document.getElementById("aui-boot")).not.toBeNull();
    act(() => { vi.advanceTimersByTime(8000); });
    expect(document.getElementById("aui-boot")).toBeNull();
  });

  it("an empty restored conversation (draft only) is released shortly after it opens", () => {
    vi.useFakeTimers();
    const { rerender } = renderHook(
      (p: { currentThreadId: string; readingHistory: boolean; messageCount: number }) => useBootScreen("t-draft", p),
      { initialProps: { currentThreadId: "blank", readingHistory: false, messageCount: 0 } },
    );
    rerender({ currentThreadId: "t-draft", readingHistory: false, messageCount: 0 });
    expect(document.getElementById("aui-boot")).not.toBeNull();
    act(() => { vi.advanceTimersByTime(700); });
    expect(document.getElementById("aui-boot")).toBeNull();
  });
});
