/** @vitest-environment jsdom */
import { act, cleanup, render, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AUTO_RELOAD_LIMIT, allowAutoReload, parseConnectionRecoveryAddon, rememberDisconnect,
  takeConnectionGap, useConnectionRecovery, probeAddin, reportJobResponsive, PROBE_TIMEOUT_MS,
} from "./connection-recovery";
import { ConnectionLostBanner } from "./components/assistant-ui/connection-lost-banner";
import { sanitizeDiagnosticsEvent } from "./diagnostics";

const config = { addons: { connectionRecovery: { version: 1 } } };
const memoryStore = () => {
  const data = new Map<string, string>();
  return {
    getItem: (k: string) => data.get(k) ?? null,
    setItem: (k: string, v: string) => { data.set(k, v); },
    removeItem: (k: string) => { data.delete(k); },
  };
};
const setVisibility = (state: "visible" | "hidden") => {
  Object.defineProperty(document, "visibilityState", { value: state, configurable: true });
  document.dispatchEvent(new Event("visibilitychange"));
};

beforeEach(() => { vi.useFakeTimers(); setVisibility("visible"); });
afterEach(() => { cleanup(); vi.useRealTimers(); });

describe("connection recovery helpers (Plan 194)", () => {
  it("is offered only when the addin declares it", () => {
    expect(parseConnectionRecoveryAddon(config)).toBe(true);
    expect(parseConnectionRecoveryAddon({})).toBe(false);
  });

  it("remembers the first disconnect and reports the gap once", () => {
    const store = memoryStore();
    rememberDisconnect(store, 1_000, false);
    rememberDisconnect(store, 5_000, true);  // later disconnects keep the first time
    store.setItem("aui-connection-reload-reason", "auto_reload");
    expect(takeConnectionGap(store, 61_000)).toEqual({ durationMs: 60_000, visibility: "hidden", recovery: "auto_reload" });
    expect(takeConnectionGap(store, 62_000)).toBeNull();
  });

  it("reports a plain page reload when nothing triggered it", () => {
    const store = memoryStore();
    rememberDisconnect(store, 1_000, true);
    expect(takeConnectionGap(store, 3_000)).toEqual({ durationMs: 2_000, visibility: "visible", recovery: "page_reload" });
  });

  it("the gap event passes the diagnostics allowlist", () => {
    expect(sanitizeDiagnosticsEvent("connection_gap", { durationMs: 900_000, visibility: "hidden", recovery: "auto_reload" }, 1)).not.toBeNull();
    expect(sanitizeDiagnosticsEvent("connection_gap", { durationMs: 1, visibility: "hidden", recovery: "teleport" }, 1)).toBeNull();
  });

  it("limits automatic reloads within the window", () => {
    const store = memoryStore();
    for (let i = 0; i < AUTO_RELOAD_LIMIT; i += 1) expect(allowAutoReload(store, 1_000 + i)).toBe(true);
    expect(allowAutoReload(store, 2_000)).toBe(false);
    expect(allowAutoReload(store, 1_000 + 5 * 60_000 + 10)).toBe(true);
  });
});

