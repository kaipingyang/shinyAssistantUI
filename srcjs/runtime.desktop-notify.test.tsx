// @vitest-environment jsdom
// Plan 214: desktop notifications wired to the runtime's own run-end, error,
// approval and history events (no timers).
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, renderHook } from "@testing-library/react";
import { useShinyRuntime } from "./runtime";
import { PREF_KEY } from "./desktop-notify";

type Handler = (data: unknown) => void;
let handlers: Map<string, Handler>;
let made: Array<{ title: string; body?: string; tag?: string }>;

const setVisibility = (state: "visible" | "hidden") =>
  Object.defineProperty(document, "visibilityState", { value: state, configurable: true });

beforeEach(() => {
  handlers = new Map();
  made = [];
  localStorage.clear();
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (t: string, h: Handler) => handlers.set(t, h),
    setInputValue: () => undefined,
  };
  const FakeNotification = function (title: string, options?: NotificationOptions) {
    made.push({ title, body: options?.body, tag: options?.tag });
    return { close: () => undefined, onclick: null };
  } as unknown as typeof Notification;
  Object.assign(FakeNotification, { permission: "granted", requestPermission: async () => "granted" });
  vi.stubGlobal("Notification", FakeNotification);
  setVisibility("hidden");
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  setVisibility("visible");
});

async function fireR(type: string, data: unknown) {
  await act(async () => { handlers.get(`test:${type}`)?.(data); });
}

const addinConfig = { addons: { desktopNotify: { version: 1 } }, ui_capabilities: { agent_label: "Kiro" } };

function setup(config: Record<string, unknown>) {
  return renderHook(() => useShinyRuntime("test", config));
}

async function send(result: ReturnType<typeof setup>["result"]) {
  await act(async () => {
    result.current.runtime.thread.composer.setText("hi");
    await result.current.runtime.thread.composer.send();
  });
  return result.current.runtime.threads.getState().mainThreadId;
}

describe("runtime desktop notifications", () => {
  it("fires once with the committed reply when a run ends while hidden", async () => {
    localStorage.setItem(PREF_KEY, "1");
    const { result } = setup(addinConfig);
    const tid = await send(result);
    await act(async () => {
      handlers.get("test:chunk")?.({ text: "All tests pass.\nDetails", threadId: tid });
      handlers.get("test:done")?.({ threadId: tid });
    });
    expect(made).toHaveLength(1);
    expect(made[0]).toMatchObject({ title: "hi", body: "All tests pass.", tag: `aui:${tid}:done` });
  });

  it("fires for an approval card and an error", async () => {
    localStorage.setItem(PREF_KEY, "1");
    const { result } = setup(addinConfig);
    const tid = await send(result);
    await fireR("tool-call", {
      threadId: tid, toolCallId: "c1", toolName: "Bash", args: {}, argsText: "{}",
      annotations: { requiresApproval: true, inputId: "test" },
    });
    await fireR("error", { threadId: tid, message: "provider failed\nstack" });
    expect(made.map((m) => m.body)).toEqual(["Waiting for your approval: Bash", "Error: provider failed"]);
  });

  it("stays silent while visible, while the preference is off, and without the addon", async () => {
    setVisibility("visible");
    const focus = vi.spyOn(document, "hasFocus").mockReturnValue(true);
    localStorage.setItem(PREF_KEY, "1");
    const visible = setup(addinConfig);
    let tid = await send(visible.result);
    await fireR("chunk", { text: "x", threadId: tid });
    await fireR("done", { threadId: tid });
    cleanup();
    focus.mockRestore();

    setVisibility("hidden");
    localStorage.setItem(PREF_KEY, "0");
    const off = setup(addinConfig);
    tid = await send(off.result);
    await fireR("done", { threadId: tid });
    expect(Object.keys(localStorage).filter((key) => key.startsWith("aui-notify-runs"))).toEqual([]);
    cleanup();

    localStorage.setItem(PREF_KEY, "1");
    const plain = setup({});
    tid = await send(plain.result);
    await fireR("done", { threadId: tid });
    expect(made).toHaveLength(0);
  });
  it("0.5.8.9056: on by default with a granted permission, no Settings action", async () => {
    const { result } = setup(addinConfig);
    const tid = await send(result);
    await fireR("chunk", { threadId: tid, text: "Default on" });
    await fireR("done", { threadId: tid });
    expect(made.map((n) => n.body)).toEqual(["Default on"]);
  });

  it("0.5.8.9056: a never-asked permission is requested once, on the first Send", async () => {
    const ask = vi.fn(async () => "default" as NotificationPermission);
    Object.assign(globalThis.Notification as object, { permission: "default", requestPermission: ask });
    const { result } = setup(addinConfig);
    expect(ask).not.toHaveBeenCalled();
    const tid = await send(result);
    expect(ask).toHaveBeenCalledTimes(1);
    await fireR("done", { threadId: tid });
    await send(result);
    expect(ask).toHaveBeenCalledTimes(1);
    expect(made).toHaveLength(0);
  });
});
