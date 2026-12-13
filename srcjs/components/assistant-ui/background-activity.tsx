import { createContext, Fragment, memo, useCallback, useContext, useEffect, useMemo, useRef, useState, type FC } from "react";
import { BotIcon, CheckIcon, ChevronDownIcon, ChevronRightIcon, ChevronUpIcon, LoaderIcon, TerminalIcon, XIcon } from "lucide-react";
import { isTaskTerminalStatus, type AgentGroup, type BackgroundActivity, type MonitoredTask, type TaskLogEntry } from "../../task-monitor";
import { latestLogEntries, logEntryStatus, logEntryText, shellTailLines, taskSubtitle, type LogEntryStatus } from "../../task-log-view";
import { toolKind } from "../../tool-ui/tool-header";
import { useTaskOutputTail } from "../../task-output";
import { useShinyConfig } from "../../shiny-config-context";
import { useInspector } from "../../inspector";
import { countPendingApprovals } from "../../helpers";
import { TextMessagePartProvider, useAuiState } from "@assistant-ui/react";
import { cn } from "@/lib/utils";
import { PopoverHeader } from "./popover-header";
import { ToolKindTile } from "./tool-fallback";
import { MarkdownText } from "./markdown-text";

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

/** Keep a log box pinned to its end unless the user scrolled up. */
function useFollowEnd<T extends HTMLElement>(dependency: unknown) {
  const ref = useRef<T>(null);
  const pinned = useRef(true);
  useEffect(() => {
    const element = ref.current;
    if (element && pinned.current) element.scrollTop = element.scrollHeight;
  }, [dependency]);
  const onScroll = () => {
    const element = ref.current;
    if (element) pinned.current = element.scrollHeight - element.scrollTop - element.clientHeight < 24;
  };
  return { ref, onScroll };
}

/**
 * LOCAL-019: where the list is shown. The popover is a quick look (newest entries,
 * no scroll box of its own, a link to the drawer); the drawer shows everything.
 */
type ActivityView = { variant: "popover" | "panel"; onOpenTask?: (taskId: string) => void };
const ActivityViewContext = createContext<ActivityView>({ variant: "panel" });

const logBoxClass = "!mx-0 !mb-0 !mt-1 rounded-md bg-muted/50 p-2 text-xs leading-5 text-foreground";

/** LOCAL-019: "N earlier · Open in panel →" under a cut-short log in the popover. */
const OpenInPanelLink: FC<{ taskId: string; hidden: number; unit: [string, string] }> = ({ taskId, hidden, unit }) => {
  const { onOpenTask } = useContext(ActivityViewContext);
  if (!onOpenTask && !hidden) return null;
  return (
    <div data-slot="aui_task_log_more" className="mt-1 flex items-center gap-2 text-[11px] text-muted-foreground">
      {hidden > 0 && <span>{hidden} earlier {hidden === 1 ? unit[0] : unit[1]}</span>}
      {onOpenTask && (
        <button type="button" data-slot="aui_task_open_panel" data-task-id={taskId}
          onClick={() => onOpenTask(taskId)}
          className="aui-open-panel-chip ms-auto shrink-0 rounded-full px-2 py-0.5 text-xs font-medium">
          Open in panel →
        </button>
      )}
    </div>
  );
};

const StatusMark: FC<{ status: LogEntryStatus }> = ({ status }) => (
  <span className="mt-1 shrink-0" aria-label={status}>
    {status === "ok" ? <CheckIcon className="size-3 text-emerald-600" />
      : status === "failed" ? <XIcon className="size-3 text-destructive" />
      : status === "running" ? <LoaderIcon className="size-3 animate-spin text-muted-foreground" />
      : <span className="block size-3 text-center leading-3 text-muted-foreground">·</span>}
  </span>
);

/**
 * One popover log line: at most 2 lines (wraps, then clamps). Memoised on the
 * entry, so a new log event re-renders only the entries it changed.
 */
