// Plan 197 (OPT-038 step 3): MCP server status for the inspector's MCP tab.
// Status travels over the existing silent action channel: `mcp_status`,
// `mcp_reconnect:<name>`, `mcp_toggle:<on|off>:<name>`; replies are
// `:action-result` frames whose `value` is `{ servers, connected }`.
import { useCallback, useEffect, useRef, useState } from "react";

export type McpServerStatus = "connected" | "failed" | "needs-auth" | "pending" | "disabled" | "unknown";
export type McpServerView = {
  name: string;
  status: McpServerStatus;
  error?: string;
  toolCount?: number;
  scope?: string;
  version?: string;
};
export type McpThreadState = {
  servers: McpServerView[] | null;
  connected: boolean;
  loading: boolean;
  /** server name -> progress text while a reconnect / toggle settles */
  busy: Record<string, string>;
  error: string | null;
  updatedAt: number | null;
};
export type McpSummary = {
  total: number;
  connected: number;
  failed: number;
  severity: "ok" | "warn" | "idle";
  label: string;
};
export type McpApi = {
  state: McpThreadState;
  summary: McpSummary;
  refresh: () => void;
  reconnect: (name: string) => void;
  setEnabled: (name: string, enabled: boolean) => void;
  /** False for backends without enable/disable (Kiro, Plan 201). */
  canToggle: boolean;
};

const STATUSES: McpServerStatus[] = ["connected", "failed", "needs-auth", "pending", "disabled"];
export const EMPTY_MCP_STATE: McpThreadState = {
  servers: null, connected: false, loading: false, busy: {}, error: null, updatedAt: null,
};

const str = (value: unknown) => typeof value === "string" && value.length > 0 ? value : undefined;

export function parseMcpValue(value: unknown): { servers: McpServerView[] | null; connected: boolean } | null {
  if (!value || typeof value !== "object") return null;
  const raw = value as Record<string, unknown>;
  const connected = raw.connected === true;
  if (raw.servers == null) return { servers: connected ? [] : null, connected };
  if (!Array.isArray(raw.servers)) return null;
  const servers = raw.servers.flatMap((entry): McpServerView[] => {
    if (!entry || typeof entry !== "object") return [];
    const server = entry as Record<string, unknown>;
    const name = str(server.name);
    if (!name) return [];
    const status = STATUSES.includes(server.status as McpServerStatus)
      ? server.status as McpServerStatus : "unknown";
    const toolCount = typeof server.toolCount === "number" && Number.isFinite(server.toolCount)
      ? server.toolCount : undefined;
    return [{
      name, status,
      ...(str(server.error) ? { error: str(server.error) } : {}),
      ...(toolCount !== undefined ? { toolCount } : {}),
      ...(str(server.scope) ? { scope: str(server.scope) } : {}),
      ...(str(server.version) ? { version: str(server.version) } : {}),
    }];
  });
  return { servers, connected };
}

export function summarizeMcp(state: McpThreadState): McpSummary {
  const servers = state.servers ?? [];
  const enabled = servers.filter((server) => server.status !== "disabled");
  const connected = enabled.filter((server) => server.status === "connected").length;
  const failed = enabled.filter((server) => server.status === "failed" || server.status === "needs-auth").length;
  if (!state.servers || servers.length === 0) {
    return { total: servers.length, connected, failed, severity: "idle", label: "MCP" };
  }
  return {
    total: enabled.length, connected, failed,
    severity: failed > 0 ? "warn" : "ok",
    label: `MCP ${connected}/${enabled.length}`,
  };
}

type McpRequest = { threadId: string; kind: "status" | "reconnect" | "toggle"; server?: string };
export type McpActionResult = { requestId?: string; status?: string; message?: string; value?: unknown };

/** Pure reducer for one action-result belonging to an MCP request. */
export function reduceMcpResult(state: McpThreadState, request: McpRequest, result: McpActionResult,
  now = Date.now()): McpThreadState {
  if (result.status === "progress") {
    if (!request.server) return state;
    return { ...state, busy: { ...state.busy, [request.server]: result.message || "Working…" } };
  }
  const busy = { ...state.busy };
  if (request.server) delete busy[request.server];
  if (result.status === "error") {
    return { ...state, loading: false, busy, error: result.message || "MCP request failed" };
  }
  const parsed = parseMcpValue(result.value);
  if (!parsed) return { ...state, loading: false, busy, error: "Unexpected MCP status reply" };
  return { ...state, ...parsed, loading: false, busy, error: null, updatedAt: now };
}

type SendAction = (actionId: string, threadId: string, options: { requestId: string; silent: boolean }) => void;

/**
 * Per-thread MCP state plus the actions. `consume` must be offered every
 * `:action-result`; it returns true when the result belonged to MCP.
 */
export function useMcpStatus({ enabled, canToggle = true, threadId, isRunning, turnKey, send, makeRequestId }: {
  enabled: boolean;
  canToggle?: boolean;
  threadId: string;
  isRunning: boolean;
  /** Changes when the thread's messages change (e.g. its message count). */
  turnKey: number;
  send: SendAction;
  makeRequestId: () => string;
}): { api: McpApi | undefined; consume: (result: McpActionResult) => boolean } {
  const [states, setStates] = useState<Record<string, McpThreadState>>({});
  const requests = useRef(new Map<string, McpRequest>());
  const request = useCallback((kind: McpRequest["kind"], actionId: string, server?: string) => {
    if (!enabled) return;
    const requestId = makeRequestId();
    requests.current.set(requestId, { threadId, kind, server });
    setStates((previous) => {
      const current = previous[threadId] ?? EMPTY_MCP_STATE;
      const next = kind === "status"
        ? { ...current, loading: true }
        : { ...current, busy: { ...current.busy, [server!]: "Working…" } };
      return { ...previous, [threadId]: next };
    });
    send(actionId, threadId, { requestId, silent: true });
  }, [enabled, threadId, send, makeRequestId]);

  const consume = useCallback((result: McpActionResult) => {
    const id = result.requestId;
    const pending = id ? requests.current.get(id) : undefined;
    if (!pending) return false;
    if (result.status !== "progress") requests.current.delete(id!);
    setStates((previous) => ({
      ...previous,
      [pending.threadId]: reduceMcpResult(previous[pending.threadId] ?? EMPTY_MCP_STATE, pending, result),
    }));
    return true;
  }, []);

  // Refresh once after the thread's messages change and nothing is running
  // (servers connect while a turn runs). A fast turn can start and finish in
  // one render, so the message count is the signal, not the running flag.
  const lastKey = useRef(`${threadId}:${turnKey}`);
  useEffect(() => {
    const key = `${threadId}:${turnKey}`;
    if (isRunning || key === lastKey.current) return;
    lastKey.current = key;
    if (turnKey > 0) request("status", "mcp_status");
  }, [isRunning, threadId, turnKey, request]);

  const state = states[threadId] ?? EMPTY_MCP_STATE;
  const api: McpApi | undefined = enabled ? {
    state,
    summary: summarizeMcp(state),
    refresh: () => request("status", "mcp_status"),
    reconnect: (name) => request("reconnect", `mcp_reconnect:${name}`, name),
    setEnabled: (name, on) => request("toggle", `mcp_toggle:${on ? "on" : "off"}:${name}`, name),
    canToggle,
  } : undefined;
  return { api, consume };
}
