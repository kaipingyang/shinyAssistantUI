// @vitest-environment jsdom
// LOCAL-018: agent mini log and live shell output in the activity rows.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, fireEvent, render } from "@testing-library/react";
import {
  createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity, TASK_LOG_MAX_ENTRIES,
  type TaskMonitorState,
} from "./task-monitor";
import { createTaskOutputClient, type TaskOutputRequest } from "./task-output";
import { BackgroundActivityList } from "./components/assistant-ui/background-activity";
import { ShinyConfigContext } from "./shiny-config-context";

const agentStarted = (state = createTaskMonitorState()) => reduceTaskMonitorEvent(state, {
  threadId: "t", taskId: "a1", kind: "started", description: "tiny probe",
  taskType: "local_agent", toolUseId: "toolu_agent",
}, 1000);
const shellStarted = (state = createTaskMonitorState()) => reduceTaskMonitorEvent(state, {
  threadId: "t", taskId: "bsh1", kind: "started", description: "Print lines",
  taskType: "local_bash", toolUseId: "toolu_shell",
}, 1000);
const log = (state: TaskMonitorState, entries: unknown[], toolUseId = "toolu_agent") =>
  reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "log", toolUseId, entries: entries as never }, 2000);

describe("agent mini log (task monitor)", () => {
  it("records tool calls and marks them by their results", () => {
    let state = agentStarted();
    state = log(state, [{ id: "b1", type: "tool", name: "Bash", detail: "echo agent-probe" }]);
    state = log(state, [{ id: "b1", type: "result", ok: true }]);
    state = log(state, [{ id: "b2", type: "tool", name: "Bash", detail: "ls /x" }]);
    state = log(state, [{ id: "b2", type: "result", ok: false, detail: "Exit code 2: no such dir" }]);
    expect(state.byThread.t.a1.log!.map(({ id, type, name, ok, error }) => ({ id, type, name, ok, error }))).toEqual([
      { id: "b1", type: "tool", name: "Bash", ok: true, error: undefined },
      { id: "b2", type: "tool", name: "Bash", ok: false, error: "Exit code 2: no such dir" },
    ]);
  });

  it("interleaves forwarded text and keeps the log after later events", () => {
    let state = agentStarted();
    state = log(state, [{ id: "b1", type: "tool", name: "Read", detail: "/a.R" }]);
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_agent", text: "DONE" });
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "a1", kind: "progress", description: "Running" });
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "a1", kind: "notification", status: "completed" });
    const entries = state.byThread.t.a1.log!;
    expect(entries.map((entry) => entry.type)).toEqual(["tool", "text"]);
    expect(entries[1].text).toBe("DONE");
    expect(state.byThread.t.a1.output).toBe("DONE");
  });

  it("ignores unknown calls, duplicates, results without a call and bad entries", () => {
    const state = agentStarted();
    expect(log(state, [{ id: "x", type: "tool", name: "Bash" }], "other")).toBe(state);
    expect(log(state, [{ id: "x", type: "result", ok: true }])).toBe(state);
    expect(log(state, [{ type: "tool", name: "Bash" }, null, { id: "y", type: "tool" }])).toBe(state);
    expect(log(state, [])).toBe(state);
    const once = log(state, [{ id: "b1", type: "tool", name: "Bash" }]);
    expect(log(once, [{ id: "b1", type: "tool", name: "Bash" }])).toBe(once);
  });

  it("keeps the newest entries only", () => {
    let state = agentStarted();
    for (let i = 0; i < TASK_LOG_MAX_ENTRIES + 10; i++) state = log(state, [{ id: `c${i}`, type: "tool", name: "Bash" }]);
    const entries = state.byThread.t.a1.log!;
    expect(entries).toHaveLength(TASK_LOG_MAX_ENTRIES);
    expect(entries[entries.length - 1].id).toBe(`c${TASK_LOG_MAX_ENTRIES + 9}`);
  });
});

