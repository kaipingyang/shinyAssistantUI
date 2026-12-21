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
  /** 0.5.8.9021: per-tool rows, largest first (R keeps at most 200). */
  mcpTools: { name: string; server?: string; tokens?: number }[];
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

const MCP_ROWS_MAX = 200;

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
      mcpTools: list(v.mcpTools).slice(0, MCP_ROWS_MAX).flatMap((m) => {
        const name = str(m.name);
        return name ? [{ name, server: str(m.server), tokens: num(m.tokens) }] : [];
      }),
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

// ---------------------------------------------------------------------------
// 0.5.8.9021: one context status for the composer entry, popover and drawer.
// Basis = used ÷ auto-compact threshold (the window when auto-compact is off or
// unknown): Normal < 80 %, Warning 80–95 %, Critical ≥ 95 %.
// ---------------------------------------------------------------------------
export type ContextStatus = "normal" | "warning" | "critical" | "unknown";
export const CONTEXT_WARNING_AT = 0.8;
export const CONTEXT_CRITICAL_AT = 0.95;

export function contextStatusFor(used?: number, limit?: number): ContextStatus {
  if (used === undefined || !limit || limit <= 0) return "unknown";
  const basis = used / limit;
  if (basis >= CONTEXT_CRITICAL_AT) return "critical";
  if (basis >= CONTEXT_WARNING_AT) return "warning";
  return "normal";
}

export type ContextUsageLike = {
  contextTokens?: number; contextWindow?: number; receivedAt?: number;
};
export type ContextLevel = {
  status: ContextStatus;
  used?: number;
  window?: number;
  /** Auto-compact threshold when auto-compact is on and known. */
  threshold?: number;
  /** threshold ?? window: the denominator of the status. */
  limit?: number;
  /** Tokens before the limit (never negative). */
  left?: number;
  /** Percent of the window in use. */
  percent?: number;
  source: "view" | "usage" | "none";
};

/** Combine the latest context_view reply and usage event; the newer reading wins. */
export function contextLevel(
  view: ContextView | null | undefined, updatedAt: number | null | undefined, usage?: ContextUsageLike,
): ContextLevel {
  const usageUsed = usage?.contextTokens;
  const usageNewer = usageUsed !== undefined &&
    (!view || view.totalTokens === undefined || (usage?.receivedAt ?? 0) > (updatedAt ?? 0));
  const source: ContextLevel["source"] = usageNewer ? "usage" : view?.totalTokens !== undefined ? "view" : "none";
  const used = source === "usage" ? usageUsed : source === "view" ? view!.totalTokens : undefined;
  const window = (source === "usage" ? usage?.contextWindow ?? view?.maxTokens : view?.maxTokens ?? usage?.contextWindow) || undefined;
  const threshold = view?.autoCompact.enabled && view.autoCompact.threshold ? view.autoCompact.threshold : undefined;
  const limit = threshold ?? window;
  const percent = source === "view"
    ? contextPercent(used, window, view?.percentage)
    : contextPercent(used, window);
  return {
    status: contextStatusFor(used, limit), used, window, threshold, limit,
    left: used !== undefined && limit ? Math.max(0, limit - used) : undefined,
    percent, source,
  };
}

/** Token counts: 15899 → "15.9k", 200000 → "200k", 1e6 → "1M". */
export function formatTokens(value?: number): string {
  if (value === undefined || !Number.isFinite(value)) return "—";
  const trim = (text: string) => text.replace(/\.0$/, "");
  if (Math.abs(value) >= 1_000_000) return `${trim((value / 1_000_000).toFixed(1))}M`;
  if (Math.abs(value) >= 1000) return `${trim((value / 1000).toFixed(1))}k`;
  return String(Math.round(value));
}

/** Composer entry label: percent while Normal, tokens left in Warning / Critical. */
export function contextEntryLabel(level: ContextLevel): string {
  if (level.status === "warning" || level.status === "critical") return `${formatTokens(level.left)} left`;
  return level.percent !== undefined ? `${level.percent}%` : "Context";
}

