// @vitest-environment jsdom
// Plan 211 (0.5.7.9053): after the Job brings its page back into the Viewer, the
// page reopens the conversation it showed before (and its unsent draft).
import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { renderHook, act, cleanup } from "@testing-library/react";
import { useShinyRuntime } from "./runtime";
import {
  parseViewerRestoreTarget, createPageViewReporter, usePageViewReport, saveReloadView, takeReloadView,
  pickRestoreTarget, serverRestoreTarget, reloadViewScope, initialRestoreTarget, RELOAD_VIEW_PREFIX,
} from "./viewer-restore";

type Handler = (data: unknown) => void;
let handlers: Map<string, Handler>;
// eslint-disable-next-line @typescript-eslint/no-explicit-any
let inputs: Array<{ id: string; value: any }>;

beforeEach(() => {
  handlers = new Map();
  inputs = [];
  localStorage.clear();
  sessionStorage.clear();
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (t: string, h: Handler) => handlers.set(t, h),
    setInputValue: (id: string, value: unknown) => inputs.push({ id, value }),
  };
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

async function fireR(type: string, data: unknown) {
  await act(async () => {
    handlers.get(`test:${type}`)?.(data);
  });
}

function setup(config: Record<string, unknown>) {
  return renderHook(() => useShinyRuntime("test", config));
}
const current = (r: ReturnType<typeof setup>["result"]) => r.current.runtime.threads.getState().mainThreadId;
const threadIds = (r: ReturnType<typeof setup>["result"]) => r.current.runtime.threads.getState().threadIds;
const loads = (threadId: string) =>
  inputs.filter((i) => i.value?.type === "load_session" && i.value?.threadId === threadId).length;
const restoreConfig = (restore: Record<string, unknown>, extra: Record<string, unknown> = {}) => ({
  persistence: "server", ...extra, addons: { viewerRestore: { version: 1, restore } },
});

describe("parseViewerRestoreTarget", () => {
  it("reads the target only from a valid viewerRestore addon", () => {
    expect(parseViewerRestoreTarget(undefined)).toBeNull();
    expect(parseViewerRestoreTarget({ addons: { viewerRestore: { version: 1 } } })).toBeNull();
    expect(parseViewerRestoreTarget({ addons: { viewerRestore: { version: 1, restore: { threadId: 3 } } } })).toBeNull();
    expect(parseViewerRestoreTarget({ addons: { viewerRestore: { version: 2, restore: { threadId: "a" } } } })).toBeNull();
    expect(parseViewerRestoreTarget(restoreConfig({ threadId: "a", project: "/p", draft: "d", extra: 1 })))
      .toEqual({ threadId: "a", project: "/p", draft: "d" });
    expect(parseViewerRestoreTarget(restoreConfig({ threadId: "a", project: 5 }))).toEqual({ threadId: "a" });
  });
});

describe("createPageViewReporter", () => {
  it("reports a conversation change at once and a draft after a pause", () => {
    vi.useFakeTimers();
    const sent: unknown[] = [];
    const reporter = createPageViewReporter((view) => sent.push(view), 800);
    reporter.update({ threadId: "a", project: "/p", draft: "" });
    expect(sent).toEqual([{ threadId: "a", project: "/p", draft: "" }]);
    reporter.update({ threadId: "a", project: "/p", draft: "h" });
    reporter.update({ threadId: "a", project: "/p", draft: "he" });
    expect(sent).toHaveLength(1);
    vi.advanceTimersByTime(800);
    expect(sent).toEqual([{ threadId: "a", project: "/p", draft: "" }, { threadId: "a", project: "/p", draft: "he" }]);
    reporter.update({ threadId: "a", project: "/p", draft: "he" });
    vi.advanceTimersByTime(800);
    expect(sent).toHaveLength(2);                 // nothing changed
    reporter.update({ threadId: "b", project: "/p", draft: "" });
    expect(sent).toHaveLength(3);
    reporter.update({ threadId: "b", project: "/p", draft: "x" });
    reporter.dispose();
    vi.advanceTimersByTime(800);
    expect(sent).toHaveLength(3);                 // disposed: the pending draft is dropped
  });
});

describe("Plan 211: the restored page reopens the last conversation", () => {
  it("switches to the target, loads its history, keeps its draft and drops the blank chat", async () => {
    const { result } = setup(restoreConfig({ threadId: "sess-b", draft: "half a question" }));
    const blank = current(result);
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }, { id: "sess-b", title: "B" }] });
    expect(current(result)).toBe("sess-b");
    expect(loads("sess-b")).toBe(1);
    expect(result.current.runtime.thread.composer.getState().text).toBe("half a question");
    expect(threadIds(result)).not.toContain(blank);
  });

  it("finds a conversation started in the old page through its session aliases", async () => {
    const { result } = setup(restoreConfig({ threadId: "t_1_local" }));
    await fireR("sessions", { sessions: [
      { id: "sess-c", title: "C", aliases: ["t_1_local"] }, { id: "sess-a", title: "A" },
    ] });
    expect(current(result)).toBe("sess-c");
    expect(loads("sess-c")).toBe(1);
  });

  it("stays on the new chat when the conversation is gone or archived, keeping the draft", async () => {
    const { result } = setup(restoreConfig({ threadId: "sess-x", draft: "keep me" }));
    const blank = current(result);
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }, { id: "sess-x", title: "X", archived: true }] });
    expect(current(result)).toBe(blank);
    expect(loads("sess-a")).toBe(0);
    expect(result.current.runtime.thread.composer.getState().text).toBe("keep me");
  });

  it("applies once: a later catalog does not pull the user back", async () => {
    const { result } = setup(restoreConfig({ threadId: "sess-b" }));
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }, { id: "sess-b", title: "B" }] });
    expect(current(result)).toBe("sess-b");
    await act(async () => result.current.runtime.threads.switchToThread("sess-a"));
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }, { id: "sess-b", title: "B" }] });
    expect(current(result)).toBe("sess-a");
  });

  it("in a Workspace, moves the working folder to the conversation's project", async () => {
    const { result } = setup(restoreConfig({ threadId: "sess-p", project: "/proj/two" }, { workspace_mode: true }));
    await fireR("sessions", { sessions: [
      { id: "sess-o", title: "O", project: "/proj/one" }, { id: "sess-p", title: "P", project: "/proj/two" },
    ] });
    expect(current(result)).toBe("sess-p");
    expect(inputs.some((i) => i.id === "test_set_working_dir" && i.value?.path === "/proj/two")).toBe(true);
  });

  it("without a target nothing changes", async () => {
    const { result } = setup({ persistence: "server", addons: { viewerRestore: { version: 1 } } });
    const blank = current(result);
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }] });
    expect(current(result)).toBe(blank);
  });
});

