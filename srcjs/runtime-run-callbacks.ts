// The RunCallbacks object of one streaming run (runtime.ts startRun): text,
// reasoning, streamed tool arguments, sources/images/data parts, artifacts,
// auto-continue and the onDone/onError settle paths. Moved out of runtime.ts
// unchanged (0.5.9.9030, decouple plan step 15). startRun calls createRunCallbacks()
// once per run, at the place the object literal was; `ctx` is destructured once, so
// the per-token callbacks (onChunk, onThinking, onToolCallDelta) close over the same
// refs and setters as before and gain no extra call layer. Run registration,
// isLatestRun and the settle fallback stay in startRun.
import type { Dispatch, SetStateAction } from "react";
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { ProactiveMessagesPayload, RunCallbacks, RunPhase, RunStage, ShinyBridge } from "./bridge";
import type { A2uiProtocolController } from "./a2ui/protocol";
import type { DiagnosticsMonitor } from "./diagnostics";
import type { DesktopNotifier } from "./desktop-notify";
import type { PerformanceOrbController } from "./performance-orb";
import type { MessageQueueStore } from "./message-queue";
import type { TaskMonitorState } from "./task-monitor";
import { markStaleToolCalls } from "./helpers";
import { projectPartialWriteArgs } from "./tool-views/partial-tool-args";
import { agentLogFiles, turnEditPaths, turnSummaries, type TurnFilesStore } from "./turn-files";
import { diagnosticsUtf8Bytes, type Suggestion } from "./runtime-constants";
import { saveMessages } from "./runtime-storage";
import { makeToolCallbacks } from "./runtime-tool-callbacks";

type Ref<T> = { current: T };
type Setter<T> = Dispatch<SetStateAction<T>>;
type Artifact = { id: string; title: string; type: string; content: string; lang?: string };

export type RunCallbackContext = {
  threadId: string;
  runId: string;
  isLatestRun: () => boolean;
  inputId: string;
  usesClientPersistence: boolean;
  usesRunStateProtocol: boolean;
  bridge: Ref<ShinyBridge>;
  streamingIdsRef: Ref<Record<string, string | null>>;
  a2uiControllerRef: Ref<A2uiProtocolController | null>;
  diagnosticsMonitorRef: Ref<DiagnosticsMonitor | null>;
  desktopNotifierRef: Ref<DesktopNotifier | null | undefined>;
  performanceOrbControllerRef: Ref<PerformanceOrbController | null>;
  deletedThreadIdsRef: Ref<Set<string>>;
  autoContinueRunIdsRef: Ref<Set<string>>;
  messageQueueRef: Ref<MessageQueueStore>;
  messagesMapRef: Ref<Record<string, ThreadMessageLike[]>>;
  activeRunsRef: Ref<Set<string>>;
  settledRunIdsRef: Ref<Record<string, string>>;
  cancelledRunIdsRef: Ref<Record<string, string>>;
  cliTurnRunsRef: Ref<Map<string, { runId: string; previousSettled?: string }>>;
  runErrorNoticesRef: Ref<Map<string, { runId: string; message: ThreadMessageLike & { id: string } }>>;
  activeTaskRunIdsRef: Ref<Record<string, string>>;
  advancePendingSubmissionsRef: Ref<(threadId: string, runId: string, flushMessages: boolean) => void>;
  turnFilesEnabledRef: Ref<boolean>;
  turnFilesStore: Ref<TurnFilesStore>;
  turnStartedAtRef: Ref<Record<string, number>>;
  taskMonitorStateRef: Ref<TaskMonitorState>;
  workingDirRef: Ref<string>;
  proactiveAfterRunRef: Ref<Map<string, ProactiveMessagesPayload>>;
  proactiveRevisionsRef: Ref<Map<string, number>>;
  retryPendingCancelledEditRef: Ref<(threadId: string) => void>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
  setArtifactsMap: Setter<Record<string, Artifact[]>>;
  setActiveArtifactIds: Setter<Record<string, string | null>>;
  setStatusTextMap: Setter<Record<string, string | null>>;
  setSuggestionsMap: Setter<Record<string, Suggestion[]>>;
  setThreadRunPhase: (threadId: string, phase: RunPhase, stage?: RunStage, queuePosition?: number) => void;
  setThreadRunning: (threadId: string, running: boolean) => void;
  clearLatestTaskActivity: (threadId: string) => void;
  commitProactiveReplacement: (payload: ProactiveMessagesPayload) => void;
  projectForThreadId: (threadId: string) => string | undefined;
};

