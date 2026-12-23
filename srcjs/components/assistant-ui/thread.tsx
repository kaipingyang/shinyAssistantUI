"use client";
import { safeUrl as shinySafeUrl } from "@/helpers";
import { useAgentLabel, useShinyConfig } from "@/shiny-config-context";
import {
  USER_BUBBLE_PREVIEW_LINES, useUserBubbleExpanded, userBubbleCollapsible, userMessageText,
} from "@/user-bubble";
import { ClaudeKiroNotice, openClaudeKiroInstaller } from "./claude-kiro-notice";
import { ShinyKiroCliNotice } from "./kiro-cli-notice";
import type { CopilotServiceState } from "@/copilot-service-addon";
import { formatMessageTime } from "@/helpers";

import {
  ComposerAddAttachment,
  ComposerAttachments,
  UserMessageAttachments,
} from "@/components/assistant-ui/attachment";
import { MarkdownText } from "@/components/assistant-ui/markdown-text";
import { QuoteBlock, SelectionToolbar, ComposerQuotePreview } from "@/components/assistant-ui/quote";
import {
  Reasoning,
  ReasoningContent,
  ReasoningRoot,
  ReasoningText,
  ReasoningTrigger,
} from "@/components/assistant-ui/reasoning";
import { ShinyComposerInput } from "@/components/assistant-ui/composer-input";
import { StopConfirmContext, StopConfirmProvider } from "@/components/assistant-ui/stop-confirm";
import { ShinyCurrentQuestion, useAllUserQuestions } from "@/components/assistant-ui/current-question";
import { VirtualizedMessages, scrollViewportInstant, useMessageFooterOverlay, useMessageFooterState } from "@/components/assistant-ui/virtualized-messages";
import { COMFORTABLE_MESSAGE_SPACING, COMPACT_MESSAGE_SPACING } from "@/components/assistant-ui/message-spacing";
import { ToolFallback } from "@/components/assistant-ui/tool-fallback";
import { renderToolPart } from "@/tool-ui/registry";
import { ApprovalDock } from "./approval-dock";
import { QueuedMessages } from "./queued-messages";
import { ApprovalDockRoleContext } from "@/approval-dock-context";
import { toolRunKeys } from "@/tool-ui/tool-header";
import { ToolRun, ToolRunHeader } from "./tool-run";
import { messageRunKey, setRunOpen, useRunOpen, type RunInfo } from "@/tool-ui/tool-runs";
import { renderDataPart } from "@/generative/data-ui";
import { A2uiRuntimeView } from "@/a2ui/render";
import { askFormSummaryInfo, askFormSummaryShownByCard, type AskFormSummaryInfo } from "@/tool-ui/ask-user-form-result";
import { useFooterHeightVar } from "@/footer-height-var";
import { turnSummaryFor } from "@/turn-files";
import { TurnFilesCard, TurnRefsContext, useTurnFiles } from "./file-preview-ui";
import {
  classifyCanonicalPart,
  normalizeCanonicalA2uiPart,
} from "@/a2ui/protocol";
import { shinyAllowlist, GenerativeUiFallback } from "@/generative/allowlist";
import { PermissionModeControl, ModelPickerDialog } from "@/components/assistant-ui/settings-controls";
import { ShinyContextDisplay } from "@/components/assistant-ui/context-display";
import { ShinyAgentProgress } from "@/hooks/use-agent-state";
import {
  ToolGroupContent,
  ToolGroupRoot,
  ToolGroupTrigger,
} from "@/components/assistant-ui/tool-group";
import { TooltipIconButton } from "@/components/assistant-ui/tooltip-icon-button";
import { Button } from "@/components/ui/button";
import { RunROutputReviewPanel } from "@/components/assistant-ui/run-r-review-panel";
import { cn } from "@/lib/utils";
import { ShinyBackgroundActivity } from "./background-activity";
import { ShinyMcpStatus } from "./mcp-status";
import { ShinyContextEntry } from "./context-view";
import { ArtifactsStatusEntry } from "./artifacts-tab";
import { useInspector } from "../../inspector";
import { ShinyInterruptedTurnNotice } from "./interrupted-turn-notice";
import {
  followTargetScrollTop, isAwayFromNativeBottom, nativeBottomDistance, registerViewportFollowing,
  STREAMING_BOTTOM_TOLERANCE,
} from "@/viewport-bottom";

export { isAwayFromNativeBottom };
import {
  ActionBarMorePrimitive,
  ActionBarPrimitive,
  AuiIf,
  type AssistantState,
  BranchPickerPrimitive,
  ComposerPrimitive,
  ErrorPrimitive,
  groupPartByType,
  MessagePrimitive,
  SuggestionPrimitive,
  ThreadPrimitive,
  type ToolCallMessagePartComponent,
  useAuiState,
  useAui,
} from "@assistant-ui/react";
import {
  ArrowDownIcon,
  ArrowUpIcon,
  CheckIcon,
  ChevronLeftIcon,
  ChevronRightIcon,
  CopyIcon,
  DownloadIcon,
  EyeIcon,
  EyeOffIcon,
  FileTextIcon,
  FolderIcon,
  GitBranchIcon,
  MicIcon,
  ClockIcon,
  MoreHorizontalIcon,
  PencilIcon,
  RefreshCwIcon,
  SquareIcon,
  ThumbsDownIcon,
  ThumbsUpIcon,
} from "lucide-react";
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ComponentType,
  type FC,
  type PropsWithChildren,
  type ReactNode,
} from "react";

export type ThreadGroupPart = MessagePrimitive.GroupedParts.GroupPart;

/**
 * Optional component overrides for the thread. `AssistantMessage` and
 * `Welcome` replace whole sections; the remaining slots override how the
 * assistant message renders tool calls and part groups. Tool UIs registered
 * by name (toolkit `render`, `useAssistantDataUI`) take precedence over
 * `ToolFallback`.
 */
export type ThreadComponents = {
  AssistantMessage?: ComponentType | undefined;
  Welcome?: ComponentType | undefined;
  ToolFallback?: ToolCallMessagePartComponent | undefined;
  ToolGroup?:
    | ComponentType<PropsWithChildren<{ group: ThreadGroupPart }>>
    | undefined;
  ReasoningGroup?:
    | ComponentType<PropsWithChildren<{ group: ThreadGroupPart }>>
    | undefined;
};

export type ThreadProps = {
  components?: ThreadComponents | undefined;
};


type StreamingViewportMetrics = {
  scrollTop: number;
  scrollHeight: number;
  clientHeight: number;
};

type FollowMessage = {
  id: string;
  role: string;
};


export function resolveStreamingFollow(
  previous: StreamingViewportMetrics,
  current: StreamingViewportMetrics,
  wasFollowing: boolean,
  explicitUpwardIntent = false,
): boolean {
  const bottomDistance = nativeBottomDistance(current);
  if (explicitUpwardIntent) return false;
  if (bottomDistance <= STREAMING_BOTTOM_TOLERANCE) return true;
  const stableHeight = Math.abs(current.scrollHeight - previous.scrollHeight) <= 1;
  const movedUp = current.scrollTop < previous.scrollTop - 1;
  if (stableHeight && movedUp) return false;
  return wasFollowing;
}

export function hasAppendedUserMessage(
  previousTailId: string | null,
  messages: readonly FollowMessage[],
): boolean {
  if (!previousTailId) return false;
  const priorTailIndex = messages.findIndex((message) => message.id === previousTailId);
  if (priorTailIndex < 0 || priorTailIndex === messages.length - 1) return false;
  return messages.slice(priorTailIndex + 1).some((message) => message.role === "user");
}

export function hasNewUserMessage(
  previousUserIds: ReadonlySet<string>,
  messages: readonly FollowMessage[],
): boolean {
  return messages.some(
    (message) => message.role === "user" && !previousUserIds.has(message.id),
  );
}

const readViewportMetrics = (viewport: HTMLDivElement): StreamingViewportMetrics => ({
  scrollTop: viewport.scrollTop,
  scrollHeight: viewport.scrollHeight,
  clientHeight: viewport.clientHeight,
});

/**
 * scroll-spy 的选择逻辑:给定每条用户提问是否已越过顶部阈值线,选出"当前这一轮"。
 *
 * 与原实现语义一致 —— 原实现在 forEach 里不断覆盖 idx,取的是最后一个越线的。
 * 抽成纯函数是为了让 IntersectionObserver 版本能只依赖最终状态,
 * 不依赖回调到达顺序(观察者回调可能乱序/批量到达)。
 */
export const selectActiveQuestionIndex = (
  crossed: readonly boolean[],
): number => {
  let index = -1;
  for (let i = 0; i < crossed.length; i++) if (crossed[i]) index = i;
  return index;
};

const scrollViewportToBottomInstant = (viewport: HTMLDivElement): void => {
  scrollViewportInstant(viewport, viewport.scrollHeight);
};
const EMPTY_COMPONENTS: ThreadComponents = {};

const ThreadComponentsContext =
  createContext<ThreadComponents>(EMPTY_COMPONENTS);

// Startup exposes a loading placeholder thread; treat it as a new chat so
// the composer mounts centered. Loads after startup keep the docked layout.
const isNewChatView = (s: AssistantState) =>
  s.thread.messages.length === 0 &&
  (!s.thread.isLoading || s.threads.isLoading);

export const Thread: FC<ThreadProps> = ({ components = EMPTY_COMPONENTS }) => {
  const isEmpty = useAuiState(isNewChatView);

  return (
    <ThreadComponentsContext.Provider value={components}>
      {/* 0.5.9.9008: waiting approvals are answered in the dock above the composer. */}
      <ApprovalDockRoleContext.Provider value="list">
        <ThreadRoot isEmpty={isEmpty} />
      </ApprovalDockRoleContext.Provider>
    </ThreadComponentsContext.Provider>
  );
};

