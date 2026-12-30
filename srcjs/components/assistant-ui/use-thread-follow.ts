// ThreadRoot's scroll-follow state (moved from thread.tsx, 0.5.9.9029). The hooks
// below run in the same order as before; ThreadRoot calls this where they were.
import { useAui, useAuiState } from "@assistant-ui/react";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent,
  type UIEvent,
  type WheelEvent,
} from "react";
import type { ShinyConfigCtx } from "@/shiny-config-context";
import { useFooterHeightVar } from "@/footer-height-var";
import { useAllUserQuestions } from "@/components/assistant-ui/current-question";
import { scrollViewportInstant } from "@/components/assistant-ui/virtualized-messages";
import {
  followTargetScrollTop, isAwayFromNativeBottom, registerViewportFollowing,
} from "@/viewport-bottom";
import {
  readViewportMetrics,
  resolveStreamingFollow,
  scrollViewportToBottomInstant,
  selectActiveQuestionIndex,
  type StreamingViewportMetrics,
} from "./thread-follow";

export type ThreadFollowOptions = Pick<
  ShinyConfigCtx,
  "historyHasMore" | "loadingOlder" | "loadOlderHistory" | "loadNewerHistory" | "jumpToLatest"
> & {
  aui: ReturnType<typeof useAui>;
  historyHasNewer: boolean;
  loadingNewer: boolean;
  submissionRevision: number;
};

export function useThreadFollow({
  aui,
  historyHasMore,
  loadingOlder,
  loadOlderHistory,
  historyHasNewer,
  loadingNewer,
  loadNewerHistory,
  jumpToLatest,
  submissionRevision,
}: ThreadFollowOptions) {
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

  const viewportHandlers = {
    onWheelCapture: (event: WheelEvent<HTMLDivElement>) => {
      if (event.deltaY < 0) {
        upwardWheelRef.current = true;
        followingRef.current = false;
      }
    },
    onKeyDownCapture: (event: KeyboardEvent<HTMLDivElement>) => {
      const editing = event.target instanceof HTMLElement &&
        Boolean(event.target.closest("input,textarea,[contenteditable=true]"));
      if (event.key === "PageUp" || event.key === "Home" ||
          (event.key === "ArrowUp" && !editing)) {
        upwardWheelRef.current = true;
        followingRef.current = false;
      }
    },
    onPointerDownCapture: () => {
      pointerActiveRef.current = true;
    },
    onPointerUpCapture: () => {
      pointerActiveRef.current = false;
    },
    onPointerCancelCapture: () => {
      pointerActiveRef.current = false;
    },
    onScroll: (event: UIEvent<HTMLDivElement>) => {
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
    },
  };

  return {
    viewportRef,
    contentRef,
    followingRef,
    overflowing,
    activeQuestion,
    updateActiveQuestion,
    awayFromBottom,
    updateCorrectedMetrics,
    requestOlder,
    requestNewer,
    scrollToLatest,
    followSubmittedTurn,
    viewportHandlers,
  };
}
