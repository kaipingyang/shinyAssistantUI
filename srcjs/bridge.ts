// Shiny ↔ React 通信桥
// 封装 Shiny.setInputValue 和 addCustomMessageHandler

import type { LazyToolResultChunk, LazyToolResultRequest } from "./lazy-tool-result";
import type { DiagnosticsBatch } from "./diagnostics";
import type { FileReferenceRequest } from "./file-reference";
import type { FilePreviewRequest } from "./file-preview";
import type { ProjectTreeRequest } from "./project-tree";
import type { TaskOutputRequest } from "./task-output";
import type { TurnFilesRequest } from "./turn-files";
import type { TaskLogWireEntry } from "./task-monitor";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type AttachmentData = {
  type: string;        // "image" | "text" | "file"
  name: string;
  data: string;        // data URL for images, text content for text, base64 for files
  contentType?: string;
};


export type IdeContextPolicy = { selectionVisible: boolean };
export type QuoteInfo = { text: string; messageId: string };  // 划词引用 metadata.custom.quote
export type WorkingDirPayload = { dir?: string; recent?: string[] };
export type GitBranchPayload = { project?: string; branch?: string | null };
export type ProjectsPayload = { projects?: string[] };
export type IdeContextMeta = {
  requestId?: string;
  threadId?: string;
  activeFile?: string;
  relativePath?: string;
  startLine?: number;
  endLine?: number;
  hasSelection?: boolean;
  selectionChars?: number;
  selectionVisible?: boolean;
  documentVersion?: string | number;
};
export type WorkspaceMentionItem = {
  kind: "file" | "folder";
  path: string;
  label?: string;
  insertText?: string;
};
export type WorkspaceResults = {
  requestId?: string;
  threadId?: string;
  items: WorkspaceMentionItem[];
  /** 0.5.8.9042: the project's file index is still being built (results follow). */
  indexing?: boolean;
};
/** 0.5.8.9042: answer to a delete request (`<id>:delete-session-result`). */
export type DeleteSessionResult = {
  sessionId?: string;
  requestId?: string;
  ok?: boolean;
};

export type RunPhase = "queued" | "connecting" | "running" | "complete" | "error" | "cancelled";
export type RunStage =
  | "submitting"
  | "model-switch"
  | "cold-connect"
  | "consumer-acquire"
  | "sending"
  | "awaiting-model"
  | "streaming"
  | "finalizing";
export type RunStatePayload = {
  threadId: string;
  runId: string;
  phase: RunPhase;
  stage?: RunStage;
  queuePosition?: number;
};

export type AutoContinueKind = "tool-postlude" | "generic" | "minimal";

export type AutoContinuePayload = {
  threadId: string;
  runId?: string;
  notice: string;
  prompt: string;
  kind?: AutoContinueKind;
};

const isAutoContinueKind = (value: unknown): value is AutoContinueKind =>
  value === "tool-postlude" || value === "generic" || value === "minimal";

export type ToolCallPayload = {
  toolCallId: string;
  toolName: string;
  args: Record<string, unknown>;
  argsText: string;
  annotations?: Record<string, unknown>;
};

export type SessionItem = {
  id: string;
  title: string;
  preview: string;
  createdAt: string; // ISO 8601 datetime string
  archived?: boolean; // server-authoritative soft-hide (方案B)
  project?: string;
  projectLabel?: string;
  /** Plan 208: local thread ids (`t_…`) that map to this session. */
  aliases?: string[];
  /** Set when the entry was adopted under a local thread id (the session id). */
  sessionId?: string;
};

export type RunCallbacks = {
  onChunk: (text: string) => void;
  onThinking?: (text: string) => void;
  onToolCall: (toolCall: ToolCallPayload) => void;
  onToolCallStart?: (toolCallId: string, toolName: string, annotations?: Record<string, unknown>) => void;
  onToolCallDelta?: (toolCallId: string, delta: string) => void;
  onToolResult: (toolCallId: string, result: unknown, isError: boolean) => void;
  onSource?: (source: { url: string; title?: string; id?: string }) => void;
  onImage?: (image: string) => void;
  onData?: (d: { name: string; data: unknown }) => void;
  onGenerativeUi?: (d: { spec: unknown }) => void;
  onArtifact?: (artifact: { id: string; title: string; type: string; content: string; lang?: string }) => void;
  onAutoContinue?: (data: AutoContinuePayload) => void;
  onDone: (suggestions?: Array<{prompt: string}>, runId?: string, cancelled?: boolean) => void;
  onError: (message: string, runId?: string) => void;
};

export type ActionRequestOptions = {
  requestId?: string;
  silent?: boolean;
};

export type ActionResult = {
  threadId?: string;
  requestId?: string;
  actionId?: string;
  message?: string;
  status?: string;
  value?: unknown;
};

