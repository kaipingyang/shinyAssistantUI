// 0.5.9.9008: approval dock above the composer. It shows one waiting permission
// request at a time, drawn with the same tool card (Approve / Deny / options work
// exactly as in the list), headed "1 / N · <agent>". The list keeps a one-line row
// for each waiting request (ApprovalDockRoleContext "list"), so the list's height
// does not change when a request is answered. It never takes focus by itself.
import { useMemo, type FC } from "react";
import { useAuiState, type ToolCallMessagePartComponent } from "@assistant-ui/react";
import { renderToolPart } from "@/tool-ui/registry";
import { ApprovalDockRoleContext } from "@/approval-dock-context";
import {
  dockItems, dockPosition, EMPTY_DOCK_BATCH, nextDockBatch, type DockBatch,
} from "@/approval-dock";
import { useShinyConfig } from "@/shiny-config-context";

const noop = () => undefined;

// The answered count of each thread's current run of approvals. Kept outside the
// component: the thread view can remount (history reload) while requests wait.
const batches = new Map<string, DockBatch>();
function rememberBatch(threadId: string, batch: DockBatch): DockBatch {
  if (batch === EMPTY_DOCK_BATCH) {
    batches.delete(threadId);
    return batch;
  }
  batches.delete(threadId);
  batches.set(threadId, batch);
  while (batches.size > 32) batches.delete(batches.keys().next().value as string);
  return batch;
}
export function _clearDockBatchesForTests() {
  batches.clear();
}
const REQUIRES_ACTION = { type: "requires-action", reason: "tool-calls" } as const;

export const ApprovalDock: FC<{ Fallback: ToolCallMessagePartComponent }> = ({ Fallback }) => {
  // The same array while typing: dockItems is cached per array.
  const messages = useAuiState((s) => s.thread.messages);
  const { approvalQueue, currentThreadId } = useShinyConfig();
  const items = dockItems(messages as readonly unknown[]);
  const queue = approvalQueue ?? [];
  const pendingIds = useMemo(() => items.map((item) => item.toolCallId), [items]);
  const batch = rememberBatch(currentThreadId ?? "", nextDockBatch(
    batches.get(currentThreadId ?? "") ?? EMPTY_DOCK_BATCH, pendingIds, queue,
  ));
  if (!items.length) return null;
  const head = items[0];
  const { position, total } = dockPosition(batch, pendingIds, queue);
  const props = { ...head.part, status: REQUIRES_ACTION, addResult: noop, resume: noop };
  return (
    <section
      data-slot="aui_approval_dock"
      aria-label="Approval requests"
      data-approval-position={position}
      data-approval-total={total}
      className="aui-approval-dock bg-background border-border flex max-h-[45vh] flex-col gap-1 overflow-auto rounded-lg border px-3 py-2 shadow-sm"
    >
      <p
        data-slot="aui_approval_dock_header"
        className="text-muted-foreground flex items-center gap-1.5 text-xs font-medium"
      >
        <span data-approval-count>{position} / {total}</span>
        <span aria-hidden="true">·</span>
        <span data-approval-agent className="truncate">{head.agentLabel}</span>
      </p>
      <ApprovalDockRoleContext.Provider value="dock">
        <div key={head.toolCallId} data-approval-dock-card={head.toolCallId}>
          {renderToolPart(props, Fallback)}
        </div>
      </ApprovalDockRoleContext.Provider>
    </section>
  );
};
