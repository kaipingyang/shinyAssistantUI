export type SnapshotTask = {
  taskId: string;
  taskType?: string;
  subagentType?: string;
  description?: string;
  parentTaskId?: string;
};

/** LOCAL-018: one line of a sub-agent's mini log. */
export type TaskLogEntry = {
  /** Tool call id (tool entries) or a running number (text entries). */
  id: string;
  type: "tool" | "text";
  name?: string;
  detail?: string;
  /** Tool entries: undefined while running, then ok / failed. */
  ok?: boolean;
  error?: string;
  text?: string;
  at: number;
  /** 0.5.8.9020: Edit/Write/MultiEdit entries — the file and +/- line counts. */
  filePath?: string;
  added?: number;
  removed?: number;
  created?: boolean;
};

/** What R sends per entry of a `log` event. */
export type TaskLogWireEntry = {
  id: string;
  type: "tool" | "result";
  name?: string;
  detail?: string;
  ok?: boolean;
  path?: string;
  added?: number;
  removed?: number;
  created?: boolean;
};

export type TaskMonitorEvent = {
  threadId: string;
  taskId: string;
  kind: string;
  description?: string;
  status?: string;
  toolName?: string;
  summary?: string;
  // Plan 191: task tree and the CLI background snapshot (kind "snapshot").
  taskType?: string;
  parentTaskId?: string;
  ownedBySubagent?: boolean;
  subagentType?: string;
  tasks?: SnapshotTask[];
  // What a running task is doing now (TaskProgress description).
  activity?: string;
  // Plan 198: the Agent tool call that started the task, and forwarded
  // sub-agent text (kind "output", matched by toolUseId).
  toolUseId?: string;
  text?: string;
  // LOCAL-018: kind "log" — the sub-agent's tool calls and their results.
  entries?: TaskLogWireEntry[];
};

export type MonitoredTask = Omit<TaskMonitorEvent, "tasks"> & {
  startedAt: number;
  updatedAt: number;
  stopping: boolean;
  stopError?: string;
  // Plan 198: the sub-agent's latest forwarded text (bounded).
  output?: string;
  outputAt?: number;
  // LOCAL-018: tool calls and text of a sub-agent, oldest first (bounded).
  log?: TaskLogEntry[];
  logSeq?: number;
  // Seen in a CLI background snapshot: leaving a later snapshot ends it.
  inSnapshot?: boolean;
};

export type TaskMonitorState = {
  byThread: Record<string, Record<string, MonitoredTask>>;
  maxRecentTerminal: number;
};

export type ThreadTaskMonitor = {
  active: MonitoredTask[];
  recentTerminal: MonitoredTask[];
};

const TERMINAL = /^(completed|done|stopped|failed|killed|cancelled|canceled|errored|disconnected|ended)$/i;
export const isTaskTerminalStatus = (status?: string) => TERMINAL.test(status ?? "");
const isTerminal = isTaskTerminalStatus;

export function createTaskMonitorState(maxRecentTerminal = 20): TaskMonitorState {
  return { byThread: {}, maxRecentTerminal: Math.max(1, Math.floor(maxRecentTerminal)) };
}

function boundedThread(
  tasks: Record<string, MonitoredTask>,
  maxRecentTerminal: number,
): Record<string, MonitoredTask> {
  const terminal = Object.values(tasks)
    .filter((task) => isTerminal(task.status))
    .sort((a, b) => b.updatedAt - a.updatedAt);
  if (terminal.length <= maxRecentTerminal) return tasks;
  const keep = new Set(terminal.slice(0, maxRecentTerminal).map((task) => task.taskId));
  return Object.fromEntries(Object.entries(tasks).filter(([, task]) =>
    !isTerminal(task.status) || keep.has(task.taskId),
  ));
}

