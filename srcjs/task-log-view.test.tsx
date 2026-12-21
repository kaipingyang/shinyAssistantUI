// @vitest-environment jsdom
// LOCAL-019: the popover shows the newest log entries / shell lines without a scroll
// box and links to the drawer; the drawer shows the whole log.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, fireEvent, render } from "@testing-library/react";
import {
  latestLogEntries, logEntryStatus, logEntryText, POPOVER_LOG_ENTRIES, POPOVER_SHELL_LINES, shellTailLines, taskSubtitle,
} from "./task-log-view";
import {
  createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity, type TaskLogEntry, type TaskMonitorState,
} from "./task-monitor";
import { createTaskOutputClient, type TaskOutputRequest } from "./task-output";
import { BackgroundActivityList } from "./components/assistant-ui/background-activity";
import { ShinyConfigContext } from "./shiny-config-context";

const tool = (id: string, extra: Partial<TaskLogEntry> = {}): TaskLogEntry => ({ id, type: "tool", name: "Bash", at: 1, ...extra });

describe("trimming helpers", () => {
  it("keeps the newest entries, oldest first, and counts the rest", () => {
    const log = Array.from({ length: 9 }, (_, i) => tool(`c${i}`));
    const tail = latestLogEntries(log);
    expect(tail.items.map((entry) => entry.id)).toEqual(["c4", "c5", "c6", "c7", "c8"]);
    expect(tail.hidden).toBe(4);
    expect(POPOVER_LOG_ENTRIES).toBe(5);
    expect(latestLogEntries(log.slice(0, 3))).toEqual({ items: log.slice(0, 3), hidden: 0 });
    expect(latestLogEntries(undefined)).toEqual({ items: [], hidden: 0 });
  });

  it("keeps the last shell lines and ignores the trailing newline", () => {
    const text = Array.from({ length: 12 }, (_, i) => `line-${i + 1}`).join("\n") + "\n";
    const tail = shellTailLines(text);
    expect(POPOVER_SHELL_LINES).toBe(8);
    expect(tail.items).toEqual(["line-5", "line-6", "line-7", "line-8", "line-9", "line-10", "line-11", "line-12"]);
    expect(tail.hidden).toBe(4);
    expect(shellTailLines("a\r\nb")).toEqual({ items: ["a", "b"], hidden: 0 });
    expect(shellTailLines(undefined)).toEqual({ items: [], hidden: 0 });
  });

  it("names entry states and their one-line text", () => {
    expect(logEntryStatus(tool("a"), false)).toBe("running");
    expect(logEntryStatus(tool("a"), true)).toBe("ended");
    expect(logEntryStatus(tool("a", { ok: true }), false)).toBe("ok");
    expect(logEntryStatus(tool("a", { ok: false }), false)).toBe("failed");
    expect(logEntryText(tool("a", { detail: "ls /x", error: "No such file" }))).toBe("Bash: ls /x\nNo such file");
    expect(logEntryText({ id: "t", type: "text", text: "done", at: 1 })).toBe("done");
  });

  it("puts status and time first and the latest step on its own line", () => {
    const parts = { agent: true, status: "running", elapsed: "1m 30s", label: "Tool views" };
    expect(taskSubtitle({ toolName: "Bash", taskType: "local_agent", activity: "Running tests" }, parts))
      .toEqual({ status: "agent · running · 1m 30s", latest: "latest: Bash · Running tests" });
    expect(taskSubtitle({ toolName: "local_agent", taskType: "local_agent", activity: "Tool views" }, parts))
      .toEqual({ status: "agent · running · 1m 30s" });
    expect(taskSubtitle({ toolName: "Bash" }, { ...parts, agent: false })).toEqual({ status: "shell · running · 1m 30s" });
  });
});

