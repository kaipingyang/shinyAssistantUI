// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";
import { act, fireEvent, render, renderHook } from "@testing-library/react";
import {
  EMPTY_CONTEXT_STATE, contextPercent, isReserveCategory, parseContextValue, reduceContextResult, useContextView,
  type ContextViewApi,
} from "./context-view";
import { ContextStatusEntry, formatTokens } from "./components/assistant-ui/context-view";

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
    mcpToolCount: 2, skillCount: 12,
  },
};

describe("context view state", () => {
  it("parses the structured reply", () => {
    const parsed = parseContextValue(reply)!;
    expect(parsed.connected).toBe(true);
    expect(parsed.view!.categories.map((c) => c.name)).toEqual(["System tools", "Messages", "Free space"]);
    expect(parsed.view!.memoryFiles).toEqual([{ name: "CLAUDE.md", tokens: 120 }]);
    expect(parsed.view!.autoCompact).toEqual({ enabled: true, threshold: 967000 });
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

describe("context status entry", () => {
  it("shows the usage percent, refreshes on open and opens the panel", () => {
    const api: ContextViewApi = { state: EMPTY_CONTEXT_STATE, refresh: vi.fn() };
    const onOpenPanel = vi.fn();
    const { container, rerender } = render(<ContextStatusEntry api={api} percent={42} onOpenPanel={onOpenPanel} />);
    const button = container.querySelector("[data-slot=aui_context_status]")!;
    expect(button.textContent).toContain("42%");
    fireEvent.click(button);
    expect(api.refresh).toHaveBeenCalled();
    expect(container.querySelector("[data-slot=aui_context_empty]")).not.toBeNull();
    const loaded: ContextViewApi = { state: reduceContextResult(EMPTY_CONTEXT_STATE, { status: "ok", value: reply }), refresh: vi.fn() };
    rerender(<ContextStatusEntry api={loaded} percent={42} onOpenPanel={onOpenPanel} />);
    expect(container.querySelector("[data-slot=aui_context_status]")!.textContent).toContain("2%");
    expect(container.querySelector("[data-slot=aui_context_summary]")?.textContent).toContain("15.9k / 1M tokens");
    fireEvent.click(container.querySelector("[data-slot=aui_context_open_panel]")!);
    expect(onOpenPanel).toHaveBeenCalled();
  });
});
