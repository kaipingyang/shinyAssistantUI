// The :action-result handler of useShinyRuntime's mount-only bridge effect
// (runtime.ts): permission and model change results, the /compact progress card and
// plain action acknowledgements. Moved out of runtime.ts unchanged (0.5.9.9027,
// decouple plan step 10). registerActionResultHandler() is called inside the same
// effect at the same place, so registration order and the first-render values it
// closes over are unchanged. `deps` is destructured once.
import type { Dispatch, SetStateAction } from "react";
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { ShinyBridge } from "./bridge";
import type { McpActionResult } from "./mcp-status";
import { failTaskStop, type TaskMonitorState } from "./task-monitor";
import { saveMessages } from "./runtime-storage";
import {
  isCompactPhase, type BlockingAction, type CompactActionProgress, type CompactPhase,
} from "./runtime-constants";

type Ref<T> = { current: T };
type Setter<T> = Dispatch<SetStateAction<T>>;
type PendingRequest = { requestId: string; requested: string };

export type ActionResultHandlerDeps = {
  inputId: string;
  usesClientPersistence: boolean;
  currentThreadIdRef: Ref<string>;
  mcpConsumeRef: Ref<(result: McpActionResult) => boolean>;
  permissionRequestsRef: Ref<Map<string, { threadId: string; requested: string }>>;
  permissionPendingRef: Ref<Record<string, PendingRequest>>;
  modelRequestsRef: Ref<Map<string, { threadId: string; requested: string }>>;
  modelPendingRef: Ref<Record<string, PendingRequest>>;
  actionAckRefs: Ref<Map<string, {
    threadId: string; ackId: string; actionId: string; startedAt?: number; timeoutId?: number;
  }>>;
  setPermissionErrors: Setter<Record<string, string | null>>;
  setPermissionValues: Setter<Record<string, string>>;
  setPermissionPending: Setter<Record<string, PendingRequest>>;
  setModelPending: Setter<Record<string, PendingRequest>>;
  setModelErrors: Setter<Record<string, string | null>>;
  setModelValues: Setter<Record<string, string>>;
  setTaskMonitorState: Setter<TaskMonitorState>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
  setBlockingActionForThread: (threadId: string, action?: BlockingAction) => void;
  switchToNewThread: () => void;
};