describe("Plan 211: the page reports its conversation and draft to the Job", () => {
  const views = () => inputs.filter((i) => i.id === "test_page_view").map((i) => i.value);

  it("sends the current conversation, then the draft after a pause", async () => {
    const config = { persistence: "server", addons: { viewerRestore: { version: 1 } } };
    const { result } = renderHook(() => {
      const rt = useShinyRuntime("test", config);
      usePageViewReport("test", config, rt.runtime.thread.composer, rt.currentThreadId, rt.currentProject);
      return rt;
    });
    expect(result.current.runtime.thread.composer).toBe(result.current.runtime.thread.composer);
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }] });
    expect(views().at(-1)).toMatchObject({ threadId: current(result), draft: "" });
    await act(async () => result.current.runtime.threads.switchToThread("sess-a"));
    expect(views().at(-1)).toMatchObject({ threadId: "sess-a" });
    await act(async () => result.current.runtime.thread.composer.setText("typing"));
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 900)); });
    expect(views().at(-1)).toEqual({ threadId: "sess-a", project: "", draft: "typing" });
  });

  it("reports nothing without the viewerRestore addon", async () => {
    const config = { persistence: "server" };
    renderHook(() => {
      const rt = useShinyRuntime("test", config);
      usePageViewReport("test", config, rt.runtime.thread.composer, rt.currentThreadId, rt.currentProject);
      return rt;
    });
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }] });
    expect(views()).toHaveLength(0);
  });
});

