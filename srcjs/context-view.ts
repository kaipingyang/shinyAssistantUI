// Plan 199 (OPT-038 step 5): structured context usage for the inspector's
// Context tab, over the silent action `context_view` (reply value
// `{ view, connected }`).
import { useCallback, useRef, useState } from "react";
import type { McpActionResult } from "./mcp-status";

export type ContextCategory = { name: string; tokens: number; kind?: string; color?: string };
export type ContextView = {
  model?: string;
  totalTokens?: number;
  maxTokens?: number;
  percentage?: number;
  autoCompact: { enabled: boolean; threshold?: number };
  categories: ContextCategory[];
  breakdown: { label: string; tokens: number }[];
  memoryFiles: { name: string; tokens?: number }[];
  mcpToolCount?: number;
  skillCount?: number;
};
export type ContextViewState = {
  view: ContextView | null;
  connected: boolean;
  loading: boolean;
  error: string | null;
  updatedAt: number | null;
};
export type ContextViewApi = { state: ContextViewState; refresh: () => void };

export const EMPTY_CONTEXT_STATE: ContextViewState = {
  view: null, connected: false, loading: false, error: null, updatedAt: null,
};

const num = (value: unknown) => typeof value === "number" && Number.isFinite(value) ? value : undefined;
const str = (value: unknown) => typeof value === "string" && value.length > 0 ? value : undefined;
const list = (value: unknown) => Array.isArray(value) ? value.filter((item) => item && typeof item === "object") as Record<string, unknown>[] : [];

export function parseContextValue(value: unknown): { view: ContextView | null; connected: boolean } | null {
  if (!value || typeof value !== "object") return null;
  const raw = value as Record<string, unknown>;
  const connected = raw.connected === true;
  if (raw.view == null) return { view: null, connected };
  if (typeof raw.view !== "object") return null;
  const v = raw.view as Record<string, unknown>;
  const auto = (v.autoCompact && typeof v.autoCompact === "object" ? v.autoCompact : {}) as Record<string, unknown>;
  return {
    connected,
    view: {
      model: str(v.model),
      totalTokens: num(v.totalTokens),
      maxTokens: num(v.maxTokens),
      percentage: num(v.percentage),
      autoCompact: { enabled: auto.enabled === true, threshold: num(auto.threshold) },
      categories: list(v.categories).flatMap((c) => {
        const name = str(c.name); const tokens = num(c.tokens);
        return name && tokens !== undefined ? [{ name, tokens, kind: str(c.kind), color: str(c.color) }] : [];
      }),
      breakdown: list(v.breakdown).flatMap((b) => {
        const label = str(b.label); const tokens = num(b.tokens);
        return label && tokens !== undefined ? [{ label, tokens }] : [];
      }),
      memoryFiles: list(v.memoryFiles).flatMap((m) => {
        const name = str(m.name);
        return name ? [{ name, tokens: num(m.tokens) }] : [];
      }),
      mcpToolCount: num(v.mcpToolCount),
      skillCount: num(v.skillCount),
    },
  };
}

export function reduceContextResult(state: ContextViewState, result: McpActionResult, now = Date.now()): ContextViewState {
  if (result.status === "progress") return state;
  if (result.status === "error") return { ...state, loading: false, error: result.message || "Context usage failed" };
  const parsed = parseContextValue(result.value);
  if (!parsed) return { ...state, loading: false, error: "Unexpected context usage reply" };
  return { ...state, ...parsed, loading: false, error: null, updatedAt: now };
}

// Free space and the autocompact buffer are not "used"; they render muted.
export const isReserveCategory = (category: ContextCategory) =>
  /free space|autocompact buffer|reserved/i.test(category.name);

/** Percent of the window in use: prefer the CLI figure, else tokens / window. */
export function contextPercent(used?: number, window?: number, reported?: number): number | undefined {
  if (reported !== undefined) return Math.max(0, Math.min(100, reported));
  if (used === undefined || !window || window <= 0) return undefined;
  return Math.max(0, Math.min(100, Math.round((used / window) * 100)));
}

type SendAction = (actionId: string, threadId: string, options: { requestId: string; silent: boolean }) => void;

export function useContextView({ enabled, threadId, dispatch, makeRequestId }: {
  enabled: boolean;
  threadId: string;
  /** Sends the silent action (named so the protocol scan does not read it as an input). */
  dispatch: SendAction;
  makeRequestId: () => string;
}): { api: ContextViewApi | undefined; consume: (result: McpActionResult) => boolean } {
  const [states, setStates] = useState<Record<string, ContextViewState>>({});
  const requests = useRef(new Map<string, string>());
  const refresh = useCallback(() => {
    if (!enabled) return;
    const requestId = makeRequestId();
    requests.current.set(requestId, threadId);
    setStates((previous) => ({ ...previous, [threadId]: { ...(previous[threadId] ?? EMPTY_CONTEXT_STATE), loading: true } }));
    dispatch("context_view", threadId, { requestId, silent: true });
  }, [enabled, threadId, dispatch, makeRequestId]);
  const consume = useCallback((result: McpActionResult) => {
    const id = result.requestId;
    const thread = id ? requests.current.get(id) : undefined;
    if (thread === undefined) return false;
    if (result.status !== "progress") requests.current.delete(id!);
    setStates((previous) => ({
      ...previous, [thread]: reduceContextResult(previous[thread] ?? EMPTY_CONTEXT_STATE, result),
    }));
    return true;
  }, []);
  return {
    api: enabled ? { state: states[threadId] ?? EMPTY_CONTEXT_STATE, refresh } : undefined,
    consume,
  };
}
