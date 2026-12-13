/** @vitest-environment jsdom */
// 0.5.8.9017: the activity popover stays compact (one-line titles, at most 3
// shells per agent, Recently finished folded); the drawer keeps the full command.
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BackgroundActivityBar, BackgroundActivityList } from "./components/assistant-ui/background-activity";
import { createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity, type TaskMonitorState } from "./task-monitor";
import { firstItems, isShortened, shortTitle, taskSubtitle } from "./task-log-view";

afterEach(() => cleanup());

const HEREDOC = "python3 - <<'EOF'\nimport json\nprint(json.dumps({'ok': True}))\nEOF";
const T = "thread-1";

describe("shortTitle", () => {
  it("keeps the first line of a heredoc and marks the rest", () => {
    expect(shortTitle(HEREDOC)).toBe("python3 - <<'EOF' …");
    expect(isShortened(HEREDOC)).toBe(true);
  });
  it("skips blank leading lines and collapses whitespace", () => {
    expect(shortTitle("\n\n   cd  /tmp \t&&   ls   ")).toBe("cd /tmp && ls");
  });
  it("joins backslash continuations", () => {
    expect(shortTitle("Rscript -e 'x' \\\n    --vanilla")).toBe("Rscript -e 'x' --vanilla");
  });
  it("cuts a long line with an ellipsis", () => {
    const long = `timeout 3500 bash -c 'until [ -f /home/${"x".repeat(200)} ]; do sleep 5; done'`;
    const title = shortTitle(long, 60);
    expect(title.length).toBe(60);
    expect(title.endsWith("…")).toBe(true);
    expect(title.startsWith("timeout 3500 bash -c")).toBe(true);
  });
  it("leaves a short description alone", () => {
    expect(shortTitle("Print numbered lines")).toBe("Print numbered lines");
    expect(isShortened("Print numbered lines")).toBe(false);
    expect(shortTitle(undefined)).toBe("");
  });
  it("shortens the latest step of an agent the same way", () => {
    const subtitle = taskSubtitle({ toolName: "Bash", activity: `Running ${HEREDOC}` },
      { agent: true, status: "running", elapsed: "10m 20s", label: "Agent" });
    expect(subtitle.latest).toBe("latest: Bash · Running python3 - <<'EOF' …");
  });
  it("firstItems counts what is left", () => {
    expect(firstItems([1, 2, 3, 4, 5], 3)).toEqual({ items: [1, 2, 3], hidden: 2 });
    expect(firstItems([1], 3)).toEqual({ items: [1], hidden: 0 });
  });
});

function busy(): TaskMonitorState {
  let s = createTaskMonitorState();
  const add = (taskId: string, extra: Record<string, unknown>, at: number) => {
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId, kind: "started", ...extra }, at);
  };
  add("ag", { taskType: "local_agent", description: "Performance warning amber", subagentType: "general-purpose" }, 0);
  for (let i = 1; i <= 5; i += 1) {
    add(`c${i}`, { taskType: "local_bash", parentTaskId: "ag", ownedBySubagent: true,
      description: i === 1 ? HEREDOC : `until [ -f /tmp/done-${i} ]; do sleep 5; done` }, i * 1000);
  }
  for (let i = 1; i <= 7; i += 1) {
    add(`f${i}`, { taskType: "local_bash", description: `${HEREDOC}\n# finished ${i}` }, 10_000 + i);
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: `f${i}`, kind: "notification", status: "completed" }, 20_000 + i * 100);
  }
  return s;
}

