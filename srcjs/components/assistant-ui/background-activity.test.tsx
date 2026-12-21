/** @vitest-environment jsdom */
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BackgroundActivityBar, activityTone, formatElapsed, summarizeActivity, summarizeActivitySegments, activityChips } from "./background-activity";
import { InterruptedTurnNotice } from "./interrupted-turn-notice";
import { createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity } from "@/task-monitor";

afterEach(() => cleanup());

const T = "thread-1";
function sample() {
  let s = createTaskMonitorState();
  const add = (taskId: string, extra: Record<string, unknown>, at: number) => {
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId, kind: "started", ...extra }, at);
  };
  add("agent-a", { taskType: "local_agent", description: "Prototype A: lazy data in teal", subagentType: "general-purpose" }, 0);
  add("agent-b", { taskType: "local_agent", description: "Prototype B: own shell over teal" }, 1_000);
  add("sh-1", { taskType: "local_bash", description: "drive.js current_r1", parentTaskId: "agent-b", ownedBySubagent: true }, 2_000);
  add("sh-2", { taskType: "local_bash", description: "until [ -s out/result.json ]; do sleep 5; done", parentTaskId: "agent-b", ownedBySubagent: true }, 3_000);
  add("sh-main", { taskType: "local_bash", description: "Rerun end-to-end test" }, 4_000);
  s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "agent-b", kind: "notification", status: "completed" }, 5_000);
  s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "agent-a", kind: "progress", toolName: "Bash" }, 6_000);
  return s;
}

describe("BackgroundActivityBar", () => {
  it("summarizes running agents and shells and hides when idle", () => {
    const activity = selectBackgroundActivity(sample(), T, 10_000);
    expect(summarizeActivity(activity)).toBe("2 agents · 3 shells running");
    const empty = selectBackgroundActivity(createTaskMonitorState(), T, 10_000);
    const view = render(<BackgroundActivityBar activity={empty} now={10_000} />);
    expect(view.container.innerHTML).toBe("");
  });

  it("opens a panel above the composer with agents, their shells and main shells", () => {
    const stop = vi.fn();
    const activity = selectBackgroundActivity(sample(), T, 70_000);
    const view = render(<BackgroundActivityBar activity={activity} now={70_000} onStop={stop} />);
    const bar = view.container.querySelector('[data-slot="aui_background_activity"]') as HTMLButtonElement;
    expect(bar.getAttribute("aria-expanded")).toBe("false");
    expect(view.container.querySelector('[data-slot="aui_background_panel"]')).toBeNull();
    act(() => bar.click());
    const panel = view.container.querySelector('[data-slot="aui_background_panel"]')!;
    expect(panel.getAttribute("role")).toBe("dialog");
    const rows = [...panel.querySelectorAll('[data-slot="aui_task_card"]')].map((row) => [
      row.getAttribute("data-task-id"), row.getAttribute("data-task-depth"),
    ]);
    expect(rows).toEqual([["agent-a", "0"], ["agent-b", "0"], ["sh-1", "1"], ["sh-2", "1"], ["sh-main", "0"]]);
    const agentB = panel.querySelector('[data-task-id="agent-b"] [data-slot="aui_task_card"]')!;
    expect(agentB.textContent).toContain("waiting on 2 shells");
    // A waiting agent has no Stop of its own; its shells and running tasks do.
    expect(agentB.querySelector('[data-slot="aui_task_stop"]')).toBeNull();
    const agentA = panel.querySelector('[data-task-id="agent-a"]')!;
    expect(agentA.textContent).toContain("latest: Bash");
    expect(agentA.textContent).toContain("general-purpose");
    const longShell = panel.querySelector('[data-task-id="sh-2"] [title]')!;
    expect(longShell.getAttribute("title")).toContain("until [ -s out/result.json ]");
    act(() => (panel.querySelector('[data-stop-task="sh-main"]') as HTMLButtonElement).click());
    expect(stop).toHaveBeenCalledWith("sh-main");
  });

  it("closes on Escape, on an outside click and on a second click", () => {
    const activity = selectBackgroundActivity(sample(), T, 10_000);
    const view = render(<div><span data-testid="outside">x</span><BackgroundActivityBar activity={activity} now={10_000} /></div>);
    const bar = () => view.container.querySelector('[data-slot="aui_background_activity"]') as HTMLButtonElement;
    const panel = () => view.container.querySelector('[data-slot="aui_background_panel"]');
    act(() => bar().click());
    expect(panel()).not.toBeNull();
    act(() => { fireEvent.keyDown(document, { key: "Escape" }); });
    expect(panel()).toBeNull();
    act(() => bar().click());
    act(() => { fireEvent.pointerDown(view.getByTestId("outside")); });
    expect(panel()).toBeNull();
    act(() => bar().click());
    act(() => bar().click());
    expect(panel()).toBeNull();
  });

  it("lists recently finished tasks with their summary", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "t1", kind: "started", taskType: "local_bash", description: "Replace n_distinct" }, 0);
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "t1", kind: "notification", status: "completed", summary: "Distinct-count query is 4x faster" }, 1_000);
    const activity = selectBackgroundActivity(s, T, 2_000);
    expect(summarizeActivity(activity)).toBe("1 just finished");
    const view = render(<BackgroundActivityBar activity={activity} now={2_000} defaultOpen />);
    // 0.5.8.9017: folded into one line until opened; the summary is in the tooltip.
    expect(view.container.querySelector('[data-slot="aui_task_recent"]')).toBeNull();
    const toggle = view.container.querySelector('[data-slot="aui_task_recent_toggle"]')!;
    expect(toggle.textContent).toBe("1 finished · Show");
    act(() => fireEvent.click(toggle));
    const recent = view.container.querySelector('[data-slot="aui_task_recent"]')!;
    expect(recent.getAttribute("data-task-status")).toBe("completed");
    expect(recent.querySelector('[data-slot="aui_task_title"]')!.getAttribute("title")).toContain("Distinct-count query is 4x faster");
    expect(view.container.textContent).toContain("Nothing is running in the background.");
  });

  it("formats elapsed time", () => {
    expect(formatElapsed(27_400)).toBe("27s");
    expect(formatElapsed(12 * 60_000 + 3_000)).toBe("12m 3s");
    expect(formatElapsed(65 * 60_000)).toBe("1h 5m");
  });
});

