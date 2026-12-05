// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { fireEvent, render } from "@testing-library/react";
import {
  createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity, SUBAGENT_OUTPUT_MAX_CHARS,
} from "./task-monitor";
import { BackgroundActivityList } from "./components/assistant-ui/background-activity";

const started = (state = createTaskMonitorState()) => reduceTaskMonitorEvent(state, {
  threadId: "t", taskId: "a1", kind: "started", description: "Write about rivers",
  taskType: "local_agent", toolUseId: "toolu_1",
}, 1000);

describe("sub-agent output (Plan 198)", () => {
  it("appends forwarded text to the task its Agent call started", () => {
    let state = started();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "First turn." }, 2000);
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "  Second turn.  " }, 3000);
    const task = state.byThread.t.a1;
    expect(task.output).toBe("First turn.\n\nSecond turn.");
    expect(task.outputAt).toBe(3000);
    expect(task.description).toBe("Write about rivers");
  });

  it("ignores text without a matching task, thread or content", () => {
    const state = started();
    for (const event of [
      { threadId: "t", taskId: "", kind: "output", toolUseId: "other", text: "x" },
      { threadId: "u", taskId: "", kind: "output", toolUseId: "toolu_1", text: "x" },
      { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "   " },
      { threadId: "t", taskId: "", kind: "output", text: "x" },
    ]) expect(reduceTaskMonitorEvent(state, event)).toBe(state);
  });

  it("keeps only the newest text", () => {
    let state = started();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "a".repeat(5000) });
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "END" });
    const output = state.byThread.t.a1.output!;
    expect(output.length).toBe(SUBAGENT_OUTPUT_MAX_CHARS);
    expect(output.startsWith("…")).toBe(true);
    expect(output.endsWith("END")).toBe(true);
  });

  it("later task events keep the output", () => {
    let state = started();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "Draft" });
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "a1", kind: "progress", description: "Reading" });
    expect(state.byThread.t.a1.output).toBe("Draft");
    expect(state.byThread.t.a1.text).toBeUndefined();
  });

  it("the inspector list offers the output, the popover does not", () => {
    let state = started();
    state = reduceTaskMonitorEvent(state, { threadId: "t", taskId: "", kind: "output", toolUseId: "toolu_1", text: "Rivers carve valleys.\nThey feed seas." }, 1500);
    const activity = selectBackgroundActivity(state, "t", 2000);
    const popover = render(<BackgroundActivityList activity={activity} now={2000} />);
    expect(popover.container.querySelector("[data-slot=aui_task_output_toggle]")).toBeNull();
    popover.unmount();
    const { container } = render(<BackgroundActivityList activity={activity} now={4000} showOutput />);
    const toggle = container.querySelector("[data-slot=aui_task_output_toggle]")!;
    expect(container.querySelector("[data-slot=aui_task_output_preview]")?.textContent).toContain("They feed seas.");
    expect(toggle.textContent).toContain("2s ago");
    fireEvent.click(toggle);
    expect(container.querySelector("[data-slot=aui_task_output]")?.textContent).toBe("Rivers carve valleys.\nThey feed seas.");
    expect(container.querySelector("[data-slot=aui_task_output_preview]")).toBeNull();
  });
});