/** Registers the :action-result handler on `b` (permission silent state / action acks). */
export function registerActionResultHandler(b: ShinyBridge, deps: ActionResultHandlerDeps): void {
  const {
    inputId, usesClientPersistence, currentThreadIdRef, mcpConsumeRef, permissionRequestsRef,
    permissionPendingRef, modelRequestsRef, modelPendingRef, actionAckRefs, setPermissionErrors,
    setPermissionValues, setPermissionPending, setModelPending, setModelErrors, setModelValues,
    setTaskMonitorState, setMessagesMap, setBlockingActionForThread, switchToNewThread
  } = deps;

  b.onActionResult((result) => {
    if (mcpConsumeRef.current(result)) return;
    const requestId = result.requestId;
    const permissionRequest = requestId
      ? permissionRequestsRef.current.get(requestId)
      : undefined;
    if (permissionRequest) {
      const { threadId: tid, requested } = permissionRequest;
      const latest = permissionPendingRef.current[tid];
      if (!latest || latest.requestId !== requestId) {
        permissionRequestsRef.current.delete(requestId!);
        return;
      }
      if (result.status === "progress") return;
      permissionRequestsRef.current.delete(requestId!);

      if (result.status === "error") {
        setPermissionErrors((prev) => ({
          ...prev,
          [tid]: result.message || "Permission mode request failed",
        }));
      } else if (result.status !== "progress") {
        const canonical = typeof result.value === "string" ? result.value : requested;
        setPermissionValues((prev) => ({ ...prev, [tid]: canonical }));
        setPermissionErrors((prev) => ({ ...prev, [tid]: null }));
      } else {
        return;
      }
      const nextPending = { ...permissionPendingRef.current };
      delete nextPending[tid];
      permissionPendingRef.current = nextPending;
      setPermissionPending(nextPending);
      return;
    }

    const modelRequest = requestId
      ? modelRequestsRef.current.get(requestId)
      : undefined;
    if (modelRequest) {
      const latest = modelPendingRef.current[modelRequest.threadId];
      if (!latest || latest.requestId !== requestId) {
        modelRequestsRef.current.delete(requestId!);
        return;
      }
      if (result.status === "progress") return;
      modelRequestsRef.current.delete(requestId!);
      const nextPending = { ...modelPendingRef.current };
      delete nextPending[modelRequest.threadId];
      modelPendingRef.current = nextPending;
      setModelPending(nextPending);
      if (result.status === "error") {
        setModelErrors((previous) => ({
          ...previous,
          [modelRequest.threadId]: result.message || "Model change failed",
        }));
      } else {
        const canonical = typeof result.value === "string"
          ? result.value
          : modelRequest.requested;
        setModelValues((previous) => ({
          ...previous,
          [modelRequest.threadId]: canonical,
        }));
        setModelErrors((previous) => ({
          ...previous,
          [modelRequest.threadId]: null,
        }));
      }
      return;
    }

    const target = requestId ? actionAckRefs.current.get(requestId) : undefined;
    if (!target) return;
    const stoppedTaskId = target.actionId.startsWith("stoptask:")
      ? target.actionId.slice("stoptask:".length) : undefined;
    if (stoppedTaskId && result.status === "error") {
      if (target.timeoutId !== undefined) window.clearTimeout(target.timeoutId);
      setTaskMonitorState((previous) => failTaskStop(
        previous, target.threadId, stoppedTaskId, result.message || "Task stop failed.",
      ));
    }

    if (target.actionId === "compact") {
      const incoming = result.value && typeof result.value === "object"
        ? result.value as Partial<CompactActionProgress>
        : undefined;
      const fallbackPhase: CompactPhase = result.status === "error"
        ? "error"
        : result.status === "progress" ? "compacting" : "complete";
      const phase = isCompactPhase(incoming?.phase) ? incoming.phase : fallbackPhase;
      const startedAt = target.startedAt ?? (
        typeof incoming?.startedAt === "number" && Number.isFinite(incoming.startedAt)
          ? incoming.startedAt
          : Date.now()
      );
      const data: CompactActionProgress = {
        kind: "compact",
        phase,
        startedAt,
        ...(result.message || incoming?.message
          ? { message: result.message || incoming?.message }
          : {}),
      };
      setMessagesMap((prev) => {
        const msgs = prev[target.threadId] ?? [];
        const updated = msgs.map((m): ThreadMessageLike =>
          m.id === target.ackId
            ? ({ ...m, content: [{ type: "data-action-progress", data }] } as any)
            : m,
        );
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, target.threadId, updated);
        return { ...prev, [target.threadId]: updated };
      });
      if (phase === "starting" || phase === "compacting") {
        setBlockingActionForThread(target.threadId, data as BlockingAction);
      } else {
        if (target.timeoutId !== undefined) window.clearTimeout(target.timeoutId);
        setBlockingActionForThread(target.threadId);
        actionAckRefs.current.delete(requestId!);
      }
      return;
    }

    const resultMessage = result.message || (stoppedTaskId && result.status === "error" ? "Task stop failed." : "");
    if (!resultMessage) return;
    const prefix = result.status === "error" ? "\u26a0\ufe0f"
      : result.status === "progress" ? "\u23f3"
      : "\u2713";
    const renderedMessage = resultMessage.includes("\n")
      ? `${prefix}\n\n${resultMessage}`
      : `${prefix} ${resultMessage}`;
    setMessagesMap((prev) => {
      const msgs = prev[target.threadId] ?? [];
      const updated = msgs.map((m): ThreadMessageLike =>
        m.id === target.ackId
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ? ({ ...m, content: [{ type: "text" as const, text: renderedMessage }] } as any)
          : m,
      );
      if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, target.threadId, updated);
      return { ...prev, [target.threadId]: updated };
    });
    if (result.status !== "progress" && (!stoppedTaskId || result.status === "error")) {
      actionAckRefs.current.delete(requestId!);
    }
    const effect = result.value && typeof result.value === "object"
      ? (result.value as { effect?: unknown }).effect
      : undefined;
    if (result.status !== "error" && result.status !== "progress" &&
        effect === "new-thread" && target.threadId === currentThreadIdRef.current) {
      switchToNewThread();
    }
  });
}