const PopoverLogEntry = memo<{ entry: TaskLogEntry; ended: boolean }>(({ entry, ended }) => {
  if (entry.type === "text") {
    return (
      <li data-slot="aui_task_log_entry" data-entry-type="text" title={entry.text}
        className="aui-task-log-entry line-clamp-2 whitespace-pre-wrap break-words text-muted-foreground">{entry.text}</li>
    );
  }
  const status = logEntryStatus(entry, ended);
  return (
    <li data-slot="aui_task_log_entry" data-entry-type="tool" data-entry-status={status} title={logEntryText(entry)}
      className="flex min-w-0 items-start gap-1.5">
      <StatusMark status={status} />
      <span className="aui-task-log-entry min-w-0 flex-1 line-clamp-2 break-words">
        <span className="font-medium">{entry.name}</span>
        {entry.detail && <span className="font-mono text-muted-foreground"> {entry.detail}</span>}
        {entry.error && <span className="text-destructive" data-slot="aui_task_log_error"> — {entry.error}</span>}
      </span>
    </li>
  );
});
PopoverLogEntry.displayName = "PopoverLogEntry";

/** Short Markdown (a sub-agent's own text) in the drawer log. */
const LogMarkdown: FC<{ text: string }> = ({ text }) => (
  <TextMessagePartProvider text={text} isRunning={false}>
    <MarkdownText />
  </TextMessagePartProvider>
);

/**
 * One drawer log line: kind tile, wraps and clamps to 2 lines; click opens it in
 * full. Failed calls in the error colour. Memoised on the entry.
 */
const PanelLogEntry = memo<{ entry: TaskLogEntry; ended: boolean }>(({ entry, ended }) => {
  const [expanded, setExpanded] = useState(false);
  const toggle = () => setExpanded((value) => !value);
  const onKey = (event: React.KeyboardEvent) => {
    if (event.key === "Enter" || event.key === " ") { event.preventDefault(); toggle(); }
  };
  const clamp = expanded ? "" : "line-clamp-2";
  const common = {
    "data-slot": "aui_task_log_entry",
    "data-entry-expanded": expanded ? "true" : "false",
    role: "button",
    tabIndex: 0,
    "aria-expanded": expanded,
    onClick: toggle,
    onKeyDown: onKey,
  } as const;
  if (entry.type === "text") {
    return (
      <li {...common} data-entry-type="text"
        className="cursor-pointer rounded px-1 py-0.5 text-muted-foreground hover:bg-muted/60">
        <div className={cn("aui-task-log-entry aui-task-log-md break-words [&_p]:!my-0 [&_.aui-md]:text-xs", clamp)}>
          <LogMarkdown text={entry.text ?? ""} />
        </div>
      </li>
    );
  }
  const status = logEntryStatus(entry, ended);
  const failed = status === "failed";
  return (
    <li {...common} data-entry-type="tool" data-entry-status={status}
      className={cn("flex min-w-0 cursor-pointer items-start gap-1.5 rounded px-1 py-0.5 hover:bg-muted/60", failed && "text-destructive")}>
      <ToolKindTile kind={toolKind(entry.name)} name={entry.name} running={status === "running"} failed={failed}
        className="mt-0.5 !size-[18px] !rounded-[5px] [&_.aui-tool-tile-icon]:!size-3" />
      <span className={cn("aui-task-log-entry min-w-0 flex-1 break-words", clamp)}>
        <span className="font-medium">{entry.name}</span>
        {entry.detail && <span className={cn("font-mono", failed ? "text-destructive/80" : "text-muted-foreground")}> {entry.detail}</span>}
        {entry.error && <span className="block whitespace-pre-wrap text-destructive" data-slot="aui_task_log_error">{entry.error}</span>}
      </span>
    </li>
  );
});
PanelLogEntry.displayName = "PanelLogEntry";

/** LOCAL-018: a sub-agent's tool calls (name, short argument, ok / failed) and its text. */
export const AgentLog: FC<{ task: MonitoredTask }> = ({ task }) => {
  const { variant } = useContext(ActivityViewContext);
  const ended = isTaskTerminalStatus(task.status);
  const popover = variant === "popover";
  const shown = useMemo(() => (popover ? latestLogEntries(task.log) : { items: task.log ?? [], hidden: 0 }), [popover, task.log]);
  if (!shown.items.length) {
    return (
      <div data-slot="aui_task_log_empty" className="mt-1 text-xs text-muted-foreground">
        {ended ? "No tool calls were recorded." : "No tool calls yet."}
      </div>
    );
  }
  const Entry = popover ? PopoverLogEntry : PanelLogEntry;
  return (
    <div data-slot="aui_task_log_root" data-task-id={task.taskId}>
      <ol data-slot="aui_task_log" data-task-id={task.taskId} data-log-view={variant}
        className={cn(logBoxClass, "list-none !ps-2 space-y-0.5")}>
        {shown.items.map((entry) => <Entry key={entry.id} entry={entry} ended={ended} />)}
      </ol>
      {popover && <OpenInPanelLink taskId={task.taskId} hidden={shown.hidden} unit={["entry", "entries"]} />}
    </div>
  );
};

