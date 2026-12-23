import type { DesktopNotifier } from "./desktop-notify";
import type { ApprovalQueueEntry } from "./approval-dock";
import type { MessageQueueStore } from "./message-queue";
import type { AddinVersionInfo } from "./addin-version-addon";
import { createContext, useContext } from "react";
import type { TaskOutputClient } from "./task-output";
import type { AgentLogFile, TurnFilesStore } from "./turn-files";
import type { IdeContextMeta, WorkspaceMentionItem } from "./bridge";
import type { CopilotServiceState } from "./copilot-service-addon";
import type { ClaudeKiroAction, ClaudeKiroState } from "./claude-kiro-addon";
import type { KiroCliView } from "./kiro-cli-addon";
import type { RunRReviewBridge } from "./run-r-review-addon";
import type { McpApi } from "./mcp-status";
import type { ContextViewApi, UsagePoint } from "./context-view";
import type {
  MemoryGuardState,
  MemoryMonitorFrame,
  MemoryMonitorSample,
} from "./memory-monitor-addon";
import type { DiagnosticsSettingsCategory } from "./diagnostics-settings-addon";
import type { PerformanceOrbController } from "./performance-orb";
import type { ChecklistSnapshot } from "./checklist-reducer";
import type { BackgroundActivity, MonitoredTask } from "./task-monitor";
import type { InterruptedTurn } from "./interrupted-turn";
import type { LazyToolResultClient } from "./lazy-tool-result";
import type { LazyFullTextClient } from "./lazy-full-text";
import type { FileReferenceView } from "./file-reference";

export interface ShinyCommand { name: string; description?: string; prompt: string; category?: string; source?: string; kind?: string; argumentHint?: string; }
export interface ShinyToolItem { name: string; description?: string; }
export interface ShinyActionItem { section?: string; id: string; command?: string; label?: string; description?: string; }
export interface PermissionModeOption {
  value: string;
  label: string;
  description?: string;
  disabled?: boolean;
}

export type AssistantTextSize = "small" | "compact" | "medium";

/** Canonicalize persisted/server values while preserving the old medium=Default contract. */
export const normalizeAssistantTextSize = (value: unknown): AssistantTextSize | undefined => {
  if (value === "large") return "medium";
  return value === "small" || value === "compact" || value === "medium"
    ? value
    : undefined;
};
export interface PermissionModeState {
  value: string;
  options: PermissionModeOption[];
  pending: boolean;
  error: string | null;
  setValue: (value: string) => void;
}
export interface ThinkingState {
  value: string;
  options: PermissionModeOption[];
  setValue: (value: string) => void;
}
export interface ModelState {
  value: string;
  options: PermissionModeOption[];
  pending: boolean;
  requested: string | null;
  error: string | null;
  setValue: (value: string) => void;
  pickerOpen: boolean;
  setPickerOpen: (open: boolean) => void;
}
export interface WorkspaceMentionState {
  enabled: boolean;
  query: string;
  items: WorkspaceMentionItem[];
  loading: boolean;
  /** 0.5.8.9042: the file index is still being built; results follow. */
  indexing?: boolean;
}