const agentWithLog = (count: number) => {
  let state: TaskMonitorState = reduceTaskMonitorEvent(createTaskMonitorState(), {
    threadId: "t", taskId: "a1", kind: "started", description: "A very long agent title ".repeat(6),
    taskType: "local_agent", toolUseId: "toolu_agent",
  }, 1000);
  for (let i = 0; i < count; i++) {
    state = reduceTaskMonitorEvent(state, {
      threadId: "t", taskId: "", kind: "log", toolUseId: "toolu_agent",
      entries: [{ id: `c${i}`, type: "tool", name: i % 2 ? "Read" : "Bash", detail: `command-${i} ${"x".repeat(80)}` }],
    }, 2000);
  }
  state = reduceTaskMonitorEvent(state, {
    threadId: "t", taskId: "", kind: "log", toolUseId: "toolu_agent", entries: [{ id: "c1", type: "result", ok: false, detail: "boom" }],
  }, 2000);
  return state;
};

describe("popover vs drawer log", () => {
  afterEach(() => vi.useRealTimers());

  it("the popover shows the newest 5 entries, clamped, without a scroll box, and links to the drawer", () => {
    const onOpenTask = vi.fn();
    const activity = selectBackgroundActivity(agentWithLog(9), "t", 3000);
    const { container } = render(<BackgroundActivityList activity={activity} now={3000} variant="popover" onOpenTask={onOpenTask} />);
    fireEvent.click(container.querySelector("[data-slot=aui_task_expand][data-task-id=a1]")!);
    const log = container.querySelector("[data-slot=aui_task_log]")!;
    expect(log.className).not.toMatch(/overflow|max-h/);
    const entries = [...log.querySelectorAll("[data-slot=aui_task_log_entry]")];
    expect(entries).toHaveLength(5);
    expect(entries[4].textContent).toContain("command-8");
    expect(entries.every((entry) => /line-clamp-2/.test(entry.className + (entry.querySelector(".aui-task-log-entry")?.className ?? "")))).toBe(true);
    expect(entries.some((entry) => /\btruncate\b/.test(entry.innerHTML))).toBe(false);
    expect(container.querySelector("[data-slot=aui_task_log_more]")?.textContent).toContain("4 earlier entries");
    fireEvent.click(container.querySelector("[data-slot=aui_task_open_panel][data-task-id=a1]")!);
    expect(onOpenTask).toHaveBeenCalledWith("a1");
  });

  it("the drawer shows the whole log with kind tiles; failed entries in red; click expands", () => {
    const activity = selectBackgroundActivity(agentWithLog(9), "t", 3000);
    const { container } = render(<BackgroundActivityList activity={activity} now={3000} focus={{ taskId: "a1", seq: 1 }} />);
    // focus opens the row without a click.
    const entries = [...container.querySelectorAll("[data-slot=aui_task_log] [data-slot=aui_task_log_entry]")];
    expect(entries).toHaveLength(9);
    expect(container.querySelector("[data-slot=aui_task_open_panel]")).toBeNull();
    expect(entries.every((entry) => entry.querySelector("[data-slot=aui_tool_tile]"))).toBe(true);
    const failed = entries.find((entry) => entry.getAttribute("data-entry-status") === "failed")!;
    expect(failed.className).toContain("text-destructive");
    expect(failed.querySelector("[data-slot=aui_tool_tile]")?.getAttribute("data-tool-kind")).toBe("file");
    const clamp = () => failed.querySelector(".aui-task-log-entry")!.className;
    expect(clamp()).toContain("line-clamp-2");
    fireEvent.click(failed);
    expect(failed.getAttribute("data-entry-expanded")).toBe("true");
    expect(clamp()).not.toContain("line-clamp-2");
  });

  it("a new focus request opens another row", () => {
    const activity = selectBackgroundActivity(agentWithLog(2), "t", 3000);
    const view = render(<BackgroundActivityList activity={activity} now={3000} focus={null} />);
    expect(view.container.querySelector("[data-slot=aui_task_log]")).toBeNull();
    view.rerender(<BackgroundActivityList activity={activity} now={3000} focus={{ taskId: "a1", seq: 2 }} />);
    expect(view.container.querySelector("[data-slot=aui_task_card][data-task-id=a1]")?.getAttribute("data-task-open")).toBe("true");
  });

  it("the row title clamps to 2 lines with the full title in a tooltip; status keeps its own line", () => {
    let state = agentWithLog(1);
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "a1", kind: "progress", description: "Running tests", lastToolName: "Bash" } as never, 2500);
    const activity = selectBackgroundActivity(state, "t", 3000);
    const { container } = render(<BackgroundActivityList activity={activity} now={91_000} />);
    const title = container.querySelector("[data-slot=aui_task_title]")!;
    expect(title.className).toContain("line-clamp-2");
    expect(title.getAttribute("title")).toContain("A very long agent title");
    expect(container.querySelector("[data-slot=aui_task_status]")?.textContent).toMatch(/^agent · running · 1m 30s$/);
  });

  it("an entry that did not change is not re-rendered by a new log event", () => {
    const state = agentWithLog(3);
    const activity = selectBackgroundActivity(state, "t", 3000);
    const view = render(<BackgroundActivityList activity={activity} now={3000} focus={{ taskId: "a1", seq: 1 }} />);
    const firstBefore = view.container.querySelector("[data-slot=aui_task_log_entry]")!;
    const next = reduceTaskMonitorEvent(state, {
      threadId: "t", taskId: "", kind: "log", toolUseId: "toolu_agent", entries: [{ id: "c9", type: "tool", name: "Grep", detail: "x" }],
    }, 2500);
    view.rerender(<BackgroundActivityList activity={selectBackgroundActivity(next, "t", 3000)} now={3000} focus={{ taskId: "a1", seq: 1 }} />);
    expect(next.byThread.t.a1.log![0]).toBe(state.byThread.t.a1.log![0]);
    expect(view.container.querySelector("[data-slot=aui_task_log_entry]")).toBe(firstBefore);
    expect(view.container.querySelectorAll("[data-slot=aui_task_log_entry]")).toHaveLength(4);
  });

  it("the popover shows the last 8 shell lines without a scroll box; the drawer keeps its own scroll", async () => {
    vi.useFakeTimers();
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request));
    const state = reduceTaskMonitorEvent(createTaskMonitorState(), {
      threadId: "t", taskId: "bsh1", kind: "started", description: "Print lines", taskType: "local_bash", toolUseId: "toolu_shell",
    }, 1000);
    const activity = selectBackgroundActivity(state, "t", 3000);
    const text = Array.from({ length: 12 }, (_, i) => `shell-line-${i + 1}`).join("\n");
    const renderView = (variant: "popover" | "panel") => render(
      <ShinyConfigContext.Provider value={{ taskOutput: { client, threadId: "t" } } as never}>
        <BackgroundActivityList activity={activity} now={3000} variant={variant} onOpenTask={() => {}} />
      </ShinyConfigContext.Provider>,
    );
    const popover = renderView("popover");
    fireEvent.click(popover.container.querySelector("[data-slot=aui_task_expand]")!);
    await act(async () => { client.accept({ requestId: sent[0].requestId, ok: true, text, size: 1, mtime: 1, truncated: false }); });
    const pre = popover.container.querySelector("[data-slot=aui_task_shell_output]")!;
    expect(pre.textContent!.split("\n")).toHaveLength(8);
    expect(pre.textContent).toContain("shell-line-12");
    expect(pre.textContent).not.toContain("shell-line-4\n");
    expect(pre.className).not.toMatch(/overflow-y-auto|max-h/);
    expect(popover.container.querySelector("[data-slot=aui_task_open_panel]")).not.toBeNull();
    popover.unmount();
    const panel = renderView("panel");
    fireEvent.click(panel.container.querySelector("[data-slot=aui_task_expand]")!);
    await act(async () => { client.accept({ requestId: sent[sent.length - 1].requestId, ok: true, text, size: 2, mtime: 2, truncated: false }); });
    const full = panel.container.querySelector("[data-slot=aui_task_shell_output]")!;
    expect(full.textContent).toContain("shell-line-1\n");
    expect(full.className).toContain("overflow-y-auto");
    expect(panel.container.querySelector("[data-slot=aui_task_open_panel]")).toBeNull();
  });
});