/** LOCAL-018: the live end of a background shell's output, read while open. */
export const ShellOutput: FC<{ task: MonitoredTask; now: number }> = ({ task, now }) => {
  const { taskOutput } = useShinyConfig();
  const { variant } = useContext(ActivityViewContext);
  const popover = variant === "popover";
  const finished = isTaskTerminalStatus(task.status);
  const tail = useTaskOutputTail(taskOutput?.client, taskOutput?.threadId, task.taskId, true, finished);
  const { ref, onScroll } = useFollowEnd<HTMLPreElement>(tail.text);
  const lines = useMemo(() => (popover ? shellTailLines(tail.text) : undefined), [popover, tail.text]);
  let note: string | undefined;
  if (tail.text === undefined) {
    note = tail.error === "not_found" ? "No output yet."
      : tail.error === "unknown_task" ? "Output is not available for this shell."
      : tail.error ? "Output could not be read."
      : "Loading output…";
  } else if (!tail.text.trim()) {
    note = "No output yet.";
  }
  return (
    <div data-slot="aui_task_shell_output_root" data-task-id={task.taskId} className="mt-1">
      {note ? (
        <div data-slot="aui_task_shell_output_note" className="text-xs text-muted-foreground">{note}</div>
      ) : lines ? (
        // LOCAL-019: the popover shows the last lines only, without a scroll box.
        <>
          <pre data-slot="aui_task_shell_output" data-log-view="popover"
            className={cn(logBoxClass, "!overflow-visible whitespace-pre-wrap break-all !font-mono")}>{lines.items.join("\n")}</pre>
          <OpenInPanelLink taskId={task.taskId} hidden={lines.hidden} unit={["line", "lines"]} />
        </>
      ) : (
        <>
          <pre ref={ref} onScroll={onScroll} data-slot="aui_task_shell_output" data-log-view="panel"
            className={cn(logBoxClass, "max-h-80 overflow-y-auto whitespace-pre-wrap break-all !font-mono")}>{tail.text}</pre>
          <div className="mt-0.5 text-[11px] text-muted-foreground" data-slot="aui_task_shell_output_meta">
            {tail.truncated ? "Last 400 lines" : "Full output"}
            {tail.updatedAt != null && ` · updated ${formatElapsed(now - tail.updatedAt)} ago`}
            {!finished && " · live"}
          </div>
        </>
      )}
    </div>
  );
};

/** LOCAL-018: open / close the log of one row. */
const ExpandToggle: FC<{ task: MonitoredTask; open: boolean; onToggle: () => void; agent: boolean }> = ({ task, open, onToggle, agent }) => (
  <button type="button" data-slot="aui_task_expand" data-task-id={task.taskId} aria-expanded={open}
    aria-label={`${open ? "Hide" : "Show"} ${agent ? "log" : "output"} of ${taskLabel(task)}`}
    title={agent ? (open ? "Hide log" : "Show log") : (open ? "Hide output" : "Show output")}
    onClick={onToggle}
    className="shrink-0 rounded p-0.5 text-muted-foreground hover:bg-muted hover:text-foreground">
    {open ? <ChevronDownIcon className="size-3.5" /> : <ChevronRightIcon className="size-3.5" />}
  </button>
);

/**
 * Which rows are open, kept by the list: a task that finishes while its log is
 * open moves to "Recently finished" and stays open there.
 */
const OpenRowsContext = createContext<{ open: ReadonlySet<string>; toggle: (taskId: string) => void } | null>(null);
function useRowOpen(taskId: string): [boolean, () => void] {
  const shared = useContext(OpenRowsContext);
  const [local, setLocal] = useState(false);
  if (shared) return [shared.open.has(taskId), () => shared.toggle(taskId)];
  return [local, () => setLocal((value) => !value)];
}