const ThreadRoot: FC<{ isEmpty: boolean }> = ({ isEmpty }) => {
  const aui = useAui();
  const { Welcome = ThreadWelcome, ToolFallback: DockToolFallback = ToolFallback } =
    useContext(ThreadComponentsContext);
  const {
    historyHasMore,
    loadingOlder,
    loadOlderHistory,
    historyHasNewer = false,
    loadingNewer = false,
    loadNewerHistory,
    jumpToLatest,
    submissionRevision = 0,
    threadMaxWidth,
    composerDensity,
  } = useShinyConfig();
  const viewportRef = useRef<HTMLDivElement>(null);
  useFooterHeightVar(viewportRef);
  const contentRef = useRef<HTMLDivElement>(null);
  const activeThreadId = useAuiState((state) => state.threads.mainThreadId);
  const followMessageRevision = useAuiState((state) => {
    const messages = state.thread.messages;
    const userCount = messages.reduce(
      (count, message) => count + (message.role === "user" ? 1 : 0),
      0,
    );
    const last = messages[messages.length - 1];
    const textLength = last?.content.reduce(
      (length, part) => length + (part.type === "text" ? part.text.length : 0),
      0,
    ) ?? 0;
    return `${messages.length}:${userCount}:${last?.id ?? ""}:${last?.content.length ?? 0}:${textLength}`;
  });
  const followRunning = useAuiState((state) => state.thread.isRunning);
  const followingRef = useRef(true);
  const previousThreadIdRef = useRef(activeThreadId);
  const previousMetricsRef = useRef<StreamingViewportMetrics | null>(null);
  const previousSubmissionRevisionRef = useRef(submissionRevision);
  const pointerActiveRef = useRef(false);
  const upwardWheelRef = useRef(false);
  // 0.5.9.9001: while the window shows older pages only (newer pages evicted), its
  // bottom is not the conversation's end: never follow it.
  const hasNewerRef = useRef(historyHasNewer);
  hasNewerRef.current = historyHasNewer;
  if (historyHasNewer) followingRef.current = false;
  // Plan 190: tool cards read the follow intent (approval reveal).
  useEffect(() => {
    const viewport = viewportRef.current;
    return viewport ? registerViewportFollowing(viewport, followingRef) : undefined;
  }, []);
  // 内容溢出（需翻页）时才显示顶部"当前提问"小框，短对话不占布局。
  const [overflowing, setOverflowing] = useState(false);

  // scroll-spy：顶部条显示【当前视口所在那一轮】的用户提问(而非恒定最新)。
  const questionsJoined = useAllUserQuestions();
  const questions = useMemo(
    () => (questionsJoined ? questionsJoined.split("\u0000") : []),
    [questionsJoined],
  );
  const [activeIdx, setActiveIdx] = useState(-1);
  const updateActiveQuestion = useCallback((visibleIndex: number) => {
    const messages = aui.thread().getState().messages;
    setActiveIdx(
      selectActiveQuestionIndex(
        messages.flatMap((message, index) =>
          message.role === "user" ? [index <= visibleIndex] : []),
      ),
    );
  }, [aui]);

  const [awayFromBottom, setAwayFromBottom] = useState(false);
  const updateCorrectedMetrics = useCallback(() => {
    if (viewportRef.current) {
      previousMetricsRef.current = readViewportMetrics(viewportRef.current);
      setAwayFromBottom(isAwayFromNativeBottom(previousMetricsRef.current));
    }
  }, []);

  useEffect(() => {
    const viewport = viewportRef.current;
    if (!viewport || typeof ResizeObserver === "undefined") return;
    const measure = () => {
      setOverflowing(viewport.scrollHeight > viewport.clientHeight + 24);
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(viewport);
    if (contentRef.current) observer.observe(contentRef.current);
    return () => observer.disconnect();
  }, []);

  const activeQuestion =
    activeIdx >= 0 && activeIdx < questions.length
      ? questions[activeIdx]
      : (questions[0] ?? "");

  const requestOlder = () => {
    if (!historyHasMore || loadingOlder || !loadOlderHistory) return;
    // loadOlderHistory() itself ignores scroll requests after a stalled/failed page.
    followingRef.current = false;
    loadOlderHistory();
  };

  const requestNewer = () => {
    if (!historyHasNewer || loadingNewer || !loadNewerHistory) return;
    followingRef.current = false;
    loadNewerHistory();
  };

  // Scroll to bottom while older pages are shown: show the newest messages first.
  const scrollToLatest = () => {
    jumpToLatest?.();
    followSubmittedTurn();
  };

  const followSubmittedTurn = useCallback(() => {
    followingRef.current = true;
    upwardWheelRef.current = false;
    const scrollLatest = () => {
      const viewport = viewportRef.current;
      if (!viewport) return;
      scrollViewportToBottomInstant(viewport);
      followingRef.current = true;
      previousMetricsRef.current = readViewportMetrics(viewport);
    };
    scrollLatest();
    window.requestAnimationFrame(scrollLatest);
  }, []);

  useLayoutEffect(() => {
    if (submissionRevision === previousSubmissionRevisionRef.current) return;
    previousSubmissionRevisionRef.current = submissionRevision;
    followSubmittedTurn();
  }, [submissionRevision, followSubmittedTurn]);

  // Content growth follows only while the current user intent remains pinned.
  // Message IDs and run state are transport facts, not proof of a new manual turn:
  // authoritative history replacement and automatic continuation must preserve reading.
  useLayoutEffect(() => {
    const switchedThread = activeThreadId !== previousThreadIdRef.current;
    if (switchedThread) {
      previousThreadIdRef.current = activeThreadId;
      // Opening a conversation shows its newest messages.
      jumpToLatest?.();
      followingRef.current = true;
      previousMetricsRef.current = null;
      pointerActiveRef.current = false;
      upwardWheelRef.current = false;
    }
    const followMessages = aui.thread().getState().messages;
    if (loadingOlder && !switchedThread) return undefined;
    if (!followingRef.current || (followMessages.length === 0 && !followRunning)) {
      return undefined;
    }
    const viewport = viewportRef.current;
    if (!viewport) return undefined;
    if (!previousMetricsRef.current) {
      previousMetricsRef.current = readViewportMetrics(viewport);
    }
    const frame = window.requestAnimationFrame(() => {
      const current = viewportRef.current;
      if (!current || !followingRef.current) return;
      // Plan 190: the bottom, unless that would hide a pending approval.
      scrollViewportInstant(current, followTargetScrollTop(current));
      previousMetricsRef.current = readViewportMetrics(current);
    });
    return () => window.cancelAnimationFrame(frame);
  }, [aui, activeThreadId, followMessageRevision, followRunning, loadingOlder]);

  return (
    <ThreadPrimitive.Root
      className="aui-root aui-thread-root bg-background @container flex h-full flex-col"
      style={{
        ["--thread-max-width" as string]: threadMaxWidth || "none",
        ["--composer-bg" as string]:
          "color-mix(in oklab, var(--color-muted) 30%, var(--color-background))",
        ["--composer-radius" as string]: "1.5rem",
        // Plan 45:输入框高度两档。compact = 更扁(更矮的起始输入 + 更小内边距,≈shinychat),
        // comfortable = 现状。只改起始/内边距;自动增高(max-h-32)不变。
        ["--composer-padding" as string]: composerDensity === "compact" ? "4px" : "8px",
        ["--composer-min-height" as string]: composerDensity === "compact" ? "1.5rem" : "2.5rem",
      }}
    >
      <ThreadPrimitive.Viewport
        ref={viewportRef}
        autoScroll={false}
        scrollToBottomOnInitialize={false}
        scrollToBottomOnRunStart={false}
        scrollToBottomOnThreadSwitch={false}
        style={{ overflowAnchor: "none" }}
        data-slot="aui_thread-viewport"
        onWheelCapture={(event) => {
          if (event.deltaY < 0) {
            upwardWheelRef.current = true;
            followingRef.current = false;
          }
        }}
        onKeyDownCapture={(event) => {
          const editing = event.target instanceof HTMLElement &&
            Boolean(event.target.closest("input,textarea,[contenteditable=true]"));
          if (event.key === "PageUp" || event.key === "Home" ||
              (event.key === "ArrowUp" && !editing)) {
            upwardWheelRef.current = true;
            followingRef.current = false;
          }
        }}
        onPointerDownCapture={() => {
          pointerActiveRef.current = true;
        }}
        onPointerUpCapture={() => {
          pointerActiveRef.current = false;
        }}
        onPointerCancelCapture={() => {
          pointerActiveRef.current = false;
        }}
        onScroll={(event) => {
          const current = readViewportMetrics(event.currentTarget);
          const previous = previousMetricsRef.current ?? current;
          const pointerMovedUp = pointerActiveRef.current &&
            current.scrollTop < previous.scrollTop - 1;
          followingRef.current = resolveStreamingFollow(
            previous,
            current,
            followingRef.current,
            upwardWheelRef.current || pointerMovedUp,
          );
          upwardWheelRef.current = false;
          if (hasNewerRef.current) followingRef.current = false;
          previousMetricsRef.current = current;
          setAwayFromBottom(isAwayFromNativeBottom(current));
          if (current.scrollTop <= 120) requestOlder();
          if (current.scrollHeight - current.scrollTop - current.clientHeight <= 240) requestNewer();
        }}
        className="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-x-hidden overflow-y-scroll scroll-smooth"
      >
        {/* OPT-021: a persistent box-less slot. Inserting/removing an element directly in
            the viewport (before the message content) made Chromium restyle the whole
            message subtree (host Bootstrap's `legend + *` sibling rule), ~1.6 s for a
            heavy page; inside this wrapper the toggle only touches the wrapper. */}
        <div data-slot="aui_current_question_slot" style={{ display: "contents" }}>
          <ShinyCurrentQuestion visible={overflowing} question={activeQuestion} />
        </div>
        <div
          ref={contentRef}
          className={cn(
            "mx-auto flex w-full max-w-(--thread-max-width) flex-1 flex-col px-4 pt-4",
            isEmpty && "justify-center",
          )}
        >
          <AuiIf condition={isNewChatView}>
            <Welcome />
          </AuiIf>

          <div
            data-slot="aui_message-group"
            className="mb-14 flex flex-col gap-y-6 empty:hidden"
          >
            <ShinyHistoryControls onLoadOlder={requestOlder} />
            <VirtualizedMessages
              viewportRef={viewportRef}
              followingRef={followingRef}
              onScrollCorrection={updateCorrectedMetrics}
              onVisibleMessageChange={updateActiveQuestion}
              spacing={composerDensity === "compact" ? COMPACT_MESSAGE_SPACING : COMFORTABLE_MESSAGE_SPACING}
            >
              {ThreadMessage}
            </VirtualizedMessages>
            <ShinyHistoryNewer onLoadNewer={requestNewer} />
            <ShinyWarmingIndicator />
          </div>

          <ThreadPrimitive.ViewportFooter
            data-slot="aui_thread-viewport-footer"
            className={cn(
              "aui-thread-viewport-footer bg-background flex flex-col gap-4 overflow-visible pb-4 md:pb-6",
              !isEmpty &&
                "sticky bottom-0 mt-auto rounded-t-(--composer-radius)",
            )}
          >
            <ThreadScrollToBottom
              visible={awayFromBottom || historyHasNewer}
              onClick={historyHasNewer ? scrollToLatest : followSubmittedTurn}
            />
            <ShinyStatusPanels />
            <ShinyInterruptedTurnNotice />
            <ShinyServiceStatus />
            <ShinyClaudeKiroNotice />
            <ShinyKiroCliNotice />
            <ShinyChecklistPanel />
            <RunROutputReviewPanel />
            {/* Plan 48B: 动态 follow-up 建议 chip(自带 !isEmpty && !isRunning && 有建议 门禁)*/}
            <ThreadFollowupSuggestions />
            <ApprovalDock Fallback={DockToolFallback} />
            <QueuedMessages />
            <div data-slot="aui_composer-stack" className="relative flex flex-col gap-1">
              <Composer />
              <ShinyBackgroundActivity />
              <ShinyComposerMetaFooter />
            </div>
            <AuiIf condition={(s) => isNewChatView(s) && s.composer.isEmpty}>
              <ThreadSuggestions />
            </AuiIf>
          </ThreadPrimitive.ViewportFooter>
        </div>
      </ThreadPrimitive.Viewport>

      {/* 划词引用:选中助手回复文本 → 浮现 Quote → 引用进 composer(portal 到 body) */}
      <SelectionToolbar />
    </ThreadPrimitive.Root>
  );
};

const ShinyHistoryControls: FC<{ onLoadOlder: () => void }> = ({ onLoadOlder }) => {
  const {
    readingHistory, historyIndexing, historyHasMore, loadingOlder, historyStalled, retryHistory,
    historyReadFailed,
    historyOlderStalled, historyOlderError, retryOlderHistory,
  } = useShinyConfig();
  if (historyStalled && !readingHistory) {
    // Plan 193: R did not answer within the normal wait (busy with a large
    // transcript or another reply). The late history is still shown when it
    // arrives; Retry asks again.
    return (
      <div
        data-slot="aui_history_stalled"
        data-error={historyReadFailed ? "read-failed" : undefined}
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex flex-wrap items-center justify-center gap-2 py-3 text-sm"
      >
        {!historyReadFailed && (
          <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        )}
        <span>{historyReadFailed
          ? "Could not read this conversation's history."
          : "History is taking longer than expected…"}</span>
        {retryHistory && (
          <button type="button" data-slot="aui_history_retry" onClick={retryHistory}
            className="hover:bg-accent rounded-full border px-3 py-0.5 text-xs">
            Retry
          </button>
        )}
      </div>
    );
  }
  if (readingHistory && historyIndexing) {
    // OPT-012: a large first index build is progress, not an error; the
    // history arrives automatically when the server finishes.
    return (
      <div
        data-slot="aui_history_indexing"
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex items-center justify-center gap-2 py-3 text-sm"
      >
        <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        <span>Indexing large conversation history…</span>
      </div>
    );
  }
  if (readingHistory) {
    return (
      <div
        data-slot="aui_history_reading"
        className="text-muted-foreground flex items-center justify-center gap-2 py-3 text-sm"
      >
        <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        <span>Loading history…</span>
      </div>
    );
  }
  // 0.5.8.9036: an older page never leaves "Loading…" up: after its wait it
  // says so (a late page is still shown), and an error from R says why.
  if (!readingHistory && (historyOlderStalled || historyOlderError)) {
    const text = historyOlderError === "stale"
      ? "The conversation changed since it was opened."
      : historyOlderError === "index-failed"
        ? "Could not read older messages (indexing this conversation failed)."
        : historyOlderError
          ? "Could not read older messages in time."
          : "Older messages are taking longer than expected…";
    return (
      <div
        data-slot="aui_history_older_error"
        data-error={historyOlderError ?? "stalled"}
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex flex-wrap items-center justify-center gap-2 py-3 text-sm"
      >
        {!historyOlderError && (
          <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        )}
        <span>{text}</span>
        {retryOlderHistory && (
          <button type="button" data-slot="aui_history_older_retry" onClick={retryOlderHistory}
            className="hover:bg-accent rounded-full border px-3 py-0.5 text-xs">
            {historyOlderError === "stale" ? "Reload" : "Retry"}
          </button>
        )}
      </div>
    );
  }
  if (!historyHasMore) return null;
  return (
    <div className="flex justify-center">
      <button
        type="button"
        data-slot="aui_load_older"
        disabled={loadingOlder}
        onClick={onLoadOlder}
        className="text-muted-foreground hover:bg-accent rounded-full border px-3 py-1 text-xs disabled:cursor-wait disabled:opacity-60"
      >
        {loadingOlder ? "Loading older messages…" : "Load older messages"}
      </button>
    </div>
  );
};

// 0.5.9.9001: the window evicted newer pages while scrolling up; they load again
// when scrolling down (or with this button).
const ShinyHistoryNewer: FC<{ onLoadNewer: () => void }> = ({ onLoadNewer }) => {
  const { historyHasNewer, loadingNewer } = useShinyConfig();
  if (!historyHasNewer) return null;
  return (
    <div className="flex justify-center">
      <button
        type="button"
        data-slot="aui_load_newer"
        disabled={loadingNewer}
        onClick={onLoadNewer}
        className="text-muted-foreground hover:bg-accent rounded-full border px-3 py-1 text-xs disabled:cursor-wait disabled:opacity-60"
      >
        {loadingNewer ? "Loading newer messages…" : "Load newer messages"}
      </button>
    </div>
  );
};

const ThreadMessage: FC = () => {
  const { AssistantMessage: AssistantMessageComponent = AssistantMessage } =
    useContext(ThreadComponentsContext);
  const role = useAuiState((s) => s.message.role);
  const isEditing = useAuiState((s) => s.message.composer.isEditing);

  if (isEditing) return <EditComposer />;
  if (role === "user") return <UserMessage />;
  return <AssistantMessageComponent />;
};

// App-owned: visibility follows this thread's native-bottom rule and the click
// resumes the same follow state the streaming logic uses (one scroll owner).
const ThreadScrollToBottom: FC<{ visible: boolean; onClick: () => void }> = ({ visible, onClick }) => {
  return (
    <TooltipIconButton
      tooltip="Scroll to bottom"
      variant="outline"
      disabled={!visible}
      onClick={onClick}
      className="aui-thread-scroll-to-bottom dark:border-border dark:bg-background dark:hover:bg-accent absolute -top-12 z-10 self-center rounded-full p-4 disabled:invisible"
    >
      <ArrowDownIcon />
    </TooltipIconButton>
  );
};

const ThreadWelcome: FC = () => {
  const { welcomeMessage } = useShinyConfig();
  return (
    <div className="aui-thread-welcome-root mb-6 flex flex-col items-center px-4 text-center">
      <h1 className="aui-thread-welcome-message-inner fade-in slide-in-from-bottom-1 animate-in fill-mode-both text-2xl font-semibold duration-200">
        {welcomeMessage || "How can I help you today?"}
      </h1>
    </div>
  );
};

const ThreadSuggestions: FC = () => {
  return (
    <div className="aui-thread-welcome-suggestions flex w-full flex-wrap items-center justify-center gap-2 px-4">
      <ThreadPrimitive.Suggestions>
        {() => <ThreadSuggestionItem />}
      </ThreadPrimitive.Suggestions>
    </div>
  );
};

// Plan 48B — 动态 follow-up 建议:读 thread.suggestions(由 on_done(suggestions=) 或
// :suggestions 频道设置),在最新回复下方渲染可点 chip(区别于欢迎屏 ThreadSuggestions)。
// 直接读 s.thread.suggestions(ThreadPrimitive.Suggestions 是空线程/欢迎专用)。点击用
// method="replace" + autoSend:把 composer 文本替换为 prompt 并立即发送。
const ThreadFollowupSuggestions: FC = () => {
  const suggestions = useAuiState((s) => s.thread.suggestions) as Array<{ prompt: string; text?: string }>;
  return (
    <AuiIf condition={(s) => !s.thread.isEmpty && !s.thread.isRunning && s.thread.suggestions.length > 0}>
      <div className="aui-thread-followup-suggestions flex w-full flex-wrap items-center justify-start gap-2 px-1">
        {suggestions.map((sg, idx) => (
          <ThreadPrimitive.Suggestion
            key={idx}
            prompt={sg.prompt}
            method="replace"
            autoSend
            className="aui-thread-followup-suggestion fade-in slide-in-from-bottom-1 animate-in fill-mode-both text-foreground hover:bg-muted border-border/60 h-auto rounded-full border px-3.5 py-1.5 text-sm font-normal whitespace-nowrap transition-colors duration-200"
          >
            {sg.text || sg.prompt}
          </ThreadPrimitive.Suggestion>
        ))}
      </div>
    </AuiIf>
  );
};

const ThreadSuggestionItem: FC = () => {
  return (
    <div className="aui-thread-welcome-suggestion-display fade-in slide-in-from-bottom-2 animate-in fill-mode-both duration-200">
      <SuggestionPrimitive.Trigger send asChild>
        <Button
          variant="ghost"
          className="aui-thread-welcome-suggestion text-foreground hover:bg-muted border-border/60 h-auto gap-1.5 rounded-full border px-3.5 py-1.5 text-sm font-normal whitespace-nowrap transition-colors"
        >
          <SuggestionPrimitive.Title className="aui-thread-welcome-suggestion-text-1" />
          <SuggestionPrimitive.Description className="aui-thread-welcome-suggestion-text-2 empty:hidden" />
        </Button>
      </SuggestionPrimitive.Trigger>
    </div>
  );
};

const IdeContextIndicator: FC = () => {
  const { ideContext, selectionVisible, setSelectionVisible } = useShinyConfig();
  const agentLabel = useAgentLabel();
  if (!ideContext?.relativePath && !ideContext?.activeFile) return null;
  const file = ideContext.relativePath ?? ideContext.activeFile;
  const hasLines = ideContext.hasSelection && ideContext.startLine != null;
  const lineText = hasLines
    ? ideContext.endLine && ideContext.endLine !== ideContext.startLine
      ? `lines ${ideContext.startLine}-${ideContext.endLine}`
      : `line ${ideContext.startLine}`
    : null;
  return (
    <div
      data-slot="aui_ide_context"
      data-context-file={file}
      data-selection-visible={selectionVisible ? "true" : "false"}
      className="aui-ide-context text-muted-foreground flex min-w-0 items-center gap-1.5 px-2 text-xs"
    >
      <FileTextIcon className="size-3.5 shrink-0" />
      <span className={cn("truncate", !selectionVisible && "line-through opacity-60")}>{file}</span>
      {lineText && <span className={cn("shrink-0", !selectionVisible && "line-through opacity-60")}>· {lineText}</span>}
      <button
        type="button"
        data-slot="aui_selection_visibility"
        aria-label={selectionVisible ? `Hide this file from ${agentLabel}` : `Send this file to ${agentLabel}`}
        title={selectionVisible ? `Hide this file from ${agentLabel}` : `Send this file to ${agentLabel}`}
        onClick={() => setSelectionVisible(!selectionVisible)}
        className="hover:bg-accent ml-auto flex shrink-0 items-center gap-1 rounded px-1.5 py-0.5"
      >
        {selectionVisible ? <EyeIcon className="size-3.5" /> : <EyeOffIcon className="size-3.5" />}
        <span>{selectionVisible ? (ideContext.hasSelection ? "Context included" : "File included") : "Hidden"}</span>
      </button>
    </div>
  );
};

const Composer: FC = () => {
  const { refreshIdeContext, prewarmComposer, composerDensity, blockingAction, backgroundActivity } = useShinyConfig();
  const aui = useAui();
  const cancel = useCallback(() => aui.composer.cancel(), [aui]);
  return (
    <StopConfirmProvider cancel={cancel} getActivity={backgroundActivity}>
    <ComposerPrimitive.Root className="aui-composer-root relative flex w-full flex-col">
      <ShinyAgentProgress />
      <ComposerPrimitive.AttachmentDropzone asChild>
        <div
          data-slot="aui_composer-shell"
          // 0.5.9.9015: a click or keystroke (not autofocus) prewarms a history conversation.
          onPointerDownCapture={prewarmComposer}
          onKeyDownCapture={prewarmComposer}
          data-density={composerDensity ?? "comfortable"}
          data-blocked={blockingAction ? "true" : "false"}
          className="border-border/60 data-[dragging=true]:border-ring focus-within:border-border dark:border-muted-foreground/15 dark:focus-within:border-muted-foreground/30 flex w-full flex-col gap-2 rounded-(--composer-radius) border bg-(--composer-bg) p-(--composer-padding) shadow-[0_4px_16px_-8px_rgba(0,0,0,0.08),0_1px_2px_rgba(0,0,0,0.04)] transition-[border-color,box-shadow] focus-within:shadow-[0_6px_24px_-8px_rgba(0,0,0,0.12),0_1px_2px_rgba(0,0,0,0.05)] data-[density=compact]:gap-1 data-[density=compact]:[&_.aui-composer-input]:py-0 data-[dragging=true]:border-dashed data-[dragging=true]:bg-[color-mix(in_oklab,var(--color-accent)_50%,var(--color-background))] dark:shadow-none"
        >
          <ComposerQuotePreview />
          <ComposerAttachments />
          <IdeContextIndicator />
          <ShinyComposerInput onFocus={refreshIdeContext} />
          <ComposerAction />
        </div>
      </ComposerPrimitive.AttachmentDropzone>
    </ComposerPrimitive.Root>
    </StopConfirmProvider>
  );
};

// Per-thread connection / scheduler indicator.
const ShinyWarmingIndicator: FC = () => {
  const { warming, warmingResuming, warmingLabel, runPhase, runStage, runQueuePosition, cancelRun } = useShinyConfig();
  const agentLabel = useAgentLabel();
  const waiting = runPhase === "queued";
  const active = waiting || runPhase === "connecting" || (runPhase === "running" && Boolean(runStage));
  if (!warming && !active) return null;
  const ordinal = (value: number) => {
    const mod100 = value % 100;
    if (mod100 >= 11 && mod100 <= 13) return `${value}th`;
    return `${value}${value % 10 === 1 ? "st" : value % 10 === 2 ? "nd" : value % 10 === 3 ? "rd" : "th"}`;
  };
  const stageLabels: Record<string, string> = {
    submitting: "Preparing request…",
    "model-switch": "Applying model…",
    "cold-connect": warmingResuming ? "Resuming session…" : `Starting ${agentLabel}…`,
    "consumer-acquire": "Waiting for conversation stream…",
    sending: "Sending request…",
    "awaiting-model": `Waiting for ${agentLabel}…`,
    streaming: "Generating…",
    finalizing: "Finalizing…",
  };
  const label = warming
    ? (warmingLabel || (runStage ? stageLabels[runStage] : undefined) || (warmingResuming ? "Resuming session…" : "Starting…"))
    : waiting
      ? (runQueuePosition ? `${ordinal(runQueuePosition)} in queue…` : "Waiting for an available run slot…")
      : stageLabels[runStage ?? ""] || "Sending request…";
  return (
    <div
      data-slot="aui_warming"
      data-run-phase={runPhase}
      data-run-stage={runStage}
      data-queue-position={runQueuePosition}
      data-resuming={warmingResuming ? "true" : "false"}
      className="aui-warming-indicator flex items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm text-muted-foreground"
    >
      <span className={cn(
        "inline-block size-3 shrink-0 rounded-full border-2 border-primary",
        waiting ? "border-dotted" : "animate-spin border-t-transparent",
      )} />
      <span>{label}</span>
      {(waiting || runPhase === "connecting") && cancelRun && (
        <button
          type="button"
          data-slot="aui_run_cancel"
          className="ms-auto rounded px-1.5 py-0.5 text-xs text-foreground hover:bg-muted"
          onClick={cancelRun}
        >
          Cancel
        </button>
      )}
    </div>
  );
};

const ShinyClaudeKiroNotice: FC = () => {
  const { claudeKiro } = useShinyConfig();
  if (!claudeKiro) return null;
  return <ClaudeKiroNotice state={claudeKiro.state} act={claudeKiro.act} />;
};

export function serviceStatusLabel(state: CopilotServiceState): string {
  const name = state.label ?? "copilot-api";
  const labels = {
    disabled: `${name} auto-start is disabled`,
    checking: `Checking ${name}…`,
    starting: `Starting ${name}…`,
    ready: `${name} is ready`,
    failed: `${name} is not ready`,
  } as const;
  return labels[state.status];
}

export const ShinyServiceStatus: FC = () => {
  const {
    serviceState, pendingServiceSubmissions, retryService,
    cancelPendingServiceSubmissions, claudeKiro,
  } = useShinyConfig();
  if (!serviceState || serviceState.status === "ready") return null;
  const title = serviceStatusLabel(serviceState);
  const busy = serviceState.status === "checking" || serviceState.status === "starting";
  return (
    <div
      data-slot="aui_service_status"
      data-status={serviceState.status}
      role="status"
      aria-live="polite"
      className="aui-service-status flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm"
    >
      {busy ? (
        <span className="inline-block size-3 shrink-0 animate-spin rounded-full border-2 border-primary border-t-transparent" />
      ) : (
        <span aria-hidden="true">{serviceState.status === "failed" ? "⚠" : "○"}</span>
      )}
      <span className="aui-notice-text">
        <span className="font-medium">{title}</span>
        {serviceState.message && serviceState.message !== title ? (
          <span className="text-muted-foreground ms-2">{serviceState.message}</span>
        ) : null}
        {(pendingServiceSubmissions ?? 0) > 0 ? (
          <span data-slot="aui_service_pending" className="text-muted-foreground ms-2">
            · {pendingServiceSubmissions} submission{pendingServiceSubmissions === 1 ? "" : "s"} waiting
          </span>
        ) : null}
      </span>
      {serviceState.status === "failed" && serviceState.label === "Kiro proxy" && claudeKiro ? (
        <button
          type="button"
          data-slot="aui_service_open_setup"
          onClick={() => openClaudeKiroInstaller(claudeKiro.act)}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          Open setup
        </button>
      ) : null}
      {serviceState.status === "failed" && retryService ? (
        <button
          type="button"
          onClick={retryService}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          Retry
        </button>
      ) : null}
      {(pendingServiceSubmissions ?? 0) > 0 && cancelPendingServiceSubmissions ? (
        <button
          type="button"
          onClick={() => cancelPendingServiceSubmissions()}
          className="rounded px-2 py-0.5 text-xs text-destructive hover:bg-destructive/10"
        >
          Cancel waiting
        </button>
      ) : null}
    </div>
  );
};

const ShinyServiceReadyLine: FC = () => {
  const {
    serviceState, pendingServiceSubmissions, cancelPendingServiceSubmissions,
  } = useShinyConfig();
  if (serviceState?.status !== "ready") return null;
  return (
    <div
      data-slot="aui_service_status"
      data-status="ready"
      data-compact="true"
      role="status"
      aria-live="polite"
      className="aui-service-ready flex shrink-0 items-center gap-1.5 whitespace-nowrap py-0.5 text-[11px] text-green-700 dark:text-green-400"
    >
      <span data-slot="aui_service_ready_icon" className="shrink-0 font-bold text-green-600 dark:text-green-400" aria-hidden="true">✓</span>
      <span className="font-medium">{serviceStatusLabel(serviceState)}</span>
      {(pendingServiceSubmissions ?? 0) > 0 ? (
        <span data-slot="aui_service_pending" className="text-muted-foreground">
          · {pendingServiceSubmissions} submission{pendingServiceSubmissions === 1 ? "" : "s"} waiting
        </span>
      ) : null}
      {(pendingServiceSubmissions ?? 0) > 0 && cancelPendingServiceSubmissions ? (
        <button
          type="button"
          onClick={() => cancelPendingServiceSubmissions()}
          className="ms-auto rounded px-1.5 py-0.5 text-destructive hover:bg-destructive/10"
        >
          Cancel waiting
        </button>
      ) : null}
    </div>
  );
};

const ShinyChecklistPanel: FC = () => {
  const { checklist, dismissChecklist } = useShinyConfig();
  const agentLabel = useAgentLabel();
  const [collapsed, setCollapsed] = useState(false);
  const [showAll, setShowAll] = useState(false);
  const allItems = checklist?.items ?? checklist?.visibleItems ?? [];
  const taskIdentity = allItems.map((item) => item.id).join("\u001f");

  // New task identities should be visible, while status-only revisions must not
  // repeatedly override a user's explicit collapse/show-all choice.
  useEffect(() => {
    setCollapsed(false);
    setShowAll(false);
  }, [checklist?.threadId, taskIdentity]);

  if (!checklist || allItems.length === 0) return null;
  const shownItems = showAll ? allItems : checklist.visibleItems;
  return (
    <div
      data-slot="aui_claude_checklist"
      data-checklist-revision={checklist.revision}
      data-all-completed={checklist.allCompleted ? "true" : "false"}
      data-collapsed={collapsed ? "true" : "false"}
      className="aui-claude-checklist overflow-hidden rounded-lg border border-border bg-background/95 text-sm shadow-sm"
    >
      <div className={`flex items-center gap-2 px-3 py-2 text-xs font-semibold ${collapsed ? "" : "border-b"}`}>
        <button
          type="button"
          aria-label={collapsed ? "Expand checklist" : "Collapse checklist"}
          aria-expanded={!collapsed}
          title={collapsed ? "Expand checklist" : "Collapse checklist"}
          onClick={() => setCollapsed((value) => !value)}
          className="hover:bg-accent inline-flex min-w-0 items-center gap-1.5 rounded px-1 py-0.5 text-start"
        >
          <span aria-hidden="true" className="text-muted-foreground w-3">
            {collapsed ? "\u25B8" : "\u25BE"}
          </span>
          <span>{agentLabel} checklist</span>
          <span className="text-muted-foreground font-normal">({allItems.length})</span>
        </button>
        {dismissChecklist ? (
          <button
            type="button"
            aria-label="Close checklist"
            title="Close checklist"
            onClick={() => dismissChecklist(checklist.threadId, checklist.revision)}
            className="text-muted-foreground hover:bg-accent hover:text-foreground ms-auto inline-flex size-5 items-center justify-center rounded"
          >
            <span aria-hidden="true">×</span>
          </button>
        ) : null}
      </div>
      {!collapsed && (
        <div
          data-slot="aui_checklist_body"
          className="max-h-[min(9rem,28vh)] overflow-y-auto px-3 py-2"
        >
          <ul className="flex flex-col gap-1">
            {shownItems.map((item) => {
              const status = String(item.status).trim().toLowerCase();
              const complete = ["completed", "complete", "done"].includes(status);
              const running = ["in_progress", "in-progress", "in progress", "running"].includes(status);
              return (
                <li key={item.id} data-checklist-status={item.status} className="flex items-start gap-2 text-xs">
                  <span className={complete ? "text-green-600" : running ? "text-blue-600" : "text-muted-foreground"}>
                    {complete ? "✓" : running ? "◐" : "○"}
                  </span>
                  <span className={complete ? "text-muted-foreground line-through" : ""}>
                    {running && item.activeForm ? item.activeForm : item.content}
                  </span>
                </li>
              );
            })}
          </ul>
          {checklist.overflowCount > 0 ? (
            <button
              type="button"
              data-slot="aui_checklist_overflow"
              aria-label={showAll
                ? "Show fewer checklist items"
                : `Show ${checklist.overflowCount} more checklist items`}
              aria-expanded={showAll}
              onClick={() => setShowAll((value) => !value)}
              className="text-muted-foreground hover:text-foreground hover:bg-accent mt-1 rounded px-1 py-0.5 text-[11px]"
            >
              {showAll ? "Show less" : `+${checklist.overflowCount} more`}
            </button>
          ) : null}
        </div>
      )}
    </div>
  );
};

export const ShinyStatusPanels: FC = () => {
  // Plan 191: background tasks moved to the activity bar under the composer.
  const { rateLimit, statusText } = useShinyConfig();
  const hasAny = rateLimit || statusText;
  if (!hasAny) return null;
  return (
    <div className="aui-sdk-panels flex flex-col gap-2">
      {rateLimit && (
        <div
          className="aui-rate-limit-banner flex items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-800 dark:border-amber-700 dark:bg-amber-950/40 dark:text-amber-200"
          data-slot="aui_rate_limit"
        >
          <span>⚠️ Rate limited{rateLimit.type ? ` (${rateLimit.type})` : ""}</span>
          {typeof rateLimit.utilization === "number" && <span>· {Math.round(rateLimit.utilization)}% used</span>}
          {rateLimit.resetsAt && <span>· resets {rateLimit.resetsAt}</span>}
        </div>
      )}
      {statusText && (
        <div
          className="aui-status-line flex items-center gap-2 px-1 text-xs text-muted-foreground"
          data-slot="aui_status_line"
        >
          <span className="inline-block h-2 w-2 animate-pulse rounded-full bg-primary" />
          <span>{statusText}</span>
        </div>
      )}
    </div>
  );
};

const ShinyUsageFooter: FC = () => {
  const { usage } = useShinyConfig();
  if (!usage || (usage.costUsd == null && usage.tokens == null)) return null;
  const parts: string[] = [];
  if (usage.costUsd != null) parts.push(`$${usage.costUsd.toFixed(4)}`);
  if (usage.tokens != null) parts.push(`${usage.tokens.toLocaleString()} tokens`);
  if (usage.turns != null) parts.push(`${usage.turns} turn${usage.turns === 1 ? "" : "s"}`);
  if (usage.durationMs != null) parts.push(`${(usage.durationMs / 1000).toFixed(1)}s`);
  return (
    <div
      className="aui-usage-footer ms-auto flex min-w-0 shrink items-center justify-end gap-2 whitespace-nowrap text-xs text-muted-foreground"
      data-slot="aui_usage_footer"
      data-cost-usd={usage.costUsd ?? ""}
    >
      <span className="truncate" title={parts.join(" · ")}>{parts.join(" · ")}</span>
    </div>
  );
};

const ShinyGitBranchFooter: FC = () => {
  const { gitBranch } = useShinyConfig();
  if (!gitBranch) return null;
  return (
    <div
      className="aui-git-branch flex min-w-0 items-center gap-1.5 text-xs font-medium text-muted-foreground"
      data-slot="aui_git_branch"
      title={`Git branch: ${gitBranch}`}
    >
      <GitBranchIcon className="size-3.5 shrink-0" aria-hidden="true" />
      <span className="truncate">{gitBranch}</span>
    </div>
  );
};

// Plan 192: the absolute project path, so the user always knows where the
// agent works. The folder name stays visible; the parent path is truncated.
// Hover shows the full path, click copies it.
export const ProjectPathFooter: FC<{ path?: string }> = ({ path }) => {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return undefined;
    const timer = window.setTimeout(() => setCopied(false), 1500);
    return () => window.clearTimeout(timer);
  }, [copied]);
  if (!path) return null;
  const trimmed = path.length > 1 ? path.replace(/[\\/]+$/, "") : path;
  const cut = Math.max(trimmed.lastIndexOf("/"), trimmed.lastIndexOf("\\"));
  const parent = cut >= 0 ? trimmed.slice(0, cut + 1) : "";
  const name = cut >= 0 ? trimmed.slice(cut + 1) : trimmed;
  return (
    <button
      type="button"
      className="aui-project-path flex min-w-0 items-center gap-1.5 text-xs font-medium text-emerald-700 hover:text-emerald-800 dark:text-emerald-400 dark:hover:text-emerald-300"
      data-slot="aui_project_path"
      data-path={trimmed}
      title={`${trimmed}\nClick to copy`}
      aria-label={`Project folder ${trimmed}. Click to copy the path.`}
      onClick={() => {
        const done = () => setCopied(true);
        try {
          void navigator.clipboard?.writeText(trimmed).then(done, done);
        } catch {
          done();
        }
      }}
    >
      <FolderIcon className="size-3.5 shrink-0" aria-hidden="true" />
      {copied ? (
        <span data-slot="aui_project_path_copied">Copied</span>
      ) : (
        <span className="flex min-w-0" data-slot="aui_project_path_text">
          {/* The parent path gives way first; the folder name truncates only
              once the parent is gone, so it never spills over the entries
              on the right (0.5.8.9022). */}
          <span className="min-w-0 truncate" dir="ltr">{parent}</span>
          <span className="max-w-full shrink-0 truncate">{name}</span>
        </span>
      )}
    </button>
  );
};