// Category colours follow the prototype's validated series order.
export type ContextCategoryTone = "sys" | "tools" | "mcp" | "mem" | "msg" | "other" | "free" | "buffer";
export function categoryTone(name: string): ContextCategoryTone {
  if (/autocompact buffer|reserved/i.test(name)) return "buffer";
  if (/free space/i.test(name)) return "free";
  if (/^system prompt/i.test(name)) return "sys";
  if (/^system tools/i.test(name)) return "tools";
  if (/^mcp/i.test(name)) return "mcp";
  if (/memory/i.test(name)) return "mem";
  if (/^messages/i.test(name)) return "msg";
  return "other";
}

export type WindowSegment = { name: string; tokens: number; tone: ContextCategoryTone; reserve: boolean };
/** Window segments: used categories, then free space and the auto-compact buffer
 *  (taken from the CLI when it sends them, else derived from window and threshold). */
export function windowSegments(view: ContextView, level: ContextLevel): {
  segments: WindowSegment[]; used: number; free?: number; buffer?: number; derivedReserve: boolean;
} {
  const usedCats = view.categories.filter((c) => !isReserveCategory(c) && c.tokens > 0);
  const used = level.source === "view" && view.totalTokens !== undefined
    ? view.totalTokens : usedCats.reduce((sum, c) => sum + c.tokens, 0);
  const segments: WindowSegment[] = usedCats.map((c) => ({ name: c.name, tokens: c.tokens, tone: categoryTone(c.name), reserve: false }));
  const freeCat = view.categories.find((c) => /free space/i.test(c.name));
  const bufferCat = view.categories.find((c) => /autocompact buffer/i.test(c.name));
  let free = freeCat?.tokens;
  let buffer = bufferCat?.tokens;
  let derivedReserve = false;
  const window = view.maxTokens;
  if (window && (free === undefined || buffer === undefined)) {
    const autoBuffer = level.threshold !== undefined ? Math.max(0, window - level.threshold) : 0;
    if (buffer === undefined && level.threshold !== undefined) { buffer = autoBuffer; derivedReserve = true; }
    if (free === undefined) { free = Math.max(0, window - used - (buffer ?? 0)); derivedReserve = true; }
  }
  if (free !== undefined && free > 0) segments.push({ name: "Free space", tokens: free, tone: "free", reserve: true });
  if (buffer !== undefined && buffer > 0) segments.push({ name: "Autocompact buffer", tokens: buffer, tone: "buffer", reserve: true });
  return { segments, used, free, buffer, derivedReserve };
}

// ---------------------------------------------------------------------------
// 0.5.8.9021: per-turn usage history kept on the page (newest last, ≤ 60).
// The backend can publish a turn twice (before and after the context probe);
// a repeat of the same result merges into the last point.
// ---------------------------------------------------------------------------
export const USAGE_HISTORY_MAX = 60;
export type UsagePoint = {
  t: number;
  costUsd?: number; tokens?: number; turns?: number; durationMs?: number;
  contextTokens?: number; contextWindow?: number;
  inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number;
};
const sameResult = (a: UsagePoint, b: UsagePoint) =>
  a.costUsd === b.costUsd && a.tokens === b.tokens && a.turns === b.turns && a.durationMs === b.durationMs;

export function appendUsagePoint(
  history: readonly UsagePoint[] | undefined, point: UsagePoint, max = USAGE_HISTORY_MAX,
): UsagePoint[] {
  const previous = history ?? [];
  const last = previous[previous.length - 1];
  if (last && sameResult(last, point)) {
    const merged: UsagePoint = { ...last };
    for (const [key, value] of Object.entries(point) as [keyof UsagePoint, number | undefined][]) {
      if (key !== "t" && value !== undefined) (merged as Record<string, number | undefined>)[key] = value;
    }
    return [...previous.slice(0, -1), merged];
  }
  const next = [...previous, point];
  return next.length > max ? next.slice(next.length - max) : next;
}

/** Cache figures of one usage event; hit = cache read ÷ all input (derived). */
export function cacheSplit(usage?: { inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number }) {
  const read = usage?.cacheReadTokens; const write = usage?.cacheWriteTokens; const input = usage?.inputTokens;
  if (read === undefined && write === undefined && input === undefined) return null;
  const total = (read ?? 0) + (write ?? 0) + (input ?? 0);
  return { read, write, input, hitPercent: total > 0 && read !== undefined ? Math.round((read / total) * 100) : undefined };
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
