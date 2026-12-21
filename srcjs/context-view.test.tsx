// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";
import type { ReactNode } from "react";
import { act, fireEvent, render, renderHook } from "@testing-library/react";
import {
  EMPTY_CONTEXT_STATE, USAGE_HISTORY_MAX, appendUsagePoint, cacheSplit, categoryTone, contextEntryLabel, contextLevel,
  contextPercent, contextStatusFor, isReserveCategory, parseContextValue, reduceContextResult, useContextView,
  windowSegments, type ContextView, type ContextViewApi, type UsagePoint,
} from "./context-view";
import { ContextEntry, ContextTabBody, formatTokens } from "./components/assistant-ui/context-view";
import { ShinyConfigContext, type ShinyConfigCtx } from "./shiny-config-context";

const reply = {
  connected: true,
  view: {
    model: "claude-test", totalTokens: 15899, maxTokens: 1_000_000, percentage: 2,
    autoCompact: { enabled: true, threshold: 967000 },
    categories: [
      { name: "System tools", tokens: 6408, kind: "system" },
      { name: "Messages", tokens: 7419 },
      { name: "Free space", tokens: 951101 },
      { name: "", tokens: 3 },
      { name: "bad", tokens: "x" },
    ],
    breakdown: [{ label: "Tool calls", tokens: 82 }],
    memoryFiles: [{ name: "CLAUDE.md", tokens: 120 }, { tokens: 3 }],
    mcpToolCount: 3, skillCount: 12,
    mcpTools: [{ name: "codegraph_explore", server: "codegraph", tokens: 2900 }, { name: "ask", tokens: 1400 }, { server: "x" }],
  },
};

describe("context view state", () => {
  it("parses the structured reply", () => {
    const parsed = parseContextValue(reply)!;
    expect(parsed.connected).toBe(true);
    expect(parsed.view!.categories.map((c) => c.name)).toEqual(["System tools", "Messages", "Free space"]);
    expect(parsed.view!.memoryFiles).toEqual([{ name: "CLAUDE.md", tokens: 120 }]);
    expect(parsed.view!.autoCompact).toEqual({ enabled: true, threshold: 967000 });
    expect(parsed.view!.mcpTools).toEqual([
      { name: "codegraph_explore", server: "codegraph", tokens: 2900 }, { name: "ask", server: undefined, tokens: 1400 },
    ]);
    expect(parsed.view!.mcpToolCount).toBe(3);
    expect(parseContextValue({ view: null, connected: false })).toEqual({ view: null, connected: false });
    expect(parseContextValue("x")).toBeNull();
  });

  it("reduces results and errors", () => {
    let state = reduceContextResult(EMPTY_CONTEXT_STATE, { status: "ok", value: reply }, 7);
    expect(state.view?.totalTokens).toBe(15899);
    expect(state.updatedAt).toBe(7);
    state = reduceContextResult(state, { status: "error", message: "timeout" });
    expect(state.error).toBe("timeout");
    expect(state.view).not.toBeNull();
  });

  it("computes percent and reserve categories", () => {
    expect(contextPercent(500, 1000)).toBe(50);
    expect(contextPercent(500, 1000, 7)).toBe(7);
    expect(contextPercent(undefined, 1000)).toBeUndefined();
    expect(contextPercent(5, 0)).toBeUndefined();
    expect(contextPercent(2000, 1000)).toBe(100);
    expect(isReserveCategory({ name: "Free space", tokens: 1 })).toBe(true);
    expect(isReserveCategory({ name: "Autocompact buffer", tokens: 1 })).toBe(true);
    expect(isReserveCategory({ name: "Messages", tokens: 1 })).toBe(false);
    expect(formatTokens(15899)).toBe("15.9k");
    expect(formatTokens(1_000_000)).toBe("1M");
    expect(formatTokens(undefined)).toBe("—");
  });

  it("hook sends a silent request and keeps threads apart", () => {
    const send = vi.fn();
    const hook = renderHook((props: { threadId: string }) => useContextView({
      enabled: true, threadId: props.threadId, dispatch: send, makeRequestId: () => "c1",
    }), { initialProps: { threadId: "t1" } });
    act(() => hook.result.current.api!.refresh());
    expect(send).toHaveBeenCalledWith("context_view", "t1", { requestId: "c1", silent: true });
    expect(hook.result.current.consume({ requestId: "zzz", status: "ok" })).toBe(false);
    act(() => { hook.result.current.consume({ requestId: "c1", status: "ok", value: reply }); });
    expect(hook.result.current.api!.state.view?.model).toBe("claude-test");
    hook.rerender({ threadId: "t2" });
    expect(hook.result.current.api!.state.view).toBeNull();
  });
});

