// Status handlers of useShinyRuntime's mount-only bridge effect (runtime.ts): usage,
// agent state, tasks, rate limit, status line, approval queue, background/CLI runs,
// run state, warming, console results, commands, suggestions, the claude-kiro and
// copilot-api status subscribers, server commands, IDE context and workspace results.
// Moved out of runtime.ts unchanged (0.5.9.9025). registerStatusHandlers() is called
// inside the same effect at the same place, so registration order and the
// first-render values it closes over are unchanged; sendReady() stays last there.
// `deps` is destructured once, so each handler reads the same bindings as before.
import type { Dispatch, SetStateAction } from "react";
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { IdeContextMeta, RunPhase, RunStage, ShinyBridge, WorkspaceMentionItem, AutoContinueKind } from "./bridge";
import type { DiagnosticsMonitor } from "./diagnostics";
import type { CopilotServiceBridge, CopilotServiceState } from "./copilot-service-addon";
import type { ClaudeKiroBridge, ClaudeKiroState } from "./claude-kiro-addon";
import type { RunRReviewBridge } from "./run-r-review-addon";
import type { ModelOption } from "./model-options";
import { parseServerModelOptions } from "./model-options";
import type { ApprovalQueueEntry } from "./approval-dock";
import { parseApprovalQueue } from "./approval-dock";
import { isTaskTerminalStatus, reduceTaskMonitorEvent, type TaskMonitorState } from "./task-monitor";
import { appendUsagePoint, type UsagePoint } from "./context-view";
import { saveMessages } from "./runtime-storage";
import {
  HISTORY_INDEXING_TIMEOUT_MS, RUN_SCOPED_TRANSIENT_STATUSES,
  type CommandDef, type HistoryPageState, type RateLimitState, type Suggestion, type UsageInfo,
} from "./runtime-constants";

type Ref<T> = { current: T };
type Setter<T> = Dispatch<SetStateAction<T>>;
type HistoryRequest = { requestId: string; runSeq: number; a2uiGeneration: number };
type WorkspaceMentionsState = {
  enabled: boolean; query: string; items: WorkspaceMentionItem[]; loading: boolean; indexing?: boolean;
};