describe("useConnectionRecovery", () => {
  const flush = async () => { await act(async () => { await vi.advanceTimersByTimeAsync(2_100); }); };

  it("0.5.8.9045: saves the conversation just before Reconnect reloads, and not when it does not", async () => {
    const order: string[] = [];
    const beforeReload = vi.fn(() => order.push("save"));
    const reload = vi.fn(() => order.push("reload"));
    let answer: boolean | "timeout" = "timeout";
    const probe = vi.fn(async () => answer);
    const { result } = renderHook(() => useConnectionRecovery(config, false, { probe, reload, storage: memoryStore(), beforeReload }));
    await act(async () => { result.current!.reconnect(); await vi.advanceTimersByTimeAsync(10); });
    expect(result.current!.phase).toBe("not_responding");
    expect(beforeReload).not.toHaveBeenCalled();
    answer = true;
    await act(async () => { result.current!.reconnect(); await vi.advanceTimersByTimeAsync(10); });
    expect(order).toEqual(["save", "reload"]);
  });

  it("0.5.8.9045: a failing save does not stop the reload", async () => {
    const reload = vi.fn();
    const { result } = renderHook(() => useConnectionRecovery(config, false, {
      probe: async () => true, reload, storage: memoryStore(), beforeReload: () => { throw new Error("x"); },
    }));
    await act(async () => { result.current!.reconnect(); await vi.advanceTimersByTimeAsync(10); });
    expect(reload).toHaveBeenCalledTimes(1);
  });

  it("reloads after a disconnect when the app still answers", async () => {
    const store = memoryStore();
    const reload = vi.fn();
    const probe = vi.fn(async () => true);
    const { result } = renderHook(() => useConnectionRecovery(config, false, { probe, reload, storage: store }));
    expect(result.current!.phase).toBe("connected");
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    expect(result.current!.phase).toBe("lost");
    await flush();
    expect(probe).toHaveBeenCalledTimes(1);
    expect(reload).toHaveBeenCalledTimes(1);
    expect(store.getItem("aui-connection-reload-reason")).toBe("auto_reload");
  });

  it("waits while the page is hidden and reconnects when it becomes visible", async () => {
    const reload = vi.fn();
    const probe = vi.fn(async () => true);
    renderHook(() => useConnectionRecovery(config, false, { probe, reload, storage: memoryStore() }));
    setVisibility("hidden");
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    await flush();
    await act(async () => { await vi.advanceTimersByTimeAsync(60_000); });
    expect(probe).not.toHaveBeenCalled();
    await act(async () => { setVisibility("visible"); await vi.advanceTimersByTimeAsync(0); });
    expect(reload).toHaveBeenCalledTimes(1);
  });

  it("says the addin is not responding when the probe fails, and retries", async () => {
    const reload = vi.fn();
    let up = false;
    const probe = vi.fn(async () => up);
    const { result } = renderHook(() => useConnectionRecovery(config, false, { probe, reload, storage: memoryStore() }));
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    await flush();
    expect(result.current!.phase).toBe("unreachable");
    expect(reload).not.toHaveBeenCalled();
    up = true;
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000); });
    expect(reload).toHaveBeenCalledTimes(1);
  });

  it("does nothing for a Quit (suppressed) or without the addon", async () => {
    const reload = vi.fn();
    const probe = vi.fn(async () => true);
    const quit = renderHook(() => useConnectionRecovery(config, true, { probe, reload, storage: memoryStore() }));
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    await flush();
    expect(quit.result.current!.phase).toBe("connected");
    expect(probe).not.toHaveBeenCalled();
    const off = renderHook(() => useConnectionRecovery({}, false, { probe, reload }));
    expect(off.result.current).toBeUndefined();
  });

  it("stops automatic reloads after the limit and offers Reconnect", async () => {
    const store = memoryStore();
    for (let i = 0; i < AUTO_RELOAD_LIMIT; i += 1) allowAutoReload(store, Date.now());
    const reload = vi.fn();
    const { result } = renderHook(() => useConnectionRecovery(config, false, { probe: async () => true, reload, storage: store }));
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    await flush();
    expect(result.current!.phase).toBe("paused");
    expect(reload).not.toHaveBeenCalled();
    await act(async () => { result.current!.reconnect(); await vi.advanceTimersByTimeAsync(0); });
    expect(reload).toHaveBeenCalledTimes(1);
    expect(store.getItem("aui-connection-reload-reason")).toBe("manual_reload");
  });
});

describe("ConnectionLostBanner", () => {
  it("explains the state and offers Reconnect; hidden while connected", () => {
    const reconnect = vi.fn();
    const r = render(<ConnectionLostBanner recovery={{ phase: "unreachable", reconnect }} />);
    expect(r.container.textContent).toContain("Addins menu");
    act(() => (r.container.querySelector('[data-slot="aui_connection_reconnect"]') as HTMLButtonElement).click());
    expect(reconnect).toHaveBeenCalledTimes(1);
    r.rerender(<ConnectionLostBanner recovery={{ phase: "connected", reconnect }} />);
    expect(r.container.innerHTML).toBe("");
  });
});