export type HistoryLoadPayload = {
  threadId: string;
  messages: unknown[];
  requestId?: string;
  cursor?: string | number | null;
  hasMore?: boolean;
  prepend?: boolean;
  a2uiCheckpoint?: unknown;
  /** 0.5.8.9036: why an older page could not be read. */
  error?: string;
};

export type A2uiActionPayload = {
  transportVersion: 1;
  actionId: string;
  threadId: string;
  surfaceId: string;
  sourceComponentId: string;
  name: string;
  epoch: number;
  revision: number;
  input?: unknown;
  context?: unknown;
};
export type A2uiRecoveryRequest = {
  transportVersion: 1;
  threadId: string;
  expectedSequence: number;
  receivedSequence: number;
  eventId: string;
};
export type A2uiRecoveryFailure = { threadId: string; reason: string };
export type A2uiActionResult = {
  actionId?: string; threadId?: string; status: "ok" | "error"; message?: string;
};
export type A2uiValidationFeedback = {
  transportVersion: 1;
  threadId: string;
  version: "v0.9.1";
  error: {
    code: "VALIDATION_FAILED";
    surfaceId: string;
    path: string;
    message: "A2UI envelope failed renderer validation.";
  };
};

export type SessionsPayload = {
  sessions: SessionItem[];
  projectOrder?: string[];
};

export type ProactiveMessagesPayload = {
  version: 1;
  operation: "replace";
  threadId: string;
  revision: number;
  messages: unknown[];
  afterRunId?: string | null;
  // OPT-012: present when the server published a bounded tail of a huge
  // transcript; same cursor semantics as `load_session_page`.
  cursor?: string | number | null;
  hasMore?: boolean;
};