/** Whether a row can open a log: agents always, shells when R can read their output. */
function useExpandable(task: MonitoredTask) {
  const { taskOutput } = useShinyConfig();
  const agent = isAgentTask(task);
  return { agent, expandable: agent || Boolean(taskOutput) };
}

const TaskRow: FC<RowProps> = ({ task, now, depth = 0, waitingOn, onStop, showOutput = false }) => {
  const agent = isAgentTask(task);
  const Icon = agent ? BotIcon : TerminalIcon;
  const label = taskLabel(task);
  const status = waitingOn
    ? `waiting on ${plural(waitingOn, "shell")}`
    : task.stopping ? "stopping" : task.status ?? "running";
  const subtitle = taskSubtitle(task, { agent, status, elapsed: formatElapsed(now - task.startedAt), label });
  const stoppable = !waitingOn && onStop;
  const { expandable } = useExpandable(task);
  const [open, toggleOpen] = useRowOpen(task.taskId);
  return (
    <div
      data-slot="aui_task_card"
      data-task-open={open ? "true" : "false"}
      data-task-id={task.taskId}
      data-task-active="true"
      data-task-type={task.taskType ?? ""}
      data-parent-task-id={task.parentTaskId ?? ""}
      data-task-depth={depth}
      className={cn(
        "aui-task-card flex items-start gap-2 rounded-md px-2 py-1.5 text-sm hover:bg-muted/60",
        // A shell started by a sub-agent is nested under it, with a guide line.
        depth > 0 && "ms-5 rounded-s-none border-s-2 border-border",
      )}
    >
      <Icon className={cn("mt-[3px] size-3.5 shrink-0", agent ? "text-primary" : "text-muted-foreground")} aria-hidden />
      <span className="min-w-0 flex-1">
        {/* LOCAL-019: the title wraps to 2 lines; status and time keep line 1 of the
            subtitle, the latest step gets its own line. */}
        <span className="aui-task-title block line-clamp-2 break-words" data-slot="aui_task_title"
          title={agent && task.subagentType ? `${label} · ${task.subagentType}` : label}>
          {label}
          {agent && task.subagentType && (
            <span className="text-muted-foreground"> · {task.subagentType}</span>
          )}
        </span>
        <span className="block truncate text-xs text-muted-foreground" data-slot="aui_task_status">{subtitle.status}</span>
        {subtitle.latest && (
          <span className="block truncate text-xs text-muted-foreground" data-slot="aui_task_latest" title={subtitle.latest}>
            {subtitle.latest}
          </span>
        )}
        {task.stopError && (
          <span className="block text-xs text-destructive" data-task-stop-error>{task.stopError}</span>
        )}
        {showOutput && !open && <TaskOutput task={task} now={now} />}
        {open && (agent ? <AgentLog task={task} /> : <ShellOutput task={task} now={now} />)}
      </span>
      {expandable && <ExpandToggle task={task} open={open} agent={agent} onToggle={toggleOpen} />}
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


const RecentTask: FC<{ task: MonitoredTask; now: number; showOutput: boolean }> = ({ task, now, showOutput }) => {
  const { agent, expandable } = useExpandable(task);
  const [open, toggleOpen] = useRowOpen(task.taskId);
  return (
    <div
      data-slot="aui_task_recent"
      data-task-id={task.taskId}
      data-task-status={task.status}
      data-task-open={open ? "true" : "false"}
      className="flex items-start gap-1 px-2 py-1 text-xs text-muted-foreground"
    >
      <div className="min-w-0 flex-1">
        <span className="block line-clamp-2 break-words" data-slot="aui_task_title" title={taskLabel(task)}>
          {taskLabel(task)} · {task.status}
        </span>
        {task.summary && task.summary !== task.description && (
          <span className="block truncate opacity-80" title={task.summary}>{task.summary}</span>
        )}
        {showOutput && !open && <TaskOutput task={task} now={now} />}
        {open && (agent ? <AgentLog task={task} /> : <ShellOutput task={task} now={now} />)}
      </div>
      {expandable && <ExpandToggle task={task} open={open} agent={agent} onToggle={toggleOpen} />}
    </div>
  );
};

/** Plan 196: the activity list, shared by the composer popover and the inspector drawer. */
export const BackgroundActivityList: FC<{
  activity: BackgroundActivity;
  now: number;
  onStop?: (taskId: string) => void;
  showOutput?: boolean;
  /** LOCAL-019: "popover" shows the newest log entries and a link to the drawer. */
  variant?: "popover" | "panel";
  /** LOCAL-019: the popover's "Open in panel →" under a task's log. */
  onOpenTask?: (taskId: string) => void;
  /** LOCAL-019: open this task's log and scroll to it (a new `seq` asks again). */
  focus?: { taskId: string; seq: number } | null;
}> = ({ activity, now, onStop, showOutput = false, variant = "panel", onOpenTask, focus }) => {
  const running = activity.counts.agents + activity.counts.shells > 0;
  const [openIds, setOpenIds] = useState<ReadonlySet<string>>(() => (focus ? new Set([focus.taskId]) : new Set()));
  const toggle = useCallback((taskId: string) => setOpenIds((previous) => {
    const next = new Set(previous);
    if (next.has(taskId)) next.delete(taskId); else next.add(taskId);
    return next;
  }), []);
  const openRows = useMemo(() => ({ open: openIds, toggle }), [openIds, toggle]);
  const view = useMemo<ActivityView>(() => ({ variant, onOpenTask }), [variant, onOpenTask]);
  const rootRef = useRef<HTMLDivElement>(null);
  const focusTaskId = focus?.taskId;
  const focusSeq = focus?.seq;
  useEffect(() => {
    if (!focusTaskId) return;
    setOpenIds((previous) => (previous.has(focusTaskId) ? previous : new Set(previous).add(focusTaskId)));
    const row = [...(rootRef.current?.querySelectorAll<HTMLElement>("[data-slot=aui_task_card], [data-slot=aui_task_recent]") ?? [])]
      .find((element) => element.dataset.taskId === focusTaskId);
    row?.scrollIntoView?.({ block: "nearest" });
  }, [focusTaskId, focusSeq]);
  return (
    <ActivityViewContext.Provider value={view}>
    <OpenRowsContext.Provider value={openRows}>
    <div ref={rootRef} data-slot="aui_activity_list" data-view={variant}>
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
            <RecentTask key={task.taskId} task={task} now={now} showOutput={showOutput} />
          ))}
        </div>
      )}
    </div>
    </OpenRowsContext.Provider>
    </ActivityViewContext.Provider>
  );
};

