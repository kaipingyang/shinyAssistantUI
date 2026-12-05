/** @vitest-environment jsdom */
import { act, cleanup, render, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { addinQuitWarning, parseAddinQuitAddon, useAddinQuit, ADDIN_QUIT_TIMEOUT_MS } from "./addin-quit-addon";
import { AddinStoppedScreen, QuitAddinButton } from "./components/assistant-ui/quit-addin-button";

let handlers: Record<string, (data: unknown) => void>;
let inputs: Array<{ id: string; value: Record<string, unknown> }>;
beforeEach(() => {
  handlers = {};
  inputs = [];
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    setInputValue: (id: string, value: Record<string, unknown>) => inputs.push({ id, value }),
    addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => { handlers[type] = handler; },
  };
});
afterEach(() => { cleanup(); vi.useRealTimers(); });

const config = { addons: { addinQuit: { version: 1 } } };

describe("addinQuit addon (Plan 192)", () => {
  it("is offered only when declared", () => {
    expect(parseAddinQuitAddon(config)).toBe(true);
    expect(parseAddinQuitAddon({ addons: {} })).toBe(false);
    expect(parseAddinQuitAddon(undefined)).toBe(false);
    const { result } = renderHook(() => useAddinQuit("chat", {}));
    expect(result.current).toBeUndefined();
  });

  it("sends one request and shows stopped after the reply", () => {
    const { result } = renderHook(() => useAddinQuit("chat", config));
    act(() => result.current!.quit());
    act(() => result.current!.quit());
    expect(inputs.filter((i) => i.id === "chat_addin_quit")).toHaveLength(1);
    expect(result.current!.phase).toBe("pending");
    const requestId = inputs[0].value.requestId;
    act(() => handlers["chat:addin-quit-result"]({ requestId: "other", ok: true }));
    expect(result.current!.phase).toBe("pending");
    act(() => handlers["chat:addin-quit-result"]({ requestId, ok: true }));
    expect(result.current!.phase).toBe("stopped");
  });

  it("treats a disconnect after the request as stopped, and times out otherwise", () => {
    const { result } = renderHook(() => useAddinQuit("chat", config));
    act(() => result.current!.quit());
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    expect(result.current!.phase).toBe("stopped");
    vi.useFakeTimers();
    const second = renderHook(() => useAddinQuit("chat2", config));
    act(() => second.result.current!.quit());
    act(() => { vi.advanceTimersByTime(ADDIN_QUIT_TIMEOUT_MS + 1); });
    expect(second.result.current!.phase).toBe("failed");
    expect(second.result.current!.error).toMatch(/Jobs pane/);
  });

  it("warns about what is still running", () => {
    expect(addinQuitWarning(0, 0)).toMatch(/Nothing is running/);
    expect(addinQuitWarning(1, 0)).toBe("1 reply is in progress. Quitting stops it.");
    expect(addinQuitWarning(1, 3)).toBe("1 reply is in progress and 3 background tasks are running. Quitting stops them all.");
  });
});

describe("QuitAddinButton", () => {
  it("asks first, then quits; Cancel and Escape do nothing", () => {
    const quit = vi.fn();
    const view = { phase: "idle" as const, quit };
    const r = render(<QuitAddinButton view={view} activeReplies={1} backgroundTasks={2} />);
    const button = r.container.querySelector('[data-slot="aui_addin_quit"]') as HTMLButtonElement;
    act(() => button.click());
    const warning = r.container.querySelector('[data-slot="aui_addin_quit_warning"]')!;
    expect(warning.textContent).toContain("1 reply is in progress and 2 background tasks are running");
    act(() => (r.container.querySelector('[data-slot="aui_addin_quit_cancel"]') as HTMLButtonElement).click());
    expect(r.container.querySelector('[data-slot="aui_addin_quit_confirm"]')).toBeNull();
    act(() => button.click());
    act(() => { document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" })); });
    expect(r.container.querySelector('[data-slot="aui_addin_quit_confirm"]')).toBeNull();
    expect(quit).not.toHaveBeenCalled();
    act(() => button.click());
    act(() => (r.container.querySelector('[data-slot="aui_addin_quit_confirm_button"]') as HTMLButtonElement).click());
    expect(quit).toHaveBeenCalledTimes(1);
  });

  it("renders nothing without the addon and shows the stopped screen after quitting", () => {
    expect(render(<QuitAddinButton view={undefined} activeReplies={0} backgroundTasks={0} />).container.innerHTML).toBe("");
    const screen = render(<AddinStoppedScreen view={{ phase: "stopped", quit: () => {} }} />);
    expect(screen.container.textContent).toContain("The addin has stopped.");
    expect(screen.container.textContent).toContain("Addins menu");
    expect(render(<AddinStoppedScreen view={{ phase: "idle", quit: () => {} }} />).container.innerHTML).toBe("");
  });
});