export function reduceTaskMonitorEvent(
  state: TaskMonitorState,
  event: TaskMonitorEvent,
  now = Date.now(),
): TaskMonitorState {
  if (event.kind === "snapshot") return reduceSnapshot(state, event, now);
  if (event.kind === "output") return reduceOutput(state, event, now);
  if (event.kind === "log") return reduceLog(state, event, now);
  if (!event.threadId || !event.taskId) return state;
  const previousThread = state.byThread[event.threadId] ?? {};
  const previous = previousThread[event.taskId];
  const previousTerminal = isTerminal(previous?.status);
  const incomingTerminal = isTerminal(event.status);
  // A finished task stays finished against late progress, but "started" is a
  // new run of the same task: SendMessage continues a stopped sub-agent and a
  // sub-agent woken by its own shell starts again (Plan 191).
  const restarted = previousTerminal && event.kind === "started" && !incomingTerminal;
  const status = restarted
    ? event.status ?? "running"
    : previousTerminal && !incomingTerminal
      ? previous.status
      : event.status ?? previous?.status ?? "running";
  const { tasks: _tasks, entries: _entries, ...fields } = event;
  const task: MonitoredTask = {
    ...(previous ?? fields),
    ...fields,
    status,
    startedAt: restarted ? now : previous?.startedAt ?? now,
    updatedAt: now,
    stopping: incomingTerminal || isTerminal(status) ? false : previous?.stopping ?? false,
    // A progress description is the current step, not the task name.
    description: event.kind === "progress"
      ? previous?.description ?? event.description
      : event.description ?? previous?.description,
    activity: event.kind === "progress"
      ? event.description ?? previous?.activity
      : restarted ? undefined : previous?.activity,
    toolName: event.toolName ?? previous?.toolName,
    summary: restarted ? undefined : event.summary ?? previous?.summary,
    taskType: event.taskType ?? previous?.taskType,
    parentTaskId: event.parentTaskId ?? previous?.parentTaskId,
    ownedBySubagent: event.ownedBySubagent ?? previous?.ownedBySubagent,
    subagentType: event.subagentType ?? previous?.subagentType,
    toolUseId: event.toolUseId ?? previous?.toolUseId,
  };
  delete task.text;
  if (isTerminal(status)) delete task.stopError;
  const nextThread = boundedThread(
    { ...previousThread, [event.taskId]: task },
    state.maxRecentTerminal,
  );
  return { ...state, byThread: { ...state.byThread, [event.threadId]: nextThread } };
}

export const SUBAGENT_OUTPUT_MAX_CHARS = 4000;

// Plan 198: forwarded sub-agent text goes to the task its Agent call started.
// Each forwarded message is one complete assistant turn of the sub-agent, so
// turns are appended (newest last) and the result is bounded.
function reduceOutput(state: TaskMonitorState, event: TaskMonitorEvent, now: number): TaskMonitorState {
  const text = event.text?.trim();
  if (!event.threadId || !event.toolUseId || !text) return state;
  const thread = state.byThread[event.threadId];
  const task = thread && Object.values(thread).find((candidate) => candidate.toolUseId === event.toolUseId);
  if (!task) return state;
  let output = task.output ? `${task.output}\n\n${text}` : text;
  if (output.length > SUBAGENT_OUTPUT_MAX_CHARS) output = `…${output.slice(-(SUBAGENT_OUTPUT_MAX_CHARS - 1))}`;
  const logSeq = (task.logSeq ?? 0) + 1;
  const clipped = text.length > TASK_LOG_TEXT_MAX_CHARS ? `${text.slice(0, TASK_LOG_TEXT_MAX_CHARS - 1)}…` : text;
  const log = boundLog([...(task.log ?? []), { id: `text-${logSeq}`, type: "text", text: clipped, at: now }]);
  return {
    ...state,
    byThread: {
      ...state.byThread,
      [event.threadId]: { ...thread, [task.taskId]: { ...task, output, outputAt: now, log, logSeq } },
    },
  };
}

export const TASK_LOG_MAX_ENTRIES = 80;
export const TASK_LOG_TEXT_MAX_CHARS = 600;
const boundLog = (log: TaskLogEntry[]) =>
  log.length > TASK_LOG_MAX_ENTRIES ? log.slice(-TASK_LOG_MAX_ENTRIES) : log;
const shortText = (value: unknown, max = 160) =>
  typeof value === "string" ? (value.length > max ? `${value.slice(0, max - 1)}…` : value) : undefined;

const count = (value: unknown) => (typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : 0);