const baseContext: ShinyConfigCtx = {
  tools: [], commands: [], actionItems: [{ id: "compact", command: "compact", label: "Compact conversation" }],
  showTimestamps: false, onEnqueue: () => {}, onRename: () => {}, onInvokeAction: vi.fn(),
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false }, searchWorkspace: () => {},
};
const withConfig = (node: ReactNode, extra: Partial<ShinyConfigCtx> = {}) => (
  <ShinyConfigContext.Provider value={{ ...baseContext, ...extra }}>{node}</ShinyConfigContext.Provider>
);
const viewWith = (messages: number): ContextView => ({
  model: "claude-sonnet-4.6", totalTokens: 34700 + messages, maxTokens: 200000,
  autoCompact: { enabled: true, threshold: 155000 },
  categories: [
    { name: "System prompt", tokens: 3100 }, { name: "System tools", tokens: 14200 },
    { name: "MCP tools", tokens: 9800 }, { name: "Custom agents", tokens: 1200 },
    { name: "Memory files", tokens: 6400 }, { name: "Messages", tokens: messages },
  ],
  breakdown: [{ label: "Tool results", tokens: 15900 }], memoryFiles: [{ name: "CLAUDE.md", tokens: 4100 }],
  mcpToolCount: 14, mcpTools: [{ name: "codegraph_explore", server: "codegraph", tokens: 2900 }], skillCount: 9,
});
const apiFor = (view: ContextView | null, refresh = vi.fn()): ContextViewApi => ({
  state: { ...EMPTY_CONTEXT_STATE, view, connected: Boolean(view), updatedAt: view ? 1000 : null }, refresh,
});

describe("context thresholds (one shared function)", () => {
  it("uses 80 % and 95 % of the limit", () => {
    expect(contextStatusFor(79, 100)).toBe("normal");
    expect(contextStatusFor(80, 100)).toBe("warning");
    expect(contextStatusFor(94.9, 100)).toBe("warning");
    expect(contextStatusFor(95, 100)).toBe("critical");
    expect(contextStatusFor(undefined, 100)).toBe("unknown");
    expect(contextStatusFor(5, 0)).toBe("unknown");
  });

  it("measures against the auto-compact threshold, or the window when it is off", () => {
    const ok = contextLevel(viewWith(27700), 1000);
    expect(ok).toMatchObject({ status: "normal", used: 62400, window: 200000, threshold: 155000, limit: 155000, left: 92600, percent: 31, source: "view" });
    expect(contextLevel(viewWith(93300), 1000)).toMatchObject({ status: "warning", used: 128000, left: 27000 });
    expect(contextLevel(viewWith(114800), 1000)).toMatchObject({ status: "critical", left: 5500 });
    const off = { ...viewWith(114800), autoCompact: { enabled: false, threshold: 155000 } };
    expect(contextLevel(off, 1000)).toMatchObject({ status: "normal", threshold: undefined, limit: 200000, left: 50500 });
  });

  it("takes the newer reading of context_view and the usage event", () => {
    const view = viewWith(27700);
    expect(contextLevel(view, 1000, { contextTokens: 150000, contextWindow: 200000, receivedAt: 2000 }))
      .toMatchObject({ source: "usage", used: 150000, threshold: 155000, status: "critical", percent: 75 });
    expect(contextLevel(view, 3000, { contextTokens: 150000, contextWindow: 200000, receivedAt: 2000 }))
      .toMatchObject({ source: "view", used: 62400 });
    expect(contextLevel(null, null, { contextTokens: 170000, contextWindow: 200000, receivedAt: 1 }))
      .toMatchObject({ source: "usage", limit: 200000, status: "warning" });
    expect(contextLevel(null, null)).toMatchObject({ source: "none", status: "unknown" });
  });

  it("labels the ring with percent, or tokens left in Warning / Critical", () => {
    expect(contextEntryLabel(contextLevel(viewWith(27700), 1))).toBe("31%");
    expect(contextEntryLabel(contextLevel(viewWith(93300), 1))).toBe("27k left");
    expect(contextEntryLabel(contextLevel(viewWith(114800), 1))).toBe("5.5k left");
    expect(contextEntryLabel(contextLevel(null, null))).toBe("Context");
    expect(formatTokens(200000)).toBe("200k");
    expect(formatTokens(62400)).toBe("62.4k");
  });
});

