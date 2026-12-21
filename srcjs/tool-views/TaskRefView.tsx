// 0.5.8.9012: TaskStop / TaskOutput / BashOutput / KillShell / Monitor show the task
// they act on. When the task is in the activity store, a link opens the Activity
// tab of the inspector drawer and scrolls to its row.
import type { FC } from "react";
import { useShinyConfig } from "@/shiny-config-context";
import { useInspector } from "@/inspector";
import type { BackgroundActivity, MonitoredTask } from "@/task-monitor";
import type { FieldEntry } from "./types";
import { RawToggleFrame, TaskRefFields } from "./FieldsView";
import { taskIdFromResult } from "./fields";

export function findActivityTask(
  activity: BackgroundActivity | undefined,
  taskId: string | undefined,
): MonitoredTask | undefined {
  if (!activity || !taskId) return undefined;
  for (const group of activity.agents) {
    if (group.task.taskId === taskId) return group.task;
    const child = group.children.find((t) => t.taskId === taskId);
    if (child) return child;
  }
  return activity.shells.find((t) => t.taskId === taskId) ??
    activity.recent.find((t) => t.taskId === taskId);
}

const ROW_SELECTOR = (id: string) =>
  `[data-slot="aui_activity_tab"] [data-task-id="${CSS.escape(id)}"]`;

/** Scroll the Activity tab to a task row once the drawer has rendered it (≤ 20 frames). */
export function revealActivityTask(from: HTMLElement | null, taskId: string) {
  const root = from?.closest(".aui-root") ?? document;
  let frames = 0;
  const step = () => {
    const row = root.querySelector<HTMLElement>(ROW_SELECTOR(taskId));
    if (row) {
      row.scrollIntoView({ block: "nearest" });
      row.setAttribute("data-task-revealed", "true");
      window.setTimeout(() => row.removeAttribute("data-task-revealed"), 2000);
      return;
    }
    if (++frames < 20) window.requestAnimationFrame(step);
  };
  window.requestAnimationFrame(step);
}

export const TaskRefView: FC<{
  taskId?: string; description?: string; command?: string;
  entries: readonly FieldEntry[]; raw: string; result?: unknown;
}> = ({ taskId: argId, description, command, entries, raw, result }) => {
  const { backgroundActivity } = useShinyConfig();
  const inspector = useInspector();
  const taskId = argId ?? (result === undefined ? undefined : taskIdFromResult(result));
  const task = findActivityTask(backgroundActivity?.(Date.now()), taskId);
  const label = task?.description ?? task?.summary;
  return (
    <RawToggleFrame view="task" raw={raw} attrs={{ "data-task-ref": taskId, "data-task-known": task ? "true" : "false" }}>
      <div className="flex flex-col gap-1.5">
        {taskId && (
          <div className="flex flex-wrap items-center gap-2 text-xs">
            <span className="text-muted-foreground font-medium">task</span>
            <span data-slot="aui_task_ref_id" className="font-mono">{taskId}</span>
            {task?.status && (
              <span data-slot="aui_task_ref_status" className="bg-background rounded-full border px-1.5 py-0.5 text-[10px]">
                {task.stopping ? "stopping" : task.status}
              </span>
            )}
            {task && inspector && (
              <button
                type="button"
                data-slot="aui_task_ref_link"
                className="aui-web-link text-[11px]"
                onClick={(event) => {
                  const from = event.currentTarget;
                  inspector.openTab("activity");
                  revealActivityTask(from, task.taskId);
                }}
              >
                Show in Activity
              </button>
            )}
          </div>
        )}
        {label && label !== description && (
          <p className="text-muted-foreground text-xs">{label}</p>
        )}
        <TaskRefFields description={description} command={command} entries={entries} />
      </div>
    </RawToggleFrame>
  );
};
