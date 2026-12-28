import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore, forwardRef, lazy, Suspense, type ReactNode } from "react";
import { AssistantRuntimeProvider, AssistantModalPrimitive } from "@assistant-ui/react";

// Build-time flag (vite define, default false). When false, the devtools dynamic import below
// is dead-code and tree-shaken OUT of the prod bundle. Build with `AUI_DEVTOOLS=1 npm run build`
// to include it for debugging (then enable at runtime via ?aui-devtools=1 or config.devtools).
declare const __AUI_DEVTOOLS__: boolean;
const DevToolsModalLazy = __AUI_DEVTOOLS__
  ? lazy(() =>
      import("@assistant-ui/react-devtools").then((m) => ({ default: m.DevToolsModal })),
    )
  : null;
import { BotIcon } from "lucide-react";
import { Thread } from "@/components/assistant-ui/thread";
import { ThreadList } from "@/components/assistant-ui/thread-list";
import { ThreadSidebar, SidebarToggleButton, useSidebarCollapse } from "@/components/assistant-ui/thread-sidebar";
import { SidebarSettings } from "@/components/assistant-ui/settings-controls";
import { parseAddinVersionAddon } from "./addin-version-addon";
import { useBootScreen } from "./boot-screen";
import { WorkingDirBar } from "@/components/assistant-ui/working-dir-bar";
import { useShinyRuntime } from "./runtime";
import { mergeSlashCommands, resolveAgentLabel } from "./helpers";
import { ShinyToolFallback } from "./shiny-tool-fallback";
import { ArtifactsTab } from "./components/assistant-ui/artifacts-tab";
import { registerApprovalHandler, unregisterApprovalHandler } from "./approval-registry";
import { ShinyConfigContext } from "./shiny-config-context";
import { PerformanceOrb } from "./performance-orb";
import { MessageJumpContext, createMessageJumpStore } from "./message-jump";
import { useKiroCli } from "./kiro-cli-addon";
import { useViewerZoom } from "./viewer-zoom-addon";
import { ViewerZoomButton } from "./components/assistant-ui/viewer-zoom-button";
import { useAddinQuit } from "./addin-quit-addon";
import { useConnectionRecovery } from "./connection-recovery";
import { initialRestoreTarget, parseViewerRestoreAddon, reloadViewScope, saveReloadView, useViewerRestore, usePageViewReport } from "./viewer-restore";
import { ConnectionLostBanner } from "./components/assistant-ui/connection-lost-banner";
import { HtmlPreviewProvider } from "./components/assistant-ui/html-preview-ui";
import { PackageChangedBanner } from "./components/assistant-ui/package-changed-banner";
import { usePackageWatch } from "./package-watch-addon";
import {
  InspectorDrawer, InspectorProvider, InspectorToggleButton, useInspectorMode, useInspectorState, useReadingAnchorOnResize,
  type InspectorTab,
} from "./inspector";
import { FilePreviewContext, FilesTab, useFilePreviewStore, type FilePreviewOpenOptions } from "./components/assistant-ui/file-preview-ui";
import { ProjectTab } from "./components/assistant-ui/project-tab";
import { FileMenuProvider, type FileMenuActions } from "./components/assistant-ui/file-context-menu";
import { createProjectTreeStore, dirsToRefresh } from "./project-tree";
import { turnFileChanges } from "./file-preview";
import { ShinyActivityTab } from "./components/assistant-ui/background-activity";
import { PerformanceTab } from "./performance-orb";
import { ShinyMcpTab } from "./components/assistant-ui/mcp-status";
import { ShinyContextTab } from "./components/assistant-ui/context-view";
import { AddinStoppedScreen, QuitAddinButton } from "./components/assistant-ui/quit-addin-button";

// Dev-only(默认关):在浏览器加 `?aui-devtools=1`(或 config.devtools=TRUE)时,挂载官方
// @assistant-ui/react-devtools 的浮层 modal,便于迁移期检查 ExternalStore 运行时/消息 parts。
// 必须在 AssistantRuntimeProvider 内渲染。默认不启用,不影响正常使用。
function ShinyDevTools({ config }: { config: Record<string, unknown> }) {
  if (!__AUI_DEVTOOLS__ || !DevToolsModalLazy) return null;
  const enabled =
    config?.devtools === true ||
    (typeof window !== "undefined" &&
      new URLSearchParams(window.location.search).has("aui-devtools"));
  if (!enabled) return null;
  return (
    <Suspense fallback={null}>
      <DevToolsModalLazy />
    </Suspense>
  );
}