describe("activity popover", () => {
  it("shows 3 child shells per agent as one-line rows and +N more opens the drawer on the agent", () => {
    const activity = selectBackgroundActivity(busy(), T, 30_000);
    const openTask = vi.fn();
    const view = render(<BackgroundActivityBar activity={activity} now={30_000} defaultOpen onStop={vi.fn()} onOpenTask={openTask} />);
    const panel = view.container.querySelector('[data-slot="aui_background_panel"]')!;
    const children = panel.querySelectorAll('[data-slot="aui_task_card"][data-task-depth="1"]');
    expect(children.length).toBe(3);
    for (const row of children) {
      expect(row.getAttribute("data-task-compact")).toBe("true");
      expect(row.querySelectorAll('[data-slot="aui_task_line"]').length).toBe(1);
      const title = row.querySelector('[data-slot="aui_task_title"]')!;
      expect(title.className).toContain("truncate");
      expect(title.textContent).not.toContain("\n");
      // Status, time and the Stop icon sit on the title's line.
      const line = row.querySelector('[data-slot="aui_task_line"]')!;
      expect(line.querySelector('[data-slot="aui_task_status"]')!.textContent).toMatch(/^running · \d+s$/);
      expect(line.querySelector('[data-slot="aui_task_stop"]')).not.toBeNull();
    }
    const heredoc = panel.querySelector('[data-task-id="c1"] [data-slot="aui_task_title"]')!;
    expect(heredoc.textContent).toBe("python3 - <<'EOF' …");
    expect(heredoc.getAttribute("title")).toBe(HEREDOC);
    const more = panel.querySelector('[data-slot="aui_task_children_more"]') as HTMLButtonElement;
    expect(more.textContent).toBe("+2 more");
    act(() => fireEvent.click(more));
    expect(openTask).toHaveBeenCalledWith("ag");
  });

  it("folds Recently finished into one line, then shows at most 5 one-line rows and Open in panel", () => {
    const activity = selectBackgroundActivity(busy(), T, 30_000);
    const openPanel = vi.fn();
    const view = render(<BackgroundActivityBar activity={activity} now={30_000} defaultOpen onOpenPanel={openPanel} />);
    const panel = view.container.querySelector('[data-slot="aui_background_panel"]')!;
    const toggle = panel.querySelector('[data-slot="aui_task_recent_toggle"]')!;
    expect(toggle.textContent).toBe("7 finished · Show");
    expect(panel.querySelector('[data-slot="aui_task_recent"]')).toBeNull();
    act(() => fireEvent.click(toggle));
    const rows = [...panel.querySelectorAll('[data-slot="aui_task_recent"]')];
    expect(rows.map((row) => row.getAttribute("data-task-id"))).toEqual(["f7", "f6", "f5", "f4", "f3"]);
    for (const row of rows) {
      expect(row.querySelector('[data-slot="aui_task_title"]')!.className).toContain("truncate");
      expect(row.textContent).not.toContain("import json");
    }
    expect(panel.textContent).not.toContain("import json");
    act(() => fireEvent.click(panel.querySelector('[data-slot="aui_task_recent_open_panel"]')!));
    expect(openPanel).toHaveBeenCalledTimes(1);
  });
});

describe("activity drawer", () => {
  it("lists every child and shows the full command, clamped, when a row is opened", () => {
    const activity = selectBackgroundActivity(busy(), T, 30_000);
    const view = render(<BackgroundActivityList activity={activity} now={30_000} onStop={vi.fn()} focus={{ taskId: "c1", seq: 1 }} />);
    expect(view.container.querySelectorAll('[data-slot="aui_task_card"][data-task-depth="1"]').length).toBe(5);
    expect(view.container.querySelectorAll('[data-slot="aui_task_recent"]').length).toBe(5);
    const command = view.container.querySelector('[data-slot="aui_task_command_root"][data-task-id="c1"] [data-slot="aui_task_command"]')!;
    expect(command.textContent).toBe(HEREDOC);
    // 4 lines: no clamp needed.
    expect(command.getAttribute("data-command-clamped")).toBe("false");
  });

  it("clamps a long command to 6 lines with Show all", () => {
    let s = createTaskMonitorState();
    const long = Array.from({ length: 12 }, (_, i) => `echo line-${i}`).join("\n");
    s = reduceTaskMonitorEvent(s, { threadId: T, taskId: "x", kind: "started", taskType: "local_bash", description: long }, 0);
    const view = render(<BackgroundActivityList activity={selectBackgroundActivity(s, T, 1_000)} now={1_000} focus={{ taskId: "x", seq: 1 }} />);
    const command = view.container.querySelector('[data-slot="aui_task_command"]')!;
    expect(command.getAttribute("data-command-clamped")).toBe("true");
    expect(command.className).toContain("line-clamp-6");
    act(() => fireEvent.click(view.container.querySelector('[data-slot="aui_task_command_toggle"]')!));
    expect(command.getAttribute("data-command-clamped")).toBe("false");
  });
});
