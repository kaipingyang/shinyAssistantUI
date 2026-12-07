// @vitest-environment jsdom
// Plan 212 (0.5.7.9054): the hook wiring (timer, Shiny input/message, window events).
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { renderHook } from "@testing-library/react";
import { useNetworkWatch, STORE_PREFIX, type RecordFn } from "./network-watch";

const KEY = "00112233445566778899aabb";

describe("useNetworkWatch", () => {
  let inputs: Array<{ name: string; value: unknown }>;
  let handlers: Record<string, (data: unknown) => void>;
  let socket: EventTarget & { readyState: number };

  beforeEach(() => {
    vi.useFakeTimers();
    localStorage.clear();
    inputs = [];
    handlers = {};
    socket = Object.assign(new EventTarget(), { readyState: 1 });
    (globalThis as Record<string, unknown>).Shiny = {
      setInputValue: (name: string, value: unknown) => inputs.push({ name, value }),
      addCustomMessageHandler: (type: string, fn: (data: unknown) => void) => { handlers[type] = fn; },
      shinyapp: { $socket: socket },
    };
  });
  afterEach(() => {
    vi.useRealTimers();
    delete (globalThis as Record<string, unknown>).Shiny;
  });

  it("does nothing without the addon", () => {
    const rows: unknown[] = [];
    const ref = { current: () => ((e: string, m: unknown) => rows.push([e, m])) as RecordFn };
    renderHook(() => useNetworkWatch("w1", { addons: {} }, ref));
    vi.advanceTimersByTime(60_000);
    expect(inputs).toHaveLength(0);
    expect(Object.keys(handlers)).toHaveLength(0);
  });

  it("pings on the heartbeat, measures the pong and reports a WebSocket close", () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    const ref = { current: () => ((e: string, m: Record<string, unknown>) => rows.push([e, m])) as RecordFn };
    const config = { addons: { networkWatch: { version: 1, key: KEY, heartbeatSecs: 15 } } };
    const { unmount } = renderHook(() => useNetworkWatch("w2", config, ref));
    vi.advanceTimersByTime(15_000);
    expect(inputs).toEqual([{ name: "w2_page_ping", value: { seq: 1, rttP50Ms: 0, rttMaxMs: 0, offlineCount: 0 } }]);
    vi.advanceTimersByTime(35);
    handlers["w2:page-pong"]({ seq: 1 });
    window.dispatchEvent(new Event("offline"));
    const close = Object.assign(new Event("close"), { code: 1006 });
    socket.dispatchEvent(close);
    expect(localStorage.getItem(STORE_PREFIX + KEY)).toContain("ws_closed");
    // Reported after the connection is back.
    document.dispatchEvent(new Event("shiny:connected"));
    expect(rows.map(([, m]) => m.kind)).toEqual(["offline", "ws_closed", "ws_open"]);
    expect(rows.find(([, m]) => m.kind === "ws_closed")?.[1].closeCode).toBe(1006);
    vi.advanceTimersByTime(15_000);
    expect(inputs[1].value).toMatchObject({ seq: 2, rttP50Ms: 35, rttMaxMs: 35, offlineCount: 1 });
    // pagehide writes the departure synchronously.
    window.dispatchEvent(new Event("pagehide"));
    expect(localStorage.getItem(STORE_PREFIX + KEY)).toContain("page_left");
    unmount();
    vi.advanceTimersByTime(60_000);
    expect(inputs).toHaveLength(2);
  });
});