const ShinyProjectPathFooter: FC = () => {
  const { currentProject } = useShinyConfig();
  return <ProjectPathFooter path={currentProject} />;
};

const ShinyArtifactsStatus: FC = () => {
  const { artifactCount } = useShinyConfig();
  const inspector = useInspector();
  if (!inspector || !artifactCount) return null;
  return <ArtifactsStatusEntry count={artifactCount} onOpen={() => inspector.openTab("artifacts")} />;
};

const ShinyComposerMetaFooter: FC = () => {
  const { serviceState, usage, gitBranch, currentProject, mcp, artifactCount } = useShinyConfig();
  const showsReady = serviceState?.status === "ready";
  const showsUsage = Boolean(usage && (usage.costUsd != null || usage.tokens != null));
  if (!showsReady && !showsUsage && !gitBranch && !currentProject && !mcp && !artifactCount) return null;
  return (
    <div
      data-slot="aui_composer_meta_footer"
      data-layout="inline"
      className="flex min-h-5 items-center justify-between gap-x-3 gap-y-0.5 px-1 @max-[360px]:flex-wrap"
    >
      {/* Location shrinks (path truncates); the status entries keep their
          width and wrap to a second line on very narrow panes. */}
      <div className="flex min-w-[min(6rem,40%)] shrink items-center gap-3" data-slot="aui_composer_meta_location">
        <ShinyProjectPathFooter />
        <ShinyGitBranchFooter />
      </div>
      <ShinyServiceReadyLine />
      <div className="ms-auto flex min-w-0 shrink-[0.25] items-center gap-2 @max-[360px]:shrink" data-slot="aui_composer_meta_status">
        <ShinyArtifactsStatus />
        <ShinyMcpStatus />
        <ShinyUsageFooter />
      </div>
    </div>
  );
};

