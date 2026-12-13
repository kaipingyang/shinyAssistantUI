// LOCAL-019 (0.5.8.9013): how much of a background task's log each view shows.
//
// The composer popover is a quick look: the newest few log entries and the last
// lines of a shell, no scroll box of its own, and "Open in panel →" for the rest.
// The inspector drawer shows the whole bounded log. Pure helpers, no React.
import type { MonitoredTask, TaskLogEntry } from "./task-monitor";

/** Log entries shown in the popover (newest last). */
export const POPOVER_LOG_ENTRIES = 5;
/** Shell output lines shown in the popover. */
export const POPOVER_SHELL_LINES = 8;

export type Tail<T> = { items: T[]; hidden: number };

/** The newest `max` log entries, oldest first, and how many earlier ones are hidden. */
export function latestLogEntries(log: readonly TaskLogEntry[] | undefined, max = POPOVER_LOG_ENTRIES): Tail<TaskLogEntry> {
  const all = log ?? [];
  const keep = Math.max(0, Math.floor(max));
  if (all.length <= keep) return { items: [...all], hidden: 0 };
  return { items: all.slice(all.length - keep), hidden: all.length - keep };
}

/**
 * The last `max` lines of a shell's output. A trailing newline does not count as
 * an empty last line; lines before the cut are counted in `hidden`.
 */
export function shellTailLines(text: string | undefined, max = POPOVER_SHELL_LINES): Tail<string> {
  if (!text) return { items: [], hidden: 0 };
  const lines = text.replace(/\r\n/g, "\n").replace(/\n+$/, "").split("\n");
  const keep = Math.max(0, Math.floor(max));
  if (lines.length <= keep) return { items: lines, hidden: 0 };
  return { items: lines.slice(lines.length - keep), hidden: lines.length - keep };
}

export type LogEntryStatus = "ok" | "failed" | "running" | "ended";

/** A tool entry without a result is running, or "ended" once its task is over. */
export function logEntryStatus(entry: TaskLogEntry, taskEnded: boolean): LogEntryStatus {
  if (entry.ok === undefined) return taskEnded ? "ended" : "running";
  return entry.ok ? "ok" : "failed";
}

/** One-line text of an entry (tooltips, accessible names). */
export function logEntryText(entry: TaskLogEntry): string {
  if (entry.type === "text") return entry.text ?? "";
  const head = entry.detail ? `${entry.name ?? "tool"}: ${entry.detail}` : (entry.name ?? "tool");
  return entry.error ? `${head}\n${entry.error}` : head;
}

export type TaskSubtitle = {
  /** "agent · running · 1m 30s" — never pushed out by the latest step. */
  status: string;
  /** "latest: Bash · Running tests" — its own line, may be cut short. */
  latest?: string;
};

/**
 * The row's second line split in two: kind, status and elapsed time first; the
 * latest tool and activity text on a line of their own.
 */
export function taskSubtitle(
  task: Pick<MonitoredTask, "toolName" | "taskType" | "activity">,
  parts: { agent: boolean; status: string; elapsed: string; label: string },
): TaskSubtitle {
  const status = `${parts.agent ? "agent" : "shell"} · ${parts.status} · ${parts.elapsed}`;
  const latest: string[] = [];
  if (parts.agent && task.toolName && task.toolName !== task.taskType) latest.push(`latest: ${task.toolName}`);
  if (task.activity && task.activity !== parts.label) latest.push(task.activity);
  return latest.length ? { status, latest: latest.join(" · ") } : { status };
}
