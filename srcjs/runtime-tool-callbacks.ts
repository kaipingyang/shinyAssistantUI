// Tool-call callbacks shared by a run's RunCallbacks and the background tool
// callbacks (bridge.setBackgroundToolCallbacks): onToolCall adds or completes the
// tool-call part (and raises the desktop approval notice), onToolResult settles it.
// Moved out of runtime.ts unchanged (0.5.9.9030, decouple plan step 15). Called once
// per run or per background tool event, never per token; `deps` is destructured once.
import type { SetStateAction } from "react";
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { RunCallbacks } from "./bridge";
import type { DiagnosticsMonitor } from "./diagnostics";
import type { DesktopNotifier } from "./desktop-notify";
import { saveMessages } from "./runtime-storage";

type Ref<T> = { current: T };

export type ToolCallbackDeps = {
  inputId: string;
  usesClientPersistence: boolean;
  diagnosticsMonitorRef: Ref<DiagnosticsMonitor | null>;
  desktopNotifierRef: Ref<DesktopNotifier | null | undefined>;
  streamingIdsRef: Ref<Record<string, string | null>>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
};

export function makeToolCallbacks(
  threadId: string,
  deps: ToolCallbackDeps,
): Pick<RunCallbacks, "onToolCall" | "onToolResult"> {
  const {
    inputId, usesClientPersistence, diagnosticsMonitorRef, desktopNotifierRef, streamingIdsRef,
    setMessagesMap,
  } = deps;
  return {
    onToolCall: (toolCall) => {
      diagnosticsMonitorRef.current?.record("tool_delta_summary", { count: 0, bytes: 0, toolCount: 1 });
      const annotations = toolCall.annotations as Record<string, unknown> | undefined;
      if (annotations?.requiresApproval === true && !annotations.approvalResult) {
        desktopNotifierRef.current?.approval(threadId, toolCall.toolCallId, toolCall.toolName);
      }
      const startedAt = Date.now();
      streamingIdsRef.current[threadId] = null;
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === `tool-${toolCall.toolCallId}`);
        let updated: ThreadMessageLike[];
        if (existing) {
          updated = threadMsgs.map((m): ThreadMessageLike => {
            if (m.id !== `tool-${toolCall.toolCallId}`) return m;
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            const content = m.content as any[];
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            const cidx = content.findIndex((p: any) => p.type === "tool-call");
            if (cidx < 0) return m;
            const newContent = [...content];
            newContent[cidx] = {
              ...content[cidx],
              // eslint-disable-next-line @typescript-eslint/no-explicit-any
              args: toolCall.args as any,
              argsText: toolCall.argsText,
              timing: content[cidx].timing ?? { startedAt },
              artifact: {
                ...(content[cidx].artifact && typeof content[cidx].artifact === "object"
                  ? content[cidx].artifact : {}),
                ...(toolCall.annotations ?? {}),
                argsStreaming: false,
              },
            };
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            return { ...m, content: newContent } as any;
          });
        } else {
          updated = [...threadMsgs, {
            id: `tool-${toolCall.toolCallId}`,
            role: "assistant" as const,
            content: [{
              type: "tool-call" as const,
              toolCallId: toolCall.toolCallId,
              toolName: toolCall.toolName,
              // eslint-disable-next-line @typescript-eslint/no-explicit-any
              args: toolCall.args as any,
              argsText: toolCall.argsText,
              timing: { startedAt },
              artifact: { ...(toolCall.annotations ?? {}), argsStreaming: false },
            }],
          }];
        }
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    onToolResult: (toolCallId, result, isError) => {
      const completedAt = Date.now();
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const updated = threadMsgs.map((m): ThreadMessageLike => {
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const content = m.content as any[];
          if (!Array.isArray(content)) return m;
          const cidx = content.findIndex(
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            (p: any) => p?.type === "tool-call" && p.toolCallId === toolCallId,
          );
          if (cidx < 0) return m;
          const newContent = [...content];
          newContent[cidx] = {
            ...content[cidx],
            timing: {
              startedAt: content[cidx].timing?.startedAt ?? completedAt,
              completedAt,
            },
            artifact: {
              ...(content[cidx].artifact && typeof content[cidx].artifact === "object"
                ? content[cidx].artifact : {}),
              argsStreaming: false,
            },
            result,
            isError,
          };
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          return { ...m, content: newContent } as any;
        });
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
  };
}