const ComposerQueue: FC = () => {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const aui = useAui() as any;
  const { onEnqueue } = useShinyConfig();
  return (
    <TooltipIconButton
      tooltip="Queue message (send after current reply)"
      side="bottom"
      type="button"
      variant="ghost"
      size="icon"
      className="aui-composer-queue-btn size-7 rounded-full"
      aria-label="Queue message"
      onClick={() => {
        const t = (aui.composer.getState().text as string) ?? "";
        if (t.trim()) {
          onEnqueue(t);
          aui.composer.setText("");
        }
      }}
    >
      <ClockIcon className="size-4" />
    </TooltipIconButton>
  );
};

// 消息时间戳(从 message id 尾部 epoch 解析),gated by config.show_timestamps
const ShinyTimestamp: FC = () => {
  const { showTimestamps } = useShinyConfig();
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const id = useAuiState((s: any) => s.message?.id as string | undefined);
  if (!showTimestamps) return null;
  const t = formatMessageTime(id);
  if (!t) return null;
  return (
    <span className="aui-message-timestamp text-muted-foreground px-1 text-[10px]" data-timestamp={t}>
      {t}
    </span>
  );
};

const ComposerSendGroup: FC = () => {
  const { blockingAction } = useShinyConfig();
  const stopGate = useContext(StopConfirmContext);
  if (blockingAction?.kind === "compact") {
    return (
      <div className="flex items-center gap-1.5">
        <Button
          type="button"
          variant="default"
          size="icon"
          disabled
          className="aui-composer-compact-blocked size-7 rounded-full"
          aria-label="Compacting conversation"
          title="Compacting conversation"
        >
          <RefreshCwIcon className="size-3.5 animate-spin" />
        </Button>
      </div>
    );
  }
  return (
    <div className="flex items-center gap-1.5">
      <AuiIf condition={(s) => s.thread.capabilities.dictation}>
        <AuiIf condition={(s) => s.composer.dictation == null}>
          <ComposerPrimitive.Dictate asChild>
            <TooltipIconButton
              tooltip="Voice input"
              side="bottom"
              type="button"
              variant="ghost"
              size="icon"
              className="aui-composer-dictate size-7 rounded-full"
              aria-label="Start voice input"
            >
              <MicIcon className="aui-composer-dictate-icon size-4" />
            </TooltipIconButton>
          </ComposerPrimitive.Dictate>
        </AuiIf>
        <AuiIf condition={(s) => s.composer.dictation != null}>
          <ComposerPrimitive.StopDictation asChild>
            <TooltipIconButton
              tooltip="Stop dictation"
              side="bottom"
              type="button"
              variant="ghost"
              size="icon"
              className="aui-composer-stop-dictation text-destructive size-7 rounded-full"
              aria-label="Stop voice input"
            >
              <SquareIcon className="aui-composer-stop-dictation-icon size-3.5 animate-pulse fill-current" />
            </TooltipIconButton>
          </ComposerPrimitive.StopDictation>
        </AuiIf>
      </AuiIf>
      <AuiIf condition={(s) => !s.thread.isRunning}>
        <ComposerPrimitive.Send asChild>
          <TooltipIconButton
            tooltip="Send message"
            side="bottom"
            type="button"
            variant="default"
            size="icon"
            className="aui-composer-send size-7 rounded-full"
            aria-label="Send message"
          >
            <ArrowUpIcon className="aui-composer-send-icon size-4.5" />
          </TooltipIconButton>
        </ComposerPrimitive.Send>
      </AuiIf>
      <AuiIf condition={(s) => s.thread.isRunning}>
        <ComposerQueue />
        <ComposerPrimitive.Cancel
          asChild
          onClick={(event) => {
            // 0.5.8.9057: ask first when Stop would also end background agents.
            // The dialog's outside-press listener is added while this click still
            // bubbles; stopping it here keeps the click from closing the dialog at once.
            if (stopGate?.confirmStop()) {
              event.preventDefault();
              event.stopPropagation();
            }
          }}
        >
          <Button
            type="button"
            variant="default"
            size="icon"
            className="aui-composer-cancel size-7 rounded-full"
            aria-label="Stop generating"
          >
            <SquareIcon className="aui-composer-cancel-icon size-3.5 fill-current" />
          </Button>
        </ComposerPrimitive.Cancel>
      </AuiIf>
    </div>
  );
};