describe("InterruptedTurnNotice", () => {
  it("shows when the reply stopped and resumes only on click", () => {
    const resume = vi.fn();
    const dismiss = vi.fn();
    const view = render(
      <InterruptedTurnNotice
        turn={{ messageId: "h-a1", toolName: "Bash", endedAt: "2026-12-04T12:31:06Z" }}
        onResume={resume}
        onDismiss={dismiss}
      />,
    );
    const notice = view.container.querySelector('[data-slot="aui_interrupted_turn"]')!;
    expect(notice.textContent).toContain("stopped");
    expect(notice.textContent).toContain("last step: Bash");
    expect(notice.textContent).toContain("Nothing runs until you choose");
    expect(resume).not.toHaveBeenCalled();
    act(() => (view.container.querySelector('[data-slot="aui_interrupted_turn_resume"]') as HTMLButtonElement).click());
    expect(resume).toHaveBeenCalledTimes(1);
    act(() => (view.container.querySelector('[data-slot="aui_interrupted_turn_dismiss"]') as HTMLButtonElement).click());
    expect(dismiss).toHaveBeenCalledTimes(1);
  });

  it("renders nothing without an interrupted turn", () => {
    const view = render(<InterruptedTurnNotice turn={null} onResume={() => {}} />);
    expect(view.container.innerHTML).toBe("");
  });
});

