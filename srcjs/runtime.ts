// useShinyRuntime — ExternalStoreRuntime + 多线程 + localStorage 持久化

import { useMcpStatus, type McpActionResult } from "./mcp-status";
import { appendUsagePoint, useContextView, type UsagePoint } from "./context-view";
import { useRef, useCallback, useState, useEffect, useMemo, type SetStateAction } from "react";
import { flushSync } from "react-dom";
import {
  useExternalStoreRuntime, WebSpeechDictationAdapter, WebSpeechSynthesisAdapter,
  SimpleTextAttachmentAdapter, CompositeAttachmentAdapter, type CreateAttachment,
} from "@assistant-ui/react";
import { ResizingImageAttachmentAdapter } from "./image-attachment-adapter";
import { FileAttachmentAdapter } from "./file-attachment-adapter";
import type {
  ThreadMessageLike,
  ThreadMessage,
  AppendMessage,
  ExternalStoreThreadData,
  StartRunConfig,
  FeedbackAdapter,
} from "@assistant-ui/core";
import { createShinyBridge } from "./bridge";
import {
  createDiagnosticsMonitor,
  diagnosticsConfigKey,
  historySnapshotMetrics,
  parseDiagnosticsConfig,
  type DiagnosticsMonitor,
  type HistorySnapshotOutcome,
} from "./diagnostics";
import type {
  ShinyBridge, SessionsPayload, ProactiveMessagesPayload, IdeContextMeta, WorkspaceMentionItem,
  AttachmentData, QuoteInfo, RunPhase, RunStage, AutoContinueKind, RunCallbacks,
} from "./bridge";
import {
  createCopilotServiceBridge,
  parseCopilotServiceAddon,
} from "./copilot-service-addon";
import type {
  CopilotServiceBridge,
  CopilotServiceState,
} from "./copilot-service-addon";
import {
  createClaudeKiroBridge,
  parseClaudeKiroAddon,
  type ClaudeKiroBridge,
  type ClaudeKiroState,
} from "./claude-kiro-addon";
import {
  createMemoryMonitorBridge,
  parseMemoryMonitorAddon,
  type MemoryGuardState,
  type MemoryMonitorBridge,
  type MemoryMonitorFrame,
  type MemoryMonitorSample,
} from "./memory-monitor-addon";
import { appendBackendPoint, backendPoint, type BackendPoint } from "./performance-model";
import {
  createRunRReviewBridge,
  parseRunRReviewAddon,
  type RunRReviewBridge,
} from "./run-r-review-addon";
import {
  createDiagnosticsSettingsBridge,
  parseDiagnosticsSettingsAddon,
  parseDiagnosticsLaunchConfig,
  type DiagnosticsSettingsBridge,
  type DiagnosticsSettingsSnapshot,
  type DiagnosticsSettingField,
  type DiagnosticsSettingValue,
} from "./diagnostics-settings-addon";
import {
  createPerformanceOrbController,
  type PerformanceOrbController,
} from "./performance-orb";
import { buildChecklistSnapshot } from "./checklist-reducer";
import {
  createTaskMonitorState,
  isTaskTerminalStatus,
  failTaskStop,
  reduceTaskMonitorEvent,
  requestTaskStop,
  selectBackgroundActivity,
  selectThreadTaskMonitor,
} from "./task-monitor";
import { detectInterruptedTurn, isContinueText, type InterruptedTurn } from "./interrupted-turn";
import { createDesktopNotifier, parseDesktopNotifyAddon, type DesktopNotifier } from "./desktop-notify";
import { parseConnectionRecoveryAddon, takeConnectionGap } from "./connection-recovery";
import { effectiveModelOptions, parseServerModelOptions, type ModelOption } from "./model-options";
import {
  normalizeAssistantTextSize,
  type AssistantTextSize,
  type PermissionModeOption,
  type PermissionModeState,
} from "./shiny-config-context";
import {
  storageKey, makeThreadId, markStaleToolCalls, stripAttachmentData,
  mergePendingUiMessages, markToolApprovalSubmitted, reuseUnchangedMessages,
  extractAttachments, expandSlashCommands, applyEdit, matchSlashAction,
  resolveToolFileReference,
  resolveAgentLabel,
} from "./helpers";
import {
  A2uiProtocolController,
  classifyCanonicalPart,
  getCanonicalA2uiMarker,
  makeA2uiValidationFeedback,
  normalizeCanonicalA2uiPart,
  toPresentA2uiPart,
  type A2uiCheckpoint,
} from "./a2ui/protocol";
import { projectPartialWriteArgs } from "./tool-views/partial-tool-args";
import { adoptLocalAliases, projectLabel, reuseThreadMetadata, sessionsToWorkspaceThreads } from "./workspace-threads";
import { createLazyToolResultClient, type LazyToolResultClient } from "./lazy-tool-result";
import { createLazyFullTextClient, type LazyFullTextClient } from "./lazy-full-text";
import { createFileReferenceClient, type FileReferenceClient, type FileReferenceView } from "./file-reference";
import { createFilePreviewClient, type FilePreviewClient } from "./file-preview";
import { parsePdfjsConfig } from "./document-preview";
import { createProjectTreeClient, type ProjectTreeClient } from "./project-tree";
import { createTaskOutputClient, type TaskOutputClient } from "./task-output";
import { agentLogFiles, createTurnFilesStore, turnEditPaths, turnSummaries, type TurnFilesStore } from "./turn-files";
import { createFileOpenClient } from "./file-open";
import { initialRestoreTarget, type PageView } from "./viewer-restore";
import { ComposerDrafts, DRAFT_ATTACHMENT_MAX_BYTES, type DraftAttachment } from "./composer-drafts";
import { useNetworkWatch, type RecordFn } from "./network-watch";
import { parseApprovalQueue, type ApprovalQueueEntry } from "./approval-dock";
import { composerTextWithQueued, createMessageQueueStore, type MessageQueueStore } from "./message-queue";
import { createComposerPrewarm, type ComposerPrewarm } from "./composer-prewarm";
import {
  AppMessageRepository,
  BROWSER_MESSAGE_WINDOW,
  boundBrowserMessages,
} from "./message-repository";
import {
  appendNewerPage,
  appendsMessages,
  initPageWindow,
  nextNewer,
  prependOlderPage,
  reattach,
  replaceLatest,
  restoreTail,
  trimHead,
  windowHead,
  withHeadCursor,
  type HistoryCursor,
  type PageWindow,
} from "./message-window-pages";

const EMPTY_APPROVAL_QUEUE: ApprovalQueueEntry[] = [];

// 0.5.9.9001: marks a messages-map update that moves the history window itself
// (older/newer page, history replace, jump to latest). Other updates that add
// messages to a detached thread first restore its newest messages.
const WINDOW_OP = Symbol("aui-window-op");
type MessagesMapAction<T> = T | ((previous: T) => T);
function windowOp<T>(action: (previous: T) => T): MessagesMapAction<T> {
  (action as unknown as Record<symbol, boolean>)[WINDOW_OP] = true;
  return action;
}

const RUN_SCOPED_TRANSIENT_STATUSES = new Set([
  "thinking_tokens",
  "requesting",
  // Every CLI turn starts with a system init, also background wake-ups after
  // the reply finished; it must not stay as "Initializing…" (Plan 192 polish).
  "init",
]);

const BROWSER_INACTIVE_THREAD_WINDOWS = 8;

// ── 持久化 key ──────────────────────────────────────────────────────────────

function loadThreads(inputId: string, enabled: boolean): ExternalStoreThreadData<"regular">[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, "threads"));
    return raw ? JSON.parse(raw) : [];
  } catch {
    return [];
  }
}

function saveThreads(inputId: string, enabled: boolean, threads: ExternalStoreThreadData<"regular">[]) {
  if (!enabled) return;
  try {
    localStorage.setItem(storageKey(inputId, "threads"), JSON.stringify(threads));
  } catch (e) {
    console.warn("[shinyAssistantUI] saveThreads failed:", e);
  }
}

function loadArchivedThreads(inputId: string, enabled: boolean): ExternalStoreThreadData<"archived">[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, "archived"));
    return raw ? JSON.parse(raw) : [];
  } catch {
    return [];
  }
}

function saveArchivedThreads(inputId: string, enabled: boolean, threads: ExternalStoreThreadData<"archived">[]) {
  if (!enabled) return;
  try {
    localStorage.setItem(storageKey(inputId, "archived"), JSON.stringify(threads));
  } catch (e) {
    console.warn("[shinyAssistantUI] saveArchivedThreads failed:", e);
  }
}

// 把所有未完成（result === undefined）的 tool-call part 标记为中断。
// markStaleToolCalls 已抽到 ./helpers，此处仅保留 localStorage 读写包装。

function loadMessages(inputId: string, enabled: boolean, threadId: string): ThreadMessageLike[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, `msgs:${threadId}`));
    if (!raw) return [];
    const msgs = JSON.parse(raw) as ThreadMessageLike[];
    // Any tool-call part without a result is stale (session ended mid-run) — mark as interrupted
    return boundBrowserMessages(
      markStaleToolCalls(msgs, "Session ended").messages,
    );
  } catch {
    return [];
  }
}

// 落盘前剥离附件大体积 base64 data（stripAttachmentData 已抽到 ./helpers）。
function saveMessages(inputId: string, enabled: boolean, threadId: string, msgs: ThreadMessageLike[]) {
  if (!enabled) return;
  try {
    const slim = stripAttachmentData(boundBrowserMessages(msgs));
    localStorage.setItem(storageKey(inputId, `msgs:${threadId}`), JSON.stringify(slim));
  } catch (e) {
    // 配额超限等：不再完全静默，至少告警（数据仅当前会话内存可见，刷新丢失）
    console.warn(`[shinyAssistantUI] saveMessages failed (thread ${threadId}):`, e);
  }
}

function deleteMessages(inputId: string, enabled: boolean, threadId: string) {
  if (!enabled) return;
  try {
    localStorage.removeItem(storageKey(inputId, `msgs:${threadId}`));
  } catch {}
}

function loadA2uiCheckpoint(inputId: string, enabled: boolean, threadId: string): unknown {
  if (!enabled) return undefined;
  try {
    const raw = localStorage.getItem(storageKey(inputId, `a2ui-checkpoint:${threadId}`));
    return raw ? JSON.parse(raw) : undefined;
  } catch {
    return undefined;
  }
}

function saveA2uiCheckpoint(
  inputId: string,
  enabled: boolean,
  threadId: string,
  checkpoint: A2uiCheckpoint | undefined,
) {
  if (!enabled || !checkpoint) return;
  try {
    localStorage.setItem(
      storageKey(inputId, `a2ui-checkpoint:${threadId}`),
      JSON.stringify(checkpoint),
    );
  } catch (error) {
    console.warn(`[shinyAssistantUI] save A2UI checkpoint failed (thread ${threadId}):`, error);
  }
}

function pruneStoredMessages(inputId: string, enabled: boolean, retainedIds: ReadonlySet<string>) {
  if (!enabled) return;
  try {
    const prefix = storageKey(inputId, "msgs:");
    const victims: string[] = [];
    for (let index = 0; index < localStorage.length; index += 1) {
      const key = localStorage.key(index);
      if (!key?.startsWith(prefix)) continue;
      if (!retainedIds.has(key.slice(prefix.length))) victims.push(key);
    }
    for (const key of victims) localStorage.removeItem(key);
  } catch {}
}

// makeThreadId / extractAttachments / expandSlashCommands 已抽到 ./helpers

// ── hook ────────────────────────────────────────────────────────────────────

type CommandDef = { name: string; description: string; prompt: string; category?: string };
type ActionItemDef = { id: string; command?: string; label?: string; section?: string; description?: string };
type CompactPhase = "starting" | "compacting" | "complete" | "error";
export type BlockingAction = {
  kind: "compact";
  phase: "starting" | "compacting";
  startedAt: number;
  message?: string;
};
type CompactActionProgress = {
  kind: "compact";
  phase: CompactPhase;
  startedAt: number;
  message?: string;
};

const COMPACT_CLIENT_TIMEOUT_MS = 185_000;
const TASK_STOP_CONFIRM_TIMEOUT_MS = 15_000;
// After the backend reports a run terminal (run-state), its :done/:error follows
// in the same flush. Settle locally only if it is missing after this grace; a
// cancelled run gets longer because the backend drains up to 10 s after Stop.
const RUN_SETTLE_GRACE_MS = 3_000;
// 0.5.9.9009: R marks the last message of a snapshot taken while a turn still
// runs (`custom.stillRunning`).
const lastMessageStillRunning = (messages: readonly unknown[]): boolean => {
  const last = messages[messages.length - 1] as
    { metadata?: { custom?: { stillRunning?: unknown } } } | undefined;
  return last?.metadata?.custom?.stillRunning === true;
};
const RUN_SETTLE_CANCELLED_GRACE_MS = 15_000;
// Initial history request timeout, and the extended wait once the server
// reports a background index build (server cap: history_index_max_wait, 600 s).
const HISTORY_REQUEST_TIMEOUT_MS = 15_000;
const HISTORY_INDEXING_TIMEOUT_MS = 660_000;
// 0.5.8.9042: a delete waits for the server's result at most this long
// (server cap for reading a large transcript: history_sdk_max_wait, 180 s).
const DELETE_RESULT_TIMEOUT_MS = 240_000;
const DELETE_FAILED_SHOWN_MS = 6_000;

const isCompactPhase = (value: unknown): value is CompactPhase =>
  value === "starting" || value === "compacting" || value === "complete" || value === "error";
const diagnosticsTextEncoder = new TextEncoder();
const diagnosticsUtf8Bytes = (value: string) => diagnosticsTextEncoder.encode(value).byteLength;

