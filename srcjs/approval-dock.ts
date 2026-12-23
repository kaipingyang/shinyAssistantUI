// 0.5.9.9008: approval dock — pure logic. The dock above the composer shows one
// waiting permission request at a time ("1 / 3 · <agent>"); the message list
// keeps a one-line row in its place. R reports the requests that wait behind the
// shown one (`<id>:approval-queue`); without that report (Kiro) the count comes
// from the cards on the page.
import { ALWAYS_OPEN_TOOLS } from "./tool-ui/tool-header";

export type ApprovalQueueEntry = {
  requestId: string;
  toolCallId?: string;
  toolName?: string;
  agentId?: string;
  agentLabel?: string;
};

const str = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

export function parseApprovalQueue(data: unknown): { threadId: string; entries: ApprovalQueueEntry[] } | null {
  if (!data || typeof data !== "object") return null;
  const record = data as Record<string, unknown>;
  const threadId = str(record.threadId);
  if (!threadId) return null;
  const raw = Array.isArray(record.entries) ? record.entries : [];
  const entries: ApprovalQueueEntry[] = [];
  for (const item of raw.slice(0, 200)) {
    if (!item || typeof item !== "object") continue;
    const entry = item as Record<string, unknown>;
    const requestId = str(entry.requestId);
    if (!requestId) continue;
    entries.push({
      requestId,
      toolCallId: str(entry.toolCallId),
      toolName: str(entry.toolName),
      agentId: str(entry.agentId),
      agentLabel: str(entry.agentLabel),
    });
  }
  return { threadId, entries };
}

// Tools with their own interactive card (questions, forms) stay in the list.
const INLINE_TOOLS = new Set([...ALWAYS_OPEN_TOOLS, "PromptUser"]);

type PartLike = {
  type?: string;
  toolCallId?: unknown;
  toolName?: unknown;
  result?: unknown;
  artifact?: unknown;
};

/** A permission request the dock shows: unanswered, no result, not a question/form tool. */
export function isDockedApproval(part: PartLike): boolean {
  if (part.type !== "tool-call" || typeof part.toolCallId !== "string" || !part.toolCallId) return false;
  if (part.result !== undefined) return false;
  if (typeof part.toolName === "string" && INLINE_TOOLS.has(part.toolName)) return false;
  const artifact = part.artifact as Record<string, unknown> | null | undefined;
  return !!artifact && typeof artifact === "object" &&
    artifact.requiresApproval === true && !artifact.approvalResult;
}

export type DockItem = {
  toolCallId: string;
  toolName: string;
  agentLabel: string;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  part: any;
};

export const MAIN_CONVERSATION = "Main conversation";

export function dockAgentLabel(artifact: unknown): string {
  const ann = (artifact && typeof artifact === "object" ? artifact : {}) as Record<string, unknown>;
  return str(ann.agentLabel) ?? (str(ann.agentId) ? "Background agent" : MAIN_CONVERSATION);
}

const itemCache = new WeakMap<readonly unknown[], DockItem[]>();

/** Waiting approvals in list order (cached per messages array: no work while typing). */
export function dockItems(messages: readonly unknown[]): DockItem[] {
  const cached = itemCache.get(messages);
  if (cached) return cached;
  const items: DockItem[] = [];
  for (const message of messages) {
    const m = message as { role?: string; content?: unknown };
    if (m?.role !== "assistant" || !Array.isArray(m.content)) continue;
    for (const part of m.content as PartLike[]) {
      if (!isDockedApproval(part)) continue;
      items.push({
        toolCallId: part.toolCallId as string,
        toolName: String(part.toolName ?? "Tool"),
        agentLabel: dockAgentLabel(part.artifact),
        part,
      });
    }
  }
  itemCache.set(messages, items);
  return items;
}

/**
 * The requests of this run of approvals (cards and queue entries seen so far).
 * When nothing waits the run is `idle`; it starts over only when the next request
 * is new. A request R listed can turn into a card a moment after R's next queue
 * report reached the page, so an empty moment alone does not end the run.
 */
export type DockBatch = { seen: readonly string[]; idle: boolean };

export const EMPTY_DOCK_BATCH: DockBatch = { seen: [], idle: true };

export function nextDockBatch(
  batch: DockBatch,
  pendingIds: readonly string[],
  queue: readonly ApprovalQueueEntry[],
): DockBatch {
  const waiting = queueBehind(pendingIds, queue);
  if (!pendingIds.length && !waiting.length) {
    return batch.idle ? batch : { seen: batch.seen, idle: true };
  }
  const ids = [...pendingIds];
  for (const entry of queue) if (entry.toolCallId) ids.push(entry.toolCallId);
  const known = new Set(batch.seen);
  const fresh = batch.idle && !ids.some((id) => known.has(id));
  const base = fresh ? [] : batch.seen;
  const baseSet = fresh ? new Set<string>() : known;
  const added = ids.filter((id, index) => !baseSet.has(id) && ids.indexOf(id) === index);
  if (!added.length && !batch.idle) return batch;
  return { seen: [...base, ...added].slice(-500), idle: false };
}

/** Queue entries that are not cards on the page yet. */
export function queueBehind(
  pendingIds: readonly string[],
  queue: readonly ApprovalQueueEntry[],
): ApprovalQueueEntry[] {
  if (!queue.length) return [];
  const shown = new Set(pendingIds);
  return queue.filter((entry) => !entry.toolCallId || !shown.has(entry.toolCallId));
}

export function dockPosition(
  batch: DockBatch,
  pendingIds: readonly string[],
  queue: readonly ApprovalQueueEntry[],
): { position: number; total: number } {
  const open = new Set(pendingIds);
  for (const entry of queue) if (entry.toolCallId) open.add(entry.toolCallId);
  const answered = batch.seen.filter((id) => !open.has(id)).length;
  const total = answered + pendingIds.length + queueBehind(pendingIds, queue).length;
  return { position: Math.min(answered + 1, Math.max(total, 1)), total: Math.max(total, 1) };
}

/** A tool whose permission request goes to the dock (questions and forms stay inline). */
export function dockableTool(toolName: unknown): boolean {
  return !(typeof toolName === "string" && INLINE_TOOLS.has(toolName));
}