// 0.5.8.9021: one context entry. Backends with the structured context view (Claude)
// get the ring with the quick popover and drawer link; others keep the usage ring.
const ShinyComposerContext: FC = () => {
  const { contextView } = useShinyConfig();
  return contextView ? <ShinyContextEntry /> : <ShinyContextDisplay />;
};

const ComposerAction: FC = () => {
  return (
    // OPT-020 (Plan 186): at narrow widths (RStudio Viewer ~420 px with the sidebar open)
    // the controls wrap instead of overlapping. The control group is `display: contents`
    // so every control wraps individually and the send group (ml-auto) stays right-aligned
    // at the end of the last row. Nothing wraps at normal widths, so spacing is unchanged.
    <div className="aui-composer-action-wrapper relative flex flex-wrap items-center gap-x-1.5 gap-y-1">
      <div className="aui-composer-action-controls contents">
        <ComposerAddAttachment />
        <PermissionModeControl compact />
        <ModelPickerDialog />
        <ShinyComposerContext />
      </div>
      <div className="aui-composer-action-send ml-auto shrink-0">
        <ComposerSendGroup />
      </div>
    </div>
  );
};

const MessageError: FC = () => {
  return (
    <MessagePrimitive.Error>
      <ErrorPrimitive.Root className="aui-message-error-root border-destructive bg-destructive/10 text-destructive dark:bg-destructive/5 mt-2 rounded-md border p-3 text-sm dark:text-red-200">
        <ErrorPrimitive.Message className="aui-message-error-message line-clamp-2" />
      </ErrorPrimitive.Root>
    </MessagePrimitive.Error>
  );
};