describe("activity bar tone and popover header (Plan 202)", () => {
  const at = (s: ReturnType<typeof createTaskMonitorState>, ev: Record<string, unknown>, t: number) =>
    reduceTaskMonitorEvent(s, { threadId: T, ...ev } as never, t);

  it("counts recent failures and picks the tone: approval > failed > running > idle", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    s = at(s, { taskId: "sh-2", kind: "started", taskType: "local_bash", description: "b" }, 0);
    s = at(s, { taskId: "sh-2", kind: "notification", status: "failed" }, 500);
    const activity = selectBackgroundActivity(s, T, 1_000);
    expect(activity.counts.failed).toBe(1);
    expect(summarizeActivity(activity)).toContain("1 failed");
    expect(activityTone(activity, 0)).toBe("failed");
    expect(activityTone(activity, 2)).toBe("approval");
    s = at(s, { taskId: "sh-2", kind: "started", taskType: "local_bash", description: "b" }, 2_000);
    expect(activityTone(selectBackgroundActivity(s, T, 2_500), 0)).toBe("running");
    s = at(s, { taskId: "sh-1", kind: "notification", status: "completed" }, 3_000);
    s = at(s, { taskId: "sh-2", kind: "notification", status: "completed" }, 3_000);
    expect(activityTone(selectBackgroundActivity(s, T, 3_500), 0)).toBe("idle");
  });

  it("marks the bar with its tone", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    const view = render(<BackgroundActivityBar activity={selectBackgroundActivity(s, T, 100)} now={100} pendingApprovals={0} />);
    const bar = view.container.querySelector('[data-slot="aui_background_activity"]')!;
    expect(bar.getAttribute("data-tone")).toBe("running");
  });

  it("colours only the failed part red while work still runs (LOCAL-002)", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    s = at(s, { taskId: "sh-2", kind: "started", taskType: "local_bash", description: "b" }, 0);
    s = at(s, { taskId: "sh-3", kind: "started", taskType: "local_bash", description: "c" }, 0);
    s = at(s, { taskId: "sh-2", kind: "notification", status: "failed" }, 500);
    s = at(s, { taskId: "sh-3", kind: "notification", status: "completed" }, 500);
    const activity = selectBackgroundActivity(s, T, 1_000);
    expect(summarizeActivitySegments(activity)).toEqual([
      { kind: "running", text: "1 shell running" },
      { kind: "failed", text: "1 failed" },
      { kind: "finished", text: "1 just finished" },
    ]);
    const view = render(<BackgroundActivityBar activity={activity} now={1_000} pendingApprovals={0} />);
    const bar = view.container.querySelector('[data-slot="aui_background_activity"]')!;
    expect(bar.getAttribute("data-running")).toBe("true");
    const kinds = [...bar.querySelectorAll("[data-segment]")].map((e) => e.getAttribute("data-segment"));
    expect(kinds).toEqual(["running", "failed", "finished"]);
    expect(bar.querySelector('[data-segment="failed"]')!.textContent).toBe("1 failed");
    expect(bar.textContent).toContain("1 shell running · 1 failed · 1 just finished");
  });

  it("shows the approval part in its own segment", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    const view = render(<BackgroundActivityBar activity={selectBackgroundActivity(s, T, 100)} now={100} pendingApprovals={1} />);
    const bar = view.container.querySelector('[data-slot="aui_background_activity"]')!;
    expect(bar.getAttribute("data-tone")).toBe("approval");
    expect(bar.querySelector('[data-segment="approval"]')!.textContent).toBe("waiting for approval");
  });

  it("LOCAL-003: one light chip per state, in order, the dot only in the running chip", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    s = at(s, { taskId: "sh-2", kind: "started", taskType: "local_bash", description: "b" }, 0);
    s = at(s, { taskId: "sh-3", kind: "started", taskType: "local_bash", description: "c" }, 0);
    s = at(s, { taskId: "sh-2", kind: "notification", status: "failed" }, 500);
    s = at(s, { taskId: "sh-3", kind: "notification", status: "completed" }, 500);
    const activity = selectBackgroundActivity(s, T, 1_000);
    expect(activityChips(activity, 1).map((c) => c.kind)).toEqual(["running", "approval", "failed", "finished"]);
    expect(activityChips(activity, 0).map((c) => c.kind)).toEqual(["running", "failed", "finished"]);
    const view = render(<BackgroundActivityBar activity={activity} now={1_000} pendingApprovals={1} />);
    const bar = view.container.querySelector('[data-slot="aui_background_activity"]')!;
    const chips = [...bar.querySelectorAll('[data-slot="aui_activity_chip"]')];
    expect(chips.map((e) => e.getAttribute("data-segment"))).toEqual(["running", "approval", "failed", "finished"]);
    expect(chips.every((e) => e.classList.contains("aui-activity-chip"))).toBe(true);
    const dots = bar.querySelectorAll('[data-slot="aui_background_activity_dot"]');
    expect(dots.length).toBe(1);
    expect(chips[0].contains(dots[0])).toBe(true);
  });

  it("LOCAL-003: a single state is still a chip; no chips without activity", () => {
    let s = createTaskMonitorState();
    s = at(s, { taskId: "sh-1", kind: "started", taskType: "local_bash", description: "a" }, 0);
    s = at(s, { taskId: "sh-1", kind: "notification", status: "completed" }, 100);
    const finished = selectBackgroundActivity(s, T, 200);
    expect(activityChips(finished, 0)).toEqual([{ kind: "finished", text: "1 just finished" }]);
    const view = render(<BackgroundActivityBar activity={finished} now={200} pendingApprovals={0} />);
    const chips = view.container.querySelectorAll('[data-slot="aui_activity_chip"]');
    expect(chips.length).toBe(1);
    expect(view.container.querySelector('[data-slot="aui_background_activity_dot"]')).toBeNull();
    expect(activityChips(selectBackgroundActivity(createTaskMonitorState(), T, 0), 0)).toEqual([]);
  });

  it("puts Open in panel in the popover header, above the scrolling list", () => {
    let s = createTaskMonitorState();
    for (let i = 0; i < 30; i++) s = at(s, { taskId: `sh-${i}`, kind: "started", taskType: "local_bash", description: `job ${i}` }, i);
    const view = render(<BackgroundActivityBar activity={selectBackgroundActivity(s, T, 100)} now={100} defaultOpen onOpenPanel={() => {}} />);
    const panel = view.container.querySelector('[data-slot="aui_background_panel"]')!;
    const header = panel.querySelector('[data-slot="aui_background_panel_header"]')!;
    const list = panel.querySelector('[data-slot="aui_background_panel_list"]')!;
    expect(header.querySelector('[data-slot="aui_background_open_panel"]')).not.toBeNull();
    expect(header.compareDocumentPosition(list) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });
});