describe("task output client", () => {
  it("matches replies by requestId and passes the known size", async () => {
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request));
    const first = client.request("t", "bsh1");
    const second = client.request("t", "bsh1", { size: 10, mtime: 5 });
    expect(sent[1]).toMatchObject({ version: 1, threadId: "t", taskId: "bsh1", knownSize: 10, knownMtime: 5 });
    expect(sent[0].knownSize).toBeUndefined();
    client.accept({ requestId: sent[1].requestId, ok: true, unchanged: true, size: 10, mtime: 5 });
    client.accept({ requestId: sent[0].requestId, ok: true, text: "hello", size: 6, mtime: 5, truncated: false });
    client.accept({ requestId: "stray", ok: true, text: "x", size: 1, mtime: 1 });
    await expect(second).resolves.toEqual({ ok: true, unchanged: true, size: 10, mtime: 5 });
    await expect(first).resolves.toEqual({ ok: true, text: "hello", size: 6, mtime: 5, truncated: false });
    expect(client.pendingCount()).toBe(0);
  });

  it("reports errors, timeouts and send failures", async () => {
    vi.useFakeTimers();
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request), 100);
    const missing = client.request("t", "bsh1");
    client.accept({ requestId: sent[0].requestId, ok: false, error: "not_found" });
    await expect(missing).resolves.toEqual({ ok: false, error: "not_found" });
    const slow = client.request("t", "bsh1");
    vi.advanceTimersByTime(150);
    await expect(slow).resolves.toEqual({ ok: false, error: "timeout" });
    vi.useRealTimers();
    const broken = createTaskOutputClient(() => { throw new Error("no shiny"); });
    await expect(broken.request("t", "x")).resolves.toEqual({ ok: false, error: "send_failed" });
  });
});