const BASE_GROUP_BY = groupPartByType({
  reasoning: ["group-chainOfThought", "group-reasoning"],
  "tool-call:present": [],
  "tool-call": ["group-chainOfThought", "group-tool"],
  "standalone-tool-call": [],
});

/**
 * Plan 205: inside a tool group, consecutive calls of the same tool (same parent)
 * form a `group-run:<tool>::<parent>` group, rendered by ToolRun as one row.
 */
function useToolRunGroupBy() {
  const parts = useAuiState((s) => s.message.parts);
  return useMemo(() => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const keys = toolRunKeys(parts as any);
    const byPart = new Map<unknown, string>();
    parts.forEach((p, i) => { const k = keys[i]; if (k) byPart.set(p, k); });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const fn = ((part: any, context: any) => {
      const path = BASE_GROUP_BY(part, context) ?? [];
      const key = byPart.get(part);
      return key && path.length === 2 && path[1] === "group-tool" ? [...path, key] : path;
    }) as typeof BASE_GROUP_BY;
    return fn;
  }, [parts]);
}

const AssistantMessage: FC = () => {
  const {
    ToolFallback: ToolFallbackComponent = ToolFallback,
    ToolGroup,
    ReasoningGroup,
  } = useContext(ThreadComponentsContext);
  const toolRunGroupBy = useToolRunGroupBy();
  // Plan 205: runs of the same tool across single-tool messages.
  const runKey = useAuiState((s) => messageRunKey(
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    s.thread.messages as any, s.message.id,
  ));
  const runInfo = useMemo(() => (runKey ? JSON.parse(runKey) as RunInfo : null), [runKey]);
  const runOpen = useRunOpen(runInfo?.run);
  // 0.5.8.9003 / 0.5.8.9020: the turn's last row lists the files the turn changed
  // (its Edit/Write calls, its agents' and, after a git check, its commands').
  const turnSummary = useAuiState((s) => turnSummaryFor(
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    s.thread.messages as any, s.message.id, s.thread.isRunning,
  ));
  const isTurnEnd = useAuiState((s) => turnSummary?.endId === s.message.id);
  const turnFiles = useTurnFiles(turnSummary);
  const turnRefs = useMemo(
    () => (turnSummary ? { rows: turnFiles.rows, project: turnFiles.project } : null),
    [turnSummary, turnFiles.rows, turnFiles.project],
  );
  const {
    assistantTextSize = "medium",
    currentThreadId,
    dispatchA2uiAction,
  } = useShinyConfig();
  const hasActionableText = useAuiState((s) =>
    s.message.content.some(
      (part) => part.type === "text" && part.text.trim().length > 0,
    ),
  );
  // Plan 172: inside the message list only a turn's last row owns the footer, open on the
  // last turn and on hover/focus of an earlier turn. Outside the list keep the text-only footer.
  const footerState = useMessageFooterState();
  // 0.5.8.9006: a hover-only footer floats in the row gap (reserved by the list), so
  // showing or hiding it never changes the row's height.
  const footerOverlay = useMessageFooterOverlay();
  const showFooter = footerState === null ? hasActionableText : footerState === "open";

  // reserves space for action bar and compensates with `-mb` for consistent msg spacing
  // keeps hovered action bar from shifting layout (autohide doesn't support absolute positioning well)
  // for pt-[n] use -mb-[n + 6] & min-h-[n + 6] to preserve compensation
  const ACTION_BAR_PT = "pt-1.5";
  // Keep the action bar inside the contained root's paint box, then cancel its reserved space in flow.
  const ACTION_BAR_HEIGHT = `min-h-7.5 ${ACTION_BAR_PT}`;

  const renderCanonicalA2ui = (candidate: unknown): ReactNode | undefined => {
    const classification = classifyCanonicalPart(candidate);
    if (classification === "legacy") return undefined;
    const canonical = normalizeCanonicalA2uiPart(candidate);
    if (classification !== "valid" || !canonical) {
      return (
        <span data-slot="aui_a2ui_invalid" role="alert" className="text-destructive text-sm">
          Invalid A2UI surface
        </span>
      );
    }
    const marker = canonical.a2ui;
    const surface = (
      <div
        data-slot="aui_a2ui_surface"
        data-surface-id={marker.surfaceId}
        data-surface-epoch={marker.epoch}
        data-surface-revision={marker.revision}
      >
        <A2uiRuntimeView
          spec={canonical.spec}
          surfaceId={marker.surfaceId}
          operations={marker.snapshot}
          dispatch={dispatchA2uiAction && currentThreadId
            ? (action) => dispatchA2uiAction(currentThreadId, canonical, action)
            : undefined}
        />
      </div>
    );
    // 0.5.9.9006: an AskUserForm card that shows the answers itself hides the
    // read-only summary surface of the same form (the pending form stays).
    const summary = askFormSummaryInfo(marker.surfaceId, marker.snapshot);
    return summary ? <AskFormSummaryGate info={summary}>{surface}</AskFormSummaryGate> : surface;
  };

  return (
    <MessagePrimitive.Root
      data-slot="aui_assistant-message-root"
      data-role="assistant"
      data-tool-run={runInfo?.run}
      data-tool-run-role={runInfo?.role}
      data-tool-run-open={runInfo ? (runOpen ? "true" : "false") : undefined}
      className={cn(
        "fade-in slide-in-from-bottom-1 animate-in relative duration-150",
        showFooter && !footerOverlay && "-mb-7.5 pb-7.5",
      )}
    >
      <div
        data-slot="aui_assistant-message-content"
        data-assistant-text-size={assistantTextSize}
        className="text-foreground px-2 leading-relaxed wrap-break-word"
      >
        {runInfo?.role === "head" && (
          <ToolRunHeader
            name={runInfo.name}
            count={runInfo.count}
            running={runInfo.running}
            failed={runInfo.failed}
            results={runInfo.results}
            duration={runInfo.duration}
            open={runOpen}
            onToggle={() => setRunOpen(runInfo.run, !runOpen)}
            runId={runInfo.run}
            depth={runInfo.depth}
          />
        )}
        <TurnRefsContext.Provider value={turnRefs}>
        <MessagePrimitive.GroupedParts groupBy={toolRunGroupBy}>
          {({ part, children }) => {
            if (typeof part.type === "string" && part.type.startsWith("group-run:")) {
              return <ToolRun group={part as unknown as { indices: readonly number[] }}>{children}</ToolRun>;
            }
            switch (part.type) {
              case "group-chainOfThought":
                return <div data-slot="aui_chain-of-thought">{children}</div>;
              case "group-tool":
                if (ToolGroup) {
                  return <ToolGroup group={part}>{children}</ToolGroup>;
                }
                return (
                  <ToolGroupRoot variant="ghost">
                    <ToolGroupTrigger
                      count={part.indices.length}
                      active={part.status.type === "running"}
                    />
                    <ToolGroupContent>{children}</ToolGroupContent>
                  </ToolGroupRoot>
                );
              case "group-reasoning": {
                if (ReasoningGroup) {
                  return (
                    <ReasoningGroup group={part}>{children}</ReasoningGroup>
                  );
                }
                const running = part.status.type === "running";
                return (
                  <ReasoningRoot streaming={running}>
                    <ReasoningTrigger active={running} />
                    <ReasoningContent aria-busy={running}>
                      <ReasoningText>{children}</ReasoningText>
                    </ReasoningContent>
                  </ReasoningRoot>
                );
              }
              case "text":
                return (
                  <div
                    data-slot="aui_assistant-text"
                    data-text-size={assistantTextSize}
                    className="[&_.aui-md-h1]:text-[1.25em] [&_.aui-md-h2]:text-[1.125em] [&_.aui-md-h3]:text-[1em] [&_.aui-md-h4]:text-[1em] [&_.aui-md-h5]:text-[0.875em] [&_.aui-md-h6]:text-[0.875em]"
                  >
                    <MarkdownText />
                  </div>
                );
              case "reasoning":
                return <Reasoning {...part} />;
              case "tool-call": {
                const a2ui = renderCanonicalA2ui(part);
                return a2ui ?? part.toolUI ?? renderToolPart(part, ToolFallbackComponent);
              }
              case "data":
                // Plan 47 A0 — R-driven Data UI: look up our own component table by
                // the data-event name (NOT part.dataRendererUI, which needs an unwired scope).
                return renderDataPart(part as unknown as { name?: string; data?: unknown });
              case "generative-ui": {
                const a2ui = renderCanonicalA2ui(part);
                if (a2ui) return a2ui;
                // Legacy one-shot Generative UI keeps its original allowlist.
                return (
                  <MessagePrimitive.GenerativeUI
                    components={shinyAllowlist as never}
                    Fallback={GenerativeUiFallback}
                  />
                );
              }
              case "indicator":
                return (
                  <span
                    data-slot="aui_assistant-message-indicator"
                    className="animate-pulse font-sans"
                    aria-label="Assistant is working"
                  >
                    {"●"}
                  </span>
                );
              case "source": {
                // eslint-disable-next-line @typescript-eslint/no-explicit-any
                const p = part as any;
                const href = p.url ? shinySafeUrl(p.url) : null;
                const label = p.title || p.url || "source";
                return (
                  <span className="aui-source-cite bg-muted text-muted-foreground me-1 mb-1 inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-xs" data-source-url={p.url ?? ""}>
                    {href ? <a href={href} target="_blank" rel="noopener noreferrer" className="text-inherit no-underline">{label}</a> : <span>{label}</span>}
                  </span>
                );
              }
              case "image":
                // eslint-disable-next-line @typescript-eslint/no-explicit-any
                return <img src={(part as any).image} alt="assistant image" className="aui-message-image my-1 max-w-full rounded-lg border" />;
              default:
                return null;
            }
          }}
        </MessagePrimitive.GroupedParts>
        </TurnRefsContext.Provider>
        <MessageError />
        {isTurnEnd && <TurnFilesCard summary={turnSummary} />}
      </div>

      {showFooter && (
        <div
          data-slot="aui_assistant-message-footer"
          data-footer-overlay={footerOverlay ? "true" : undefined}
          className={cn(
            "ms-2 flex items-center",
            ACTION_BAR_HEIGHT,
            footerOverlay && "absolute start-0 top-full z-10",
          )}
        >
          <BranchPicker />
          <AssistantActionBar
            copy={hasActionableText}
            autohide={footerState === null ? "not-last" : "never"}
          />
          {hasActionableText && <ShinyTimestamp />}
        </div>
      )}
    </MessagePrimitive.Root>
  );
};