export type BackgroundActivityBarProps = {
  activity: BackgroundActivity;
  now: number;
  onStop?: (taskId: string) => void;
  defaultOpen?: boolean;
  /** Plan 196: open the same list in the inspector drawer. */
  onOpenPanel?: () => void;
  /** LOCAL-019: open the drawer with one task's log expanded. */
  onOpenTask?: (taskId: string) => void;
  /** Plan 202: unanswered approvals in this thread (amber bar). */
  pendingApprovals?: number;
};

// Plan 191: one line under the composer ("2 agents · 3 shells running"); the
// details open in a panel above the composer, without moving the layout.
export const BackgroundActivityBar: FC<BackgroundActivityBarProps> = ({ activity, now, onStop, defaultOpen = false, onOpenPanel, onOpenTask, pendingApprovals = 0 }) => {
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
  const openTask = onOpenTask ? (taskId: string) => { setOpen(false); onOpenTask(taskId); } : undefined;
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
          <div data-slot="aui_background_panel_header">
            <PopoverHeader title="Background activity" chipSlot="aui_background_open_panel"
              onOpenPanel={onOpenPanel ? () => { setOpen(false); onOpenPanel(); } : undefined} />
          </div>
          <div data-slot="aui_popover_body" className="flex min-h-0 flex-1 flex-col">
            <div data-slot="aui_background_panel_list" className="min-h-0 flex-1 overflow-y-auto p-2">
              <BackgroundActivityList activity={activity} now={now} onStop={onStop} variant="popover" onOpenTask={openTask} />
            </div>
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
      onOpenPanel={inspector ? () => inspector.openTab("activity") : undefined}
      onOpenTask={inspector?.openActivityTask} />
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
  const focus = useInspector()?.activityFocus;
  if (!activity) {
    return <div className="px-2 py-1.5 text-xs text-muted-foreground">No background activity.</div>;
  }
  return (
    <div data-slot="aui_activity_tab">
      <BackgroundActivityList activity={activity} now={now} onStop={stopTask} showOutput focus={focus} />
    </div>
  );
};