describe("window segments and categories", () => {
  it("derives free space and the auto-compact buffer when the CLI does not send them", () => {
    const view = viewWith(27700);
    const { segments, used, free, buffer, derivedReserve } = windowSegments(view, contextLevel(view, 1));
    expect(used).toBe(62400);
    expect(free).toBe(92600);
    expect(buffer).toBe(45000);
    expect(derivedReserve).toBe(true);
    expect(segments.map((s) => s.tone)).toEqual(["sys", "tools", "mcp", "other", "mem", "msg", "free", "buffer"]);
  });

  it("keeps the CLI's own reserve rows", () => {
    const view = { ...viewWith(27700), categories: [...viewWith(27700).categories,
      { name: "Free space", tokens: 90000 }, { name: "Autocompact buffer", tokens: 47600 }] };
    const out = windowSegments(view, contextLevel(view, 1));
    expect(out).toMatchObject({ free: 90000, buffer: 47600, derivedReserve: false });
    expect(categoryTone("Autocompact buffer")).toBe("buffer");
    expect(categoryTone("Skills")).toBe("other");
  });
});

describe("per-turn usage history", () => {
  it("merges a repeat of the same result and keeps at most 60 points", () => {
    let history: UsagePoint[] = [];
    history = appendUsagePoint(history, { t: 1, costUsd: 0.1, tokens: 10, turns: 1, durationMs: 5 });
    history = appendUsagePoint(history, { t: 2, costUsd: 0.1, tokens: 10, turns: 1, durationMs: 5, contextTokens: 900 });
    expect(history).toEqual([{ t: 1, costUsd: 0.1, tokens: 10, turns: 1, durationMs: 5, contextTokens: 900 }]);
    for (let i = 0; i < 80; i += 1) history = appendUsagePoint(history, { t: 10 + i, tokens: 100 + i, turns: i + 2 });
    expect(history.length).toBe(USAGE_HISTORY_MAX);
    expect(history[history.length - 1]!.tokens).toBe(179);
  });

  it("splits cache figures; hit is derived", () => {
    expect(cacheSplit({})).toBeNull();
    expect(cacheSplit({ cacheReadTokens: 58100, cacheWriteTokens: 4300, inputTokens: 1600 }))
      .toEqual({ read: 58100, write: 4300, input: 1600, hitPercent: 91 });
  });
});