export type StatusHandlerDeps = {
  inputId: string;
  usesClientPersistence: boolean;
  usesRunStateProtocol: boolean;
  currentThreadIdRef: Ref<string>;
  deletedThreadIdsRef: Ref<Set<string>>;
  activeRunsRef: Ref<Set<string>>;
  activeTaskRunIdsRef: Ref<Record<string, string>>;
  settledRunIdsRef: Ref<Record<string, string>>;
  cancelledRunIdsRef: Ref<Record<string, string>>;
  endedAgentCallsRef: Ref<Map<string, Set<string>>>;
  actionAckRefs: Ref<Map<string, {
    threadId: string; ackId: string; actionId: string; startedAt?: number; timeoutId?: number;
  }>>;
  historyLateRequestsRef: Ref<Map<string, HistoryRequest>>;
  historyReplaceRequestsRef: Ref<Map<string, HistoryRequest>>;
  sessionLoadStates: Ref<Map<string, "unloaded" | "loading" | "loaded">>;
  runPhaseMapRef: Ref<Record<string, RunPhase>>;
  runStageMapRef: Ref<Record<string, RunStage>>;
  runSettlersRef: Ref<Record<string, { runId: string; settle: (cancelled: boolean) => void }>>;
  cliTurnRunsRef: Ref<Map<string, { runId: string; previousSettled?: string }>>;
  settleCliTurnRef: Ref<(threadId: string) => void>;
  warmingThreadsRef: Ref<Set<string>>;
  diagnosticsMonitorRef: Ref<DiagnosticsMonitor | null>;
  deliverTextRef: Ref<((text: string, threadId: string, project?: string, sendText?: string, continuationKind?: AutoContinueKind) => void) | null>;
  runRReviewBridgeRef: Ref<RunRReviewBridge | null>;
  drainPendingSubmissionsRef: Ref<() => void>;
  serviceStateRef: Ref<CopilotServiceState | undefined>;
  latestIdeRequest: Ref<string | null>;
  latestWorkspaceRequest: Ref<string | null>;
  claudeKiroBridge: Ref<ClaudeKiroBridge | null>;
  copilotBridge: Ref<CopilotServiceBridge | null>;
  setUsageMap: Setter<Record<string, UsageInfo>>;
  setUsageHistoryMap: Setter<Record<string, UsagePoint[]>>;
  setAgentStateMap: Setter<Record<string, unknown>>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
  setTaskMonitorState: Setter<TaskMonitorState>;
  setLatestTaskActivityIds: Setter<Record<string, string>>;
  setRateLimitMap: Setter<Record<string, RateLimitState | null>>;
  setStatusTextMap: Setter<Record<string, string | null>>;
  setApprovalQueueMap: Setter<Record<string, ApprovalQueueEntry[]>>;
  setWarmingThreads: Setter<Set<string>>;
  setWarmingResumingThreads: Setter<Set<string>>;
  setCommands: Setter<CommandDef[]>;
  setSuggestionsMap: Setter<Record<string, Suggestion[]>>;
  setClaudeKiroState: Setter<ClaudeKiroState | undefined>;
  setServiceState: Setter<CopilotServiceState | undefined>;
  setAutoStartCopilotApiState: Setter<boolean | undefined>;
  setServerCommandsByThread: Setter<Record<string, Array<{ name: string; description?: string }>>>;
  setCliModelOptions: Setter<ModelOption[] | null>;
  setIdeContext: Setter<IdeContextMeta | undefined>;
  setWorkspaceMentions: Setter<WorkspaceMentionsState>;
  updateHistoryPage: (threadId: string, updater: (previous: HistoryPageState) => HistoryPageState) => void;
  armInitialHistoryTimeout: (threadId: string, requestId: string, delay: number) => void;
  expireInitialHistoryRequest: (threadId: string, requestId: string) => void;
  armRunSettleFallback: (threadId: string, runId: string, cancelled: boolean) => void;
  startRun: (threadId: string, sendFn: (runId: string) => void) => boolean;
  setThreadRunPhase: (threadId: string, phase: RunPhase, stage?: RunStage, queuePosition?: number) => void;
  setThreadRunning: (threadId: string, running: boolean) => void;
  cancelPendingSubmissions: (threadIdArg?: string) => void;
  projectForThreadId: (threadId: string) => string | undefined;
  normalizeSuggestions: (arr: unknown[] | undefined) => Array<{ prompt: string; text?: string }>;
};

