import { describe, expect, it } from "vitest";
import {
  dockItems, dockPosition, EMPTY_DOCK_BATCH, isDockedApproval, MAIN_CONVERSATION,
  nextDockBatch, parseApprovalQueue, type ApprovalQueueEntry,
} from "./approval-dock";

const card = (id: string, artifact: Record<string, unknown> = {}, extra: Record<string, unknown> = {}) => ({
  id: `tool-${id}`, role: "assistant",
  content: [{ type: "tool-call", toolCallId: id, toolName: "Bash", args: {}, artifact: { requiresApproval: true, ...artifact }, ...extra }],
});

describe("approval dock (0.5.9.9008)", () => {
  it("parses the queue message and drops malformed entries", () => {
    expect(parseApprovalQueue(null)).toBeNull();
    expect(parseApprovalQueue({ entries: [] })).toBeNull();
    expect(parseApprovalQueue({ threadId: "t", entries: [{ requestId: "r1", toolName: "Bash", agentLabel: "Docs" }, { toolName: "x" }, 3] }))
      .toEqual({ threadId: "t", entries: [{ requestId: "r1", toolName: "Bash", agentLabel: "Docs", toolCallId: undefined, agentId: undefined }] });
    expect(parseApprovalQueue({ threadId: "t" })).toEqual({ threadId: "t", entries: [] });
  });

  it("docks only unanswered permission requests, not questions or settled calls", () => {
    expect(isDockedApproval(card("a").content[0])).toBe(true);
    expect(isDockedApproval(card("a", { approvalResult: "approved" }).content[0])).toBe(false);
    expect(isDockedApproval(card("a", {}, { result: "ok" }).content[0])).toBe(false);
    expect(isDockedApproval(card("a", {}, { toolName: "AskUserQuestion" }).content[0])).toBe(false);
    expect(isDockedApproval({ type: "tool-call", toolCallId: "b", toolName: "Bash", artifact: {} })).toBe(false);
  });

  it("lists waiting approvals in order with their agent and caches per array", () => {
    const messages = [
      { id: "u", role: "user", content: [{ type: "text", text: "hi" }] },
      card("a", { agentId: "x", agentLabel: "Review tests" }),
      card("b", { agentId: "y" }),
      card("c"),
    ];
    const items = dockItems(messages);
    expect(items.map((i) => [i.toolCallId, i.agentLabel])).toEqual([
      ["a", "Review tests"], ["b", "Background agent"], ["c", MAIN_CONVERSATION],
    ]);
    expect(dockItems(messages)).toBe(items);
  });

  it("counts 1 / 3 with two queued, then 2 / 3 after the first answer", () => {
    const queue: ApprovalQueueEntry[] = [
      { requestId: "r2", toolCallId: "b" }, { requestId: "r3", toolCallId: "c" },
    ];
    let batch = nextDockBatch(EMPTY_DOCK_BATCH, ["a"], queue);
    expect(dockPosition(batch, ["a"], queue)).toEqual({ position: 1, total: 3 });
    // "a" answered; "b" is a card now, R still lists it for a moment: no double count.
    batch = nextDockBatch(batch, ["b"], queue);
    expect(dockPosition(batch, ["b"], queue)).toEqual({ position: 2, total: 3 });
    const rest = [{ requestId: "r3", toolCallId: "c" }];
    batch = nextDockBatch(batch, ["b"], rest);
    expect(dockPosition(batch, ["b"], rest)).toEqual({ position: 2, total: 3 });
    batch = nextDockBatch(batch, ["c"], []);
    expect(dockPosition(batch, ["c"], [])).toEqual({ position: 3, total: 3 });
    // Nothing waits: the next new request starts at 1 again.
    batch = nextDockBatch(batch, [], []);
    expect(batch.idle).toBe(true);
    expect(dockPosition(nextDockBatch(batch, ["d"], []), ["d"], [])).toEqual({ position: 1, total: 1 });
  });

  it("keeps counting when R's queue empties before the queued card shows", () => {
    const queue: ApprovalQueueEntry[] = [{ requestId: "r3", toolCallId: "c" }];
    let batch = nextDockBatch(EMPTY_DOCK_BATCH, ["a", "b"], queue);
    batch = nextDockBatch(batch, ["b"], queue);   // a answered
    batch = nextDockBatch(batch, [], queue);      // b answered
    batch = nextDockBatch(batch, [], []);         // R's report arrived first
    batch = nextDockBatch(batch, ["c"], []);      // then the card
    expect(dockPosition(batch, ["c"], [])).toEqual({ position: 3, total: 3 });
  });

  it("counts from the page without a queue (Kiro)", () => {
    const batch = nextDockBatch(EMPTY_DOCK_BATCH, ["a", "b"], []);
    expect(dockPosition(batch, ["a", "b"], [])).toEqual({ position: 1, total: 2 });
  });
});
