"use client";

import { useAgentLabel, useShinyConfig } from "@/shiny-config-context";
import { ShinyKiroCliNotice } from "./kiro-cli-notice";
import { ComposerAttachments } from "@/components/assistant-ui/attachment";
// Loaded here (used by assistant-message.tsx) so its CSS keeps its place in the
// bundle: style.css defines `@keyframes aui-pulse` twice and the later one wins.
import "@/components/assistant-ui/markdown-text";
import { SelectionToolbar, ComposerQuotePreview } from "@/components/assistant-ui/quote";
import { ShinyComposerInput } from "@/components/assistant-ui/composer-input";
import { StopConfirmProvider } from "@/components/assistant-ui/stop-confirm";
import { ShinyCurrentQuestion, useAllUserQuestions } from "@/components/assistant-ui/current-question";
import { VirtualizedMessages, scrollViewportInstant } from "@/components/assistant-ui/virtualized-messages";
import { COMFORTABLE_MESSAGE_SPACING, COMPACT_MESSAGE_SPACING } from "@/components/assistant-ui/message-spacing";
import { ToolFallback } from "@/components/assistant-ui/tool-fallback";
import { ApprovalDock } from "./approval-dock";
import { QueuedMessages } from "./queued-messages";
import { ApprovalDockRoleContext } from "@/approval-dock-context";
import { useFooterHeightVar } from "@/footer-height-var";
import { ShinyAgentProgress } from "@/hooks/use-agent-state";
import { TooltipIconButton } from "@/components/assistant-ui/tooltip-icon-button";
import { Button } from "@/components/ui/button";
import { RunROutputReviewPanel } from "@/components/assistant-ui/run-r-review-panel";
import { cn } from "@/lib/utils";
import { ShinyBackgroundActivity } from "./background-activity";
import { ShinyInterruptedTurnNotice } from "./interrupted-turn-notice";
import {
  ShinyChecklistPanel,
  ShinyClaudeKiroNotice,
  ShinyServiceStatus,
  ShinyStatusPanels,
  ShinyWarmingIndicator,
} from "./thread-status";
import { ComposerAction, ShinyComposerMetaFooter } from "./composer-footer";

// Re-exported for callers and tests that import them from "./thread".
export { serviceStatusLabel, ShinyServiceStatus, ShinyStatusPanels } from "./thread-status";
export { ProjectPathFooter } from "./composer-footer";
import {
  followTargetScrollTop, isAwayFromNativeBottom, nativeBottomDistance, registerViewportFollowing,
  STREAMING_BOTTOM_TOLERANCE,
} from "@/viewport-bottom";

export { isAwayFromNativeBottom };
import {
  EMPTY_COMPONENTS,
  ThreadComponentsContext,
  type ThreadComponents,
} from "./thread-components-context";
import { ShinyHistoryControls, ShinyHistoryNewer } from "./thread-history-controls";
import { AssistantMessage } from "./assistant-message";
import { EditComposer, UserMessage } from "./user-message";

export type { ThreadComponents, ThreadGroupPart } from "./thread-components-context";
import {
  AuiIf,
  type AssistantState,
  ComposerPrimitive,
  SuggestionPrimitive,
  ThreadPrimitive,
  useAuiState,
  useAui,
} from "@assistant-ui/react";
import {
  ArrowDownIcon,
  EyeIcon,
  EyeOffIcon,
  FileTextIcon,
} from "lucide-react";
import {
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FC,
} from "react";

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

