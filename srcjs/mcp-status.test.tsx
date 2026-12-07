// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";
import { act, fireEvent, render, renderHook, screen } from "@testing-library/react";
import {
  EMPTY_MCP_STATE, parseMcpValue, reduceMcpResult, summarizeMcp, useMcpStatus, type McpApi,
} from "./mcp-status";
import { McpServerList, McpStatusChip } from "./components/assistant-ui/mcp-status";

const servers = [
  { name: "r_session", status: "connected", toolCount: 3, version: "1.0" },
  { name: "github", status: "failed", error: "spawn ENOENT" },
  { name: "old", status: "disabled" },
  { name: "x", status: "strange" },
  { status: "connected" },
];

describe("MCP status state", () => {
  it("parses replies and drops malformed entries", () => {
    const parsed = parseMcpValue({ servers, connected: true })!;
    expect(parsed.connected).toBe(true);
    expect(parsed.servers!.map((s) => s.name)).toEqual(["r_session", "github", "old", "x"]);
    expect(parsed.servers![3].status).toBe("unknown");
    expect(parsed.servers![0]).toEqual({ name: "r_session", status: "connected", toolCount: 3, version: "1.0" });
    expect(parseMcpValue({ servers: null, connected: false })).toEqual({ servers: null, connected: false });
    expect(parseMcpValue({ servers: "no" })).toBeNull();
    expect(parseMcpValue(undefined)).toBeNull();
  });

  it("summarises enabled servers and flags failures", () => {
    const state = { ...EMPTY_MCP_STATE, ...parseMcpValue({ servers, connected: true })! };
    expect(summarizeMcp(state)).toMatchObject({ label: "MCP 1/3", failed: 1, severity: "warn" });
    expect(summarizeMcp(EMPTY_MCP_STATE)).toMatchObject({ label: "MCP", severity: "idle" });
    const ok = { ...EMPTY_MCP_STATE, servers: [{ name: "a", status: "connected" as const }] };
    expect(summarizeMcp(ok)).toMatchObject({ label: "MCP 1/1", severity: "ok" });
  });

  it("tracks progress, errors and the settled status per server", () => {
    const request = { threadId: "t", kind: "reconnect" as const, server: "github" };
    let state = reduceMcpResult(EMPTY_MCP_STATE, request, { status: "progress", message: "Reconnecting github…" });
    expect(state.busy).toEqual({ github: "Reconnecting github…" });
    state = reduceMcpResult(state, request, { status: "ok", value: { servers, connected: true } }, 42);
    expect(state.busy).toEqual({});
    expect(state.updatedAt).toBe(42);
    state = reduceMcpResult(state, { threadId: "t", kind: "status" }, { status: "error", message: "timeout" });
    expect(state.error).toBe("timeout");
    expect(state.servers).not.toBeNull();
  });
});

describe("useMcpStatus", () => {
  const setup = (enabled = true, isRunning = false) => {
    const send = vi.fn();
    let seq = 0;
    const hook = renderHook((props: { threadId: string; isRunning: boolean; turnKey?: number }) => useMcpStatus({
      enabled, threadId: props.threadId, isRunning: props.isRunning, turnKey: props.turnKey ?? 0,
      send, makeRequestId: () => `r${++seq}`,
    }), { initialProps: { threadId: "t1", isRunning, turnKey: 0 } as { threadId: string; isRunning: boolean; turnKey?: number } });
    return { send, hook };
  };

  it("is absent without the capability", () => {
    const { hook } = setup(false);
    expect(hook.result.current.api).toBeUndefined();
  });

  it("reports whether the backend can toggle servers", () => {
    const { hook } = setup();
    expect(hook.result.current.api!.canToggle).toBe(true);
    const kiro = renderHook(() => useMcpStatus({
      enabled: true, canToggle: false, threadId: "t1", isRunning: false, turnKey: 0,
      send: vi.fn(), makeRequestId: () => "r",
    }));
    expect(kiro.result.current.api!.canToggle).toBe(false);
  });

  it("sends silent actions and consumes only its own results", () => {
    const { send, hook } = setup();
    act(() => hook.result.current.api!.refresh());
    expect(send).toHaveBeenCalledWith("mcp_status", "t1", { requestId: "r1", silent: true });
    expect(hook.result.current.api!.state.loading).toBe(true);
    expect(hook.result.current.consume({ requestId: "other", status: "ok" })).toBe(false);
    act(() => { hook.result.current.consume({ requestId: "r1", status: "ok", value: { servers, connected: true } }); });
    expect(hook.result.current.api!.summary.label).toBe("MCP 1/3");
    act(() => hook.result.current.api!.reconnect("github"));
    expect(send).toHaveBeenLastCalledWith("mcp_reconnect:github", "t1", { requestId: "r2", silent: true });
    act(() => hook.result.current.api!.setEnabled("old", true));
    expect(send).toHaveBeenLastCalledWith("mcp_toggle:on:old", "t1", { requestId: "r3", silent: true });
    expect(hook.result.current.api!.state.busy).toEqual({ github: "Working…", old: "Working…" });
  });

  it("refreshes once after a turn's messages arrive, not while running", () => {
    const { send, hook } = setup(true, false);
    expect(send).not.toHaveBeenCalled();
    hook.rerender({ threadId: "t1", isRunning: true, turnKey: 1 });
    expect(send).not.toHaveBeenCalled();
    hook.rerender({ threadId: "t1", isRunning: false, turnKey: 2 });
    expect(send).toHaveBeenCalledTimes(1);
    hook.rerender({ threadId: "t1", isRunning: false, turnKey: 2 });
    expect(send).toHaveBeenCalledTimes(1);
    // A fast turn that never rendered as running still refreshes.
    hook.rerender({ threadId: "t1", isRunning: false, turnKey: 4 });
    expect(send).toHaveBeenCalledTimes(2);
  });

  it("keeps threads apart", () => {
    const { hook } = setup(true, false);
    hook.rerender({ threadId: "t1", isRunning: false, turnKey: 2 });
    act(() => { hook.result.current.consume({ requestId: "r1", status: "ok", value: { servers, connected: true } }); });
    hook.rerender({ threadId: "t2", isRunning: false, turnKey: 0 });
    expect(hook.result.current.api!.state.servers).toBeNull();
    hook.rerender({ threadId: "t1", isRunning: false, turnKey: 2 });
    expect(hook.result.current.api!.state.servers).toHaveLength(4);
  });
});