const AssistantActionBar: FC<{
  /** A tool-only turn end has nothing to copy or export (Plan 172). */
  copy?: boolean;
  autohide?: "not-last" | "never";
}> = ({ copy = true, autohide = "not-last" }) => {
  return (
    <ActionBarPrimitive.Root
      hideWhenRunning
      autohide={autohide}
      className="aui-assistant-action-bar-root text-muted-foreground animate-in fade-in col-start-3 row-start-2 -ms-1 flex gap-1 duration-200"
    >
      {copy && <ActionBarPrimitive.Copy asChild>
        <TooltipIconButton tooltip="Copy">
          <AuiIf condition={(s) => s.message.isCopied}>
            <CheckIcon className="animate-in zoom-in-50 fade-in duration-200 ease-out" />
          </AuiIf>
          <AuiIf condition={(s) => !s.message.isCopied}>
            <CopyIcon className="animate-in zoom-in-75 fade-in duration-150" />
          </AuiIf>
        </TooltipIconButton>
      </ActionBarPrimitive.Copy>}
      <ActionBarPrimitive.Reload asChild>
        <TooltipIconButton tooltip="Refresh">
          <RefreshCwIcon />
        </TooltipIconButton>
      </ActionBarPrimitive.Reload>
      <AuiIf condition={(s) => s.thread.capabilities.feedback}>
        <ActionBarPrimitive.FeedbackPositive asChild>
          <TooltipIconButton
            tooltip="Good response"
            className="aui-feedback-positive data-[submitted]:text-green-600"
          >
            <ThumbsUpIcon />
          </TooltipIconButton>
        </ActionBarPrimitive.FeedbackPositive>
      </AuiIf>
      <AuiIf condition={(s) => s.thread.capabilities.feedback}>
        <ActionBarPrimitive.FeedbackNegative asChild>
          <TooltipIconButton
            tooltip="Bad response"
            className="aui-feedback-negative data-[submitted]:text-red-600"
          >
            <ThumbsDownIcon />
          </TooltipIconButton>
        </ActionBarPrimitive.FeedbackNegative>
      </AuiIf>
      {copy && <ActionBarMorePrimitive.Root>
        <ActionBarMorePrimitive.Trigger asChild>
          <TooltipIconButton
            tooltip="More"
            className="data-[state=open]:bg-accent"
          >
            <MoreHorizontalIcon />
          </TooltipIconButton>
        </ActionBarMorePrimitive.Trigger>
        <ActionBarMorePrimitive.Content
          side="bottom"
          align="start"
          sideOffset={6}
          className="aui-action-bar-more-content bg-popover/95 text-popover-foreground data-[state=open]:fade-in-0 data-[state=open]:zoom-in-95 data-[state=open]:animate-in data-[state=closed]:fade-out-0 data-[state=closed]:zoom-out-95 data-[state=closed]:animate-out data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 z-50 min-w-[8rem] overflow-hidden rounded-xl border p-1.5 shadow-lg backdrop-blur-sm"
        >
          <ActionBarPrimitive.ExportMarkdown asChild>
            <ActionBarMorePrimitive.Item className="aui-action-bar-more-item hover:bg-accent hover:text-accent-foreground focus:bg-accent focus:text-accent-foreground flex cursor-pointer items-center gap-2 rounded-lg px-2.5 py-1.5 text-sm outline-none select-none">
              <DownloadIcon className="size-4" />
              Export as Markdown
            </ActionBarMorePrimitive.Item>
          </ActionBarPrimitive.ExportMarkdown>
        </ActionBarMorePrimitive.Content>
      </ActionBarMorePrimitive.Root>}
    </ActionBarPrimitive.Root>
  );
};

