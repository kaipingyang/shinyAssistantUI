// LOCAL-018: the live output tail of a background shell.
//
// While a shell row is open the page asks R for the end of the shell's output
// file (`<id>_task_output` → `<id>:task-output`, one reply per requestId). The
// page drives the pace: the next request goes out ~1.5 s after the previous
// reply, and requests stop when the row closes, the page is hidden, or the
// shell has finished and its final output was read. R never polls.
import { useEffect, useRef, useState } from "react";

export type TaskOutputRequest = {
  version: 1;
  requestId: string;
  threadId: string;
  taskId: string;
  knownSize?: number;
  knownMtime?: number;
};

export type TaskOutputResult =
  | { ok: true; unchanged: true; size: number; mtime: number }
  | { ok: true; unchanged?: false; text: string; size: number; mtime: number; truncated: boolean }
  | { ok: false; error: string };

export const TASK_OUTPUT_POLL_MS = 1500;
export const TASK_OUTPUT_MAX_CHARS = 200_000;

const record = (value: unknown): value is Record<string, unknown> =>
  !!value && typeof value === "object" && !Array.isArray(value);
const num = (value: unknown) => (typeof value === "number" && Number.isFinite(value) ? value : undefined);

let clientSequence = 0;
export type TaskOutputClient = ReturnType<typeof createTaskOutputClient>;

export function createTaskOutputClient(send: (request: TaskOutputRequest) => void, timeoutMs = 10_000) {
  const clientId = ++clientSequence;
  let sequence = 0;
  const pending = new Map<string, { resolve: (result: TaskOutputResult) => void; timer: ReturnType<typeof setTimeout> }>();
  return {
    request(threadId: string, taskId: string, known?: { size: number; mtime: number }): Promise<TaskOutputResult> {
      const requestId = `task-output-${clientId}-${++sequence}`;
      return new Promise((resolve) => {
        const timer = setTimeout(() => {
          pending.delete(requestId);
          resolve({ ok: false, error: "timeout" });
        }, timeoutMs);
        pending.set(requestId, { resolve, timer });
        try {
          send({
            version: 1, requestId, threadId, taskId,
            ...(known ? { knownSize: known.size, knownMtime: known.mtime } : {}),
          });
        } catch {
          clearTimeout(timer);
          pending.delete(requestId);
          resolve({ ok: false, error: "send_failed" });
        }
      });
    },
    accept(data: unknown) {
      if (!record(data) || typeof data.requestId !== "string") return;
      const entry = pending.get(data.requestId);
      if (!entry) return;
      pending.delete(data.requestId);
      clearTimeout(entry.timer);
      const size = num(data.size);
      const mtime = num(data.mtime);
      if (data.ok === true && data.unchanged === true && size !== undefined && mtime !== undefined) {
        entry.resolve({ ok: true, unchanged: true, size, mtime });
      } else if (data.ok === true && typeof data.text === "string" && size !== undefined && mtime !== undefined) {
        const text = data.text.length > TASK_OUTPUT_MAX_CHARS ? data.text.slice(-TASK_OUTPUT_MAX_CHARS) : data.text;
        entry.resolve({ ok: true, text, size, mtime, truncated: data.truncated === true });
      } else {
        entry.resolve({ ok: false, error: typeof data.error === "string" ? data.error : "read_failed" });
      }
    },
    pendingCount: () => pending.size,
    clear() {
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        entry.resolve({ ok: false, error: "closed" });
        pending.delete(id);
      }
    },
  };
}

export type TaskOutputTail = {
  text?: string;
  truncated: boolean;
  /** "not_found" before the shell wrote anything; other errors are shown. */
  error?: string;
  loading: boolean;
  updatedAt?: number;
};

const pageHidden = () => typeof document !== "undefined" && document.visibilityState === "hidden";

/**
 * Poll the output tail of one shell while `enabled`. After the task finishes
 * one more read picks up its last lines, then polling stops.
 */
export function useTaskOutputTail(
  client: TaskOutputClient | undefined,
  threadId: string | undefined,
  taskId: string,
  enabled: boolean,
  finished: boolean,
  pollMs = TASK_OUTPUT_POLL_MS,
): TaskOutputTail {
  const [tail, setTail] = useState<TaskOutputTail>({ truncated: false, loading: false });
  const finishedRef = useRef(finished);
  finishedRef.current = finished;
  useEffect(() => {
    if (!enabled || !client || !threadId) return undefined;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let known: { size: number; mtime: number } | undefined;
    let finalRead = false;
    let inFlight = false;
    const schedule = () => {
      if (stopped || finalRead) return;
      timer = setTimeout(tick, pollMs);
    };
    const tick = () => {
      timer = undefined;
      if (stopped) return;
      if (pageHidden()) return;  // resumed by the visibilitychange listener
      // The read that starts after the task finished is the last one.
      if (finishedRef.current) finalRead = true;
      inFlight = true;
      void client.request(threadId, taskId, known).then((result) => {
        inFlight = false;
        if (stopped) return;
        if (result.ok && "text" in result) {
          known = { size: result.size, mtime: result.mtime };
          setTail({ text: result.text, truncated: result.truncated, loading: false, updatedAt: Date.now() });
        } else if (result.ok) {
          setTail((previous) => (previous.loading ? { ...previous, loading: false } : previous));
        } else if (result.error !== "closed") {
          setTail((previous) => ({ ...previous, error: result.error, loading: false }));
          // An unknown task never becomes known on its own.
          if (result.error === "unknown_task") finalRead = true;
        }
        schedule();
      });
    };
    const onVisibility = () => {
      if (!pageHidden() && timer === undefined && !inFlight && !stopped && !finalRead) tick();
    };
    setTail((previous) => ({ ...previous, loading: previous.text === undefined }));
    tick();
    document.addEventListener("visibilitychange", onVisibility);
    return () => {
      stopped = true;
      if (timer !== undefined) clearTimeout(timer);
      document.removeEventListener("visibilitychange", onVisibility);
    };
  }, [client, threadId, taskId, enabled, pollMs]);
  return tail;
}