/** Registers the status handlers on `b`, in the order runtime.ts registered them. */
export function registerStatusHandlers(b: ShinyBridge, deps: StatusHandlerDeps): void {
  const {
    inputId, usesClientPersistence, usesRunStateProtocol, currentThreadIdRef, deletedThreadIdsRef,
    activeRunsRef, activeTaskRunIdsRef, settledRunIdsRef, cancelledRunIdsRef, endedAgentCallsRef,
    actionAckRefs, historyLateRequestsRef, historyReplaceRequestsRef, sessionLoadStates, runPhaseMapRef,
    runStageMapRef, runSettlersRef, cliTurnRunsRef, settleCliTurnRef, warmingThreadsRef, diagnosticsMonitorRef,
    deliverTextRef, runRReviewBridgeRef, drainPendingSubmissionsRef, serviceStateRef, latestIdeRequest,
    latestWorkspaceRequest, claudeKiroBridge, copilotBridge, setUsageMap, setUsageHistoryMap, setAgentStateMap,
    setMessagesMap, setTaskMonitorState, setLatestTaskActivityIds, setRateLimitMap, setStatusTextMap,
    setApprovalQueueMap, setWarmingThreads, setWarmingResumingThreads, setCommands, setSuggestionsMap,
    setClaudeKiroState, setServiceState, setAutoStartCopilotApiState, setServerCommandsByThread,
    setCliModelOptions, setIdeContext, setWorkspaceMentions, updateHistoryPage, armInitialHistoryTimeout,
    expireInitialHistoryRequest, armRunSettleFallback, startRun, setThreadRunPhase, setThreadRunning,
    cancelPendingSubmissions, projectForThreadId, normalizeSuggestions,
  } = deps;
  // ── #1 用量/成本 ─────────────────────────────────────────────────────────
  b.onUsage((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    const receivedAt = Date.now();
    const finite = (value: unknown) => typeof value === "number" && Number.isFinite(value) ? value : undefined;
    setUsageMap((prev) => ({ ...prev, [tid]: {
      costUsd: d.costUsd, tokens: d.tokens, turns: d.turns, durationMs: d.durationMs, model: d.model,
      contextTokens: d.contextTokens,
      contextWindow: d.contextWindow,
      inputTokens: finite(d.inputTokens), cacheReadTokens: finite(d.cacheReadTokens),
      cacheWriteTokens: finite(d.cacheWriteTokens), receivedAt,
    } }));
    setUsageHistoryMap((prev) => ({ ...prev, [tid]: appendUsagePoint(prev[tid], {
      t: receivedAt, costUsd: finite(d.costUsd), tokens: finite(d.tokens), turns: finite(d.turns),
      durationMs: finite(d.durationMs), contextTokens: finite(d.contextTokens), contextWindow: finite(d.contextWindow),
      inputTokens: finite(d.inputTokens), cacheReadTokens: finite(d.cacheReadTokens), cacheWriteTokens: finite(d.cacheWriteTokens),
    }) }));
  });
  // ── Plan 36 Agent 共享状态(per-thread 快照)───────────────────────────────
  b.onStateSnapshot((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    setAgentStateMap((prev) => ({ ...prev, [tid]: d.state }));
  });
  // ── #2 子agent/Task 进度 ──────────────────────────────────────────────────
  b.onTask((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    if (isTaskTerminalStatus(d.status) && typeof d.toolUseId === "string" && d.toolUseId) {
      let ended = endedAgentCallsRef.current.get(tid);
      if (!ended) endedAgentCallsRef.current.set(tid, ended = new Set());
      ended.add(d.toolUseId);
      if (ended.size > 256) ended.delete(ended.values().next().value as string);
    }
    if (isTaskTerminalStatus(d.status)) {
      for (const [requestId, target] of actionAckRefs.current) {
        if (target.threadId !== tid || target.actionId !== `stoptask:${d.taskId}`) continue;
        if (target.timeoutId !== undefined) window.clearTimeout(target.timeoutId);
        actionAckRefs.current.delete(requestId);
        setMessagesMap((previous) => {
          const updated = (previous[tid] ?? []).map((message): ThreadMessageLike =>
            message.id === target.ackId
              ? { ...message, content: [{ type: "text", text: `✓ Task is ${d.status}.` }] }
              : message,
          );
          if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, tid, updated);
          return { ...previous, [tid]: updated };
        });
      }
    }
    setTaskMonitorState((previous) => reduceTaskMonitorEvent(previous, {
      threadId: tid,
      taskId: d.taskId,
      kind: d.kind,
      description: d.description,
      status: d.status,
      toolName: d.toolName,
      summary: d.summary,
      taskType: d.taskType,
      parentTaskId: d.parentTaskId,
      ownedBySubagent: d.ownedBySubagent,
      subagentType: d.subagentType,
      toolUseId: d.toolUseId,
      text: d.text,
      entries: d.entries,
      tasks: d.tasks,
    }));
    const activeRunId = activeTaskRunIdsRef.current[tid];
    if (
      activeRunId
      && (!d.runId || d.runId === activeRunId)
      && isTaskTerminalStatus(d.status)
    ) {
      setLatestTaskActivityIds((previous) => ({ ...previous, [tid]: d.taskId }));
    }
  });
  // ── #3 限流告警 ───────────────────────────────────────────────────────────
  b.onRateLimit((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    if (deletedThreadIdsRef.current.has(tid)) return;
    const limited = d.status && !/^(allowed|ok|none)$/i.test(d.status);
    setRateLimitMap((previous) => ({
      ...previous,
      [tid]: limited
        ? { status: d.status, resetsAt: d.resetsAt, utilization: d.utilization, type: d.type }
        : null,
    }));
  });
  // ── #4 系统状态行 ─────────────────────────────────────────────────────────
  b.onStatus((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    if (deletedThreadIdsRef.current.has(tid)) return;
    // OPT-012: a large first index build belongs to one pending initial
    // history request. It is shown in the history placeholder (not the
    // status line) and extends that request's timeout; the server delivers
    // the page when the build finishes. Without a pending request it is stale.
    if (d.status === "history-indexing" || d.status === "history-index-timeout" ||
        d.status === "history-reading" || d.status === "history-read-failed") {
      // Plan 193: the indexing status of a request whose 15 s wait already
      // expired (R was busy) puts that request back to waiting.
      const late = d.threadId ? historyLateRequestsRef.current.get(d.threadId) : undefined;
      if (late && d.status !== "history-index-timeout" &&
          d.status !== "history-read-failed" && d.threadId &&
          !historyReplaceRequestsRef.current.has(d.threadId) &&
          sessionLoadStates.current.get(d.threadId) === "unloaded") {
        historyLateRequestsRef.current.delete(d.threadId);
        historyReplaceRequestsRef.current.set(d.threadId, late);
        sessionLoadStates.current.set(d.threadId, "loading");
        updateHistoryPage(d.threadId, (previous) => ({ ...previous, reading: true, stalled: false, readFailed: false }));
      }
      const pending = d.threadId ? historyReplaceRequestsRef.current.get(d.threadId) : undefined;
      if (!pending && late && d.threadId && d.status === "history-read-failed") {
        updateHistoryPage(d.threadId, (previous) => ({ ...previous, readFailed: true }));
        return;
      }
      if (!pending) return;
      if (d.status === "history-indexing") {
        updateHistoryPage(tid, (previous) => ({ ...previous, indexing: true }));
        armInitialHistoryTimeout(tid, pending.requestId, HISTORY_INDEXING_TIMEOUT_MS);
        return;
      }
      // Plan 193: R is reading a large transcript; keep "Loading history…" and
      // wait as long as an index build may take.
      if (d.status === "history-reading") {
        armInitialHistoryTimeout(tid, pending.requestId, HISTORY_INDEXING_TIMEOUT_MS);
        return;
      }
      expireInitialHistoryRequest(tid, pending.requestId);
      // 0.5.8.9042: say that reading failed (Retry stays), not "taking longer".
      if (d.status === "history-read-failed") {
        updateHistoryPage(tid, (previous) => ({ ...previous, readFailed: true }));
        return;
      }
    }
    // Run-scoped statuses can arrive late from the CLI after done. Never let
    // them resurrect a terminal thread's status line; persistent statuses
    // (hooks, background work, compaction) remain independently visible.
    const statusKind = d.status === "status" && typeof d.text === "string"
      ? d.text
      : d.status;
    if (statusKind === "idle" || statusKind === "") {
      setStatusTextMap((previous) => ({ ...previous, [tid]: null }));
      return;
    }
    if (RUN_SCOPED_TRANSIENT_STATUSES.has(statusKind) &&
        !activeRunsRef.current.has(tid)) {
      setStatusTextMap((previous) => ({ ...previous, [tid]: null }));
      return;
    }
    const label = d.text || (statusKind === "thinking_tokens" ? "Thinking\u2026"
      : statusKind === "init" ? "Initializing\u2026" : statusKind);
    setStatusTextMap((previous) => ({ ...previous, [tid]: label ?? null }));
  });
  // Plan 207: the thread's reply kept running in the background after its page
  // left. Show it as running (Stop works through the usual cancel) and take its
  // live events: a run without a send. Its end (":done" by thread) settles it,
  // and the finished history replaces what streamed in.
  b.onApprovalQueue((data) => {
    const parsed = parseApprovalQueue(data);
    if (!parsed || deletedThreadIdsRef.current.has(parsed.threadId)) return;
    setApprovalQueueMap((previous) => {
      const before = previous[parsed.threadId];
      if (!parsed.entries.length) {
        if (!before) return previous;
        const next = { ...previous };
        delete next[parsed.threadId];
        return next;
      }
      return { ...previous, [parsed.threadId]: parsed.entries };
    });
  });
  // 0.5.9.9009: `source: "cli"` is a turn the CLI started by itself; R sends
  // running FALSE when it ends (Result, failure, the CLI closing).
  settleCliTurnRef.current = (tid: string) => {
    const turn = cliTurnRunsRef.current.get(tid);
    if (!turn) return;
    const settler = runSettlersRef.current[tid];
    if (activeTaskRunIdsRef.current[tid] !== turn.runId || !activeRunsRef.current.has(tid) ||
        settler?.runId !== turn.runId) {
      cliTurnRunsRef.current.delete(tid);
      return;
    }
    settler.settle(cancelledRunIdsRef.current[tid] === turn.runId);
  };
  b.onBackgroundRun((d) => {
    const tid = d.threadId;
    if (!tid || deletedThreadIdsRef.current.has(tid)) return;
    const cli = d.source === "cli";
    if (!d.running) {
      if (cli) settleCliTurnRef.current(tid);
      return;
    }
    if (activeRunsRef.current.has(tid)) return;
    const previousSettled = settledRunIdsRef.current[tid];
    if (!startRun(tid, () => undefined)) return;
    if (cli) cliTurnRunsRef.current.set(tid, { runId: activeTaskRunIdsRef.current[tid], previousSettled });
    if (usesRunStateProtocol) setThreadRunPhase(tid, "running", "streaming");
    diagnosticsMonitorRef.current?.record("run_state", { phase: "running" });
  });
  // ── 每线程冷启动指示 ──────────────────────────────────────────────────────
  b.onRunState((d) => {
    if (!d.threadId || !d.runId || deletedThreadIdsRef.current.has(d.threadId)) return;
    if (activeTaskRunIdsRef.current[d.threadId] !== d.runId) return;
    if (d.phase === "complete" || d.phase === "error" || d.phase === "cancelled") {
      armRunSettleFallback(d.threadId, d.runId, d.phase === "cancelled");
    }
    const previousPhase = runPhaseMapRef.current[d.threadId];
    const previousStage = runStageMapRef.current[d.threadId];
    if (previousPhase === "complete" || previousPhase === "error" || previousPhase === "cancelled") return;
    if (previousPhase === "running" && (d.phase === "queued" || d.phase === "connecting")) return;
    if (previousStage === "finalizing" && d.stage === "streaming") return;
    diagnosticsMonitorRef.current?.record("run_state", { phase: d.phase });
    if (d.stage === "streaming" || d.stage === "finalizing") {
      diagnosticsMonitorRef.current?.record("run_stage", { stage: d.stage });
    }
    setThreadRunPhase(d.threadId, d.phase, d.stage, d.queuePosition);
    if (d.phase === "running") setThreadRunning(d.threadId, true);
    if (d.phase === "complete" || d.phase === "error" || d.phase === "cancelled") {
      setThreadRunning(d.threadId, false);
    }
  });
  b.onWarming((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    if (d.active) warmingThreadsRef.current.add(tid); else warmingThreadsRef.current.delete(tid);
    setWarmingThreads((prev) => {
      const next = new Set(prev);
      if (d.active) next.add(tid); else next.delete(tid);
      return next;
    });
    setWarmingResumingThreads((prev) => {
      const next = new Set(prev);
      if (d.active && d.resuming) next.add(tid); else next.delete(tid);
      return next;
    });
  });
  // "Run in Console" 结果回流：自动提交一条消息把代码+输出报告给 Claude(Plan 21/A)。
  // Plan 163: when output review is available the user confirms (or edits) first.
  b.onConsoleResult((d) => {
    const threadId = d.threadId ?? currentThreadIdRef.current;
    const code = String(d?.code ?? "");
    const ok = d?.ok === true;
    const output = String(d?.output ?? "").trim();
    const body = ok
      ? (output || "(no visible output)")
      : [output, `Error: ${String(d?.error ?? "").trim()}`].filter(Boolean).join("\n");
    const project = d.project ?? projectForThreadId(threadId);
    const deliver = (shared: string) => {
      const text = [
        "I ran this in my R console:",
        "```r", code, "```",
        ok ? "Output:" : "It errored:",
        "```", shared, "```",
      ].join("\n");
      deliverTextRef.current?.(text, threadId, project);
    };
    const review = runRReviewBridgeRef.current;
    if (review) {
      review.reviewLocal({ threadId, code, text: body, isError: !ok }, (shared) => {
        if (shared !== null) deliver(shared);
      });
    } else {
      deliver(body);
    }
  });
  // 本地 skills 热更新(切换工作目录时 R 重载该项目 .claude 的 skills 并经 :commands 下发)。
  b.onCommands((d) => {
    setCommands(((d.commands ?? []) as CommandDef[]) ?? []);
  });
  // ── #5 命令自动发现 ───────────────────────────────────────────────────────
  // Plan 48B: R 端 on_suggestions(...) 经 :suggestions 频道随时推送 follow-up 建议。
  // Store by owner thread even when it is currently in the background.
  b.onSuggestions((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    if (deletedThreadIdsRef.current.has(tid)) return;
    setSuggestionsMap((previous) => ({
      ...previous,
      [tid]: normalizeSuggestions(d.suggestions as unknown[]),
    }));
  });
  if (claudeKiroBridge.current) {
    claudeKiroBridge.current.onStatus(setClaudeKiroState);
    claudeKiroBridge.current.act("ready");
  }
  if (copilotBridge.current) {
    copilotBridge.current.onStatus((next) => {
      serviceStateRef.current = next;
      setServiceState(next);
      setAutoStartCopilotApiState(next.autoStart);
      if (next.status === "disabled") cancelPendingSubmissions();
      if (next.status === "ready") queueMicrotask(() => drainPendingSubmissionsRef.current());
    });
    // The addin-owned R service does not start until this status subscriber is
    // installed, so no initial checking/starting/ready publication can be lost.
    copilotBridge.current.sendReady();
  }
  b.onServerCommands((d) => {
    const tid = d.threadId ?? currentThreadIdRef.current;
    const cmds = (d.commands ?? []) as Array<Record<string, unknown>>;
    const mapped = cmds.map((c) => ({
      name: String(c.name ?? c.command ?? ""),
      description: (c.description ?? c.summary) as string | undefined,
    })).filter((c) => c.name);
    setServerCommandsByThread((previous) => ({ ...previous, [tid]: mapped }));
    const models = parseServerModelOptions((d as { models?: unknown }).models);
    if (models) setCliModelOptions(models);
  });
  b.onIdeContext((data) => {
    if (!data.requestId || data.requestId !== latestIdeRequest.current) return;
    if (data.threadId && data.threadId !== currentThreadIdRef.current) return;
    setIdeContext(data);
  });
  b.onWorkspaceResults((data) => {
    if (!data.requestId || data.requestId !== latestWorkspaceRequest.current) return;
    if (data.threadId && data.threadId !== currentThreadIdRef.current) return;
    // 0.5.8.9042: `indexing` — the project's file list is still being built
    // off the R main loop; the same request gets the results when it is done.
    setWorkspaceMentions((prev) => ({
      ...prev, items: Array.isArray(data.items) ? data.items : [], loading: false,
      indexing: data.indexing === true,
    }));
  });
}
