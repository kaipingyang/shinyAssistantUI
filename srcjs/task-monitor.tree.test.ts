import { describe, expect, it } from "vitest";
import {
  createTaskMonitorState,
  reduceTaskMonitorEvent,
  selectBackgroundActivity,
  selectThreadTaskMonitor,
} from "./task-monitor";

const T = "thread-a";
const ev = (taskId: string, kind: string, extra: Record<string, unknown> = {}) =>
  ({ threadId: T, taskId, kind, ...extra });

describe("Task monitor — Plan 191 tree and snapshot", () => {
  it("revives a stopped sub-agent when it is started again (SendMessage)", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, ev("agent-1", "started", { description: "Prototype A", taskType: "local_agent" }), 100);
    // After a restart the CLI reports the agent as stopped ...
    s = reduceTaskMonitorEvent(s, ev("agent-1", "notification", { status: "stopped" }), 200);
    // ... and SendMessage starts it again.
    s = reduceTaskMonitorEvent(s, ev("agent-1", "started", { description: "Prototype A", taskType: "local_agent" }), 300);
    const active = selectThreadTaskMonitor(s, T).active;
    expect(active.map((t) => t.taskId)).toEqual(["agent-1"]);
    expect(active[0]).toMatchObject({ status: "running", startedAt: 300 });
  });

  it("still ignores a late progress event after a terminal status", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, ev("t", "started"), 1);
    s = reduceTaskMonitorEvent(s, ev("t", "notification", { status: "completed" }), 2);
    s = reduceTaskMonitorEvent(s, ev("t", "progress", { status: "running" }), 3);
    expect(selectThreadTaskMonitor(s, T).active).toEqual([]);
  });

  it("creates tasks from a snapshot and ends tasks that leave it", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, ev("", "snapshot", {
      tasks: [
        { taskId: "agent-1", taskType: "local_agent", description: "Prototype B" },
        { taskId: "shell-1", taskType: "local_bash", description: "drive.js", parentTaskId: "agent-1" },
      ],
    }), 10);
    expect(selectThreadTaskMonitor(s, T).active.map((t) => t.taskId)).toEqual(["agent-1", "shell-1"]);
    s = reduceTaskMonitorEvent(s, ev("", "snapshot", {
      tasks: [{ taskId: "shell-1", taskType: "local_bash", parentTaskId: "agent-1" }],
    }), 20);
    const monitor = selectThreadTaskMonitor(s, T);
    expect(monitor.active.map((t) => t.taskId)).toEqual(["shell-1"]);
    expect(monitor.recentTerminal[0]).toMatchObject({ taskId: "agent-1", status: "ended" });
  });

  it("does not end a foreground task that never appeared in a snapshot", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, ev("fg", "started", { taskType: "local_bash" }), 1);
    s = reduceTaskMonitorEvent(s, ev("", "snapshot", { tasks: [] }), 2);
    expect(selectThreadTaskMonitor(s, T).active.map((t) => t.taskId)).toEqual(["fg"]);
  });

  it("groups shells under their sub-agent and keeps a finished agent with running shells", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, ev("agent-1", "started", { taskType: "local_agent", description: "Prototype A" }), 1);
    s = reduceTaskMonitorEvent(s, ev("agent-2", "started", { taskType: "local_agent", description: "Prototype B" }), 2);
    s = reduceTaskMonitorEvent(s, ev("sh-a", "started", { taskType: "local_bash", parentTaskId: "agent-2", ownedBySubagent: true }), 3);
    s = reduceTaskMonitorEvent(s, ev("sh-b", "started", { taskType: "local_bash", parentTaskId: "agent-2", ownedBySubagent: true }), 4);
    s = reduceTaskMonitorEvent(s, ev("sh-main", "started", { taskType: "local_bash", description: "Rerun tests" }), 5);
    // agent-2 is reported completed while it waits for its own shells.
    s = reduceTaskMonitorEvent(s, ev("agent-2", "notification", { status: "completed" }), 6);
    const activity = selectBackgroundActivity(s, T, 10);
    expect(activity.counts).toEqual({ agents: 2, shells: 3, finished: 0, failed: 0 });
    expect(activity.agents.map((g) => [g.task.taskId, g.waiting, g.children.map((c) => c.taskId)])).toEqual([
      ["agent-1", false, []],
      ["agent-2", true, ["sh-a", "sh-b"]],
    ]);
    expect(activity.shells.map((t) => t.taskId)).toEqual(["sh-main"]);
  });

  it("counts tasks that finished in the last minute and lists up to five recent ones", () => {
    let s = createTaskMonitorState();
    for (let i = 0; i < 7; i += 1) {
      s = reduceTaskMonitorEvent(s, ev(`t${i}`, "started", { taskType: "local_bash" }), i);
      s = reduceTaskMonitorEvent(s, ev(`t${i}`, "notification", { status: "completed", summary: `done ${i}` }), 1_000 * i);
    }
    const activity = selectBackgroundActivity(s, T, 6_000 + 59_000);
    expect(activity.recent).toHaveLength(5);
    expect(activity.recent[0].taskId).toBe("t6");
    expect(activity.counts.finished).toBe(1);
    expect(activity.visible).toBe(true);
    expect(selectBackgroundActivity(s, T, 6_000 + 120_000).visible).toBe(false);
  });
});

describe("Task monitor — progress keeps the task name", () => {
  it("stores the progress description as the current activity", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "a", kind: "started", description: "Prototype A" }, 1);
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "a", kind: "progress", description: "Benchmarking DuckDB", toolName: "Bash" }, 2);
    expect(selectThreadTaskMonitor(s, T).active[0]).toMatchObject({
      description: "Prototype A", activity: "Benchmarking DuckDB", toolName: "Bash",
    });
  });
});