// LOCAL-018: the sub-agent's tool calls (and their results) go to the task its
// Agent call started. A result marks its call ok / failed.
function reduceLog(state: TaskMonitorState, event: TaskMonitorEvent, now: number): TaskMonitorState {
  if (!event.threadId || !event.toolUseId || !Array.isArray(event.entries) || !event.entries.length) return state;
  const thread = state.byThread[event.threadId];
  const task = thread && Object.values(thread).find((candidate) => candidate.toolUseId === event.toolUseId);
  if (!task) return state;
  let log = [...(task.log ?? [])];
  let changed = false;
  for (const entry of event.entries) {
    if (!entry || typeof entry.id !== "string" || !entry.id) continue;
    const index = log.findIndex((item) => item.type === "tool" && item.id === entry.id);
    if (entry.type === "tool" && typeof entry.name === "string" && entry.name) {
      if (index >= 0) continue;
      const item: TaskLogEntry = { id: entry.id, type: "tool", name: shortText(entry.name, 80), detail: shortText(entry.detail), at: now };
      if (typeof entry.path === "string" && entry.path && entry.path.length <= 4096) {
        item.filePath = entry.path;
        item.added = count(entry.added);
        item.removed = count(entry.removed);
      }
      log.push(item);
      changed = true;
    } else if (entry.type === "result" && index >= 0) {
      log[index] = { ...log[index], ok: entry.ok !== false, error: entry.ok === false ? shortText(entry.detail) : undefined,
        ...(entry.created === true ? { created: true } : {}) };
      changed = true;
    }
  }
  if (!changed) return state;
  log = boundLog(log);
  return {
    ...state,
    byThread: { ...state.byThread, [event.threadId]: { ...thread, [task.taskId]: { ...task, log } } },
  };
}

// The CLI lists everything still running in the background after each change.
// Listed tasks are created or refreshed; a task that was listed before and is
// missing now has ended (its notification may never come, e.g. after a restart).
// Foreground tasks are never listed, so they are left alone.
function reduceSnapshot(
  state: TaskMonitorState,
  event: TaskMonitorEvent,
  now: number,
): TaskMonitorState {
  if (!event.threadId) return state;
  const listed = new Map((event.tasks ?? [])
    .filter((task) => task && typeof task.taskId === "string" && task.taskId)
    .map((task) => [task.taskId, task]));
  const previousThread = state.byThread[event.threadId] ?? {};
  const nextThread: Record<string, MonitoredTask> = { ...previousThread };
  for (const [taskId, task] of Object.entries(previousThread)) {
    if (task.inSnapshot && !listed.has(taskId) && !isTerminal(task.status)) {
      nextThread[taskId] = { ...task, status: "ended", stopping: false, updatedAt: now };
      delete nextThread[taskId].stopError;
    }
  }
  for (const [taskId, item] of listed) {
    const previous = previousThread[taskId];
    const revive = !previous || isTerminal(previous.status);
    nextThread[taskId] = {
      ...(previous ?? { threadId: event.threadId, taskId, kind: "snapshot", stopping: false }),
      status: revive ? "running" : previous!.status,
      startedAt: previous && !isTerminal(previous.status) ? previous.startedAt : now,
      updatedAt: previous && !revive ? previous.updatedAt : now,
      stopping: revive ? false : previous!.stopping,
      description: previous?.description ?? item.description,
      taskType: previous?.taskType ?? item.taskType,
      toolName: previous?.toolName ?? item.taskType,
      subagentType: previous?.subagentType ?? item.subagentType,
      parentTaskId: previous?.parentTaskId ?? item.parentTaskId,
      inSnapshot: true,
      summary: revive ? undefined : previous?.summary,
    } as MonitoredTask;
  }
  return {
    ...state,
    byThread: {
      ...state.byThread,
      [event.threadId]: boundedThread(nextThread, state.maxRecentTerminal),
    },
  };
}

export function requestTaskStop(
  state: TaskMonitorState,
  threadId: string,
  taskId: string,
  now = Date.now(),
): { state: TaskMonitorState; shouldDispatch: boolean } {
  const task = state.byThread[threadId]?.[taskId];
  if (!task || task.stopping || isTerminal(task.status)) {
    return { state, shouldDispatch: false };
  }
  const next: MonitoredTask = { ...task, stopping: true, updatedAt: now };
  delete next.stopError;
  return {
    state: {
      ...state,
      byThread: {
        ...state.byThread,
        [threadId]: { ...state.byThread[threadId], [taskId]: next },
      },
    },
    shouldDispatch: true,
  };
}

export function failTaskStop(
  state: TaskMonitorState,
  threadId: string,
  taskId: string,
  error: string,
): TaskMonitorState {
  const task = state.byThread[threadId]?.[taskId];
  if (!task || isTerminal(task.status)) return state;
  return {
    ...state,
    byThread: {
      ...state.byThread,
      [threadId]: {
        ...state.byThread[threadId],
        [taskId]: { ...task, stopping: false, stopError: error },
      },
    },
  };
}