// 0.5.8.9012: a long prompt shows its first lines with a fade and Show more.
// Decided from the text (never measured), so the row height is stable until a click.
const UserMessageBody: FC = () => {
  const messageId = useAuiState((s) => s.message.id);
  const collapsible = useAuiState((s) => userBubbleCollapsible(userMessageText(s.message.content)));
  const [expanded, setExpanded] = useUserBubbleExpanded(messageId);
  if (!collapsible) return <MessagePrimitive.Parts />;
  const collapsed = !expanded;
  return (
    <div data-slot="aui_user-message-collapsible" data-collapsed={collapsed ? "true" : "false"}>
      <div
        data-slot="aui_user-message-clip"
        className={collapsed ? "aui-user-message-clip overflow-hidden" : undefined}
        style={collapsed ? { maxHeight: `${USER_BUBBLE_PREVIEW_LINES}lh` } : undefined}
      >
        <MessagePrimitive.Parts />
      </div>
      <button
        type="button"
        data-slot="aui_user-message-toggle"
        aria-expanded={expanded}
        onClick={() => setExpanded(!expanded)}
        className="text-muted-foreground hover:text-foreground mt-1 rounded text-xs font-medium"
      >
        {expanded ? "Show less" : "Show more"}
      </button>
    </div>
  );
};

const UserMessage: FC = () => {
  const { assistantTextSize = "medium" } = useShinyConfig();
  return (
    <MessagePrimitive.Root
      data-slot="aui_user-message-root"
      className="fade-in slide-in-from-bottom-1 animate-in grid auto-rows-auto grid-cols-[minmax(72px,1fr)_auto] content-start gap-y-2 px-2 duration-150 [&>*]:col-start-2"
      data-role="user"
    >
      <UserMessageAttachments />

      <div className="aui-user-message-content-wrapper relative col-start-2 min-w-0">
        <div
          data-slot="aui_user-message-content"
          data-assistant-text-size={assistantTextSize}
          className="aui-user-message-content peer bg-muted text-foreground rounded-xl px-4 py-2 wrap-break-word empty:hidden"
        >
          <MessagePrimitive.Quote>
            {(quote) => <QuoteBlock {...quote} />}
          </MessagePrimitive.Quote>
          <UserMessageBody />
        </div>
        <div className="aui-user-action-bar-wrapper absolute start-0 top-1/2 -translate-x-full -translate-y-1/2 pe-2 peer-empty:hidden rtl:translate-x-full">
          <UserActionBar />
        </div>
        <ShinyTimestamp />
      </div>

      <BranchPicker
        data-slot="aui_user-branch-picker"
        className="col-span-full col-start-1 row-start-3 -me-1 justify-end"
      />
    </MessagePrimitive.Root>
  );
};

const UserActionBar: FC = () => {
  return (
    <ActionBarPrimitive.Root
      hideWhenRunning
      autohide="not-last"
      className="aui-user-action-bar-root flex flex-col items-end"
    >
      <ActionBarPrimitive.Edit asChild>
        <TooltipIconButton tooltip="Edit" className="aui-user-action-edit">
          <PencilIcon />
        </TooltipIconButton>
      </ActionBarPrimitive.Edit>
    </ActionBarPrimitive.Root>
  );
};

const EditComposer: FC = () => {
  return (
    <MessagePrimitive.Root
      data-slot="aui_edit-composer-wrapper"
      className="flex flex-col px-2"
    >
      <ComposerPrimitive.Root className="aui-edit-composer-root border-border/60 dark:border-muted-foreground/15 ms-auto flex w-full max-w-[85%] flex-col rounded-(--composer-radius) border bg-(--composer-bg) shadow-[0_4px_16px_-8px_rgba(0,0,0,0.08),0_1px_2px_rgba(0,0,0,0.04)] dark:shadow-none">
        <ComposerPrimitive.Input
          className="aui-edit-composer-input text-foreground min-h-14 w-full resize-none bg-transparent px-4 pt-3 pb-1 text-base outline-none"
          autoFocus
        />
        <div className="aui-edit-composer-footer mx-2.5 mb-2.5 flex items-center gap-1.5 self-end">
          <ComposerPrimitive.Cancel asChild>
            <Button
              variant="ghost"
              size="sm"
              className="h-8 rounded-full px-3.5"
            >
              Cancel
            </Button>
          </ComposerPrimitive.Cancel>
          <ComposerPrimitive.Send asChild>
            <Button size="sm" className="h-8 rounded-full px-3.5">
              Update
            </Button>
          </ComposerPrimitive.Send>
        </div>
      </ComposerPrimitive.Root>
    </MessagePrimitive.Root>
  );
};

const BranchPicker: FC<BranchPickerPrimitive.Root.Props> = ({
  className,
  ...rest
}) => {
  return (
    <BranchPickerPrimitive.Root
      hideWhenSingleBranch
      className={cn(
        "aui-branch-picker-root text-muted-foreground -ms-2 me-2 inline-flex items-center text-xs",
        className,
      )}
      {...rest}
    >
      <BranchPickerPrimitive.Previous asChild>
        <TooltipIconButton tooltip="Previous">
          <ChevronLeftIcon />
        </TooltipIconButton>
      </BranchPickerPrimitive.Previous>
      <span className="aui-branch-picker-state font-medium">
        <BranchPickerPrimitive.Number /> / <BranchPickerPrimitive.Count />
      </span>
      <BranchPickerPrimitive.Next asChild>
        <TooltipIconButton tooltip="Next">
          <ChevronRightIcon />
        </TooltipIconButton>
      </BranchPickerPrimitive.Next>
    </BranchPickerPrimitive.Root>
  );
};

// 0.5.9.9006: renders the AskUserForm summary only when no settled card in the
// thread already shows that form's answers.
function AskFormSummaryGate({ info, children }: { info: AskFormSummaryInfo; children: ReactNode }) {
  const shown = useAuiState((s) => askFormSummaryShownByCard(info, s.thread.messages as readonly unknown[]));
  return shown ? null : <>{children}</>;
}