export interface ShinyConfigCtx {
  /** OPT-019 (Plan 186): backend agent name for user-facing text ("Claude", "Kiro"). */
  agentLabel?: string;
  /** LOCAL-011: which shinyAssistantUI the addin runs (addon addinVersion). */
  addinVersion?: AddinVersionInfo;
  tools: ShinyToolItem[];
  commands: ShinyCommand[];
  actionItems: ShinyActionItem[];
  showTimestamps: boolean;
  /** Plan 81: opt-in multi-project Claude Workspace navigation. */
  workspaceMode?: boolean;
  /** Session-local project registry order; independent from Favorites. */
  workspaceProjectOrder?: string[];
  /** Create a blank thread atomically bound to one Workspace project. */
  newThreadInProject?: (project: string) => void;
  onEnqueue: (text: string) => void;
  /** 0.5.9.9011: per-thread queue shown above the composer (QueuedMessages). */
  messageQueue?: MessageQueueStore;
  removeQueuedMessage?: (id: string) => void;
  editQueuedMessage?: (id: string) => void;
  clearQueuedMessages?: () => void;
  onRename: (threadId: string, title: string) => void;
  onInvokeAction: (item: ShinyActionItem) => void;
  onOpenFile?: (path: string, line?: number) => void | Promise<boolean>;
  /** 0.5.8.9041: show a file in the IDE's Files pane (offered for images). */
  onRevealFile?: (path: string) => void;
  fileReferences?: FileReferenceView;
  /** 0.5.8.9046: R confirms folder candidates too (config dir_reference). */
  dirReferences?: boolean;
  /** 0.5.8.9046: open the Project tab unfolded at a project-relative folder ("" = root). */
  onShowProjectDir?: (projectPath: string) => void;
  /** 0.5.8.9020: command-change checks and background agents' file edits per Agent call. */
  turnFiles?: { store: TurnFilesStore; agentFiles: Record<string, AgentLogFile[]> };
  /** Current ExternalStore thread owner for thread-scoped UI registries. */
  currentThreadId?: string;
  /** Dispatch a validated A2UI action bound to its owning thread and marker. */
  dispatchA2uiAction?: (threadId: string, part: unknown, action: unknown) => boolean;
  /** Increments whenever runtime accepts a new ordinary user submission. */
  submissionRevision?: number;
  onRunInConsole?: (code: string) => void;
  blockingAction?: {
    kind: "compact";
    phase: "starting" | "compacting";
    startedAt: number;
    message?: string;
  };
  permissionMode?: PermissionModeState;
  thinking?: ThinkingState;
  model?: ModelState;
  /** Plan 197: MCP server status (Claude backend). */
  mcp?: McpApi;
  /** Plan 199: structured context usage (Claude backend). */
  contextView?: ContextViewApi;
  /** Plan 200: artifacts in the current thread (status-line entry). */
  artifactCount?: number;
  ideContext?: IdeContextMeta;
  selectionVisible: boolean;
  setSelectionVisible: (visible: boolean) => void;
  refreshIdeContext: () => void;
  /** 0.5.9.9015: composer click/keystroke; prewarms a loaded history conversation once. */
  prewarmComposer?: () => void;
  workspaceMentions: WorkspaceMentionState;
  searchWorkspace: (query: string) => void;
  readingHistory?: boolean;
  /** OPT-012: the pending history request waits for a large index build. */
  historyIndexing?: boolean;
  /** Plan 193: the initial history request outlived its wait; offer Retry. */
  historyStalled?: boolean;
  /** 0.5.8.9042: R could not read the history (shown with Retry). */
  historyReadFailed?: boolean;
  retryHistory?: () => void;
  historyHasMore?: boolean;
  loadingOlder?: boolean;
  loadOlderHistory?: () => void;
  /** 0.5.9.9001: the window left the newest messages; newer pages can be read again. */
  historyHasNewer?: boolean;
  loadingNewer?: boolean;
  loadNewerHistory?: () => void;
  /** Show the newest messages again (returns false when already shown). */
  jumpToLatest?: () => boolean;
  /** 0.5.8.9036: the older page outlived its wait, or R could not read it ("stale", "index-failed", "index-timeout"). */
  historyOlderStalled?: boolean;
  historyOlderError?: string;
  retryOlderHistory?: () => void;
  // ── ClaudeAgentSDK 能力对齐 ──
  usage?: {
    costUsd?: number; tokens?: number; contextTokens?: number; turns?: number; durationMs?: number; model?: string; contextWindow?: number;
    /** 0.5.8.9021: split of `tokens` (absent from older backends) and arrival time. */
    inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number; receivedAt?: number;
  };
  /** 0.5.8.9021: per-turn usage points of the current thread (newest last, bounded). */
  usageHistory?: UsagePoint[];
  /** Plan 36: per-thread agent state pushed from R via on_state(). */
  agentState?: unknown;
  /** Plan 34: enable KaTeX math rendering (opt-in). */
  latex?: boolean;
  /** Token-usage display (Plan 33): opt-in via assistantUIServer(show_usage=). */
  showUsage?: boolean;
  contextWindow?: number;
  usageStyle?: "ring" | "bar" | "text";
  tasks?: MonitoredTask[];
  recentTasks?: MonitoredTask[];
  checklist?: ChecklistSnapshot & { threadId: string };
  dismissChecklist?: (threadId: string, revision: string) => void;
  rateLimit?: { status?: string; resetsAt?: string; utilization?: number; type?: string } | null;
  /** 0.5.9.9008: permission requests waiting behind the shown approval card (current thread). */
  approvalQueue?: ApprovalQueueEntry[];
  statusText?: string | null;
  serviceState?: CopilotServiceState;
  /** Addin only: claude-kiro launcher update notice. */
  claudeKiro?: {
    state?: ClaudeKiroState;
    act: (action: ClaudeKiroAction, extra?: Record<string, unknown>) => void;
  };
  /** OPT-022, Kiro addin only: kiro-cli v3 requirement / update offer. */
  kiroCli?: KiroCliView;
  /** Plan 163: pending R output reviews (addin only). */
  runROutputReview?: RunRReviewBridge;
  memoryMonitor?: {
    state: MemoryGuardState | "waiting";
    sample: MemoryMonitorSample | null;
    frame: MemoryMonitorFrame | null;
    receivedAt?: number | null;
    refreshing?: boolean;
    setVisible: (visible: boolean) => void;
    refresh?: () => void;
  };
  diagnosticsLogging?: {
    desired: boolean;
    launchEnabled: boolean;
    environmentOverride: "none" | "on" | "off";
    launchKind: "job" | "foreground";
    writerStartup: "pending" | "started" | "off" | "failed" | "busy";
    writerReason?: string;
    saving: boolean;
    saveFailed: boolean;
    category?: DiagnosticsSettingsCategory;
    setEnabled: (value: boolean) => void;
  };
  showPerformanceOrb?: boolean;
  setShowPerformanceOrb?: (value: boolean) => void;
  performanceOrbController?: PerformanceOrbController;
  recordOwnedMarkdownPreprocess?: (durationUs: number) => void;
  pendingServiceSubmissions?: number;
  retryService?: () => void;
  cancelPendingServiceSubmissions?: () => void;
  warming?: boolean;
  warmingResuming?: boolean;
  runPhase?: "queued" | "connecting" | "running" | "complete" | "error" | "cancelled";
  runStage?: "submitting" | "model-switch" | "cold-connect" | "consumer-acquire" | "sending" | "awaiting-model" | "streaming" | "finalizing";
  runQueuePosition?: number;
  cancelRun?: () => void;
  /** Cold-start indicator text (English default "Starting…"); backend-specific override. */
  warmingLabel?: string;
  /** Empty-state welcome greeting (default "How can I help you today?"). */
  welcomeMessage?: string;
  stopTask?: (taskId: string) => void;
  /** Plan 191: background agents/shells for the activity bar (tree + recent). */
  backgroundActivity?: (now: number) => BackgroundActivity;
  /** LOCAL-018: background shell output tails (Claude handlers only). */
  taskOutput?: { client: TaskOutputClient; threadId: string };
  /** Plan 191: restored history stopped mid-turn; resumed only after the user agrees. */
  interruptedTurn?: InterruptedTurn | null;
  resumeInterruptedTurn?: () => void;
  dismissInterruptedTurn?: () => void;
  forkThread?: () => void;
  /** 侧栏折叠且展开按钮浮在主面板左上角时为真 → 顶部"当前提问"框需左侧留白避让按钮 */
  sidebarCollapsed?: boolean;
  // ── 工作目录选择器（addin）──
  workingDir?: string;
  /** Plan 192: absolute path of the current thread project, shown under the composer. */
  currentProject?: string;
  /** Current project's Git branch; absent for non-Git directories. */
  gitBranch?: string;
  recentDirs?: string[];
  nativePicker?: boolean;
  pickWorkingDir?: () => void;
  setWorkingDir?: (path: string) => void;
  projects?: string[];
  saveProject?: () => void;
  removeProject?: (path: string) => void;
  filesPaneFollow?: boolean;
  setFilesPaneFollow?: (value: boolean) => void;
  autoRunEnabled?: boolean;
  setAutoRunEnabled?: (value: boolean) => void;
  /** Plan 45: persisted default permission mode for NEW conversations (addin). */
  defaultPermissionMode?: string;
  setDefaultPermissionMode?: (value: string) => void;
  /** Plan 45: which risky modes appear in the mode selector (hide Bypass/YOLO). */
  modeVisibility?: { showBypass: boolean; showYolo: boolean };
  setModeVisibility?: (value: { showBypass: boolean; showYolo: boolean }) => void;
  /** Plan 45: composer height preset — "comfortable" (default) | "compact" (flat, ~shinychat). */
  composerDensity?: "comfortable" | "compact";
  setComposerDensity?: (value: "comfortable" | "compact") => void;
  /** Plan 87: assistant response text size; medium preserves the existing 16px default. */
  assistantTextSize?: AssistantTextSize;
  setAssistantTextSize?: (value: AssistantTextSize) => void;
  /** Plan 45: whether the run_r MCP tool is loaded (addin; requires reconnect to apply). */
  runREnabled?: boolean;
  setRunREnabled?: (value: boolean) => void;
  /** Addin-only: publish completed Claude edit paths to RStudio Markers. */
  showClaudeEditsInRStudio?: boolean;
  setShowClaudeEditsInRStudio?: (value: boolean) => void;
  autoStartCopilotApi?: boolean;
  setAutoStartCopilotApi?: (value: boolean) => void;
  /** Session-scoped progressive loader for metadata-only large tool results. */
  lazyToolResults?: LazyToolResultClient;
  /** Plan 179: whole-text loader for lazy tool arguments and html/table/image results. */
  lazyFullText?: LazyFullTextClient;
  /** CSS length capping chat content width; undefined = full width (default). */
  threadMaxWidth?: string;
  /** Plan 214 (addin only): desktop notifications; undefined = not offered. */
  desktopNotifier?: DesktopNotifier;
}

export const ShinyConfigContext = createContext<ShinyConfigCtx>({
  tools: [],
  commands: [],
  actionItems: [],
  showTimestamps: false,
  onEnqueue: () => {},
  onRename: () => {},
  onInvokeAction: () => {},
  selectionVisible: true,
  setSelectionVisible: () => {},
  refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {},
  readingHistory: false,
  historyIndexing: false,
  historyHasMore: false,
  loadingOlder: false,
  loadOlderHistory: () => {},
});

export const useShinyConfig = () => useContext(ShinyConfigContext);
/** OPT-019: the agent name to show; widgets without a backend label keep "Claude". */
export const useAgentLabel = () => useContext(ShinyConfigContext).agentLabel || "Claude";