const api = (overrides: Partial<McpApi> = {}): McpApi => {
  const state = { ...EMPTY_MCP_STATE, ...parseMcpValue({ servers, connected: true })! };
  return {
    state, summary: summarizeMcp(state),
    refresh: vi.fn(), reconnect: vi.fn(), setEnabled: vi.fn(), canToggle: true, ...overrides,
  };
};

describe("MCP components", () => {
  it("lists servers with actions only in the panel", () => {
    const value = api();
    const { container, rerender } = render(<McpServerList api={value} />);
    expect(container.querySelectorAll("[data-slot=aui_mcp_server]")).toHaveLength(4);
    expect(container.querySelector("[data-slot=aui_mcp_reconnect]")).toBeNull();
    expect(container.querySelector("[data-slot=aui_mcp_error]")?.textContent).toBe("spawn ENOENT");
    rerender(<McpServerList api={value} actions />);
    const github = container.querySelector("[data-server=github]")!;
    fireEvent.click(github.querySelector("[data-slot=aui_mcp_reconnect]")!);
    expect(value.reconnect).toHaveBeenCalledWith("github");
    const old = container.querySelector("[data-server=old]")!;
    expect(old.querySelector("[data-slot=aui_mcp_reconnect]")).toBeNull();
    fireEvent.click(old.querySelector("[data-slot=aui_mcp_toggle]")!);
    expect(value.setEnabled).toHaveBeenCalledWith("old", true);
    fireEvent.click(github.querySelector("[data-slot=aui_mcp_toggle]")!);
    expect(value.setEnabled).toHaveBeenCalledWith("github", false);
  });

  it("hides Enable/Disable when the backend cannot toggle (Kiro, Plan 201)", () => {
    const value = api({ canToggle: false });
    const { container } = render(<McpServerList api={value} actions />);
    expect(container.querySelector("[data-slot=aui_mcp_toggle]")).toBeNull();
    const github = container.querySelector("[data-server=github]")!;
    fireEvent.click(github.querySelector("[data-slot=aui_mcp_reconnect]")!);
    expect(value.reconnect).toHaveBeenCalledWith("github");
  });

  it("explains the empty states", () => {
    render(<McpServerList api={api({ state: EMPTY_MCP_STATE })} />);
    expect(screen.getByText("MCP status appears after the first reply.")).toBeTruthy();
  });

  it("the chip refreshes on open and opens the panel", () => {
    const value = api();
    const onOpenPanel = vi.fn();
    const { container } = render(<McpStatusChip api={value} onOpenPanel={onOpenPanel} />);
    const chip = container.querySelector("[data-slot=aui_mcp_status]")!;
    expect(chip.textContent).toContain("MCP 1/3");
    expect(chip.getAttribute("data-severity")).toBe("warn");
    fireEvent.click(chip);
    expect(value.refresh).toHaveBeenCalledTimes(1);
    expect(container.querySelector("[data-slot=aui_mcp_panel]")).not.toBeNull();
    fireEvent.click(container.querySelector("[data-slot=aui_mcp_open_panel]")!);
    expect(onOpenPanel).toHaveBeenCalled();
    expect(container.querySelector("[data-slot=aui_mcp_panel]")).toBeNull();
  });
});