export interface ShinyBridge {
  sendUserMessage: (text: string, threadId: string, attachments?: AttachmentData[], ideContext?: IdeContextPolicy, quote?: QuoteInfo, runId?: string, submissionId?: string, project?: string, continuationKind?: AutoContinueKind) => void;
  markResumeInterrupted: (threadId: string) => void;
  reserveIdeContext: (submissionId: string, threadId: string, selectionVisible: boolean, project?: string) => void;
  cancelReservedSubmissions: (submissionIds: string[]) => void;
  sendReload: (text: string, threadId: string, runId?: string, project?: string, attachments?: AttachmentData[], quote?: QuoteInfo) => void;
  sendCancel: (threadId: string, runId?: string) => void;
  sendToolApproval: (toolCallId: string, approved: boolean, opts?: { suggestionIdx?: number; suggestionIdxs?: number[]; customMessage?: string; answers?: Record<string, string | string[]>; updatedInput?: Record<string, unknown> }) => void;
  sendAction: (actionId: string, threadId: string, options?: ActionRequestOptions, project?: string) => void;
  sendRename: (threadId: string, title: string, project?: string) => void;
  sendOpenFile: (path: string, line?: number, threadId?: string, project?: string, requestId?: string) => void;
  /** 0.5.8.9041: show a file in the IDE's Files pane (images, which the editor refuses). */
  sendRevealFile: (path: string, threadId?: string, project?: string) => void;
  onFileOpenResult: (handler: (data: unknown) => void) => void;
  resolveFiles: (request: FileReferenceRequest) => void;
  onFileReferences: (handler: (data: unknown) => void) => void;
  /** 0.5.8.9003: ask R for a file's content for the Files tab. */
  requestFilePreview: (request: FilePreviewRequest) => void;
  requestProjectTree: (request: ProjectTreeRequest) => void;
  onProjectTree: (handler: (data: unknown) => void) => void;
  onFilePreview: (handler: (data: unknown) => void) => void;
  /** LOCAL-018: ask R for the end of a background shell's output. */
  requestTaskOutput: (request: TaskOutputRequest) => void;
  onTaskOutput: (handler: (data: unknown) => void) => void;
  /** 0.5.8.9020: ask R which files commands changed in a turn. */
  requestTurnFiles: (request: TurnFilesRequest) => void;
  onTurnFiles: (handler: (data: unknown) => void) => void;
  sendRunInConsole: (code: string, threadId?: string, project?: string) => void;
  sendArchiveSession: (sessionId: string, archived: boolean, project?: string) => void;
  sendDeleteSession: (sessionId: string, project?: string, requestId?: string) => void;
  sendPickWorkingDir: () => void;
  sendSetWorkingDir: (path: string) => void;
  sendFilesPaneFollow: (value: boolean) => void;
  sendAutoRunEnabled: (value: boolean) => void;
  sendDefaultPermissionMode: (value: string) => void;
  sendModeVisibility: (value: { showBypass: boolean; showYolo: boolean }) => void;
  sendComposerDensity: (value: string) => void;
  sendAssistantTextSize: (value: string) => void;
  sendRunREnabled: (value: boolean) => void;
  sendShowClaudeEditsInRStudio: (value: boolean) => void;
  sendSaveProject: () => void;
  sendRemoveProject: (path: string) => void;
  sendLoadSession: (sessionId: string, threadId: string, requestId?: string, project?: string) => void;
  sendLoadSessionPage: (sessionId: string, threadId: string, cursor: string | number, limit?: number, requestId?: string, project?: string) => void;
  sendFeedback: (messageId: string, type: "positive" | "negative") => void;
  sendDiagnostics: (batch: DiagnosticsBatch) => void;
  sendA2uiAction: (payload: A2uiActionPayload) => void;
  sendA2uiRecovery: (payload: A2uiRecoveryRequest) => void;
  sendA2uiError: (payload: A2uiValidationFeedback) => void;
  sendA2uiRestore: (threadId: string, checkpoint: unknown, surfaces: readonly unknown[]) => void;
  onA2ui: (handler: (envelope: unknown) => void) => void;
  onA2uiRecovery: (handler: (response: unknown) => void) => void;
  onA2uiRecoveryFailed: (handler: (failure: A2uiRecoveryFailure) => void) => void;
  onA2uiActionResult: (handler: (result: A2uiActionResult) => void) => void;
  sendReady: () => void;
  sendWarmup: (threadId: string, project?: string) => void;
  /** 0.5.9.9015: connect a history conversation's CLI ahead of the first Send. */
  sendPrewarm: (threadId: string, project?: string) => void;
  requestIdeContext: (requestId: string, threadId: string, project?: string) => void;
  searchWorkspace: (requestId: string, threadId: string, query: string, kinds?: Array<"file" | "folder">, limit?: number, project?: string) => void;
  requestToolResultChunk: (request: LazyToolResultRequest) => void;
  onToolResultChunk: (handler: (chunk: LazyToolResultChunk) => void) => void;
  setRunCallbacks: (threadId: string, callbacks: RunCallbacks | null) => void;
  setBackgroundToolCallbacks: (factory: ((threadId: string) =>
    Pick<RunCallbacks, "onToolCall" | "onToolResult"> | undefined) | null) => void;
  /** Retain only tool approval callbacks after a foreground run settles. */
  retireRunCallbacks: (threadId: string) => void;
  onClear: (handler: () => void) => void;
  onActionResult: (handler: (data: ActionResult) => void) => void;
  onSessions: (handler: (data: SessionsPayload) => void) => void;
  onProactiveMessages: (handler: (data: ProactiveMessagesPayload) => void) => void;
  onWorkingDir: (handler: (data: WorkingDirPayload) => void) => void;
  onGitBranch: (handler: (data: GitBranchPayload) => void) => void;
  onProjects: (handler: (data: ProjectsPayload) => void) => void;
  onConsoleResult: (handler: (data: { code: string; ok: boolean; output: string; error: string; threadId?: string; project?: string }) => void) => void;
  onLoadThread: (handler: (data: HistoryLoadPayload) => void) => void;
  onUsage: (handler: (data: { threadId?: string; costUsd?: number; tokens?: number; contextTokens?: number; turns?: number; durationMs?: number; model?: string; contextWindow?: number; inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number }) => void) => void;
  onStateSnapshot: (handler: (data: { threadId?: string; state?: unknown }) => void) => void;
  onTask: (handler: (data: { threadId?: string; runId?: string; taskId: string; kind: string; description?: string; status?: string; toolName?: string; summary?: string; taskType?: string; parentTaskId?: string; ownedBySubagent?: boolean; subagentType?: string; toolUseId?: string; text?: string; entries?: TaskLogWireEntry[]; tasks?: { taskId: string; taskType?: string; subagentType?: string; description?: string; parentTaskId?: string }[] }) => void) => void;
  onRateLimit: (handler: (data: { threadId?: string; status?: string; resetsAt?: string; utilization?: number; type?: string }) => void) => void;
  onStatus: (handler: (data: { threadId?: string; status: string; text?: string }) => void) => void;
  onWarming: (handler: (data: { threadId?: string; active?: boolean; resuming?: boolean }) => void) => void;
  onRunState: (handler: (data: RunStatePayload) => void) => void;
  /** Plan 207: a reply kept running in the background for this thread (its page left). */
  onBackgroundRun: (handler: (data: { threadId?: string; running?: boolean; source?: string }) => void) => void;
  /** 0.5.9.9008: permission requests waiting behind the shown approval card. */
  onApprovalQueue: (handler: (data: unknown) => void) => void;
  onServerCommands: (handler: (data: { threadId?: string; commands?: unknown[]; outputStyles?: unknown[] }) => void) => void;
  onSuggestions: (handler: (data: { threadId?: string; suggestions?: unknown[] }) => void) => void;
  onCommands: (handler: (data: { commands?: unknown[] }) => void) => void;
  onIdeContext: (handler: (data: IdeContextMeta) => void) => void;
  onWorkspaceResults: (handler: (data: WorkspaceResults) => void) => void;
  onDeleteSessionResult: (handler: (data: DeleteSessionResult) => void) => void;
}