describe("Shiny connection events arrive through jQuery (Plan 194)", () => {
  it("reacts to a jQuery-triggered shiny:disconnected that native listeners never see", async () => {
    const handlers = new Map<string, Set<() => void>>();
    const jq = () => ({
      on: (event: string, handler: () => void) => {
        if (!handlers.has(event)) handlers.set(event, new Set());
        handlers.get(event)!.add(handler);
      },
      off: (event: string, handler: () => void) => { handlers.get(event)?.delete(handler); },
    });
    (globalThis as { jQuery?: unknown }).jQuery = jq;
    try {
      const reload = vi.fn();
      const { result, unmount } = renderHook(() =>
        useConnectionRecovery(config, false, { probe: async () => true, reload, storage: memoryStore() }));
      act(() => { for (const h of handlers.get("shiny:disconnected") ?? []) h(); });
      expect(result.current!.phase).toBe("lost");
      await act(async () => { await vi.advanceTimersByTimeAsync(2_100); });
      expect(reload).toHaveBeenCalledTimes(1);
      unmount();
      expect(handlers.get("shiny:disconnected")?.size ?? 0).toBe(0);
    } finally {
      delete (globalThis as { jQuery?: unknown }).jQuery;
    }
  });
});

describe("not responding (0.5.8.9039)", () => {
  it("the page probe gives up after 5 s and says it timed out", async () => {
    const fetchImpl = vi.fn((_url: string, init?: RequestInit) => new Promise<Response>((_resolve, reject) => {
      init?.signal?.addEventListener("abort", () => reject(new DOMException("aborted", "AbortError")));
    }));
    expect(PROBE_TIMEOUT_MS).toBe(5_000);
    const pending = probeAddin(fetchImpl as unknown as typeof fetch, "http://x/");
    await vi.advanceTimersByTimeAsync(4_999);
    let settled = false;
    void pending.then(() => { settled = true; });
    await vi.advanceTimersByTimeAsync(0);
    expect(settled).toBe(false);
    await vi.advanceTimersByTimeAsync(1);
    await expect(pending).resolves.toBe("timeout");
    await expect(probeAddin((async () => ({ ok: true }) as Response) as typeof fetch, "http://x/")).resolves.toBe(true);
    await expect(probeAddin((async () => { throw new TypeError("net"); }) as typeof fetch, "http://x/")).resolves.toBe(false);
  });

  it("a timed-out probe after a disconnect shows not responding, not unreachable", async () => {
    const reload = vi.fn();
    const { result } = renderHook(() => useConnectionRecovery(config, false, {
      probe: async () => "timeout", reload, storage: memoryStore(),
    }));
    act(() => { document.dispatchEvent(new Event("shiny:disconnected")); });
    await act(async () => { await vi.advanceTimersByTimeAsync(2_100); });
    expect(result.current!.phase).toBe("not_responding");
    expect(reload).not.toHaveBeenCalled();
  });

  it("follows the heartbeat while connected: silent Job, then back", () => {
    const reload = vi.fn();
    const probe = vi.fn(async () => true);
    const { result } = renderHook(() => useConnectionRecovery(config, false, { probe, reload, storage: memoryStore() }));
    act(() => { reportJobResponsive(false); });
    expect(result.current!.phase).toBe("not_responding");
    act(() => { reportJobResponsive(true); });
    expect(result.current!.phase).toBe("connected");
    expect(probe).not.toHaveBeenCalled();
    expect(reload).not.toHaveBeenCalled();
  });

  it("the banner explains how to restart a stuck addin", () => {
    const r = render(<ConnectionLostBanner recovery={{ phase: "not_responding", reconnect: vi.fn() }} />);
    // 0.5.8.9045: says what was seen, not a cause (no "busy with a long task").
    expect(r.container.textContent).toContain("The addin did not answer within 5 s.");
    expect(r.container.textContent).not.toMatch(/busy|long task/);
    expect(r.container.textContent).not.toContain("addin_status");
    act(() => (r.container.querySelector('[data-slot="aui_connection_restart"]') as HTMLButtonElement).click());
    expect(r.container.textContent).toContain("shinyAssistantUI::addin_status()");
    expect(r.container.textContent).toContain("Addins menu");
  });
});