export function selectThreadTaskMonitor(
  state: TaskMonitorState,
  threadId: string,
): ThreadTaskMonitor {
  const tasks = Object.values(state.byThread[threadId] ?? {});
  return {
    active: tasks.filter((task) => !isTerminal(task.status)).sort((a, b) => a.startedAt - b.startedAt),
    recentTerminal: tasks.filter((task) => isTerminal(task.status)).sort((a, b) => b.updatedAt - a.updatedAt),
  };
}

export type AgentGroup = {
  task: MonitoredTask;
  children: MonitoredTask[];
  // The agent itself reported completion but shells it started still run.
  waiting: boolean;
};

export type BackgroundActivity = {
  agents: AgentGroup[];
  shells: MonitoredTask[];
  recent: MonitoredTask[];
  /** 0.5.8.9017: finished tasks kept, before `recent` is cut to the newest 5. */
  recentTotal?: number;
  counts: { agents: number; shells: number; finished: number; failed: number };
  visible: boolean;
};

const JUST_FINISHED_MS = 60_000;
const RECENT_LIMIT = 5;

const isAgent = (task: MonitoredTask) =>
  /agent/i.test(task.taskType ?? "") || (!task.taskType && /agent/i.test(task.toolName ?? ""));

// Plan 191: what the background activity bar and its panel show for a thread.
export function selectBackgroundActivity(
  state: TaskMonitorState,
  threadId: string,
  now = Date.now(),
): BackgroundActivity {
  const tasks = Object.values(state.byThread[threadId] ?? {});
  const byId = new Map(tasks.map((task) => [task.taskId, task]));
  const active = tasks.filter((task) => !isTerminal(task.status))
    .sort((a, b) => a.startedAt - b.startedAt);
  const childrenOf = new Map<string, MonitoredTask[]>();
  const shells: MonitoredTask[] = [];
  const activeAgents: MonitoredTask[] = [];
  for (const task of active) {
    const parent = task.parentTaskId ? byId.get(task.parentTaskId) : undefined;
    if (parent && parent.taskId !== task.taskId) {
      const list = childrenOf.get(parent.taskId) ?? [];
      list.push(task);
      childrenOf.set(parent.taskId, list);
    } else if (isAgent(task)) {
      activeAgents.push(task);
    } else {
      shells.push(task);
    }
  }
  const agentIds = new Set(activeAgents.map((task) => task.taskId));
  const waitingAgents = [...childrenOf.keys()]
    .filter((id) => !agentIds.has(id))
    .map((id) => byId.get(id)!)
    .sort((a, b) => a.startedAt - b.startedAt);
  const agents: AgentGroup[] = [...activeAgents, ...waitingAgents]
    .sort((a, b) => a.startedAt - b.startedAt)
    .map((task) => ({
      task,
      children: childrenOf.get(task.taskId) ?? [],
      waiting: isTerminal(task.status),
    }));
  const childCount = [...childrenOf.values()].reduce((sum, list) => sum + list.length, 0);
  const shellCount = shells.length + childCount;
  const waitingIds = new Set(waitingAgents.map((task) => task.taskId));
  const recent = tasks
    .filter((task) => isTerminal(task.status) && !waitingIds.has(task.taskId))
    .sort((a, b) => b.updatedAt - a.updatedAt);
  const justFinished = recent.filter((task) => now - task.updatedAt < JUST_FINISHED_MS);
  const finished = justFinished.length;
  // Plan 202: recent failures colour the activity bar.
  const failed = justFinished.filter((task) => /^(failed|killed|errored)$/i.test(task.status ?? "")).length;
  return {
    agents,
    shells,
    recent: recent.slice(0, RECENT_LIMIT),
    recentTotal: recent.length,
    counts: { agents: agents.length, shells: shellCount, finished, failed },
    visible: agents.length + shellCount + finished > 0,
  };
}

// 0.5.8.9057: an SDK interrupt (the Stop button) makes Claude Code end every
// background sub-agent of the conversation (CLI 2.1.351: "the sweep of background
// subagents when an SDK or IDE client interrupts", system message `agents_killed`);
// shells and Monitors the main conversation started are not part of that sweep.
// Counts the running agents listed in the CLI background snapshot (foreground
// agents end with the reply anyway), nested ones included; agents already being
// stopped are left out.
export function countInterruptEndedAgents(activity: BackgroundActivity | undefined): number {
  if (!activity) return 0;
  const counts = (task: MonitoredTask) =>
    isAgent(task) && task.inSnapshot === true && !task.stopping && !isTerminal(task.status);
  let total = 0;
  for (const group of activity.agents) {
    if (counts(group.task)) total += 1;
    for (const child of group.children) if (counts(child)) total += 1;
  }
  return total;
}