// 0.5.8.9045: Reconnect reloads the page by itself; the reloaded page reopens the
// conversation the page showed, even though the Job has no restore target for it.
describe("0.5.8.9045: the conversation survives a reload the page does itself", () => {
  const KEY = "0123456789abcdef";
  const reloadConfig = (restore?: Record<string, unknown>, now?: number) => ({
    persistence: "server",
    addons: {
      networkWatch: { version: 1, key: KEY, heartbeatSecs: 15 },
      viewerRestore: { version: 1, ...(restore ? { restore } : {}), ...(now !== undefined ? { now } : {}) },
    },
  });

  it("saves and reads the view once; old or broken saves are ignored", () => {
    saveReloadView("s", { threadId: "t_1", project: "/p", draft: "d" }, sessionStorage, 1_000);
    expect(takeReloadView("s", sessionStorage, 2_000)).toEqual({ threadId: "t_1", project: "/p", draft: "d", at: 1_000 });
    expect(takeReloadView("s", sessionStorage, 2_000)).toBeNull();
    saveReloadView("s", { threadId: "t_1" }, sessionStorage, 1_000);
    expect(takeReloadView("s", sessionStorage, 1_000 + 3 * 60_000)).toBeNull();
    sessionStorage.setItem(RELOAD_VIEW_PREFIX + "s", "{not json");
    expect(takeReloadView("s", sessionStorage, 1_000)).toBeNull();
    saveReloadView("s", { threadId: "" }, sessionStorage, 1_000);
    expect(sessionStorage.getItem(RELOAD_VIEW_PREFIX + "s")).toBeNull();
  });

  it("the newer of the Job's target and the page's own save wins", () => {
    const job = serverRestoreTarget(reloadConfig({ threadId: "sess-job", at: 100 }, 160), 1_000_000);
    expect(job).toEqual({ threadId: "sess-job", at: 1_000_000 - 60_000 });
    expect(pickRestoreTarget(job, { threadId: "sess-mine", at: 1_000_000 - 1_000 })).toEqual({ threadId: "sess-mine" });
    expect(pickRestoreTarget(job, { threadId: "sess-mine", at: 1_000_000 - 90_000 })).toEqual({ threadId: "sess-job" });
    expect(pickRestoreTarget({ threadId: "sess-job" }, { threadId: "sess-mine", at: 1 })).toEqual({ threadId: "sess-mine" });
    expect(pickRestoreTarget(job, null)).toEqual({ threadId: "sess-job" });
    expect(pickRestoreTarget(null, null)).toBeNull();
  });

  it("a page loaded after Reconnect reopens the saved conversation, once", async () => {
    const config = reloadConfig();
    saveReloadView(reloadViewScope(config, "test"), { threadId: "t_9_local", draft: "unsent" });
    const { result } = setup(config);
    await fireR("sessions", { sessions: [{ id: "sess-a", title: "A" }, { id: "sess-n", title: "N", aliases: ["t_9_local"] }] });
    expect(current(result)).toBe("sess-n");
    expect(loads("sess-n")).toBe(1);
    expect(result.current.runtime.thread.composer.getState().text).toBe("unsent");
    expect(sessionStorage.getItem(RELOAD_VIEW_PREFIX + reloadViewScope(config, "test"))).toBeNull();
  });

  it("the saved view is per addin: another addin's page in the same tab does not take it", () => {
    const mine = reloadConfig();
    saveReloadView(reloadViewScope(mine, "test"), { threadId: "sess-a" });
    const other = { addons: { networkWatch: { version: 1, key: "fedcba9876543210" }, viewerRestore: { version: 1 } } };
    expect(initialRestoreTarget(other, "test")).toBeNull();
    expect(initialRestoreTarget(mine, "test")).toEqual({ threadId: "sess-a" });
    expect(initialRestoreTarget(mine, "test")).toEqual({ threadId: "sess-a" });   // same answer for the same config
  });

  it("without the viewerRestore addon nothing is read", () => {
    saveReloadView("test", { threadId: "sess-a" });
    expect(initialRestoreTarget({ addons: {} }, "test")).toBeNull();
    expect(sessionStorage.getItem(RELOAD_VIEW_PREFIX + "test")).not.toBeNull();
  });
});