describe("activity rows (LOCAL-018)", () => {
  afterEach(() => vi.useRealTimers());

  it("an agent row opens its mini log in the popover too", () => {
    let state = agentStarted();
    state = log(state, [{ id: "b1", type: "tool", name: "Bash", detail: "echo agent-probe" }]);
    state = log(state, [{ id: "b1", type: "result", ok: true }]);
    state = log(state, [{ id: "b2", type: "tool", name: "Bash", detail: "ls /x" }]);
    state = log(state, [{ id: "b2", type: "result", ok: false, detail: "Exit code 2: missing" }]);
    state = log(state, [{ id: "b3", type: "tool", name: "Grep", detail: "TODO" }]);
    const activity = selectBackgroundActivity(state, "t", 3000);
    const { container } = render(<BackgroundActivityList activity={activity} now={3000} />);
    expect(container.querySelector("[data-slot=aui_task_log]")).toBeNull();
    const toggle = container.querySelector("[data-slot=aui_task_expand][data-task-id=a1]")!;
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(toggle);
    const entries = [...container.querySelectorAll("[data-slot=aui_task_log_entry]")];
    expect(entries.map((entry) => entry.getAttribute("data-entry-status"))).toEqual(["ok", "failed", "running"]);
    expect(entries[0].textContent).toContain("echo agent-probe");
    expect(container.querySelector("[data-slot=aui_task_log_error]")?.textContent).toBe("Exit code 2: missing");
  });

  it("the drawer hides the text preview while the log is open", () => {
    let state = agentStarted();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_agent", text: "Working on it" });
    const activity = selectBackgroundActivity(state, "t", 3000);
    const { container } = render(<BackgroundActivityList activity={activity} now={3000} showOutput />);
    expect(container.querySelector("[data-slot=aui_task_output_root]")).not.toBeNull();
    fireEvent.click(container.querySelector("[data-slot=aui_task_expand]")!);
    expect(container.querySelector("[data-slot=aui_task_output_root]")).toBeNull();
    expect(container.querySelector("[data-slot=aui_task_log]")?.textContent).toContain("Working on it");
  });

  it("shells offer output only when R can read it", () => {
    const activity = selectBackgroundActivity(shellStarted(), "t", 3000);
    const plain = render(<BackgroundActivityList activity={activity} now={3000} />);
    expect(plain.container.querySelector("[data-slot=aui_task_expand]")).toBeNull();
  });

  it("an open shell row polls its output tail and stops when closed", async () => {
    vi.useFakeTimers();
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request));
    const activity = selectBackgroundActivity(shellStarted(), "t", 3000);
    const { container } = render(
      <ShinyConfigContext.Provider value={{ taskOutput: { client, threadId: "t" } } as never}>
        <BackgroundActivityList activity={activity} now={3000} />
      </ShinyConfigContext.Provider>,
    );
    const toggle = container.querySelector("[data-slot=aui_task_expand][data-task-id=bsh1]")!;
    expect(sent).toHaveLength(0);
    fireEvent.click(toggle);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({ threadId: "t", taskId: "bsh1" });
    expect(container.querySelector("[data-slot=aui_task_shell_output_note]")?.textContent).toBe("Loading output…");
    await act(async () => {
      client.accept({ requestId: sent[0].requestId, ok: true, text: "shell-line-1\nshell-line-2", size: 26, mtime: 7, truncated: false });
    });
    expect(container.querySelector("[data-slot=aui_task_shell_output]")?.textContent).toBe("shell-line-1\nshell-line-2");
    await act(async () => { vi.advanceTimersByTime(1600); });
    expect(sent).toHaveLength(2);
    expect(sent[1]).toMatchObject({ knownSize: 26, knownMtime: 7 });
    await act(async () => { client.accept({ requestId: sent[1].requestId, ok: true, unchanged: true, size: 26, mtime: 7 }); });
    expect(container.querySelector("[data-slot=aui_task_shell_output]")?.textContent).toBe("shell-line-1\nshell-line-2");
    fireEvent.click(toggle);
    await act(async () => { vi.advanceTimersByTime(5000); });
    expect(sent).toHaveLength(2);
  });

  it("a finished shell is read once", async () => {
    vi.useFakeTimers();
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request));
    let state = shellStarted();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "bsh1", kind: "notification", status: "completed" }, 2000);
    const activity = selectBackgroundActivity(state, "t", 3000);
    const { container } = render(
      <ShinyConfigContext.Provider value={{ taskOutput: { client, threadId: "t" } } as never}>
        <BackgroundActivityList activity={activity} now={3000} />
      </ShinyConfigContext.Provider>,
    );
    fireEvent.click(container.querySelector("[data-slot=aui_task_recent] [data-slot=aui_task_expand]")!);
    await act(async () => {
      client.accept({ requestId: sent[0].requestId, ok: true, text: "done\n[exited with code 0]", size: 30, mtime: 9, truncated: false });
    });
    await act(async () => { vi.advanceTimersByTime(6000); });
    expect(sent).toHaveLength(1);
    expect(container.querySelector("[data-slot=aui_task_shell_output]")?.textContent).toContain("[exited with code 0]");
  });

  it("missing output shows a note and keeps polling; an unknown task stops", async () => {
    vi.useFakeTimers();
    const sent: TaskOutputRequest[] = [];
    const client = createTaskOutputClient((request) => sent.push(request));
    const activity = selectBackgroundActivity(shellStarted(), "t", 3000);
    const { container } = render(
      <ShinyConfigContext.Provider value={{ taskOutput: { client, threadId: "t" } } as never}>
        <BackgroundActivityList activity={activity} now={3000} />
      </ShinyConfigContext.Provider>,
    );
    fireEvent.click(container.querySelector("[data-slot=aui_task_expand]")!);
    await act(async () => { client.accept({ requestId: sent[0].requestId, ok: false, error: "not_found" }); });
    expect(container.querySelector("[data-slot=aui_task_shell_output_note]")?.textContent).toBe("No output yet.");
    await act(async () => { vi.advanceTimersByTime(1600); });
    expect(sent).toHaveLength(2);
    await act(async () => { client.accept({ requestId: sent[1].requestId, ok: false, error: "unknown_task" }); });
    await act(async () => { vi.advanceTimersByTime(6000); });
    expect(sent).toHaveLength(2);
    expect(container.querySelector("[data-slot=aui_task_shell_output_note]")?.textContent)
      .toBe("Output is not available for this shell.");
  });
});

describe("open rows survive the move to Recently finished", () => {
  it("an agent that finishes while its log is open stays open", () => {
    let state = agentStarted();
    state = log(state, [{ id: "b1", type: "tool", name: "Bash", detail: "echo hi" }]);
    const view = render(<BackgroundActivityList activity={selectBackgroundActivity(state, "t", 3000)} now={3000} />);
    fireEvent.click(view.container.querySelector("[data-slot=aui_task_expand][data-task-id=a1]")!);
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "a1", kind: "notification", status: "completed" }, 4000);
    view.rerender(<BackgroundActivityList activity={selectBackgroundActivity(state, "t", 5000)} now={5000} />);
    expect(view.container.querySelector("[data-slot=aui_task_recent][data-task-id=a1]")?.getAttribute("data-task-open")).toBe("true");
    expect(view.container.querySelector("[data-slot=aui_task_recent] [data-slot=aui_task_log]")?.textContent).toContain("echo hi");
  });
});