export function createShinyBridge(inputId: string): ShinyBridge {
  // 按 threadId 存储 callbacks，支持多 thread 并发（切 thread 不丢失旧 handler 回调）
  const callbacksMap = new Map<string, RunCallbacks>();
  let backgroundToolCallbacks: ((threadId: string) =>
    Pick<RunCallbacks, "onToolCall" | "onToolResult"> | undefined) | null = null;
  let sessionsHandler: ((data: SessionsPayload) => void) | null = null;
  let proactiveMessagesHandler: ((data: ProactiveMessagesPayload) => void) | null = null;
  const bufferedProactiveMessages: ProactiveMessagesPayload[] = [];
  let loadThreadHandler: ((data: HistoryLoadPayload) => void) | null = null;
  let toolResultChunkHandler: ((data: LazyToolResultChunk) => void) | null = null;
  let fileReferencesHandler: ((data: unknown) => void) | null = null;
  let filePreviewHandler: ((data: unknown) => void) | null = null;
  let projectTreeHandler: ((data: unknown) => void) | null = null;
  let taskOutputHandler: ((data: unknown) => void) | null = null;
  let turnFilesHandler: ((data: unknown) => void) | null = null;
  let fileOpenResultHandler: ((data: unknown) => void) | null = null;
  // `:sessions` 可能在 useEffect 注册 handler 前到达（Shiny 首次 flush 早于 React paint）
  // 缓冲最后一条，onSessions() 注册时立即回放
  let bufferedSessions: SessionsPayload | null = null;
  // 工作目录（addin 工作目录选择器）：同 :sessions，可能早到 → 缓冲回放。
  let workingDirHandler: ((data: WorkingDirPayload) => void) | null = null;
  let bufferedWorkingDir: WorkingDirPayload | null = null;
  let gitBranchHandler: ((data: GitBranchPayload) => void) | null = null;
  let bufferedGitBranch: GitBranchPayload | null = null;
  let projectsHandler: ((data: ProjectsPayload) => void) | null = null;
  let bufferedProjects: ProjectsPayload | null = null;
  type ConsoleResultData = { code: string; ok: boolean; output: string; error: string; threadId?: string; project?: string };
  let consoleResultHandler: ((data: ConsoleResultData) => void) | null = null;
  let bufferedConsoleResult: ConsoleResultData | null = null;
  let a2uiHandler: ((envelope: unknown) => void) | null = null;
  let a2uiRecoveryHandler: ((response: unknown) => void) | null = null;
  let a2uiRecoveryFailedHandler: ((failure: A2uiRecoveryFailure) => void) | null = null;
  let a2uiActionResultHandler: ((result: A2uiActionResult) => void) | null = null;

  // 按 threadId 取回调。缺 threadId 时：单线程场景回退到唯一回调；多线程则告警 + 放弃
  // （静默路由到"第一个"会在并发时投递到错误线程）。R 端所有消息都应带 threadId。
  const routeCallback = (threadId?: string): RunCallbacks | undefined => {
    if (threadId) return callbacksMap.get(threadId);
    if (callbacksMap.size === 1) return callbacksMap.values().next().value;
    if (callbacksMap.size > 1) {
      console.warn("[shinyAssistantUI] message without threadId dropped (multiple active threads)");
    }
    return undefined;
  };
  const routeToolCallback = (data: { threadId?: string; runId?: string | null }) => {
    const existing = routeCallback(data.threadId);
    if (existing) return existing;
    if (typeof data.threadId === "string" && data.threadId.length > 0 && data.runId == null) {
      return backgroundToolCallbacks?.(data.threadId);
    }
    return undefined;
  };

  // 注册一次，内部路由到对应 threadId 的回调
  Shiny.addCustomMessageHandler(`${inputId}:file-references`, (data) => fileReferencesHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:file-open-result`, (data) => fileOpenResultHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:file-preview`, (data) => filePreviewHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:project-tree`, (data) => projectTreeHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:task-output`, (data) => taskOutputHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:turn-files`, (data) => turnFilesHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:chunk`, (data) => {
    const d = data as { text: string; threadId?: string };
    routeCallback(d.threadId)?.onChunk(d.text);
  });

  Shiny.addCustomMessageHandler(`${inputId}:done`, (data) => {
    const d = data as { suggestions?: Array<{prompt: string}>; threadId?: string; runId?: string; cancelled?: boolean };
    routeCallback(d.threadId)?.onDone(d.suggestions, d.runId, d.cancelled);
  });

  Shiny.addCustomMessageHandler(`${inputId}:error`, (data) => {
    const d = data as { message: string; threadId?: string; runId?: string };
    routeCallback(d.threadId)?.onError(d.message, d.runId);
  });

  Shiny.addCustomMessageHandler(`${inputId}:auto-continue`, (data) => {
    const d = data as Partial<AutoContinuePayload>;
    if (typeof d.threadId !== "string" || typeof d.notice !== "string" ||
        typeof d.prompt !== "string" ||
        (d.kind !== undefined && !isAutoContinueKind(d.kind))) return;
    routeCallback(d.threadId)?.onAutoContinue?.(d as AutoContinuePayload);
  });

  Shiny.addCustomMessageHandler(`${inputId}:thinking`, (data) => {
    const d = data as { text: string; threadId?: string };
    routeCallback(d.threadId)?.onThinking?.(d.text);
  });

  Shiny.addCustomMessageHandler(`${inputId}:source`, (data) => {
    const d = data as { url: string; title?: string; id?: string; threadId?: string };
    routeCallback(d.threadId)?.onSource?.({ url: d.url, title: d.title, id: d.id });
  });

  Shiny.addCustomMessageHandler(`${inputId}:image`, (data) => {
    const d = data as { image: string; threadId?: string };
    routeCallback(d.threadId)?.onImage?.(d.image);
  });

  Shiny.addCustomMessageHandler(`${inputId}:data-ui`, (data) => {
    const d = data as { name: string; data: unknown; threadId?: string };
    routeCallback(d.threadId)?.onData?.({ name: d.name, data: d.data });
  });

  Shiny.addCustomMessageHandler(`${inputId}:generative-ui`, (data) => {
    const d = data as { spec: unknown; threadId?: string };
    routeCallback(d.threadId)?.onGenerativeUi?.({ spec: d.spec });
  });

  Shiny.addCustomMessageHandler(`${inputId}:a2ui`, (data) => a2uiHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:a2ui-recovery`, (data) => a2uiRecoveryHandler?.(data));
  Shiny.addCustomMessageHandler(`${inputId}:a2ui-recovery-failed`, (data) => {
    const failure = data as Partial<A2uiRecoveryFailure>;
    if (typeof failure.threadId === "string" && typeof failure.reason === "string") {
      a2uiRecoveryFailedHandler?.(failure as A2uiRecoveryFailure);
    }
  });

  Shiny.addCustomMessageHandler(`${inputId}:a2ui-action-result`, (data) => {
    const result = data as Partial<A2uiActionResult>;
    if ((result.status === "ok" || result.status === "error")) {
      a2uiActionResultHandler?.(result as A2uiActionResult);
    }
  });

  Shiny.addCustomMessageHandler(`${inputId}:artifact`, (data) => {
    const d = data as { id: string; title: string; type: string; content: string; lang?: string; threadId?: string };
    routeCallback(d.threadId)?.onArtifact?.({ id: d.id, title: d.title, type: d.type, content: d.content, lang: d.lang });
  });

  Shiny.addCustomMessageHandler(`${inputId}:tool-call`, (data) => {
    const d = data as ToolCallPayload & { threadId?: string; runId?: string };
    routeToolCallback(d)?.onToolCall(d);
  });

  Shiny.addCustomMessageHandler(`${inputId}:tool-call-start`, (data) => {
    const d = data as { toolCallId: string; toolName: string; annotations?: Record<string, unknown>; threadId?: string };
    routeCallback(d.threadId)?.onToolCallStart?.(d.toolCallId, d.toolName, d.annotations);
  });

  Shiny.addCustomMessageHandler(`${inputId}:tool-call-delta`, (data) => {
    const d = data as { toolCallId: string; delta: string; threadId?: string };
    routeCallback(d.threadId)?.onToolCallDelta?.(d.toolCallId, d.delta);
  });

  Shiny.addCustomMessageHandler(`${inputId}:tool-result`, (data) => {
    const d = data as { toolCallId: string; result: unknown; isError?: boolean; threadId?: string; runId?: string };
    routeToolCallback(d)?.onToolResult(d.toolCallId, d.result, d.isError ?? false);
  });

  Shiny.addCustomMessageHandler(`${inputId}:tool-result-chunk`, (data) => {
    toolResultChunkHandler?.(data as LazyToolResultChunk);
  });

  Shiny.addCustomMessageHandler(`${inputId}:sessions`, (data) => {
    const d = data as SessionsPayload;
    if (sessionsHandler) {
      sessionsHandler(d);
    } else {
      bufferedSessions = d; // 缓冲，等 onSessions() 注册后回放
    }
  });

  Shiny.addCustomMessageHandler(`${inputId}:proactive-messages`, (data) => {
    const d = data as ProactiveMessagesPayload;
    if (proactiveMessagesHandler) proactiveMessagesHandler(d);
    else bufferedProactiveMessages.push(d);
  });

  Shiny.addCustomMessageHandler(`${inputId}:load-thread`, (data) => {
    loadThreadHandler?.(data as HistoryLoadPayload);
  });

  Shiny.addCustomMessageHandler(`${inputId}:working-dir`, (data) => {
    const d = data as WorkingDirPayload;
    if (workingDirHandler) workingDirHandler(d);
    else bufferedWorkingDir = d;
  });

  Shiny.addCustomMessageHandler(`${inputId}:git-branch`, (data) => {
    const d = data as GitBranchPayload;
    if (gitBranchHandler) gitBranchHandler(d);
    else bufferedGitBranch = d;
  });

  Shiny.addCustomMessageHandler(`${inputId}:projects`, (data) => {
    const d = data as ProjectsPayload;
    if (projectsHandler) projectsHandler(d);
    else bufferedProjects = d;
  });
  Shiny.addCustomMessageHandler(`${inputId}:console-result`, (data) => {
    const d = data as ConsoleResultData;
    if (consoleResultHandler) consoleResultHandler(d);
    else bufferedConsoleResult = d;
  });
  // Plan 191: the user agreed to continue an interrupted turn; the next message
  // sent on that thread carries resumeInterrupted (one shot).
  const resumeInterruptedThreads = new Set<string>();
  return {
    markResumeInterrupted(threadId) {
      if (threadId) resumeInterruptedThreads.add(threadId);
    },
    sendUserMessage(text, threadId, attachments, ideContext, quote, runId, submissionId, project, continuationKind) {
      const resumeInterrupted = resumeInterruptedThreads.delete(threadId);
      Shiny.setInputValue(
        inputId,
        { text, threadId, attachments: attachments ?? [], ...(ideContext && { ideContext }), ...(quote && { quote }), ...(runId && { runId }), ...(submissionId && { submissionId }), ...(project && { project }), ...(continuationKind && { continuationKind }), ...(resumeInterrupted && { resumeInterrupted: true }), ts: Date.now() },
        { priority: "event" }
      );
    },

    reserveIdeContext(submissionId, threadId, selectionVisible, project) {
      Shiny.setInputValue(
        `${inputId}_reserve_submission`,
        { submissionId, threadId, selectionVisible, ...(project && { project }), ts: Date.now() },
        { priority: "event" },
      );
    },

    cancelReservedSubmissions(submissionIds) {
      if (submissionIds.length === 0) return;
      Shiny.setInputValue(
        `${inputId}_cancel_reserved_submissions`,
        { submissionIds, ts: Date.now() },
        { priority: "event" },
      );
    },

    sendReload(text, threadId, runId, project, attachments, quote) {
      Shiny.setInputValue(
        inputId,
        {
          type: "reload", text, threadId,
          ...(attachments && attachments.length > 0 && { attachments }),
          ...(quote && { quote }),
          ...(runId && { runId }),
          ...(project && { project }),
          ts: Date.now(),
        },
        { priority: "event" }
      );
    },

    sendCancel(threadId, runId) {
      Shiny.setInputValue(
        `${inputId}_cancel`,
        { threadId, ...(runId && { runId }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendToolApproval(toolCallId, approved, opts) {
      Shiny.setInputValue(
        `${inputId}_tool_approval`,
        { toolCallId, approved, suggestionIdx: opts?.suggestionIdx ?? null, suggestionIdxs: opts?.suggestionIdxs ?? null, customMessage: opts?.customMessage ?? null, answers: opts?.answers ?? null, updatedInput: opts?.updatedInput ?? null, ts: Date.now() },
        { priority: "event" }
      );
    },

    sendAction(actionId, threadId, options = {}, project) {
      Shiny.setInputValue(
        `${inputId}_action`,
        {
          id: actionId,
          threadId,
          requestId: options.requestId,
          silent: options.silent ?? false,
          ...(project && { project }),
          ts: Date.now(),
        },
        { priority: "event" }
      );
    },

    sendRename(threadId, title, project) {
      Shiny.setInputValue(
        `${inputId}_rename`,
        { threadId, title, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendOpenFile(path, line, threadId, project, requestId) {
      Shiny.setInputValue(
        `${inputId}_open_file`,
        { path, line: line ?? null, ...(threadId && { threadId }), ...(project && { project }),
          ...(requestId && { version: 1, requestId }), ts: Date.now() },
        { priority: "event" }
      );
    },
    sendRevealFile(path, threadId, project) {
      Shiny.setInputValue(
        `${inputId}_reveal_file`,
        { path, ...(threadId && { threadId }), ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },
    onFileOpenResult(handler) {
      fileOpenResultHandler = handler;
    },
    resolveFiles(request) {
      Shiny.setInputValue(`${inputId}_resolve_files`, request, { priority: "event" });
    },
    onFileReferences(handler) {
      fileReferencesHandler = handler;
    },
    requestFilePreview(request) {
      Shiny.setInputValue(`${inputId}_file_preview`, request, { priority: "event" });
    },
    onFilePreview(handler) {
      filePreviewHandler = handler;
    },
    requestProjectTree(request) {
      Shiny.setInputValue(`${inputId}_project_tree`, request, { priority: "event" });
    },
    onProjectTree(handler) {
      projectTreeHandler = handler;
    },
    requestTaskOutput(request) {
      Shiny.setInputValue(`${inputId}_task_output`, request, { priority: "event" });
    },
    onTaskOutput(handler) {
      taskOutputHandler = handler;
    },
    requestTurnFiles(request) {
      Shiny.setInputValue(`${inputId}_turn_files`, request, { priority: "event" });
    },
    onTurnFiles(handler) {
      turnFilesHandler = handler;
    },

    sendRunInConsole(code, threadId, project) {
      Shiny.setInputValue(
        `${inputId}_run_in_console`,
        { code, ...(threadId && { threadId }), ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendArchiveSession(sessionId, archived, project) {
      Shiny.setInputValue(
        `${inputId}_archive_session`,
        { sessionId, archived, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendDeleteSession(sessionId, project, requestId) {
      Shiny.setInputValue(
        `${inputId}_delete_session`,
        { sessionId, ...(project && { project }), ...(requestId && { requestId }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendLoadSession(sessionId, threadId, requestId, project) {
      Shiny.setInputValue(
        inputId,
        { type: "load_session", sessionId, threadId, requestId, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendLoadSessionPage(sessionId, threadId, cursor, limit = 50, requestId, project) {
      Shiny.setInputValue(
        inputId,
        { type: "load_session_page", sessionId, threadId, cursor, limit, requestId, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendFeedback(messageId, type) {
      Shiny.setInputValue(
        `${inputId}_feedback`,
        { messageId, type, ts: Date.now() },
        { priority: "event" }
      );
    },

    sendDiagnostics(batch) {
      Shiny.setInputValue(
        `${inputId}_telemetry`,
        batch,
        { priority: "event" },
      );
    },

    sendA2uiAction(payload) {
      Shiny.setInputValue(`${inputId}_a2ui_action`, { ...payload, ts: Date.now() }, { priority: "event" });
    },
    sendA2uiError(payload) {
      Shiny.setInputValue(`${inputId}_a2ui_error`, payload, { priority: "event" });
    },
    sendA2uiRecovery(payload) {
      Shiny.setInputValue(`${inputId}_a2ui_recovery`, { ...payload, ts: Date.now() }, { priority: "event" });
    },
    sendA2uiRestore(threadId, checkpoint, surfaces) {
      Shiny.setInputValue(
        `${inputId}_a2ui_restore`,
        { transportVersion: 1, threadId, checkpoint, surfaces, ts: Date.now() },
        { priority: "event" },
      );
    },
    onA2ui(handler) { a2uiHandler = handler; },
    onA2uiRecovery(handler) { a2uiRecoveryHandler = handler; },
    onA2uiRecoveryFailed(handler) { a2uiRecoveryFailedHandler = handler; },
    onA2uiActionResult(handler) { a2uiActionResultHandler = handler; },

    sendReady() {
      Shiny.setInputValue(
        `${inputId}_sessions_ready`,
        { ts: Date.now() },
        { priority: "event" }
      );
    },
    sendWarmup(threadId, project) {
      Shiny.setInputValue(
        `${inputId}_warmup`,
        { threadId, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    sendPrewarm(threadId, project) {
      Shiny.setInputValue(
        `${inputId}_prewarm`,
        { threadId, ...(project && { project }), ts: Date.now() },
        { priority: "event" }
      );
    },

    requestIdeContext(requestId, threadId, project) {
      Shiny.setInputValue(
        `${inputId}_ide_context_refresh`,
        { requestId, threadId, ...(project && { project }), ts: Date.now() },
        { priority: "event" },
      );
    },

    searchWorkspace(requestId, threadId, query, kinds = ["file", "folder"], limit = 50, project) {
      Shiny.setInputValue(
        `${inputId}_workspace_search`,
        { requestId, threadId, query, kinds, limit, ...(project && { project }), ts: Date.now() },
        { priority: "event" },
      );
    },

    requestToolResultChunk(request) {
      Shiny.setInputValue(
        `${inputId}_tool_result_chunk`,
        { ...request, ts: Date.now() },
        { priority: "event" },
      );
    },

    onToolResultChunk(handler) {
      toolResultChunkHandler = handler;
    },

    setRunCallbacks(threadId, callbacks) {
      if (callbacks === null) {
        callbacksMap.delete(threadId);
      } else {
        callbacksMap.set(threadId, callbacks);
      }
    },
    setBackgroundToolCallbacks(factory) {
      backgroundToolCallbacks = factory;
    },

    retireRunCallbacks(threadId) {
      const callbacks = callbacksMap.get(threadId);
      if (!callbacks) return;
      // A foreground-created background task may request approval after the
      // foreground Result. Keep only the tool channel; all late run-scoped
      // chunks, terminals, and rich parts become no-ops until the next run
      // replaces this entry with a full callback set.
      callbacksMap.set(threadId, {
        onChunk: () => {},
        onToolCall: callbacks.onToolCall,
        onToolResult: callbacks.onToolResult,
        onDone: () => {},
        onError: () => {},
      });
    },

    onClear(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:clear`, (_data) => handler());
    },

    onActionResult(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:action-result`, (data) => {
        handler(data as ActionResult);
      });
    },

    onUsage(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:usage`, (data) => handler(data as never));
    },
    onStateSnapshot(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:state-snapshot`, (data) => handler(data as never));
    },
    onTask(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:task`, (data) => handler(data as never));
    },
    onBackgroundRun(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:background-run`, (data) => handler(data as never));
    },
    onApprovalQueue(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:approval-queue`, (data) => handler(data));
    },
    onRateLimit(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:rate-limit`, (data) => handler(data as never));
    },
    onStatus(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:status`, (data) => handler(data as never));
    },
    onWarming(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:warming`, (data) => handler(data as never));
    },
    onRunState(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:run-state`, (data) => handler(data as RunStatePayload));
    },
    onServerCommands(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:server-commands`, (data) => handler(data as never));
    },
    onSuggestions(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:suggestions`, (data) => handler(data as never));
    },
    onCommands(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:commands`, (data) => handler(data as never));
    },
    onIdeContext(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:ide-context`, (data) => handler(data as IdeContextMeta));
    },
    onWorkspaceResults(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:workspace-results`, (data) => handler(data as WorkspaceResults));
    },
    onDeleteSessionResult(handler) {
      Shiny.addCustomMessageHandler(`${inputId}:delete-session-result`, (data) => handler(data as DeleteSessionResult));
    },

    onSessions(handler) {
      sessionsHandler = handler;
      if (bufferedSessions) {       // 回放缓冲的 :sessions 消息
        handler(bufferedSessions);
        bufferedSessions = null;
      }
    },

    onProactiveMessages(handler) {
      proactiveMessagesHandler = handler;
      while (bufferedProactiveMessages.length > 0) {
        handler(bufferedProactiveMessages.shift()!);
      }
    },

    onWorkingDir(handler) {
      workingDirHandler = handler;
      if (bufferedWorkingDir) { handler(bufferedWorkingDir); bufferedWorkingDir = null; }
    },
    onGitBranch(handler) {
      gitBranchHandler = handler;
      if (bufferedGitBranch) { handler(bufferedGitBranch); bufferedGitBranch = null; }
    },
    sendPickWorkingDir() {
      Shiny.setInputValue(`${inputId}_pick_working_dir`, { ts: Date.now() }, { priority: "event" });
    },
    sendSetWorkingDir(path) {
      Shiny.setInputValue(`${inputId}_set_working_dir`, { path, ts: Date.now() }, { priority: "event" });
    },
    sendFilesPaneFollow(value) {
      Shiny.setInputValue(`${inputId}_files_pane_follow`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendAutoRunEnabled(value) {
      Shiny.setInputValue(`${inputId}_auto_run_enabled`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendDefaultPermissionMode(value) {
      Shiny.setInputValue(`${inputId}_default_permission_mode`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendModeVisibility(value) {
      Shiny.setInputValue(`${inputId}_mode_visibility`, { showBypass: value.showBypass, showYolo: value.showYolo, ts: Date.now() }, { priority: "event" });
    },
    sendComposerDensity(value) {
      Shiny.setInputValue(`${inputId}_composer_density`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendAssistantTextSize(value) {
      Shiny.setInputValue(`${inputId}_assistant_text_size`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendRunREnabled(value) {
      Shiny.setInputValue(`${inputId}_run_r_enabled`, { value, ts: Date.now() }, { priority: "event" });
    },
    sendShowClaudeEditsInRStudio(value) {
      Shiny.setInputValue(
        `${inputId}_show_claude_edits_in_rstudio`,
        { value, ts: Date.now() },
        { priority: "event" },
      );
    },
    onProjects(handler) {
      projectsHandler = handler;
      if (bufferedProjects) { handler(bufferedProjects); bufferedProjects = null; }
    },
    onConsoleResult(handler) {
      consoleResultHandler = handler;
      if (bufferedConsoleResult) { handler(bufferedConsoleResult); bufferedConsoleResult = null; }
    },
    sendSaveProject() {
      Shiny.setInputValue(`${inputId}_save_project`, { ts: Date.now() }, { priority: "event" });
    },
    sendRemoveProject(path) {
      Shiny.setInputValue(`${inputId}_remove_project`, { path, ts: Date.now() }, { priority: "event" });
    },

    onLoadThread(handler) {
      loadThreadHandler = handler;
    },
  };
}
