/** @vitest-environment jsdom */
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { useContext } from "react";
import {
  StopConfirmContext,
  StopConfirmProvider,
  stopConfirmMessage,
} from "./stop-confirm";
import {
  countInterruptEndedAgents,
  createTaskMonitorState,
  reduceTaskMonitorEvent,
  selectBackgroundActivity,
  type TaskMonitorEvent,
} from "@/task-monitor";

afterEach(() => cleanup());

const T = "thread-1";

function build(events: Array<Partial<TaskMonitorEvent> & { kind: string }>) {
  let s = createTaskMonitorState();
  let at = 0;
  for (const event of events) {
    at += 1_000;
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "", ...event } as TaskMonitorEvent, at);
  }
  return s;
}

const snapshot = (...tasks: Array<{ taskId: string; taskType: string; parentTaskId?: string }>) =>
  ({ kind: "snapshot", tasks });

describe("countInterruptEndedAgents", () => {
  it("counts running background agents (listed in the CLI snapshot), nested ones included", () => {
    const s = build([
      { taskId: "a1", kind: "started", taskType: "local_agent" },
      { taskId: "a2", kind: "started", taskType: "remote_agent" },
      { taskId: "a3", kind: "started", taskType: "local_agent", parentTaskId: "a1" },
      snapshot(
        { taskId: "a1", taskType: "local_agent" },
        { taskId: "a2", taskType: "remote_agent" },
        { taskId: "a3", taskType: "local_agent", parentTaskId: "a1" },
      ),
    ]);
    expect(countInterruptEndedAgents(selectBackgroundActivity(s, T, 10_000))).toBe(3);
  });

  it("ignores shells, Monitors, foreground agents, finished and stopping agents", () => {
    let s = build([
      { taskId: "fg", kind: "started", taskType: "local_agent" },
      { taskId: "sh", kind: "started", taskType: "local_bash" },
      { taskId: "mon", kind: "started", taskType: "monitor" },
      { taskId: "done", kind: "started", taskType: "local_agent" },
      { taskId: "stopping", kind: "started", taskType: "local_agent" },
      snapshot(
        { taskId: "sh", taskType: "local_bash" },
        { taskId: "mon", taskType: "monitor" },
        { taskId: "done", taskType: "local_agent" },
        { taskId: "stopping", taskType: "local_agent" },
      ),
      { taskId: "done", kind: "notification", status: "completed" },
    ]);
    const task = s.byThread[T].stopping;
    s = { ...s, byThread: { ...s.byThread, [T]: { ...s.byThread[T], stopping: { ...task, stopping: true } } } };
    expect(countInterruptEndedAgents(selectBackgroundActivity(s, T, 10_000))).toBe(0);
    expect(countInterruptEndedAgents(undefined)).toBe(0);
  });
});

describe("stopConfirmMessage", () => {
  it("words the count", () => {
    expect(stopConfirmMessage(1)).toBe("Stopping will also end 1 background agent. Stop anyway?");
    expect(stopConfirmMessage(3)).toBe("Stopping will also end 3 background agents. Stop anyway?");
  });
});

function Probe({ onResult }: { onResult: (opened: boolean) => void }) {
  const gate = useContext(StopConfirmContext)!;
  return (
    <button type="button" data-testid="stop" onClick={() => onResult(gate.confirmStop())}>
      Stop
    </button>
  );
}

const withAgents = (n: number) => {
  const events: Array<Partial<TaskMonitorEvent> & { kind: string }> = [];
  const listed = [];
  for (let i = 0; i < n; i += 1) {
    events.push({ taskId: `a${i}`, kind: "started", taskType: "local_agent" });
    listed.push({ taskId: `a${i}`, taskType: "local_agent" });
  }
  events.push(snapshot(...listed));
  const s = build(events);
  return (now: number) => selectBackgroundActivity(s, T, now);
};

describe("StopConfirmProvider", () => {
  it("stops at once when no background agent runs", () => {
    const cancel = vi.fn();
    const results: boolean[] = [];
    const view = render(
      <StopConfirmProvider cancel={cancel} getActivity={withAgents(0)}>
        <Probe onResult={(r) => results.push(r)} />
      </StopConfirmProvider>,
    );
    act(() => fireEvent.click(view.getByTestId("stop")));
    expect(results).toEqual([false]);
    expect(cancel).not.toHaveBeenCalled();
    expect(document.querySelector('[data-slot="aui_stop_confirm"]')).toBeNull();
  });

  it("asks first when background agents run; Stop confirms, Cancel and Esc keep the reply", () => {
    const cancel = vi.fn();
    const results: boolean[] = [];
    const view = render(
      <StopConfirmProvider cancel={cancel} getActivity={withAgents(2)}>
        <Probe onResult={(r) => results.push(r)} />
      </StopConfirmProvider>,
    );
    act(() => fireEvent.click(view.getByTestId("stop")));
    expect(results).toEqual([true]);
    let dialog = document.querySelector('[data-slot="aui_stop_confirm"]')!;
    expect(dialog).not.toBeNull();
    expect(dialog.textContent).toContain("Stopping will also end 2 background agents. Stop anyway?");
    expect(dialog.getAttribute("data-agent-count")).toBe("2");

    act(() => fireEvent.click(dialog.querySelector("[data-stop-cancel]")!));
    expect(cancel).not.toHaveBeenCalled();

    act(() => fireEvent.click(view.getByTestId("stop")));
    dialog = document.querySelector('[data-slot="aui_stop_confirm"]')!;
    act(() => fireEvent.keyDown(dialog, { key: "Escape" }));
    expect(cancel).not.toHaveBeenCalled();

    act(() => fireEvent.click(view.getByTestId("stop")));
    dialog = document.querySelector('[data-slot="aui_stop_confirm"]')!;
    act(() => fireEvent.click(dialog.querySelector("[data-stop-confirm]")!));
    expect(cancel).toHaveBeenCalledTimes(1);
  });
});
