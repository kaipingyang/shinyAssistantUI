// Constants, small types and pure helpers of useShinyRuntime (runtime.ts).
// Moved out of runtime.ts unchanged (0.5.9.9017).
import type { ApprovalQueueEntry } from "./approval-dock";

export const EMPTY_APPROVAL_QUEUE: ApprovalQueueEntry[] = [];

// 0.5.9.9001: marks a messages-map update that moves the history window itself
// (older/newer page, history replace, jump to latest). Other updates that add
// messages to a detached thread first restore its newest messages.
export const WINDOW_OP = Symbol("aui-window-op");
export type MessagesMapAction<T> = T | ((previous: T) => T);
export function windowOp<T>(action: (previous: T) => T): MessagesMapAction<T> {
  (action as unknown as Record<symbol, boolean>)[WINDOW_OP] = true;
  return action;
}

export const RUN_SCOPED_TRANSIENT_STATUSES = new Set([
  "thinking_tokens",
  "requesting",
  // Every CLI turn starts with a system init, also background wake-ups after
  // the reply finished; it must not stay as "Initializing…" (Plan 192 polish).
  "init",
]);

export const BROWSER_INACTIVE_THREAD_WINDOWS = 8;

export type CommandDef = { name: string; description: string; prompt: string; category?: string };
export type ActionItemDef = { id: string; command?: string; label?: string; section?: string; description?: string };
export type CompactPhase = "starting" | "compacting" | "complete" | "error";
export type BlockingAction = {
  kind: "compact";
  phase: "starting" | "compacting";
  startedAt: number;
  message?: string;
};
export type CompactActionProgress = {
  kind: "compact";
  phase: CompactPhase;
  startedAt: number;
  message?: string;
};

export const COMPACT_CLIENT_TIMEOUT_MS = 185_000;
export const TASK_STOP_CONFIRM_TIMEOUT_MS = 15_000;
// After the backend reports a run terminal (run-state), its :done/:error follows
// in the same flush. Settle locally only if it is missing after this grace; a
// cancelled run gets longer because the backend drains up to 10 s after Stop.
export const RUN_SETTLE_GRACE_MS = 3_000;
// 0.5.9.9009: R marks the last message of a snapshot taken while a turn still
// runs (`custom.stillRunning`).
export const lastMessageStillRunning = (messages: readonly unknown[]): boolean => {
  const last = messages[messages.length - 1] as
    { metadata?: { custom?: { stillRunning?: unknown } } } | undefined;
  return last?.metadata?.custom?.stillRunning === true;
};
export const RUN_SETTLE_CANCELLED_GRACE_MS = 15_000;
// Initial history request timeout, and the extended wait once the server
// reports a background index build (server cap: history_index_max_wait, 600 s).
export const HISTORY_REQUEST_TIMEOUT_MS = 15_000;
export const HISTORY_INDEXING_TIMEOUT_MS = 660_000;
// 0.5.8.9042: a delete waits for the server's result at most this long
// (server cap for reading a large transcript: history_sdk_max_wait, 180 s).
export const DELETE_RESULT_TIMEOUT_MS = 240_000;
export const DELETE_FAILED_SHOWN_MS = 6_000;

export const isCompactPhase = (value: unknown): value is CompactPhase =>
  value === "starting" || value === "compacting" || value === "complete" || value === "error";
const diagnosticsTextEncoder = new TextEncoder();
export const diagnosticsUtf8Bytes = (value: string) => diagnosticsTextEncoder.encode(value).byteLength;

// Moved from useShinyRuntime's body (0.5.9.9025) so the status handlers can name them.
// 0.5.9.9001: whether older/newer pages exist (and their cursors) lives in the
// thread's page window (messageWindowsRef), not here.
export type HistoryPageState = {
  reading: boolean;
  loadingOlder: boolean;
  loadingNewer?: boolean;
  // OPT-012: the server is building a large transcript index for the
  // pending initial request; the request outlives the normal timeout.
  indexing: boolean;
  // Plan 193: the initial request outlived its 15 s wait; the late reply is
  // still accepted and the user can retry.
  stalled?: boolean;
  // 0.5.8.9042: R could not read the history ("history-read-failed").
  readFailed?: boolean;
  // 0.5.8.9036: the older-page request outlived its 15 s wait (its late reply
  // is still accepted), or R said why it could not read the page.
  olderStalled?: boolean;
  olderError?: string;
};

export type Suggestion = { prompt: string; text?: string };
export type UsageInfo = {
  costUsd?: number; tokens?: number; contextTokens?: number; turns?: number; durationMs?: number; model?: string; contextWindow?: number;
  inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number; receivedAt?: number;
};
export type RateLimitState = { status?: string; resetsAt?: string; utilization?: number; type?: string };