interface AssistantUIProps {
  inputId: string;
  config: Record<string, unknown>;
}

const ModalButton = forwardRef<HTMLButtonElement, { "data-state"?: "open" | "closed" }>(
  (props, ref) => (
    <button
      {...props}
      ref={ref}
      className="bg-primary text-primary-foreground flex size-11 items-center justify-center rounded-full shadow-lg"
      aria-label="Open chat"
    >
      <BotIcon className="size-5" />
    </button>
  ),
);
ModalButton.displayName = "ModalButton";

const StableToolGroup = ({ children }: { children?: ReactNode }) => (
  <div className="aui-tool-group flex flex-col gap-2">{children}</div>
);
StableToolGroup.displayName = "StableToolGroup";

export default function AssistantUI({ inputId, config }: AssistantUIProps) {
  const rt = useShinyRuntime(inputId, config);
  const kiroCli = useKiroCli(inputId, config);
  // OPT-024: RStudio Viewer fullscreen toggle (addin in the Viewer pane only).
  const viewerZoom = useViewerZoom(inputId, config);
  const addinQuit = useAddinQuit(inputId, config);
  // Plan 210: the package was reinstalled while this addin runs.
  const packageWatch = usePackageWatch(inputId, config);
  // Plan 201: tell the Job when the IDE page unloads, so it can show this page again.
  useViewerRestore(inputId, config);
  // Plan 211: tell the Job which conversation this page shows, so a restored page reopens it.
  usePageViewReport(inputId, config, rt.runtime.thread.composer, rt.currentThreadId, rt.currentProject);
  // LOCAL-010: remove the addin page's boot screen once mounted (after the restored
  // conversation's history when this page came back through the Viewer restore).
  const restoreThreadId = useMemo(() => initialRestoreTarget(config, inputId)?.threadId ?? null, [config, inputId]);
  const messageCount = useSyncExternalStore(
    useCallback((notify: () => void) => rt.runtime.thread.subscribe(notify), [rt.runtime]),
    () => rt.runtime.thread.getState().messages.length,
  );
  useBootScreen(restoreThreadId, { currentThreadId: rt.currentThreadId, readingHistory: rt.readingHistory, messageCount });
  // Plan 196: right-hand inspector drawer (Activity, Performance).
  const rootRef = useRef<HTMLDivElement>(null);
  const inspectorTabs: InspectorTab[] = ["activity"];
  if (rt.contextView) inspectorTabs.push("context");
  if (rt.mcp) inspectorTabs.push("mcp");
  if (rt.artifacts.length > 0) inspectorTabs.push("artifacts");
  if (rt.performanceOrbController) inspectorTabs.push("performance");
  // 0.5.8.9003 (LOCAL-016): Files tab, shown once a file has been previewed.
  const filePreview = useFilePreviewStore(rt.filePreviewEnabled ? rt.filePreviewClient : undefined, rt.filePreviewScope);
  // 0.5.8.9011: Project tab (file tree), just before Files.
  if (rt.projectTreeEnabled) inspectorTabs.push("project");
  if (rt.filePreviewEnabled && filePreview.state.current) inspectorTabs.push("files");
  const [projectTree] = useState(() => createProjectTreeStore(rt.projectTreeClient));
  const projectScope = rt.filePreviewScope;
  const projectScopeRef = useRef(projectScope);
  projectScopeRef.current = projectScope;
  // When a turn ends, reload only the loaded folders of the files it changed (no polling).
  useEffect(() => {
    if (!rt.projectTreeEnabled) return undefined;
    const thread = rt.runtime.thread;
    let running = thread.getState().isRunning;
    return thread.subscribe(() => {
      const state = thread.getState();
      const was = running;
      running = state.isRunning;
      if (!was || running) return;
      const messages = state.messages;
      const last = [...messages].reverse().find((message) => message.role === "assistant");
      if (!last) return;
      const changes = turnFileChanges(messages, last.id, false);
      if (!changes?.length) return;
      const scope = projectScopeRef.current;
      const dirs = dirsToRefresh(changes.map((change) => change.path), projectTree.get(scope.project), scope.project);
      if (dirs.length) projectTree.refresh(scope, dirs);
    });
  }, [rt.projectTreeEnabled, rt.runtime, projectTree]);
  const inspector = useInspectorState(inspectorTabs);
  const inspectorMode = useInspectorMode(rootRef);
  // Plan 200: a new or reopened artifact shows in the inspector's Artifacts tab.
  const openInspectorTab = inspector.openTab;
  const openFilesPreview = inspector.openFilesPreview;
  useEffect(() => {
    if (rt.activeArtifactId) openInspectorTab("artifacts");
  }, [rt.activeArtifactId, openInspectorTab]);
  useReadingAnchorOnResize(rootRef, inspector.open && inspectorMode === "push" ? "push-open" : "closed");
  const openFilePreview = filePreview.open;
  const openDirPreview = filePreview.openDir;
  const resetFilePreview = filePreview.reset;
  const pendingFilesTab = useRef(false);
  const turnFilesView = useMemo(() => rt.turnFilesEnabled
    ? { store: rt.turnFilesStore, agentFiles: rt.turnAgentFiles } : undefined,
  [rt.turnFilesEnabled, rt.turnFilesStore, rt.turnAgentFiles]);
  const filePreviewApi = useMemo(() => ({
    enabled: rt.filePreviewEnabled,
    project: rt.filePreviewScope.project,
    open: (path: string, options?: FilePreviewOpenOptions) => { openFilePreview(path, options); pendingFilesTab.current = true; },
    // 0.5.8.9050: a folder outside the project, listed one level deep.
    openDir: rt.dirListEnabled
      ? (path: string) => { openDirPreview(path); pendingFilesTab.current = true; }
      : undefined,
  }), [rt.filePreviewEnabled, rt.filePreviewScope.project, openFilePreview, rt.dirListEnabled, openDirPreview]);
  // The tab exists only after the first open, so switch to it after that render.
  useEffect(() => {
    if (pendingFilesTab.current && inspectorTabs.includes("files")) {
      pendingFilesTab.current = false;
      // 0.5.8.9035: every preview opens the Files tab at its computed width again.
      if (openFilesPreview) openFilesPreview(); else openInspectorTab("files");
    }
  });
  // 0.5.8.9046: a folder reference in the project opens the Project tab unfolded at it.
  const showProjectDir = useCallback((projectPath: string) => {
    if (projectTree.reveal(projectScopeRef.current, projectPath)) openInspectorTab("project");
  }, [projectTree, openInspectorTab]);
  // 0.5.8.9055: the shared right-click menu for file and folder rows / references.
  const openFileInEditor = rt.fileOpeningEnabled ? rt.openFile : undefined;
  const revealInFilesPane = rt.fileRevealEnabled ? rt.revealFile : undefined;
  const downloadFile = filePreview.download;
  const composerRef = useRef(rt.runtime);
  composerRef.current = rt.runtime;
  const fileMenuActions = useMemo<FileMenuActions>(() => ({
    preview: rt.filePreviewEnabled ? (target, source) => {
      if (target.kind === "file") { filePreviewApi.open(target.path); return; }
      // A folder: a reference in the project unfolds the Project tab (as its click does);
      // otherwise the Files tab lists it.
      if (source === "inline" && target.projectPath !== undefined && rt.projectTreeEnabled) showProjectDir(target.projectPath);
      else filePreviewApi.openDir?.(target.path);
    } : undefined,
    canPreviewDir: (target, source) => !!filePreviewApi.openDir ||
      (source === "inline" && target.projectPath !== undefined && rt.projectTreeEnabled),
    open: openFileInEditor ? (path) => { void openFileInEditor(path); } : undefined,
    reveal: revealInFilesPane,
    insert: (text) => {
      const composer = composerRef.current.thread.composer;
      const current = composer.getState().text ?? "";
      composer.setText(`${current}${current && !/\s$/.test(current) ? " " : ""}${text} `);
      rootRef.current?.querySelector<HTMLElement>("[contenteditable=true]")?.focus();
    },
    download: rt.filePreviewEnabled ? downloadFile : undefined,
  }), [rt.filePreviewEnabled, rt.projectTreeEnabled, filePreviewApi, showProjectDir, openFileInEditor, revealInFilesPane, downloadFile]);
  // A different conversation starts with an empty Files tab.
  useEffect(() => { resetFilePreview(); }, [rt.currentThreadId, resetFilePreview]);
  // Plan 194: a Quit disconnects on purpose; never try to reconnect then.
  // 0.5.8.9045: Reconnect (and the automatic reload) reopen the conversation shown now.
  const viewRef = useRef({ threadId: rt.currentThreadId, project: rt.currentProject });
  viewRef.current = { threadId: rt.currentThreadId, project: rt.currentProject };
  const connection = useConnectionRecovery(
    config, addinQuit?.phase === "pending" || addinQuit?.phase === "stopped",
    {
      beforeReload: () => {
        if (!parseViewerRestoreAddon(config)) return;
        const { threadId, project } = viewRef.current;
        saveReloadView(reloadViewScope(config, inputId), {
          threadId, project, draft: rt.runtime.thread.composer.getState().text,
        });
      },
    },
  );
  // OPT-008: one jump store per widget, shared by the sidebar search and the thread.
  const [jumpStore] = useState(createMessageJumpStore);

  useEffect(() => {
    registerApprovalHandler(inputId, rt.sendToolApproval);
    return () => unregisterApprovalHandler(inputId);
  }, [inputId, rt.sendToolApproval]);

  // Plan 34 (fix): 当 LaTeX 开启,mount 时主动预载 KaTeX 字体(本地 woff2,~170KB),
  // 使字体在公式绘制前就绪 → 消除"忽大忽小"重排(尤其打开历史一次渲染多条公式时)。
  // fire-and-forget:document.fonts.load 触发浏览器立即取字体,不阻塞渲染。
  useEffect(() => {
    if (config?.latex !== true) return;
    const fonts = (document as Document & { fonts?: FontFaceSet }).fonts;
    if (!fonts?.load) return;
    const families = [
      "KaTeX_Main", "KaTeX_Math", "KaTeX_Size1", "KaTeX_Size2", "KaTeX_Size3",
      "KaTeX_Size4", "KaTeX_AMS", "KaTeX_Caligraphic", "KaTeX_Fraktur",
      "KaTeX_SansSerif", "KaTeX_Script", "KaTeX_Typewriter",
    ];
    for (const f of families) {
      for (const style of ["", "italic ", "bold "]) {
        try { void fonts.load(`${style}16px "${f}"`); } catch { /* ignore */ }
      }
    }
  }, [config?.latex]);

  const showThreadList = config?.show_thread_list === true;
  const orbActivity = rt.runPhase === "running"
    ? (rt.runStage === "finalizing" ? "Finalizing" : "Streaming")
    : rt.runPhase === "queued" ? "Queued"
      : rt.runPhase === "connecting" ? "Connecting"
        : rt.warming ? "Warming"
          : "Idle";
  const isModal = config?.modal === true;
  // 侧栏默认展开：用户经常需要从历史列表里选会话，打开就该看得到。
  // 折叠只在本会话有效、不持久化（不传 storageKey），因此每次重开 addin 都回到展开态；
  // 本次会话内仍可临时收起腾出空间。
  const sidebar = useSidebarCollapse();

  const configuredCommands = (config?.commands as {
    name: string; description?: string; prompt: string; category?: string;
    source?: string; kind?: string;
  }[]) ?? [];
  const actionItems = (config?.action_items as {
    section?: string; id: string; command?: string; label?: string; description?: string;
  }[]) ?? [];
  const cfgValue = {
    tools: (config?.tools as { name: string; description?: string }[]) ?? [],
    commands: mergeSlashCommands(rt.commands ?? configuredCommands, rt.serverCommands, actionItems),
    actionItems,
    showTimestamps: config?.show_timestamps === true,
    workspaceMode: rt.workspaceMode,
    currentThreadId: rt.currentThreadId,
    dispatchA2uiAction: rt.dispatchA2uiAction,
    onEnqueue: rt.enqueueMessage,
    messageQueue: rt.messageQueue,
    removeQueuedMessage: rt.removeQueuedMessage,
    editQueuedMessage: rt.editQueuedMessage,
    clearQueuedMessages: rt.clearQueuedMessages,
    submissionRevision: rt.submissionRevision,
    onRename: rt.renameThread,
    onInvokeAction: rt.invokeAction,
    onOpenFile: rt.fileOpeningEnabled ? rt.openFile : undefined,
    onRevealFile: rt.fileRevealEnabled ? rt.revealFile : undefined,
    fileReferences: rt.fileReferences,
    dirReferences: rt.dirReferencesEnabled,
    onShowProjectDir: rt.projectTreeEnabled ? showProjectDir : undefined,
    turnFiles: turnFilesView,
    onRunInConsole: rt.consoleRunEnabled ? rt.runInConsole : undefined,
    blockingAction: rt.blockingAction,
    permissionMode: rt.permissionMode,
    thinking: rt.thinking,
    model: rt.model,
    mcp: rt.mcp,
    contextView: rt.contextView,
    artifactCount: rt.artifacts.length,
    ideContext: rt.ideContext,
    selectionVisible: rt.selectionVisible,
    setSelectionVisible: rt.setSelectionVisible,
    refreshIdeContext: rt.refreshIdeContext,
    prewarmComposer: rt.prewarmComposer,
    workspaceMentions: rt.workspaceMentions,
    searchWorkspace: rt.searchWorkspace,
    lazyToolResults: rt.lazyToolResults,
    lazyFullText: rt.lazyFullText,
    readingHistory: rt.readingHistory,
    historyIndexing: rt.historyIndexing,
    historyStalled: rt.historyStalled,
    historyReadFailed: rt.historyReadFailed,
    retryHistory: rt.retryHistory,
    historyHasMore: rt.historyHasMore,
    loadingOlder: rt.loadingOlder,
    loadOlderHistory: rt.loadOlderHistory,
    historyHasNewer: rt.historyHasNewer,
    loadingNewer: rt.loadingNewer,
    loadNewerHistory: rt.loadNewerHistory,
    jumpToLatest: rt.jumpToLatest,
    historyOlderStalled: rt.historyOlderStalled,
    historyOlderError: rt.historyOlderError,
    retryOlderHistory: rt.retryOlderHistory,
    usage: rt.usage,
    usageHistory: rt.usageHistory,
    agentState: rt.agentState,
    latex: config?.latex === true,
    showUsage: config?.show_usage === true,
    contextWindow: typeof config?.context_window === "number" ? config.context_window : undefined,
    usageStyle: (config?.usage_style as "ring" | "bar" | "text" | undefined) ?? "ring",
    tasks: rt.tasks,
    recentTasks: rt.recentTasks,
    checklist: rt.checklist,
    dismissChecklist: rt.dismissChecklist,
    rateLimit: rt.rateLimit,
    approvalQueue: rt.approvalQueue,
    statusText: rt.statusText,
    serviceState: rt.serviceState,
    claudeKiro: rt.claudeKiro,
    kiroCli,
    runROutputReview: rt.runROutputReview,
    memoryMonitor: rt.memoryMonitor,
    diagnosticsLogging: rt.diagnosticsLogging,
    showPerformanceOrb: rt.showPerformanceOrb,
    setShowPerformanceOrb: rt.setShowPerformanceOrb,
    performanceOrbController: rt.performanceOrbController,
    recordOwnedMarkdownPreprocess: rt.recordOwnedMarkdownPreprocess,
    pendingServiceSubmissions: rt.pendingServiceSubmissions,
    retryService: rt.retryService,
    cancelPendingServiceSubmissions: rt.cancelPendingSubmissions,
    warming: rt.warming,
    warmingResuming: rt.warmingResuming,
    runPhase: rt.runPhase,
    runStage: rt.runStage,
    runQueuePosition: rt.runQueuePosition,
    cancelRun: rt.cancelRun,
    warmingLabel: config?.warming_label as string | undefined,
    welcomeMessage: config?.welcome_message as string | undefined,
    stopTask: rt.stopTask,
    // Plan 191: background activity bar and the interrupted-turn notice.
    backgroundActivity: rt.backgroundActivity,
    taskOutput: rt.taskOutput,
    interruptedTurn: rt.interruptedTurn,
    resumeInterruptedTurn: rt.resumeInterruptedTurn,
    dismissInterruptedTurn: rt.dismissInterruptedTurn,
    forkThread: rt.forkThread,
    // 折叠时主面板左上角浮着展开按钮 → 让"当前提问"框左侧留白，二者并排不重叠
    sidebarCollapsed: showThreadList && sidebar.collapsed,
    // 工作目录选择器（addin）
    workingDir: rt.workingDir,
    gitBranch: rt.gitBranch,
    currentProject: rt.currentProject,
    recentDirs: rt.recentDirs,
    nativePicker: rt.nativePicker,
    pickWorkingDir: rt.pickWorkingDir,
    setWorkingDir: rt.setWorkingDir,
    projects: rt.projects,
    workspaceProjectOrder: rt.workspaceProjectOrder,
    newThreadInProject: rt.newThreadInProject,
    saveProject: rt.saveProject,
    removeProject: rt.removeProject,
    filesPaneFollow: rt.filesPaneFollow,
    setFilesPaneFollow: rt.setFilesPaneFollow,
    autoRunEnabled: rt.autoRunEnabled,
    setAutoRunEnabled: rt.setAutoRunEnabled,
    defaultPermissionMode: rt.defaultPermissionMode,
    setDefaultPermissionMode: rt.setDefaultPermissionMode,
    modeVisibility: rt.modeVisibility,
    setModeVisibility: rt.setModeVisibility,
    composerDensity: rt.composerDensity,
    setComposerDensity: rt.setComposerDensity,
    assistantTextSize: rt.assistantTextSize,
    setAssistantTextSize: rt.setAssistantTextSize,
    runREnabled: rt.runREnabled,
    setRunREnabled: rt.setRunREnabled,
    agentLabel: resolveAgentLabel(config),
    addinVersion: parseAddinVersionAddon(config),
    showClaudeEditsInRStudio: rt.showClaudeEditsInRStudio,
    setShowClaudeEditsInRStudio: rt.setShowClaudeEditsInRStudio,
    autoStartCopilotApi: rt.autoStartCopilotApi,
    setAutoStartCopilotApi: rt.setAutoStartCopilotApi,
    threadMaxWidth: rt.threadMaxWidth,
    desktopNotifier: rt.desktopNotifier,
  };

  const threadEl = (
    <Thread
      components={{
        ToolFallback: ShinyToolFallback,
        ToolGroup: StableToolGroup,
      }}
    />
  );

  if (isModal) {
    return (
      <AssistantRuntimeProvider runtime={rt.runtime}>
        <ShinyConfigContext.Provider value={cfgValue}>
          <AssistantModalPrimitive.Root>
            <AssistantModalPrimitive.Anchor className="aui-root aui-modal-anchor fixed end-4 bottom-4 size-11">
              <AssistantModalPrimitive.Trigger asChild>
                <ModalButton />
              </AssistantModalPrimitive.Trigger>
            </AssistantModalPrimitive.Anchor>
            <AssistantModalPrimitive.Content
              sideOffset={16}
              className="aui-root bg-popover text-popover-foreground z-50 h-[500px] w-[400px] overflow-clip rounded-xl border p-0 shadow-md outline-none"
            >
              <div className="relative flex h-full flex-col">
                {threadEl}
                {rt.showPerformanceOrb && rt.performanceOrbController && (
                  <PerformanceOrb
                    controller={rt.performanceOrbController}
                    memoryMonitor={rt.memoryMonitor}
                    activity={orbActivity}
                  />
                )}
              </div>
            </AssistantModalPrimitive.Content>
          </AssistantModalPrimitive.Root>
          <ShinyDevTools config={config ?? {}} />
        </ShinyConfigContext.Provider>
      </AssistantRuntimeProvider>
    );
  }

  return (
    <AssistantRuntimeProvider runtime={rt.runtime}>
      <ShinyConfigContext.Provider value={cfgValue}>
        <MessageJumpContext.Provider value={jumpStore}>
        <HtmlPreviewProvider inputId={inputId} config={config}>
        <InspectorProvider value={inspector}>
        <FilePreviewContext.Provider value={filePreviewApi}>
        <FileMenuProvider actions={fileMenuActions} container={rootRef}>
        <div ref={rootRef} className="aui-root relative flex h-full min-h-0">
          <AddinStoppedScreen view={addinQuit} />
          <ConnectionLostBanner recovery={connection} />
          <PackageChangedBanner status={packageWatch} quit={addinQuit}
            activeReplies={rt.activeReplyCount} backgroundTasks={rt.backgroundTaskCount} />
          {showThreadList && (
            <ThreadSidebar
              collapsed={sidebar.collapsed}
              onToggle={sidebar.toggle}
              headerStart={<QuitAddinButton view={addinQuit} activeReplies={rt.activeReplyCount}
                backgroundTasks={rt.backgroundTaskCount} />}
              headerActions={<ViewerZoomButton view={viewerZoom} />}
            >
              <WorkingDirBar />
              <div className="min-h-0 flex-1">
                <ThreadList />
              </div>
              <SidebarSettings />
            </ThreadSidebar>
          )}
          <div className="relative min-h-0 min-w-0 flex-1">
            {((showThreadList && sidebar.collapsed) || (!showThreadList && (viewerZoom || addinQuit))) && (
              <div className="absolute start-2 top-2 z-30 flex items-center gap-1">
                {/* Plan 202: Quit first, at the far left of the addin. */}
                <QuitAddinButton
                  view={addinQuit}
                  activeReplies={rt.activeReplyCount}
                  backgroundTasks={rt.backgroundTaskCount}
                  className="bg-background/80 border shadow-sm backdrop-blur"
                />
                {showThreadList && (
                  <SidebarToggleButton
                    collapsed
                    onToggle={sidebar.toggle}
                    className="bg-background/80 border shadow-sm backdrop-blur"
                  />
                )}
                <ViewerZoomButton
                  view={viewerZoom}
                  className="bg-background/80 border shadow-sm backdrop-blur"
                />
              </div>
            )}
            {/* Plan 202: the inspector's toggle mirrors the sidebar's, top right. */}
            {(showThreadList || viewerZoom || addinQuit) && (
              <div className="absolute end-2 top-2 z-30 flex items-center">
                <InspectorToggleButton api={inspector}
                  className="bg-background/80 border shadow-sm backdrop-blur" />
              </div>
            )}
            {threadEl}
            {rt.showPerformanceOrb && rt.performanceOrbController && (
              <PerformanceOrb
                controller={rt.performanceOrbController}
                memoryMonitor={rt.memoryMonitor}
                activity={orbActivity}
                detailsInDrawer={inspector.open && inspector.tab === "performance"}
                onOpenPanel={() => inspector.openTab("performance")}
              />
            )}
          </div>
          <InspectorDrawer api={inspector} mode={inspectorMode} rootRef={rootRef} render={(tab) => tab === "performance" && rt.performanceOrbController
            ? <PerformanceTab controller={rt.performanceOrbController} memoryMonitor={rt.memoryMonitor} activity={orbActivity} />
            : tab === "mcp" ? <ShinyMcpTab /> : tab === "context" ? <ShinyContextTab />
            : tab === "project" ? <ProjectTab store={projectTree} scope={projectScope}
                onPreview={(path) => filePreviewApi.open(path)} />
            : tab === "files" ? <FilesTab state={filePreview.state} setView={filePreview.setView}
                openRecent={(path) => (path.endsWith("/") ? filePreview.openDir(path) : filePreview.open(path))}
                canExpand={inspectorMode !== "full"} loadCsvPage={filePreview.loadCsvPage}
                loadDocument={filePreview.loadDocument} loadDataset={filePreview.loadDataset} pdfjs={rt.documentPdfjs}
                openFile={(path) => filePreview.open(path)} openDir={rt.dirListEnabled ? filePreview.openDir : undefined}
                nav={filePreview.nav} />
            : tab === "artifacts" ? <ArtifactsTab artifacts={rt.artifacts} activeId={rt.activeArtifactId}
                onOpen={rt.openArtifact} onClose={() => { rt.closeArtifact(); inspector.close(); }} />
            : <ShinyActivityTab />} />
        </div>
        </FileMenuProvider>
        </FilePreviewContext.Provider>
        </InspectorProvider>
        </HtmlPreviewProvider>
        </MessageJumpContext.Provider>
        <ShinyDevTools config={config ?? {}} />
      </ShinyConfigContext.Provider>
    </AssistantRuntimeProvider>
  );
}