/** Builds the RunCallbacks of one run; called once per run from startRun. */
export function createRunCallbacks(ctx: RunCallbackContext): RunCallbacks {
  const {
    threadId, runId, isLatestRun, inputId, usesClientPersistence, usesRunStateProtocol, bridge,
    streamingIdsRef, a2uiControllerRef, diagnosticsMonitorRef, desktopNotifierRef,
    performanceOrbControllerRef, deletedThreadIdsRef, autoContinueRunIdsRef, messageQueueRef,
    messagesMapRef, activeRunsRef, settledRunIdsRef, cancelledRunIdsRef, cliTurnRunsRef,
    runErrorNoticesRef, activeTaskRunIdsRef, advancePendingSubmissionsRef, turnFilesEnabledRef,
    turnFilesStore, turnStartedAtRef, taskMonitorStateRef, workingDirRef, proactiveAfterRunRef,
    proactiveRevisionsRef, retryPendingCancelledEditRef, setMessagesMap, setArtifactsMap,
    setActiveArtifactIds, setStatusTextMap, setSuggestionsMap, setThreadRunPhase, setThreadRunning,
    clearLatestTaskActivity, commitProactiveReplacement, projectForThreadId,
  } = ctx;
  return {
    onThinking: (thinkingText) => {
      // Reasoning part stored INLINE in the same assistant message as text
      if (!streamingIdsRef.current[threadId]) {
        streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      }
      const msgId = streamingIdsRef.current[threadId];
      a2uiControllerRef.current!.activateRun(threadId, runId, msgId);
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        if (!existing) {
          return {
            ...prev,
            [threadId]: [
              ...threadMsgs,
              { id: msgId, role: "assistant" as const, content: [{ type: "reasoning" as const, text: thinkingText }] },
            ],
          };
        }
        // Append to reasoning part
        return {
          ...prev,
          [threadId]: threadMsgs.map((m): ThreadMessageLike => {
            if (m.id !== msgId) return m;
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            const content = [...(m.content as any[])];
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            const ridx = content.findIndex((p: any) => p.type === "reasoning");
            if (ridx < 0) return m;
            const updated = [...content];
            updated[ridx] = { ...content[ridx], text: content[ridx].text + thinkingText };
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            return { ...m, content: updated } as any;
          }),
        };
      });
    },
    onChunk: (chunkText) => {
      diagnosticsMonitorRef.current?.record("chunk_summary", {
        count: 1,
        bytes: diagnosticsUtf8Bytes(chunkText),
      });
      // 在调用 setMessagesMap 前先快照 ID——updater 是异步调度的，若
      // onDone 先于 updater 执行会把 streamingIdsRef.current[threadId] 清为 null，
      // 导致 updater 误判为新消息，产生"末尾碎片"分裂 bubble 的 bug。
      if (!streamingIdsRef.current[threadId]) {
        streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      }
      const msgId = streamingIdsRef.current[threadId];
      a2uiControllerRef.current!.activateRun(threadId, runId, msgId);
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        let updated: ThreadMessageLike[];
        if (!existing) {
          updated = [
            ...threadMsgs,
            { id: msgId, role: "assistant", content: [{ type: "text", text: chunkText }] },
          ];
        } else {
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const content = existing.content as any[];
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const tidx = content.findIndex((p: any) => p.type === "text");
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const newContent: any[] = tidx >= 0
            ? content.map((p: { type: string; text: string }, i: number) => i === tidx ? { ...p, text: p.text + chunkText } : p)
            : [...content, { type: "text", text: chunkText }];
          updated = threadMsgs.map((m): ThreadMessageLike =>
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            m.id === msgId ? ({ ...m, content: newContent } as any) : m
          );
        }
        // 流式过程中不写 localStorage——每个 token 都序列化是主要卡顿来源；
        // onDone 时统一持久化即可。
        return { ...prev, [threadId]: updated };
      });
    },
    onToolCallStart: (toolCallId, toolName, annotations) => {
      // 流式工具参数：先建空壳 tool-call part，后续 onToolCallDelta 逐字追加 argsText
      const startedAt = Date.now();
      streamingIdsRef.current[threadId] = null;
      a2uiControllerRef.current!.activateRun(threadId, runId);
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        if (threadMsgs.find((m) => m.id === `tool-${toolCallId}`)) return prev;
        const updated: ThreadMessageLike[] = [
          ...threadMsgs,
          {
            id: `tool-${toolCallId}`,
            role: "assistant" as const,
            content: [
              {
                type: "tool-call" as const,
                toolCallId,
                toolName,
                // eslint-disable-next-line @typescript-eslint/no-explicit-any
                args: {} as any,
                argsText: "",
                timing: { startedAt },
                artifact: { ...(annotations ?? {}), argsStreaming: true },
              },
            ],
          },
        ];
        // 流式期间不写 localStorage（仿 onChunk），避免半截参数腐败历史
        return { ...prev, [threadId]: updated };
      });
    },
    onToolCallDelta: (toolCallId, delta) => {
      diagnosticsMonitorRef.current?.record("tool_delta_summary", {
        count: 1,
        bytes: diagnosticsUtf8Bytes(delta),
        toolCount: 0,
      });
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const updated = threadMsgs.map((m): ThreadMessageLike => {
          if (m.id !== `tool-${toolCallId}`) return m;
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const content = m.content as any[];
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const cidx = content.findIndex((p: any) => p.type === "tool-call");
          if (cidx < 0) return m;
          const newContent = [...content];
          const argsText = (content[cidx].argsText ?? "") + delta;
          const provisionalArgs = content[cidx].toolName === "Write"
            ? projectPartialWriteArgs(argsText)
            : {};
          newContent[cidx] = {
            ...content[cidx],
            argsText,
            args: content[cidx].toolName === "Write"
              ? { ...(content[cidx].args ?? {}), ...provisionalArgs }
              : content[cidx].args,
          };
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          return { ...m, content: newContent } as any;
        });
        return { ...prev, [threadId]: updated };
      });
    },
    ...makeToolCallbacks(threadId, {
      inputId, usesClientPersistence, diagnosticsMonitorRef, desktopNotifierRef, streamingIdsRef,
      setMessagesMap,
    }),
    onSource: (source) => {
      if (!streamingIdsRef.current[threadId]) streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      const msgId = streamingIdsRef.current[threadId];
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const part: any = {
        type: "source", sourceType: "url",
        id: source.id ?? `src-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`,
        url: source.url, title: source.title ?? source.url,
      };
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        const updated = existing
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ? threadMsgs.map((m): ThreadMessageLike => m.id === msgId ? ({ ...m, content: [...(m.content as any[]), part] } as any) : m)
          : [...threadMsgs, { id: msgId, role: "assistant" as const, content: [part] }];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    onImage: (image) => {
      if (!streamingIdsRef.current[threadId]) streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      const msgId = streamingIdsRef.current[threadId];
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const part: any = { type: "image", image };
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        const updated = existing
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ? threadMsgs.map((m): ThreadMessageLike => m.id === msgId ? ({ ...m, content: [...(m.content as any[]), part] } as any) : m)
          : [...threadMsgs, { id: msgId, role: "assistant" as const, content: [part] }];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    onData: ({ name, data }) => {
      // Plan 47 A0 — append a `data-<name>` part; ThreadMessageLike auto-converts it to
      // {type:"data", name, data}, which thread.tsx's case "data" → renderDataPart renders.
      if (!streamingIdsRef.current[threadId]) streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      const msgId = streamingIdsRef.current[threadId];
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const part: any = { type: `data-${name}`, data };
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        const updated = existing
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ? threadMsgs.map((m): ThreadMessageLike => m.id === msgId ? ({ ...m, content: [...(m.content as any[]), part] } as any) : m)
          : [...threadMsgs, { id: msgId, role: "assistant" as const, content: [part] }];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    onGenerativeUi: ({ spec }) => {
      // Plan 47 A1 — append a `generative-ui` part; thread.tsx case "generative-ui" renders
      // it via MessagePrimitive.GenerativeUI + shinyAllowlist.
      if (!streamingIdsRef.current[threadId]) streamingIdsRef.current[threadId] = `assistant-${Date.now()}`;
      const msgId = streamingIdsRef.current[threadId];
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const part: any = { type: "generative-ui", spec };
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const existing = threadMsgs.find((m) => m.id === msgId);
        const updated = existing
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ? threadMsgs.map((m): ThreadMessageLike => m.id === msgId ? ({ ...m, content: [...(m.content as any[]), part] } as any) : m)
          : [...threadMsgs, { id: msgId, role: "assistant" as const, content: [part] }];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    onArtifact: (artifact) => {
      if (deletedThreadIdsRef.current.has(threadId)) return;
      setArtifactsMap((previous) => {
        const owned = previous[threadId] ?? [];
        const idx = owned.findIndex((item) => item.id === artifact.id);
        const next = [...owned];
        if (idx >= 0) next[idx] = artifact;
        else next.push(artifact);
        return { ...previous, [threadId]: next };
      });
      setActiveArtifactIds((previous) => ({ ...previous, [threadId]: artifact.id }));
    },
    onAutoContinue: (data) => {
      if (data.runId && data.runId !== runId) return;
      const recoveryId = data.runId ?? runId;
      if (autoContinueRunIdsRef.current.has(recoveryId)) return;
      autoContinueRunIdsRef.current.add(recoveryId);
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const updated: ThreadMessageLike[] = [
          ...threadMsgs,
          {
            id: `auto-continue-notice-${recoveryId}`,
            role: "assistant" as const,
            content: [{ type: "text" as const, text: `⚠ ${data.notice}` }],
          },
        ];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
      messageQueueRef.current.unshift(threadId, {
        text: data.prompt,
        sendText: data.prompt,
        project: projectForThreadId(threadId),
        continuationKind: data.kind,
      });
    },
    onDone: (doneSuggestions, incomingRunId, cancelled = false) => {
      if (incomingRunId && incomingRunId !== runId) return;
      a2uiControllerRef.current!.closeRun(threadId, runId);
      cancelled = cancelled || cancelledRunIdsRef.current[threadId] === runId;
      diagnosticsMonitorRef.current?.record("run_state", {
        phase: cancelled ? "cancelled" : "complete",
      });
      // The body is read after this run's last text is committed (flush effect).
      if (cancelled) desktopNotifierRef.current?.runCancelled(threadId, runId);
      else desktopNotifierRef.current?.markDone(threadId, runId);
      const ownedMessages = messagesMapRef.current[threadId] ?? [];
      const ownedToolCount = ownedMessages.reduce((count, message) => count +
        (Array.isArray(message.content)
          ? message.content.filter((part) => part && typeof part === "object" && "type" in part && part.type === "tool-call").length
          : 0), 0);
      diagnosticsMonitorRef.current?.record("owned_commit_summary", {
        messageCount: ownedMessages.length, toolCount: ownedToolCount,
      });
      performanceOrbControllerRef.current?.sampleSemanticTerminal();
      diagnosticsMonitorRef.current?.flush();
      streamingIdsRef.current[threadId] = null;
      // 只有当前 thread 仍是发起此 run 的 thread 时才清 running 状态
      // 避免用户切换 thread 后旧 handler 的 onDone 把新 thread 的 running 错误清掉
      setStatusTextMap((previous) => ({ ...previous, [threadId]: null }));
      if (!cancelled && doneSuggestions && doneSuggestions.length > 0) {
        setSuggestionsMap((previous) => ({ ...previous, [threadId]: doneSuggestions }));
      }
      if (usesRunStateProtocol) setThreadRunPhase(threadId, cancelled ? "cancelled" : "complete");
      // 仅当本 run 仍是该线程最新 run 时才注销 callbacks / 清 active 标记。
      // 避免 run 重入（edit 后立即 reload 等）时旧 run 的 onDone 误删新 run 的 callbacks。
      if (isLatestRun()) {
        activeRunsRef.current.delete(threadId);
        if (cancelled) delete settledRunIdsRef.current[threadId];
        else settledRunIdsRef.current[threadId] = runId;
        const cliTurn = cliTurnRunsRef.current.get(threadId);
        if (cliTurn?.runId === runId) {
          cliTurnRunsRef.current.delete(threadId);
          if (cliTurn.previousSettled) settledRunIdsRef.current[threadId] = cliTurn.previousSettled;
          else delete settledRunIdsRef.current[threadId];
        }
        runErrorNoticesRef.current.delete(threadId);
        delete activeTaskRunIdsRef.current[threadId];
        clearLatestTaskActivity(threadId);
        setThreadRunning(threadId, false);
        bridge.current.retireRunCallbacks(threadId);
      }
      advancePendingSubmissionsRef.current(threadId, runId, true);
      // 0.5.8.9020: a turn that used Bash asks once which files commands changed.
      if (turnFilesEnabledRef.current && isLatestRun()) {
        const turnMessages = messagesMapRef.current[threadId] ?? [];
        const lastAssistant = [...turnMessages].reverse().find((message) => message.role === "assistant");
        const summary = typeof lastAssistant?.id === "string" ? turnSummaries(turnMessages).get(lastAssistant.id) : undefined;
        const startedAt = turnStartedAtRef.current[threadId];
        if (summary?.bashKey && summary.bashCount > 0 && startedAt) {
          const tasks = Object.values(taskMonitorStateRef.current.byThread[threadId] ?? {});
          turnFilesStore.current.start({
            threadId, bashKey: summary.bashKey, startedAt, bashCount: summary.bashCount,
            project: projectForThreadId(threadId) || workingDirRef.current || undefined,
            exclude: turnEditPaths(summary, agentLogFiles(tasks)),
            candidates: summary.candidates,
          });
        }
      }
      setMessagesMap((prev) => {
        // 收口：把任何未完成的 tool-call part 标记中断。正常结束时无半截卡
        // （changed=false，零影响）；中断 drain 时 R 可能漏发 on_tool_result，
        // 此处兜底避免卡片永久转圈。
        const { messages: msgs, changed } = markStaleToolCalls(
          prev[threadId] ?? [],
          "Interrupted",
        );
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, msgs);
        return changed ? { ...prev, [threadId]: msgs } : { ...prev, [threadId]: prev[threadId] ?? [] };
      });
      const pendingReplacement = proactiveAfterRunRef.current.get(threadId);
      if (pendingReplacement?.afterRunId === runId) {
        proactiveAfterRunRef.current.delete(threadId);
        if (!cancelled && isLatestRun()) {
          proactiveRevisionsRef.current.set(threadId, pendingReplacement.revision);
          commitProactiveReplacement(pendingReplacement);
        }
      }
      queueMicrotask(() => retryPendingCancelledEditRef.current(threadId));
    },
    onError: (errMsg, incomingRunId) => {
      if (incomingRunId && incomingRunId !== runId) return;
      a2uiControllerRef.current!.closeRun(threadId, runId);
      const cancelled = cancelledRunIdsRef.current[threadId] === runId;
      const errorNotice: ThreadMessageLike & { id: string } = {
        id: `error-${runId}`,
        role: "assistant",
        content: [{ type: "text", text: `⚠ Error: ${errMsg}` }],
      };
      diagnosticsMonitorRef.current?.record("run_state", { phase: "error" });
      if (cancelled) desktopNotifierRef.current?.runCancelled(threadId, runId);
      else desktopNotifierRef.current?.runError(threadId, runId, String(errMsg ?? ""));
      const ownedMessages = messagesMapRef.current[threadId] ?? [];
      const ownedToolCount = ownedMessages.reduce((count, message) => count +
        (Array.isArray(message.content)
          ? message.content.filter((part) => part && typeof part === "object" && "type" in part && part.type === "tool-call").length
          : 0), 0);
      diagnosticsMonitorRef.current?.record("owned_commit_summary", {
        messageCount: ownedMessages.length, toolCount: ownedToolCount,
      });
      performanceOrbControllerRef.current?.sampleSemanticTerminal();
      diagnosticsMonitorRef.current?.flush();
      streamingIdsRef.current[threadId] = null;
      setStatusTextMap((previous) => ({ ...previous, [threadId]: null }));
      if (usesRunStateProtocol) setThreadRunPhase(threadId, cancelled ? "cancelled" : "error");
      if (isLatestRun()) {
        activeRunsRef.current.delete(threadId);
        if (cancelled) {
          delete settledRunIdsRef.current[threadId];
          runErrorNoticesRef.current.delete(threadId);
        } else {
          settledRunIdsRef.current[threadId] = runId;
          runErrorNoticesRef.current.set(threadId, { runId, message: errorNotice });
        }
        if (cliTurnRunsRef.current.get(threadId)?.runId === runId) cliTurnRunsRef.current.delete(threadId);
        delete activeTaskRunIdsRef.current[threadId];
        clearLatestTaskActivity(threadId);
        setThreadRunning(threadId, false);
        bridge.current.retireRunCallbacks(threadId);
      }
      advancePendingSubmissionsRef.current(threadId, runId, false);
      setMessagesMap((prev) => {
        const threadMsgs = prev[threadId] ?? [];
        const { messages: settled } = markStaleToolCalls(threadMsgs, "Interrupted");
        const updated = [...settled, errorNotice];
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
      const pendingReplacement = proactiveAfterRunRef.current.get(threadId);
      if (pendingReplacement?.afterRunId === runId) {
        proactiveAfterRunRef.current.delete(threadId);
        if (!cancelled && isLatestRun()) {
          proactiveRevisionsRef.current.set(threadId, pendingReplacement.revision);
          commitProactiveReplacement(pendingReplacement);
        }
      }
      queueMicrotask(() => retryPendingCancelledEditRef.current(threadId));
    },
  };
}