export function useShinyRuntime(inputId: string, config: Record<string, unknown>) {
  const diagnosticsKey = diagnosticsConfigKey(config?.diagnostics);
  const usesRunStateProtocol = config?.run_state_protocol === 1;
  const configuredPersistence = config?.persistence;
  const persistence = configuredPersistence === "server" || configuredPersistence === "none"
    ? configuredPersistence
    : "client";
  const usesClientPersistence = persistence === "client";
  const deleteProtocol = config?.delete_session_protocol === 1;
  const workspaceMode = config?.workspace_mode === true;
  const initialSelectedProject = typeof config?.working_dir === "string" ? config.working_dir : "";
  const workingDirRef = useRef(initialSelectedProject);
  const threadProjectsRef = useRef(new Map<string, string>());
  const projectForThreadId = useCallback((threadId: string): string | undefined => {
    if (!workspaceMode) return undefined;
    return threadProjectsRef.current.get(threadId) || workingDirRef.current || undefined;
  }, [workspaceMode]);

  // 从 config 提取 commands（本地 skills），用于 /commandName → cmd.prompt 展开 + slash 菜单。
  // 用 state 而非 useMemo：切换工作目录时 R 会重载该项目的 skills 并经 :commands 热更新。
  const [commands, setCommands] = useState<CommandDef[]>(
    () => (config?.commands as CommandDef[] | undefined) ?? [],
  );
  const actionItems = useMemo(
    () => (config?.action_items as ActionItemDef[] | undefined) ?? [],
    [config],
  );
  const permissionCapability = useMemo(() => {
    const capabilities = config?.ui_capabilities as Record<string, unknown> | undefined;
    const raw = capabilities?.permission_mode as
      | { value?: unknown; options?: unknown }
      | undefined;
    if (typeof raw?.value !== "string" || !Array.isArray(raw.options)) return undefined;
    const options = raw.options.filter((option): option is PermissionModeOption => {
      if (!option || typeof option !== "object") return false;
      const candidate = option as Record<string, unknown>;
      return typeof candidate.value === "string" && typeof candidate.label === "string";
    });
    return { value: raw.value, options };
  }, [config]);
  // 思考强度能力（B3）：与 permission 同形状的 {value, options}。
  const thinkingCapability = useMemo(() => {
    const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
    const raw = caps?.thinking as { value?: unknown; options?: unknown } | undefined;
    if (typeof raw?.value !== "string" || !Array.isArray(raw.options)) return undefined;
    const options = raw.options.filter((option): option is PermissionModeOption => {
      if (!option || typeof option !== "object") return false;
      const c = option as Record<string, unknown>;
      return typeof c.value === "string" && typeof c.label === "string";
    });
    return { value: raw.value, options };
  }, [config]);
  // 模型能力（#1 /model）：与 thinking 同形状 {value, options}。
  const modelCapability = useMemo(() => {
    const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
    const raw = caps?.model as { value?: unknown; options?: unknown } | undefined;
    if (typeof raw?.value !== "string" || !Array.isArray(raw.options)) return undefined;
    const options = raw.options.filter((option): option is PermissionModeOption => {
      if (!option || typeof option !== "object") return false;
      const c = option as Record<string, unknown>;
      return typeof c.value === "string" && typeof c.label === "string";
    });
    return { value: raw.value, options };
  }, [config]);
  const capabilityContract = useMemo(() => {
    const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
    if (caps?.contract_version !== 1) return { ide: false, workspace: false };
    const ide = caps.ide_context as Record<string, unknown> | undefined;
    const workspace = caps.workspace_mentions as Record<string, unknown> | undefined;
    return {
      ide: ide?.submit === true && ide?.preview === true,
      workspace: workspace?.search === true,
    };
  }, [config]);
  // 懒初始化：避免每次 render 都调用 createShinyBridge（会重复注册 Shiny handler
  // 覆盖旧的，但 useRef 还是返回第一个 bridge，导致 handler 和 callbacks 对应的闭包不一致）
  const bridge = useRef<ShinyBridge>(null!);
  if (!bridge.current) {
    bridge.current = createShinyBridge(inputId);
  }
  // 0.5.8.9056 (Plan 214): desktop notifications (addin only; off by default and
  // every call returns at once while off). Titles and the thread switch read refs
  // filled in later in this hook.
  const notifyThreadTitlesRef = useRef<(threadId: string) => string | undefined>(() => undefined);
  const notifyActivateRef = useRef<(threadId: string) => void>(() => undefined);
  const desktopNotifierRef = useRef<DesktopNotifier | null | undefined>(undefined);
  if (desktopNotifierRef.current === undefined) {
    desktopNotifierRef.current = parseDesktopNotifyAddon(config) && typeof window !== "undefined"
      ? createDesktopNotifier({
        inputId,
        win: window as never,
        storage: (() => { try { return window.localStorage; } catch { return undefined; } })(),
        getThreadTitle: (threadId) => notifyThreadTitlesRef.current(threadId),
        getAgentLabel: () => resolveAgentLabel(config),
        onActivate: (threadId) => notifyActivateRef.current(threadId),
        // Notify mode "other": events of a conversation this page does not show.
        getShownThread: () => currentThreadIdRef.current,
      })
      : null;
  }
  useEffect(() => () => desktopNotifierRef.current?.dispose(), []);
  const diagnosticsMonitorRef = useRef<DiagnosticsMonitor | null>(null);
  useEffect(() => {
    const parsed = parseDiagnosticsConfig(config?.diagnostics);
    if (!parsed || diagnosticsConfigKey(parsed) !== diagnosticsKey) {
      diagnosticsMonitorRef.current = null;
      return;
    }
    const monitor = createDiagnosticsMonitor(
      parsed,
      (batch) => bridge.current.sendDiagnostics(batch),
    );
    diagnosticsMonitorRef.current = monitor;
    // Plan 194: the previous page lost its connection; report how long the gap was.
    if (parseConnectionRecoveryAddon(config)) {
      const gap = takeConnectionGap(
        (() => { try { return window.sessionStorage; } catch { return undefined; } })(),
        Date.now(),
      );
      if (gap) monitor.record("connection_gap", gap);
    }
    return () => {
      if (diagnosticsMonitorRef.current === monitor) diagnosticsMonitorRef.current = null;
      monitor.close();
    };
  }, [diagnosticsKey]); // config identity is intentionally excluded; key contains every validated primitive.
  // Plan 212: heartbeat + network events around a blank Viewer (Job only). Events
  // wait in browser storage until the diagnostics monitor exists.
  const networkRecordRef = useRef<() => RecordFn | undefined>(() => undefined);
  networkRecordRef.current = () => {
    const monitor = diagnosticsMonitorRef.current;
    return monitor ? (event, metrics) => monitor.record(event, metrics) : undefined;
  };
  useNetworkWatch(inputId, config, networkRecordRef);
  const lazyToolResults = useRef<LazyToolResultClient>(null!);
  const lazyFullText = useRef<LazyFullTextClient>(null!);
  if (!lazyToolResults.current) {
    lazyToolResults.current = createLazyToolResultClient(
      (request) => bridge.current.requestToolResultChunk(request),
    );
    lazyFullText.current = createLazyFullTextClient(
      (request) => bridge.current.requestToolResultChunk(request),
    );
    // One chunk channel; each client accepts only its own pending requestIds.
    bridge.current.onToolResultChunk((chunk) => {
      lazyToolResults.current.accept(chunk);
      lazyFullText.current.accept(chunk);
    });
  }
  const fileReferenceClient = useRef<FileReferenceClient>(null!);
  if (!fileReferenceClient.current) {
    fileReferenceClient.current = createFileReferenceClient((request) => bridge.current.resolveFiles(request));
    bridge.current.onFileReferences((data) => fileReferenceClient.current.accept(data));
  }
  useEffect(() => () => fileReferenceClient.current.clear(), []);
  // 0.5.8.9003 (LOCAL-016): file content for the inspector's Files tab.
  const filePreviewClient = useRef<FilePreviewClient>(null!);
  if (!filePreviewClient.current) {
    filePreviewClient.current = createFilePreviewClient((request) => bridge.current.requestFilePreview(request));
    bridge.current.onFilePreview((data) => filePreviewClient.current.accept(data));
  }
  useEffect(() => () => filePreviewClient.current.clear(), []);
  // 0.5.8.9020: files changed by commands in a turn (git, checked once per turn).
  const turnFilesStore = useRef<TurnFilesStore>(null!);
  if (!turnFilesStore.current) {
    turnFilesStore.current = createTurnFilesStore((request) => bridge.current.requestTurnFiles(request));
    bridge.current.onTurnFiles((data) => turnFilesStore.current.accept(data));
  }
  useEffect(() => () => turnFilesStore.current.clear(), []);
  const turnFilesEnabledRef = useRef(false);
  turnFilesEnabledRef.current = config?.turn_files_protocol === 1;
  // Page-clock start of each thread's current turn (the check keeps files newer than it).
  const turnStartedAtRef = useRef<Record<string, number>>({});
  // 0.5.8.9011: directory listings for the inspector's Project tab.
  const projectTreeClient = useRef<ProjectTreeClient>(null!);
  if (!projectTreeClient.current) {
    projectTreeClient.current = createProjectTreeClient((request) => bridge.current.requestProjectTree(request));
    bridge.current.onProjectTree((data) => projectTreeClient.current.accept(data));
  }
  useEffect(() => () => projectTreeClient.current.clear(), []);
  // LOCAL-018: output tails of background shells for the activity rows.
  const taskOutputClient = useRef<TaskOutputClient>(null!);
  if (!taskOutputClient.current) {
    taskOutputClient.current = createTaskOutputClient((request) => bridge.current.requestTaskOutput(request));
    bridge.current.onTaskOutput((data) => taskOutputClient.current.accept(data));
  }
  useEffect(() => () => taskOutputClient.current.clear(), []);
  const fileOpenClient = useRef<ReturnType<typeof createFileOpenClient>>(null!);
  if (!fileOpenClient.current) {
    fileOpenClient.current = createFileOpenClient((request) => bridge.current.sendOpenFile(
      request.path, request.line, request.threadId, request.project, request.requestId,
    ));
    bridge.current.onFileOpenResult((data) => fileOpenClient.current.accept(data));
  }
  useEffect(() => () => fileOpenClient.current.clear(), []);
  const copilotServiceConfig = useMemo(() => parseCopilotServiceAddon(config), [config]);
  const copilotBridge = useRef<CopilotServiceBridge | null>(null);
  const claudeKiroInitial = useMemo(() => parseClaudeKiroAddon(config), [config]);
  const claudeKiroBridge = useRef<ClaudeKiroBridge | null>(null);
  if (claudeKiroInitial && !claudeKiroBridge.current) {
    claudeKiroBridge.current = createClaudeKiroBridge(inputId);
  }
  const [claudeKiroState, setClaudeKiroState] = useState<ClaudeKiroState | undefined>(
    () => claudeKiroInitial,
  );
  if (copilotServiceConfig && !copilotBridge.current) {
    copilotBridge.current = createCopilotServiceBridge(inputId);
  }
  const memoryMonitorConfig = useMemo(() => parseMemoryMonitorAddon(config), [config]);
  const memoryMonitorKey = memoryMonitorConfig
    ? [memoryMonitorConfig.version, memoryMonitorConfig.ownerSeed, memoryMonitorConfig.lastRevision].join("|")
    : "";
  const memoryMonitorBridgeRef = useRef<MemoryMonitorBridge | null>(null);
  // Plan 163: one review bridge per widget; created when the addin advertises it.
  const runRReviewConfig = useMemo(() => parseRunRReviewAddon(config), [config]);
  const runRReviewBridgeRef = useRef<RunRReviewBridge | null>(null);
  if (runRReviewConfig && !runRReviewBridgeRef.current) {
    runRReviewBridgeRef.current = createRunRReviewBridge(inputId, runRReviewConfig);
  }
  useEffect(() => () => {
    runRReviewBridgeRef.current?.dispose();
    runRReviewBridgeRef.current = null;
  }, [inputId]);
  const diagnosticsSettingsConfig = useMemo(() => parseDiagnosticsSettingsAddon(config), [config]);
  const diagnosticsLaunchConfig = useMemo(() => parseDiagnosticsLaunchConfig(config), [config]);
  const diagnosticsSettingsKey = diagnosticsSettingsConfig
    ? JSON.stringify(diagnosticsSettingsConfig)
    : "";
  const diagnosticsSettingsBridgeRef = useRef<DiagnosticsSettingsBridge | null>(null);

  // 0.5.9.9001: whether older/newer pages exist (and their cursors) lives in the
  // thread's page window (messageWindowsRef), not here.
  type HistoryPageState = {
    reading: boolean;
    loadingOlder: boolean;
    loadingNewer?: boolean;
    // OPT-012: the server is building a large transcript index for the
    // pending initial request; the request outlives the normal timeout.
    indexing: boolean;
    // Plan 193: the initial request outlived its 15 s wait; the late reply is
    // still accepted and the user can retry.
    stalled?: boolean;
    // 0.5.8.9042: R could not read the history ("history-read-failed").
    readFailed?: boolean;
    // 0.5.8.9036: the older-page request outlived its 15 s wait (its late reply
    // is still accepted), or R said why it could not read the page.
    olderStalled?: boolean;
    olderError?: string;
  };
  const emptyHistoryPage: HistoryPageState = {
    reading: false, loadingOlder: false, indexing: false, stalled: false, readFailed: false,
  };
  const [historyPageStates, setHistoryPageStates] = useState<Record<string, HistoryPageState>>({});
  const historyPageStatesRef = useRef<Record<string, HistoryPageState>>({});
  const updateHistoryPage = useCallback((
    threadId: string,
    updater: (previous: HistoryPageState) => HistoryPageState,
  ) => {
    const next = updater(historyPageStatesRef.current[threadId] ?? emptyHistoryPage);
    historyPageStatesRef.current = { ...historyPageStatesRef.current, [threadId]: next };
    setHistoryPageStates(historyPageStatesRef.current);
  }, []);

  // 历史 session 的 lazy-load 状态。只有收到 :load-thread 才进入 loaded；
  // loading 用于阻止重复点击发起并发请求，超时后退回 unloaded 允许重试。
  const sessionLoadStates = useRef(new Map<string, "unloaded" | "loading" | "loaded">());
  const serverSessionIdsRef = useRef(new Set<string>());
  // Protect live in-memory turns from an older transcript snapshot.
  const activeRunsRef = useRef<Set<string>>(new Set());
  const deletedThreadIdsRef = useRef<Set<string>>(new Set());
  // 0.5.8.9042: conversations whose delete the server has not answered yet
  // ("deleting") or refused ("failed", shown for a few seconds). The row stays
  // in the list until the answer (`<id>:delete-session-result`).
  const [deletingThreads, setDeletingThreads] = useState<Record<string, "deleting" | "failed">>({});
  const deleteRequestsRef = useRef<Map<string, { threadId: string; timer: number }>>(new Map());
  const activeTaskRunIdsRef = useRef<Record<string, string>>({});
  const settledRunIdsRef = useRef<Record<string, string>>({});
  const cancelledRunIdsRef = useRef<Record<string, string>>({});
  const runErrorNoticesRef = useRef(new Map<string, {
    runId: string; message: ThreadMessageLike & { id: string };
  }>());
  const knownThreadIdsRef = useRef(new Set<string>());
  const proactiveRevisionsRef = useRef(new Map<string, number>());
  const proactiveBeforeSessionsRef = useRef(new Map<string, ProactiveMessagesPayload[]>());
  const proactiveAfterRunRef = useRef(new Map<string, ProactiveMessagesPayload>());
  const proactiveSkipNextHistoryRefreshRef = useRef(new Set<string>());
  const hasSessionsSnapshotRef = useRef(false);
  const runSeqRef = useRef<Record<string, number>>({});
  const historyRequestSeqRef = useRef(0);
  const a2uiGenerationRef = useRef<Record<string, number>>({});
  const historyReplaceRequestsRef = useRef(new Map<string, {
    requestId: string; runSeq: number; a2uiGeneration: number;
  }>());
  const historyOlderRequestsRef = useRef(new Map<string, string>());
  // 0.5.9.9001: the cursor each pending older page was asked with (it re-reads the
  // page after the window evicted it), and the pending newer page per thread.
  const historyOlderFetchRef = useRef(new Map<string, HistoryCursor>());
  const historyNewerRequestsRef = useRef(new Map<string, { requestId: string; fetch: HistoryCursor }>());
  const newerPageTimers = useRef(new Map<string, number>());
  // Per-thread sliding window over history pages (message-window-pages.ts).
  const messageWindowsRef = useRef(new Map<string, PageWindow>());
  // Threads whose shown window is being rewritten (edit, reload): no reattach.
  const rewritingThreadsRef = useRef(new Set<string>());
  const endDetachedWindow = useCallback((threadId: string) => {
    const pageWindow = messageWindowsRef.current.get(threadId);
    if (!pageWindow?.tail) return;
    messageWindowsRef.current.set(threadId, { ...pageWindow, newer: [], tail: null });
    historyNewerRequestsRef.current.delete(threadId);
  }, []);
  // Plan 193: initial requests whose wait expired. R may only have been busy, so
  // their reply (or indexing status) is still accepted until a newer request.
  const historyLateRequestsRef = useRef(new Map<string, {
    requestId: string; runSeq: number; a2uiGeneration: number;
  }>());
  const historyRequiresRequestIdRef = useRef(new Set<string>());
  const sessionLoadRetryTimers = useRef(new Map<string, number>());
  const olderPageRetryTimers = useRef(new Map<string, number>());
  // Remove all request correlation before a thread disappears. Any response
  // carrying its old requestId will then be ignored by onLoadThread.
  const clearNewerRequest = useCallback((threadId: string) => {
    const timer = newerPageTimers.current.get(threadId);
    if (timer !== undefined) window.clearTimeout(timer);
    newerPageTimers.current.delete(threadId);
    historyNewerRequestsRef.current.delete(threadId);
  }, []);
  const clearThreadHistoryTracking = useCallback((threadId: string) => {
    clearNewerRequest(threadId);
    historyOlderFetchRef.current.delete(threadId);
    const retryTimer = sessionLoadRetryTimers.current.get(threadId);
    if (retryTimer !== undefined) window.clearTimeout(retryTimer);
    const olderTimer = olderPageRetryTimers.current.get(threadId);
    if (olderTimer !== undefined) window.clearTimeout(olderTimer);
    sessionLoadRetryTimers.current.delete(threadId);
    olderPageRetryTimers.current.delete(threadId);
    historyReplaceRequestsRef.current.delete(threadId);
    historyOlderRequestsRef.current.delete(threadId);
    historyLateRequestsRef.current.delete(threadId);
    historyRequiresRequestIdRef.current.add(threadId);
    sessionLoadStates.current.delete(threadId);
    serverSessionIdsRef.current.delete(threadId);
    if (threadId in historyPageStatesRef.current) {
      const next = { ...historyPageStatesRef.current };
      delete next[threadId];
      historyPageStatesRef.current = next;
      setHistoryPageStates(next);
    }
  }, []);
  const currentThreadIdRef = useRef<string>("");
  // 稳定 ref，供注册一次的 onSessions 回调读取当前 threadId（绕过 stale closure）
  // 本次 React 实例（页面加载后）新建的线程 ID 集合。
  // onSessions 到达时用 server 列表替换 localStorage 线程，但保留这些本地新建线程，
  // 避免把用户正在进行的对话丢掉。
  const thisSessionThreadIds = useRef(new Set<string>());
  // Plan 209: threads that sent a thread-scoped action (mode, model, thinking, MCP…).
  const actionThreadIdsRef = useRef(new Set<string>());
  // Expire one pending initial history request. A matching late response after
  // expiry is ignored (requestId no longer pending) and a revisit retries.
  const expireInitialHistoryRequest = useCallback((threadId: string, requestId: string) => {
    const pending = historyReplaceRequestsRef.current.get(threadId);
    if (pending?.requestId !== requestId) return;
    historyReplaceRequestsRef.current.delete(threadId);
    historyRequiresRequestIdRef.current.add(threadId);
    if (sessionLoadStates.current.get(threadId) === "loading") {
      sessionLoadStates.current.set(threadId, "unloaded");
      historyLateRequestsRef.current.set(threadId, pending);
      updateHistoryPage(threadId, (previous) => ({
        ...previous, reading: false, indexing: false, stalled: true,
      }));
    }
    const timer = sessionLoadRetryTimers.current.get(threadId);
    if (timer !== undefined) window.clearTimeout(timer);
    sessionLoadRetryTimers.current.delete(threadId);
  }, [updateHistoryPage]);
  const armInitialHistoryTimeout = useCallback((
    threadId: string, requestId: string, delay: number,
  ) => {
    const existing = sessionLoadRetryTimers.current.get(threadId);
    if (existing !== undefined) window.clearTimeout(existing);
    const timer = window.setTimeout(() => {
      if (sessionLoadRetryTimers.current.get(threadId) === timer) {
        sessionLoadRetryTimers.current.delete(threadId);
      }
      expireInitialHistoryRequest(threadId, requestId);
    }, delay);
    sessionLoadRetryTimers.current.set(threadId, timer);
  }, [expireInitialHistoryRequest]);
  const requestSessionLoad = useCallback((threadId: string, refresh = false) => {
    const state = sessionLoadStates.current.get(threadId);
    if (state === "loading") return;
    if (!refresh && state !== "unloaded") return;
    // A live run is newer than the transcript snapshot on disk. Never replace
    // its in-memory messages merely because the user switches back to it.
    if (refresh && activeRunsRef.current.has(threadId)) return;
    const olderTimer = olderPageRetryTimers.current.get(threadId);
    if (olderTimer !== undefined) window.clearTimeout(olderTimer);
    olderPageRetryTimers.current.delete(threadId);
    if (historyOlderRequestsRef.current.has(threadId)) {
      historyRequiresRequestIdRef.current.add(threadId);
    }
    historyOlderRequestsRef.current.delete(threadId);
    historyLateRequestsRef.current.delete(threadId);
    clearNewerRequest(threadId);
    sessionLoadStates.current.set(threadId, "loading");
    const requestId = `history-${Date.now()}-${++historyRequestSeqRef.current}`;
    historyReplaceRequestsRef.current.set(threadId, {
      requestId,
      runSeq: runSeqRef.current[threadId] ?? 0,
      a2uiGeneration: a2uiGenerationRef.current[threadId] ?? 0,
    });
    updateHistoryPage(threadId, (previous) => ({
      ...previous, reading: true, loadingOlder: false, loadingNewer: false,
      indexing: false, stalled: false, readFailed: false,
    }));
    bridge.current.sendLoadSession(threadId, threadId, requestId, projectForThreadId(threadId));
    armInitialHistoryTimeout(threadId, requestId, HISTORY_REQUEST_TIMEOUT_MS);
  }, [updateHistoryPage, projectForThreadId, armInitialHistoryTimeout, clearNewerRequest]);

  useEffect(() => () => {
    for (const timer of sessionLoadRetryTimers.current.values()) {
      window.clearTimeout(timer);
    }
    for (const timer of olderPageRetryTimers.current.values()) {
      window.clearTimeout(timer);
    }
    sessionLoadRetryTimers.current.clear();
    olderPageRetryTimers.current.clear();
    if (workspaceDebounceRef.current !== null) window.clearTimeout(workspaceDebounceRef.current);
  }, []);

  const [ideContext, setIdeContext] = useState<IdeContextMeta | undefined>(undefined);
  const [selectionVisible, setSelectionVisibleState] = useState(true);
  const [workspaceMentions, setWorkspaceMentions] = useState<{
    enabled: boolean; query: string; items: WorkspaceMentionItem[]; loading: boolean; indexing?: boolean;
  }>({ enabled: capabilityContract.workspace, query: "", items: [], loading: false });
  const ideRequestSeq = useRef(0);
  // 工作目录选择器（addin）：初始值来自 config；切换后由 :working-dir 消息更新。
  const [workingDir, setWorkingDirState] = useState<string>(
    () => initialSelectedProject,
  );
  const [gitBranch, setGitBranch] = useState<string | undefined>(
    () => typeof config?.git_branch === "string" && config.git_branch.length > 0
      ? config.git_branch
      : undefined,
  );
  workingDirRef.current = workingDir;
  const [recentDirs, setRecentDirs] = useState<string[]>([]);
  const nativePicker = config?.native_picker === true;
  // Files 面板跟随开关（addin/RStudio）。undefined = 无此能力（不显示开关）。
  const [filesPaneFollow, setFilesPaneFollowState] = useState<boolean | undefined>(
    () => (typeof config?.files_pane_follow === "boolean" ? config.files_pane_follow : undefined),
  );
  const [autoRunEnabled, setAutoRunEnabledState] = useState<boolean | undefined>(
    () => (typeof config?.auto_run === "boolean" ? config.auto_run : undefined),
  );
  const [defaultPermissionMode, setDefaultPermissionModeState] = useState<string | undefined>(
    () => diagnosticsSettingsConfig?.fields.defaultPermissionMode.value ??
      (typeof config?.default_permission_mode === "string" ? config.default_permission_mode : undefined),
  );
  const [modeVisibility, setModeVisibilityState] = useState<{ showBypass: boolean; showYolo: boolean } | undefined>(
    () => {
      const canonical = diagnosticsSettingsConfig?.fields.modeVisibility.value;
      if (canonical) return canonical;
      const mv = config?.mode_visibility as { showBypass?: boolean; showYolo?: boolean } | undefined;
      return mv ? { showBypass: mv.showBypass !== false, showYolo: mv.showYolo !== false } : undefined;
    },
  );
  const [composerDensity, setComposerDensityState] = useState<"comfortable" | "compact" | undefined>(
    () => diagnosticsSettingsConfig?.fields.composerDensity.value ??
      (config?.composer_density === "compact" || config?.composer_density === "comfortable"
        ? config.composer_density : undefined),
  );
  const [assistantTextSize, setAssistantTextSizeState] = useState<AssistantTextSize | undefined>(
    () => diagnosticsSettingsConfig?.fields.assistantTextSize.value ??
      normalizeAssistantTextSize(config?.assistant_text_size),
  );
  const [runREnabled, setRunREnabledState] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.runREnabled.value ??
      (typeof config?.run_r_enabled === "boolean" ? config.run_r_enabled : undefined),
  );
  const [showClaudeEditsInRStudio, setShowClaudeEditsInRStudioState] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.showClaudeEditsInRStudio.value ??
      (typeof config?.show_claude_edits_in_rstudio === "boolean"
        ? config.show_claude_edits_in_rstudio
        : undefined),
  );
  const [autoStartCopilotApi, setAutoStartCopilotApiState] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.autoStartCopilotApi.value ??
      copilotServiceConfig?.state.autoStart,
  );
  const [serviceState, setServiceState] = useState<CopilotServiceState | undefined>(
    () => copilotServiceConfig?.state,
  );
  const serviceStateRef = useRef<CopilotServiceState | undefined>(serviceState);
  type MemoryMonitorView = {
    state: MemoryGuardState | "waiting";
    sample: MemoryMonitorSample | null;
    frame: MemoryMonitorFrame | null;
    receivedAt: number | null;
    refreshing: boolean;
    /** Performance view sparklines: snapshots received so far, bounded (no polling). */
    history: readonly BackendPoint[];
  };
  const [memoryMonitorView, setMemoryMonitorView] = useState<MemoryMonitorView | undefined>(
    () => memoryMonitorConfig ? { state: "waiting", sample: null, frame: null, receivedAt: null, refreshing: false, history: [] } : undefined,
  );
  const [diagnosticsSettingsSnapshot, setDiagnosticsSettingsSnapshot] =
    useState<DiagnosticsSettingsSnapshot | undefined>(undefined);
  const [diagnosticsDesired, setDiagnosticsDesired] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.diagnosticsEnabled.value,
  );
  const [showPerformanceOrb, setShowPerformanceOrbState] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.showPerformanceOrb.value,
  );
  const setMemoryMonitorVisible = useCallback((visible: boolean) => {
    memoryMonitorBridgeRef.current?.setVisible(visible === true);
  }, []);
  const refreshMemoryMonitor = useCallback(() => {
    memoryMonitorBridgeRef.current?.refresh();
  }, []);
  useEffect(() => {
    const parsed = parseMemoryMonitorAddon(config);
    if (!parsed || !memoryMonitorKey) {
      memoryMonitorBridgeRef.current = null;
      setMemoryMonitorView(undefined);
      return;
    }
    const monitorBridge = createMemoryMonitorBridge(inputId, parsed);
    memoryMonitorBridgeRef.current = monitorBridge;
    setMemoryMonitorView({ state: "waiting", sample: null, frame: null, receivedAt: null, refreshing: false, history: [] });
    monitorBridge.onPendingChange((refreshing) => {
      setMemoryMonitorView((previous) => {
        if (!previous || memoryMonitorBridgeRef.current !== monitorBridge ||
            previous.refreshing === refreshing) return previous;
        return { ...previous, refreshing };
      });
    });
    monitorBridge.onSample((frame) => {
      const receivedAt = Date.now();
      setMemoryMonitorView((previous) => {
        if (!previous || memoryMonitorBridgeRef.current !== monitorBridge) return previous;
        return {
          state: frame.sample.state, sample: frame.sample, frame, receivedAt, refreshing: false,
          history: appendBackendPoint(previous.history, backendPoint(frame.sample, receivedAt)),
        };
      });
    });
    return () => {
      monitorBridge.setVisible(false);
      if (memoryMonitorBridgeRef.current === monitorBridge) {
        memoryMonitorBridgeRef.current = null;
        setMemoryMonitorView(undefined);
      }
      monitorBridge.dispose();
    };
  }, [inputId, memoryMonitorKey]); // Every validated protocol primitive is included in the key.

  useEffect(() => {
    const parsed = parseDiagnosticsSettingsAddon(config);
    if (!parsed || !diagnosticsSettingsKey) {
      diagnosticsSettingsBridgeRef.current = null;
      setDiagnosticsSettingsSnapshot(undefined);
      setDiagnosticsDesired(undefined);
      setShowPerformanceOrbState(undefined);
      return;
    }
    const settingsBridge = createDiagnosticsSettingsBridge(inputId, parsed);
    diagnosticsSettingsBridgeRef.current = settingsBridge;
    const apply = (next: DiagnosticsSettingsSnapshot) => {
      if (diagnosticsSettingsBridgeRef.current !== settingsBridge) return;
      setDiagnosticsSettingsSnapshot(next);
      setAutoStartCopilotApiState(next.fields.autoStartCopilotApi.value as boolean);
      setDefaultPermissionModeState(next.fields.defaultPermissionMode.value as string);
      setModeVisibilityState(next.fields.modeVisibility.value as { showBypass: boolean; showYolo: boolean });
      setComposerDensityState(next.fields.composerDensity.value as "comfortable" | "compact");
      setAssistantTextSizeState(next.fields.assistantTextSize.value as AssistantTextSize);
      setRunREnabledState(next.fields.runREnabled.value as boolean);
      setShowClaudeEditsInRStudioState(next.fields.showClaudeEditsInRStudio.value as boolean);
      setDiagnosticsDesired(next.fields.diagnosticsEnabled.value as boolean);
      setShowPerformanceOrbState(next.fields.showPerformanceOrb.value as boolean);
    };
    apply(settingsBridge.snapshot());
    const unsubscribe = settingsBridge.subscribe(apply);
    return () => {
      unsubscribe();
      if (diagnosticsSettingsBridgeRef.current === settingsBridge) diagnosticsSettingsBridgeRef.current = null;
      settingsBridge.dispose();
    };
  }, [inputId, diagnosticsSettingsKey]);

  const diagnosticsLaunchEnabled = diagnosticsLaunchConfig?.launchEnabled ?? diagnosticsKey.length > 0;
  const performanceOrbControllerRef = useRef<PerformanceOrbController | null>(null);
  const [performanceOrbController, setPerformanceOrbController] = useState<PerformanceOrbController>();
  useEffect(() => {
    if (!diagnosticsSettingsKey) {
      setPerformanceOrbController(undefined);
      return;
    }
    const monitor = diagnosticsMonitorRef.current;
    const controller = createPerformanceOrbController({
      observeLongTasks: !monitor,
      onFrameSummary: (metrics) => diagnosticsMonitorRef.current?.record("frame_summary", metrics),
      onPageHeap: () => diagnosticsMonitorRef.current?.samplePageHeap(),
    });
    const unsubscribe = monitor?.subscribeLongTasks(controller.acceptLongTasks);
    performanceOrbControllerRef.current = controller;
    setPerformanceOrbController(controller);
    return () => {
      unsubscribe?.();
      if (performanceOrbControllerRef.current === controller) performanceOrbControllerRef.current = null;
      controller.dispose();
    };
  }, [inputId, diagnosticsSettingsKey, diagnosticsKey]);
  const requestSetting = useCallback((field: DiagnosticsSettingField, value: DiagnosticsSettingValue) =>
    diagnosticsSettingsBridgeRef.current?.request(field, value) ?? null, []);
  const recordOwnedMarkdownPreprocess = diagnosticsLaunchEnabled
    ? (durationUs: number) => diagnosticsMonitorRef.current?.recordOwnedMarkdownPreprocess(durationUs)
    : undefined;
  const [projects, setProjects] = useState<string[]>(
    () => (Array.isArray(config?.projects) ? (config.projects as string[]) : []),
  );
  const [workspaceProjectOrder, setWorkspaceProjectOrder] = useState<string[]>([]);
  const workspaceRequestSeq = useRef(0);
  const workspaceDebounceRef = useRef<number | null>(null);
  const latestIdeRequest = useRef<string | null>(null);
  const latestWorkspaceRequest = useRef<string | null>(null);
  const selectionVisibleRef = useRef(true);

  // 反馈适配器（稳定引用，通过 bridge 发送到 R 端）
  const feedbackAdapter = useRef<FeedbackAdapter>({
    submit: ({ message, type }) => {
      bridge.current.sendFeedback(message.id, type === "positive" ? "positive" : "negative");
    },
  });

  // 文件上传适配器（image + 纯文本，稳定引用）
  const attachmentAdapter = useRef<CompositeAttachmentAdapter>(null!);
  if (!attachmentAdapter.current) {
    attachmentAdapter.current = new CompositeAttachmentAdapter([
      new ResizingImageAttachmentAdapter(),
      new SimpleTextAttachmentAdapter(),
      new FileAttachmentAdapter(), // Plan 56: PDF(→document block) + Excel(→readxl)
    ]);
  }

  // 线程列表（持久化）
  const [threads, setThreads] = useState<ExternalStoreThreadData<"regular">[]>(() =>
    loadThreads(inputId, usesClientPersistence)
  );

  // 归档线程列表（持久化）
  const [archivedThreads, setArchivedThreads] = useState<ExternalStoreThreadData<"archived">[]>(() =>
    loadArchivedThreads(inputId, usesClientPersistence)
  );

  // Composer text belongs to the currently bound ExternalStoreRuntime. Keep an
  // instance-local draft per thread before that binding moves to another thread.
  // This is deliberately memory-only: restoring a page must never auto-revive or
  // submit stale text from a previous addin instance.
  // 0.5.9.9000: the draft also keeps the composer's pending attachments
  // (`composer-drafts.ts`, memory only, bounded).
  type ComposerDraftRuntime = {
    thread: {
      composer: {
        getState: () => { text: string; attachments: readonly DraftAttachment[] };
        setText: (text: string) => void;
        addAttachment: (attachment: File | CreateAttachment) => Promise<void>;
      };
    };
  };
  const composerDraftsRef = useRef(new ComposerDrafts());
  // The draft attachments being added back to the composer of `threadId`; the
  // ones not yet added still belong to the draft if the user leaves meanwhile.
  const draftRestoreRef = useRef<{ seq: number; threadId: string; remaining: DraftAttachment[] }>(
    { seq: 0, threadId: "", remaining: [] },
  );
  const runtimeRef = useRef<ComposerDraftRuntime | null>(null);

  // 当前 threadId
  const [currentThreadId, setCurrentThreadIdState] = useState<string>(() => {
    const saved = loadThreads(inputId, usesClientPersistence);
    if (saved.length > 0) return saved[0].id; // 来自 localStorage（上次运行），不追踪
    const id = makeThreadId();
    thisSessionThreadIds.current.add(id);       // 本次新建，追踪
    return id;
  });
  // Plan 211: the conversation to reopen when the Job brought this page back into
  // the Viewer (read once; applied when the first catalog arrives).
  const restoreTargetRef = useRef<PageView | null | undefined>(undefined);
  // 0.5.8.9045: or the view this page saved before it reloaded itself (the newer one).
  if (restoreTargetRef.current === undefined) restoreTargetRef.current = initialRestoreTarget(config, inputId);
  const [pendingRestore, setPendingRestore] = useState<(PageView & { switchTo: boolean }) | null>(null);
  // 每次 render 更新 ref，让注册一次的回调（onSessions 等）始终读到最新值
  currentThreadIdRef.current = currentThreadId;
  selectionVisibleRef.current = selectionVisible;

  const rememberComposerDraft = useCallback((threadId: string) => {
    const state = runtimeRef.current?.thread.composer.getState();
    const restore = draftRestoreRef.current;
    const attachments = [...(state?.attachments ?? [])];
    if (restore.threadId === threadId) {
      // An add still in flight may already be in the composer: match by File or id.
      const present = (item: DraftAttachment) => attachments.some((a) =>
        item.file ? a.file === item.file : a.id === item.id);
      attachments.push(...restore.remaining.filter((item) => !present(item)));
    }
    const dropped = composerDraftsRef.current.remember(threadId, state?.text ?? "", attachments);
    if (dropped > 0) {
      console.warn(`[shinyAssistantUI] draft keeps attachments up to ${DRAFT_ATTACHMENT_MAX_BYTES / 1048576} MB; ${dropped} not kept`);
    }
  }, []);

  const switchCurrentThread = useCallback((threadId: string, preserveCurrent = true) => {
    const previousThreadId = currentThreadIdRef.current;
    if (threadId === previousThreadId) return;
    if (preserveCurrent && previousThreadId) rememberComposerDraft(previousThreadId);
    setCurrentThreadIdState(threadId);
  }, [rememberComposerDraft]);

  // `retry` is the explicit Retry: scrolling and jump paging never re-ask after a
  // stalled or failed older page, so a failing page cannot loop.
  const loadOlderHistory = useCallback((retry = false) => {
    const threadId = currentThreadIdRef.current;
    const page = historyPageStatesRef.current[threadId];
    const head = windowHead(messageWindowsRef.current.get(threadId));
    if (!head.hasMore || head.cursor == null || page?.loadingOlder || page?.reading) return;
    if (!retry && (page?.olderStalled || page?.olderError)) return;

    updateHistoryPage(threadId, (previous) => ({
      ...previous, loadingOlder: true, olderStalled: false, olderError: undefined,
    }));
    const requestId = `history-page-${Date.now()}-${++historyRequestSeqRef.current}`;
    historyOlderRequestsRef.current.set(threadId, requestId);
    historyOlderFetchRef.current.set(threadId, head.cursor);
    bridge.current.sendLoadSessionPage(threadId, threadId, head.cursor, 50, requestId, projectForThreadId(threadId));
    const existingTimer = olderPageRetryTimers.current.get(threadId);
    if (existingTimer !== undefined) window.clearTimeout(existingTimer);
    // 0.5.8.9036 (Plan 193 for older pages): after the wait the button shows
    // "taking longer" with Retry instead of silently resetting. The request
    // stays registered, so its late reply is still shown; Retry replaces it.
    const timer = window.setTimeout(() => {
      if (historyOlderRequestsRef.current.get(threadId) === requestId) {
        // A late reply must carry its request id (no legacy guessing).
        historyRequiresRequestIdRef.current.add(threadId);
        updateHistoryPage(threadId, (previous) => ({
          ...previous, loadingOlder: false, olderStalled: true,
        }));
        olderPageRetryTimers.current.delete(threadId);
      }
    }, HISTORY_REQUEST_TIMEOUT_MS);
    olderPageRetryTimers.current.set(threadId, timer);
  }, [updateHistoryPage, projectForThreadId]);

  const requestIdeContextFor = useCallback((threadId: string) => {
    if (!capabilityContract.ide) return;
    const requestId = `ide-${Date.now()}-${++ideRequestSeq.current}`;
    latestIdeRequest.current = requestId;
    bridge.current.requestIdeContext(requestId, threadId, projectForThreadId(threadId));
  }, [capabilityContract.ide, projectForThreadId]);

  const refreshIdeContext = useCallback(() => {
    requestIdeContextFor(currentThreadIdRef.current);
  }, [requestIdeContextFor]);

  // 0.5.9.9015: prewarm on the first composer click/keystroke of a loaded
  // history conversation (not on opening it). Not for conversations that ran
  // on this page (their CLI is already connected or was reclaimed on purpose).
  const composerPrewarmRef = useRef<ComposerPrewarm>(null!);
  if (!composerPrewarmRef.current) {
    composerPrewarmRef.current = createComposerPrewarm({
      isEligible: (threadId) => serverSessionIdsRef.current.has(threadId) &&
        sessionLoadStates.current.get(threadId) === "loaded" &&
        !activeRunsRef.current.has(threadId) &&
        !warmingThreadsRef.current.has(threadId) &&
        !(runSeqRef.current[threadId] > 0),
      send: (threadId) => bridge.current.sendPrewarm(threadId, projectForThreadId(threadId)),
    });
  }
  const prewarmComposer = useCallback(() => {
    composerPrewarmRef.current.trigger(currentThreadIdRef.current);
  }, []);

  const setSelectionVisible = useCallback((visible: boolean) => {
    selectionVisibleRef.current = visible;
    setSelectionVisibleState(visible);
  }, []);

  const searchWorkspace = useCallback((query: string) => {
    if (!capabilityContract.workspace) return;
    const threadId = currentThreadIdRef.current;
    // 立即回显查询 + loading（UI 不迟钝）；真正发往 R 的搜索防抖 150ms，
    // 快速输入合并成一次，避免每键触发 R 端 git+readRDS+全量搜索（Q1 优化 B）。
    setWorkspaceMentions((prev) => ({ ...prev, enabled: true, query, loading: true }));
    if (workspaceDebounceRef.current !== null) window.clearTimeout(workspaceDebounceRef.current);
    workspaceDebounceRef.current = window.setTimeout(() => {
      const requestId = `workspace-${Date.now()}-${++workspaceRequestSeq.current}`;
      latestWorkspaceRequest.current = requestId;
      bridge.current.searchWorkspace(requestId, threadId, query, ["file", "folder"], 50, projectForThreadId(threadId));
    }, 150);
  }, [capabilityContract.workspace, projectForThreadId]);

  // 确保初始线程在列表里
  useEffect(() => {
    setThreads((prev) => {
      if (prev.some((t) => t.id === currentThreadId)) return prev;
      const project = workspaceMode ? workingDirRef.current || undefined : undefined;
      if (project) threadProjectsRef.current.set(currentThreadId, project);
      const next = [
        {
          id: currentThreadId, status: "regular" as const, title: "New chat",
          ...(project ? { custom: { project, projectLabel: projectLabel(project) } } : {}),
        },
        ...prev,
      ];
      saveThreads(inputId, usesClientPersistence, next);
      return next;
    });
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  // 消息 Map（threadId → messages）
  const [messagesMap, setMessagesMapState] = useState<Record<string, ThreadMessageLike[]>>(() => {
    const saved = loadThreads(inputId, usesClientPersistence);
    const map: Record<string, ThreadMessageLike[]> = {};
    const ids = saved.length > 0 ? saved.map((t) => t.id) : [currentThreadId];
    for (const id of ids) {
      map[id] = loadMessages(inputId, usesClientPersistence, id);
    }
    return map;
  });
  const messageRepositoriesRef = useRef(new Map<string, AppMessageRepository>());
  const messageWindowTouchesRef = useRef(new Map<string, number>());
  const messageWindowSequenceRef = useRef(0);
  const messagesMapRef = useRef(messagesMap);
  for (const [threadId, threadMessages] of Object.entries(messagesMap)) {
    if (messageRepositoriesRef.current.has(threadId)) continue;
    const repository = new AppMessageRepository();
    repository.replaceVisiblePath(threadMessages);
    messageRepositoriesRef.current.set(threadId, repository);
  }
  // One mutation gateway covers live chunks, tools, history, proactive replace,
  // edits, action acknowledgements, cancellation and cross-thread updates. The
  // graph is updated in the same functional transaction as the visible arrays.
  const setMessagesMap = useCallback((
    action: SetStateAction<Record<string, ThreadMessageLike[]>>,
  ) => {
    setMessagesMapState((previous) => {
      let proposed = typeof action === "function" ? action(previous) : action;
      // 0.5.9.9001: a thread scrolled away from its newest messages (detached window)
      // that gains a live message (send, reply, background turn) first gets its newest
      // messages back, then the update is applied to them.
      if (typeof action === "function" &&
          (action as unknown as Record<symbol, boolean>)[WINDOW_OP] !== true) {
        let attached: Record<string, ThreadMessageLike[]> | null = null;
        for (const [threadId, candidate] of Object.entries(proposed)) {
          const pageWindow = messageWindowsRef.current.get(threadId);
          if (!pageWindow?.tail || candidate === previous[threadId] ||
              rewritingThreadsRef.current.has(threadId) ||
              !appendsMessages(previous[threadId] ?? [], candidate)) continue;
          const latest = reattach(pageWindow);
          messageWindowsRef.current.set(threadId, latest.window);
          messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(latest.messages);
          attached ??= { ...previous };
          attached[threadId] = latest.messages;
        }
        if (attached) proposed = action(attached);
      }
      let next = proposed;
      for (const [threadId, candidate] of Object.entries(proposed)) {
        const bounded = candidate.length > BROWSER_MESSAGE_WINDOW
          ? boundBrowserMessages(candidate)
          : candidate;
        if (bounded !== candidate) {
          if (next === proposed) next = { ...proposed };
          next[threadId] = bounded;
          // Live growth trimmed the oldest messages: older paging re-reads from there.
          const pageWindow = messageWindowsRef.current.get(threadId);
          if (pageWindow) messageWindowsRef.current.set(threadId, trimHead(pageWindow, candidate, bounded));
        }
        let repository = messageRepositoriesRef.current.get(threadId);
        if (!repository) {
          repository = new AppMessageRepository();
          messageRepositoriesRef.current.set(threadId, repository);
        }
        if (bounded !== previous[threadId] || !previous[threadId]) {
          repository.replaceVisiblePath(bounded);
          if (bounded.length > 0) {
            messageWindowTouchesRef.current.set(
              threadId, ++messageWindowSequenceRef.current,
            );
          }
        }
      }
      const protectedIds = new Set<string>([
        currentThreadIdRef.current,
        ...activeRunsRef.current,
        ...thisSessionThreadIds.current,
      ]);
      const inactive = Object.keys(next)
        .filter((threadId) => (next[threadId]?.length ?? 0) > 0 && !protectedIds.has(threadId))
        .sort((left, right) =>
          (messageWindowTouchesRef.current.get(right) ?? 0) -
          (messageWindowTouchesRef.current.get(left) ?? 0)
        );
      if (inactive.length > BROWSER_INACTIVE_THREAD_WINDOWS) {
        if (next === proposed) next = { ...proposed };
        for (const threadId of inactive.slice(BROWSER_INACTIVE_THREAD_WINDOWS)) {
          delete next[threadId];
        }
      }
      for (const threadId of [...messageRepositoriesRef.current.keys()]) {
        if (threadId in next) continue;
        messageRepositoriesRef.current.delete(threadId);
        messageWindowTouchesRef.current.delete(threadId);
        messageWindowsRef.current.delete(threadId);
        deleteMessages(inputId, usesClientPersistence, threadId);
      }
      messagesMapRef.current = next;
      return next;
    });
  }, [inputId, usesClientPersistence]);

  // 0.5.9.9001: scrolling down a window that left the newest messages reads the next
  // newer page with the cursor that once fetched it; the last step restores the kept
  // newest messages (no request).
  const loadNewerHistory = useCallback(() => {
    const threadId = currentThreadIdRef.current;
    const pageWindow = messageWindowsRef.current.get(threadId);
    const next = nextNewer(pageWindow);
    const page = historyPageStatesRef.current[threadId];
    if (!pageWindow || next === null || page?.loadingNewer || page?.reading) return;
    if (next === "tail") {
      setMessagesMap(windowOp((previous) => {
        const restored = restoreTail(pageWindow, previous[threadId] ?? []);
        messageWindowsRef.current.set(threadId, restored.window);
        messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(restored.messages);
        return { ...previous, [threadId]: restored.messages };
      }));
      return;
    }
    const requestId = `history-newer-${Date.now()}-${++historyRequestSeqRef.current}`;
    clearNewerRequest(threadId);
    historyNewerRequestsRef.current.set(threadId, { requestId, fetch: next });
    updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: true }));
    bridge.current.sendLoadSessionPage(threadId, threadId, next, 50, requestId, projectForThreadId(threadId));
    // No reply in time: the request is dropped; scrolling down asks again.
    const timer = window.setTimeout(() => {
      if (historyNewerRequestsRef.current.get(threadId)?.requestId !== requestId) return;
      clearNewerRequest(threadId);
      updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: false }));
    }, HISTORY_REQUEST_TIMEOUT_MS);
    newerPageTimers.current.set(threadId, timer);
  }, [setMessagesMap, clearNewerRequest, updateHistoryPage, projectForThreadId]);

  // Show the newest messages again (Scroll to bottom, search jump while detached).
  const jumpToLatest = useCallback((threadId: string = currentThreadIdRef.current) => {
    const pageWindow = messageWindowsRef.current.get(threadId);
    if (!pageWindow?.tail) return false;
    clearNewerRequest(threadId);
    if (historyOlderRequestsRef.current.has(threadId)) historyRequiresRequestIdRef.current.add(threadId);
    historyOlderRequestsRef.current.delete(threadId);
    const olderTimer = olderPageRetryTimers.current.get(threadId);
    if (olderTimer !== undefined) window.clearTimeout(olderTimer);
    olderPageRetryTimers.current.delete(threadId);
    updateHistoryPage(threadId, (previous) => ({
      ...previous, loadingOlder: false, loadingNewer: false, olderStalled: false, olderError: undefined,
    }));
    setMessagesMap(windowOp((previous) => {
      const latest = reattach(pageWindow);
      messageWindowsRef.current.set(threadId, latest.window);
      messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(latest.messages);
      return { ...previous, [threadId]: latest.messages };
    }));
    return true;
  }, [setMessagesMap, clearNewerRequest, updateHistoryPage]);
  // Keep one explicit registry independent of which thread is currently bound
  // by ExternalStoreRuntime. It includes restored/local and archived entries.
  for (const thread of threads) knownThreadIdsRef.current.add(thread.id);
  for (const thread of archivedThreads) knownThreadIdsRef.current.add(thread.id);
  knownThreadIdsRef.current.add(currentThreadId);

  const [submissionRevision, setSubmissionRevision] = useState(0);
  const [runningThreads, setRunningThreads] = useState<Set<string>>(new Set());
  const [runPhaseMap, setRunPhaseMap] = useState<Record<string, RunPhase>>({});
  const runPhaseMapRef = useRef<Record<string, RunPhase>>({});
  runPhaseMapRef.current = runPhaseMap;
  const [runStageMap, setRunStageMap] = useState<Record<string, RunStage>>({});
  const runStageMapRef = useRef<Record<string, RunStage>>({});
  runStageMapRef.current = runStageMap;
  const [runQueuePositionMap, setRunQueuePositionMap] = useState<Record<string, number>>({});
  const runQueuePositionMapRef = useRef<Record<string, number>>({});
  runQueuePositionMapRef.current = runQueuePositionMap;
  const [dismissedChecklistRevisions, setDismissedChecklistRevisions] = useState<Record<string, string>>({});
  const runPhase = runPhaseMap[currentThreadId];
  const runStage = runStageMap[currentThreadId];
  const runQueuePosition = runQueuePositionMap[currentThreadId];
  const isRunning = usesRunStateProtocol
    ? runPhase === "running"
    : runningThreads.has(currentThreadId);
  const isRunWaiting = usesRunStateProtocol &&
    (runPhase === "queued" || runPhase === "connecting");
  // Plan 191: restored history that stopped mid-turn (the process ended).
  const [dismissedInterrupted, setDismissedInterrupted] = useState<Record<string, string>>({});
  const currentThreadMessages = messagesMap[currentThreadId];
  const interruptedCandidate = useMemo(
    () => detectInterruptedTurn(currentThreadMessages as never),
    [currentThreadMessages],
  );
  const interruptedTurn: InterruptedTurn | null = interruptedCandidate && !isRunning && !isRunWaiting &&
    dismissedInterrupted[currentThreadId] !== interruptedCandidate.messageId
    ? interruptedCandidate : null;
  const interruptedTurnRef = useRef<InterruptedTurn | null>(null);
  interruptedTurnRef.current = interruptedTurn;
  const setThreadRunning = useCallback((threadId: string, running: boolean) => {
    setRunningThreads((previous) => {
      const next = new Set(previous);
      if (running) next.add(threadId); else next.delete(threadId);
      return next;
    });
  }, []);
  const setThreadRunPhase = useCallback((threadId: string, phase: RunPhase, stage?: RunStage, queuePosition?: number) => {
    const nextPhases = { ...runPhaseMapRef.current, [threadId]: phase };
    runPhaseMapRef.current = nextPhases;
    setRunPhaseMap(nextPhases);
    const nextStages = { ...runStageMapRef.current };
    if (stage) nextStages[threadId] = stage; else delete nextStages[threadId];
    runStageMapRef.current = nextStages;
    setRunStageMap(nextStages);
    const nextQueuePositions = { ...runQueuePositionMapRef.current };
    if (typeof queuePosition === "number") nextQueuePositions[threadId] = queuePosition;
    else delete nextQueuePositions[threadId];
    runQueuePositionMapRef.current = nextQueuePositions;
    setRunQueuePositionMap(nextQueuePositions);
  }, []);
  // Static starter suggestions from assistantUIServer(suggestions=) show on the welcome
  // screen; on_done(suggestions=) replaces them after a turn. Accepts strings or {prompt, text}.
  // 归一化 suggestions:接受字符串或 {prompt, text}(欢迎屏 config + onDone + :suggestions 频道共用)
  const normalizeSuggestions = (arr: unknown[] | undefined): Array<{ prompt: string; text?: string }> =>
    (((arr as unknown[]) ?? [])
      .map((x) => {
        if (typeof x === "string") return { prompt: x, text: x };
        const o = x as { prompt?: unknown; text?: unknown };
        const prompt = String(o?.prompt ?? o?.text ?? "");
        return { prompt, text: String(o?.text ?? prompt) };
      })
      .filter((x) => x.prompt) as Array<{ prompt: string; text?: string }>);
  const initialSuggestions = normalizeSuggestions(config?.suggestions as unknown[]);
  type Suggestion = { prompt: string; text?: string };
  type Artifact = { id: string; title: string; type: string; content: string; lang?: string };
  const [suggestionsMap, setSuggestionsMap] = useState<Record<string, Suggestion[]>>({});
  const suggestions = suggestionsMap[currentThreadId] ?? initialSuggestions;
  const [artifactsMap, setArtifactsMap] = useState<Record<string, Artifact[]>>({});
  const [activeArtifactIds, setActiveArtifactIds] = useState<Record<string, string | null>>({});
  const artifacts = artifactsMap[currentThreadId] ?? [];
  const activeArtifactId = activeArtifactIds[currentThreadId] ?? null;

  // ── ClaudeAgentSDK 能力对齐状态 ────────────────────────────────────────────
  type UsageInfo = {
    costUsd?: number; tokens?: number; contextTokens?: number; turns?: number; durationMs?: number; model?: string; contextWindow?: number;
    inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number; receivedAt?: number;
  };
  const [usageMap, setUsageMap] = useState<Record<string, UsageInfo>>({});          // #1 每线程最新用量
  // 0.5.8.9021: per-turn usage points as they arrive (≤ USAGE_HISTORY_MAX per thread).
  const [usageHistoryMap, setUsageHistoryMap] = useState<Record<string, UsagePoint[]>>({});
  const [agentStateMap, setAgentStateMap] = useState<Record<string, unknown>>({});   // Plan 36 每线程 agent 状态
  const [taskMonitorState, setTaskMonitorState] = useState(createTaskMonitorState);
  const taskMonitorStateRef = useRef(taskMonitorState);
  taskMonitorStateRef.current = taskMonitorState;
  const [latestTaskActivityIds, setLatestTaskActivityIds] = useState<Record<string, string>>({});
  const clearLatestTaskActivity = useCallback((threadId: string) => {
    setLatestTaskActivityIds((previous) => {
      if (!(threadId in previous)) return previous;
      const next = { ...previous };
      delete next[threadId];
      return next;
    });
  }, []);
  type RateLimitState = { status?: string; resetsAt?: string; utilization?: number; type?: string };
  const [rateLimitMap, setRateLimitMap] = useState<Record<string, RateLimitState | null>>({});
  const [statusTextMap, setStatusTextMap] = useState<Record<string, string | null>>({});
  const rateLimit = rateLimitMap[currentThreadId] ?? null;
  // 0.5.9.9008: permission requests R reports waiting behind the shown approval card.
  const [approvalQueueMap, setApprovalQueueMap] = useState<Record<string, ApprovalQueueEntry[]>>({});
  const approvalQueue = approvalQueueMap[currentThreadId] ?? EMPTY_APPROVAL_QUEUE;
  // Agent tool call ids whose background task ended, by thread: their answered
  // background approval cards may leave on the next snapshot (bounded set).
  const endedAgentCallsRef = useRef(new Map<string, Set<string>>());
  const statusText = statusTextMap[currentThreadId] ?? null;
  const [warmingThreads, setWarmingThreads] = useState<Set<string>>(new Set());      // 每线程冷启动中
  const [warmingResumingThreads, setWarmingResumingThreads] = useState<Set<string>>(new Set()); // 冷启动中且为"恢复历史"（非全新）
  // 0.5.9.9015: same set for the composer prewarm check (read on keydown, no render).
  const warmingThreadsRef = useRef<Set<string>>(new Set());
  const [serverCommandsByThread, setServerCommandsByThread] = useState<Record<string, Array<{ name: string; description?: string }>>>({});
  const streamingIdsRef = useRef<Record<string, string | null>>({});
  const a2uiControllerRef = useRef<A2uiProtocolController | null>(null);
  const a2uiActionSeqRef = useRef(0);
  const a2uiInitialHydratedRef = useRef(false);
  const a2uiRecoveryTimersRef = useRef(new Map<string, number>());
  if (!a2uiControllerRef.current) {
    a2uiControllerRef.current = new A2uiProtocolController({
      allocateMessageId: (threadId, runId, generation) => {
        const existing = streamingIdsRef.current[threadId];
        if (existing) return existing;
        const messageId = `a2ui-${threadId}-${runId}-${generation}`;
        streamingIdsRef.current[threadId] = messageId;
        return messageId;
      },
    });
  }
  const syncA2uiMessageParts = useCallback((threadId: string) => {
    const controller = a2uiControllerRef.current!;
    const groups = new Map<string, ReturnType<typeof toPresentA2uiPart>[]>();
    const prefix = `${threadId}\u001f`;
    for (const [key, part] of controller.messageParts) {
      if (!key.startsWith(prefix)) continue;
      const fields = key.split("\u001f");
      const messageId = fields[1];
      if (!messageId) continue;
      const parts = groups.get(messageId) ?? [];
      parts.push(toPresentA2uiPart(part));
      groups.set(messageId, parts);
    }
    setMessagesMap((previous) => {
      const original = previous[threadId] ?? [];
      const stripped = original.flatMap((message) => {
        const content = (message.content as unknown[]).filter((part) =>
          classifyCanonicalPart(part) === "legacy"
        );
        if (content.length === 0 && message.role === "assistant") return [];
        return [{ ...message, content } as ThreadMessageLike];
      });
      const next = [...stripped];
      for (const [messageId, parts] of groups) {
        const index = next.findIndex((message) => message.id === messageId);
        if (index >= 0) {
          next[index] = {
            ...next[index],
            content: [...(next[index]!.content as unknown[]), ...parts],
          } as ThreadMessageLike;
        } else {
          next.push({ id: messageId, role: "assistant", content: parts } as ThreadMessageLike);
        }
      }
      if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, next);
      return { ...previous, [threadId]: next };
    });
  }, [inputId, usesClientPersistence, setMessagesMap]);
  const dispatchA2uiAction = useCallback((
    threadId: string,
    part: unknown,
    action: unknown,
  ): boolean => {
    const canonical = normalizeCanonicalA2uiPart(part);
    if (!canonical || !action || typeof action !== "object") return false;
    const marker = canonical.a2ui;
    const value = action as Record<string, unknown>;
    if (value.type !== "a2ui:action" || typeof value.name !== "string" ||
        typeof value.sourceComponentId !== "string" || value.surfaceId !== marker.surfaceId ||
        !a2uiControllerRef.current!.canDispatchAction(
          threadId, marker.surfaceId, marker.epoch, marker.revision,
        )) return false;
    try {
      const payload = {
        transportVersion: 1 as const,
        actionId: `a2ui-action-${Date.now()}-${++a2uiActionSeqRef.current}`,
        threadId,
        surfaceId: marker.surfaceId,
        sourceComponentId: value.sourceComponentId,
        name: value.name,
        epoch: marker.epoch,
        revision: marker.revision,
        ...(value.$input !== undefined ? { input: value.$input } : {}),
        ...(value.context !== undefined ? { context: value.context } : {}),
      };
      if (new TextEncoder().encode(JSON.stringify(payload)).length > 64 * 1024) return false;
      bridge.current.sendA2uiAction(payload);
      return true;
    } catch {
      return false;
    }
  }, []);
  const manualTitleIds  = useRef<Set<string>>(new Set()); // 用户手动重命名过的线程
  useEffect(() => {
    const controller = a2uiControllerRef.current!;
    bridge.current.onA2ui((raw) => {
      const result = controller.acceptEnvelope(raw);
      if (result.status === "accepted") {
        const threadId = raw && typeof raw === "object" && "threadId" in raw
          ? String((raw as { threadId: unknown }).threadId) : "";
        if (threadId) {
          a2uiGenerationRef.current[threadId] = controller.getThread(threadId)?.generation ?? 0;
          syncA2uiMessageParts(threadId);
          saveA2uiCheckpoint(
            inputId, usesClientPersistence, threadId,
            controller.exportCheckpoint(threadId),
          );
        }
      } else if (result.status === "recovery-requested" && result.recovery) {
        const threadId = raw && typeof raw === "object" && "threadId" in raw
          ? String((raw as { threadId: unknown }).threadId) : "";
        if (threadId) {
          bridge.current.sendA2uiRecovery({
            transportVersion: 1,
            threadId,
            expectedSequence: result.recovery.expectedSequence,
            receivedSequence: result.recovery.receivedSequence,
            eventId: result.recovery.eventId,
          });
          const previous = a2uiRecoveryTimersRef.current.get(threadId);
          if (previous !== undefined) window.clearTimeout(previous);
          const timer = window.setTimeout(() => {
            a2uiRecoveryTimersRef.current.delete(threadId);
            controller.checkRecoveryTimeouts();
          }, 5_000);
          a2uiRecoveryTimersRef.current.set(threadId, timer);
        }
      } else if (result.status === "rejected" && result.error) {
        const feedback = makeA2uiValidationFeedback(
          raw,
          result.error,
          (threadId, surfaceId) => controller.getSurface(threadId, surfaceId) !== undefined,
        );
        if (feedback) bridge.current.sendA2uiError(feedback);
      }
    });
    bridge.current.onA2uiRecovery((raw) => {
      const response = raw as { threadId?: unknown };
      if (typeof response.threadId === "string") {
        const timer = a2uiRecoveryTimersRef.current.get(response.threadId);
        if (timer !== undefined) window.clearTimeout(timer);
        a2uiRecoveryTimersRef.current.delete(response.threadId);
      }
      const result = controller.acceptRecovery(raw);
      if (result.status === "recovered" && typeof response.threadId === "string") {
        a2uiGenerationRef.current[response.threadId] = controller.getThread(response.threadId)?.generation ?? 0;
        syncA2uiMessageParts(response.threadId);
        saveA2uiCheckpoint(
          inputId, usesClientPersistence, response.threadId,
          controller.exportCheckpoint(response.threadId),
        );
      }
    });
    bridge.current.onA2uiActionResult((result) => {
      if (result.status === "error" && result.threadId) {
        setStatusTextMap((previous) => ({
          ...previous,
          [result.threadId!]: result.message || "A2UI action failed.",
        }));
      }
    });
    bridge.current.onA2uiRecoveryFailed((failure) => {
      const timer = a2uiRecoveryTimersRef.current.get(failure.threadId);
      if (timer !== undefined) window.clearTimeout(timer);
      a2uiRecoveryTimersRef.current.delete(failure.threadId);
      controller.failRecovery(failure.threadId, failure.reason);
    });
  }, [inputId, usesClientPersistence, syncA2uiMessageParts]);
  useEffect(() => () => {
    for (const timer of a2uiRecoveryTimersRef.current.values()) window.clearTimeout(timer);
    a2uiRecoveryTimersRef.current.clear();
  }, []);
  useEffect(() => {
    if (a2uiInitialHydratedRef.current || !usesClientPersistence) return;
    a2uiInitialHydratedRef.current = true;
    const controller = a2uiControllerRef.current!;
    for (const [threadId, threadMessages] of Object.entries(messagesMapRef.current)) {
      const parts = threadMessages.flatMap((message) =>
        (message.content as unknown[]).filter((part) =>
          classifyCanonicalPart(part) !== "legacy"
        )
      );
      const checkpoint = loadA2uiCheckpoint(inputId, true, threadId);
      if (parts.length === 0 && checkpoint == null) continue;
      const hydrated = controller.hydrateThread(
        threadId, parts, checkpoint, { authoritative: false },
      );
      if (hydrated.status === "recovery-failed") continue;
      syncA2uiMessageParts(threadId);
      bridge.current.sendA2uiRestore(
        threadId,
        checkpoint ?? null,
        controller.canonicalParts(threadId).map((part) => part.a2ui),
      );
    }
  }, [inputId, usesClientPersistence, syncA2uiMessageParts]);
  // 每线程排队消息(0.5.9.9011: 外部 store,输入框上方的列表订阅当前线程;改动不触发本 hook 重渲染)
  const messageQueueRef = useRef<MessageQueueStore>(null!);
  if (!messageQueueRef.current) messageQueueRef.current = createMessageQueueStore();
  const autoContinueRunIdsRef = useRef(new Set<string>());
  type PendingSubmission = {
    id: string;
    requiresService: boolean;
    userMessageId: string;
    threadId: string;
    displayText: string;
    sendText: string;
    attachmentData: AttachmentData[];
    storedAttachments: unknown[];
    quote?: QuoteInfo;
    selectionVisible: boolean;
    project?: string;
    continuationKind?: AutoContinueKind;
    original?: AppendMessage;
  };
  const pendingSubmissionsRef = useRef<PendingSubmission[]>([]);
  // The UI becomes editable as soon as Stop is requested, while the old backend
  // run remains registered until its terminal drain event. Preserve one edit
  // intent per thread across that window instead of silently dropping Update.
  const pendingCancelledEditsRef = useRef(new Map<string, AppendMessage>());
  const retryPendingCancelledEditRef = useRef<(threadId: string) => void>(() => {});
  const deferredSubmissionInFlightRef = useRef(new Map<string, { id: string; runId?: string }>());
  // Per thread: the active run's own terminal, used when the backend reports the
  // run terminal (run-state) but its :done/:error never reaches this page.
  const runSettlersRef = useRef<Record<string, { runId: string; settle: (cancelled: boolean) => void }>>({});
  const runSettleTimersRef = useRef(new Map<string, number>());
  // 0.5.9.9009: a turn the CLI started by itself, shown as a page run without a
  // send. Keyed by thread: the page run id and the settled run id it displaced
  // (snapshots of the thread name the last user run, which must stay settled).
  const cliTurnRunsRef = useRef(new Map<string, { runId: string; previousSettled?: string }>());
  const settleCliTurnRef = useRef<(threadId: string) => void>(() => {});
  const armRunSettleFallback = (threadId: string, runId: string, cancelled: boolean) => {
    const timers = runSettleTimersRef.current;
    const previous = timers.get(threadId);
    if (previous !== undefined) window.clearTimeout(previous);
    const timer = window.setTimeout(() => {
      if (timers.get(threadId) === timer) timers.delete(threadId);
      const settler = runSettlersRef.current[threadId];
      if (!settler || settler.runId !== runId) return;
      if (activeTaskRunIdsRef.current[threadId] !== runId || !activeRunsRef.current.has(threadId)) return;
      settler.settle(cancelled);
    }, cancelled ? RUN_SETTLE_CANCELLED_GRACE_MS : RUN_SETTLE_GRACE_MS);
    timers.set(threadId, timer);
  };
  useEffect(() => () => {
    for (const timer of runSettleTimersRef.current.values()) window.clearTimeout(timer);
    runSettleTimersRef.current.clear();
  }, []);
  const deferredSubmissionSeq = useRef(0);
  const messageIdSeq = useRef(0);
  const [pendingServiceSubmissions, setPendingSubmissions] = useState(0);
  const drainPendingSubmissionsRef = useRef<() => void>(() => {});
  const advancePendingSubmissionsRef = useRef<(threadId: string, runId: string, flushMessages: boolean) => void>(() => {});
  const cancelPendingSubmissions = useCallback((threadIdArg?: string) => {
    // A non-string (e.g. a click event passed by an onClick handler) means all.
    const threadId = typeof threadIdArg === "string" && threadIdArg ? threadIdArg : undefined;
    const removed = threadId
      ? pendingSubmissionsRef.current.filter((item) => item.threadId === threadId)
      : pendingSubmissionsRef.current;
    if (removed.length === 0) return;
    pendingSubmissionsRef.current = threadId
      ? pendingSubmissionsRef.current.filter((item) => item.threadId !== threadId)
      : [];
    bridge.current.cancelReservedSubmissions(removed.map((item) => item.id));
    const removedByThread = new Map<string, Set<string>>();
    for (const item of removed) {
      const ids = removedByThread.get(item.threadId) ?? new Set<string>();
      ids.add(item.userMessageId);
      removedByThread.set(item.threadId, ids);
    }
    setMessagesMap((previous) => {
      const next = { ...previous };
      for (const [tid, ids] of removedByThread) {
        const updated = (next[tid] ?? []).filter((message) => !message.id || !ids.has(message.id));
        next[tid] = updated;
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, tid, updated);
      }
      return next;
    });
    setPendingSubmissions(pendingSubmissionsRef.current.length);
  }, [inputId]);

  const clearProactiveThreadTracking = useCallback((threadId: string) => {
    proactiveRevisionsRef.current.delete(threadId);
    proactiveBeforeSessionsRef.current.delete(threadId);
    proactiveAfterRunRef.current.delete(threadId);
    proactiveSkipNextHistoryRefreshRef.current.delete(threadId);
    delete settledRunIdsRef.current[threadId];
    delete cancelledRunIdsRef.current[threadId];
    runErrorNoticesRef.current.delete(threadId);
  }, []);

  const invalidateHistoryForProactive = useCallback((threadId: string) => {
    const initialTimer = sessionLoadRetryTimers.current.get(threadId);
    if (initialTimer !== undefined) window.clearTimeout(initialTimer);
    const olderTimer = olderPageRetryTimers.current.get(threadId);
    if (olderTimer !== undefined) window.clearTimeout(olderTimer);
    sessionLoadRetryTimers.current.delete(threadId);
    olderPageRetryTimers.current.delete(threadId);
    if (historyReplaceRequestsRef.current.has(threadId) ||
        historyOlderRequestsRef.current.has(threadId)) {
      historyRequiresRequestIdRef.current.add(threadId);
    }
    historyReplaceRequestsRef.current.delete(threadId);
    historyOlderRequestsRef.current.delete(threadId);
    sessionLoadStates.current.set(threadId, "loaded");
    // OPT-012: a bounded authoritative tail carries the server cursor for the units
    // before it (kept in the page window by commitProactiveReplacement).
    updateHistoryPage(threadId, (previous) => ({
      reading: false,
      loadingOlder: false,
      loadingNewer: previous.loadingNewer,
      indexing: false,
    }));
  }, [updateHistoryPage]);

  const normalizeProactiveMessages = useCallback((
    messages: unknown[],
    revision: number,
  ): ThreadMessageLike[] => {
    const used = new Set<string>();
    return messages
      .filter((message): message is Record<string, unknown> =>
        Boolean(message) && typeof message === "object")
      .map((message, index) => {
        const rawId = typeof message.id === "string" && message.id.length > 0
          ? message.id
          : `proactive-${revision}-${index + 1}`;
        let id = rawId;
        let duplicate = 1;
        while (used.has(id)) id = `${rawId}--proactive-${++duplicate}`;
        used.add(id);
        return { ...message, id } as ThreadMessageLike;
      });
  }, []);

  const actionAckRefs = useRef(new Map<string, {
    threadId: string;
    ackId: string;
    actionId: string;
    startedAt?: number;
    timeoutId?: number;
  }>());
  const snapshotPendingActionAckIds = useCallback((threadId: string) => {
    const ids = new Set<string>();
    for (const target of actionAckRefs.current.values()) {
      if (target.threadId === threadId) ids.add(target.ackId);
    }
    return ids;
  }, []);

  const commitProactiveReplacement = useCallback((payload: ProactiveMessagesPayload) => {
    const threadId = payload.threadId;
    // 0.5.9.9002: one diagnostics row per snapshot: shown, or why not.
    const noteSnapshot = (outcome: HistorySnapshotOutcome) =>
      diagnosticsMonitorRef.current?.record("history_snapshot",
        historySnapshotMetrics("proactive", outcome, threadId, payload.messages.length));
    if (deletedThreadIdsRef.current.has(threadId)) { noteSnapshot("deleted"); return; }
    if (!knownThreadIdsRef.current.has(threadId)) { noteSnapshot("unknown_thread"); return; }

    fileReferenceClient.current.invalidate(threadId);
    if (threadId !== currentThreadIdRef.current && serverSessionIdsRef.current.has(threadId)) {
      // The authoritative replacement satisfies the first hydration. A later
      // revisit still performs an explicit refresh.
      proactiveSkipNextHistoryRefreshRef.current.add(threadId);
    }

    // A same-batch terminal ACK can clear the registry before React runs this updater.
    const pendingActionAckIds = snapshotPendingActionAckIds(threadId);
    const buildReplacement = (previousThread: ThreadMessageLike[]) => {
      // 0.5.9.9008: unchanged messages keep their objects (rows do not re-render),
      // and answered background approval cards stay until their agent ends.
      const incoming = mergePendingUiMessages(
        reuseUnchangedMessages(
          normalizeProactiveMessages(payload.messages, payload.revision),
          previousThread,
        ),
        previousThread,
        pendingActionAckIds,
        { endedAgentCalls: endedAgentCallsRef.current.get(threadId) },
      );
      const incomingIds = new Set(
        incoming.map((message) => message.id)
          .filter((id): id is string => typeof id === "string"),
      );
      const pendingUserIds = new Set(
        pendingSubmissionsRef.current
          .filter((submission) => submission.threadId === threadId)
          .map((submission) => submission.userMessageId),
      );
      const pendingUsers = previousThread.filter((message) =>
        message.role === "user" && typeof message.id === "string" &&
        pendingUserIds.has(message.id) && !incomingIds.has(message.id)
      );
      const errorNotice = runErrorNoticesRef.current.get(threadId);
      const notices = errorNotice && errorNotice.runId === payload.afterRunId
        && !incomingIds.has(errorNotice.message.id)
        ? [errorNotice.message] : [];
      return normalizeProactiveMessages(
        [...incoming, ...notices, ...pendingUsers],
        payload.revision,
      );
    };
    // The cursor addresses the units before the published tail. It stays valid
    // only while the browser window keeps the whole replacement.
    const payloadCursor = typeof payload.cursor === "string" || typeof payload.cursor === "number"
      ? payload.cursor : null;
    invalidateHistoryForProactive(threadId);
    desktopNotifierRef.current?.history(threadId, payload.messages as never);
    // 0.5.9.9001: a thread scrolled back into older pages keeps its window; only its
    // kept newest messages are replaced.
    const windowBefore = messageWindowsRef.current.get(threadId);
    noteSnapshot(threadId !== currentThreadIdRef.current ? "not_current"
      : windowBefore?.tail ? "window_detached" : "applied");
    setMessagesMap(windowOp((previous) => {
      const current = previous[threadId] ?? [];
      const result = replaceLatest(
        windowBefore, current,
        buildReplacement(windowBefore?.tail ? windowBefore.tail.messages : current),
        payloadCursor, payload.hasMore === true,
      );
      const updated = result.messages;
      messageWindowsRef.current.set(threadId, result.window);
      if (!windowBefore?.tail) messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(updated);
      if (usesClientPersistence) {
        saveMessages(inputId, usesClientPersistence, threadId, updated);
      }
      return { ...previous, [threadId]: updated };
    }));
  }, [inputId, invalidateHistoryForProactive, normalizeProactiveMessages, snapshotPendingActionAckIds, usesClientPersistence]);

  const handleProactiveReplacement = useCallback((payload: ProactiveMessagesPayload) => {
    if (payload?.version !== 1 || payload.operation !== "replace" ||
        typeof payload.threadId !== "string" || payload.threadId.length === 0 ||
        !Number.isSafeInteger(payload.revision) || payload.revision < 0 ||
        !Array.isArray(payload.messages) ||
        (payload.afterRunId != null && typeof payload.afterRunId !== "string")) return;

    const threadId = payload.threadId;
    const noteSnapshot = (outcome: HistorySnapshotOutcome) =>
      diagnosticsMonitorRef.current?.record("history_snapshot",
        historySnapshotMetrics("proactive", outcome, threadId, payload.messages.length));
    if (deletedThreadIdsRef.current.has(threadId)) { noteSnapshot("deleted"); return; }
    if (!knownThreadIdsRef.current.has(threadId)) {
      if (!hasSessionsSnapshotRef.current) {
        const buffered = proactiveBeforeSessionsRef.current.get(threadId) ?? [];
        buffered.push(payload);
        proactiveBeforeSessionsRef.current.set(threadId, buffered);
        noteSnapshot("queued");
      } else {
        noteSnapshot("unknown_thread");
      }
      return;
    }

    const appliedRevision = proactiveRevisionsRef.current.get(threadId);
    const queuedRevision = proactiveAfterRunRef.current.get(threadId)?.revision;
    const previousRevision = Math.max(appliedRevision ?? -1, queuedRevision ?? -1);
    if (payload.revision <= previousRevision) { noteSnapshot("stale_revision"); return; }

    if (activeRunsRef.current.has(threadId)) {
      const activeRunId = activeTaskRunIdsRef.current[threadId];
      // 0.5.9.9009: the CLI's own turn has no streaming; its snapshots are the
      // reply. Apply them, and end the turn at the first one not still running.
      if (activeRunId && cliTurnRunsRef.current.get(threadId)?.runId === activeRunId) {
        proactiveRevisionsRef.current.set(threadId, payload.revision);
        commitProactiveReplacement(payload);
        if (!lastMessageStillRunning(payload.messages)) settleCliTurnRef.current(threadId);
        return;
      }
      if (!payload.afterRunId || payload.afterRunId !== activeRunId) { noteSnapshot("run_active"); return; }
      proactiveAfterRunRef.current.set(threadId, payload);
      noteSnapshot("queued");
      return;
    }

    if (payload.afterRunId && settledRunIdsRef.current[threadId] !== payload.afterRunId) {
      noteSnapshot("after_run_mismatch");
      return;
    }
    proactiveRevisionsRef.current.set(threadId, payload.revision);
    commitProactiveReplacement(payload);
  }, [commitProactiveReplacement]);

  const [blockingActions, setBlockingActions] = useState<Record<string, BlockingAction>>({});
  const blockingActionsRef = useRef<Record<string, BlockingAction>>({});
  const setBlockingActionForThread = useCallback((threadId: string, action?: BlockingAction) => {
    const next = { ...blockingActionsRef.current };
    if (action) next[threadId] = action;
    else delete next[threadId];
    blockingActionsRef.current = next;
    setBlockingActions(next);
  }, []);
  useEffect(() => () => {
    for (const target of actionAckRefs.current.values()) {
      if (target.timeoutId !== undefined) window.clearTimeout(target.timeoutId);
    }
  }, []);
  const invokeActionRef = useRef<((item: ActionItemDef) => void) | null>(null);
  const actionRequestSeq = useRef(0);
  type PermissionPending = { requestId: string; requested: string };
  const [permissionValues, setPermissionValues] = useState<Record<string, string>>({});
  const [permissionPending, setPermissionPending] = useState<Record<string, PermissionPending>>({});
  const [permissionErrors, setPermissionErrors] = useState<Record<string, string | null>>({});
  const [thinkingValue, setThinkingValue] = useState<string | undefined>(undefined);  // 乐观显示值
  type ModelPending = { requestId: string; requested: string };
  const [modelValues, setModelValues] = useState<Record<string, string>>({});
  const [modelPending, setModelPending] = useState<Record<string, ModelPending>>({});
  const [modelErrors, setModelErrors] = useState<Record<string, string | null>>({});
  const [modelPickerOpen, setModelPickerOpen] = useState(false);                       // /model 弹选择器
  // 0.5.8.9019: the CLI's model list (latest connected client); null = built-in list.
  const [cliModelOptions, setCliModelOptions] = useState<ModelOption[] | null>(null);
  const permissionPendingRef = useRef<Record<string, PermissionPending>>({});
  const permissionRequestsRef = useRef(new Map<string, { threadId: string; requested: string }>());
  const modelPendingRef = useRef<Record<string, ModelPending>>({});
  const modelRequestsRef = useRef(new Map<string, { threadId: string; requested: string }>());
  const makeActionRequestId = () => `action-${Date.now()}-${++actionRequestSeq.current}`;
  // Plan 197: the MCP result consumer, read by the action-result handler below.
  const mcpConsumeRef = useRef<(result: McpActionResult) => boolean>(() => false);
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const deliverTextRef  = useRef<((text: string, threadId: string, project?: string, sendText?: string, continuationKind?: AutoContinueKind) => void) | null>(null);
  // 正在 streaming 的 threadId 集合（含后台并发 run）。用于：
  // ① 多 tab storage 同步时保护正在跑的线程不被磁盘旧值覆盖；
  // per-thread run 序号也用于拒绝晚到的历史快照覆盖请求后启动的 live run。

  // 多 tab 同步：监听 storage 事件（仅其它 tab 写同源 localStorage 时触发，本 tab 不触发）。
  // 避免两个 tab 各持独立 state、last-write-wins 互相覆盖对方新建/删除的线程。
  // 策略：threads/archived 列表直接 reload 保持侧栏一致；某 thread 的消息仅在它
  // 不在本 tab 正在 streaming 时才同步（正在跑的线程本地领先磁盘，防覆盖流式中消息）。
  useEffect(() => {
    if (!usesClientPersistence) return; // server/none 模式不用 localStorage
    const prefix = storageKey(inputId, "");
    const onStorage = (e: StorageEvent) => {
      if (!usesClientPersistence || !e.key || !e.key.startsWith(prefix)) return;
      const suffix = e.key.slice(prefix.length);
      if (suffix === "threads") {
        setThreads(loadThreads(inputId, usesClientPersistence));
      } else if (suffix === "archived") {
        setArchivedThreads(loadArchivedThreads(inputId, usesClientPersistence));
      } else if (suffix.startsWith("msgs:")) {
        const tid = suffix.slice("msgs:".length);
        // 正在 streaming 的线程（含后台并发 run）本地领先磁盘，跳过同步防覆盖；
        // 当前活动线程也跳过（用户正在看/可能将发消息）。
        if (activeRunsRef.current.has(tid) || tid === currentThreadIdRef.current) return;
        setMessagesMap((prev) => ({ ...prev, [tid]: loadMessages(inputId, usesClientPersistence, tid) }));
      }
    };
    window.addEventListener("storage", onStorage);
    return () => window.removeEventListener("storage", onStorage);
  }, [inputId]);

  // 当前线程消息
  const messages = useMemo(
    () => messagesMap[currentThreadId] ?? [],
    [messagesMap, currentThreadId]
  );
  const messageRepository = useMemo(() => {
    let repository = messageRepositoriesRef.current.get(currentThreadId);
    if (!repository) {
      repository = new AppMessageRepository();
      repository.replaceVisiblePath(messages);
      messageRepositoriesRef.current.set(currentThreadId, repository);
    }
    return repository.export(isRunning);
  }, [messagesMap, messages, currentThreadId, isRunning]);

  // 更新指定线程消息并持久化。分支操作必须显式传入其绑定的 threadId，
  // 避免线程切换与 ExternalStore adapter 重渲染之间的窗口写错线程。
  const setThreadMessages = useCallback(
    (threadId: string, updater: (prev: ThreadMessageLike[]) => ThreadMessageLike[]) => {
      setMessagesMap((prev) => {
        const updated = updater(prev[threadId] ?? []);
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      });
    },
    [inputId, usesClientPersistence]
  );

  // 当前线程的普通 UI 更新仍通过渲染时绑定的显式 ID。
  const setCurrentMessages = useCallback(
    (updater: (prev: ThreadMessageLike[]) => ThreadMessageLike[]) => {
      setThreadMessages(currentThreadId, updater);
    },
    [currentThreadId, setThreadMessages]
  );

  // ── 切换到第一个可用线程或新建 ────────────────────────────────────────────
  const switchAwayFrom = useCallback(
    (
      removedId: string,
      currentThreads: ExternalStoreThreadData<"regular">[],
      preserveRemovedDraft = true,
    ) => {
      const remaining = currentThreads.filter((t) => t.id !== removedId);
      if (remaining.length > 0) {
        switchCurrentThread(remaining[0].id, preserveRemovedDraft);
      } else {
      const newId = makeThreadId();
        knownThreadIdsRef.current.add(newId);
        thisSessionThreadIds.current.add(newId);
        const newThread: ExternalStoreThreadData<"regular"> = {
          id: newId,
          status: "regular",
          title: "New chat",
        };
        setThreads((prev) => {
          const next = [newThread, ...prev.filter((t) => t.id !== removedId)];
          saveThreads(inputId, usesClientPersistence, next);
          return next;
        });
        switchCurrentThread(newId, preserveRemovedDraft);
      }
    },
    [inputId, switchCurrentThread]
  );

  // ── 注册 clear（新建线程）────────────────────────────────────────────────
  useEffect(() => {
    const toolBridge = bridge.current;
    toolBridge.setBackgroundToolCallbacks((threadId) => {
      if (!knownThreadIdsRef.current.has(threadId) || deletedThreadIdsRef.current.has(threadId) ||
          activeRunsRef.current.has(threadId)) return undefined;
      return makeToolCallbacks(threadId);
    });
    bridge.current.onClear(() => {
      const newId = makeThreadId();
      knownThreadIdsRef.current.add(newId);
      thisSessionThreadIds.current.add(newId);
      const newThread: ExternalStoreThreadData<"regular"> = {
        id: newId,
        status: "regular",
        title: "New chat",
      };
      setThreads((prev) => {
        const next = [newThread, ...prev];
        saveThreads(inputId, usesClientPersistence, next);
        return next;
      });
      switchCurrentThread(newId);
    });

    // ── 注册 :action-result（permission 静默状态 / 普通动作 ack）───────────────
    bridge.current.onActionResult((result) => {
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

    // ── #1 用量/成本 ─────────────────────────────────────────────────────────
    bridge.current.onUsage((d) => {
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
    bridge.current.onStateSnapshot((d) => {
      const tid = d.threadId ?? currentThreadIdRef.current;
      setAgentStateMap((prev) => ({ ...prev, [tid]: d.state }));
    });
    // ── #2 子agent/Task 进度 ──────────────────────────────────────────────────
    bridge.current.onTask((d) => {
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
    bridge.current.onRateLimit((d) => {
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
    bridge.current.onStatus((d) => {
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
    bridge.current.onApprovalQueue((data) => {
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
    bridge.current.onBackgroundRun((d) => {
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
    bridge.current.onRunState((d) => {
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
    bridge.current.onWarming((d) => {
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
    bridge.current.onConsoleResult((d) => {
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
    bridge.current.onCommands((d) => {
      setCommands(((d.commands ?? []) as CommandDef[]) ?? []);
    });
    // ── #5 命令自动发现 ───────────────────────────────────────────────────────
    // Plan 48B: R 端 on_suggestions(...) 经 :suggestions 频道随时推送 follow-up 建议。
    // Store by owner thread even when it is currently in the background.
    bridge.current.onSuggestions((d) => {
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
    bridge.current.onServerCommands((d) => {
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
    bridge.current.onIdeContext((data) => {
      if (!data.requestId || data.requestId !== latestIdeRequest.current) return;
      if (data.threadId && data.threadId !== currentThreadIdRef.current) return;
      setIdeContext(data);
    });
    bridge.current.onWorkspaceResults((data) => {
      if (!data.requestId || data.requestId !== latestWorkspaceRequest.current) return;
      if (data.threadId && data.threadId !== currentThreadIdRef.current) return;
      // 0.5.8.9042: `indexing` — the project's file list is still being built
      // off the R main loop; the same request gets the results when it is done.
      setWorkspaceMentions((prev) => ({
        ...prev, items: Array.isArray(data.items) ? data.items : [], loading: false,
        indexing: data.indexing === true,
      }));
    });

    // ── 注册 :working-dir（工作目录切换：更新显示 + 清本次实例的本地线程，
    //    随后到达的 :sessions 会用新目录的会话替换整份列表）──────────────────
    bridge.current.onWorkingDir((d) => {
      if (typeof d?.dir === "string") {
        workingDirRef.current = d.dir;
        setWorkingDirState(d.dir);
        setGitBranch(undefined);
        if (workspaceMode) {
          setWorkspaceProjectOrder((previous) =>
            previous.includes(d.dir!) ? previous : [d.dir!, ...previous]
          );
        }
      }
      if (Array.isArray(d?.recent)) setRecentDirs(d.recent as string[]);
      if (!workspaceMode) {
        // Ordinary Chat owns one cwd, so queued work and local threads cannot cross it.
        cancelPendingSubmissions();
        messageQueueRef.current.clear();
        pendingCancelledEditsRef.current.clear();
        composerDraftsRef.current.clear();
        runtimeRef.current?.thread.composer.setText("");
        thisSessionThreadIds.current.clear();
      }
    });
    bridge.current.onGitBranch((data) => {
      if (typeof data?.project !== "string" ||
          data.project !== workingDirRef.current) return;
      setGitBranch(
        typeof data.branch === "string" && data.branch.length > 0
          ? data.branch
          : undefined,
      );
    });
    bridge.current.onProjects((d) => {
      if (Array.isArray(d?.projects)) setProjects(d.projects as string[]);
    });
    bridge.current.onProactiveMessages(handleProactiveReplacement);
    // ── 注册 :sessions（侧边栏注入历史 Claude session）─────────────────────
    // 策略：server 列表到达时【替换】localStorage 线程，而非追加。
    // 只保留本次 React 实例新建（thisSessionThreadIds）且尚未在 server 上的线程，
    // 避免旧 localStorage 孤儿线程（t_XXXX）和 server sessions（UUID）同时显示。
    bridge.current.onSessions(({ sessions: incomingSessions, projectOrder }: SessionsPayload) => {
      hasSessionsSnapshotRef.current = true;
      // Plan 208: drop sessions whose local thread was deleted here, then list a
      // session under the local id of a thread created in this page (one row).
      const { sessions, adopted } = adoptLocalAliases(
        incomingSessions.filter((session) =>
          !deletedThreadIdsRef.current.has(session.id) &&
          !(Array.isArray(session.aliases) &&
            session.aliases.some((alias) => deletedThreadIdsRef.current.has(alias)))
        ),
        (id) => thisSessionThreadIds.current.has(id) && knownThreadIdsRef.current.has(id) &&
          !deletedThreadIdsRef.current.has(id),
      );
      // Its messages are already here; never reload it over a live thread.
      for (const id of adopted) {
        if (!sessionLoadStates.current.has(id)) sessionLoadStates.current.set(id, "loaded");
      }
      if (workspaceMode && Array.isArray(projectOrder)) {
        const order = Array.from(new Set(
          projectOrder.filter((project): project is string =>
            typeof project === "string" && project.length > 0
          ),
        ));
        setWorkspaceProjectOrder((previous) =>
          previous.length === order.length && order.every((project, index) => project === previous[index])
            ? previous : order);
      }
      // In explicit server mode even an empty snapshot is authoritative: discard
      // every previously displayed server/local thread instead of treating the
      // payload as "no update". Keep one fresh blank thread so the runtime always
      // has a valid mainThreadId.
      if (sessions.length === 0) {
        if (persistence !== "server") return;
        // OPT-054: a conversation started in this page before the first snapshot
        // arrived (a send within the first few hundred ms) is not on disk yet. Keep
        // it, its messages and its run; drop only what the server snapshot covers.
        const keep = new Set(Array.from(knownThreadIdsRef.current).filter((id) =>
          thisSessionThreadIds.current.has(id) && !deletedThreadIdsRef.current.has(id) &&
          ((messagesMapRef.current[id]?.length ?? 0) > 0 || activeRunsRef.current.has(id))
        ));
        if (keep.size > 0) {
          for (const item of pendingSubmissionsRef.current) {
            if (!keep.has(item.threadId)) cancelPendingSubmissions(item.threadId);
          }
          for (const trackedId of Array.from(sessionLoadStates.current.keys())) {
            if (!keep.has(trackedId)) clearThreadHistoryTracking(trackedId);
          }
          serverSessionIdsRef.current.clear();
          knownThreadIdsRef.current = new Set(keep);
          setThreads((previous) => previous.filter((thread) => keep.has(thread.id)));
          setArchivedThreads([]);
          setMessagesMap((previous) => Object.fromEntries(
            Object.entries(previous).filter(([id]) => keep.has(id)),
          ));
          if (!keep.has(currentThreadIdRef.current)) {
            switchCurrentThread(keep.values().next().value as string, false);
          }
          return;
        }
        cancelPendingSubmissions();
        messageQueueRef.current.clear();
        pendingCancelledEditsRef.current.clear();
        for (const timer of sessionLoadRetryTimers.current.values()) {
          window.clearTimeout(timer);
        }
        sessionLoadRetryTimers.current.clear();
        for (const timer of olderPageRetryTimers.current.values()) {
          window.clearTimeout(timer);
        }
        olderPageRetryTimers.current.clear();
        for (const trackedId of new Set([
          ...sessionLoadStates.current.keys(),
          ...historyReplaceRequestsRef.current.keys(),
          ...historyOlderRequestsRef.current.keys(),
        ])) {
          historyRequiresRequestIdRef.current.add(trackedId);
        }
        sessionLoadStates.current.clear();
        serverSessionIdsRef.current.clear();
        historyReplaceRequestsRef.current.clear();
        historyOlderRequestsRef.current.clear();
        historyPageStatesRef.current = {};
        setHistoryPageStates({});
        const newId = makeThreadId();
        for (const knownId of knownThreadIdsRef.current) {
          clearProactiveThreadTracking(knownId);
        }
        proactiveBeforeSessionsRef.current.clear();
        knownThreadIdsRef.current.clear();
        knownThreadIdsRef.current.add(newId);
        thisSessionThreadIds.current.clear();
        thisSessionThreadIds.current.add(newId);
        const project = workspaceMode ? workingDirRef.current || undefined : undefined;
        if (project) threadProjectsRef.current.set(newId, project);
        setThreads([{
          id: newId, status: "regular", title: "New chat",
          ...(project ? { custom: { project, projectLabel: projectLabel(project) } } : {}),
        }]);
        setArchivedThreads([]);
        setMessagesMap({ [newId]: [] });
        composerDraftsRef.current.clear();
        switchCurrentThread(newId, false);
        return;
      }

      const serverIds = new Set(sessions.map((s) => s.id));
      for (const session of sessions) {
        if (session.project) threadProjectsRef.current.set(session.id, session.project);
      }
      for (const trackedId of Array.from(sessionLoadStates.current.keys())) {
        if (!serverIds.has(trackedId)) clearThreadHistoryTracking(trackedId);
      }
      serverSessionIdsRef.current = serverIds;

      // 每个 server session 在当前页面生命周期都必须由 R 至少 hydrate 一次。
      // localStorage 缓存只用于点击后的即时展示，不能代表本次 R/SDK 生命周期
      // 已恢复 session 映射或完成 warmup；只有 :load-thread 确认后才进入 loaded。
      // 已经 loading/loaded 的条目不被后续 :sessions 快照重置。
      for (const s of sessions) {
        if (!sessionLoadStates.current.has(s.id)) {
          sessionLoadStates.current.set(s.id, "unloaded");
        }
      }

      // 方案B：按服务端权威 archived 标记分流到 active / archived 两区。
      const activeSessions = sessions.filter((s) => !s.archived);
      const archivedSessions = sessions.filter((s) => s.archived);
      const activeIds = new Set(activeSessions.map((s) => s.id));

      const serverThreads = sessionsToWorkspaceThreads(activeSessions, "regular");
      const serverArchived = sessionsToWorkspaceThreads(archivedSessions, "archived");
      const retainedLocalIds = Array.from(knownThreadIdsRef.current).filter((id) =>
        thisSessionThreadIds.current.has(id) && !serverIds.has(id) &&
        !deletedThreadIdsRef.current.has(id)
      );
      knownThreadIdsRef.current = new Set([...retainedLocalIds, ...serverIds]);
      pruneStoredMessages(inputId, usesClientPersistence, knownThreadIdsRef.current);

      setThreads((prev) => {
        // 保留本次 session 新建且尚未上传 server 的线程（例如用户正在输入）
        const localNew = prev.filter(
          (t) => !serverIds.has(t.id) && thisSessionThreadIds.current.has(t.id)
        );
        // 本地新建线程排前面，server 历史线程排后面
        const merged = reuseThreadMetadata(prev, [...localNew, ...serverThreads]);
        if (merged !== prev) saveThreads(inputId, usesClientPersistence, merged);
        return merged;
      });

      // 归档区完全由服务端快照决定（权威），本地不新增归档项。
      setArchivedThreads((previous) => {
        const next = reuseThreadMetadata(previous, serverArchived);
        if (next !== previous) saveArchivedThreads(inputId, usesClientPersistence, next);
        return next;
      });

      setMessagesMap((prev) => {
        const patch: Record<string, ThreadMessageLike[]> = {};
        let changed = false;
        for (const [threadId, threadMessages] of Object.entries(prev)) {
          if (knownThreadIdsRef.current.has(threadId)) patch[threadId] = threadMessages;
          else changed = true;
        }
        for (const s of sessions) {
          if (patch[s.id] !== undefined) continue;
          patch[s.id] = loadMessages(inputId, usesClientPersistence, s.id);
          changed = true;
        }
        return changed ? patch : prev;
      });

      for (const [threadId, buffered] of proactiveBeforeSessionsRef.current) {
        proactiveBeforeSessionsRef.current.delete(threadId);
        if (!knownThreadIdsRef.current.has(threadId) ||
            deletedThreadIdsRef.current.has(threadId)) continue;
        for (const payload of buffered) handleProactiveReplacement(payload);
      }

      // 当前线程若是被替换掉的 localStorage 孤儿线程，切换并加载第一个 active
      // session；本次新建的空白线程则继续保持冷启动，历史项等用户点击。
      // 注意：只看 active（归档项不该被 auto-load）。
      // Plan 211: reopen the conversation the previous page showed (once).
      const restoreTarget = restoreTargetRef.current;
      if (restoreTarget) {
        restoreTargetRef.current = null;
        const match = activeSessions.find((s) => s.id === restoreTarget.threadId ||
          (Array.isArray(s.aliases) && s.aliases.includes(restoreTarget.threadId)));
        if (match) {
          setPendingRestore({
            threadId: match.id, project: match.project || restoreTarget.project,
            draft: restoreTarget.draft, switchTo: true,
          });
          return;
        }
        if (restoreTarget.draft) {
          setPendingRestore({ threadId: currentThreadIdRef.current, draft: restoreTarget.draft, switchTo: false });
        }
      }

      const cur = currentThreadIdRef.current;
      if (!serverIds.has(cur) && !thisSessionThreadIds.current.has(cur)) {
        if (activeSessions.length > 0) {
          const firstSessionId = activeSessions[0].id;
          switchCurrentThread(firstSessionId, false);
          requestSessionLoad(firstSessionId);
        }
      } else if (activeIds.has(cur)) {
        requestSessionLoad(cur);
      }
    });

    // ── 注册 :load-thread（接收 R 发来的历史消息/旧页）─────────────────────
    bridge.current.onLoadThread((data) => {
      const { threadId } = data;
      const isOlderPage = data.prepend === true;
      let requestedAtRunSeq: number | undefined;
      let requestedAtA2uiGeneration: number | undefined;

      // 0.5.9.9001: a newer page (scrolling back down) arrives like an older one.
      const newerPending = historyNewerRequestsRef.current.get(threadId);
      const isNewerPage = isOlderPage && typeof data.requestId === "string" &&
        newerPending?.requestId === data.requestId;
      if (isNewerPage) {
        clearNewerRequest(threadId);
        const pageWindow = messageWindowsRef.current.get(threadId);
        // The window moved meanwhile (jump to latest, history replace): drop the page.
        if (!pageWindow?.tail || pageWindow.newer[0] !== newerPending!.fetch) {
          updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: false }));
          return;
        }
        // R could not read it (e.g. the transcript changed): show the newest messages.
        if (typeof data.error === "string" && data.error) {
          updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: false }));
          jumpToLatest(threadId);
          return;
        }
      } else if (isOlderPage) {
        const pendingRequestId = historyOlderRequestsRef.current.get(threadId);
        const legacyAmbiguous = !data.requestId &&
          (pendingRequestId === undefined || historyRequiresRequestIdRef.current.has(threadId));
        if (legacyAmbiguous || (data.requestId && data.requestId !== pendingRequestId)) return;
        historyOlderRequestsRef.current.delete(threadId);
        const olderTimer = olderPageRetryTimers.current.get(threadId);
        if (olderTimer !== undefined) window.clearTimeout(olderTimer);
        olderPageRetryTimers.current.delete(threadId);
        // 0.5.8.9036: R could not read the page; keep what is shown and say why.
        if (typeof data.error === "string" && data.error) {
          const error = data.error;
          updateHistoryPage(threadId, (previous) => ({
            ...previous,
            loadingOlder: false,
            olderStalled: false,
            olderError: error,
          }));
          return;
        }
      } else {
        // Plan 193: a reply to a request whose wait expired is still the newest one.
        const late = historyLateRequestsRef.current.get(threadId);
        if (late && data.requestId === late.requestId &&
            !historyReplaceRequestsRef.current.has(threadId) &&
            sessionLoadStates.current.get(threadId) === "unloaded") {
          historyLateRequestsRef.current.delete(threadId);
          historyReplaceRequestsRef.current.set(threadId, late);
          sessionLoadStates.current.set(threadId, "loading");
        }
        const pending = historyReplaceRequestsRef.current.get(threadId);
        const legacyAmbiguous = !data.requestId &&
          (pending === undefined || historyRequiresRequestIdRef.current.has(threadId));
        if (legacyAmbiguous || (data.requestId && data.requestId !== pending?.requestId)) return;
        requestedAtRunSeq = pending?.runSeq;
        requestedAtA2uiGeneration = pending?.a2uiGeneration;
        historyReplaceRequestsRef.current.delete(threadId);
        const retryTimer = sessionLoadRetryTimers.current.get(threadId);
        if (retryTimer !== undefined) window.clearTimeout(retryTimer);
        sessionLoadRetryTimers.current.delete(threadId);
        sessionLoadStates.current.set(threadId, "loaded");
      }

      const runSuperseded = !isOlderPage && requestedAtRunSeq !== undefined &&
        (runSeqRef.current[threadId] ?? 0) !== requestedAtRunSeq;
      if (runSuperseded) {
        // OPT-054: the request cleared hasMore/cursor. The snapshot is not applied,
        // but when the shown messages still contain its first message, its cursor
        // continues the shown window, so older pages stay reachable during the run.
        const incoming = Array.isArray(data.messages) ? data.messages as ThreadMessageLike[] : [];
        const firstId = incoming[0]?.id;
        const contiguous = data.hasMore === true && data.cursor != null && firstId != null &&
          (messagesMapRef.current[threadId] ?? []).some((message) => message.id === firstId);
        if (contiguous) {
          const shown = messagesMapRef.current[threadId] ?? [];
          const pageWindow = withHeadCursor(messageWindowsRef.current.get(threadId), shown, data.cursor!);
          if (pageWindow) messageWindowsRef.current.set(threadId, pageWindow);
        }
        updateHistoryPage(threadId, (previous) => ({
          ...previous, reading: false, loadingOlder: false, indexing: false,
        }));
        return;
      }
      const a2uiSuperseded = !isOlderPage && requestedAtA2uiGeneration !== undefined &&
        (a2uiGenerationRef.current[threadId] ?? 0) !== requestedAtA2uiGeneration;

      let incomingForWindow = data.messages as ThreadMessageLike[];
      if (a2uiSuperseded) {
        incomingForWindow = incomingForWindow.map((message) => ({
          ...message,
          content: (message.content as unknown[]).filter((part) =>
            classifyCanonicalPart(part) === "legacy"
          ),
        } as ThreadMessageLike));
      }
      if (isOlderPage) {
        incomingForWindow = incomingForWindow.map((message) => ({
          ...message,
          content: (message.content as unknown[]).flatMap((part) => {
            const classification = classifyCanonicalPart(part);
            if (classification === "legacy" || classification === "invalid") return [part];
            const marker = getCanonicalA2uiMarker(part)!;
            if (a2uiControllerRef.current!.getThread(threadId)?.lineage.has(marker.surfaceId)) return [];
            const reader = new A2uiProtocolController();
            const hydrated = reader.hydrateThread(threadId, [part]);
            if (hydrated.status === "recovery-failed") return [];
            const rebuilt = reader.canonicalParts(threadId).find(
              (candidate) => candidate.a2ui.surfaceId === marker.surfaceId,
            );
            return rebuilt ? [toPresentA2uiPart(rebuilt)] : [];
          }),
        } as ThreadMessageLike));
      }
      let hydratedA2ui = false;
      if (!isOlderPage && !a2uiSuperseded) {
        const canonicalParts = incomingForWindow.flatMap((message) =>
          (message.content as unknown[]).filter((part) =>
            classifyCanonicalPart(part) !== "legacy"
          )
        );
        if (canonicalParts.length > 0 || data.a2uiCheckpoint != null) {
          const authoritativeCheckpoint = data.a2uiCheckpoint == null
            ? undefined : data.a2uiCheckpoint;
          const hydrated = a2uiControllerRef.current!.hydrateThread(
            threadId,
            canonicalParts,
            authoritativeCheckpoint,
            { authoritative: authoritativeCheckpoint !== undefined },
          );
          hydratedA2ui = hydrated.status !== "recovery-failed";
          if (hydratedA2ui) {
            a2uiGenerationRef.current[threadId] = a2uiControllerRef.current!.getThread(threadId)?.generation ?? 0;
          }
        }
      }
      fileReferenceClient.current.invalidate(threadId);
      const pendingActionAckIds = snapshotPendingActionAckIds(threadId);
      const dataCursor = typeof data.cursor === "string" || typeof data.cursor === "number"
        ? data.cursor as HistoryCursor : null;
      const historyPage = {
        messages: incomingForWindow,
        fetch: isNewerPage ? newerPending!.fetch : historyOlderFetchRef.current.get(threadId) ?? null,
        older: dataCursor,
        hasMore: data.hasMore === true && dataCursor != null,
      };
      if (isOlderPage && !isNewerPage) historyOlderFetchRef.current.delete(threadId);
      // 0.5.9.9001: the page window decides what stays shown (message-window-pages.ts).
      const windowBefore = messageWindowsRef.current.get(threadId);
      // 0.5.9.9002: an explicit history read always replaces the window (attached).
      if (!isNewerPage && data.prepend !== true) {
        diagnosticsMonitorRef.current?.record("history_snapshot", historySnapshotMetrics(
          "history", threadId !== currentThreadIdRef.current ? "not_current" : "applied",
          threadId, incomingForWindow.length));
      }

      setMessagesMap(windowOp((prev) => {
        const current = prev[threadId] ?? [];
        let result;
        if (isNewerPage) {
          result = appendNewerPage(windowBefore!, current, historyPage);
        } else if (data.prepend === true) {
          result = prependOlderPage(windowBefore, current, historyPage);
        } else {
          // An explicit history read (open, refresh) shows the newest messages.
          const base = windowBefore?.tail ? windowBefore.tail.messages : current;
          result = initPageWindow(mergePendingUiMessages(
            reuseUnchangedMessages(incomingForWindow, base),
            base,
            pendingActionAckIds,
            { endedAgentCalls: endedAgentCallsRef.current.get(threadId) },
          ), dataCursor, historyPage.hasMore);
        }
        const updated = result.messages;
        messageWindowsRef.current.set(threadId, result.window);
        messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(updated);
        if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        return { ...prev, [threadId]: updated };
      }));
      if (data.prepend !== true) desktopNotifierRef.current?.history(threadId, incomingForWindow);
      if (hydratedA2ui) {
        syncA2uiMessageParts(threadId);
        bridge.current.sendA2uiRestore(
          threadId,
          data.a2uiCheckpoint ?? null,
          a2uiControllerRef.current!.canonicalParts(threadId).map((part) => part.a2ui),
        );
      }

      updateHistoryPage(threadId, (previous) => isNewerPage
        ? { ...previous, loadingNewer: false }
        : {
          reading: false,
          stalled: false, readFailed: false,
          loadingOlder: false,
          loadingNewer: isOlderPage ? previous.loadingNewer : false,
          indexing: false,
        });
    });

    // :sessions handler 已注册，通知 R 可以补发 sessions（解决 React 18 异步 render 时序问题）
    bridge.current.sendReady();
    // 预热当前(初始)线程:让 R 后台连接该线程的 client,使首条消息不再冷启动。
    // R 侧仅在 prewarm=TRUE 且 handler 暴露 warmup 时响应(ellmer 等无 warmup → no-op)。
    bridge.current.sendWarmup(
      currentThreadIdRef.current,
      projectForThreadId(currentThreadIdRef.current),
    );
    return () => toolBridge.setBackgroundToolCallbacks(null);
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    requestIdeContextFor(currentThreadId);
  }, [currentThreadId, requestIdeContextFor]);

  function makeToolCallbacks(threadId: string): Pick<RunCallbacks, "onToolCall" | "onToolResult"> {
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

  // ── 启动一次 streaming run（onNew 和 onReload 共用）────────────────────────
  const startRun = useCallback(
    (threadId: string, sendFn: (runId: string) => void) => {
      // Final safety net: one backend run per thread. Callers that can be
      // deferred (service/clock paths) check and requeue before reaching here.
      if (activeRunsRef.current.has(threadId)) return false;
      setThreadRunning(threadId, true);
      if (usesRunStateProtocol) setThreadRunPhase(threadId, "connecting", "submitting");
      setSuggestionsMap((previous) => ({ ...previous, [threadId]: [] }));
      streamingIdsRef.current[threadId] = null;

      // 登记本 run：active 集合用于多 tab 同步保护；run 序号和 ID 用于拒绝
      // 同线程旧后端 terminal，避免它提前推进 service FIFO 或结束新任务。
      activeRunsRef.current.add(threadId);
      delete settledRunIdsRef.current[threadId];
      delete cancelledRunIdsRef.current[threadId];
      runErrorNoticesRef.current.delete(threadId);
      const mySeq = (runSeqRef.current[threadId] ?? 0) + 1;
      runSeqRef.current[threadId] = mySeq;
      const runId = `run-${Date.now()}-${threadId}-${mySeq}`;
      turnStartedAtRef.current[threadId] = Date.now();
      activeTaskRunIdsRef.current[threadId] = runId;
      a2uiControllerRef.current!.activateRun(threadId, runId);
      clearLatestTaskActivity(threadId);
      desktopNotifierRef.current?.runStarted(threadId, runId);
      const isLatestRun = () => runSeqRef.current[threadId] === mySeq;

      const runCallbacks: RunCallbacks = {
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
        ...makeToolCallbacks(threadId),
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
      bridge.current.setRunCallbacks(threadId, runCallbacks);
      // 0.5.9.9004: the backend's terminal run-state is authoritative. If its
      // matching :done/:error never arrives, this settles the run locally so the
      // thread does not stay blocked with sends waiting behind it.
      runSettlersRef.current[threadId] = {
        runId,
        settle: (cancelled) => runCallbacks.onDone(undefined, runId, cancelled),
      };

      sendFn(runId);
      return true;
    },
    [inputId] // eslint-disable-line react-hooks/exhaustive-deps
  );

  const dispatchPendingSubmission = useCallback((submission: PendingSubmission) => {
    return startRun(submission.threadId, (runId) => {
      const inFlight = deferredSubmissionInFlightRef.current.get(submission.threadId);
      if (inFlight?.id === submission.id) inFlight.runId = runId;
      bridge.current.sendUserMessage(
        submission.sendText,
        submission.threadId,
        submission.attachmentData.length > 0 ? submission.attachmentData : undefined,
        capabilityContract.ide ? { selectionVisible: submission.selectionVisible } : undefined,
        submission.quote,
        runId,
        submission.id,
        submission.project,
        submission.continuationKind,
      );
    });
  }, [startRun, capabilityContract.ide]);

  const drainPendingSubmissions = useCallback(() => {
    let changed = false;
    for (let index = 0; index < pendingSubmissionsRef.current.length;) {
      const submission = pendingSubmissionsRef.current[index];
      if (submission.requiresService && serviceStateRef.current?.status !== "ready") {
        index += 1;
        continue;
      }
      if (deferredSubmissionInFlightRef.current.has(submission.threadId) ||
          activeRunsRef.current.has(submission.threadId)) {
        index += 1;
        continue;
      }

      pendingSubmissionsRef.current.splice(index, 1);
      deferredSubmissionInFlightRef.current.set(
        submission.threadId,
        { id: submission.id },
      );
      if (!dispatchPendingSubmission(submission)) {
        deferredSubmissionInFlightRef.current.delete(submission.threadId);
        pendingSubmissionsRef.current.splice(index, 0, submission);
        index += 1;
      } else {
        changed = true;
      }
    }
    if (changed) setPendingSubmissions(pendingSubmissionsRef.current.length);
  }, [dispatchPendingSubmission]);
  drainPendingSubmissionsRef.current = drainPendingSubmissions;
  useEffect(() => {
    if (serviceState?.status !== "ready") return;
    drainPendingSubmissions();
    for (const threadId of pendingCancelledEditsRef.current.keys()) {
      queueMicrotask(() => retryPendingCancelledEditRef.current(threadId));
    }
  }, [serviceState?.status, drainPendingSubmissions]);

  const advancePendingSubmissions = useCallback((threadId: string, runId: string, flushMessages: boolean) => {
    const inFlight = deferredSubmissionInFlightRef.current.get(threadId);
    if (inFlight) {
      if (inFlight.runId !== runId) return;
      deferredSubmissionInFlightRef.current.delete(threadId);
    }
    const queued = messageQueueRef.current.get(threadId);
    const nextIsRecovery = flushMessages && Boolean(queued[0]?.continuationKind);
    if (nextIsRecovery) {
      const nextMessage = messageQueueRef.current.shift(threadId)!;
      setTimeout(() => {
        const hasInFlight = deferredSubmissionInFlightRef.current.has(threadId);
        if (activeRunsRef.current.has(threadId) || hasInFlight) {
          messageQueueRef.current.unshift(threadId, nextMessage);
          return;
        }
        deliverTextRef.current?.(
          nextMessage.text,
          threadId,
          nextMessage.project,
          nextMessage.sendText,
          nextMessage.continuationKind,
        );
      }, 40);
      return;
    }
    // A terminal only releases this thread. The drain may concurrently start
    // eligible work for other threads while preserving each thread's FIFO.
    if (pendingSubmissionsRef.current.length > 0) {
      queueMicrotask(() => drainPendingSubmissionsRef.current());
    }
    if (pendingSubmissionsRef.current.some((item) => item.threadId === threadId)) return;
    if (!flushMessages || queued.length === 0) return;
    const nextMessage = messageQueueRef.current.shift(threadId)!;
    setTimeout(() => {
      const serviceBusy = deferredSubmissionInFlightRef.current.has(threadId) ||
        pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
      if (activeRunsRef.current.has(threadId) || serviceBusy) {
        messageQueueRef.current.unshift(threadId, nextMessage);
        return;
      }
      deliverTextRef.current?.(
        nextMessage.text,
        threadId,
        nextMessage.project,
        nextMessage.sendText,
        nextMessage.continuationKind,
      );
    }, 40);
  }, []);
  advancePendingSubmissionsRef.current = advancePendingSubmissions;

  // ── onNew ────────────────────────────────────────────────────────────────
  const onNew = useCallback(
    async (msg: AppendMessage) => {
      // 0.5.8.9056: notifications default on; the first Send asks for the permission once
      // (synchronously, inside the user's gesture; sending is not delayed).
      desktopNotifierRef.current?.userSent();
      if (blockingActionsRef.current[currentThreadId]) return;
      composerDraftsRef.current.delete(currentThreadId);
      // 气泡显示用原始文本（含 /commandName chip 序列化结果）
      const text = msg.content
        .filter((c): c is { type: "text"; text: string } => c.type === "text")
        .map((c) => c.text)
        .join("");

      const slashAction = matchSlashAction(text, actionItems);
      if (slashAction) {
        if (slashAction.id === "model") { setModelPickerOpen(true); return; }
        invokeActionRef.current?.(slashAction);
        return;
      }

      setSubmissionRevision((revision) => revision + 1);
      // Plan 191: typing "continue" while the interrupted-turn notice shows is consent.
      if (interruptedTurnRef.current && isContinueText(text)) {
        bridge.current.markResumeInterrupted(currentThreadId);
      }

      // 发给 R 的文本：把 /commandName → cmd.prompt 展开
      // （chip directiveText = "/commandName"，R 需要收到实际 prompt）
      const sendText = expandSlashCommands(text, commands);

      const threadId = currentThreadId;
      const project = projectForThreadId(threadId);

      // 第一条消息自动命名线程（在任何 updater 外直接读当前 state）
      const isFirstMsg = (messagesMap[threadId] ?? []).length === 0;
      if (isFirstMsg && !manualTitleIds.current.has(threadId)) {
        const title = text.slice(0, 20) + (text.length > 20 ? "…" : "");
        setThreads((ts) => {
          const next = ts.map((t) => (t.id === threadId ? { ...t, title } : t));
          saveThreads(inputId, usesClientPersistence, next);
          return next;
        });
      }

      // 提取附件：序列化为结构化数据供 R 端使用
      const { attachmentData, storedAttachments } = extractAttachments(msg);

      // 划词引用:发送时 runtime 自动把 quote 写到 msg.metadata.custom.quote({text,messageId})。
      // 带给 R(server.R 前置成 blockquote 注入 prompt)+ 回显在用户气泡。
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const quote = (msg as any).metadata?.custom?.quote as { text: string; messageId: string } | undefined;

      // 追加用户消息。若服务等待稍后被用户取消，此稳定 id 用于同时
      // 回滚未发送气泡，避免 UI 历史领先于后端 Claude session。
      const userMessageId = `user-${Date.now()}-${++messageIdSeq.current}`;
      setCurrentMessages((prev) => [
        ...prev,
        {
          id: userMessageId,
          role: "user" as const,
          content: [{ type: "text" as const, text }],
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ...(storedAttachments.length > 0 && { attachments: storedAttachments } as any),
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          ...(quote && ({ metadata: { custom: { quote } } } as any)),
        },
      ]);

      const waitingForService = serviceStateRef.current !== undefined &&
        (serviceStateRef.current.status === "checking" ||
         serviceStateRef.current.status === "starting" ||
         serviceStateRef.current.status === "failed");
      const threadHasQueuedWork = deferredSubmissionInFlightRef.current.has(threadId) ||
        pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
      const mustDefer = waitingForService || activeRunsRef.current.has(threadId) || threadHasQueuedWork;
      if (mustDefer) {
        const submissionId = `service-submission-${Date.now()}-${++deferredSubmissionSeq.current}`;
        pendingSubmissionsRef.current.push({
          id: submissionId,
          requiresService: waitingForService,
          userMessageId,
          threadId,
          displayText: text,
          sendText,
          attachmentData,
          storedAttachments,
          quote,
          selectionVisible: selectionVisibleRef.current,
          project,
          original: msg,
        });
        if (capabilityContract.ide) {
          bridge.current.reserveIdeContext(submissionId, threadId, selectionVisibleRef.current, project);
        }
        setPendingSubmissions(pendingSubmissionsRef.current.length);
        return;
      }

      startRun(threadId, (runId) => {
        requestIdeContextFor(threadId);
        bridge.current.sendUserMessage(
          sendText, threadId,
          attachmentData.length > 0 ? attachmentData : undefined,
          capabilityContract.ide ? { selectionVisible: selectionVisibleRef.current } : undefined,
          quote,
          runId,
          undefined,
          project,
        );
      });
    },
    [inputId, currentThreadId, setCurrentMessages, messagesMap, commands, actionItems, startRun]
  );

  // ── 消息队列:文本-only 投递(队列 flush 用)+ 入队 ─────────────────────────────
  // deliverText 追加用户气泡到指定线程并 startRun 发送(无附件)。存入 ref 供 onDone
  // flush 调用(避免 startRun 闭包对后定义函数的时序依赖)。
  const deliverText = useCallback((
    text: string,
    threadId: string,
    projectSnapshot?: string,
    sendTextSnapshot?: string,
    continuationKind?: AutoContinueKind,
  ) => {
    if (!text.trim() || blockingActionsRef.current[threadId]) return;
    const project = workspaceMode
      ? projectSnapshot || projectForThreadId(threadId)
      : undefined;
    const sendText = sendTextSnapshot ?? expandSlashCommands(text, commands);
    const hasInFlight = deferredSubmissionInFlightRef.current.has(threadId);
    const hasPending = pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
    const recovery = continuationKind !== undefined;
    if (activeRunsRef.current.has(threadId) || hasInFlight || (!recovery && hasPending)) {
      const item = { text, sendText, project, continuationKind };
      if (recovery) messageQueueRef.current.unshift(threadId, item);
      else messageQueueRef.current.push(threadId, item);
      return;
    }
    const slashAction = matchSlashAction(text, actionItems);
    if (slashAction) {
      if (slashAction.id === "model") { setModelPickerOpen(true); return; }
      invokeActionRef.current?.(slashAction);
      return;
    }
    const userMessageId = `user-${Date.now()}-${++messageIdSeq.current}`;
    setMessagesMap((prev) => {
      const threadMsgs = prev[threadId] ?? [];
      const updated: ThreadMessageLike[] = [
        ...threadMsgs,
        { id: userMessageId, role: "user" as const, content: [{ type: "text" as const, text }] },
      ];
      if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
      return { ...prev, [threadId]: updated };
    });
    const serviceBlocked = serviceStateRef.current !== undefined &&
      ["checking", "starting", "failed"].includes(serviceStateRef.current.status);
    if (serviceBlocked) {
      const submissionId = `service-submission-${Date.now()}-${++deferredSubmissionSeq.current}`;
      const submission: PendingSubmission = {
        id: submissionId,
        requiresService: true,
        userMessageId,
        threadId,
        displayText: text,
        sendText,
        attachmentData: [],
        storedAttachments: [],
        selectionVisible: selectionVisibleRef.current,
        project,
        continuationKind,
      };
      if (recovery) pendingSubmissionsRef.current.unshift(submission);
      else pendingSubmissionsRef.current.push(submission);
      if (capabilityContract.ide) {
        bridge.current.reserveIdeContext(submissionId, threadId, selectionVisibleRef.current, project);
      }
      setPendingSubmissions(pendingSubmissionsRef.current.length);
      return;
    }
    startRun(threadId, (runId) => {
      requestIdeContextFor(threadId);
      bridge.current.sendUserMessage(
        sendText, threadId, undefined,
        capabilityContract.ide ? { selectionVisible: selectionVisibleRef.current } : undefined,
        undefined,
        runId,
        undefined,
        project,
        continuationKind,
      );
    });
  }, [inputId, commands, actionItems, startRun, requestIdeContextFor, capabilityContract.ide, workspaceMode, projectForThreadId]);
  deliverTextRef.current = deliverText;

  const resumeInterruptedTurn = useCallback(() => {
    const threadId = currentThreadIdRef.current;
    if (!interruptedTurnRef.current) return;
    bridge.current.markResumeInterrupted(threadId);
    deliverTextRef.current?.("Continue from where it stopped.", threadId);
  }, []);
  const dismissInterruptedTurn = useCallback(() => {
    const threadId = currentThreadIdRef.current;
    const turn = interruptedTurnRef.current;
    if (!turn) return;
    setDismissedInterrupted((previous) => ({ ...previous, [threadId]: turn.messageId }));
  }, []);

  // 入队:AI 运行中时把消息排队,当前 run 结束后自动发送(见 onDone flush)。
  const enqueueMessage = useCallback((text: string) => {
    if (!text.trim()) return;
    const tid = currentThreadIdRef.current;
    messageQueueRef.current.push(tid, {
      text,
      sendText: expandSlashCommands(text, commands),
      project: projectForThreadId(tid),
    });
  }, [commands, projectForThreadId]);

  // 0.5.9.9011: the queued list above the composer (current thread only).
  const removeQueuedMessage = useCallback((id: string) => {
    messageQueueRef.current.remove(currentThreadIdRef.current, id);
  }, []);
  const clearQueuedMessages = useCallback(() => {
    messageQueueRef.current.delete(currentThreadIdRef.current);
  }, []);
  // Edit takes the message out of the queue and puts its text in the composer,
  // after any text already there. Recovery continuations are not edited.
  const editQueuedMessage = useCallback((id: string) => {
    const tid = currentThreadIdRef.current;
    const item = messageQueueRef.current.get(tid).find((entry) => entry.id === id);
    const composer = runtimeRef.current?.thread.composer;
    if (!item || item.continuationKind !== undefined || !composer) return;
    messageQueueRef.current.remove(tid, id);
    const current = (composer.getState() as { text?: string }).text ?? "";
    composer.setText(composerTextWithQueued(current, item.text));
  }, []);

  // ── invokeAction:客户端动作(如 /model /clear),不发给 AI ────────────────────
  // 在对话里记录一条"用户操作"气泡 + 一条系统确认(ack)气泡,并把 action id 发给 R
  // (on_action 执行真实操作,如切模型 / 清历史)。绝不触发 AI run。
  const invokeAction = useCallback((item: ActionItemDef) => {
    const threadId = currentThreadIdRef.current;
    if (blockingActionsRef.current[threadId]) return false;
    const label = item.label ?? item.id;
    const command = item.command ?? item.id;
    const requestId = makeActionRequestId();
    const ackId = `ack-${requestId}`;
    const compactStartedAt = item.id === "compact" ? Date.now() : undefined;
    const compactData: CompactActionProgress | undefined = compactStartedAt === undefined
      ? undefined
      : {
          kind: "compact",
          phase: "starting",
          startedAt: compactStartedAt,
          message: "Preparing conversation\u2026",
        };
    setMessagesMap((prev) => {
      const msgs = prev[threadId] ?? [];
      const updated: ThreadMessageLike[] = [
        ...msgs,
        { id: `user-${requestId}`, role: "user" as const,
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          content: [{ type: "text" as const, text: `/${command}` }], metadata: { custom: { shinyAction: true } } as any },
        { id: ackId, role: "assistant" as const,
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          content: compactData
            ? ([{ type: "data-action-progress", data: compactData }] as any)
            : [{ type: "text" as const, text: `\u2699\ufe0f ${label}\u2026` }],
          metadata: { custom: { shinyActionAck: true } } as any },
      ];
      if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
      return { ...prev, [threadId]: updated };
    });
    if (compactData) setBlockingActionForThread(threadId, compactData as BlockingAction);
    const target: {
      threadId: string;
      ackId: string;
      actionId: string;
      startedAt?: number;
      timeoutId?: number;
    } = { threadId, ackId, actionId: item.id, startedAt: compactStartedAt };
    if (compactData) {
      target.timeoutId = window.setTimeout(() => {
        if (actionAckRefs.current.get(requestId) !== target) return;
        const data: CompactActionProgress = {
          kind: "compact",
          phase: "error",
          startedAt: compactData.startedAt,
          message: "Compaction interrupted: no terminal response",
        };
        setMessagesMap((prev) => {
          const msgs = prev[threadId] ?? [];
          const updated = msgs.map((m): ThreadMessageLike =>
            m.id === ackId
              ? ({ ...m, content: [{ type: "data-action-progress", data }] } as any)
              : m,
          );
          if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
          return { ...prev, [threadId]: updated };
        });
        setBlockingActionForThread(threadId);
        actionAckRefs.current.delete(requestId);
      }, COMPACT_CLIENT_TIMEOUT_MS);
    } else if (item.id.startsWith("stoptask:")) {
      const taskId = item.id.slice("stoptask:".length);
      target.timeoutId = window.setTimeout(() => {
        if (actionAckRefs.current.get(requestId) !== target) return;
        actionAckRefs.current.delete(requestId);
        const error = "Task stop was not confirmed. The task may still be running; you can retry.";
        setTaskMonitorState((previous) => failTaskStop(previous, threadId, taskId, error));
        setMessagesMap((previous) => {
          const updated = (previous[threadId] ?? []).map((message): ThreadMessageLike =>
            message.id === ackId
              ? { ...message, content: [{ type: "text", text: `⚠ ${error}` }] }
              : message,
          );
          if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
          return { ...previous, [threadId]: updated };
        });
      }, TASK_STOP_CONFIRM_TIMEOUT_MS);
    }
    actionAckRefs.current.set(requestId, target);
    actionThreadIdsRef.current.add(threadId);
    bridge.current.sendAction(
      item.id,
      threadId,
      { requestId },
      projectForThreadId(threadId),
    );
    return true;
  }, [inputId, setBlockingActionForThread]);
  invokeActionRef.current = invokeAction;

  // ── onEdit ───────────────────────────────────────────────────────────────
  // parentId = 被编辑 user 消息的前一条消息 ID；截断到 parentId，重新插入编辑后的
  // user 消息并重发。显式 threadId 让取消终态即使在后台到达也不会串到当前线程。
  const executeEdit = useCallback(async (threadId: string, message: AppendMessage) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const text = (message.content as any[])
      .filter((p: { type: string }) => p.type === "text")
      .map((p: { text: string }) => p.text)
      .join("");
    if (!text.trim() || blockingActionsRef.current[threadId]) return;
    const serviceBlocked = serviceStateRef.current !== undefined &&
      ["checking", "starting", "failed"].includes(serviceStateRef.current.status);
    const serviceBusy = deferredSubmissionInFlightRef.current.has(threadId) ||
      pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
    if (activeRunsRef.current.has(threadId)) {
      const activeRunId = activeTaskRunIdsRef.current[threadId];
      if (activeRunId && cancelledRunIdsRef.current[threadId] === activeRunId) {
        // Latest Update wins while the cancelled run drains. The exact source
        // and parent are validated again against the post-terminal branch.
        pendingCancelledEditsRef.current.set(threadId, message);
      }
      return;
    }
    if (serviceBlocked || serviceBusy) return;
    const parentId = message.parentId ?? null;
    const { attachmentData, storedAttachments } = extractAttachments(message);
    const sendText = expandSlashCommands(text, commands);
    const newUserMessage: ThreadMessageLike = {
      id: `user-${Date.now()}-${++messageIdSeq.current}`,
      role: "user" as const,
      content: [{ type: "text" as const, text }],
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      ...(storedAttachments.length > 0 && { attachments: storedAttachments } as any),
    };

    // Validate and replace in the same latest-state transaction. flushSync is intentional:
    // startRun must not escape before React has executed the functional updater and proved
    // that the source and parent still exist in this exact owning thread.
    let editedMessages: ThreadMessageLike[] | null = null;
    // 0.5.9.9001: an edit in older pages rewrites the conversation from there, so it
    // applies to the shown window, whose newer pages are then obsolete.
    rewritingThreadsRef.current.add(threadId);
    flushSync(() => {
      setMessagesMap((previous) => {
        if (!message.sourceId || !(previous[threadId] ?? []).some(
          (candidate) => candidate.id === message.sourceId,
        )) return previous;
        const edit = applyEdit(previous[threadId] ?? [], parentId, newUserMessage);
        if (!edit.applied) return previous;
        editedMessages = edit.messages;
        if (usesClientPersistence) {
          saveMessages(inputId, usesClientPersistence, threadId, edit.messages);
        }
        return { ...previous, [threadId]: edit.messages };
      });
    });
    rewritingThreadsRef.current.delete(threadId);
    if (editedMessages !== null) endDetachedWindow(threadId);
    if (editedMessages === null) {
      pendingCancelledEditsRef.current.delete(threadId);
      console.warn("[shinyAssistantUI] edit aborted because its parent message is stale");
      return;
    }
    pendingCancelledEditsRef.current.delete(threadId);
    messageQueueRef.current.delete(threadId);
    if (currentThreadIdRef.current === threadId) {
      setSubmissionRevision((revision) => revision + 1);
    }
    startRun(threadId, (runId) => {
      requestIdeContextFor(threadId);
      bridge.current.sendUserMessage(
        sendText, threadId,
        attachmentData.length > 0 ? attachmentData : undefined,
        capabilityContract.ide ? { selectionVisible: selectionVisibleRef.current } : undefined,
        undefined,
        runId,
        undefined,
        projectForThreadId(threadId),
      );
    });
  }, [inputId, startRun, commands, projectForThreadId, requestIdeContextFor, capabilityContract.ide, usesClientPersistence]);

  const onEdit = useCallback(
    async (message: AppendMessage) => executeEdit(currentThreadId, message),
    [currentThreadId, executeEdit],
  );
  retryPendingCancelledEditRef.current = (threadId: string) => {
    const pending = pendingCancelledEditsRef.current.get(threadId);
    if (!pending) return;
    const serviceBlocked = serviceStateRef.current !== undefined &&
      ["checking", "starting", "failed"].includes(serviceStateRef.current.status);
    const serviceBusy = deferredSubmissionInFlightRef.current.has(threadId) ||
      pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
    if (serviceBlocked || serviceBusy || activeRunsRef.current.has(threadId)) return;
    void executeEdit(threadId, pending);
  };

  // ── onReload ─────────────────────────────────────────────────────────────
  // parentId = 触发本次 assistant 回复的原 user 消息 ID。
  const onReload = useCallback(
    async (parentId: string | null, config: StartRunConfig) => {
      const threadId = currentThreadId;
      if (blockingActionsRef.current[threadId]) return;
      const serviceBlocked = serviceStateRef.current !== undefined &&
        ["checking", "starting", "failed"].includes(serviceStateRef.current.status);
      const serviceBusy = deferredSubmissionInFlightRef.current.has(threadId) ||
        pendingSubmissionsRef.current.some((item) => item.threadId === threadId);
      if (serviceBlocked || serviceBusy || activeRunsRef.current.has(threadId)) return;

      type ReloadRequest = {
        userText: string;
        attachmentData: AttachmentData[];
        quote: QuoteInfo | undefined;
      };
      const transaction: { request?: ReloadRequest; unavailableBinary: boolean } = {
        unavailableBinary: false,
      };

      // The reload adapter is render-bound, but its branch can be replaced before React
      // invokes this callback. Validate source + parent, derive replay data, and truncate
      // against one latest-state snapshot so a stale adapter cannot escape into startRun.
      rewritingThreadsRef.current.add(threadId);
      flushSync(() => {
        setMessagesMap((previous) => {
          const previousMessages = previous[threadId] ?? [];
          const sourceId = config.sourceId;
          const sourceIndex = sourceId
            ? previousMessages.findIndex((message) => message.id === sourceId)
            : -1;
          let parentIndex = parentId
            ? previousMessages.findIndex((message) => message.id === parentId)
            : -1;
          // A turn spans several assistant rows (text, one row per tool call). Reload from
          // any row of it, e.g. a tool-only turn end (Plan 172), replays the turn's user message.
          while (parentIndex > 0 && previousMessages[parentIndex]?.role === "assistant") {
            parentIndex -= 1;
          }
          const sourceMessage = sourceIndex >= 0 ? previousMessages[sourceIndex] : undefined;
          const parentMessage = parentIndex >= 0 ? previousMessages[parentIndex] : undefined;
          if (
            config.parentId !== parentId ||
            sourceIndex <= parentIndex ||
            sourceMessage?.role !== "assistant" ||
            parentMessage?.role !== "user"
          ) return previous;

          const rawContent = parentMessage.content;
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const contentArr: any[] = Array.isArray(rawContent) ? rawContent : [];
          const userText = contentArr
            .filter((content) => content?.type === "text")
            .map((content) => content.text as string)
            .join("");
          if (!userText) return previous;

          const { attachmentData } = extractAttachments(parentMessage);
          const missingBinary = attachmentData.some(
            (attachment) => attachment.type !== "text" && !attachment.data,
          );
          if (missingBinary) {
            transaction.unavailableBinary = true;
            const warningId = `reload-attachment-unavailable-${parentId}`;
            if (previousMessages.some((message) => message.id === warningId)) return previous;
            const warnedMessages: ThreadMessageLike[] = [
              ...previousMessages,
              {
                id: warningId,
                role: "assistant" as const,
                status: { type: "complete" as const, reason: "stop" as const },
                content: [{
                  type: "text" as const,
                  text: "⚠ Cannot regenerate this response because attachment data is no longer available. Reattach the file and send a new message.",
                }],
              },
            ];
            if (usesClientPersistence) {
              saveMessages(inputId, usesClientPersistence, threadId, warnedMessages);
            }
            return { ...previous, [threadId]: warnedMessages };
          }

          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          const quote = (parentMessage as any).metadata?.custom?.quote as QuoteInfo | undefined;
          const reloadedMessages = previousMessages.slice(0, parentIndex + 1);
          transaction.request = { userText, attachmentData, quote };
          if (usesClientPersistence) {
            saveMessages(inputId, usesClientPersistence, threadId, reloadedMessages);
          }
          return { ...previous, [threadId]: reloadedMessages };
        });
      });
      rewritingThreadsRef.current.delete(threadId);
      if (transaction.request) endDetachedWindow(threadId);

      const request = transaction.request;
      if (!request) {
        if (!transaction.unavailableBinary) {
          console.warn("[shinyAssistantUI] reload aborted because its source or parent message is stale");
        }
        return;
      }

      // Branch-changing operations own queue hygiene: old clock items must not drain onto
      // the replacement branch. This does not change Stop/cancel's separate continue policy.
      messageQueueRef.current.delete(threadId);
      startRun(threadId, (runId) => bridge.current.sendReload(
        request.userText,
        threadId,
        runId,
        projectForThreadId(threadId),
        request.attachmentData.length > 0 ? request.attachmentData : undefined,
        request.quote,
      ));
    },
    [currentThreadId, inputId, startRun, projectForThreadId, usesClientPersistence]
  );

  // ── onCancel ─────────────────────────────────────────────────────────────
  const onCancel = useCallback(async () => {
    const threadId = currentThreadId;
    const runId = activeTaskRunIdsRef.current[threadId];
    if (runId) cancelledRunIdsRef.current[threadId] = runId;
    // Do NOT null streamingIdRef here — in-flight chunks that arrive before R
    // detects the cancel would create a new message bubble (second AI avatar).
    // Let onDone null it naturally once the stream is fully closed.
    setThreadRunning(threadId, false);
    if (usesRunStateProtocol) setThreadRunPhase(threadId, "cancelled");
    // Do NOT clear callbacks here — R will still send on_tool_result / on_done
    // during drain mode after interrupt. Let onDone clear them naturally.
    bridge.current.sendCancel(threadId, runId);
    // 0.5.9.9009: the CLI's own turn has no backend run-state; settle it locally
    // if its end signal never arrives after Stop.
    if (runId && cliTurnRunsRef.current.get(threadId)?.runId === runId) {
      armRunSettleFallback(threadId, runId, true);
    }
  }, [currentThreadId]);

  // ── new thread creation ──────────────────────────────────────────────────
  // Workspace folder actions pass an explicit project so thread ownership does
  // not depend on whichever workingDir happened to be selected previously.
  // Plan 209: a chat made in this page that never got a message, a thread action
  // (mode, model…), a queued or
  // pending send, a run, a draft, attachments or a manual title is a placeholder.
  // "New chat" reuses it, and leaving it drops its row, so blank rows never pile up.
  const isBlankLocalThread = useCallback((threadId: string) => {
    if (!thisSessionThreadIds.current.has(threadId) ||
        serverSessionIdsRef.current.has(threadId) ||
        deletedThreadIdsRef.current.has(threadId) ||
        activeRunsRef.current.has(threadId) ||
        actionThreadIdsRef.current.has(threadId) ||
        manualTitleIds.current.has(threadId)) return false;
    if ((messagesMapRef.current[threadId]?.length ?? 0) > 0) return false;
    if (messageQueueRef.current.size(threadId) > 0) return false;
    if (pendingSubmissionsRef.current.some((item) => item.threadId === threadId)) return false;
    if (threadId === currentThreadIdRef.current) {
      const composer = runtimeRef.current?.thread.composer.getState() as
        { text?: string; attachments?: readonly unknown[] } | undefined;
      if ((composer?.text ?? "").trim().length > 0) return false;
      if ((composer?.attachments?.length ?? 0) > 0) return false;
    } else if (composerDraftsRef.current.hasDraft(threadId)) {
      return false;
    }
    return true;
  }, []);

  // Drop blank placeholders other than `keepId` (call before switching away so
  // the live composer still belongs to the thread being left).
  const dropBlankLocalThreads = useCallback((keepId: string) => {
    const drop = Array.from(thisSessionThreadIds.current)
      .filter((id) => id !== keepId && isBlankLocalThread(id));
    if (drop.length === 0) return;
    const dropped = new Set(drop);
    for (const id of drop) {
      thisSessionThreadIds.current.delete(id);
      knownThreadIdsRef.current.delete(id);
      threadProjectsRef.current.delete(id);
      composerDraftsRef.current.delete(id);
      sessionLoadStates.current.delete(id);
    }
    setThreads((previous) => {
      const next = previous.filter((thread) => !dropped.has(thread.id));
      if (next.length === previous.length) return previous;
      saveThreads(inputId, usesClientPersistence, next);
      return next;
    });
    setMessagesMap((previous) => {
      if (!drop.some((id) => id in previous)) return previous;
      const next = { ...previous };
      for (const id of drop) delete next[id];
      return next;
    });
  }, [inputId, usesClientPersistence, isBlankLocalThread, setMessagesMap]);

  // Plan 211: apply the restore target picked from the first catalog.
  useEffect(() => {
    if (!pendingRestore) return;
    setPendingRestore(null);
    const { threadId, project, draft, switchTo } = pendingRestore;
    if (draft) composerDraftsRef.current.set(threadId, draft);
    if (!switchTo || threadId === currentThreadIdRef.current) {
      const composer = runtimeRef.current?.thread.composer;
      if (draft && composer && composer.getState().text !== draft) composer.setText(draft);
      return;
    }
    dropBlankLocalThreads(threadId);
    switchCurrentThread(threadId, false);
    if (workspaceMode && project && project !== workingDirRef.current) {
      workingDirRef.current = project;
      setWorkingDirState(project);
      setGitBranch(undefined);
      bridge.current.sendSetWorkingDir(project);
    }
    if (serverSessionIdsRef.current.has(threadId)) requestSessionLoad(threadId);
  }, [pendingRestore, dropBlankLocalThreads, switchCurrentThread, workspaceMode, requestSessionLoad]);

  const createNewThread = useCallback((projectOverride?: string) => {
    const explicitProject = typeof projectOverride === "string" && projectOverride.length > 0
      ? projectOverride
      : undefined;
    const targetProject = workspaceMode
      ? explicitProject ?? (workingDirRef.current || undefined)
      : undefined;
    const reusable = [currentThreadIdRef.current, ...thisSessionThreadIds.current].find((id) =>
      isBlankLocalThread(id) &&
      (!workspaceMode || threadProjectsRef.current.get(id) === targetProject)
    );
    if (reusable) {
      if (workspaceMode && explicitProject && explicitProject !== workingDirRef.current) {
        workingDirRef.current = explicitProject;
        setWorkingDirState(explicitProject);
        setWorkspaceProjectOrder((previous) =>
          previous.includes(explicitProject) ? previous : [explicitProject, ...previous]
        );
        bridge.current.sendSetWorkingDir(explicitProject);
      }
      dropBlankLocalThreads(reusable);
      switchCurrentThread(reusable);
      return;
    }
    dropBlankLocalThreads("");
    if (workspaceMode && explicitProject) {
      const projectChanged = explicitProject !== workingDirRef.current;
      workingDirRef.current = explicitProject;
      setWorkingDirState(explicitProject);
      setWorkspaceProjectOrder((previous) =>
        previous.includes(explicitProject) ? previous : [explicitProject, ...previous]
      );
      if (projectChanged) bridge.current.sendSetWorkingDir(explicitProject);
    }

    const newId = makeThreadId();
    knownThreadIdsRef.current.add(newId);
    thisSessionThreadIds.current.add(newId);
    const project = workspaceMode
      ? explicitProject ?? (workingDirRef.current || undefined)
      : undefined;
    if (project) threadProjectsRef.current.set(newId, project);
    const newThread: ExternalStoreThreadData<"regular"> = {
      id: newId,
      status: "regular",
      title: "New chat",
      ...(project ? { custom: { project, projectLabel: projectLabel(project) } } : {}),
    };
    setThreads((previous) => {
      const next = [newThread, ...previous];
      saveThreads(inputId, usesClientPersistence, next);
      return next;
    });
    switchCurrentThread(newId);
  }, [inputId, usesClientPersistence, workspaceMode, isBlankLocalThread, dropBlankLocalThreads, switchCurrentThread]);

  // Upstream ThreadListPrimitive.New remains parameterless for ordinary Chat.
  const switchToNewThread = useCallback(() => createNewThread(), [createNewThread]);
  const newThreadInProject = useCallback(
    (project: string) => createNewThread(project),
    [createNewThread],
  );

  // ── 线程重命名（rename）──────────────────────────────────────────────────────
  // manualTitleIds：被用户手动改过标题的线程,首条消息自动命名时不再覆盖。
  const renameThread = useCallback((threadId: string, newTitle: string) => {
    const title = newTitle.trim();
    if (!title) return;
    manualTitleIds.current.add(threadId);
    setThreads((prev) => {
      if (!prev.some((t) => t.id === threadId)) return prev;
      const next = prev.map((t) => (t.id === threadId ? { ...t, title } : t));
      saveThreads(inputId, usesClientPersistence, next);
      return next;
    });
    setArchivedThreads((prev) => {
      if (!prev.some((t) => t.id === threadId)) return prev;
      const next = prev.map((t) => (t.id === threadId ? { ...t, title } : t));
      saveArchivedThreads(inputId, usesClientPersistence, next);
      return next;
    });
    bridge.current.sendRename(threadId, title, projectForThreadId(threadId));
  }, [inputId, projectForThreadId]);

  // ── 点击文件引用 → 优先用本线程最近工具调用的精确路径，再请求 IDE 打开 ──────
  const openFile = useCallback((path: string, line?: number) => {
    if (!path) return;
    const threadId = currentThreadIdRef.current;
    const target = resolveToolFileReference(path, messages);
    const project = projectForThreadId(threadId);
    if (config?.file_open_protocol === 1) {
      return fileOpenClient.current.open(target, line, { threadId, project });
    }
    bridge.current.sendOpenFile(
      target,
      line,
      threadId,
      project,
    );
  }, [messages, projectForThreadId, config?.file_open_protocol]);
  const fileOpeningEnabled = config?.file_open === true;
  // 0.5.8.9041: "Show in Files pane" for images (R `on_reveal_file`).
  const fileRevealEnabled = config?.file_reveal === true;
  const revealFile = useCallback((path: string) => {
    if (!path) return;
    const threadId = currentThreadIdRef.current;
    bridge.current.sendRevealFile(path, threadId, projectForThreadId(threadId));
  }, [projectForThreadId]);
  const fileReferenceCandidate = useCallback((path: string) =>
    resolveToolFileReference(path, messages), [messages]);
  const fileReferences: FileReferenceView | undefined = fileOpeningEnabled && config?.file_reference_protocol === 1
    ? {
      client: fileReferenceClient.current, threadId: currentThreadId,
      project: projectForThreadId(currentThreadId), candidate: fileReferenceCandidate,
    } : undefined;
  const fileReferenceRun = useRef({ threadId: currentThreadId, isRunning });
  useEffect(() => {
    const previous = fileReferenceRun.current;
    if (previous.threadId !== currentThreadId || (previous.isRunning && !isRunning)) {
      fileReferenceClient.current.invalidate(currentThreadId);
    }
    fileReferenceRun.current = { threadId: currentThreadId, isRunning };
  }, [currentThreadId, isRunning]);
  // 代码块"Run in Console"：在用户活 R 会话执行(addin/RStudio；config.console_run 开启才暴露)。
  const consoleRunEnabled = config?.console_run === true;
  const runInConsole = useCallback((code: string) => {
    if (!code) return;
    const threadId = currentThreadIdRef.current;
    bridge.current.sendRunInConsole(code, threadId, projectForThreadId(threadId));
  }, [projectForThreadId]);

  const clearThreadRuntimeState = useCallback((threadId: string) => {
    const omitThread = <T,>(previous: Record<string, T>): Record<string, T> => {
      if (!(threadId in previous)) return previous;
      const next = { ...previous };
      delete next[threadId];
      return next;
    };

    activeRunsRef.current.delete(threadId);
    delete activeTaskRunIdsRef.current[threadId];
    delete runSeqRef.current[threadId];
    delete runSettlersRef.current[threadId];
    delete streamingIdsRef.current[threadId];
    manualTitleIds.current.delete(threadId);
    bridge.current.setRunCallbacks(threadId, null);
    messageQueueRef.current.delete(threadId);
    pendingCancelledEditsRef.current.delete(threadId);

    const nextPhases = omitThread(runPhaseMapRef.current);
    runPhaseMapRef.current = nextPhases;
    setRunPhaseMap(nextPhases);
    const nextStages = omitThread(runStageMapRef.current);
    runStageMapRef.current = nextStages;
    setRunStageMap(nextStages);
    const nextQueuePositions = omitThread(runQueuePositionMapRef.current);
    runQueuePositionMapRef.current = nextQueuePositions;
    setRunQueuePositionMap(nextQueuePositions);
    setThreadRunning(threadId, false);
    setWarmingThreads((previous) => {
      const next = new Set(previous);
      next.delete(threadId);
      return next;
    });
    setWarmingResumingThreads((previous) => {
      const next = new Set(previous);
      next.delete(threadId);
      return next;
    });

    setMessagesMap((previous) => omitThread(previous));
    setSuggestionsMap((previous) => omitThread(previous));
    setArtifactsMap((previous) => omitThread(previous));
    setActiveArtifactIds((previous) => omitThread(previous));
    setUsageMap((previous) => omitThread(previous));
    setUsageHistoryMap((previous) => omitThread(previous));
    setAgentStateMap((previous) => omitThread(previous));
    setRateLimitMap((previous) => omitThread(previous));
    setApprovalQueueMap((previous) => omitThread(previous));
    endedAgentCallsRef.current.delete(threadId);
    setStatusTextMap((previous) => omitThread(previous));
    setServerCommandsByThread((previous) => omitThread(previous));
    setDismissedChecklistRevisions((previous) => omitThread(previous));
    setLatestTaskActivityIds((previous) => omitThread(previous));
    setPermissionValues((previous) => omitThread(previous));
    setPermissionPending((previous) => omitThread(previous));
    setPermissionErrors((previous) => omitThread(previous));
    setModelValues((previous) => omitThread(previous));
    setModelPending((previous) => omitThread(previous));
    setModelErrors((previous) => omitThread(previous));
    permissionPendingRef.current = omitThread(permissionPendingRef.current);
    modelPendingRef.current = omitThread(modelPendingRef.current);
    setBlockingActionForThread(threadId);

    for (const [requestId, request] of permissionRequestsRef.current) {
      if (request.threadId === threadId) permissionRequestsRef.current.delete(requestId);
    }
    for (const [requestId, request] of modelRequestsRef.current) {
      if (request.threadId === threadId) modelRequestsRef.current.delete(requestId);
    }
    for (const [requestId, action] of actionAckRefs.current) {
      if (action.threadId !== threadId) continue;
      if (action.timeoutId !== undefined) window.clearTimeout(action.timeoutId);
      actionAckRefs.current.delete(requestId);
    }
    if (deferredSubmissionInFlightRef.current.delete(threadId)) {
      queueMicrotask(() => drainPendingSubmissionsRef.current());
    }
  }, [setBlockingActionForThread, setThreadRunning]);

  // Remove a deleted conversation's row from the active and archived lists.
  const removeThreadRows = useCallback((threadId: string) => {
    setThreads((prev) => {
      const inActive = prev.some((t) => t.id === threadId);
      if (!inActive) return prev;
      const next = prev.filter((t) => t.id !== threadId);
      saveThreads(inputId, usesClientPersistence, next);
      deleteMessages(inputId, usesClientPersistence, threadId);
      if (threadId === currentThreadIdRef.current) {

        switchAwayFrom(threadId, prev, false);
      }
      return next;
    });
    setArchivedThreads((prev) => {
      const inArchived = prev.some((t) => t.id === threadId);
      if (!inArchived) return prev;
      const next = prev.filter((t) => t.id !== threadId);
      saveArchivedThreads(inputId, usesClientPersistence, next);
      deleteMessages(inputId, usesClientPersistence, threadId);
      return next;
    });
  }, [inputId, usesClientPersistence, switchAwayFrom]);
  const removeThreadRowsRef = useRef(removeThreadRows);
  removeThreadRowsRef.current = removeThreadRows;

  // 0.5.8.9042: the server's answer to a delete. Done: the row goes. Failed:
  // the row comes back (the server also re-sends the catalog) and says so.
  useEffect(() => {
    bridge.current.onDeleteSessionResult((data) => {
      const request = data.requestId ? deleteRequestsRef.current.get(data.requestId) : undefined;
      if (!request || !data.requestId) return;
      deleteRequestsRef.current.delete(data.requestId);
      window.clearTimeout(request.timer);
      const threadId = request.threadId;
      if (data.ok) {
        removeThreadRowsRef.current(threadId);
        setDeletingThreads((previous) => {
          const next = { ...previous };
          delete next[threadId];
          return next;
        });
        return;
      }
      deletedThreadIdsRef.current.delete(threadId);
      knownThreadIdsRef.current.add(threadId);
      setDeletingThreads((previous) => ({ ...previous, [threadId]: "failed" }));
      window.setTimeout(() => {
        setDeletingThreads((previous) => {
          if (previous[threadId] !== "failed") return previous;
          const next = { ...previous };
          delete next[threadId];
          return next;
        });
      }, DELETE_FAILED_SHOWN_MS);
    });
    const requests = deleteRequestsRef.current;
    return () => {
      for (const request of requests.values()) window.clearTimeout(request.timer);
      requests.clear();
    };
  }, []);

  // ── threadList adapter ───────────────────────────────────────────────────
  const threadListThreads = useMemo(() => threads.map((thread) => {
    const phase = runPhaseMap[thread.id];
    const activePhase = phase === "queued" || phase === "connecting" || phase === "running";
    const custom = { ...(thread.custom ?? {}) };
    if (activePhase) custom.runPhase = phase;
    else delete custom.runPhase;
    const deleting = deletingThreads[thread.id];
    if (deleting) custom.deleting = deleting;
    else delete custom.deleting;
    if (workspaceMode) {
      const taskCount = selectThreadTaskMonitor(taskMonitorState, thread.id).active.length;
      if (taskCount > 0) custom.activeTaskCount = taskCount;
      else delete custom.activeTaskCount;
    }
    return { ...thread, custom };
  }), [threads, runPhaseMap, taskMonitorState, workspaceMode, deletingThreads]);
  const archivedListThreads = useMemo(() => {
    if (!Object.keys(deletingThreads).length) return archivedThreads;
    return archivedThreads.map((thread) => deletingThreads[thread.id]
      ? { ...thread, custom: { ...(thread.custom ?? {}), deleting: deletingThreads[thread.id] } }
      : thread);
  }, [archivedThreads, deletingThreads]);
  const threadListAdapter = useMemo(
    () => ({
      threadId: currentThreadId,
      threads: threadListThreads,
      archivedThreads: archivedListThreads,
      onSwitchToNewThread: switchToNewThread,
      onSwitchToThread: (threadId: string) => {
        // Plan 209: leaving a blank new chat drops its row.
        dropBlankLocalThreads(threadId);
        switchCurrentThread(threadId);
        const project = projectForThreadId(threadId);
        if (workspaceMode && project && project !== workingDirRef.current) {
          workingDirRef.current = project;
          setWorkingDirState(project);
          setGitBranch(undefined);
          bridge.current.sendSetWorkingDir(project);
        }
        // 注意：不在切换线程时清空 callbacks——正在运行的流应继续完成
        // Server-backed history may keep growing after its first hydration (for
        // example a background task finishing). Explicitly switching back starts
        // a fresh traversal; loading requests still de-duplicate above.
        if (serverSessionIdsRef.current.has(threadId)) {
          if (proactiveSkipNextHistoryRefreshRef.current.delete(threadId)) {
            sessionLoadStates.current.set(threadId, "loaded");
          } else {
            requestSessionLoad(threadId, true);
          }
        }
      },
      onArchive: (threadId: string) => {
        if (activeRunsRef.current.has(threadId)) {
          bridge.current.sendCancel(threadId, activeTaskRunIdsRef.current[threadId]);
        }
        cancelPendingSubmissions(threadId);
        messageQueueRef.current.delete(threadId);
        pendingCancelledEditsRef.current.delete(threadId);
        setBlockingActionForThread(threadId);
        setThreads((prev) => {
          const target = prev.find((t) => t.id === threadId);
          const next = prev.filter((t) => t.id !== threadId);
          saveThreads(inputId, usesClientPersistence, next);
          if (target) {
            setArchivedThreads((arch) => {
              const nextArch = [
                { ...target, status: "archived" as const },
                ...arch,
              ];
              saveArchivedThreads(inputId, usesClientPersistence, nextArch);
              return nextArch;
            });
          }
          if (threadId === currentThreadId) {
            switchAwayFrom(threadId, prev);
          }
          return next;
        });
        // 方案B：通知服务端持久化软隐藏（可恢复）。
        bridge.current.sendArchiveSession(threadId, true, projectForThreadId(threadId));
      },
      onUnarchive: (threadId: string) => {
        setArchivedThreads((prev) => {
          const target = prev.find((t) => t.id === threadId);
          const next = prev.filter((t) => t.id !== threadId);
          saveArchivedThreads(inputId, usesClientPersistence, next);
          if (target) {
            setThreads((active) => {
              const nextActive = [
                { ...target, status: "regular" as const },
                ...active,
              ];
              saveThreads(inputId, usesClientPersistence, nextActive);
              return nextActive;
            });
          }
          return next;
        });
        bridge.current.sendArchiveSession(threadId, false, projectForThreadId(threadId));
      },
      onDelete: (threadId: string) => {
        // Plan 208: a chat created in this page that already reached the backend
        // (listed by the catalog, or has messages) is deleted there too (read before the tracking below is cleared); R maps
        // the local id to its session. A blank new chat is only removed here.
        const wasServerSession = !thisSessionThreadIds.current.has(threadId) ||
          serverSessionIdsRef.current.has(threadId) ||
          (messagesMapRef.current[threadId]?.length ?? 0) > 0;
        if (activeRunsRef.current.has(threadId)) {
          bridge.current.sendCancel(threadId, activeTaskRunIdsRef.current[threadId]);
        }
        // 0.5.8.9042: with the result protocol the row stays (marked "Deleting…")
        // until the server confirms; the rest of the thread state goes now.
        const awaitResult = deleteProtocol && wasServerSession;
        if (awaitResult && deletingThreads[threadId] === "deleting") return;
        deletedThreadIdsRef.current.add(threadId);
        knownThreadIdsRef.current.delete(threadId);
        clearProactiveThreadTracking(threadId);
        composerDraftsRef.current.delete(threadId);
        cancelPendingSubmissions(threadId);
        clearThreadRuntimeState(threadId);
        clearThreadHistoryTracking(threadId);
        if (awaitResult) {
          if (threadId === currentThreadId) switchAwayFrom(threadId, threads, false);
          const requestId = `delete-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
          const timer = window.setTimeout(() => {
            // No answer at all (R gone): give the row back; nothing was confirmed.
            if (!deleteRequestsRef.current.delete(requestId)) return;
            deletedThreadIdsRef.current.delete(threadId);
            setDeletingThreads((previous) => {
              const next = { ...previous };
              delete next[threadId];
              return next;
            });
          }, DELETE_RESULT_TIMEOUT_MS);
          deleteRequestsRef.current.set(requestId, { threadId, timer });
          setDeletingThreads((previous) => ({ ...previous, [threadId]: "deleting" }));
          bridge.current.sendDeleteSession(threadId, projectForThreadId(threadId), requestId);
          return;
        }
        removeThreadRows(threadId);
        // 方案B：server 上真实存在的 session 才通知后端真删磁盘 transcript（不可逆）。
        // 本次新建、从未上传 server 的空白线程只在本地移除。
        if (wasServerSession) {
          bridge.current.sendDeleteSession(threadId, projectForThreadId(threadId));
        }
      },
    }),
    [inputId, currentThreadId, threads, threadListThreads, archivedThreads, switchAwayFrom,
      cancelPendingSubmissions, clearThreadHistoryTracking, clearThreadRuntimeState,
      clearProactiveThreadTracking, setBlockingActionForThread, workspaceMode, projectForThreadId, dropBlankLocalThreads,
      archivedListThreads, deleteProtocol, deletingThreads, removeThreadRows]
  );

  const sendToolApproval = useCallback(
    (toolCallId: string, approved: boolean, opts?: { suggestionIdx?: number; suggestionIdxs?: number[]; customMessage?: string; answers?: Record<string, string | string[]>; updatedInput?: Record<string, unknown> }) => {
      bridge.current.sendToolApproval(toolCallId, approved, opts);
      setMessagesMap((previous) => {
        const next = { ...previous };
        let changed = false;
        for (const [threadId, messages] of Object.entries(previous)) {
          const updated = markToolApprovalSubmitted(messages, toolCallId, approved);
          if (updated === messages) continue;
          next[threadId] = updated;
          changed = true;
          if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
        }
        return changed ? next : previous;
      });
    },
    [inputId, usesClientPersistence, setMessagesMap],
  );

  const setPermissionMode = useCallback((nextValue: string) => {
    // The server-offered options are the allowlist: Claude modes, or a
    // backend-specific set such as Kiro ask / trust_all.
    if (!permissionCapability) return;
    const threadId = currentThreadIdRef.current;
    const option = permissionCapability.options.find((item) => item.value === nextValue);
    if (!option || option.disabled) return;

    const requestId = makeActionRequestId();
    const pending = { requestId, requested: nextValue };
    permissionPendingRef.current = {
      ...permissionPendingRef.current,
      [threadId]: pending,
    };
    permissionRequestsRef.current.set(requestId, { threadId, requested: nextValue });
    setPermissionPending(permissionPendingRef.current);
    setPermissionErrors((prev) => ({ ...prev, [threadId]: null }));
    actionThreadIdsRef.current.add(threadId);
    bridge.current.sendAction(`permissions:${nextValue}`, threadId, {
      requestId,
      silent: true,
    }, projectForThreadId(threadId));
  }, [permissionCapability]);

  const setThinking = useCallback((nextValue: string) => {
    if (!thinkingCapability) return;
    if (!thinkingCapability.options.some((o) => o.value === nextValue)) return;
    setThinkingValue(nextValue);   // 乐观显示；R 侧改状态并重连（下条消息 resume 生效）
    const threadId = currentThreadIdRef.current;
    actionThreadIdsRef.current.add(threadId);
    bridge.current.sendAction(`thinking:${nextValue}`, threadId, {
      requestId: makeActionRequestId(),
      silent: true,
    }, projectForThreadId(threadId));
  }, [thinkingCapability]);
  const thinking = thinkingCapability
    ? {
        value: thinkingValue ?? thinkingCapability.value,
        options: thinkingCapability.options,
        setValue: setThinking,
      }
    : undefined;

  const currentModelValue = modelCapability
    ? modelValues[currentThreadId] ?? modelCapability.value
    : undefined;
  const modelOptions = useMemo(
    () => modelCapability
      ? effectiveModelOptions(modelCapability.options, cliModelOptions, currentModelValue)
      : [],
    [modelCapability, cliModelOptions, currentModelValue],
  );
  const selectableModelsRef = useRef<ModelOption[]>([]);
  selectableModelsRef.current = modelOptions;
  const setModel = useCallback((nextValue: string) => {
    if (!modelCapability) return;
    const target = selectableModelsRef.current.find((o) => o.value === nextValue);
    if (!target || target.notOffered) return;
    const threadId = currentThreadIdRef.current;
    if (modelPendingRef.current[threadId]) return;
    const requestId = makeActionRequestId();
    const pending = { requestId, requested: nextValue };
    const nextPending = { ...modelPendingRef.current, [threadId]: pending };
    modelPendingRef.current = nextPending;
    setModelPending(nextPending);
    setModelErrors((previous) => ({ ...previous, [threadId]: null }));
    modelRequestsRef.current.set(requestId, { threadId, requested: nextValue });
    actionThreadIdsRef.current.add(threadId);
    bridge.current.sendAction(`model:${nextValue}`, threadId, {
      requestId,
      silent: true,
    }, projectForThreadId(threadId));
  }, [modelCapability]);
  const currentModelPending = modelPending[currentThreadId];
  const model = modelCapability
    ? {
        value: currentModelValue ?? modelCapability.value,
        options: modelOptions,
        pending: Boolean(currentModelPending),
        requested: currentModelPending?.requested ?? null,
        error: modelErrors[currentThreadId] ?? null,
        setValue: setModel,
        pickerOpen: modelPickerOpen,
        setPickerOpen: setModelPickerOpen,
      }
    : undefined;

  // Plan 197: MCP status for the inspector (Claude backend only).
  const { mcpCapable, mcpCanToggle } = useMemo(() => {
    const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
    const raw = caps?.mcp as { version?: unknown; toggle?: unknown } | undefined;
    // Plan 201: Kiro declares toggle = FALSE (no enable/disable method).
    return { mcpCapable: raw?.version === 1, mcpCanToggle: raw?.toggle !== false };
  }, [config]);
  const sendMcpAction = useCallback((actionId: string, threadId: string,
    options: { requestId: string; silent: boolean }) => {
    actionThreadIdsRef.current.add(threadId);
    bridge.current.sendAction(actionId, threadId, options, projectForThreadId(threadId));
  }, []); // eslint-disable-line react-hooks/exhaustive-deps
  const makeMcpRequestId = useCallback(() => makeActionRequestId(), []); // eslint-disable-line react-hooks/exhaustive-deps
  const { api: mcp, consume: consumeMcp } = useMcpStatus({
    enabled: mcpCapable, canToggle: mcpCanToggle, threadId: currentThreadId, isRunning,
    turnKey: messagesMap[currentThreadId]?.length ?? 0,
    send: sendMcpAction, makeRequestId: makeMcpRequestId,
  });
  // Plan 199: structured context usage for the inspector's Context tab.
  const contextViewCapable = useMemo(() => {
    const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
    return (caps?.context_view as { version?: unknown } | undefined)?.version === 1;
  }, [config]);
  const { api: contextView, consume: consumeContextView } = useContextView({
    enabled: contextViewCapable, threadId: currentThreadId,
    dispatch: sendMcpAction, makeRequestId: makeMcpRequestId,
  });
  mcpConsumeRef.current = (result) => consumeMcp(result) || consumeContextView(result);

  const currentPermissionPending = permissionPending[currentThreadId];
  // The saved default (a Claude setting) applies only when the current backend
  // offers it; otherwise e.g. Kiro's persisted ask / trust_all would be hidden.
  const offeredDefaultPermissionMode =
    defaultPermissionMode &&
    permissionCapability?.options.some((option) => option.value === defaultPermissionMode)
      ? defaultPermissionMode
      : undefined;
  const permissionMode: PermissionModeState | undefined = permissionCapability
    ? {
        value: currentPermissionPending?.requested
          ?? permissionValues[currentThreadId]
          ?? offeredDefaultPermissionMode
          ?? permissionCapability.value,
        options: permissionCapability.options,
        pending: Boolean(currentPermissionPending),
        error: permissionErrors[currentThreadId] ?? null,
        setValue: setPermissionMode,
      }
    : undefined;

  const checklistSnapshot = useMemo(
    () => buildChecklistSnapshot(messages),
    [messages],
  );
  const checklist = useMemo(() => {
    if (!checklistSnapshot.revision || checklistSnapshot.visibleItems.length === 0) return undefined;
    if (checklistSnapshot.staleAfterUserTurn) return undefined;
    if (dismissedChecklistRevisions[currentThreadId] === checklistSnapshot.revision) return undefined;
    return { ...checklistSnapshot, threadId: currentThreadId };
  }, [checklistSnapshot, currentThreadId, dismissedChecklistRevisions]);
  const dismissChecklist = useCallback((threadId: string, revision: string) => {
    if (!threadId || !revision) return;
    setDismissedChecklistRevisions((previous) => {
      if (previous[threadId] === revision) return previous;
      return { ...previous, [threadId]: revision };
    });
  }, []);
  const currentTaskMonitor = selectThreadTaskMonitor(taskMonitorState, currentThreadId);
  // 0.5.8.9020: background agents' Edit/Write calls, for the end-of-turn card.
  const turnAgentFiles = useMemo(
    () => agentLogFiles(Object.values(taskMonitorState.byThread[currentThreadId] ?? {})),
    [taskMonitorState, currentThreadId],
  );
  const latestTaskActivityId = latestTaskActivityIds[currentThreadId];
  const latestTaskActivity = latestTaskActivityId
    ? currentTaskMonitor.recentTerminal.find((task) => task.taskId === latestTaskActivityId)
    : undefined;
  const stopTask = useCallback((taskId: string) => {
    const threadId = currentThreadIdRef.current;
    const requested = requestTaskStop(taskMonitorStateRef.current, threadId, taskId);
    if (!requested.shouldDispatch) return;
    if (!invokeAction({ id: `stoptask:${taskId}`, label: "Stop task" })) {
      setTaskMonitorState((previous) => failTaskStop(
        previous, threadId, taskId, "Wait for the current action to finish, then retry Stop.",
      ));
      return;
    }
    taskMonitorStateRef.current = requested.state;
    setTaskMonitorState(requested.state);
  }, [invokeAction]);

  const runtime = useExternalStoreRuntime<ThreadMessage>({
    messageRepository,
    isRunning,
    isSendDisabled: isRunWaiting,
    suggestions,
    onNew,
    onEdit,
    onReload,
    onCancel,
    adapters: {
      threadList: threadListAdapter,
      attachments: attachmentAdapter.current,
      dictation: WebSpeechDictationAdapter.isSupported() ? new WebSpeechDictationAdapter() : undefined,
      speech: (typeof window !== "undefined" && "speechSynthesis" in window) ? new WebSpeechSynthesisAdapter() : undefined,
      feedback: config?.feedback_enabled === true ? feedbackAdapter.current : undefined,
    },
  });
  runtimeRef.current = runtime;
  if (desktopNotifierRef.current) {
    notifyThreadTitlesRef.current = (threadId) =>
      (threads.find((thread) => thread.id === threadId) ??
        archivedThreads.find((thread) => thread.id === threadId))?.title;
    notifyActivateRef.current = (threadId) => {
      try { void runtime.threads.switchToThread(threadId); } catch { /* thread gone */ }
    };
  }
  // Plan 214: a finished run's notification reads its committed last text.
  // No-op unless a run just ended with notifications on.
  useEffect(() => {
    desktopNotifierRef.current?.flush((threadId) => messagesMapRef.current[threadId]);
  }, [messagesMap]);

  useEffect(() => {
    const composer = runtimeRef.current?.thread.composer;
    if (!composer) return;
    const draft = composerDraftsRef.current.get(currentThreadId) ?? "";
    if (composer.getState().text !== draft) composer.setText(draft);
    // Add the kept attachments back in order. Each add is awaited; a switch to
    // another thread meanwhile stops the loop (the binding would add them there).
    const seq = draftRestoreRef.current.seq + 1;
    const kept = composer.getState().attachments.length === 0
      ? [...composerDraftsRef.current.getAttachments(currentThreadId)] : [];
    draftRestoreRef.current = { seq, threadId: currentThreadId, remaining: kept };
    if (kept.length === 0) return;
    const threadId = currentThreadId;
    void (async () => {
      const restore = draftRestoreRef.current;
      while (restore.remaining.length > 0) {
        if (draftRestoreRef.current.seq !== seq || currentThreadIdRef.current !== threadId) return;
        const attachment = restore.remaining[0];
        try {
          await composer.addAttachment(attachment.file ?? {
            id: attachment.id, type: attachment.type, name: attachment.name,
            contentType: attachment.contentType, content: attachment.content,
          } as CreateAttachment);
        } catch (error) {
          console.warn("[shinyAssistantUI] could not restore a draft attachment", error);
        }
        if (draftRestoreRef.current.seq !== seq) return;
        restore.remaining.shift();
      }
      draftRestoreRef.current = { seq, threadId: "", remaining: [] };
    })();
  }, [currentThreadId]);

  return {
    runtime, currentThreadId, lazyToolResults: lazyToolResults.current,
    desktopNotifier: desktopNotifierRef.current ?? undefined,
    lazyFullText: lazyFullText.current,
    dispatchA2uiAction,
    submissionRevision, sendToolApproval, switchToNewThread, newThreadInProject,
    renameThread, openFile, enqueueMessage,
    messageQueue: messageQueueRef.current, removeQueuedMessage, editQueuedMessage, clearQueuedMessages,
    fileOpeningEnabled, fileReferences, fileRevealEnabled, revealFile,
    // 0.5.8.9046: R also confirms inline folder candidates.
    dirReferencesEnabled: !!fileReferences && config?.dir_reference === true,
    filePreviewEnabled: config?.file_preview_protocol === 1,
    // 0.5.8.9050: the eye on a folder reference lists the folder in the Files tab.
    dirListEnabled: config?.file_preview_protocol === 1 && config?.dir_list_protocol === 1,
    filePreviewClient: filePreviewClient.current,
    // 0.5.9.9014: RTF / DOCX / DOC / PDF views; PDF.js module and worker served by R.
    documentPdfjs: config?.file_preview_protocol === 1
      && (config?.document_preview as { protocol?: unknown } | undefined)?.protocol === 1
      ? parsePdfjsConfig((config?.document_preview as { pdfjs?: unknown }).pdfjs) : undefined,
    projectTreeEnabled: config?.project_tree_protocol === 1 && config?.file_preview_protocol === 1,
    projectTreeClient: projectTreeClient.current,
    filePreviewScope: { threadId: currentThreadId, project: projectForThreadId(currentThreadId) || workingDir || undefined },
    turnFilesEnabled: config?.turn_files_protocol === 1,
    turnFilesStore: turnFilesStore.current,
    turnAgentFiles,
    runInConsole, consoleRunEnabled,
    invokeAction, permissionMode, thinking, model, mcp, contextView,
    blockingAction: blockingActions[currentThreadId],
    ideContext: capabilityContract.ide ? ideContext : undefined,
    selectionVisible,
    setSelectionVisible,
    refreshIdeContext,
    prewarmComposer,
    workspaceMentions,
    searchWorkspace,
    // 工作目录选择器（addin）
    workingDir,
    gitBranch,
    recentDirs,
    nativePicker,
    pickWorkingDir: () => bridge.current.sendPickWorkingDir(),
    setWorkingDir: (path: string) => {
      if (workspaceMode) {
        workingDirRef.current = path;
        setWorkingDirState(path);
        setGitBranch(undefined);
        setWorkspaceProjectOrder((previous) =>
          previous.includes(path) ? previous : [path, ...previous]
        );
      }
      bridge.current.sendSetWorkingDir(path);
    },
    projects,
    workspaceProjectOrder,
    saveProject: () => bridge.current.sendSaveProject(),
    removeProject: (path: string) => bridge.current.sendRemoveProject(path),
    filesPaneFollow,
    setFilesPaneFollow: (value: boolean) => {
      setFilesPaneFollowState(value);
      bridge.current.sendFilesPaneFollow(value);
    },
    autoRunEnabled,
    setAutoRunEnabled: (value: boolean) => {
      setAutoRunEnabledState(value);
      bridge.current.sendAutoRunEnabled(value);
    },
    defaultPermissionMode,
    setDefaultPermissionMode: (value: string) => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("defaultPermissionMode", value);
      else { setDefaultPermissionModeState(value); bridge.current.sendDefaultPermissionMode(value); }
    },
    modeVisibility,
    setModeVisibility: (value: { showBypass: boolean; showYolo: boolean }) => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("modeVisibility", value);
      else { setModeVisibilityState(value); bridge.current.sendModeVisibility(value); }
    },
    composerDensity,
    setComposerDensity: (value: "comfortable" | "compact") => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("composerDensity", value);
      else { setComposerDensityState(value); bridge.current.sendComposerDensity(value); }
    },
    assistantTextSize,
    setAssistantTextSize: (value: AssistantTextSize) => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("assistantTextSize", value);
      else { setAssistantTextSizeState(value); bridge.current.sendAssistantTextSize(value); }
    },
    runREnabled,
    setRunREnabled: (value: boolean) => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("runREnabled", value);
      else { setRunREnabledState(value); bridge.current.sendRunREnabled(value); }
    },
    showClaudeEditsInRStudio,
    setShowClaudeEditsInRStudio: (value: boolean) => {
      if (diagnosticsSettingsBridgeRef.current) requestSetting("showClaudeEditsInRStudio", value);
      else { setShowClaudeEditsInRStudioState(value); bridge.current.sendShowClaudeEditsInRStudio(value); }
    },
    autoStartCopilotApi,
    setAutoStartCopilotApi: (value: boolean) => {
      if (diagnosticsSettingsBridgeRef.current) {
        requestSetting("autoStartCopilotApi", value);
        return;
      }
      setAutoStartCopilotApiState(value);
      if (!value) {
        const disabled: CopilotServiceState = { status: "disabled", autoStart: false };
        serviceStateRef.current = disabled;
        setServiceState(disabled);
        cancelPendingSubmissions();
      } else {
        const checking: CopilotServiceState = {
          status: "checking", autoStart: true, message: "Checking copilot-api",
        };
        serviceStateRef.current = checking;
        setServiceState(checking);
      }
      copilotBridge.current?.setAutoStart(value);
    },
    serviceState,
    claudeKiro: claudeKiroBridge.current ? {
      state: claudeKiroState,
      act: claudeKiroBridge.current.act,
    } : undefined,
    pendingServiceSubmissions,
    retryService: copilotBridge.current ? () => copilotBridge.current?.retry() : undefined,
    cancelPendingSubmissions,
    runROutputReview: runRReviewBridgeRef.current ?? undefined,
    memoryMonitor: memoryMonitorView ? {
      ...memoryMonitorView,
      setVisible: setMemoryMonitorVisible,
      refresh: refreshMemoryMonitor,
    } : undefined,
    diagnosticsLogging: diagnosticsSettingsConfig ? {
      desired: diagnosticsDesired === true,
      launchEnabled: diagnosticsLaunchEnabled,
      environmentOverride: diagnosticsLaunchConfig?.environmentOverride ?? "none",
      launchKind: diagnosticsLaunchConfig?.launchKind ?? (config?.modal === true ? "foreground" : "job"),
      writerStartup: diagnosticsLaunchConfig?.writerStartup ?? (diagnosticsLaunchEnabled ? "started" : "off"),
      writerReason: diagnosticsLaunchConfig?.writerReason,
      saving: diagnosticsSettingsSnapshot?.fields.diagnosticsEnabled.pending === true,
      saveFailed: !!diagnosticsSettingsSnapshot?.fields.diagnosticsEnabled.category &&
        diagnosticsSettingsSnapshot.fields.diagnosticsEnabled.category !== "ok",
      category: diagnosticsSettingsSnapshot?.fields.diagnosticsEnabled.category,
      setEnabled: (value: boolean) => { requestSetting("diagnosticsEnabled", value); },
    } : undefined,
    showPerformanceOrb,
    setShowPerformanceOrb: diagnosticsSettingsConfig
      ? (value: boolean) => { requestSetting("showPerformanceOrb", value); }
      : undefined,
    performanceOrbController,
    recordOwnedMarkdownPreprocess,
    threadMaxWidth:
      typeof config?.thread_max_width === "string" ? config.thread_max_width : undefined,
    readingHistory: historyPageStates[currentThreadId]?.reading ?? false,
    historyIndexing: historyPageStates[currentThreadId]?.indexing ?? false,
    historyStalled: historyPageStates[currentThreadId]?.stalled ?? false,
    historyReadFailed: historyPageStates[currentThreadId]?.readFailed ?? false,
    retryHistory: () => requestSessionLoad(currentThreadIdRef.current),
    // 0.5.9.9001: paging state comes from the thread's page window (read at render:
    // every window change is a messages-map update, so this render sees it).
    historyHasMore: !(historyPageStates[currentThreadId]?.reading ?? false) &&
      windowHead(messageWindowsRef.current.get(currentThreadId)).hasMore,
    historyCursor: windowHead(messageWindowsRef.current.get(currentThreadId)).cursor,
    loadingOlder: historyPageStates[currentThreadId]?.loadingOlder ?? false,
    loadOlderHistory,
    historyHasNewer: !(historyPageStates[currentThreadId]?.reading ?? false) &&
      nextNewer(messageWindowsRef.current.get(currentThreadId)) !== null,
    loadingNewer: historyPageStates[currentThreadId]?.loadingNewer ?? false,
    loadNewerHistory,
    jumpToLatest: () => jumpToLatest(),
    historyOlderStalled: historyPageStates[currentThreadId]?.olderStalled ?? false,
    historyOlderError: historyPageStates[currentThreadId]?.olderError,
    retryOlderHistory: () => {
      // A changed transcript cannot be paged from this cursor: reload the conversation.
      if (historyPageStatesRef.current[currentThreadIdRef.current]?.olderError === "stale") {
        requestSessionLoad(currentThreadIdRef.current, true);
      } else {
        loadOlderHistory(true);
      }
    },
    artifacts, activeArtifactId,
    openArtifact: (id: string) => setActiveArtifactIds((previous) => ({
      ...previous, [currentThreadId]: id,
    })),
    closeArtifact: () => setActiveArtifactIds((previous) => ({
      ...previous, [currentThreadId]: null,
    })),
    // ── ClaudeAgentSDK 能力对齐(当前线程视图)────────────────────────────────
    usage: usageMap[currentThreadId],                                    // #1
    usageHistory: usageHistoryMap[currentThreadId],                      // 0.5.8.9021
    agentState: agentStateMap[currentThreadId],                          // Plan 36
    tasks: currentTaskMonitor.active,                                    // #2
    recentTasks: isRunning && latestTaskActivity ? [latestTaskActivity] : [],
    checklist,
    dismissChecklist,
    rateLimit,                                                           // #3
    approvalQueue,                                                       // 0.5.9.9008
    statusText,                                                          // #4
    serverCommands: serverCommandsByThread[currentThreadId] ?? [],       // #5
    commands,                                                            // 本地 skills(可 :commands 热更新)
    runPhase,
    runPhases: runPhaseMap,
    runStage,
    runStages: runStageMap,
    runQueuePosition,
    runQueuePositions: runQueuePositionMap,
    cancelRun: onCancel,
    workspaceMode,
    warming: warmingThreads.has(currentThreadId),                        // 每线程冷启动
    warmingResuming: warmingResumingThreads.has(currentThreadId),        // 该冷启动是否为"恢复历史"
    stopTask,
    backgroundActivity: (now: number) => selectBackgroundActivity(taskMonitorState, currentThreadId, now),
    taskOutput: config?.task_output_protocol === 1
      ? { client: taskOutputClient.current, threadId: currentThreadId }
      : undefined,
    // Plan 192: what Quit addin would stop, across all threads.
    activeReplyCount: usesRunStateProtocol
      ? Object.values(runPhaseMap).filter((phase) => phase === "running" || phase === "connecting" || phase === "queued").length
      : runningThreads.size,
    backgroundTaskCount: Object.keys(taskMonitorState.byThread)
      .reduce((count, threadId) => count + selectThreadTaskMonitor(taskMonitorState, threadId).active.length, 0),
    // Plan 192: the project of the current thread (absolute path), shown under the composer.
    currentProject: projectForThreadId(currentThreadId) || workingDir || undefined,
    interruptedTurn,
    resumeInterruptedTurn,
    dismissInterruptedTurn,
    forkThread: () => invokeAction({ id: "fork", label: "Fork conversation" }),                    // #6
  };
}
