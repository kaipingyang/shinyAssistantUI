import { Fragment, useEffect, useRef, useState, type FC } from "react";
import { BotIcon, ChevronDownIcon, ChevronUpIcon, TerminalIcon } from "lucide-react";
import type { AgentGroup, BackgroundActivity, MonitoredTask } from "../../task-monitor";
import { useShinyConfig } from "../../shiny-config-context";
import { useInspector } from "../../inspector";
import { countPendingApprovals } from "../../helpers";
import { useAuiState } from "@assistant-ui/react";
import { cn } from "@/lib/utils";

export function formatElapsed(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  if (seconds < 60) return `${seconds}s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes}m ${seconds % 60}s`;
  return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
}

const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? "" : "s"}`;

export type ActivitySegment = { kind: "running" | "failed" | "finished"; text: string };
export type ActivityChip = { kind: ActivitySegment["kind"] | "approval"; text: string };

/** LOCAL-002: the summary in parts, so each part gets its own colour. */
export function summarizeActivitySegments(activity: BackgroundActivity): ActivitySegment[] {
  const running: string[] = [];
  if (activity.counts.agents) running.push(plural(activity.counts.agents, "agent"));
  if (activity.counts.shells) running.push(plural(activity.counts.shells, "shell"));
  const parts: ActivitySegment[] = [];
  if (running.length) parts.push({ kind: "running", text: `${running.join(" · ")} running` });
  if (activity.counts.failed) parts.push({ kind: "failed", text: `${activity.counts.failed} failed` });
  const ok = activity.counts.finished - (activity.counts.failed ?? 0);
  if (ok > 0) parts.push({ kind: "finished", text: `${ok} just finished` });
  return parts;
}

export function summarizeActivity(activity: BackgroundActivity): string {
  return summarizeActivitySegments(activity).map((part) => part.text).join(" · ");
}

/**
 * LOCAL-003: the summary as light chips, most urgent first after the running
 * work: running, waiting for approval, failed, just finished.
 */
export function activityChips(activity: BackgroundActivity, pendingApprovals = 0): ActivityChip[] {
  const segments = summarizeActivitySegments(activity);
  const chips: ActivityChip[] = [];
  const running = segments.find((part) => part.kind === "running");
  if (running) chips.push(running);
  if (activityTone(activity, pendingApprovals) === "approval") chips.push({ kind: "approval", text: "waiting for approval" });
  for (const part of segments) if (part.kind !== "running") chips.push(part);
  return chips;
}

export type ActivityTone = "approval" | "failed" | "running" | "idle";

/**
 * Plan 202: how loud the bar is. Something waiting for the user (an approval)
 * first, then a recent failure, then work in progress; finished work is quiet.
 * Red never means "running".
 */
export function activityTone(activity: BackgroundActivity, pendingApprovals = 0): ActivityTone {
  const running = activity.counts.agents + activity.counts.shells > 0;
  if (pendingApprovals > 0 && (running || activity.counts.finished > 0)) return "approval";
  if (activity.counts.failed > 0) return "failed";
  if (running) return "running";
  return "idle";
}

const taskLabel = (task: MonitoredTask) =>
  task.description || task.summary || `Task ${task.taskId.slice(0, 6)}`;

const isAgentTask = (task: MonitoredTask) => /agent/i.test(task.taskType ?? task.toolName ?? "");

type RowProps = {
  task: MonitoredTask;
  now: number;
  depth?: number;
  waitingOn?: number;
  onStop?: (taskId: string) => void;
  /** Plan 198: offer the sub-agent's forwarded text (inspector only). */
  showOutput?: boolean;
};

/** Plan 198: a sub-agent's forwarded text, collapsed to its last line until opened. */
export const TaskOutput: FC<{ task: MonitoredTask; now: number }> = ({ task, now }) => {
  const [open, setOpen] = useState(false);
  const preRef = useRef<HTMLPreElement>(null);
  const output = task.output;
  useEffect(() => {
    if (open && preRef.current) preRef.current.scrollTop = preRef.current.scrollHeight;
  }, [open, output]);
  if (!output) return null;
  const lines = output.split("\n").map((line) => line.trim()).filter(Boolean);
  const lastLine = lines[lines.length - 1] ?? "";
  return (
    <div data-slot="aui_task_output_root" data-task-id={task.taskId} className="mt-0.5">
      <button type="button" data-slot="aui_task_output_toggle" aria-expanded={open}
        onClick={() => setOpen((value) => !value)}
        className="flex w-full min-w-0 items-center gap-1 rounded text-left text-xs text-muted-foreground hover:text-foreground">
        {open ? <ChevronUpIcon className="size-3 shrink-0" /> : <ChevronDownIcon className="size-3 shrink-0" />}
        <span className="shrink-0">Output</span>
        {task.outputAt != null && <span className="shrink-0 opacity-70">· {formatElapsed(now - task.outputAt)} ago</span>}
        {!open && <span className="min-w-0 flex-1 truncate opacity-80" data-slot="aui_task_output_preview">— {lastLine}</span>}
      </button>
      {open && (
        <pre ref={preRef} data-slot="aui_task_output"
          className="!mx-0 !mb-0 !mt-1 max-h-48 overflow-y-auto whitespace-pre-wrap break-words rounded-md bg-muted/50 p-2 !font-sans !text-xs leading-5 text-foreground">
          {output}
        </pre>
      )}
    </div>
  );
};

const TaskRow: FC<RowProps> = ({ task, now, depth = 0, waitingOn, onStop, showOutput = false }) => {
  const agent = isAgentTask(task);
  const Icon = agent ? BotIcon : TerminalIcon;
  const label = taskLabel(task);
  const status = waitingOn
    ? `waiting on ${plural(waitingOn, "shell")}`
    : task.stopping ? "stopping" : task.status ?? "running";
  const latestTool = agent && task.toolName && task.toolName !== task.taskType ? task.toolName : undefined;
  const stoppable = !waitingOn && onStop;
  return (
    <div
      data-slot="aui_task_card"
      data-task-id={task.taskId}
      data-task-active="true"
      data-task-type={task.taskType ?? ""}
      data-parent-task-id={task.parentTaskId ?? ""}
      data-task-depth={depth}
      className={cn(
        "aui-task-card flex items-center gap-2 rounded-md px-2 py-1.5 text-sm hover:bg-muted/60",
        // A shell started by a sub-agent is nested under it, with a guide line.
        depth > 0 && "ms-5 rounded-s-none border-s-2 border-border",
      )}
    >
      <Icon className={cn("size-3.5 shrink-0", agent ? "text-primary" : "text-muted-foreground")} aria-hidden />
      <span className="min-w-0 flex-1">
        <span className="block truncate" title={label}>
          {label}
          {agent && task.subagentType && (
            <span className="text-muted-foreground"> · {task.subagentType}</span>
          )}
        </span>
        <span className="block truncate text-xs text-muted-foreground">
          {agent ? "agent" : "shell"} · {status} · {formatElapsed(now - task.startedAt)}
          {latestTool ? ` · latest: ${latestTool}` : ""}
          {task.activity && task.activity !== label ? ` · ${task.activity}` : ""}
        </span>
        {task.stopError && (
          <span className="block text-xs text-destructive" data-task-stop-error>{task.stopError}</span>
        )}
        {showOutput && <TaskOutput task={task} now={now} />}
      </span>
      {stoppable && (
        <button
          type="button"
          data-slot="aui_task_stop"
          data-stop-task={task.taskId}
          disabled={task.stopping}
          onClick={() => onStop(task.taskId)}
          className="shrink-0 rounded px-2 py-0.5 text-xs text-destructive hover:bg-destructive/10 disabled:cursor-wait disabled:opacity-60"
        >
          {task.stopping ? "Stopping…" : task.stopError ? "Retry Stop" : "Stop"}
        </button>
      )}
    </div>
  );
};

const AgentBlock: FC<{ group: AgentGroup; now: number; onStop?: (taskId: string) => void; showOutput?: boolean }> = ({ group, now, onStop, showOutput }) => (
  <div data-slot="aui_task_group" data-task-id={group.task.taskId}>
    <TaskRow task={group.task} now={now} onStop={onStop} showOutput={showOutput}
             waitingOn={group.waiting ? group.children.length : undefined} />
    {group.children.map((child) => (
      <TaskRow key={child.taskId} task={child} now={now} depth={1} onStop={onStop} />
    ))}
  </div>
);


/** Plan 196: the activity list, shared by the composer popover and the inspector drawer. */
export const BackgroundActivityList: FC<{ activity: BackgroundActivity; now: number; onStop?: (taskId: string) => void; showOutput?: boolean }> = ({ activity, now, onStop, showOutput = false }) => {
  const running = activity.counts.agents + activity.counts.shells > 0;
  return (
    <>
      {activity.agents.map((group) => (
        <AgentBlock key={group.task.taskId} group={group} now={now} onStop={onStop} showOutput={showOutput} />
      ))}
      {activity.shells.map((task) => (
        <TaskRow key={task.taskId} task={task} now={now} onStop={onStop} />
      ))}
      {!running && (
        <div className="px-2 py-1.5 text-xs text-muted-foreground">Nothing is running in the background.</div>
      )}
      {activity.recent.length > 0 && (
        <div className="mt-1 border-t border-border pt-1" data-slot="aui_task_recent_list">
          <div className="px-2 py-1 text-[11px] font-medium uppercase tracking-wide text-muted-foreground">
            Recently finished
          </div>
          {activity.recent.map((task) => (
            <div
              key={task.taskId}
              data-slot="aui_task_recent"
              data-task-id={task.taskId}
              data-task-status={task.status}
              className="px-2 py-1 text-xs text-muted-foreground"
            >
              <span className="block truncate" title={taskLabel(task)}>
                {taskLabel(task)} · {task.status}
              </span>
              {task.summary && task.summary !== task.description && (
                <span className="block truncate opacity-80" title={task.summary}>{task.summary}</span>
              )}
              {showOutput && <TaskOutput task={task} now={now} />}
            </div>
          ))}
        </div>
      )}
    </>
  );
};

export type BackgroundActivityBarProps = {
  activity: BackgroundActivity;
  now: number;
  onStop?: (taskId: string) => void;
  defaultOpen?: boolean;
  /** Plan 196: open the same list in the inspector drawer. */
  onOpenPanel?: () => void;
  /** Plan 202: unanswered approvals in this thread (amber bar). */
  pendingApprovals?: number;
};

// Plan 191: one line under the composer ("2 agents · 3 shells running"); the
// details open in a panel above the composer, without moving the layout.
export const BackgroundActivityBar: FC<BackgroundActivityBarProps> = ({ activity, now, onStop, defaultOpen = false, onOpenPanel, pendingApprovals = 0 }) => {
  const [open, setOpen] = useState(defaultOpen);
  const rootRef = useRef<HTMLDivElement>(null);
  const visible = activity.visible;
  useEffect(() => {
    if (!visible) setOpen(false);
  }, [visible]);
  useEffect(() => {
    if (!open) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    const onPointer = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("pointerdown", onPointer);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("pointerdown", onPointer);
    };
  }, [open]);
  if (!visible) return null;
  const tone = activityTone(activity, pendingApprovals);
  const summary = summarizeActivity(activity);
  const chips = activityChips(activity, pendingApprovals);
  return (
    <div ref={rootRef} data-slot="aui_background_activity_root">
      {open && (
        <div
          role="dialog"
          aria-label="Background activity"
          data-slot="aui_background_panel"
          className="aui-background-panel absolute inset-x-0 bottom-full z-30 mb-2 flex max-h-[50vh] flex-col overflow-hidden rounded-xl border border-border bg-background shadow-lg"
        >
          {/* Plan 202: the header (and Open in panel) stays put; only the list scrolls. */}
          <div data-slot="aui_background_panel_header"
            className="flex shrink-0 items-center gap-2 border-b border-border px-3 py-1.5">
            <span className="min-w-0 flex-1 truncate text-xs font-medium text-foreground">Background activity</span>
            {onOpenPanel && (
              <button type="button" data-slot="aui_background_open_panel"
                onClick={() => { setOpen(false); onOpenPanel(); }}
                className="aui-web-link-color shrink-0 rounded-md px-1.5 py-0.5 text-xs font-medium hover:bg-muted/60">
                Open in panel →
              </button>
            )}
          </div>
          <div data-slot="aui_background_panel_list" className="min-h-0 flex-1 overflow-y-auto p-2">
            <BackgroundActivityList activity={activity} now={now} onStop={onStop} />
          </div>
        </div>
      )}
      <button
        type="button"
        data-slot="aui_background_activity"
        data-tone={tone}
        data-running={activity.counts.agents + activity.counts.shells > 0 ? "true" : "false"}
        aria-expanded={open}
        aria-haspopup="dialog"
        aria-label={`Background activity: ${summary}${tone === "approval" ? " · waiting for your approval" : ""}`}
        onClick={() => setOpen((value) => !value)}
        className="aui-activity-bar flex w-full items-center gap-2 rounded-md px-1 py-0.5 text-left text-xs hover:bg-muted/60"
      >
        <span className="aui-activity-chips min-w-0 flex-1" data-slot="aui_background_activity_summary">
          {/* LOCAL-003: one light chip per state; the breathing dot sits in the running chip.
              The " · " separators stay in the text (copy, screen readers) but are not drawn. */}
          {chips.map((part, index) => (
            <Fragment key={part.kind}>
              {index > 0 && <span className="aui-activity-sep"> · </span>}
              <span data-slot="aui_activity_chip" data-segment={part.kind} className="aui-activity-chip aui-activity-segment">
                {part.kind === "running" && (
                  <span aria-hidden data-slot="aui_background_activity_dot" className="aui-activity-dot" />
                )}
                {part.text}
              </span>
            </Fragment>
          ))}
        </span>
        {open ? <ChevronDownIcon className="size-3.5" /> : <ChevronUpIcon className="size-3.5" />}
      </button>
    </div>
  );
};

export const ShinyBackgroundActivity: FC = () => {
  const { backgroundActivity, stopTask } = useShinyConfig();
  const [now, setNow] = useState(() => Date.now());
  const activity = backgroundActivity?.(now);
  const visible = Boolean(activity?.visible);
  useEffect(() => {
    if (!visible) return undefined;
    setNow(Date.now());
    const interval = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(interval);
  }, [visible]);
  const inspector = useInspector();
  // Plan 202: a number, so the bar re-renders only when the count changes.
  const pendingApprovals = useAuiState((state) => {
    try { return countPendingApprovals(state.thread.messages as never); } catch { return 0; }  // no thread (tests)
  });
  if (!activity) return null;
  return (
    <BackgroundActivityBar activity={activity} now={now} onStop={stopTask} pendingApprovals={pendingApprovals}
      onOpenPanel={inspector ? () => inspector.openTab("activity") : undefined} />
  );
};

/** Plan 196: the Activity tab of the inspector drawer. */
export const ShinyActivityTab: FC = () => {
  const { backgroundActivity, stopTask } = useShinyConfig();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const interval = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(interval);
  }, []);
  const activity = backgroundActivity?.(now);
  if (!activity) {
    return <div className="px-2 py-1.5 text-xs text-muted-foreground">No background activity.</div>;
  }
  return (
    <div data-slot="aui_activity_tab">
      <BackgroundActivityList activity={activity} now={now} onStop={stopTask} showOutput />
    </div>
  );
};