describe("composer context entry", () => {
  it("opens the quick popover, refreshes and links to the drawer", () => {
    const api = apiFor(viewWith(27700));
    const onOpenPanel = vi.fn();
    const { container } = render(withConfig(<ContextEntry api={api} usage={{ costUsd: 0.4132, turns: 12, durationMs: 84200 }} onOpenPanel={onOpenPanel} />));
    const button = container.querySelector("[data-context-entry]")!;
    expect(button.getAttribute("data-slot")).toBe("context-display-trigger");
    expect(button.textContent).toBe("31%");
    expect(button.getAttribute("data-status")).toBe("normal");
    fireEvent.click(button);
    expect(api.refresh).toHaveBeenCalled();
    const panel = container.querySelector("[data-slot=aui_context_panel]")!;
    expect(panel.querySelector("[data-slot=aui_popover_header]")!.textContent).toContain("Normal");
    expect(panel.textContent).toContain("62.4k / 200k tokens · 31%");
    expect(panel.textContent).toContain("92.6k to go");
    expect(panel.querySelectorAll(".aui-ctx-toprow").length).toBe(3);
    expect(panel.textContent).toContain("$0.4132");
    expect(panel.querySelector("[data-slot=aui_context_compact]")).toBeNull();
    fireEvent.click(panel.querySelector("[data-slot=aui_context_open_panel]")!);
    expect(onOpenPanel).toHaveBeenCalled();
    expect(container.querySelector("[data-slot=aui_context_panel]")).toBeNull();
  });

  it("shows tokens left with an icon and a Compact button in Warning / Critical", () => {
    const onInvokeAction = vi.fn();
    for (const [messages, status, label] of [[93300, "warning", "27k left"], [114800, "critical", "5.5k left"]] as const) {
      const { container, unmount } = render(withConfig(<ContextEntry api={apiFor(viewWith(messages))} />, { onInvokeAction }));
      const button = container.querySelector("[data-context-entry]")!;
      expect(button.getAttribute("data-status")).toBe(status);
      expect(button.textContent).toBe(label);
      expect(button.querySelector(".aui-ctx-st svg")).not.toBeNull();
      expect(button.getAttribute("aria-label")).toContain("before auto-compact");
      fireEvent.click(button);
      fireEvent.click(container.querySelector("[data-slot=aui_context_compact]")!);
      unmount();
    }
    expect(onInvokeAction).toHaveBeenCalledTimes(2);
    expect(onInvokeAction.mock.calls[0]![0].id).toBe("compact");
  });

  it("is grey and reads Context before any reading", () => {
    const { container } = render(withConfig(<ContextEntry api={apiFor(null)} />));
    const button = container.querySelector("[data-context-entry]")!;
    expect(button.textContent).toBe("Context");
    expect(button.querySelector("[data-empty=true]")).not.toBeNull();
    fireEvent.click(button);
    expect(container.querySelector("[data-slot=aui_context_empty]")).not.toBeNull();
  });
});

describe("drawer Context tab", () => {
  it("renders the window bar, category table, lists, cost, cache and history", () => {
    const history: UsagePoint[] = [{ t: 1, tokens: 1000, contextTokens: 40000 }, { t: 2, tokens: 3000, contextTokens: 62400 }];
    const { container } = render(withConfig(<ContextTabBody api={apiFor(viewWith(27700))} history={history}
      usage={{ costUsd: 0.4132, turns: 12, durationMs: 84200, tokens: 64012, cacheReadTokens: 58100, cacheWriteTokens: 4300, inputTokens: 1600 }}
      compact={{ item: { id: "compact" }, run: vi.fn(), busy: false }} />));
    expect(container.querySelector("[data-slot=aui_context_threshold]")).not.toBeNull();
    expect(container.querySelector("[data-slot=aui_context_bar] [data-name='Autocompact buffer']")).not.toBeNull();
    const rows = [...container.querySelectorAll("[data-slot=aui_context_category]")].map((r) => r.getAttribute("data-name"));
    expect(rows).toEqual(["System prompt", "System tools", "MCP tools", "Custom agents", "Memory files", "Messages", "Free space", "Autocompact buffer"]);
    expect(container.querySelector("[data-total=true]")!.textContent).toContain("62.4k");
    expect(container.querySelector("[data-slot=aui_context_mcp]")!.hasAttribute("open")).toBe(false);
    expect(container.querySelector("[data-slot=aui_context_mcp] summary")!.textContent).toContain("14 tools · 2.9k");
    expect(container.querySelectorAll("[data-slot=aui_context_mcp_row]").length).toBe(1);
    expect(container.querySelector("[data-slot=aui_context_cache_hit]")!.textContent).toBe("Hit 91%");
    expect(container.querySelector("[data-slot=aui_context_cost]")!.textContent).toContain("64,012");
    expect(container.querySelector("[data-slot=aui_context_history]")!.getAttribute("data-points")).toBe("2");
    expect(container.querySelector("[data-slot=aui_context_tab_compact]")).not.toBeNull();
    expect(container.querySelector("[data-slot=aui_context_tab_state]")!.textContent).toBe("Normal");
  });
});
